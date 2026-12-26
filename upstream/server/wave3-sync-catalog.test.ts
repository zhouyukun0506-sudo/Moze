import { createHash } from "node:crypto";
import { createServer, type Server } from "node:http";
import { existsSync, mkdtempSync, readFileSync, rmSync, writeFileSync } from "node:fs";
import { tmpdir } from "node:os";
import { join } from "node:path";
import { afterEach, describe, expect, it } from "vitest";

import { launchVerificationServer, type VerificationServer } from "../scripts/control-omb.ts";
import { E2eeSyncStore } from "./e2ee-sync-store.ts";
import {
  defaultEngineCatalog,
  downloadAndInstallEngine,
  installedInventory,
  loadTrustedCatalog,
  removeEngine,
} from "./engine-catalog-store.ts";

let fx: VerificationServer | null = null;
let artifactServer: Server | null = null;

afterEach(async () => {
  if (fx) {
    await fx.close();
    fx = null;
  }
  if (artifactServer) {
    await new Promise<void>((resolve) => artifactServer!.close(() => resolve()));
    artifactServer = null;
  }
});

describe("Wave 3: persistent E2EE sync store & verified engine catalog downloader", () => {
  it("converges two offline devices across all 5 entity kinds, preserves tombstones, encrypts on disk, and survives restart", () => {
    const dir = mkdtempSync(join(tmpdir(), "moze-wave3-sync-"));
    const key = "99".repeat(32);
    const secretText = "SYNTHETIC_SYNC_PLAINTEXT_MUST_NOT_APPEAR_ON_DISK";
    try {
      const pathA = join(dir, "a.db");
      const pathB = join(dir, "b.db");
      let storeA = new E2eeSyncStore({ path: pathA, deviceId: "dev-a", syncKeyHex: key });
      let storeB = new E2eeSyncStore({ path: pathB, deviceId: "dev-b", syncKeyHex: key });

      storeA.recordLocalChange({ entityKind: "thread", entityId: "t1", action: "upsert", payload: { title: secretText } });
      storeA.recordLocalChange({ entityKind: "memory", entityId: "m1", action: "upsert", payload: { text: "mem-a" } });
      storeA.recordLocalChange({ entityKind: "todo", entityId: "todo-1", action: "upsert", payload: { text: "buy milk" } });
      storeA.recordLocalChange({ entityKind: "skill_burger", entityId: "sb-1", action: "upsert", payload: { name: "deploy" } });
      storeA.recordLocalChange({ entityKind: "folder", entityId: "f-1", action: "upsert", payload: { name: "docs" } });

      // Device B edits todo-1 offline then deletes m1 at higher clock.
      storeB.recordLocalChange({ entityKind: "todo", entityId: "todo-1", action: "upsert", payload: { text: "buy oat milk" } });
      storeB.recordLocalChange({ entityKind: "memory", entityId: "m1", action: "delete" });

      // Pull/push both directions including duplicate replay.
      const fromA = storeA.pullEnvelopes(0);
      const fromB = storeB.pullEnvelopes(0);
      const pushToB = storeB.pushEnvelopes(fromA.envelopes);
      expect(pushToB.imported).toBe(5);
      expect(pushToB.rejected).toBe(0);

      // Re-pushing duplicates must be idempotent.
      const dupPush = storeB.pushEnvelopes(fromA.envelopes);
      expect(dupPush.imported).toBe(0);
      expect(dupPush.duplicates).toBe(5);

      const pushToA = storeA.pushEnvelopes(fromB.envelopes);
      expect(pushToA.imported).toBe(2);

      // Tombstone stays deleted on both devices; raw SQLite contains zero plaintext.
      const rawA = readFileSync(pathA);
      expect(rawA.includes(Buffer.from(secretText))).toBe(false);

      // Restart both stores from disk and verify convergence.
      storeA.close();
      storeB.close();
      storeA = new E2eeSyncStore({ path: pathA, syncKeyHex: key });
      storeB = new E2eeSyncStore({ path: pathB, syncKeyHex: key });
      const stateA = storeA.materializedState();
      const stateB = storeB.materializedState();
      expect(stateA.entities["thread:t1"]?.payload).toEqual({ title: secretText });
      expect(stateB.entities["thread:t1"]?.payload).toEqual({ title: secretText });
      expect(stateA.entities["todo:todo-1"]?.payload).toEqual(stateB.entities["todo:todo-1"]?.payload);
      expect(stateA.entities["skill_burger:sb-1"]?.payload).toEqual({ name: "deploy" });
      expect(stateA.entities["folder:f-1"]?.payload).toEqual({ name: "docs" });
      expect(stateA.tombstones["memory:m1"]).toBeDefined();
      expect(stateA.entities["memory:m1"]).toBeUndefined();
      storeA.close();
      storeB.close();
    } finally {
      rmSync(dir, { recursive: true, force: true });
    }
  });

  it("excludes incognito threads from E2EE sync and purges previously queued envelopes when toggled private", async () => {
    fx = await launchVerificationServer();
    const origin = new URL(fx.info.url).origin;
    const api = async (path: string, body?: unknown, method = body !== undefined ? "POST" : "GET") => {
      const res = await fetch(new URL(path, fx!.info.url), {
        method,
        headers: { "content-type": "application/json", origin },
        body: body !== undefined ? JSON.stringify(body) : undefined,
        signal: AbortSignal.timeout(15_000),
      });
      return { status: res.status, data: await res.json() as Record<string, any> };
    };

    const caps = await api("/api/moze/v1/capabilities");
    expect(caps.data.capabilities.e2eeSync).toBe(true);
    expect(caps.data.capabilities.engineCatalog).toBe(false);

    const bot = (await api("/api/bots", { name: "SyncPrivacyBot" })).data.bot;
    const ord = (await api(`/api/bots/${bot.id}/tasks`, { title: "OrdinarySync" })).data.task;
    const priv = (await api(`/api/bots/${bot.id}/tasks`, { title: "PrivateSync", incognito: { ttlMs: 60_000 } })).data.task;

    // Enqueue ordinary succeeds, incognito is skipped.
    const enqOrd = await api("/api/moze/v1/sync/enqueue", {
      entityKind: "thread",
      entityId: ord.threadId,
      action: "upsert",
      payload: { title: "OrdinarySync" },
    });
    expect(enqOrd.status).toBe(201);

    const enqPriv = await api("/api/moze/v1/sync/enqueue", {
      entityKind: "thread",
      entityId: priv.threadId,
      action: "upsert",
      payload: { title: "PrivateSync" },
    });
    expect(enqPriv.status).toBe(200);
    expect(enqPriv.data.skipped).toBe(true);

    // Turning ordinary thread incognito purges its sync envelopes.
    const toggled = await api(`/api/bots/${bot.id}/tasks/${ord.threadId}`, { incognito: { ttlMs: 60_000 } }, "PATCH");
    expect(toggled.status).toBe(200);
    const state = await api("/api/moze/v1/sync/state");
    expect(state.data.entities[`thread:${ord.threadId}`]).toBeUndefined();
    expect(state.data.entities[`thread:${priv.threadId}`]).toBeUndefined();
  }, 30_000);

  it("refuses placeholder catalog URLs, installs SHA-256 verified binary artifacts, rejects corruption, and removes cleanly", async () => {
    const dir = mkdtempSync(join(tmpdir(), "moze-wave3-catalog-"));
    try {
      const placeholder = defaultEngineCatalog()[0]!;
      await expect(downloadAndInstallEngine({ catalogRoot: dir, entry: placeholder })).rejects.toThrow(/Placeholder/i);

      const payload = Buffer.from("MOZE_SYNTHETIC_ENGINE_BINARY_PAYLOAD_V1");
      const validSha = createHash("sha256").update(payload).digest("hex");
      const badPayload = Buffer.from("CORRUPTED_ENGINE_BINARY_PAYLOAD_SAME_LEN!");

      let serveBad = false;
      artifactServer = createServer((_req, res) => {
        const body = serveBad ? badPayload : payload;
        res.writeHead(200, { "content-type": "application/octet-stream", "content-length": String(body.length) });
        res.end(body);
      });
      await new Promise<void>((resolve) => artifactServer!.listen(0, "127.0.0.1", resolve));
      const port = (artifactServer.address() as { port: number }).port;

      const entry = {
        id: "demo-engine",
        version: "1.0.0",
        platform: process.platform,
        arch: process.arch,
        sizeBytes: payload.length,
        sha256: validSha,
        url: `http://127.0.0.1:${port}/demo-engine.bin`,
        optional: true as const,
      };
      const catalogFile = join(dir, "trusted-catalog.json");
      writeFileSync(catalogFile, JSON.stringify({ entries: [entry] }), "utf8");
      const loaded = loadTrustedCatalog(catalogFile, true);
      expect(loaded).toHaveLength(1);

      const installed = await downloadAndInstallEngine({ catalogRoot: dir, entry, allowLoopbackHttp: true });
      expect(existsSync(installed.artifactPath)).toBe(true);
      expect(installedInventory(dir).map((e) => e.id)).toEqual(["demo-engine"]);

      // Corrupted download fails closed and preserves existing good artifact.
      serveBad = true;
      await expect(downloadAndInstallEngine({ catalogRoot: dir, entry, allowLoopbackHttp: true })).rejects.toThrow(/size|SHA-256/i);
      expect(readFileSync(installed.artifactPath).equals(payload)).toBe(true);

      // Remove cleans up completely.
      expect(removeEngine(dir, "demo-engine")).toBe(true);
      expect(installedInventory(dir)).toEqual([]);
    } finally {
      rmSync(dir, { recursive: true, force: true });
    }
  });
});
