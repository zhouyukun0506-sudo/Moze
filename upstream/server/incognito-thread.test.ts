import type { IncomingMessage, ServerResponse } from "node:http";
import { existsSync, mkdtempSync, readFileSync, rmSync } from "node:fs";
import { tmpdir } from "node:os";
import { join } from "node:path";
import { afterEach, beforeEach, describe, expect, it, vi } from "vitest";

import { loginPlace } from "../shared/logins.ts";
import type { RequestAuth } from "./request-auth.ts";
import type * as StoreTypes from "./store.ts";

const selection = { instanceId: "claude", model: "claude-sonnet-5" };
const KEY_ONE = "ab".repeat(32);
const KEY_TWO = "cd".repeat(32);

let home: string;
let vaultDir: string;
let storeMod: typeof import("./store.ts");
let mdb: typeof import("./message-db.ts");
let threadsMod: typeof import("./routes/threads.ts");
let taskRecord: typeof import("./task-record.ts");
let captureMod: typeof import("./memory-capture.ts");
let dreamMod: typeof import("./memory-dream.ts");
let flushLaterSaves: () => void;

beforeEach(async () => {
  home = mkdtempSync(join(tmpdir(), "omb-incognito-"));
  vaultDir = mkdtempSync(join(tmpdir(), "omb-incognito-vault-"));
  vi.resetModules();
  vi.stubEnv("HOME", home);
  vi.stubEnv("USERPROFILE", home);
  vi.stubEnv("OMB_DATA_DIR", join(home, "data"));
  storeMod = await import("./store.ts");
  mdb = await import("./message-db.ts");
  threadsMod = await import("./routes/threads.ts");
  taskRecord = await import("./task-record.ts");
  captureMod = await import("./memory-capture.ts");
  dreamMod = await import("./memory-dream.ts");
  ({ flushLaterSaves } = await import("./save-batch.ts"));
});

afterEach(() => {
  flushLaterSaves();
  mdb.closeMessageDb();
  vi.unstubAllEnvs();
  rmSync(home, { recursive: true, force: true });
  rmSync(vaultDir, { recursive: true, force: true });
});

function makeStore() {
  const store = new storeMod.Store(() => selection);
  const bot = store.createBot({ name: "Keeper" });
  return { store, bot };
}

async function callRoute(handler: ReturnType<typeof threadsMod.createThreadRoutes>, method: string, path: string, body?: unknown) {
  let status = 0;
  let payload: unknown;
  const ctx = {
    req: { headers: {} } as unknown as IncomingMessage,
    res: { headersSent: false, writableEnded: false } as unknown as ServerResponse,
    url: new URL(`http://localhost${path}`),
    path,
    method,
    auth: { kind: "loopback", scopes: ["admin"] } as unknown as RequestAuth,
    json: (_res: unknown, code: number, data: unknown) => { status = code; payload = data; },
    readBody: async () => body,
  };
  await handler(ctx as never);
  return { status, body: payload as Record<string, unknown> | undefined };
}

function routeDeps(store: InstanceType<typeof StoreTypes.Store>, extra: Partial<Parameters<typeof threadsMod.createThreadRoutes>[0]> = {}) {
  const viewer = { everything: true, bot: () => true, thread: () => true, group: () => true, hides: () => false, member: false, sections: (s: unknown) => s };
  return {
    store,
    coordinator: { job: () => null, node: () => null, stopHandoff: () => {} },
    groupThreadIsWorking: () => false,
    userName: () => "You",
    sessions: {},
    groupUsageReader: { refresh: () => {} },
    hostedWorkspace: false,
    sessionCookie: "sid",
    loopback: { trust: "none", localBrowsers: false },
    lendingEnabled: () => false,
    workspaceAccess: () => null,
    desktopMutationToken: () => undefined,
    companionMutationToken: () => undefined,
    cliOwnerToken: () => undefined,
    defaultPage: 50,
    pageSize: () => 50,
    messagePage: (threadId: string) => ({ messages: store.messagesFor(threadId), activeLeafId: null }),
    messagePageBefore: () => null,
    messageWindow: () => null,
    publicBotQueuedMessages: () => ({}),
    publicGroupState: (g: never) => g,
    wireBot: (b: StoreTypes.BotRecord) => ({ ...b, tasks: b.tasks }) as never,
    botComputerControlSnapshot: () => ({}) as never,
    messageFileRootsForThread: () => [],
    viewerFor: () => ({}),
    visibleTo: () => viewer,
    uploads: { note: () => {}, owns: () => true },
    attachmentInUse: () => false,
    ...extra,
  } as unknown as Parameters<typeof threadsMod.createThreadRoutes>[0];
}

describe("incognito threads", () => {
  it("(a) creates an incognito thread with ttlMs and localOnly via the thread route and preserves it on create/patch/wire", async () => {
    const { store, bot } = makeStore();
    const routes = threadsMod.createThreadRoutes(routeDeps(store));
    const res = await callRoute(routes, "POST", `/api/bots/${bot.id}/threads`, {
      title: "Private chat",
      incognito: { ttlMs: 60_000, localOnly: true },
    });
    expect(res.status).toBe(201);
    const wireTask = res.body?.task as { threadId: string; incognito?: { ttlMs?: number; localOnly?: boolean; startedAt?: number; expiresAt?: number } };
    expect(wireTask.incognito?.ttlMs).toBe(60_000);
    expect(wireTask.incognito?.localOnly).toBe(true);
    expect(wireTask.incognito?.expiresAt).toBe((wireTask.incognito?.startedAt ?? 0) + 60_000);

    const saved = store.taskByThread(bot.id, wireTask.threadId)!;
    expect(taskRecord.isIncognitoTask(saved)).toBe(true);
    expect(storeMod.toWireTask(saved, bot.modelSelection).incognito).toEqual(saved.incognito);

    const patched = store.patchTask(bot.id, saved.threadId, { incognito: { ...saved.incognito, localOnly: false } })!;
    expect(patched.incognito).toMatchObject({ ttlMs: 60_000, localOnly: false, startedAt: saved.incognito!.startedAt });

    const normal = store.createTask(bot.id, "Ordinary")!;
    expect(normal.incognito).toBeUndefined();
    expect(taskRecord.isIncognitoTask(normal)).toBe(false);
    expect(taskRecord.isIncognitoTask(null)).toBe(false);
  });

  it("(b) never indexes incognito or skipFts messages into messages_fts while normal messages stay searchable", async () => {
    const { store, bot } = makeStore();
    const secretThread = store.createTask(bot.id, "Hidden", false, undefined, undefined, undefined, undefined, undefined, undefined, { ttlMs: 60_000, localOnly: true })!;
    const normalThread = store.createTask(bot.id, "Open", false)!;

    const viaStore = store.appendMessage(secretThread.threadId, { role: "user", kind: "text", text: "ultrasecret pineapple 机密菠萝" });
    const skippedDirect = { id: "skip-1", at: Date.now(), role: "user", kind: "text", text: "skipflag quetzal 隐秘菠萝" } as StoreTypes.Message;
    mdb.appendMessage(secretThread.threadId, skippedDirect, { skipFts: true });
    const plainText = { id: "skip-2", at: Date.now(), role: "user", kind: "text", text: "skipflag second body" } as StoreTypes.Message;
    mdb.insertMessage(normalThread.threadId, plainText, { skipFts: true });
    mdb.updateMessage(normalThread.threadId, { ...plainText, text: "skipflag changed body" }, { skipFts: true });

    mdb.appendMessage(normalThread.threadId, { id: "norm-1", at: Date.now() + 1, role: "user", kind: "text", text: "ordinary pineapple 公开菠萝 conversation" } as StoreTypes.Message);

    // Direct FTS5 index queries and FTS-backed recall must never see skipped messages.
    expect(mdb.prepared("SELECT count(*) AS c FROM messages_fts WHERE messages_fts MATCH ?").get("ultrasecret")).toMatchObject({ c: 0 });
    expect(mdb.prepared("SELECT count(*) AS c FROM messages_fts WHERE messages_fts MATCH ?").get("skipflag")).toMatchObject({ c: 0 });
    expect(mdb.prepared("SELECT count(*) AS c FROM messages_fts WHERE messages_fts MATCH ?").get("quetzal")).toMatchObject({ c: 0 });
    expect(mdb.prepared("SELECT count(*) AS c FROM messages_fts WHERE messages_fts MATCH ?").get("pineapple")).toMatchObject({ c: 1 });
    expect(mdb.recallMessages("ultrasecret", [secretThread.threadId])).toEqual([]);
    expect(mdb.recallMessages("skipflag", [normalThread.threadId])).toEqual([]);
    expect(mdb.recallMessages("pineapple", [normalThread.threadId, secretThread.threadId]).map((h) => h.messageId)).toEqual(["norm-1"]);

    // Local search uses the FTS prefilter for CJK text.
    expect(mdb.searchMessages("机密菠萝")).toEqual([]);
    expect(mdb.searchMessages("隐秘菠萝")).toEqual([]);
    expect(mdb.searchMessages("公开菠萝").map((h) => h.messageId)).toEqual(["norm-1"]);
    expect(mdb.readMessage(secretThread.threadId, viaStore.id)?.text).toBe("ultrasecret pineapple 机密菠萝");
  });

  it("(c) isIncognitoTask and memory capture/dream skip incognito threads", async () => {
    const { store, bot } = makeStore();
    const secretTask = store.createTask(bot.id, "Hidden", false, undefined, undefined, undefined, undefined, undefined, undefined, { ttlMs: 60_000, localOnly: true })!;
    const normalTask = store.createTask(bot.id, "Open", false)!;
    normalTask.askedAt = Date.now() - 1_000;
    secretTask.askedAt = Date.now() - 1_000;

    expect(captureMod.isIncognitoTask(secretTask)).toBe(true);
    expect(captureMod.isIncognitoTask(normalTask)).toBe(false);

    const flushed: string[] = [];
    const buffer = new captureMod.CaptureBuffer({
      quietMs: () => 60_000,
      maxTurns: 10,
      isIncognito: (threadId) => taskRecord.isIncognitoTask(store.taskByThread(bot.id, threadId)),
      onFlush: (batch) => flushed.push(batch.threadId),
    });
    buffer.add(bot.id, secretTask.threadId, { person: "Remember my secret preference for olives always", bot: "I will remember your olive preference forever" });
    buffer.add(bot.id, normalTask.threadId, { person: "Remember my public preference for apples always", bot: "I will remember your apple preference forever" });
    const drained = buffer.drain();
    expect(drained.map((batch) => batch.threadId)).toEqual([normalTask.threadId]);
    expect(flushed).toEqual([]);

    const path = [{ id: "m1", role: "user", kind: "text", text: "a line said here" }];
    const conversations = dreamMod.dreamConversations({
      tasks: () => [secretTask, normalTask],
      activePath: (threadId) => threadId === secretTask.threadId ? path.map((m) => ({ ...m, text: "incognito secret line" })) : path,
    }, bot.id, Date.now() - 10_000);
    expect(conversations.map((c) => c.threadId)).toEqual([normalTask.threadId]);
  });

  it("(d) purgeThread and expiry/deletion remove all incognito messages completely", async () => {
    const { store, bot } = makeStore();
    const secretThread = store.createTask(bot.id, "Hidden", false, undefined, undefined, undefined, undefined, undefined, undefined, { ttlMs: 60_000 })!;
    const normalThread = store.createTask(bot.id, "Open", false)!;

    for (let i = 0; i < 3; i++) mdb.appendMessage(secretThread.threadId, { id: `s${i}`, at: 1000 + i, role: "user", kind: "text", text: `purgeable secretword${i}` } as StoreTypes.Message);
    mdb.appendMessage(normalThread.threadId, { id: "keep1", at: 2000, role: "user", kind: "text", text: "keepable publicword" } as StoreTypes.Message);

    const removed = mdb.purgeThread(bot.id, secretThread.threadId);
    expect(removed).toBe(3);
    expect(mdb.readThread(secretThread.threadId, join(home, "no-legacy.json")).messages).toEqual([]);
    expect(mdb.recallMessages("secretword0", [secretThread.threadId])).toEqual([]);
    expect(mdb.prepared("SELECT count(*) AS c FROM messages_fts WHERE messages_fts MATCH ?").get("secretword0")).toMatchObject({ c: 0 });
    expect(mdb.recallMessages("publicword", [normalThread.threadId]).map((h) => h.messageId)).toEqual(["keep1"]);
    // Reopen once to prove the index file itself passes SQLite FTS integrity checks after purge and skipFts writes.
    mdb.prepared("INSERT INTO messages_fts(messages_fts) VALUES ('integrity-check')").run();

    // Expiry before deadline does nothing; at expiry (expiresAt <= now) all messages are purged.
    const expiring = store.createTask(bot.id, "Short lived", false, undefined, undefined, undefined, undefined, undefined, undefined, { ttlMs: 5_000 })!;
    mdb.appendMessage(expiring.threadId, { id: "exp1", at: Date.now(), role: "user", kind: "text", text: "ephemeral zebra secret" } as StoreTypes.Message);
    expect(threadsMod.expireIncognitoThread({ store, messageDb: mdb }, bot.id, expiring.threadId, expiring.incognito!.expiresAt! - 1)).toBe(false);
    expect(mdb.readThread(expiring.threadId, join(home, "no-legacy.json")).messages).toHaveLength(1);
    expect(threadsMod.expireIncognitoThread({ store, messageDb: mdb }, bot.id, expiring.threadId, expiring.incognito!.expiresAt!)).toBe(true);
    expect(store.taskByThread(bot.id, expiring.threadId)).toBeUndefined();
    expect(mdb.readThread(expiring.threadId, join(home, "no-legacy.json")).messages).toEqual([]);
    expect(mdb.searchMessages("zebra")).toEqual([]);

    // Route expiry on read and route DELETE both purge via messageDb.purgeThread.
    const purgeSpy = vi.fn(mdb.purgeThread);
    const routes = threadsMod.createThreadRoutes(routeDeps(store, { messageDb: { purgeThread: purgeSpy } }));
    const onRead = store.createTask(bot.id, "Expires on read", false, undefined, undefined, undefined, undefined, undefined, undefined, { expiresAt: Date.now() - 100 })!;
    mdb.appendMessage(onRead.threadId, { id: "r1", at: Date.now(), role: "user", kind: "text", text: "expiring on read" } as StoreTypes.Message);
    const readRes = await callRoute(routes, "GET", `/api/threads/${onRead.threadId}/messages`);
    expect(readRes.status).toBe(404);
    expect(purgeSpy).toHaveBeenCalledWith(bot.id, onRead.threadId);
    expect(mdb.readThread(onRead.threadId, join(home, "no-legacy.json")).messages).toEqual([]);

    const toDelete = store.createTask(bot.id, "Deleted explicitly", false, undefined, undefined, undefined, undefined, undefined, undefined, { ttlMs: 60_000 })!;
    mdb.appendMessage(toDelete.threadId, { id: "d1", at: Date.now(), role: "user", kind: "text", text: "deleted message" } as StoreTypes.Message);
    const delRes = await callRoute(routes, "DELETE", `/api/threads/${toDelete.threadId}`);
    expect(delRes.status).toBe(200);
    expect(purgeSpy).toHaveBeenCalledWith(bot.id, toDelete.threadId);
    expect(store.taskByThread(bot.id, toDelete.threadId)).toBeUndefined();
    expect(mdb.readThread(toDelete.threadId, join(home, "no-legacy.json")).messages).toEqual([]);
  });
});

describe("VaultStore external master key", () => {
  it("(e) encrypts/decrypts with masterKeyHex and OMB_VAULT_KEY_HEX without writing logins-key, keeping default file-key behavior", () => {
    const { VaultStore, LOGINS_KEY_FILE, LOGINS_FILE } = vaultModule();
    const input = { ...loginPlace("vault.example.com"), username: "me@vault.example.com", password: "super-private-pass-987", source: "settings" as const, bots: "all" as const };

    const external = new VaultStore({ dataDir: vaultDir, masterKeyHex: KEY_ONE });
    external.create(input);
    external.saveSecret({ name: "api-key", value: "sk-external-secret", source: "settings", bots: "all" });
    expect(existsSync(join(vaultDir, LOGINS_FILE))).toBe(true);
    expect(existsSync(join(vaultDir, LOGINS_KEY_FILE))).toBe(false);
    expect(readFileSync(join(vaultDir, LOGINS_FILE)).toString("utf8")).not.toContain(input.password);

    const reopened = new VaultStore({ dataDir: vaultDir, masterKeyHex: KEY_ONE });
    expect(reopened.get(external.list()[0]!.id)?.password).toBe(input.password);
    expect(reopened.listSecrets({ person: null, team: true })[0]?.name).toBe("api-key");

    const wrongKeyDir = mkdtempSync(join(vaultDir, "wrong-"));
    const seeded = new VaultStore({ dataDir: wrongKeyDir });
    seeded.create(input);
    expect(existsSync(join(wrongKeyDir, LOGINS_KEY_FILE))).toBe(true);
    expect(new VaultStore({ dataDir: wrongKeyDir }).get(seeded.list()[0]!.id)?.password).toBe(input.password);

    const envDir = mkdtempSync(join(vaultDir, "env-"));
    vi.stubEnv("OMB_VAULT_KEY_HEX", `  ${KEY_TWO}\n`);
    const fromEnv = new VaultStore({ dataDir: envDir });
    expect(process.env.OMB_VAULT_KEY_HEX).toBeUndefined();
    fromEnv.create(input);
    expect(existsSync(join(envDir, LOGINS_KEY_FILE))).toBe(false);
    expect(new VaultStore({ dataDir: envDir, masterKeyHex: KEY_TWO }).get(fromEnv.list()[0]!.id)?.password).toBe(input.password);
  });
});

function vaultModule() {
  // Imported after beforeEach so module state stays isolated from other suites.
  return vaultCache!;
}
let vaultCache: typeof import("./vault-store.ts") | undefined;
beforeEach(async () => { vaultCache = await import("./vault-store.ts"); });
