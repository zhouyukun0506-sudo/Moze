import { realpathSync } from "node:fs";
import { homedir } from "node:os";
import { resolve } from "node:path";

export interface MacosSeatbeltOptions {
  workspaceRoot: string;
  readOnlyRoots?: readonly string[];
  tempRoot?: string;
  allowLoopbackOnly?: boolean;
  deniedSecretPaths?: readonly string[];
}

export interface SeatbeltSyntaxCheck {
  ok: boolean;
  error?: string;
}

const CONTROL_CHAR_RE = /[\x00-\x1f\x7f]/;

function assertSafeAbsolutePath(input: string, label: string): string {
  if (typeof input !== "string" || input.length === 0) {
    throw new Error(`${label} must be a non-empty absolute path`);
  }
  if (input.includes("\0")) {
    throw new Error(`${label} must not contain NUL bytes`);
  }
  if (CONTROL_CHAR_RE.test(input)) {
    throw new Error(`${label} must not contain newlines or control characters`);
  }
  if (input.includes('"') || input.includes("\\")) {
    throw new Error(`${label} must not contain double quotes or backslashes`);
  }
  if (!input.startsWith("/")) {
    throw new Error(`${label} must be an absolute path starting with /: ${input}`);
  }
  if (input.split("/").some((seg) => seg === "..")) {
    throw new Error(`${label} must not contain .. path traversal segments: ${input}`);
  }
  return resolve(input);
}

function canonicalPath(lexicalPath: string): string {
  try {
    return realpathSync(lexicalPath);
  } catch {
    return lexicalPath;
  }
}

/**
 * Validates a filesystem path for use inside a quoted SBPL string.
 * Rejects NUL/control characters, quotes, backslashes, non-absolute paths and `..` traversal segments.
 * Returns the canonical path (symlinks resolved when the path exists), which Seatbelt matches against.
 */
export function validateSandboxPath(input: string, label = "path"): string {
  const lexical = assertSafeAbsolutePath(input, label);
  const resolved = canonicalPath(lexical);
  if (lexical === "/" || resolved === "/") {
    throw new Error(`${label} must not be the filesystem root /`);
  }
  return resolved;
}

function pathForms(input: string, label: string): string[] {
  const canonical = validateSandboxPath(input, label);
  return Array.from(new Set([canonical, assertSafeAbsolutePath(input, label)]));
}

/** Escapes a string for SBPL, rejecting anything that could break out of a string literal. */
export function sbplStringLiteral(value: string): string {
  if (CONTROL_CHAR_RE.test(value) || value.includes("\0")) {
    throw new Error("SBPL string contains control characters or NUL");
  }
  const escaped = value.replace(/\\/g, "\\\\").replace(/"/g, '\\"');
  return `"${escaped}"`;
}

function subpathRule(paths: Iterable<string>): string {
  return Array.from(paths)
    .map((p) => `(subpath ${sbplStringLiteral(p)})`)
    .join(" ");
}

export function defaultMacosDeniedSecretPaths(): string[] {
  const home = homedir();
  const joinHome = (...parts: string[]): string => [home, ...parts].join("/");
  return [
    joinHome(".ssh"),
    joinHome(".aws"),
    joinHome(".gnupg"),
    joinHome(".kube"),
    joinHome(".docker"),
    joinHome(".config", "gcloud"),
    joinHome(".config", "gh"),
    joinHome(".npmrc"),
    joinHome(".netrc"),
    joinHome("Library", "Keychains"),
    "/Library/Keychains",
  ];
}

export function buildMacosSeatbeltProfile(options: MacosSeatbeltOptions): string {
  if (!options || typeof options !== "object") throw new Error("options are required");
  const workspaceForms = pathForms(options.workspaceRoot, "workspaceRoot");
  const workspace = workspaceForms[0];
  const tempForms = options.tempRoot !== undefined ? pathForms(options.tempRoot, "tempRoot") : [];
  const tempRoot = tempForms[0];
  const readOnlyForms = (options.readOnlyRoots ?? []).map((p, i) => pathForms(p, `readOnlyRoots[${i}]`));
  const readOnlyRoots = readOnlyForms.flat();

  const rawSecrets = [
    ...defaultMacosDeniedSecretPaths(),
    ...(options.deniedSecretPaths ?? []),
  ];
  const uniqueDenied = Array.from(
    new Set(
      rawSecrets.flatMap((p, i) => {
        const lexical = assertSafeAbsolutePath(p, `deniedSecretPaths[${i}]`);
        if (lexical === "/") throw new Error("deniedSecretPaths must not be the filesystem root /");
        return Array.from(new Set([lexical, canonicalPath(lexical)]));
      }),
    ),
  );

  const systemReadRoots = [
    "/System",
    "/usr/lib",
    "/usr/share",
    "/usr/libexec",
    "/Library",
    "/private/etc",
    "/etc",
    "/private/var/db/dyld",
    "/var/db/dyld",
    "/dev",
  ];

  const lines: string[] = [
    "(version 1)",
    "; moze-seatbelt: default-deny sandbox; explicit denies override allows",
    "(deny default)",
    "",
    "; Process execution & basic runtime services",
    "(allow process-fork)",
    "(allow process-exec)",
    "(allow signal (target self))",
    "(allow sysctl-read)",
    '(allow mach-lookup (global-name "com.apple.system.logger") (global-name "com.apple.cfprefsd.daemon") (global-name "com.apple.bsd.dirhelper"))',
    "",
    "; Minimal device nodes",
    '(allow file-read* file-write* (literal "/dev/null"))',
    '(allow file-read* (literal "/dev/urandom") (literal "/dev/random"))',
    "",
    "; Read-only system runtime libraries and root path component for absolute path resolution",
    `(allow file-read* (literal "/") (literal "/var") (literal "/tmp") (literal "/etc") ${subpathRule(systemReadRoots)})`,
    "",
    `; Workspace (read-write): ${workspace}`,
    `(allow file-read* file-write* ${subpathRule(workspaceForms)})`,
  ];

  if (tempRoot) {
    lines.push("", `; Temporary root (read-write): ${tempRoot}`, `(allow file-read* file-write* ${subpathRule(tempForms)})`);
  }

  if (readOnlyRoots.length > 0) {
    lines.push(
      "",
      "; Explicit read-only roots (write explicitly denied so nesting inside workspace stays read-only)",
      `(allow file-read* ${subpathRule(readOnlyRoots)})`,
      `(deny file-write* ${subpathRule(readOnlyRoots)})`,
    );
  }

  const literalRule = (paths: Iterable<string>): string =>
    Array.from(paths).map((p) => `(literal ${sbplStringLiteral(p)})`).join(" ");
  lines.push(
    "",
    "; Credential files, SSH keys and Keychain databases denied even if under a granted read root",
    `(deny file-read* ${subpathRule(uniqueDenied)} ${literalRule(uniqueDenied)})`,
    `(deny file-write* ${subpathRule(uniqueDenied)} ${literalRule(uniqueDenied)})`,
  );

  lines.push("", "; Network policy");
  if (options.allowLoopbackOnly) {
    lines.push(
      '(allow network-inbound (local ip "localhost:*"))',
      '(allow network-outbound (remote ip "localhost:*"))',
      '(allow network-bind (local ip "localhost:*"))',
    );
  } else {
    lines.push("(allow network*)");
  }

  return `${lines.join("\n")}\n`;
}

/**
 * Lightweight structural lexer check for SBPL: verifies balanced parentheses outside strings,
 * closed string literals, and the presence of `(version 1)` and `(deny default)`.
 */
export function validateSeatbeltSyntax(profileText: string): SeatbeltSyntaxCheck {
  if (typeof profileText !== "string" || profileText.trim().length === 0) {
    return { ok: false, error: "profile must be a non-empty string" };
  }
  if (profileText.includes("\0")) {
    return { ok: false, error: "profile must not contain NUL bytes" };
  }
  let depth = 0;
  let inString = false;
  let inComment = false;
  let escaped = false;

  for (let i = 0; i < profileText.length; i++) {
    const ch = profileText[i];
    if (inComment) {
      if (ch === "\n") inComment = false;
      continue;
    }
    if (inString) {
      if (escaped) escaped = false;
      else if (ch === "\\") escaped = true;
      else if (ch === '"') inString = false;
      continue;
    }
    if (ch === ";") {
      inComment = true;
      continue;
    }
    if (ch === '"') {
      inString = true;
      continue;
    }
    if (ch === "(") depth += 1;
    else if (ch === ")") {
      depth -= 1;
      if (depth < 0) return { ok: false, error: `unbalanced closing parenthesis at index ${i}` };
    }
  }

  if (inString) return { ok: false, error: "unterminated string literal in profile" };
  if (depth !== 0) return { ok: false, error: `unclosed parentheses (depth=${depth})` };
  if (!/\(\s*version\s+1\s*\)/.test(profileText)) return { ok: false, error: "missing (version 1) header" };
  if (!/\(\s*deny\s+default\s*\)/.test(profileText)) return { ok: false, error: "missing (deny default) policy" };
  return { ok: true };
}

/**
 * Builds argv for macOS `sandbox-exec -p <profile> <command> ...args`.
 * Pass directly to `spawn`/`execFile` (shell: false); never concatenate into a shell command line.
 */
export function buildSandboxExecArgs(
  profileText: string,
  command: string,
  args: readonly string[] = [],
): string[] {
  const syntax = validateSeatbeltSyntax(profileText);
  if (!syntax.ok) {
    throw new Error(`Invalid SBPL profile: ${syntax.error}`);
  }
  if (typeof command !== "string" || command.trim().length === 0 || command.includes("\0")) {
    throw new Error("command must be a non-empty string without NUL bytes");
  }
  const cleanArgs: string[] = [];
  for (let i = 0; i < args.length; i++) {
    const arg = args[i];
    if (typeof arg !== "string" || arg.includes("\0")) {
      throw new Error(`args[${i}] must be a string without NUL bytes`);
    }
    cleanArgs.push(arg);
  }
  return ["-p", profileText, command, ...cleanArgs];
}
