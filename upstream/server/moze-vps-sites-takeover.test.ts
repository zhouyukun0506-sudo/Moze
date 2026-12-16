import { mkdirSync, mkdtempSync, rmSync, truncateSync, writeFileSync } from "node:fs";
import { createServer, type Server } from "node:http";
import type { AddressInfo } from "node:net";
import { tmpdir } from "node:os";
import { join } from "node:path";
import { afterEach, describe, expect, it } from "vitest";
import {
  collectDirectoryFiles,
  createMozeVpsSites,
  isSafeSiteEntry,
  resolveSiteFiles,
  validateSiteEntry,
  VpsSitesError,
} from "./moze-vps-sites.ts";

const MB = 1024 * 1024;
const LIMIT_BYTES = 20 * MB;
const dirs: string[] = [];
const servers: Server[] = [];

afterEach(async () => {
  await Promise.all(servers.splice(0).map((server) => new Promise((done) => server.close(done))));
  for (const dir of dirs.splice(0)) rmSync(dir, { recursive: true, force: true });
});

function tempDir(prefix = "moze-vps-takeover-") {
  const dir = mkdtempSync(join(tmpdir(), prefix));
  dirs.push(dir);
  return dir;
}

function listen(server: Server): Promise<void> {
  servers.push(server);
  return new Promise<void>((done) => server.listen(0, "127.0.0.1", done));
}

function errorStatus(fn: () => unknown) {
  try { fn(); } catch (error) { return error instanceof VpsSitesError ? error.status : 0; }
  return 200;
}

describe("collectDirectoryFiles safety", () => {
  it("skips hidden directories and files plus sensitive files at any depth", () => {
    const dir = tempDir();
    const site = join(dir, "site");
    mkdirSync(join(site, "assets"), { recursive: true });
    mkdirSync(join(site, "nested", ".local"), { recursive: true });
    mkdirSync(join(site, ".config"), { recursive: true });
    mkdirSync(join(site, ".cache"), { recursive: true });
    mkdirSync(join(site, ".ssh"), { recursive: true });
    writeFileSync(join(site, "index.html"), "<h1>Safe</h1>");
    writeFileSync(join(site, "assets", "app.js"), "console.log('ok');");
    writeFileSync(join(site, "assets", ".hidden"), "secret");
    writeFileSync(join(site, "nested", ".local", "state.json"), "{\"secret\":true}");
    writeFileSync(join(site, ".config", "settings.json"), "{\"token\":\"secret\"}");
    writeFileSync(join(site, ".cache", "token"), "secret");
    writeFileSync(join(site, ".ssh", "config"), "Host *");
    writeFileSync(join(site, ".env"), "DB_PASS=secret");
    writeFileSync(join(site, ".env.production"), "API_KEY=secret");
    writeFileSync(join(site, ".hidden-top"), "secret");
    writeFileSync(join(site, "private.key"), "PRIVATE KEY");
    writeFileSync(join(site, "credentials.json"), "{\"secret\":true}");

    expect(collectDirectoryFiles(site).map(({ path }) => path).sort()).toEqual(["assets/app.js", "index.html"]);
  });

  it("rejects a single file over 20 MB from its stat size without reading it", () => {
    const dir = tempDir();
    const site = join(dir, "site");
    mkdirSync(site);
    writeFileSync(join(site, "index.html"), "ok");
    const big = join(site, "big.bin");
    writeFileSync(big, "");
    truncateSync(big, LIMIT_BYTES + 1);

    try {
      collectDirectoryFiles(site);
      throw new Error("expected collectDirectoryFiles to reject");
    } catch (error) {
      expect(error).toBeInstanceOf(VpsSitesError);
      expect((error as VpsSitesError).status).toBe(413);
      expect((error as Error).message).toMatch(/big\.bin/);
      expect((error as Error).message).toMatch(/20 MB/);
    }
  });

  it("rejects a directory whose combined file sizes exceed 20 MB before reading the overflowing file", () => {
    const dir = tempDir();
    const site = join(dir, "site");
    mkdirSync(site);
    writeFileSync(join(site, "a.bin"), "");
    truncateSync(join(site, "a.bin"), 11 * MB);
    writeFileSync(join(site, "b.bin"), "");
    truncateSync(join(site, "b.bin"), 11 * MB);

    try {
      collectDirectoryFiles(site);
      throw new Error("expected collectDirectoryFiles to reject");
    } catch (error) {
      expect(error).toBeInstanceOf(VpsSitesError);
      expect((error as VpsSitesError).status).toBe(413);
      expect((error as Error).message).toMatch(/Site directory exceeds 20 MB/);
    }
  });
});

describe("resolveSiteFiles validation", () => {
  it("normalizes safe relative paths and rejects absolute, traversal, backslash, null, and non-relative paths", () => {
    const normalized = resolveSiteFiles({ files: { "./index.html": "hi", "assets//app.js": "js" } });
    expect(normalized.map(({ path }) => path).sort()).toEqual(["assets/app.js", "index.html"]);
    expect(resolveSiteFiles({ files: [{ path: "./notes/readme.md", content: "hello" }] })).toEqual([
      { path: "notes/readme.md", contentBase64: Buffer.from("hello", "utf8").toString("base64") },
    ]);

    const badPaths = [
      "/etc/passwd",
      "../secret.txt",
      "a/../../b.txt",
      "a/..",
      "a\\b.txt",
      "index\u0000.html",
      "C:/windows.txt",
      "C:\\windows.txt",
      "dir/",
      ".",
    ];
    for (const bad of badPaths) {
      expect(() => resolveSiteFiles({ files: { [bad]: "x" } }), bad).toThrow(VpsSitesError);
      expect(() => resolveSiteFiles({ files: [{ path: bad, content: "x" }] }), `array:${bad}`).toThrow(VpsSitesError);
    }
  });

  it("rejects duplicate normalized paths in both object and array forms", () => {
    expect(() => resolveSiteFiles({ files: [{ path: "index.html", content: "a" }, { path: "./index.html", content: "b" }] })).toThrow(/duplicate/i);
    expect(() => resolveSiteFiles({ files: { "assets/app.js": "1", "assets//app.js": "2" } })).toThrow(/duplicate/i);
    expect(() => resolveSiteFiles({ files: [{ path: "a/b.txt", content: "1" }, { path: "a/./b.txt", content: "2" }] })).toThrow(/duplicate/i);
  });

  it("rejects more than 350 files", () => {
    const manyMap = Object.fromEntries(Array.from({ length: 351 }, (_, index) => [`f${index}.txt`, "x"]));
    expect(errorStatus(() => resolveSiteFiles({ files: manyMap }))).toBe(400);
    const manyArray = Array.from({ length: 351 }, (_, index) => ({ path: `f${index}.txt`, content: "x" }));
    expect(errorStatus(() => resolveSiteFiles({ files: manyArray }))).toBe(400);
  });

  it("rejects total decoded content over 20 MB for content, contentBase64, and object maps", () => {
    const tooBig = "a".repeat(LIMIT_BYTES + 1);
    expect(errorStatus(() => resolveSiteFiles({ files: { "big.txt": tooBig } }))).toBe(413);
    expect(errorStatus(() => resolveSiteFiles({ files: [{ path: "big.txt", content: tooBig }] }))).toBe(413);
    const bigBase64 = Buffer.alloc(LIMIT_BYTES + 1).toString("base64");
    expect(errorStatus(() => resolveSiteFiles({ files: [{ path: "big.bin", contentBase64: bigBase64 }] }))).toBe(413);
  });

  it("keeps rejecting sensitive inline files", () => {
    expect(errorStatus(() => resolveSiteFiles({ files: { ".env": "SECRET=1" } }))).toBe(400);
    expect(errorStatus(() => resolveSiteFiles({ files: { "tls/server.key": "KEY" } }))).toBe(400);
  });
});

describe("dynamic publish entry validation", () => {
  it("accepts safe relative entries inside the site root and rejects escapes or unsafe characters", () => {
    expect(validateSiteEntry("server.mjs")).toBe("server.mjs");
    expect(validateSiteEntry("src/server/index.mjs")).toBe("src/server/index.mjs");
    expect(isSafeSiteEntry("app_v2.py")).toBe(true);
    const badEntries = [
      "../server.mjs",
      "/etc/passwd",
      "src/../server.mjs",
      "src/./server.mjs",
      "src//server.mjs",
      "src\\server.mjs",
      "server file.mjs",
      "C:/server.mjs",
      "server.mjs\u0000",
      "",
      "a".repeat(201),
    ];
    for (const bad of badEntries) {
      expect(isSafeSiteEntry(bad), bad).toBe(false);
      expect(() => validateSiteEntry(bad), bad).toThrow(VpsSitesError);
    }
  });

  it("rejects an unsafe entry before calling the VPS", async () => {
    const dir = tempDir();
    const sites = createMozeVpsSites(dir);
    await expect(sites.publishDynamic({
      slug: "bad-app", runtime: "node", entry: "../server.mjs", files: [],
    })).rejects.toMatchObject({ status: 400 });
  });
});

describe("callVps redirect handling", () => {
  it("refuses VPS redirects so the bearer token is never sent to a redirect target", async () => {
    const dir = tempDir();
    const targetSeen: string[] = [];
    const target = createServer((req, res) => {
      targetSeen.push(`${req.method} ${req.url} ${req.headers.authorization ?? ""}`);
      res.writeHead(200, { "content-type": "application/json" });
      res.end(JSON.stringify({ ok: true }));
    });
    await listen(target);
    const targetPort = (target.address() as AddressInfo).port;
    const redirector = createServer((_req, res) => {
      res.writeHead(307, { location: `http://127.0.0.1:${targetPort}/stolen` });
      res.end();
    });
    await listen(redirector);
    const redirectorUrl = `http://127.0.0.1:${(redirector.address() as AddressInfo).port}`;

    const sites = createMozeVpsSites(dir);
    sites.saveConfig({ endpoint: redirectorUrl, token: "secret-token-123", label: "Redirect test" });
    await expect(sites.overview()).rejects.toMatchObject({ status: 502 });
    expect(targetSeen).toEqual([]);
  });
});
