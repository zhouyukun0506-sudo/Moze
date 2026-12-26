import { createHash, timingSafeEqual } from "node:crypto";
import { copyFileSync, createReadStream, createWriteStream, existsSync, mkdirSync, readFileSync, readdirSync, renameSync, rmSync, writeFileSync } from "node:fs";
import { join } from "node:path";

export interface EngineCatalogEntry {
  id: string;
  version: string;
  platform: string;
  arch: string;
  sizeBytes: number;
  sha256: string;
  url: string;
  optional: true;
}

export interface InstalledEngine {
  id: string;
  version: string;
  platform: string;
  arch: string;
  sizeBytes: number;
  sha256: string;
  url: string;
  optional: true;
  artifactPath: string;
}

export interface ArtifactVerification {
  sha256: string;
  sizeBytes: number;
}

const ARTIFACT_FILE = "artifact.bin";
const MANIFEST_FILE = "manifest.json";
const VALID_ID = /^[a-zA-Z0-9][a-zA-Z0-9._-]*$/u;

export function defaultEngineCatalog(platform = process.platform, arch = process.arch): EngineCatalogEntry[] {
  const seed = [
    { id: "codex-cli", version: "0.177.3", sizeBytes: 48_000_000, file: "codex-cli" },
    { id: "opencode-cli", version: "0.15.0", sizeBytes: 36_000_000, file: "opencode-cli" },
    { id: "dsh-browser", version: "1.2.0", sizeBytes: 120_000_000, file: "dsh-browser" },
    { id: "llama-server-arm64", version: "b4800", sizeBytes: 24_000_000, file: "llama-server-arm64" },
    { id: "qwen-3.5-4b-q4", version: "3.5.0", sizeBytes: 2_500_000_000, file: "qwen-3.5-4b-q4.gguf" },
  ];
  return seed.map((item) => ({
    id: item.id,
    version: item.version,
    platform,
    arch,
    sizeBytes: item.sizeBytes,
    sha256: createHash("sha256").update(`${item.file}@${item.version}-${platform}-${arch}`).digest("hex"),
    url: `https://catalog.moze.invalid/engines/${item.file}/${item.version}/${platform}/${arch}`,
    optional: true,
  }));
}

function assertSafeId(id: string): void {
  if (!VALID_ID.test(id) || id.includes("..")) throw new Error(`Invalid engine id: ${id}`);
}

export async function verifyStagedArtifact(
  filePath: string,
  expectedSha256: string,
  expectedSizeBytes: number,
): Promise<ArtifactVerification> {
  const hash = createHash("sha256");
  let sizeBytes = 0;
  await new Promise<void>((resolve, reject) => {
    const stream = createReadStream(filePath);
    stream.on("data", (chunk: string | Buffer) => {
      const buf = typeof chunk === "string" ? Buffer.from(chunk) : chunk;
      sizeBytes += buf.byteLength;
      hash.update(buf);
      if (sizeBytes > expectedSizeBytes) {
        stream.destroy(new Error(`Artifact exceeds expected size of ${expectedSizeBytes} bytes.`));
      }
    });
    stream.on("error", reject);
    stream.on("end", () => resolve());
  });
  const sha256 = hash.digest("hex");
  if (sizeBytes !== expectedSizeBytes) {
    throw new Error(`Artifact size mismatch: expected ${expectedSizeBytes} bytes, got ${sizeBytes}.`);
  }
  const expectedHex = expectedSha256.toLowerCase();
  const expected = Buffer.from(expectedHex, "hex");
  const actual = Buffer.from(sha256, "hex");
  if (!/^[0-9a-f]{64}$/u.test(expectedHex) || expected.length !== actual.length || !timingSafeEqual(expected, actual)) {
    throw new Error(`Artifact SHA-256 mismatch: expected ${expectedHex}, got ${sha256}.`);
  }
  return { sha256, sizeBytes };
}

export async function installStagedArtifact(
  catalogRoot: string,
  entry: EngineCatalogEntry,
  stagedFilePath: string,
): Promise<InstalledEngine> {
  assertSafeId(entry.id);
  const verification = await verifyStagedArtifact(stagedFilePath, entry.sha256, entry.sizeBytes);
  const dir = join(catalogRoot, entry.id);
  mkdirSync(dir, { recursive: true });
  const artifactPath = join(dir, ARTIFACT_FILE);
  const tmpArtifact = join(dir, `.artifact-${process.pid}-${Date.now()}.tmp`);
  copyFileSync(stagedFilePath, tmpArtifact);
  renameSync(tmpArtifact, artifactPath);
  const manifest: EngineCatalogEntry = { ...entry, sha256: verification.sha256, sizeBytes: verification.sizeBytes };
  const tmpManifest = join(dir, `.manifest-${process.pid}-${Date.now()}.tmp`);
  writeFileSync(tmpManifest, JSON.stringify(manifest, null, 2), { mode: 0o600 });
  renameSync(tmpManifest, join(dir, MANIFEST_FILE));
  return { ...manifest, artifactPath };
}

export function installedInventory(catalogRoot: string): InstalledEngine[] {
  if (!existsSync(catalogRoot)) return [];
  const out: InstalledEngine[] = [];
  for (const name of readdirSync(catalogRoot).sort()) {
    if (!VALID_ID.test(name) || name.includes("..")) continue;
    const dir = join(catalogRoot, name);
    const manifestPath = join(dir, MANIFEST_FILE);
    const artifactPath = join(dir, ARTIFACT_FILE);
    if (!existsSync(manifestPath) || !existsSync(artifactPath)) continue;
    try {
      const manifest = JSON.parse(readFileSync(manifestPath, "utf8")) as EngineCatalogEntry;
      if (manifest.id !== name || manifest.optional !== true) continue;
      out.push({ ...manifest, artifactPath });
    } catch {
      continue;
    }
  }
  return out;
}

export function isPlaceholderCatalogUrl(rawUrl: string): boolean {
  try {
    const parsed = new URL(rawUrl);
    if (parsed.protocol !== "https:" && parsed.protocol !== "http:") return true;
    const host = parsed.hostname.toLowerCase();
    return host.endsWith(".invalid") || host === "invalid";
  } catch {
    return true;
  }
}

function isLoopbackHost(hostname: string): boolean {
  const h = hostname.toLowerCase().replace(/^\[|\]$/g, "");
  return h === "127.0.0.1" || h === "localhost" || h === "::1";
}

export function loadTrustedCatalog(filePath: string, allowLoopbackHttp = false): EngineCatalogEntry[] {
  const raw = JSON.parse(readFileSync(filePath, "utf8")) as unknown;
  const list = Array.isArray(raw) ? raw : (raw && typeof raw === "object" && Array.isArray((raw as { entries?: unknown }).entries) ? (raw as { entries: unknown[] }).entries : null);
  if (!list) throw new Error("Trusted catalog file must contain an array of entries or { entries: [...] }.");
  const validated: EngineCatalogEntry[] = [];
  for (const item of list) {
    if (!item || typeof item !== "object") throw new Error("Invalid catalog entry.");
    const e = item as EngineCatalogEntry;
    assertSafeId(e.id);
    if (typeof e.sha256 !== "string" || !/^[0-9a-f]{64}$/iu.test(e.sha256)) {
      throw new Error(`Invalid sha256 for catalog entry ${e.id}`);
    }
    if (!Number.isInteger(e.sizeBytes) || e.sizeBytes <= 0) {
      throw new Error(`Invalid sizeBytes for catalog entry ${e.id}`);
    }
    if (isPlaceholderCatalogUrl(e.url)) {
      throw new Error(`Placeholder or invalid URL for catalog entry ${e.id}`);
    }
    const parsed = new URL(e.url);
    if (parsed.protocol !== "https:" && !(allowLoopbackHttp && parsed.protocol === "http:" && isLoopbackHost(parsed.hostname))) {
      throw new Error(`Catalog entry ${e.id} must use HTTPS.`);
    }
    validated.push({
      id: e.id,
      version: String(e.version),
      platform: String(e.platform),
      arch: String(e.arch),
      sizeBytes: e.sizeBytes,
      sha256: e.sha256.toLowerCase(),
      url: e.url,
      optional: true,
    });
  }
  return validated;
}

export async function downloadAndInstallEngine(opts: {
  catalogRoot: string;
  entry: EngineCatalogEntry;
  fetchImpl?: typeof fetch;
  allowLoopbackHttp?: boolean;
}): Promise<InstalledEngine> {
  const { catalogRoot, entry } = opts;
  assertSafeId(entry.id);
  if (isPlaceholderCatalogUrl(entry.url)) {
    throw new Error("Placeholder catalog URL is not installable; configure a trusted artifact manifest.");
  }
  const parsed = new URL(entry.url);
  if (parsed.protocol !== "https:" && !(opts.allowLoopbackHttp && parsed.protocol === "http:" && isLoopbackHost(parsed.hostname))) {
    throw new Error(`Refusing insecure engine artifact URL: ${parsed.protocol}`);
  }
  if (!/^[0-9a-f]{64}$/iu.test(entry.sha256)) {
    throw new Error(`Invalid expected SHA-256 for ${entry.id}.`);
  }
  if (!Number.isInteger(entry.sizeBytes) || entry.sizeBytes <= 0) {
    throw new Error(`Invalid expected sizeBytes for ${entry.id}.`);
  }
  const stagingDir = join(catalogRoot, ".staging");
  mkdirSync(stagingDir, { recursive: true });
  const stagingFile = join(stagingDir, `${entry.id}-${process.pid}-${Date.now()}.part`);
  const fetchFn = opts.fetchImpl ?? fetch;
  try {
    const res = await fetchFn(parsed.toString(), { signal: AbortSignal.timeout(120_000) });
    if (!res.ok || !res.body) {
      throw new Error(`Engine download failed with HTTP ${res.status}`);
    }
    let received = 0;
    const fileStream = createWriteStream(stagingFile, { mode: 0o600 });
    fileStream.on("error", () => {});
    const reader = res.body.getReader();
    try {
      while (true) {
        const { done, value } = await reader.read();
        if (done) break;
        const buf = Buffer.from(value);
        received += buf.byteLength;
        if (received > entry.sizeBytes) {
          await reader.cancel().catch(() => {});
          throw new Error(`Download exceeded declared size of ${entry.sizeBytes} bytes.`);
        }
        if (!fileStream.write(buf)) {
          await new Promise<void>((resolve, reject) => {
            const onDrain = () => {
              fileStream.off("error", onError);
              resolve();
            };
            const onError = (err: Error) => {
              fileStream.off("drain", onDrain);
              reject(err);
            };
            fileStream.once("drain", onDrain);
            fileStream.once("error", onError);
          });
        }
      }
      await new Promise<void>((resolve, reject) => {
        fileStream.once("error", reject);
        fileStream.end(() => resolve());
      });
    } catch (err) {
      await new Promise<void>((resolve) => {
        if (fileStream.closed) return resolve();
        fileStream.once("close", () => resolve());
        fileStream.destroy();
      });
      throw err;
    }
    return await installStagedArtifact(catalogRoot, entry, stagingFile);
  } finally {
    if (existsSync(stagingFile)) {
      rmSync(stagingFile, { force: true });
    }
  }
}

export function removeEngine(catalogRoot: string, id: string): boolean {
  assertSafeId(id);
  const dir = join(catalogRoot, id);
  if (!existsSync(dir)) return false;
  rmSync(dir, { recursive: true, force: true });
  return true;
}
