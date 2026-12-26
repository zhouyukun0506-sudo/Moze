import { mkdtempSync, rmSync } from "node:fs";
import { createServer, type Server } from "node:http";
import type { AddressInfo } from "node:net";
import { tmpdir } from "node:os";
import { join } from "node:path";
import { afterEach, beforeEach, describe, expect, it } from "vitest";

import { DATA_DIR } from "../config.ts";
import type { ModelSelection } from "../contracts.ts";
import { json, readBody } from "../harness/http.ts";
import { messagePages, pageSize } from "../host/message-pages.ts";
import { closeMessageDb } from "../message-db.ts";
import type { RequestAuth } from "../request-auth.ts";
import { Store, type BotRecord } from "../store.ts";
import { ContinueReceiptLedger } from "../answer-recovery.ts";
import { dispatchRoutes } from "./table.ts";
import { createThreadRoutes, type AnswerRecoveryDeps, type ThreadRouteDeps } from "./threads.ts";

const sonnet: ModelSelection = { instanceId: "claude", model: "claude-sonnet-5" };
const servers: Server[] = [];
const dirs: string[] = [];

beforeEach(() => {
  closeMessageDb();
  rmSync(DATA_DIR, { recursive: true, force: true });
});
afterEach(async () => {
  await Promise.all(servers.splice(0).map((server) => new Promise((done) => server.close(done))));
  for (const dir of dirs.splice(0)) rmSync(dir, { recursive: true, force: true });
});

function tempFile(): string {
  const dir = mkdtempSync(join(tmpdir(), "moze-thread-recovery-"));
  dirs.push(dir);
  return join(dir, "continue-receipts.json");
}

function deferred<T>() {
  let resolve!: (value: T) => void;
  const promise = new Promise<T>((done) => { resolve = done; });
  return { promise, resolve };
}

async function serve(store: Store, answerRecovery?: AnswerRecoveryDeps, hiddenThread?: string) {
  const deps = {
    store, viewerFor: () => ({}),
    visibleTo: () => ({
      everything: !hiddenThread, bot: () => true, group: () => true,
      thread: (id: string) => id !== hiddenThread, sections: () => [],
    }),
    workspaceAccess: () => null, desktopMutationToken: () => undefined, companionMutationToken: () => undefined, cliOwnerToken: () => undefined,
    groupUsageReader: { refresh: () => {} },
    pageSize, defaultPage: 50, ...messagePages(store),
    wireBot: (bot: BotRecord) => ({ id: bot.id, threadId: bot.threadId, name: bot.name }),
    publicBotQueuedMessages: () => ({}),
    publicGroupState: () => ({}),
    botComputerControlSnapshot: () => ({ held: false, helpReason: null }),
    sendStatus: (_threadId: string, input: { sendId: string; text: string }) =>
      input.sendId === "send_1234567890123456" ? { state: "confirmed" as const, messageId: "user-1" } : { state: "absent" as const },
    ...(answerRecovery ? { answerRecovery } : {}),
  } as unknown as ThreadRouteDeps;
  const routes = [createThreadRoutes(deps)];
  const server = createServer(async (req, res) => {
    const url = new URL(req.url ?? "/", "http://localhost");
    const auth = { kind: "loopback", scopes: ["admin"] } as RequestAuth;
    const handled = await dispatchRoutes(routes, { req, res, url, path: url.pathname, method: req.method ?? "GET", auth, json, readBody });
    if (!handled) json(res, 404, { from: "inline routes" });
  });
  servers.push(server);
  await new Promise<void>((ready) => server.listen(0, "127.0.0.1", ready));
  return `http://127.0.0.1:${(server.address() as AddressInfo).port}`;
}

const sendId = "send_1234567890123456";
const continueIdA = "cont_aaaaaaaaaaaaaaaaaaaaaaaa";
const continueIdB = "cont_bbbbbbbbbbbbbbbbbbbbbbbb";

function interruptedThread(store: Store) {
  const bot = store.createBot({ name: "Scout" }, { seedMessages: false });
  const u1 = store.appendMessage(bot.threadId, { role: "user", kind: "text", text: "write the parser", sendId });
  store.appendMessage(bot.threadId, { role: "bot", kind: "text", text: "partial code", turnId: "t1", requestMessageId: u1.id, turnSucceeded: false, turnTerminal: true });
  store.appendMessage(bot.threadId, { role: "bot", kind: "activity", tool: { name: "error: connection reset", ok: false }, turnId: "t1" });
  return { bot, u1 };
}

describe("answer recovery routes (items 20-23)", () => {
  it("verifies the answer separately from send-status and reads a snapshot with zero inference", async () => {
    const store = new Store(() => sonnet);
    const bot = store.createBot({ name: "Scout" }, { seedMessages: false });
    const u1 = store.appendMessage(bot.threadId, { role: "user", kind: "text", text: "hello", sendId });
    store.appendMessage(bot.threadId, { role: "bot", kind: "text", text: "final answer", turnId: "t1", requestMessageId: u1.id, turnTerminal: true, turnSucceeded: true });
    let starts = 0;
    const base = await serve(store, {
      continueAnswer: async () => { starts += 1; return { turnId: "t2" }; },
    });
    const sendStatus = await fetch(`${base}/api/threads/${bot.threadId}/send-status`, {
      method: "POST", headers: { "content-type": "application/json" }, body: JSON.stringify({ sendId, text: "hello" }),
    });
    expect(await sendStatus.json()).toEqual({ verified: true, state: "confirmed", messageId: "user-1" });
    const status = await (await fetch(`${base}/api/threads/${bot.threadId}/answer-status?sendId=${sendId}`)).json() as Record<string, any>;
    expect(status).toMatchObject({
      verified: true, state: "completed", reason: "terminal_ok", runId: "t1", requestMessageId: u1.id,
      replyText: "final answer", capabilities: { version: 1, answerStatus: true, snapshot: true, safeContinue: false, idempotentContinue: false },
    });
    expect(status.replyMessageId).toBeTruthy();
    const recovery = await (await fetch(`${base}/api/threads/${bot.threadId}/answer-recovery?sendId=${sendId}`)).json() as Record<string, any>;
    expect(recovery.state).toBe("completed");
    expect(recovery.snapshot.messages.map((m: { text?: string }) => m.text)).toContain("final answer");
    expect(starts).toBe(0);
  });

  it("reports generating with live partial text and refuses continue while still running", async () => {
    const store = new Store(() => sonnet);
    const bot = store.createBot({ name: "Scout" }, { seedMessages: false });
    const u1 = store.appendMessage(bot.threadId, { role: "user", kind: "text", text: "hello", sendId });
    let starts = 0;
    const base = await serve(store, {
      live: () => ({
        busy: true, turnId: "t1", requestMessageId: u1.id, startedAt: 10, updatedAt: 20,
        partialText: "streamed so far", appliedEventIds: ["ev-1"], toolCards: [{ itemId: "i1", name: "read_file", status: "done" }],
      }),
      continueAnswer: async () => { starts += 1; return { turnId: "t2" }; },
      ledger: new ContinueReceiptLedger({ file: tempFile() }),
    });
    const status = await (await fetch(`${base}/api/threads/${bot.threadId}/answer-status?messageId=${u1.id}`)).json() as Record<string, any>;
    expect(status.state).toBe("generating");
    expect(status.partialText).toBe("streamed so far");
    expect(status.live.toolCards).toHaveLength(1);
    expect(status.canContinue).toBe(false);
    const response = await fetch(`${base}/api/threads/${bot.threadId}/continue-answer`, {
      method: "POST", headers: { "content-type": "application/json" },
      body: JSON.stringify({ continueId: continueIdA, messageId: u1.id, confirmCost: true }),
    });
    expect(response.status).toBe(409);
    expect(await response.json()).toMatchObject({ code: "answer_still_generating", resubscribe: true });
    expect(starts).toBe(0);
  });

  it("degrades an old server and an unreliable ledger to read-only recovery", async () => {
    const store = new Store(() => sonnet);
    const { bot, u1 } = interruptedThread(store);
    // No recovery deps at all: the old-server shape.
    const oldBase = await serve(store);
    const oldStatus = await fetch(`${oldBase}/api/threads/${bot.threadId}/answer-recovery`);
    expect(oldStatus.status).toBe(501);
    expect(await oldStatus.json()).toMatchObject({ unsupported: true, verified: false });
    const oldContinue = await fetch(`${oldBase}/api/threads/${bot.threadId}/continue-answer`, {
      method: "POST", headers: { "content-type": "application/json" },
      body: JSON.stringify({ continueId: continueIdA, messageId: u1.id, confirmCost: true }),
    });
    expect(oldContinue.status).toBe(501);
    expect(await oldContinue.json()).toMatchObject({ code: "continue_unsupported", fallback: "read_only" });

    // A host that can continue but has no durable ledger must still offer read-only recovery only.
    let starts = 0;
    const memoryBase = await serve(store, {
      continueAnswer: async () => { starts += 1; return { turnId: "t2" }; },
      ledger: new ContinueReceiptLedger(),
    });
    const status = await (await fetch(`${memoryBase}/api/threads/${bot.threadId}/answer-recovery?messageId=${u1.id}`)).json() as Record<string, any>;
    expect(status.state).toBe("interrupted");
    expect(status.canContinue).toBe(false);
    expect(status.capabilities).toMatchObject({ safeContinue: false, idempotentContinue: false });
    expect(status.snapshot.messages.length).toBeGreaterThan(0);
    const response = await fetch(`${memoryBase}/api/threads/${bot.threadId}/continue-answer`, {
      method: "POST", headers: { "content-type": "application/json" },
      body: JSON.stringify({ continueId: continueIdA, messageId: u1.id, confirmCost: true }),
    });
    expect(response.status).toBe(501);
    expect(await response.json()).toMatchObject({ code: "continue_unsupported", fallback: "read_only" });
    expect(starts).toBe(0);
  });

  it("requires explicit cost confirmation and makes continuation idempotent across retries and restart", async () => {
    const store = new Store(() => sonnet);
    const { bot, u1 } = interruptedThread(store);
    const file = tempFile();
    const seen: Array<{ partialText: string; continueId: string; sourceTurnId: string }> = [];
    let starts = 0;
    const recovery = (): AnswerRecoveryDeps => ({
      ledger: new ContinueReceiptLedger({ file }),
      continueAnswer: async (input) => { starts += 1; seen.push({ partialText: input.partialText, continueId: input.continueId, sourceTurnId: input.sourceTurnId }); return { turnId: "t2" }; },
    });
    const base = await serve(store, recovery());
    const post = (body: unknown, target = base) => fetch(`${target}/api/threads/${bot.threadId}/continue-answer`, {
      method: "POST", headers: { "content-type": "application/json" }, body: JSON.stringify(body),
    });
    const noConfirm = await post({ continueId: continueIdA, messageId: u1.id });
    expect(noConfirm.status).toBe(400);
    expect(await noConfirm.json()).toMatchObject({ code: "cost_confirmation_required" });
    expect(starts).toBe(0);

    // Reads never start anything.
    const status = await (await fetch(`${base}/api/threads/${bot.threadId}/answer-status?sendId=${sendId}`)).json() as Record<string, any>;
    expect(status).toMatchObject({ state: "interrupted", runId: "t1", canContinue: true, partialText: "partial code" });
    expect(status.capabilities).toMatchObject({ safeContinue: true, idempotentContinue: true });
    expect(starts).toBe(0);

    const started = await post({ continueId: continueIdA, sendId, confirmCost: true });
    expect(started.status).toBe(200);
    expect(await started.json()).toMatchObject({
      ok: true, kind: "new_turn", continuedFromTurnId: "t1", turnId: "t2", requestMessageId: u1.id,
      replayed: false, newRequest: true, idempotent: true, mayHaveCost: true,
    });
    expect(starts).toBe(1);
    expect(seen[0]).toMatchObject({ partialText: "partial code", continueId: continueIdA, sourceTurnId: "t1" });

    // The response was lost: the same continueId replays the same turn, no new request.
    const replay = await post({ continueId: continueIdA, sendId, confirmCost: true });
    expect(replay.status).toBe(200);
    expect(await replay.json()).toMatchObject({ turnId: "t2", replayed: true, newRequest: false });
    expect(starts).toBe(1);

    // Another device with a fresh continueId sees the continuation already exists.
    const other = await post({ continueId: continueIdB, sendId, confirmCost: true });
    expect(other.status).toBe(409);
    expect(await other.json()).toMatchObject({ code: "already_continued", turnId: "t2", kind: "new_turn", replayed: true });
    expect(starts).toBe(1);

    // "Server restart": a fresh route stack and ledger reading the same receipt file.
    const restartedBase = await serve(store, recovery());
    const afterRestart = await post({ continueId: continueIdA, sendId, confirmCost: true }, restartedBase);
    expect(afterRestart.status).toBe(200);
    expect(await afterRestart.json()).toMatchObject({ turnId: "t2", replayed: true });
    const otherAfterRestart = await post({ continueId: continueIdB, sendId, confirmCost: true }, restartedBase);
    expect(otherAfterRestart.status).toBe(409);
    expect(await otherAfterRestart.json()).toMatchObject({ code: "already_continued", turnId: "t2" });
    expect(starts).toBe(1);
  });

  it("handles two devices continuing at the same moment with at most one request", async () => {
    const store = new Store(() => sonnet);
    const { bot, u1 } = interruptedThread(store);
    const gate = deferred<void>();
    let starts = 0;
    const base = await serve(store, {
      ledger: new ContinueReceiptLedger({ file: tempFile() }),
      continueAnswer: async () => { starts += 1; await gate.promise; return { turnId: "t2" }; },
    });
    const post = (continueId: string) => fetch(`${base}/api/threads/${bot.threadId}/continue-answer`, {
      method: "POST", headers: { "content-type": "application/json" },
      body: JSON.stringify({ continueId, messageId: u1.id, confirmCost: true }),
    });
    const first = post(continueIdA);
    // Let the first request reach the ledger and register its intent.
    await new Promise((resolve) => setTimeout(resolve, 80));
    const second = await post(continueIdB);
    expect(second.status).toBe(409);
    expect(["continue_in_progress", "already_continued"]).toContain(((await second.json()) as Record<string, any>).code);
    expect(starts).toBe(1);
    gate.resolve();
    const firstResponse = await first;
    expect(firstResponse.status).toBe(200);
    expect(await firstResponse.json()).toMatchObject({ turnId: "t2", replayed: false });
    const late = await post("cont_cccccccccccccccccccccccc");
    expect(late.status).toBe(409);
    expect(await late.json()).toMatchObject({ code: "already_continued", turnId: "t2" });
    expect(starts).toBe(1);
  });

  it("fails closed when a continuation outcome is unknown and refuses completed, stopped or unknown answers", async () => {
    const store = new Store(() => sonnet);
    const { bot, u1 } = interruptedThread(store);
    let starts = 0;
    const base = await serve(store, {
      ledger: new ContinueReceiptLedger({ file: tempFile() }),
      continueAnswer: async () => { starts += 1; throw new Error("socket dropped after dispatch"); },
    });
    const post = (target: string, body: unknown) => fetch(`${base}/api/threads/${target}/continue-answer`, {
      method: "POST", headers: { "content-type": "application/json" }, body: JSON.stringify(body),
    });
    const unknown = await post(bot.threadId, { continueId: continueIdA, messageId: u1.id, confirmCost: true });
    expect(unknown.status).toBe(503);
    expect(await unknown.json()).toMatchObject({ code: "continue_unconfirmed", fallback: "read_only" });
    const retry = await post(bot.threadId, { continueId: continueIdA, messageId: u1.id, confirmCost: true });
    expect(retry.status).toBe(503);
    expect(starts).toBe(1);

    // Stop row: never continue.
    store.appendMessage(bot.threadId, { role: "bot", kind: "activity", tool: { name: "stopped: You stopped this.", ok: true }, turnId: "t1", stoppedBy: { id: "p", name: "Sam" } });
    let otherStarts = 0;
    const stoppedBase = await serve(store, {
      ledger: new ContinueReceiptLedger({ file: tempFile() }),
      continueAnswer: async () => { otherStarts += 1; return { turnId: "t9" }; },
    });
    const stoppedStatus = await (await fetch(`${stoppedBase}/api/threads/${bot.threadId}/answer-status?messageId=${u1.id}`)).json() as Record<string, any>;
    expect(stoppedStatus.state).toBe("stopped");
    const stoppedPost = await fetch(`${stoppedBase}/api/threads/${bot.threadId}/continue-answer`, {
      method: "POST", headers: { "content-type": "application/json" },
      body: JSON.stringify({ continueId: continueIdA, messageId: u1.id, confirmCost: true }),
    });
    expect(stoppedPost.status).toBe(409);
    expect(await stoppedPost.json()).toMatchObject({ code: "answer_stopped" });
    expect(otherStarts).toBe(0);
  });

  it("rejects malformed identifiers, unknown threads and deterministic continuation refusals", async () => {
    const store = new Store(() => sonnet);
    const { bot, u1 } = interruptedThread(store);
    const base = await serve(store, {
      ledger: new ContinueReceiptLedger({ file: tempFile() }),
      continueAnswer: async () => { throw Object.assign(new Error("continuing is only available in a direct conversation"), { status: 409, code: "continue_unsupported" }); },
    });
    expect((await fetch(`${base}/api/threads/missing/answer-status`)).status).toBe(404);
    expect((await fetch(`${base}/api/threads/${bot.threadId}/answer-status?turnId=bad%20turn`)).status).toBe(400);
    const bad = await fetch(`${base}/api/threads/${bot.threadId}/continue-answer`, {
      method: "POST", headers: { "content-type": "application/json" },
      body: JSON.stringify({ continueId: "short", messageId: u1.id, confirmCost: true }),
    });
    expect(bad.status).toBe(400);
    const noTarget = await fetch(`${base}/api/threads/${bot.threadId}/continue-answer`, {
      method: "POST", headers: { "content-type": "application/json" },
      body: JSON.stringify({ continueId: continueIdA, confirmCost: true }),
    });
    expect(noTarget.status).toBe(400);
    const refused = await fetch(`${base}/api/threads/${bot.threadId}/continue-answer`, {
      method: "POST", headers: { "content-type": "application/json" },
      body: JSON.stringify({ continueId: continueIdA, messageId: u1.id, confirmCost: true }),
    });
    expect(refused.status).toBe(409);
    expect(await refused.json()).toMatchObject({ code: "continue_unsupported", fallback: "read_only" });
  });
});
