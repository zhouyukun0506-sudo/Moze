/**
 * opencode-bun-compat.mjs — the Bun runtime APIs OpenCode's Node bundle still
 * calls, implemented over Node core.
 *
 * `packages/cli/script/build-node.ts` compiles OpenCode for Node, but a few
 * call sites stayed Bun-only:
 *
 *   acp handler      Bun.stdin.stream()               (the ACP transport!)
 *   acp permission   Bun.file(path).text()            (diff for approval)
 *   acp content      Bun.file(path).type              (attachment mime type)
 *   codemode/tools   Bun.file / Bun.write / Bun.Glob  (Bun-shaped tools)
 *   services         Bun.which / Bun.sleep / Bun.resolveSync
 *
 * The staging step rewrites exactly those call sites to `globalThis.__omb.*`,
 * so `typeof Bun` stays "undefined" and OpenCode's Bun-only plugin runtime
 * (`ensurePluginRuntime`) keeps taking its documented Node path. Nothing here
 * pretends to be Bun beyond what those call sites use.
 */

import { createRequire } from "node:module";
import { existsSync, readdirSync, readFileSync, rmSync, statSync, writeFileSync } from "node:fs";
import { readFile, stat, unlink, writeFile } from "node:fs/promises";
import { basename, extname, isAbsolute, join, relative, resolve, sep } from "node:path";
import { Readable } from "node:stream";
import { fileURLToPath, pathToFileURL } from "node:url";

const MIME = {
  ".png": "image/png",
  ".jpg": "image/jpeg",
  ".jpeg": "image/jpeg",
  ".gif": "image/gif",
  ".webp": "image/webp",
  ".svg": "image/svg+xml",
  ".pdf": "application/pdf",
  ".json": "application/json",
  ".txt": "text/plain;charset=utf-8",
  ".md": "text/markdown;charset=utf-8",
  ".html": "text/html;charset=utf-8",
  ".css": "text/css;charset=utf-8",
  ".js": "text/javascript;charset=utf-8",
  ".mjs": "text/javascript;charset=utf-8",
  ".ts": "text/typescript;charset=utf-8",
  ".wasm": "application/wasm",
  ".mp3": "audio/mpeg",
  ".zip": "application/zip",
};

/** The subset of `BunFile` these call sites touch. */
class NodeBunFile {
  constructor(path) {
    this.path = resolve(String(path));
    this.name = basename(this.path);
  }
  get type() {
    return MIME[extname(this.path).toLowerCase()] ?? "application/octet-stream";
  }
  get size() {
    try {
      return statSync(this.path).size;
    } catch {
      return 0;
    }
  }
  get lastModified() {
    try {
      return statSync(this.path).mtimeMs;
    } catch {
      return 0;
    }
  }
  exists() {
    return existsSync(this.path);
  }
  async text() {
    return readFile(this.path, "utf8");
  }
  textSync() {
    return readFileSync(this.path, "utf8");
  }
  async arrayBuffer() {
    const bytes = await readFile(this.path);
    return bytes.buffer.slice(bytes.byteOffset, bytes.byteOffset + bytes.byteLength);
  }
  async bytes() {
    return new Uint8Array(await readFile(this.path));
  }
  async json() {
    return JSON.parse(await this.text());
  }
  stream() {
    return Readable.toWeb(Readable.from(readFile(this.path)));
  }
  async delete() {
    await unlink(this.path);
  }
  toString() {
    return this.path;
  }
}

function bunFile(path) {
  return new NodeBunFile(path);
}

async function payloadBytes(data) {
  if (data instanceof NodeBunFile) return readFile(data.path);
  if (typeof Response !== "undefined" && data instanceof Response) return Buffer.from(await data.arrayBuffer());
  if (typeof data === "string") return Buffer.from(data);
  if (data instanceof Uint8Array) return Buffer.from(data.buffer, data.byteOffset, data.byteLength);
  if (data instanceof ArrayBuffer) return Buffer.from(data);
  if (data && typeof data.pipe === "function") {
    const chunks = [];
    for await (const chunk of data) chunks.push(Buffer.from(chunk));
    return Buffer.concat(chunks);
  }
  throw new TypeError("__omb.write expects a string, a Uint8Array, a BunFile, or a Response");
}

async function bunWrite(destination, data) {
  const path = destination instanceof NodeBunFile ? destination.path : resolve(String(destination));
  const bytes = await payloadBytes(data);
  await writeFile(path, bytes);
  return bytes.length;
}

function bunWhich(command) {
  if (!command) return null;
  if (command.includes(sep) || command.includes("/")) {
    return existsSync(command) ? resolve(command) : null;
  }
  for (const dir of String(process.env.PATH ?? "").split(":")) {
    if (!dir) continue;
    const candidate = join(dir, command);
    try {
      const info = statSync(candidate);
      if (info.isFile()) return candidate;
    } catch {}
  }
  return null;
}

function bunSleep(ms) {
  return new Promise((resolveSleep) => setTimeout(resolveSleep, Number(ms) || 0));
}

function bunResolveSync(specifier, from) {
  const base = from && from.length > 0 ? String(from) : process.cwd();
  const anchored = isAbsolute(base) ? join(base, "__omb_resolve__.js") : join(process.cwd(), base, "__omb_resolve__.js");
  return createRequire(pathToFileURL(anchored)).resolve(specifier);
}

const GLOBSTAR = Symbol("**");

/** Very small `**`-aware glob compiler for `new Glob(pattern).scanSync()`. */
function compileGlob(pattern) {
  const parts = [];
  let source = "";
  const flush = () => {
    if (source) parts.push(new RegExp(`^${source}$`));
    source = "";
  };
  const normalized = String(pattern).replaceAll("\\", "/");
  for (let index = 0; index < normalized.length; index += 1) {
    const char = normalized[index];
    if (char === "*") {
      if (normalized[index + 1] === "*") {
        flush();
        parts.push(GLOBSTAR);
        index += 1;
        if (normalized[index + 1] === "/") index += 1;
        continue;
      }
      source += "[^/]*";
      continue;
    }
    if (char === "?") {
      source += "[^/]";
      continue;
    }
    if (char === "{") {
      const close = normalized.indexOf("}", index);
      if (close > index) {
        const options = normalized.slice(index + 1, close).split(",");
        source += `(?:${options.map((option) => option.replace(/[.*+?^${}()|[\]\\]/g, "\\$&")).join("|")})`;
        index = close;
        continue;
      }
    }
    source += char.replace(/[.*+?^${}()|[\]\\]/g, "\\$&");
  }
  flush();
  return parts;
}

function globMatch(parts, path) {
  let rest = path;
  for (let index = 0; index < parts.length; index += 1) {
    const part = parts[index];
    if (part === GLOBSTAR) {
      if (index === parts.length - 1) return true;
      const next = parts[index + 1];
      for (let offset = 0; offset <= rest.length; offset += 1) {
        if (next.test(rest.slice(offset))) return true;
        const slash = rest.indexOf("/", offset);
        if (slash < 0) break;
        offset = slash;
      }
      return false;
    }
    const slash = rest.indexOf("/");
    const head = slash < 0 ? rest : rest.slice(0, slash);
    if (!part.test(head)) return false;
    if (slash < 0) return index === parts.length - 1;
    rest = rest.slice(slash + 1);
  }
  return rest.length === 0;
}

class NodeGlob {
  constructor(pattern) {
    this.pattern = String(pattern);
    this.parts = compileGlob(this.pattern);
  }
  match(path) {
    return globMatch(this.parts, String(path).replaceAll("\\", "/"));
  }
  *scanSync(options = {}) {
    const root = resolve(options.cwd ? String(options.cwd) : process.cwd());
    const absolute = options.absolute === true;
    const dot = options.dot === true;
    const onlyFiles = options.onlyFiles !== false;
    function* walk(dir) {
      let entries;
      try {
        entries = readdirSync(dir, { withFileTypes: true });
      } catch {
        return;
      }
      for (const entry of entries) {
        if (!dot && entry.name.startsWith(".")) continue;
        const full = join(dir, entry.name);
        if (entry.isDirectory()) {
          yield* walk(full);
          if (onlyFiles) continue;
        } else if (!entry.isFile() && onlyFiles) {
          continue;
        }
        const candidate = relative(root, full).split(sep).join("/");
        if (this.match(candidate)) yield absolute ? full : candidate;
      }
    }
    yield* walk(root);
  }
}

export const bunCompat = {
  stdinStream: () => Readable.toWeb(process.stdin),
  stdoutStream: () => Readable.toWeb(process.stdout),
  stderrStream: () => Readable.toWeb(process.stderr),
  file: bunFile,
  write: bunWrite,
  which: bunWhich,
  sleep: bunSleep,
  resolveSync: bunResolveSync,
  Glob: NodeGlob,
  // Reference helpers kept for call sites that receive a file URL.
  fileURLToPath,
};

export function installBunCompat() {
  globalThis.__omb = bunCompat;
  return bunCompat;
}

export default bunCompat;
