import { spawn } from "node:child_process";
import { once } from "node:events";
import { existsSync, mkdtempSync, readFileSync, rmSync, writeFileSync } from "node:fs";
import { tmpdir } from "node:os";
import { join } from "node:path";
import { pathToFileURL } from "node:url";
import { afterAll, beforeAll, describe, expect, it } from "vitest";
import { LOGINS_FILE, LOGINS_KEY_FILE, VaultLockedError, VaultStore } from "./vault-store.ts";

describe("Audit rework P0/P1 CI gates", () => {
  let fixture: { info: { url: string; dataDir: string }; child: any; close: () => Promise<void> };
  let controlMod: any;
  let base = "";

  const api = async (path: string, body?: unknown, method = body ? "POST" : "GET") => {
    const res = await fetch(new URL(path, base), {
      method,
      headers: {
        "content-type": "application/json",
        origin: new URL(base).origin,
      },
      body: body !== undefined ? JSON.stringify(body) : undefined,
      signal: AbortSignal.timeout(20_000),
    });
    const data = await res.json().catch(() => ({})) as Record<string, any>;
    return { status: res.status, data };
  };

  beforeAll(async () => {
    controlMod = await import(pathToFileURL(join(process.cwd(), "scripts/control-omb.ts")).href);
    fixture = await controlMod.launchVerificationServer();
    base = fixture.info.url;
  }, 30_000);

  afterAll(async () => {
    await fixture?.close();
  });

  it("P0-1: PATCH /api/bots/:id/tasks/:tid persists pin, archive, rename, and rejects unknown fields", async () => {
    const bot = (await api("/api/bots", { name: "TaskPatchBot" })).data.bot;
    const baseBot = `/api/bots/${bot.id}`;
    const created = await api(`${baseBot}/tasks`, { title: "Initial" });
    expect(created.status).toBe(201);
    const tid = created.data.task.threadId as string;

    const pin = await api(`${baseBot}/tasks/${tid}`, { pinned: true }, "PATCH");
    expect(pin.status).toBe(200);
    let refreshed = (await api(`${baseBot}?messages=0`)).data.bot.tasks.find((t: any) => t.threadId === tid);
    expect(refreshed.pinned).toBe(true);

    const rename = await api(`${baseBot}/tasks/${tid}`, { title: "Renamed" }, "PATCH");
    expect(rename.status).toBe(200);
    refreshed = (await api(`${baseBot}?messages=0`)).data.bot.tasks.find((t: any) => t.threadId === tid);
    expect(refreshed.title).toBe("Renamed");

    const archiveAt = Date.now();
    const archive = await api(`${baseBot}/tasks/${tid}`, { archivedAt: archiveAt }, "PATCH");
    expect(archive.status).toBe(200);
    refreshed = (await api(`${baseBot}?messages=0`)).data.bot.tasks.find((t: any) => t.threadId === tid);
    expect(refreshed.archivedAt).toBe(archiveAt);

    const unarchive = await api(`${baseBot}/tasks/${tid}`, { archivedAt: null, pinned: false }, "PATCH");
    expect(unarchive.status).toBe(200);
    refreshed = (await api(`${baseBot}?messages=0`)).data.bot.tasks.find((t: any) => t.threadId === tid);
    expect(refreshed.archivedAt).toBeUndefined();
    expect(Boolean(refreshed.pinned)).toBe(false);

    const bad = await api(`${baseBot}/tasks/${tid}`, { unknownAuditField: 123 }, "PATCH");
    expect(bad.status).toBe(400);
  });

  it("P0-02/P0-03: fork and double-fork inherit incognito/expiresAt and expire with parent; turning private off never restores old private text", async () => {
    const bot = (await api("/api/bots", { name: "ForkPrivacyBot" })).data.bot;
    const baseBot = `/api/bots/${bot.id}`;

    // P0-03: private -> send English+Chinese -> turn OFF -> old English+Chinese STILL 0; new ordinary hits 1.
    const priv = await api(`${baseBot}/tasks`, { title: "OffTest", incognito: { localOnly: false } });
    expect(priv.status).toBe(201);
    const ptid = priv.data.task.threadId as string;
    await api(`${baseBot}/messages`, { threadId: ptid, mode: "chat", sendId: "auditoffpriv2026a", text: "permhiddenblueberry 永久隐藏蓝莓" });
    await new Promise((r) => setTimeout(r, 1200));

    for (const q of ["permhiddenblueberry", "永久隐藏蓝莓"]) {
      expect((await api(`/api/search?q=${encodeURIComponent(q)}`)).data.hits.filter((h: any) => h.threadId === ptid).length).toBe(0);
    }

    const turnedOff = await api(`${baseBot}/tasks/${ptid}`, { incognito: null }, "PATCH");
    expect(turnedOff.status).toBe(200);
    expect(Boolean(turnedOff.data.task.incognito)).toBe(false);
    for (const q of ["permhiddenblueberry", "永久隐藏蓝莓"]) {
      expect((await api(`/api/search?q=${encodeURIComponent(q)}`)).data.hits.filter((h: any) => h.threadId === ptid).length).toBe(0);
    }

    await api(`${baseBot}/messages`, { threadId: ptid, mode: "chat", sendId: "auditnewpublic2026a", text: "freshpublicpapaya 新普通木瓜" });
    await new Promise((r) => setTimeout(r, 1200));
    expect((await api("/api/search?q=freshpublicpapaya")).data.hits.filter((h: any) => h.threadId === ptid).length).toBe(1);
    expect((await api("/api/search?q=permhiddenblueberry")).data.hits.filter((h: any) => h.threadId === ptid).length).toBe(0);

    // P0-02: fork + double fork inherit incognito and expire together.
    const parent = await api(`${baseBot}/tasks`, { title: "TempParent", incognito: { ttlMs: 3600 } });
    const parentId = parent.data.task.threadId as string;
    await api(`${baseBot}/messages`, { threadId: parentId, mode: "chat", sendId: "auditforkparent2026", text: "forkmangosecret 芒果隐私分叉" });
    await new Promise((r) => setTimeout(r, 1100));

    const fork1 = await api(`${baseBot}/tasks/${parentId}/forks`, { latest: true, title: "Fork1" });
    expect(fork1.status).toBe(201);
    expect(Boolean(fork1.data.task.incognito)).toBe(true);
    expect(fork1.data.task.incognito.expiresAt).toBe(parent.data.task.incognito.expiresAt);
    const fork1Id = fork1.data.task.threadId as string;

    const fork2 = await api(`${baseBot}/tasks/${fork1Id}/forks`, { latest: true, title: "Fork2" });
    expect(fork2.status).toBe(201);
    expect(fork2.data.task.incognito.expiresAt).toBe(parent.data.task.incognito.expiresAt);
    const fork2Id = fork2.data.task.threadId as string;

    for (const q of ["forkmangosecret", "芒果隐私分叉"]) {
      const s = await api(`/api/search?q=${encodeURIComponent(q)}`);
      expect(s.data.hits.filter((h: any) => [parentId, fork1Id, fork2Id].includes(h.threadId)).length).toBe(0);
    }

    await new Promise((r) => setTimeout(r, 3800));
    expect((await api(`/api/threads/${parentId}/messages`)).status).toBe(404);
    expect((await api(`/api/threads/${fork1Id}/messages`)).status).toBe(404);
    expect((await api(`/api/threads/${fork2Id}/messages`)).status).toBe(404);
  });

  it("P0-2/P0-3/P1-07: default /threads is ordinary, localOnly blocks fake remote, RAG auto-indexes and purges, capabilities split versions", async () => {
    const bot = (await api("/api/bots", { name: "PrivacyBot" })).data.bot;
    const baseBot = `/api/bots/${bot.id}`;

    const ordinary = await api(`${baseBot}/threads`, { title: "Ordinary" });
    expect(ordinary.status).toBe(201);
    expect(Boolean(ordinary.data.task.incognito)).toBe(false);

    const localOnly = await api(`${baseBot}/threads`, {
      title: "LocalOnly",
      incognito: { ttlMs: 60_000, localOnly: true },
    });
    expect(localOnly.status).toBe(201);
    expect(localOnly.data.task.incognito.localOnly).toBe(true);
    const blocked = await api(`${baseBot}/messages`, {
      threadId: localOnly.data.task.threadId,
      mode: "chat",
      sendId: "auditlocalonlyblock2026",
      text: "mustnotleavehost",
    });
    expect(blocked.status).toBe(409);
    expect(blocked.data.code).toBe("incognito_local_only_requires_local_engine");

    const normal = await api(`${baseBot}/tasks`, { title: "RagTarget" });
    const tid = normal.data.task.threadId as string;
    await api(`${baseBot}/messages`, { threadId: tid, mode: "chat", sendId: "auditswitchsend2026a", text: "ordinaryswitchkeyword" });
    await new Promise((r) => setTimeout(r, 1200));

    expect((await api("/api/search?q=ordinaryswitchkeyword")).data.hits.length).toBeGreaterThanOrEqual(1);
    expect((await api("/api/moze/v1/rag/search", { query: "ordinaryswitchkeyword" })).data.count).toBeGreaterThanOrEqual(1);

    await api(`/api/threads/${tid}`, { incognito: { ttlMs: 60_000 } }, "PATCH");
    expect((await api("/api/search?q=ordinaryswitchkeyword")).data.hits.filter((h: any) => h.threadId === tid).length).toBe(0);
    expect((await api("/api/moze/v1/rag/search", { query: "ordinaryswitchkeyword" })).data.count).toBe(0);

    const ttlUpdated = await api(`/api/threads/${tid}`, { incognito: { ttlMs: 5_000 } }, "PATCH");
    expect(ttlUpdated.data.task.incognito.ttlMs).toBe(5_000);
    expect(ttlUpdated.data.task.incognito.expiresAt - ttlUpdated.data.task.incognito.startedAt).toBe(5_000);

    const caps = await api("/api/moze/v1/capabilities");
    expect(caps.status).toBe(200);
    expect(caps.data.protocolVersion).toBe("1.0.0");
    expect(caps.data.appVersion).toBe("1.0.0");
    expect(caps.data.serverVersion).toBeTruthy();
    expect(caps.data.serverVersion).not.toBe("1.0.0");
    expect(caps.data.capabilities.engineCatalog).toBe(false);
    expect(caps.data.capabilities.worktreeSandbox).toBe(true);
    expect(caps.data.capabilities.hybridRag).toBe(true);
    expect(caps.data.capabilities.workbenchCoordinate).toBe(true);
  });

  it("P1-06: workbench coordinate completes lifecycle, releases object lock, rejects reused runId on mismatched params, and cancels", async () => {
    const started = await api("/api/moze/workbench", {
      action: "coordinate",
      request: "draft summary",
      objectId: "audit-doc-1",
      writerRoleId: "writer-a",
      runId: "audit-run-1",
    });
    expect(started.status).toBe(200);
    expect(started.data.ok).toBe(true);
    expect(started.data.runId).toBe("audit-run-1");

    let settled = started;
    const pollDeadline = Date.now() + 20_000;
    while (Date.now() < pollDeadline && (settled.data.status === "accepted" || settled.data.status === "running")) {
      await new Promise((r) => setTimeout(r, 150));
      settled = await api("/api/moze/workbench", { action: "coordinateStatus", runId: "audit-run-1" });
    }
    expect(settled.status).toBe(200);
    expect(["completed", "completed_local_draft"]).toContain(settled.data.status);
    expect(settled.data.subtasks[0].status).toMatch(/^completed/);
    expect(["completed", "skipped"]).toContain(settled.data.subtasks[1].status);

    // Reusing runId with different objectId must be rejected 409.
    const mismatch = await api("/api/moze/workbench", {
      action: "coordinate",
      request: "draft summary",
      objectId: "audit-doc-2",
      writerRoleId: "writer-a",
      runId: "audit-run-1",
    });
    expect(mismatch.status).toBe(409);

    // After completion, objectId lock MUST be released so a new runId succeeds.
    const second = await api("/api/moze/workbench", {
      action: "coordinate",
      request: "follow up edit",
      objectId: "audit-doc-1",
      writerRoleId: "writer-a",
      runId: "audit-run-2",
    });
    expect(second.status).toBe(200);

    const cancelled = await api("/api/moze/workbench", { action: "coordinateCancel", runId: "audit-run-2" });
    expect(cancelled.status).toBe(200);
    expect(["cancelled", "completed"]).toContain(cancelled.data.status);
  });

  it("P0-01: VaultStore locks on missing/wrong master key, migrates legacy logins-key without deleting it, and recovers with original key", () => {
    const dir = mkdtempSync(join(tmpdir(), "moze-vault-lock-"));
    try {
      const key = "33".repeat(32);
      const secureStore = new VaultStore({ dataDir: dir, masterKeyHex: key });
      const saved = secureStore.create({
        site: "Example",
        hosts: ["example.com"],
        exactHost: false,
        username: "alice",
        password: "vault-a-password",
        source: "settings",
        bots: "all",
      });
      const origBytes = readFileSync(join(dir, LOGINS_FILE));

      const lockedStore = new VaultStore({ dataDir: dir });
      expect(lockedStore.list()).toEqual([]);
      expect(lockedStore.isLocked()).toBe(true);
      expect(() => lockedStore.create({
        site: "Other",
        hosts: ["other.com"],
        exactHost: false,
        username: "bob",
        password: "vault-b-password",
        source: "settings",
        bots: "all",
      })).toThrow(VaultLockedError);
      expect(existsSync(join(dir, LOGINS_KEY_FILE))).toBe(false);
      expect(readFileSync(join(dir, LOGINS_FILE)).equals(origBytes)).toBe(true);

      const recovered = new VaultStore({ dataDir: dir, masterKeyHex: key });
      expect(recovered.get(saved.id)?.password).toBe("vault-a-password");

      // Legacy migration test: preserve logins-key.
      const legacyDir = mkdtempSync(join(tmpdir(), "moze-vault-migrate-"));
      try {
        const legacy = new VaultStore({ dataDir: legacyDir });
        const legacyItem = legacy.create({
          site: "Legacy",
          hosts: ["legacy.example"],
          exactHost: false,
          username: "old",
          password: "legacy-secret-password",
          source: "settings",
          bots: "all",
        });
        const legacyKeyFile = join(legacyDir, LOGINS_KEY_FILE);
        const origKey = readFileSync(legacyKeyFile, "utf8").trim();
        const migrated = new VaultStore({ dataDir: legacyDir, masterKeyHex: "44".repeat(32) });
        expect(migrated.get(legacyItem.id)?.password).toBe("legacy-secret-password");
        expect(existsSync(legacyKeyFile)).toBe(true);
        expect(readFileSync(legacyKeyFile, "utf8").trim()).toBe(origKey);
        writeFileSync(legacyKeyFile, `${"f".repeat(64)}\n`);
        expect(new VaultStore({ dataDir: legacyDir, masterKeyHex: "44".repeat(32) }).get(legacyItem.id)?.password).toBe("legacy-secret-password");
      } finally {
        rmSync(legacyDir, { recursive: true, force: true });
      }

      // Empty directory under host master-key policy must never write plaintext logins-key.
      const emptyPolicyDir = mkdtempSync(join(tmpdir(), "moze-vault-empty-policy-"));
      try {
        const enforced = new VaultStore({ dataDir: emptyPolicyDir, requireMasterKey: true });
        expect(enforced.isLocked()).toBe(true);
        expect(() => enforced.saveSecret({ name: "synthetic", value: "no-real-value", source: "settings", bots: "all" })).toThrow(VaultLockedError);
        expect(existsSync(join(emptyPolicyDir, LOGINS_KEY_FILE))).toBe(false);
        expect(existsSync(join(emptyPolicyDir, LOGINS_FILE))).toBe(false);
        expect(enforced.unlock("55".repeat(32))).toBe(true);
        enforced.saveSecret({ name: "synthetic", value: "no-real-value", source: "settings", bots: "all" });
        expect(existsSync(join(emptyPolicyDir, LOGINS_KEY_FILE))).toBe(false);
        expect(existsSync(join(emptyPolicyDir, LOGINS_FILE))).toBe(true);
      } finally {
        rmSync(emptyPolicyDir, { recursive: true, force: true });
      }
    } finally {
      rmSync(dir, { recursive: true, force: true });
    }
  });

  it("P0-04: default session-scoped incognito thread (no TTL) is destroyed on server restart while pinned thread survives", async () => {
    const fx2 = await controlMod.launchVerificationServer();
    try {
      const api2 = async (path: string, body?: unknown, method = body ? "POST" : "GET") => {
        const res = await fetch(new URL(path, fx2.info.url), {
          method,
          headers: { "content-type": "application/json", origin: new URL(fx2.info.url).origin },
          body: body !== undefined ? JSON.stringify(body) : undefined,
          signal: AbortSignal.timeout(15_000),
        });
        return { status: res.status, data: await res.json().catch(() => ({})) as Record<string, any> };
      };
      const bot = (await api2("/api/bots", { name: "RestartBot" })).data.bot;
      const p = `/api/bots/${bot.id}`;
      const norm = (await api2(`${p}/tasks`, { title: "Pinned" })).data.task;
      await api2(`${p}/tasks/${norm.threadId}`, { pinned: true }, "PATCH");

      const temp = (await api2(`${p}/tasks`, { title: "DefaultPrivate", incognito: { localOnly: false } })).data.task;
      expect(temp.incognito.expiresAt).toBeUndefined();
      await api2(`${p}/messages`, { threadId: temp.threadId, mode: "chat", sendId: "auditrestart2026a", text: "restartcoconut" });
      await new Promise((r) => setTimeout(r, 1200));

      const exit = once(fx2.child, "exit");
      fx2.child.kill("SIGTERM");
      await exit;

      const port = Number(new URL(fx2.info.url).port);
      const env = controlMod.verificationServerEnvironment(process.env, fx2.info.dataDir, port);
      const second = spawn(process.execPath, controlMod.verificationServerArgs(env), { env, cwd: process.cwd(), stdio: "ignore" });
      try {
        let ready = false;
        for (let i = 0; i < 90; i++) {
          await new Promise((r) => setTimeout(r, 180));
          if (second.exitCode !== null) throw new Error("restarted server exited early");
          const fresh = await api2(`${p}?messages=0`).catch(() => null);
          if (fresh?.status === 200) {
            expect(Boolean(fresh.data.bot.tasks.find((t: any) => t.threadId === norm.threadId)?.pinned)).toBe(true);
            expect((await api2(`/api/threads/${temp.threadId}/messages`)).status).toBe(404);
            ready = true;
            break;
          }
        }
        expect(ready).toBe(true);
      } finally {
        if (second.exitCode === null) {
          const ended = once(second, "exit");
          second.kill("SIGTERM");
          await ended;
        }
      }
    } finally {
      await fx2.close();
    }
  }, 40_000);
});
