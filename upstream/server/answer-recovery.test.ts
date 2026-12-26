import { mkdtempSync, readFileSync, rmSync, writeFileSync } from "node:fs";
import { tmpdir } from "node:os";
import { join } from "node:path";
import { afterEach, describe, expect, it } from "vitest";

import { PERSON_STOPPED_TURN_NAME, STOPPED_TURN_NAME } from "../shared/client-cancel.ts";
import {
  CONTINUE_ANSWER_PROMPT, ContinueReceiptLedger, LiveAnswerTracker, recoveryCapabilities, resolveAnswerStatus,
} from "./answer-recovery.ts";
import type { RuntimeEvent } from "./contracts.ts";
import type { Message } from "./store.ts";

const dirs: string[] = [];
afterEach(() => {
  for (const dir of dirs.splice(0)) rmSync(dir, { recursive: true, force: true });
});
function tempLedgerFile(): string {
  const dir = mkdtempSync(join(tmpdir(), "moze-answer-recovery-"));
  dirs.push(dir);
  return join(dir, "continue-receipts.json");
}

let clock = 1_000;
function msg(partial: Partial<Message> & Pick<Message, "id" | "role" | "kind">): Message {
  clock += 1;
  return { at: partial.at ?? clock, ...partial } as Message;
}
const user = (id: string, extra: Partial<Message> = {}) => msg({ id, role: "user", kind: "text", text: "question", ...extra });
const botText = (id: string, text: string, extra: Partial<Message> = {}) => msg({ id, role: "bot", kind: "text", text, ...extra });
const activity = (id: string, name: string, extra: Partial<Message> = {}) =>
  msg({ id, role: "bot", kind: "activity", tool: { name, ok: true }, ...extra });

function event(partial: Partial<RuntimeEvent> & { type: RuntimeEvent["type"]; threadId: string }): RuntimeEvent {
  clock += 1;
  return {
    eventId: `ev-${clock}`,
    provider: "mock",
    createdAt: new Date(clock).toISOString(),
    ...partial,
  } as RuntimeEvent;
}

describe("resolveAnswerStatus (item 20)", () => {
  const caps = { safeContinue: true, idempotentContinue: true };

  it("distinguishes still generating, completed, interrupted, stopped and unknown", () => {
    const u1 = user("u1", { sendId: "send_1234567890123456" });
    const reply = botText("r1", "final answer", { turnId: "t1", requestMessageId: "u1", turnTerminal: true, turnSucceeded: true });

    const generating = resolveAnswerStatus({
      messages: [u1],
      target: { sendId: u1.sendId },
      live: {
        busy: true, turnId: "t1", requestMessageId: "u1", startedAt: 10, updatedAt: 20,
        partialText: "partial text", appliedEventIds: [], toolCards: [],
      },
      capabilities: caps,
    });
    expect(generating.state).toBe("generating");
    expect(generating.runId).toBe("t1");
    expect(generating.partialText).toBe("partial text");
    expect(generating.canContinue).toBe(false);

    const completed = resolveAnswerStatus({ messages: [u1, reply], target: { sendId: u1.sendId }, capabilities: caps });
    expect(completed.state).toBe("completed");
    expect(completed.replyMessageId).toBe("r1");
    expect(completed.replyText).toBe("final answer");
    expect(completed.runId).toBe("t1");
    expect(completed.canContinue).toBe(false);

    const failed = resolveAnswerStatus({
      messages: [u1, activity("e1", "error: provider went away")],
      target: { sendId: u1.sendId },
      live: {
        busy: false, turnId: "t1", requestMessageId: "u1", startedAt: 10, updatedAt: 20,
        partialText: "half a code block", appliedEventIds: [], toolCards: [], ended: "interrupted",
      },
      capabilities: caps,
    });
    expect(failed.state).toBe("interrupted");
    expect(failed.partialText).toBe("half a code block");
    expect(failed.canContinue).toBe(true);

    const stopped = resolveAnswerStatus({
      messages: [u1, botText("p1", "partial", { turnId: "t1", requestMessageId: "u1", turnSucceeded: false }), activity("s1", PERSON_STOPPED_TURN_NAME, { turnId: "t1" })],
      target: { sendId: u1.sendId },
      capabilities: caps,
    });
    expect(stopped.state).toBe("stopped");
    expect(stopped.reason).toBe("user_stopped");
    expect(stopped.canContinue).toBe(false);

    const unknown = resolveAnswerStatus({
      messages: [u1, activity("a1", "read_file", { turnId: "t1", requestMessageId: "u1" })],
      target: { sendId: u1.sendId },
      capabilities: caps,
    });
    expect(unknown.state).toBe("unknown");
    expect(unknown.reason).toBe("no_terminal");
    expect(unknown.canContinue).toBe(false);
  });

  it("never guesses interrupted for a missing request and keeps client stops separate from user stops", () => {
    expect(resolveAnswerStatus({ messages: [user("u1")], target: { sendId: "send_missing_1234567890" } }).state).toBe("unknown");
    expect(resolveAnswerStatus({ messages: [user("u1")], target: { sendId: "send_missing_1234567890" } }).reason).toBe("missing_request");
    const clientStopped = resolveAnswerStatus({
      messages: [user("u1"), activity("s1", STOPPED_TURN_NAME, { turnId: "t1", requestMessageId: "u1" })],
      target: { messageId: "u1" },
      capabilities: caps,
    });
    expect(clientStopped.state).toBe("interrupted");
    expect(clientStopped.reason).toBe("client_stopped");
    expect(clientStopped.canContinue).toBe(true);
  });

  it("does not let another device's live stop row revive a person-stopped answer", () => {
    const stopped = resolveAnswerStatus({
      messages: [user("u1"), activity("s1", "stopped: something", { turnId: "t1", requestMessageId: "u1", stoppedBy: { id: "p", name: "Sam" } })],
      target: { messageId: "u1" },
      capabilities: caps,
    });
    expect(stopped.state).toBe("stopped");
    expect(stopped.canContinue).toBe(false);
  });

  it("treats a live person stop as stopped without needing a stored row yet", () => {
    const status = resolveAnswerStatus({
      messages: [user("u1")],
      target: { messageId: "u1" },
      live: { busy: true, turnId: "t1", requestMessageId: "u1", startedAt: 1, updatedAt: 2, partialText: "kept", appliedEventIds: [], toolCards: [] },
      personStopped: true,
      capabilities: caps,
    });
    expect(status.state).toBe("stopped");
    expect(status.partialText).toBe("kept");
    expect(status.canContinue).toBe(false);
  });

  it("distinguishes a resumed old run from a new continuation turn sharing the request", () => {
    const u1 = user("u1");
    const first = botText("r1", "first part", { turnId: "t1", requestMessageId: "u1", turnSucceeded: false, turnTerminal: true });
    const generatingNext = resolveAnswerStatus({
      messages: [u1, first],
      target: { messageId: "u1" },
      live: { busy: true, turnId: "t2", requestMessageId: "u1", startedAt: 30, updatedAt: 40, partialText: "continued", appliedEventIds: [], toolCards: [] },
      capabilities: caps,
    });
    expect(generatingNext.state).toBe("generating");
    expect(generatingNext.runId).toBe("t2");
    const done = resolveAnswerStatus({
      messages: [u1, first, botText("r2", "rest of it", { turnId: "t2", requestMessageId: "u1", turnSucceeded: true, turnTerminal: true })],
      target: { messageId: "u1" },
      capabilities: caps,
    });
    expect(done.state).toBe("completed");
    expect(done.runId).toBe("t2");
    expect(done.replyMessageId).toBe("r2");
    // Old turn can still be verified by its own stable identifier.
    const old = resolveAnswerStatus({ messages: [u1, first], target: { turnId: "t1" }, capabilities: caps });
    expect(old.state).toBe("interrupted");
    expect(old.runId).toBe("t1");
  });

  it("keeps a live continuation turn generating even with an earlier untagged failure row", () => {
    const u1 = user("u1");
    const first = botText("r1", "partial", { turnId: "t1", requestMessageId: "u1", turnSucceeded: false, turnTerminal: true });
    const oldFailure = activity("e1", "error: previous run failed");
    const status = resolveAnswerStatus({
      messages: [u1, first, oldFailure],
      target: { messageId: "u1" },
      live: { busy: true, turnId: "t2", requestMessageId: "u1", startedAt: 5000, updatedAt: 6000, partialText: "continued text", appliedEventIds: [], toolCards: [] },
      capabilities: caps,
    });
    expect(status.state).toBe("generating");
    expect(status.runId).toBe("t2");
    expect(status.partialText).toBe("continued text");
  });

  it("keeps legacy answers completable and requires both capabilities for continue", () => {
    const legacy = resolveAnswerStatus({ messages: [user("u1"), botText("r1", "old reply")], target: { messageId: "u1" }, capabilities: caps });
    expect(legacy.state).toBe("completed");
    expect(legacy.reason).toBe("legacy_reply");
    const noIdem = resolveAnswerStatus({
      messages: [user("u1"), activity("e1", "error: boom")],
      target: { messageId: "u1" },
      capabilities: { safeContinue: true, idempotentContinue: false },
    });
    expect(noIdem.state).toBe("interrupted");
    expect(noIdem.canContinue).toBe(false);
    expect(noIdem.capabilities.safeContinue).toBe(false);
    expect(recoveryCapabilities({ safeContinue: true, idempotentContinue: false }).safeContinue).toBe(false);
  });
});

describe("LiveAnswerTracker (item 21)", () => {
  it("merges duplicate chunks, tool cards and long code blocks, then reports interruption", () => {
    const tracker = new LiveAnswerTracker();
    tracker.onEvent(event({ type: "turn.started", threadId: "th", turnId: "t1" }));
    const longCode = "```dart\n" + "final x = 1;\n".repeat(2_000) + "```";
    const delta = event({ type: "content.delta", streamKind: "assistant_text", delta: "part-", threadId: "th", turnId: "t1", eventId: "delta-1" });
    tracker.onEvent(delta);
    tracker.onEvent(delta); // duplicate event id
    tracker.onEvent(event({ type: "content.delta", streamKind: "assistant_text", delta: "two", threadId: "th", turnId: "t1" }));
    tracker.onEvent(event({ type: "item.started", itemType: "tool", title: "read_file", threadId: "th", turnId: "t1", itemId: "i1" }));
    tracker.onEvent(event({ type: "item.completed", itemType: "tool", ok: true, threadId: "th", turnId: "t1", itemId: "i1" }));
    const before = tracker.view("th");
    expect(before?.busy).toBe(true);
    expect(before?.partialText).toBe("part-two");
    expect(before?.toolCards).toEqual([{ itemId: "i1", name: "read_file", status: "done" }]);
    // item.completed carries the full item text and replaces streamed chunks.
    tracker.onEvent(event({ type: "item.completed", itemType: "assistant_text", text: longCode, threadId: "th", turnId: "t1" }));
    expect(tracker.view("th")?.partialText).toBe(longCode);
    tracker.onEvent(event({ type: "runtime.error", message: "connection dropped", terminal: true, threadId: "th", turnId: "t1" }));
    const ended = tracker.view("th");
    expect(ended?.busy).toBe(false);
    expect(ended?.ended).toBe("interrupted");
    expect(ended?.partialText).toBe(longCode);
    expect(ended?.partialText.length).toBeGreaterThan(20_000);
    // A fresh process has no in-memory live state; persisted rows decide instead.
    expect(new LiveAnswerTracker().view("th")).toBeNull();
  });

  it("pairs tracker state with stored rows after reconnect", () => {
    const tracker = new LiveAnswerTracker();
    const u1 = user("u1", { sendId: "send_1234567890123456" });
    tracker.onEvent(event({ type: "turn.started", threadId: "th", turnId: "t1" }));
    tracker.onEvent(event({ type: "content.delta", streamKind: "assistant_text", delta: "hello ", threadId: "th", turnId: "t1" }));
    const live = { ...tracker.view("th")!, requestMessageId: "u1" };
    const status = resolveAnswerStatus({ messages: [u1], target: { sendId: u1.sendId }, live, capabilities: { safeContinue: true, idempotentContinue: true } });
    expect(status.state).toBe("generating");
    expect(status.partialText).toBe("hello ");
    expect(status.live?.appliedEventIds).toHaveLength(1);
  });
});

describe("ContinueReceiptLedger (item 23)", () => {
  const id = (suffix: string) => `cont_${suffix.padEnd(24, "0")}`;

  it("replays a receipt after a lost response and across restart without starting twice", async () => {
    const file = tempLedgerFile();
    let starts = 0;
    const start = async () => ({ turnId: `turn-${++starts}` });
    const ledger = new ContinueReceiptLedger({ file });
    expect(ledger.reliable).toBe(true);
    const first = await ledger.run({ continueId: id("a"), threadId: "th", sourceTurnId: "t1", requestMessageId: "u1", start });
    expect(first.status).toBe("started");
    if (first.status !== "started") throw new Error("expected started");
    expect(first.receipt.turnId).toBe("turn-1");
    const replay = await ledger.run({ continueId: id("a"), threadId: "th", sourceTurnId: "t1", requestMessageId: "u1", start });
    expect(replay.status).toBe("replayed");
    expect(replay.status === "replayed" && replay.receipt.turnId).toBe("turn-1");
    // Server restart: a new ledger reads the receipt file.
    const restarted = new ContinueReceiptLedger({ file });
    const afterRestart = await restarted.run({ continueId: id("a"), threadId: "th", sourceTurnId: "t1", requestMessageId: "u1", start });
    expect(afterRestart.status).toBe("replayed");
    expect(starts).toBe(1);
    // Another device with a fresh continueId must not start a second turn.
    const otherDevice = await restarted.run({ continueId: id("b"), threadId: "th", sourceTurnId: "t1", requestMessageId: "u1", start });
    expect(otherDevice.status).toBe("already");
    expect(starts).toBe(1);
    // Same continueId on another answer is a conflict.
    const conflict = await restarted.run({ continueId: id("a"), threadId: "th", sourceTurnId: "t2", requestMessageId: "u2", start });
    expect(conflict.status).toBe("conflict");
    // The file stores identifiers only, never a message body or prompt.
    const raw = readFileSync(file, "utf8");
    expect(raw).not.toContain(CONTINUE_ANSWER_PROMPT);
    expect(Object.keys(JSON.parse(raw).receipts[0]).sort()).toEqual([
      "continueId", "createdAt", "fingerprint", "requestMessageId", "sourceTurnId", "state", "threadId", "turnId", "updatedAt",
    ]);
  });

  it("serializes two devices continuing simultaneously with different or identical ids", async () => {
    const file = tempLedgerFile();
    let starts = 0;
    let release!: () => void;
    const gate = new Promise<void>((resolve) => { release = resolve; });
    const start = async () => {
      starts += 1;
      await gate;
      return { turnId: "turn-shared" };
    };
    const ledger = new ContinueReceiptLedger({ file });
    const first = ledger.run({ continueId: id("first"), threadId: "th", sourceTurnId: "t1", requestMessageId: "u1", start });
    const second = await ledger.run({ continueId: id("second"), threadId: "th", sourceTurnId: "t1", requestMessageId: "u1", start });
    expect(second.status).toBe("in_progress");
    const sameId = ledger.run({ continueId: id("first"), threadId: "th", sourceTurnId: "t1", requestMessageId: "u1", start });
    release();
    const [one, coalesced] = await Promise.all([first, sameId]);
    expect(one.status).toBe("started");
    expect(coalesced.status).toBe("replayed");
    expect(starts).toBe(1);
    const late = await ledger.run({ continueId: id("third"), threadId: "th", sourceTurnId: "t1", requestMessageId: "u1", start });
    expect(late.status).toBe("already");
    expect(late.status === "already" && late.receipt.turnId).toBe("turn-shared");
    expect(starts).toBe(1);
  });

  it("fails closed without a reliable ledger or after an unknown start outcome", async () => {
    const memoryOnly = new ContinueReceiptLedger();
    expect(memoryOnly.reliable).toBe(false);
    const unavailable = await memoryOnly.run({ continueId: id("m"), threadId: "th", sourceTurnId: "t1", requestMessageId: "u1", start: async () => ({ turnId: "t" }) });
    expect(unavailable.status).toBe("unavailable");

    const dir = mkdtempSync(join(tmpdir(), "moze-answer-recovery-corrupt-"));
    dirs.push(dir);
    const corrupt = join(dir, "receipts.json");
    writeFileSync(corrupt, "{not json", "utf8");
    const corruptLedger = new ContinueReceiptLedger({ file: corrupt });
    expect(corruptLedger.reliable).toBe(false);

    const file = tempLedgerFile();
    let starts = 0;
    const ledger = new ContinueReceiptLedger({ file });
    const unknown = await ledger.run({
      continueId: id("u"), threadId: "th", sourceTurnId: "t1", requestMessageId: "u1",
      start: async () => { starts += 1; throw new Error("socket closed after dispatch"); },
    });
    expect(unknown.status).toBe("unknown");
    const retry = await ledger.run({
      continueId: id("u"), threadId: "th", sourceTurnId: "t1", requestMessageId: "u1",
      start: async () => { starts += 1; return { turnId: "again" }; },
    });
    expect(retry.status).toBe("unknown");
    expect(starts).toBe(1);

    // A deterministic refusal clears the receipt so the person can retry deliberately.
    const refused = ledger.run({
      continueId: id("r"), threadId: "th", sourceTurnId: "t2", requestMessageId: "u2",
      start: async () => { throw Object.assign(new Error("busy"), { status: 409 }); },
    });
    await expect(refused).rejects.toThrow("busy");
    expect(ledger.size).toBe(1);
  });
});
