import { createServer, type Server } from "node:http";
import type { IncomingMessage, ServerResponse } from "node:http";
import { existsSync, mkdtempSync, rmSync } from "node:fs";
import { tmpdir } from "node:os";
import { join } from "node:path";
import { afterAll, beforeAll, describe, expect, it, vi } from "vitest";

import { json, readBody } from "./harness/http.ts";
import { resolveRequestAuth, type RequestAuth } from "./request-auth.ts";
import { SessionRegistry } from "./sessions.ts";
import type { SmartTier } from "./smart-tier-router.ts";
import { HybridRagStore } from "./hybrid-rag.ts";
import { IuiPersistence } from "./iui-persistence.ts";
import { TurnUsageLedger } from "./cost-circuit-breaker.ts";
import { encryptOpEnvelope, type SyncOperation } from "./e2ee-oplog-sync.ts";
import { dispatchRoutes, type RouteContext } from "./routes/table.ts";
import { createMozePlatformV1Routes, type MozePlatformV1Handler } from "./routes/moze-platform-v1.ts";

const COOKIE_NAME = "omb_session_test_moze_v1";
const SYNC_KEY_HEX = "0123456789abcdef0123456789abcdef0123456789abcdef0123456789abcdef";
const SIGNING_KEY_HEX = "abcdef0123456789abcdef0123456789abcdef0123456789abcdef0123456789";
const LEAKED_SECRET = "sk-live9f8e7d6c5b4a3210fedcba9876543210";

describe("Moze platform v1 routes", () => {
  let dir: string;
  let sessions: SessionRegistry;
  let rag: HybridRagStore;
  let ledger: TurnUsageLedger;
  let iuiReader: IuiPersistence;
  let route: MozePlatformV1Handler;
  let server: Server;
  let baseUrl = "";
  let ownerToken = "";
  let clientToken = "";
  let classifierSpy: ReturnType<typeof vi.fn<(prompt: string) => Promise<{ tier: SmartTier; reason: string }>>>;

  beforeAll(async () => {
    dir = mkdtempSync(join(tmpdir(), "moze-v1-test-"));
    sessions = new SessionRegistry({ file: join(dir, "sessions.json") });

    const ownerPair = sessions.openPairing({ scopes: ["admin", "client"] });
    const ownerExchange = sessions.exchange({ code: ownerPair.code, label: "owner", source: "127.0.0.1" });
    if (!ownerExchange.ok) throw new Error(ownerExchange.error);
    ownerToken = ownerExchange.token;

    const clientPair = sessions.openPairing({ scopes: ["client"] });
    const clientExchange = sessions.exchange({ code: clientPair.code, label: "client", source: "127.0.0.1" });
    if (!clientExchange.ok) throw new Error(clientExchange.error);
    clientToken = clientExchange.token;

    rag = new HybridRagStore(dir);
    ledger = new TurnUsageLedger(join(dir, "usage-ledger.db"));
    iuiReader = new IuiPersistence(join(dir, "iui-state.db"));

    classifierSpy = vi.fn(async (_prompt: string) => ({ tier: "cloud_value" as SmartTier, reason: "classifier chose value tier" }));

    route = createMozePlatformV1Routes({
      dataDir: dir,
      sessions,
      sessionCookie: COOKIE_NAME,
      loopbackTrust: "owner",
      classifyWithModel: classifierSpy,
      stores: { rag, ledger },
    });

    server = createServer(async (req, res) => {
      try {
        const url = new URL(req.url ?? "/", `http://${req.headers.host ?? "127.0.0.1"}`);
        const gate = resolveRequestAuth(req, {
          sessions,
          cookieName: COOKIE_NAME,
          streamPath: "/api/events",
          url,
          loopbackTrust: "owner",
        });
        const auth = (gate.auth ?? null) as unknown as RequestAuth;
        const handled = await dispatchRoutes([route], {
          req,
          res,
          url,
          path: url.pathname,
          method: req.method ?? "GET",
          auth,
          json,
          readBody,
        });
        if (!handled && !res.writableEnded) json(res, 404, { error: "no route" });
      } catch (error) {
        if (!res.writableEnded) json(res, 500, { error: error instanceof Error ? error.message : String(error) });
      }
    });
    await new Promise<void>((resolve) => server.listen(0, "127.0.0.1", resolve));
    const address = server.address();
    if (!address || typeof address === "string") throw new Error("server did not bind a port");
    baseUrl = `http://127.0.0.1:${address.port}`;
  });

  afterAll(async () => {
    route.close();
    rag.close();
    ledger.close();
    iuiReader.close();
    if (server) await new Promise<void>((resolve) => server.close(() => resolve()));
    rmSync(dir, { recursive: true, force: true });
  });

  function api(
    method: string,
    path: string,
    body?: unknown,
    headers: Record<string, string> = { authorization: `Bearer ${ownerToken}` },
  ): Promise<{ status: number; body: any }> {
    return fetch(`${baseUrl}${path}`, {
      method,
      headers: body !== undefined
        ? { "content-type": "application/json", ...headers }
        : headers,
      ...(body !== undefined ? { body: JSON.stringify(body) } : {}),
    }).then(async (response) => ({ status: response.status, body: await response.json() }));
  }

  it("rejects unauthenticated callers with 401 and non-owner sessions with 403", async () => {
    const noAuthServer = createServer(async (req, res) => {
      const url = new URL(req.url ?? "/", `http://${req.headers.host ?? "127.0.0.1"}`);
      const gate = resolveRequestAuth(req, {
        sessions,
        cookieName: COOKIE_NAME,
        streamPath: "/api/events",
        url,
        loopbackTrust: "owner",
      });
      if (!gate.auth) return json(res, gate.status, { error: gate.error });
      await route({ req, res, url, path: url.pathname, method: req.method ?? "GET", auth: gate.auth, json, readBody } as RouteContext);
    });
    await new Promise<void>((resolve) => noAuthServer.listen(0, "127.0.0.1", resolve));
    const addr = noAuthServer.address();
    const altBase = `http://127.0.0.1:${typeof addr === "object" && addr ? addr.port : 0}`;

    try {
      const revoked = await fetch(`${altBase}/api/moze/v1/capabilities`, {
        headers: { authorization: "Bearer omb_sess_revoked_or_unknown" },
      });
      expect(revoked.status).toBe(401);

      const browserCrossSite = await fetch(`${altBase}/api/moze/v1/capabilities`, {
        headers: { host: "localhost", "sec-fetch-site": "cross-site" },
      });
      expect(browserCrossSite.status).toBe(401);
    } finally {
      await new Promise<void>((resolve) => noAuthServer.close(() => resolve()));
    }

    const directRoute = createMozePlatformV1Routes({ dataDir: dir });
    const MOZE_URL = "/api/moze/v1";
    let statusSeen = 0;
    let payloadSeen: any;
    const fakeCtx = (auth: unknown): RouteContext => ({
      req: { method: "GET", headers: {} } as unknown as IncomingMessage,
      res: { setHeader() {} } as unknown as ServerResponse,
      url: new URL(`${MOZE_URL}/capabilities`, "http://localhost"),
      path: `${MOZE_URL}/capabilities`,
      method: "GET",
      auth: auth as RequestAuth,
      json: (_res, status, body) => {
        statusSeen = status;
        payloadSeen = body;
      },
      readBody,
    });

    expect(await directRoute(fakeCtx(null))).toBeUndefined();
    expect(statusSeen).toBe(401);
    expect(payloadSeen.ok).toBe(false);

    const memberAuth = {
      kind: "session",
      scopes: ["admin"],
      session: { id: "s1", scopes: ["admin"], teamRole: "member" },
    };
    await directRoute(fakeCtx(memberAuth));
    expect(statusSeen).toBe(403);

    const roleMemberAuth = {
      kind: "session",
      scopes: ["admin"],
      session: { id: "s2", scopes: ["admin"], role: "member" },
    };
    await directRoute(fakeCtx(roleMemberAuth));
    expect(statusSeen).toBe(403);

    const ownerRoleAuth = {
      kind: "session",
      scopes: ["admin"],
      session: { id: "s3", scopes: ["admin"], teamRole: "owner" },
    };
    await directRoute(fakeCtx(ownerRoleAuth));
    expect(statusSeen).toBe(200);

    directRoute.close();

    const overHttpRevoked = await api("GET", "/api/moze/v1/capabilities", undefined, {
      authorization: "Bearer omb_sess_expired",
    });
    expect(overHttpRevoked.status).toBe(401);

    const overHttpClient = await api("GET", "/api/moze/v1/capabilities", undefined, {
      authorization: `Bearer ${clientToken}`,
    });
    expect(overHttpClient.status).toBe(403);
  });

  it("reports truthful dynamic capabilities for 0.9.0 / 0.9.5 / 1.0.0", async () => {
    const res = await api("GET", "/api/moze/v1/capabilities");
    expect(res.status).toBe(200);
    expect(res.body.ok).toBe(true);
    expect(res.body.protocolVersion).toBe("1.0.0");
    expect(res.body.appVersion).toBe("1.0.0");
    expect(res.body.serverVersion).toBe("0.1.184");
    expect(res.body.capabilities).toEqual({
      worktreeSandbox: false,
      hybridRag: false,
      skillBurgerPackage: true,
      iuiPersistence: true,
      smartTierRouter: true,
      costCircuitBreaker: false,
      macosSeatbelt: false,
      credentialProxy: false,
      e2eeSync: false,
      engineCatalog: false,
      workbenchCoordinate: false,
    });
    expect(res.body.capabilityDetails.engineCatalog.status).toBe("placeholder");
    expect(res.body.capabilityDetails.smartTierRouter.status).toBe("wired");
    expect(res.body.releases["0.9.0"].length).toBeGreaterThan(0);
    expect(res.body.releases["0.9.5"].length).toBeGreaterThan(0);
    expect(res.body.releases["1.0.0"]).toEqual(["e2eeSync", "engineCatalog"]);
  });

  it("classifies prompts and honors incognitoLocalOnly over the model classifier", async () => {
    classifierSpy.mockClear();
    const normal = await api("POST", "/api/moze/v1/router/classify", {
      prompt: "Write a python script to parse logs",
    });
    expect(normal.status).toBe(200);
    expect(normal.body.decision.tier).toBe("cloud_value");
    expect(normal.body.decision.reason).toContain("model_classifier");
    expect(classifierSpy).toHaveBeenCalledTimes(1);

    const incognito = await api("POST", "/api/moze/v1/router/classify", {
      prompt: "drop table production database then deploy",
      incognitoLocalOnly: true,
    });
    expect(incognito.status).toBe(200);
    expect(incognito.body.decision.tier).toBe("local_free");
    expect(incognito.body.decision.reason).toContain("incognito_local_only");
    expect(classifierSpy).toHaveBeenCalledTimes(1);

    const missing = await api("POST", "/api/moze/v1/router/classify", { prompt: "" });
    expect(missing.status).toBe(400);
  });

  it("returns usage ledger summary with totals and tier breakdown", async () => {
    ledger.recordUsage({ tier: "local_free", turnId: "turn-local", inputTokens: 2_000, outputTokens: 1_000 });
    ledger.recordUsage({ tier: "cloud_value", turnId: "turn-cloud", usd: 0.25, inputTokens: 100, outputTokens: 50 });

    const res = await api("GET", "/api/moze/v1/usage/summary");
    expect(res.status).toBe(200);
    expect(res.body.totalUsd).toBeCloseTo(0.25, 6);
    expect(res.body.localSavedUsd).toBeGreaterThan(0);
    expect(res.body.byTier.local_free.count).toBe(1);
    expect(res.body.byTier.local_free.localSavedUsd).toBeGreaterThan(0);
    expect(res.body.byTier.cloud_value.usd).toBeCloseTo(0.25, 6);
    expect(res.body.byTier.flagship_council.count).toBe(0);
    expect(existsSync(join(dir, "usage-ledger.db"))).toBe(true);
  });

  it("searches hybrid RAG while excluding incognito/private threads and roots", async () => {
    await rag.upsertChunks([
      { chunkId: "c-keep", content: "quartzfalcon hybrid search public notes", threadId: "thread-public", path: "/workspace/public/a.md" },
      { chunkId: "c-thread-excluded", content: "quartzfalcon thread secret notes", threadId: "thread-private", path: "/workspace/public/b.md" },
      { chunkId: "c-root-excluded", content: "quartzfalcon root secret notes", threadId: "thread-other", path: "/workspace/private/c.md" },
    ]);

    const all = await api("POST", "/api/moze/v1/rag/search", { query: "quartzfalcon", topK: 10 });
    expect(all.status).toBe(200);
    expect(all.body.hits.map((h: { chunkId: string }) => h.chunkId).sort()).toEqual([
      "c-keep",
      "c-root-excluded",
      "c-thread-excluded",
    ]);

    const filtered = await api("POST", "/api/moze/v1/rag/search", {
      query: "quartzfalcon",
      topK: 10,
      excludedThreadIds: ["thread-private"],
      excludedRoots: ["/workspace/private"],
    });
    expect(filtered.status).toBe(200);
    expect(filtered.body.hits.map((h: { chunkId: string }) => h.chunkId)).toEqual(["c-keep"]);
    expect(existsSync(join(dir, "rag-index.db"))).toBe(true);
  });

  it("persists IUI blocks with CAS conflict protection and idempotent meeting commitments", async () => {
    const create = await api("POST", "/api/moze/v1/iui/blocks", {
      blockId: "meeting-block-1",
      kind: "meeting-notes",
      title: "Weekly sync",
      state: {
        actionItems: [
          { id: "act-1", text: "Ship release notes", owner: "me", checked: true },
          { id: "act-2", text: "Review follow-up PR", owner: "waiting", due: "2026-12-30", checked: true },
          { id: "act-3", text: "Unrelated owner task", owner: "bob" },
          { id: "act-4", text: "Unchecked item", owner: "me", checked: false },
        ],
      },
    });
    expect(create.status).toBe(200);
    expect(create.body.revision).toBe(1);
    expect(existsSync(join(dir, "iui-state.db"))).toBe(true);

    const fetched = await api("GET", "/api/moze/v1/iui/blocks/meeting-block-1");
    expect(fetched.status).toBe(200);
    expect(fetched.body.block.title).toBe("Weekly sync");
    expect(fetched.body.block.revision).toBe(1);

    const casOk = await api("POST", "/api/moze/v1/iui/blocks", {
      blockId: "meeting-block-1",
      expectedRevision: 1,
      state: {
        actionItems: [
          { id: "act-1", text: "Ship release notes v2", owner: "me", checked: true },
          { id: "act-2", text: "Review follow-up PR", owner: "waiting", due: "2026-12-30", checked: true },
        ],
      },
    });
    expect(casOk.status).toBe(200);
    expect(casOk.body.revision).toBe(2);

    const casStale = await api("POST", "/api/moze/v1/iui/blocks", {
      blockId: "meeting-block-1",
      expectedRevision: 1,
      state: { actionItems: [] },
    });
    expect(casStale.status).toBe(409);
    expect(casStale.body.conflict).toBe(true);
    expect(casStale.body.currentRevision).toBe(2);

    const afterConflict = await api("GET", "/api/moze/v1/iui/blocks/meeting-block-1");
    expect(afterConflict.body.block.revision).toBe(2);
    expect(afterConflict.body.block.state.actionItems).toHaveLength(2);

    const missing = await api("GET", "/api/moze/v1/iui/blocks/does-not-exist");
    expect(missing.status).toBe(404);

    const firstCommit = await api("POST", "/api/moze/v1/iui/meetings/meeting-block-1/commit", {});
    expect(firstCommit.status).toBe(200);
    expect(firstCommit.body.count).toBe(2);
    expect(firstCommit.body.ids.sort()).toEqual(["act-1", "act-2"]);
    const act1 = firstCommit.body.records.find((r: { id: string }) => r.id === "act-1");
    const act2 = firstCommit.body.records.find((r: { id: string }) => r.id === "act-2");
    expect(act1.kind).toBe("todo");
    expect(act1.text).toBe("Ship release notes v2");
    expect(act2.kind).toBe("followup");

    const secondCommit = await api("POST", "/api/moze/v1/iui/meetings/meeting-block-1/commit", {});
    expect(secondCommit.status).toBe(200);
    expect(secondCommit.body.ids.sort()).toEqual(["act-1", "act-2"]);
    expect(iuiReader.listCommitments({ blockId: "meeting-block-1" })).toHaveLength(2);

    const filteredCommit = await api("POST", "/api/moze/v1/iui/meetings/meeting-block-1/commit", {
      ownerFilter: "me",
      items: [{ id: "act-9", text: "Explicit owner-filtered item", owner: "me", done: true }],
    });
    expect(filteredCommit.status).toBe(200);
    expect(filteredCommit.body.ids).toEqual(["act-9"]);
  });

  it("exports secret-scrubbed Skill Burger packages and verifies imports", async () => {
    const workflow = {
      version: 1,
      summary: "Fetch repo issues and post a digest",
      args: {
        repo: { default: "openmuas/moze", label: "Repository" },
        api_token: { default: LEAKED_SECRET, label: "API token" },
      },
      steps: [
        { id: "notify", label: "Send webhook", kind: "shell", run: `curl -H "Authorization: Bearer ${LEAKED_SECRET}" https://example.com/hook` },
      ],
    };

    const exported = await api("POST", "/api/moze/v1/skill-burger/export", {
      workflow,
      author: "Ethan",
      signingKeyHex: SIGNING_KEY_HEX,
    });
    expect(exported.status).toBe(200);
    const pkg = exported.body.package;
    expect(pkg.format).toBe("skill-burger-package");
    expect(exported.body.serialized).not.toContain(LEAKED_SECRET);
    expect(JSON.stringify(pkg)).not.toContain(LEAKED_SECRET);
    expect(pkg.workflow.args).not.toHaveProperty("api_token");
    expect(pkg.workflow.args.repo.default).toBe("openmuas/moze");

    const imported = await api("POST", "/api/moze/v1/skill-burger/import", {
      package: pkg,
      verifyKeyHex: SIGNING_KEY_HEX,
    });
    expect(imported.status).toBe(200);
    expect(imported.body.workflow.summary).toBe("Fetch repo issues and post a digest");
    expect(imported.body.inputs.map((f: { name: string }) => f.name)).toEqual(["repo"]);

    const wrongKey = await api("POST", "/api/moze/v1/skill-burger/import", {
      package: pkg,
      verifyKeyHex: SYNC_KEY_HEX,
    });
    expect(wrongKey.status).toBe(400);
    expect(wrongKey.body.ok).toBe(false);

    const tampered = structuredClone(pkg);
    tampered.workflow.summary = "tampered summary";
    const badImport = await api("POST", "/api/moze/v1/skill-burger/import", { package: tampered });
    expect(badImport.status).toBe(400);
    expect(badImport.body.error).toMatch(/hash/i);
  });

  it("returns default engine catalog and installed inventory", async () => {
    const res = await api("GET", "/api/moze/v1/engines/catalog");
    expect(res.status).toBe(200);
    expect(Array.isArray(res.body.catalog)).toBe(true);
    expect(res.body.catalog.map((entry: { id: string }) => entry.id)).toContain("codex-cli");
    expect(res.body.catalog[0].sha256).toMatch(/^[0-9a-f]{64}$/);
    expect(Array.isArray(res.body.installedInventory)).toBe(true);
  });

  it("merges and materializes plain and E2EE-encrypted CRDT op logs", async () => {
    const op = (partial: Partial<SyncOperation> & Pick<SyncOperation, "opId" | "entityId">): SyncOperation => ({
      deviceId: "device-local",
      lamportClock: 1,
      entityKind: "todo",
      action: "upsert",
      payload: { text: "task" },
      updatedAtMs: 1_000,
      ...partial,
    });

    const local1 = op({ opId: "op-1", entityId: "item-1", lamportClock: 1, payload: { text: "old text" } });
    const remote1 = op({
      opId: "op-2",
      deviceId: "device-remote",
      entityId: "item-1",
      lamportClock: 2,
      updatedAtMs: 2_000,
      payload: { text: "winner text" },
    });
    const local2 = op({ opId: "op-3", entityId: "item-2", lamportClock: 1, payload: { text: "to be deleted" } });
    const remoteDelete = op({
      opId: "op-4",
      deviceId: "device-remote",
      entityId: "item-2",
      action: "delete",
      lamportClock: 5,
      updatedAtMs: 5_000,
      payload: null,
    });
    const encryptedDelete = encryptOpEnvelope(remoteDelete, SYNC_KEY_HEX);

    const res = await api("POST", "/api/moze/v1/sync/merge", {
      localOps: [local1, local2],
      remoteOps: [remote1, local1],
      remoteEnvelopes: [encryptedDelete],
      keyHex: SYNC_KEY_HEX,
    });
    expect(res.status).toBe(200);
    expect(res.body.ok).toBe(true);
    expect(res.body.ops).toHaveLength(4);
    expect(res.body.compacted).toHaveLength(2);
    expect(res.body.entities["todo:item-1"].payload.text).toBe("winner text");
    expect(res.body.entities["todo:item-2"]).toBeUndefined();
    expect(res.body.tombstones["todo:item-2"].opId).toBe("op-4");
    expect(res.body.state.tombstones["todo:item-2"]).toBeDefined();

    const badCipher = await api("POST", "/api/moze/v1/sync/merge", {
      remoteEnvelopes: [encryptedDelete],
      keyHex: "f".repeat(64),
    });
    expect(badCipher.status).toBe(400);
    expect(badCipher.body.ok).toBe(false);

    const nonMoze = await api("GET", "/api/moze/not-v1/capabilities");
    expect(nonMoze.status).toBe(404);
  });
});
