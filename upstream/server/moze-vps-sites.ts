import { existsSync, lstatSync, readdirSync, readFileSync, realpathSync, renameSync, rmSync, writeFileSync } from "node:fs";
import { isAbsolute, join, posix, relative, resolve, sep } from "node:path";
import { z } from "zod";

export class VpsSitesError extends Error {
  readonly status: number;
  constructor(status: number, message: string) {
    super(message);
    this.status = status;
  }
}

export const vpsConfigInput = z.object({
  endpoint: z.string().trim().min(1).max(300),
  token: z.string().trim().max(300).optional(),
  label: z.string().trim().max(80).optional(),
}).strict();

export type VpsSitesConfig = {
  endpoint: string;
  token: string;
  label?: string;
  updatedAt: number;
};

export type VpsSiteFilePayload = {
  path: string;
  contentBase64: string;
};

const MAX_COLLECT_BYTES = 20 * 1024 * 1024;
const MAX_COLLECT_FILES = 350;
const SKIP_DIRS = new Set([
  ".git",
  "node_modules",
  ".next",
  ".nuxt",
  "__pycache__",
  ".venv",
  "venv",
  ".ssh",
  ".aws",
  ".gnupg",
  ".kube",
  ".vercel",
  ".netlify",
]);
const SKIP_FILES = new Set([".DS_Store", "Thumbs.db"]);
const SENSITIVE_DIR_SEGMENTS = new Set([".ssh", ".aws", ".gnupg", ".kube"]);
const SENSITIVE_EXACT_NAMES = new Set([
  ".env",
  ".npmrc",
  ".netrc",
  ".pypirc",
  ".htpasswd",
  ".git-credentials",
  ".dockercfg",
  "credentials.json",
  "secrets.json",
  "secrets.yaml",
  "secrets.yml",
  "secrets.toml",
  "id_rsa",
  "id_ed25519",
  "id_ecdsa",
  "id_dsa",
]);
const SENSITIVE_EXTENSIONS = [".pem", ".key", ".p12", ".pfx", ".jks", ".keystore", ".kdbx"];
const SENSITIVE_KEY_PREFIXES = ["id_rsa.", "id_ed25519.", "id_ecdsa.", "id_dsa."];

function isSensitiveSitePath(relPath: string): boolean {
  const normalized = relPath.replace(/\\/gu, "/").replace(/^\/+/u, "");
  if (!normalized) return false;
  const segments = normalized.split("/").filter(Boolean);
  for (let i = 0; i < segments.length - 1; i += 1) {
    if (SENSITIVE_DIR_SEGMENTS.has(segments[i]!.toLowerCase())) return true;
  }
  const base = (segments[segments.length - 1] ?? "").toLowerCase();
  if (!base) return false;
  if (base === ".env" || base.startsWith(".env.")) return true;
  if (SENSITIVE_EXACT_NAMES.has(base)) return true;
  if (SENSITIVE_KEY_PREFIXES.some((prefix) => base.startsWith(prefix))) return true;
  if (SENSITIVE_EXTENSIONS.some((ext) => base.endsWith(ext))) return true;
  if ((base.includes("credentials") || base.startsWith("service-account")) && base.endsWith(".json")) return true;
  return false;
}

function normalizeEndpoint(raw: string): string {
  let url: URL;
  try {
    url = new URL(raw);
  } catch {
    throw new VpsSitesError(400, "VPS endpoint must be a valid URL.");
  }
  const loopback = url.hostname === "127.0.0.1" || url.hostname === "localhost" || url.hostname === "::1";
  if (url.protocol !== "https:" && !(url.protocol === "http:" && loopback)) {
    throw new VpsSitesError(400, "VPS endpoint must use https://.");
  }
  if (url.username || url.password) {
    throw new VpsSitesError(400, "VPS endpoint URL must not include credentials.");
  }
  return url.origin + url.pathname.replace(/\/+$/u, "");
}

function isInsideRoot(target: string, root: string): boolean {
  const rel = relative(resolve(root), resolve(target));
  return rel === "" || (!rel.startsWith("..") && !isAbsolute(rel));
}

export function collectDirectoryFiles(dirPath: string): VpsSiteFilePayload[] {
  const abs = resolve(dirPath);
  if (!existsSync(abs) || !lstatSync(abs).isDirectory()) {
    throw new VpsSitesError(400, `Source directory does not exist: ${dirPath}`);
  }
  const results: VpsSiteFilePayload[] = [];
  const limitMb = MAX_COLLECT_BYTES / (1024 * 1024);
  let totalBytes = 0;

  function walk(current: string) {
    for (const entry of readdirSync(current, { withFileTypes: true })) {
      if (entry.isSymbolicLink() || entry.name.startsWith(".")) continue;
      if (entry.isDirectory()) {
        if (SKIP_DIRS.has(entry.name)) continue;
        walk(join(current, entry.name));
        continue;
      }
      if (!entry.isFile() || SKIP_FILES.has(entry.name)) continue;
      const full = join(current, entry.name);
      const relPosix = relative(abs, full).split(sep).join(posix.sep);
      if (isSensitiveSitePath(relPosix)) continue;
      if (results.length >= MAX_COLLECT_FILES) {
        throw new VpsSitesError(400, `Too many files in directory (max ${MAX_COLLECT_FILES}).`);
      }
      let stats: ReturnType<typeof lstatSync>;
      try {
        stats = lstatSync(full);
      } catch {
        continue;
      }
      if (stats.isSymbolicLink() || !stats.isFile()) continue;
      if (stats.size > MAX_COLLECT_BYTES) {
        throw new VpsSitesError(413, `File "${relPosix}" exceeds ${limitMb} MB limit.`);
      }
      if (totalBytes + stats.size > MAX_COLLECT_BYTES) {
        throw new VpsSitesError(413, `Site directory exceeds ${limitMb} MB limit.`);
      }
      const buf = readFileSync(full);
      if (buf.length > MAX_COLLECT_BYTES) {
        throw new VpsSitesError(413, `File "${relPosix}" exceeds ${limitMb} MB limit.`);
      }
      if (totalBytes + buf.length > MAX_COLLECT_BYTES) {
        throw new VpsSitesError(413, `Site directory exceeds ${limitMb} MB limit.`);
      }
      totalBytes += buf.length;
      results.push({ path: relPosix, contentBase64: buf.toString("base64") });
    }
  }

  walk(abs);
  if (results.length === 0) {
    throw new VpsSitesError(400, "Source directory has no publishable files.");
  }
  return results;
}

function normalizeSiteFilePath(raw: string): string {
  if (!raw) throw new VpsSitesError(400, "File entry missing path.");
  if (raw.includes("\0")) throw new VpsSitesError(400, "File paths must not contain null bytes.");
  if (raw.includes("\\")) throw new VpsSitesError(400, `File path "${raw}" must use forward slashes.`);
  if (raw.startsWith("/") || isAbsolute(raw) || /^[A-Za-z]:/u.test(raw)) {
    throw new VpsSitesError(400, `File path "${raw}" must be relative to the site root.`);
  }
  if (raw.split("/").some((segment) => segment === "..")) {
    throw new VpsSitesError(400, `File path "${raw}" must not contain "..".`);
  }
  const normalized = posix.normalize(raw);
  if (!normalized || normalized === "." || normalized === ".." || normalized.startsWith("../") ||
      normalized.startsWith("/") || normalized.endsWith("/") ||
      normalized.split("/").some((segment) => segment === "..")) {
    throw new VpsSitesError(400, `Invalid file path "${raw}".`);
  }
  return normalized;
}

const SITE_ENTRY_SEGMENT = /^[A-Za-z0-9._-]+$/u;

export function isSafeSiteEntry(value: unknown): value is string {
  if (typeof value !== "string" || value.length === 0 || value.length > 200) return false;
  if (value.includes("\0") || value.includes("\\") || value.startsWith("/") || /^[A-Za-z]:/u.test(value)) return false;
  return value.split("/").every((segment) => segment !== "." && segment !== ".." && SITE_ENTRY_SEGMENT.test(segment));
}

export function validateSiteEntry(raw: unknown): string {
  if (!isSafeSiteEntry(raw)) {
    throw new VpsSitesError(400, "Dynamic site entry must be a relative file path inside the site root using only letters, digits, '.', '_', '-' and '/'.");
  }
  return raw;
}

export function resolveSiteFiles(args: {
  sourceDir?: string;
  files?: unknown;
  allowedRoots?: string[];
  cwd?: string | null;
}): VpsSiteFilePayload[] {
  if (args.files !== undefined) {
    let resolved: Array<VpsSiteFilePayload & { bytes: number }>;
    if (Array.isArray(args.files)) {
      if (args.files.length > MAX_COLLECT_FILES) {
        throw new VpsSitesError(400, `Too many files (max ${MAX_COLLECT_FILES}).`);
      }
      resolved = args.files.map((item) => {
        if (!item || typeof item !== "object") throw new VpsSitesError(400, "Invalid file item.");
        const row = item as Record<string, unknown>;
        if (typeof row.path !== "string" || !row.path) throw new VpsSitesError(400, "File entry missing path.");
        const path = normalizeSiteFilePath(row.path);
        if (typeof row.contentBase64 === "string") {
          return { path, contentBase64: row.contentBase64, bytes: Buffer.byteLength(row.contentBase64, "base64") };
        }
        if (typeof row.content === "string") {
          return { path, contentBase64: Buffer.from(row.content, "utf8").toString("base64"), bytes: Buffer.byteLength(row.content, "utf8") };
        }
        throw new VpsSitesError(400, `File '${path}' requires content or contentBase64.`);
      });
    } else if (typeof args.files === "object" && args.files !== null) {
      const entries = Object.entries(args.files as Record<string, unknown>);
      if (entries.length > MAX_COLLECT_FILES) {
        throw new VpsSitesError(400, `Too many files (max ${MAX_COLLECT_FILES}).`);
      }
      resolved = entries.map(([rawPath, content]) => {
        if (!rawPath) throw new VpsSitesError(400, "File entry missing path.");
        const path = normalizeSiteFilePath(rawPath);
        if (typeof content !== "string") throw new VpsSitesError(400, `Content for '${rawPath}' must be a UTF-8 string.`);
        return { path, contentBase64: Buffer.from(content, "utf8").toString("base64"), bytes: Buffer.byteLength(content, "utf8") };
      });
    } else {
      throw new VpsSitesError(400, "files must be an object map {path: content} or array [{path, content}].");
    }
    const seen = new Set<string>();
    let totalBytes = 0;
    for (const file of resolved) {
      if (seen.has(file.path)) {
        throw new VpsSitesError(400, `Duplicate file path "${file.path}".`);
      }
      seen.add(file.path);
      if (isSensitiveSitePath(file.path)) {
        throw new VpsSitesError(400, `Refusing to publish sensitive file "${file.path}". Pass runtime secrets via the env map instead.`);
      }
      totalBytes += file.bytes;
      if (totalBytes > MAX_COLLECT_BYTES) {
        throw new VpsSitesError(413, `Site files exceed ${MAX_COLLECT_BYTES / (1024 * 1024)} MB limit.`);
      }
    }
    return resolved.map(({ path, contentBase64 }) => ({ path, contentBase64 }));
  }

  if (typeof args.sourceDir === "string" && args.sourceDir.trim()) {
    const raw = args.sourceDir.trim();
    if (raw.includes("\0")) throw new VpsSitesError(400, "source_dir must not contain null bytes.");
    // Explicitly selected project folder only: never absolute paths, traversal,
    // hidden folders or a path escaping the granted roots through symlinks.
    if (isAbsolute(raw) || /^[A-Za-z]:/u.test(raw) || raw.startsWith("\\")) {
      throw new VpsSitesError(403, "source_dir must be a relative folder inside your workspace.");
    }
    const segments = raw.replace(/[\\/]+$/u, "").split(/[\\/]+/u);
    if (segments.some((segment) => !segment || segment === "." || segment === ".." || segment.startsWith("."))) {
      throw new VpsSitesError(403, "source_dir must be a visible relative folder without '..' or hidden names.");
    }
    const roots = (args.allowedRoots ?? []).map((root) => root.trim()).filter(Boolean);
    if (roots.length === 0) {
      throw new VpsSitesError(403, "source_dir requires an explicitly authorized workspace folder.");
    }
    const base = args.cwd?.trim() || process.cwd();
    const resolved = resolve(base, raw);
    let realTarget: string;
    try {
      realTarget = realpathSync(resolved);
    } catch {
      throw new VpsSitesError(400, `Source directory does not exist: ${raw}`);
    }
    const realRoots = roots.flatMap((root) => {
      try {
        return [realpathSync(root)];
      } catch {
        return [];
      }
    });
    if (realRoots.length === 0 || !realRoots.some((root) => isInsideRoot(realTarget, root))) {
      throw new VpsSitesError(403, "source_dir must stay inside your allowed workspace folder.");
    }
    return collectDirectoryFiles(realTarget);
  }

  throw new VpsSitesError(400, "Provide either files or source_dir.");
}

export function createMozeVpsSites(dataDir: string) {
  const file = join(dataDir, "moze-vps-sites.json");
  let config: VpsSitesConfig | null = null;
  try {
    const raw = JSON.parse(readFileSync(file, "utf8")) as VpsSitesConfig;
    if (raw && typeof raw.endpoint === "string" && typeof raw.token === "string" && raw.endpoint && raw.token) {
      config = raw;
    }
  } catch (error) {
    if ((error as NodeJS.ErrnoException).code !== "ENOENT") {
      // Ignore corrupt file so owner can re-save settings cleanly.
      config = null;
    }
  }

  function persist(next: VpsSitesConfig) {
    const tmp = `${file}.tmp`;
    try {
      writeFileSync(tmp, JSON.stringify(next, null, 2), { mode: 0o600 });
      renameSync(tmp, file);
      config = next;
    } finally {
      rmSync(tmp, { force: true });
    }
  }

  function isConfigured(): boolean {
    return Boolean(config?.endpoint && config?.token);
  }

  function getPublicConfig() {
    return {
      configured: isConfigured(),
      endpoint: config?.endpoint ?? "",
      label: config?.label ?? "",
      hasToken: Boolean(config?.token),
      updatedAt: config?.updatedAt ?? null,
    };
  }

  function saveConfig(raw: unknown) {
    const parsed = vpsConfigInput.safeParse(raw);
    if (!parsed.success) {
      throw new VpsSitesError(400, parsed.error.issues[0]?.message ?? "Invalid VPS configuration.");
    }
    const endpoint = normalizeEndpoint(parsed.data.endpoint);
    const endpointChanged = Boolean(config?.endpoint && config.endpoint !== endpoint);
    const suppliedToken = (parsed.data.token ?? "").trim();
    if (endpointChanged && !suppliedToken) {
      throw new VpsSitesError(400, "Changing the VPS endpoint requires entering the new server's control token.");
    }
    const token = suppliedToken || config?.token || "";
    if (!token) {
      throw new VpsSitesError(400, "A VPS control token is required.");
    }
    const label = parsed.data.label !== undefined ? parsed.data.label : (config?.label ?? "VPS");
    persist({ endpoint, token, label, updatedAt: Date.now() });
    return getPublicConfig();
  }

  async function callVps(method: string, path: string, body?: unknown, timeoutMs = 20_000): Promise<Record<string, unknown>> {
    if (!config?.endpoint || !config?.token) {
      throw new VpsSitesError(503, "VPS site hosting is not configured yet. Set endpoint and token in Settings -> VPS Web Hosting.");
    }
    const controller = new AbortController();
    const timer = setTimeout(() => controller.abort(), timeoutMs);
    try {
      const response = await fetch(`${config.endpoint}${path}`, {
        method,
        signal: controller.signal,
        redirect: "error",
        headers: {
          "Authorization": `Bearer ${config.token}`,
          ...(body === undefined ? {} : { "Content-Type": "application/json" }),
        },
        ...(body === undefined ? {} : { body: JSON.stringify(body) }),
      });
      const text = await response.text();
      let json: Record<string, unknown> = {};
      try {
        json = text ? (JSON.parse(text) as Record<string, unknown>) : {};
      } catch {
        json = { error: text || `VPS returned HTTP ${response.status}` };
      }
      if (!response.ok) {
        throw new VpsSitesError(response.status, String(json.error ?? `VPS returned HTTP ${response.status}`));
      }
      return json;
    } catch (error) {
      if (error instanceof VpsSitesError) throw error;
      if ((error as Error).name === "AbortError") {
        throw new VpsSitesError(504, "VPS control endpoint timed out.");
      }
      throw new VpsSitesError(502, `Could not reach VPS (${(error as Error).message || "network error"}).`);
    } finally {
      clearTimeout(timer);
    }
  }

  const slugKey = (slug: string) => {
    const clean = slug.trim().toLowerCase();
    if (!/^[a-z0-9][a-z0-9-]{0,37}$/u.test(clean)) {
      throw new VpsSitesError(400, "Invalid site slug.");
    }
    return clean;
  };

  return {
    isConfigured,
    getPublicConfig,
    saveConfig,
    overview: () => callVps("GET", "/_moze_api/overview", undefined, 12_000),
    publishStatic: (payload: { slug: string; title?: string; files: VpsSiteFilePayload[] }) =>
      callVps("POST", "/_moze_api/sites/static", payload, 30_000),
    publishDynamic: async (payload: {
      slug: string; title?: string; runtime: "node" | "python"; entry: string;
      files: VpsSiteFilePayload[]; env?: Record<string, string>; start?: boolean;
    }) => {
      const entry = validateSiteEntry(payload.entry);
      return callVps("POST", "/_moze_api/sites/dynamic", { ...payload, entry }, 35_000);
    },
    siteAction: (slug: string, action: "start" | "stop" | "restart") =>
      callVps("POST", `/_moze_api/sites/${slugKey(slug)}/action`, { action }, 20_000),
    siteLogs: (slug: string, lines = 80) =>
      callVps("GET", `/_moze_api/sites/${slugKey(slug)}/logs?lines=${Math.max(1, Math.min(300, Math.trunc(lines)))}`, undefined, 10_000),
    deleteSite: (slug: string) => callVps("DELETE", `/_moze_api/sites/${slugKey(slug)}`, undefined, 20_000),
  };
}

export type MozeVpsSites = ReturnType<typeof createMozeVpsSites>;
