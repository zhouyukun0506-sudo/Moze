import { mkdirSync, mkdtempSync, readFileSync, rmSync, symlinkSync, writeFileSync } from "node:fs";
import { createServer, type Server } from "node:http";
import type { AddressInfo } from "node:net";
import { tmpdir } from "node:os";
import { join } from "node:path";
import { afterEach, describe, expect, it } from "vitest";
import { availableTools } from "../drivers/agents-catalog.ts";
import { catalogProfileFromEnv } from "../drivers/agents-catalog-profile.ts";
import { MOZE_VPS_SITE_TOOL_NAMES } from "../drivers/agents-moze-vps-tools.ts";
import { json, readBody } from "../harness/http.ts";
import { createMozeVpsSites } from "../moze-vps-sites.ts";
import type { RequestAuth } from "../request-auth.ts";
import { mozeVpsSitesRoutes, mozeVpsSiteToolRoute } from "./moze-vps-sites.ts";
import { dispatchRoutes } from "./table.ts";

const OWNER = { kind: "loopback", scopes: ["admin", "client"] } as unknown as RequestAuth;
const GUEST = { kind: "session", via: "cookie", scopes: ["client"], session: { id: "s1", email: "guest@acme.test" } } as unknown as RequestAuth;

const servers: Server[] = [];
const dirs: string[] = [];

afterEach(async () => {
  await Promise.all(servers.splice(0).map((server) => new Promise((done) => server.close(done))));
  for (const dir of dirs.splice(0)) rmSync(dir, { recursive: true, force: true });
});

async function createFakeVpsDaemon(expectedToken: string) {
  const seen: Array<{ method: string; url: string; auth: string; body: unknown }> = [];
  const server = createServer(async (req, res) => {
    const auth = req.headers.authorization ?? "";
    const raw = await readBody(req, 1024 * 1024).catch(() => undefined);
    seen.push({ method: req.method ?? "", url: req.url ?? "", auth, body: raw });
    if (auth !== `Bearer ${expectedToken}`) {
      return json(res, 401, { error: "Unauthorized" });
    }
    if (req.url === "/_moze_api/overview" && req.method === "GET") {
      return json(res, 200, {
        domain: "sites.example.test",
        host: { memTotalMb: 968, memAvailableMb: 420, memUsedMb: 548, swapTotalMb: 1024, swapUsedMb: 100, diskTotalGb: 15, diskAvailGb: 7, loadAvg: [0.1, 0.1, 0.1] },
        limits: { maxStaticSites: 20, maxDynamicSites: 10, maxRunningDynamic: 2, runningDynamicCount: 1 },
        sites: [{ slug: "demo", type: "static", title: "Demo", url: "https://sites.example.test/s/demo/", status: "active" }],
      });
    }
    if (req.url === "/_moze_api/sites/static" && req.method === "POST") {
      const b = raw as { slug: string; title?: string; files: unknown[] };
      return json(res, 200, { site: { slug: b.slug, type: "static", title: b.title ?? b.slug, url: `https://sites.example.test/s/${b.slug}/`, status: "active" } });
    }
    if (req.url === "/_moze_api/sites/dynamic" && req.method === "POST") {
      const b = raw as { slug: string; runtime: string; entry: string };
      return json(res, 200, { site: { slug: b.slug, type: "dynamic", runtime: b.runtime, entry: b.entry, url: `https://sites.example.test/app/${b.slug}/`, status: "running", rssMb: 28 } });
    }
    if (req.url === "/_moze_api/sites/api-app/action" && req.method === "POST") {
      return json(res, 200, { site: { slug: "api-app", type: "dynamic", status: "stopped" } });
    }
    if (req.url?.startsWith("/_moze_api/sites/api-app/logs") && req.method === "GET") {
      return json(res, 200, { slug: "api-app", logs: "listening on 21001" });
    }
    if (req.url === "/_moze_api/sites/api-app" && req.method === "DELETE") {
      return json(res, 200, { ok: true, deletedSlug: "api-app" });
    }
    return json(res, 404, { error: "Not found" });
  });
  servers.push(server);
  await new Promise<void>((done) => server.listen(0, "127.0.0.1", done));
  return { url: `http://127.0.0.1:${(server.address() as AddressInfo).port}`, seen };
}

async function createHarness(
  auth: RequestAuth = OWNER,
  allowedRoots?: () => Promise<{ roots: string[]; cwd: string | null }>,
) {
  const dir = mkdtempSync(join(tmpdir(), "moze-vps-sites-"));
  dirs.push(dir);
  const sites = createMozeVpsSites(dir);
  const routes = [mozeVpsSitesRoutes({ sites, on: () => true, ...(allowedRoots ? { allowedRoots } : {}) })];
  const server = createServer((req, res) => {
    const url = new URL(req.url ?? "/", "http://127.0.0.1");
    void dispatchRoutes(routes, { req, res, url, path: url.pathname, method: req.method ?? "GET", auth, json, readBody })
      .then((handled) => { if (!handled) json(res, 404, { error: "not routed" }); });
  });
  servers.push(server);
  await new Promise<void>((done) => server.listen(0, "127.0.0.1", done));
  const base = `http://127.0.0.1:${(server.address() as AddressInfo).port}`;
  const call = async (method: string, path: string, body?: unknown) => {
    const response = await fetch(`${base}${path}`, {
      method,
      ...(body === undefined ? {} : { headers: { "content-type": "application/json" }, body: JSON.stringify(body) }),
    });
    return { status: response.status, body: await response.json() as Record<string, any> };
  };
  return { dir, sites, call };
}

describe("moze vps sites", () => {
  it("mounts vps_site_* tools only when OMB_MOZE_VPS_SITES=1", () => {
    const enabled = availableTools(catalogProfileFromEnv({ OMB_MOZE_VPS_SITES: "1", OMB_BOT_ID: "b1" }))
      .map((t) => t.name)
      .filter((n) => MOZE_VPS_SITE_TOOL_NAMES.has(n))
      .sort();
    expect(enabled).toEqual([...MOZE_VPS_SITE_TOOL_NAMES].sort());

    const disabled = availableTools(catalogProfileFromEnv({ OMB_MOZE_VPS_SITES: "0", OMB_BOT_ID: "b1" }))
      .map((t) => t.name)
      .filter((n) => MOZE_VPS_SITE_TOOL_NAMES.has(n));
    expect(disabled).toEqual([]);
  });

  it("saves config without exposing token, proxies VPS REST calls, and enforces owner auth", async () => {
    const fakeVps = await createFakeVpsDaemon("secret-token-123");
    const { dir, call } = await createHarness(OWNER);

    expect((await call("GET", "/api/moze/vps-sites/config")).body.config.configured).toBe(false);
    expect((await call("PUT", "/api/moze/vps-sites/config", { endpoint: "http://example.com", token: "x" })).status).toBe(400);

    const saved = await call("PUT", "/api/moze/vps-sites/config", {
      endpoint: fakeVps.url,
      token: "secret-token-123",
      label: "Example VPS",
    });
    expect(saved.status).toBe(200);
    expect(saved.body.config).toMatchObject({ configured: true, endpoint: fakeVps.url, label: "Example VPS", hasToken: true });
    expect(JSON.stringify(saved.body)).not.toContain("secret-token-123");
    expect(readFileSync(join(dir, "moze-vps-sites.json"), "utf8")).toContain("secret-token-123");

    // Re-saving label without token preserves existing token
    const relabeled = await call("PUT", "/api/moze/vps-sites/config", { endpoint: fakeVps.url, label: "Tokyo Main" });
    expect(relabeled.status).toBe(200);
    expect(relabeled.body.config.label).toBe("Tokyo Main");

    const overview = await call("GET", "/api/moze/vps-sites/overview");
    expect(overview.status).toBe(200);
    expect(overview.body.host.memTotalMb).toBe(968);

    const pubStatic = await call("POST", "/api/moze/vps-sites/publish-static", {
      slug: "landing",
      files: { "index.html": "<h1>Hello</h1>" },
    });
    expect(pubStatic.status).toBe(200);
    expect(pubStatic.body.site.url).toBe("https://sites.example.test/s/landing/");

    const pubDyn = await call("POST", "/api/moze/vps-sites/publish-dynamic", {
      slug: "api-app",
      runtime: "node",
      entry: "server.mjs",
      files: { "server.mjs": "console.log('hi')" },
    });
    expect(pubDyn.status).toBe(200);
    expect(pubDyn.body.site.status).toBe("running");

    const stopped = await call("POST", "/api/moze/vps-sites/api-app/action", { action: "stop" });
    expect(stopped.status).toBe(200);
    expect(stopped.body.site.status).toBe("stopped");

    const logs = await call("GET", "/api/moze/vps-sites/api-app/logs?lines=50");
    expect(logs.status).toBe(200);
    expect(logs.body.logs).toContain("21001");

    const removed = await call("DELETE", "/api/moze/vps-sites/api-app");
    expect(removed.status).toBe(200);
    expect(removed.body.deletedSlug).toBe("api-app");

    const guest = await createHarness(GUEST);
    expect((await guest.call("GET", "/api/moze/vps-sites/config")).status).toBe(403);
  });

  it("blocks source_dir escapes outside bot workspace in internal tool route", async () => {
    const fakeVps = await createFakeVpsDaemon("tok");
    const root = mkdtempSync(join(tmpdir(), "moze-vps-ws-"));
    const outside = mkdtempSync(join(tmpdir(), "moze-vps-out-"));
    dirs.push(root, outside);
    writeFileSync(join(outside, "index.html"), "secret");
    mkdirSync(join(root, "dist"));
    writeFileSync(join(root, "dist", "index.html"), "<h1>Safe</h1>");

    const sites = createMozeVpsSites(root);
    sites.saveConfig({ endpoint: fakeVps.url, token: "tok" });

    let toolBody: unknown = {};
    const route = mozeVpsSiteToolRoute({
      sites,
      on: true,
      requireActive: () => {},
      allowedRoots: async () => ({ roots: [root], cwd: root }),
      read: async () => toolBody,
    });

    const server = createServer((req, res) => {
      const url = new URL(req.url ?? "/", "http://127.0.0.1");
      void dispatchRoutes([route], { req, res, url, path: url.pathname, method: req.method ?? "POST", auth: OWNER, json, readBody });
    });
    servers.push(server);
    await new Promise<void>((done) => server.listen(0, "127.0.0.1", done));
    const base = `http://127.0.0.1:${(server.address() as AddressInfo).port}`;

    toolBody = { slug: "escape", source_dir: outside };
    const blocked = await fetch(`${base}/api/internal/moze-vps-site/publish-static`, { method: "POST" });
    expect(blocked.status).toBe(403);

    toolBody = { slug: "safe", source_dir: "dist" };
    const allowed = await fetch(`${base}/api/internal/moze-vps-site/publish-static`, { method: "POST" });
    expect(allowed.status).toBe(200);
    expect((await allowed.json() as any).site.slug).toBe("safe");
  });

  it("requires a fresh token whenever the VPS endpoint changes", async () => {
    const vpsA = await createFakeVpsDaemon("token-a");
    const vpsB = await createFakeVpsDaemon("token-b");
    const { call } = await createHarness(OWNER);

    const first = await call("PUT", "/api/moze/vps-sites/config", {
      endpoint: vpsA.url,
      token: "token-a",
      label: "Server A",
    });
    expect(first.status).toBe(200);

    // Same endpoint without token preserves token-a.
    const sameHost = await call("PUT", "/api/moze/vps-sites/config", {
      endpoint: `${vpsA.url}/`,
      label: "Server A Updated",
    });
    expect(sameHost.status).toBe(200);

    // Different endpoint without token is rejected and never leaks token-a.
    const changedWithoutToken = await call("PUT", "/api/moze/vps-sites/config", {
      endpoint: vpsB.url,
      label: "Server B",
    });
    expect(changedWithoutToken.status).toBe(400);
    expect((await call("GET", "/api/moze/vps-sites/config")).body.config.endpoint).toBe(vpsA.url);
    expect(vpsB.seen).toHaveLength(0);

    // Different endpoint with a new token succeeds and authenticates to vpsB.
    const changedWithToken = await call("PUT", "/api/moze/vps-sites/config", {
      endpoint: vpsB.url,
      token: "token-b",
      label: "Server B",
    });
    expect(changedWithToken.status).toBe(200);
    const overview = await call("GET", "/api/moze/vps-sites/overview");
    expect(overview.status).toBe(200);
    expect(vpsB.seen.some((r) => r.auth === "Bearer token-b")).toBe(true);
  });

  it("excludes sensitive dotfiles, keys, and credentials during directory and inline publishing", async () => {
    const fakeVps = await createFakeVpsDaemon("tok-secret-check");
    const { dir, call } = await createHarness(OWNER, async () => ({ roots: [dir], cwd: dir }));
    const siteDir = join(dir, "public-site");
    mkdirSync(join(siteDir, ".ssh"), { recursive: true });
    mkdirSync(join(siteDir, "assets"), { recursive: true });
    writeFileSync(join(siteDir, "index.html"), "<h1>Safe Site</h1>");
    writeFileSync(join(siteDir, "assets", "app.js"), "console.log('ok');");
    writeFileSync(join(siteDir, ".env"), "DB_PASS=secret");
    writeFileSync(join(siteDir, ".env.production"), "API_KEY=secret");
    writeFileSync(join(siteDir, "private.key"), "PRIVATE KEY");
    writeFileSync(join(siteDir, "cert.pem"), "CERT");
    writeFileSync(join(siteDir, ".npmrc"), "//registry.npmjs.org/:_authToken=secret");
    writeFileSync(join(siteDir, "id_rsa"), "SSH KEY");
    writeFileSync(join(siteDir, "credentials.json"), "{\"secret\":true}");
    writeFileSync(join(siteDir, ".ssh", "config"), "Host *");

    await call("PUT", "/api/moze/vps-sites/config", {
      endpoint: fakeVps.url,
      token: "tok-secret-check",
    });

    const dirPublish = await call("POST", "/api/moze/vps-sites/publish-static", {
      slug: "clean-dir",
      sourceDir: "public-site",
    });
    expect(dirPublish.status).toBe(200);

    const staticPost = fakeVps.seen.find((r) => r.url === "/_moze_api/sites/static");
    const sentPaths = ((staticPost?.body as { files: Array<{ path: string }> })?.files ?? []).map((f) => f.path).sort();
    expect(sentPaths).toEqual(["assets/app.js", "index.html"]);

    const inlineEnv = await call("POST", "/api/moze/vps-sites/publish-static", {
      slug: "bad-inline-env",
      files: { ".env": "SECRET=1", "index.html": "<h1>Hi</h1>" },
    });
    expect(inlineEnv.status).toBe(400);

    const inlineKey = await call("POST", "/api/moze/vps-sites/publish-static", {
      slug: "bad-inline-key",
      files: { "tls/server.key": "KEY", "index.html": "<h1>Hi</h1>" },
    });
    expect(inlineKey.status).toBe(400);
  });

  it("rejects unsafe inline file paths and dynamic entries on the publish routes", async () => {
    const fakeVps = await createFakeVpsDaemon("tok");
    const { call } = await createHarness(OWNER);
    await call("PUT", "/api/moze/vps-sites/config", { endpoint: fakeVps.url, token: "tok" });

    for (const badEntry of ["../server.mjs", "/etc/passwd", "src\\server.mjs", "src/../server.mjs", "server file.mjs"]) {
      const res = await call("POST", "/api/moze/vps-sites/publish-dynamic", {
        slug: "bad-app",
        runtime: "node",
        entry: badEntry,
        files: { "server.mjs": "x" },
      });
      expect(res.status, badEntry).toBe(400);
    }
    const goodDynamic = await call("POST", "/api/moze/vps-sites/publish-dynamic", {
      slug: "good-app",
      runtime: "node",
      entry: "src/server.mjs",
      files: { "src/server.mjs": "x" },
    });
    expect(goodDynamic.status).toBe(200);

    const badStaticPayloads: unknown[] = [
      { "/etc/passwd": "x" },
      { "../escape.txt": "x" },
      { "a\\b.txt": "x" },
      { "a/../b.txt": "x" },
      [{ path: "index.html", content: "1" }, { path: "./index.html", content: "2" }],
    ];
    for (const files of badStaticPayloads) {
      const res = await call("POST", "/api/moze/vps-sites/publish-static", { slug: "bad-static", files });
      expect(res.status, JSON.stringify(files)).toBe(400);
    }
    expect(fakeVps.seen.filter((r) => r.url === "/_moze_api/sites/dynamic")).toHaveLength(1);
    expect(fakeVps.seen.filter((r) => r.url === "/_moze_api/sites/static")).toHaveLength(0);
  });

  it("requires an explicit workspace scope and blocks absolute, traversal, hidden and symlink source_dir reads", async () => {
    const fakeVps = await createFakeVpsDaemon("tok-scope");
    const root = mkdtempSync(join(tmpdir(), "moze-vps-root-"));
    const outside = mkdtempSync(join(tmpdir(), "moze-vps-outside-"));
    dirs.push(root, outside);
    writeFileSync(join(outside, "secret.txt"), "SECRET");
    mkdirSync(join(root, "site"));
    writeFileSync(join(root, "site", "index.html"), "<h1>Safe</h1>");
    mkdirSync(join(root, ".hidden"));
    writeFileSync(join(root, ".hidden", "secret.txt"), "SECRET");
    symlinkSync(outside, join(root, "escape-link"));

    const unscoped = await createHarness(OWNER);
    await unscoped.call("PUT", "/api/moze/vps-sites/config", { endpoint: fakeVps.url, token: "tok-scope" });
    const deniedUnscoped = await unscoped.call("POST", "/api/moze/vps-sites/publish-static", {
      slug: "unscoped", sourceDir: "site",
    });
    expect(deniedUnscoped.status).toBe(403);
    expect(fakeVps.seen.filter((r) => r.url === "/_moze_api/sites/static")).toHaveLength(0);

    const scoped = await createHarness(OWNER, async () => ({ roots: [root], cwd: root }));
    await scoped.call("PUT", "/api/moze/vps-sites/config", { endpoint: fakeVps.url, token: "tok-scope" });
    for (const bad of [
      join(root, "site"),
      "../" + outside.split("/").at(-1),
      "site/../.hidden",
      ".hidden",
      "escape-link",
      "site/../../outside",
    ]) {
      const res = await scoped.call("POST", "/api/moze/vps-sites/publish-static", {
        slug: "bad-source", sourceDir: bad,
      });
      expect(res.status, bad).toBeGreaterThanOrEqual(400);
    }
    expect(fakeVps.seen.filter((r) => r.url === "/_moze_api/sites/static")).toHaveLength(0);

    const good = await scoped.call("POST", "/api/moze/vps-sites/publish-static", {
      slug: "scoped-site", sourceDir: "site",
    });
    expect(good.status).toBe(200);
    const pub = fakeVps.seen.find((r) => r.url === "/_moze_api/sites/static");
    expect((pub?.body as { files: Array<{ path: string }> }).files.map((f) => f.path)).toEqual(["index.html"]);
  });
});
