import { afterEach, expect, it, vi } from "vitest";
import { mkdtempSync, rmSync } from "node:fs";
import { tmpdir } from "node:os";
import { join } from "node:path";
import { MozeWorkbench } from "./moze-workbench.ts";
import { LiveTurns } from "./live-turns.ts";
import { stopReachesLiveTurn } from "./person-stops.ts";
import { SendSequencer, acceptedSendMatch, parseSendId } from "./send-idempotency.ts";
import type { Store, Message } from "./store.ts";

const dirs: string[] = [];
afterEach(() => { for (const dir of dirs.splice(0)) rmSync(dir, { recursive: true, force: true }); });

function fixture() {
  const dir = mkdtempSync(join(tmpdir(), "moze-handoff-test-"));
  dirs.push(dir);
  const bot = { id: "bot", modelSelection: { model: "local", instanceId: "fixture" }, approvalMode: "ask", alwaysAllow: [] as string[] };
  const task = { threadId: "thread", activity: "", turnStartedAt: 1, archivedAt: 0 };
  const events = [{ id: "result", role: "bot", kind: "text", turnSucceeded: false }];
  const state = { busy: false };
  const live = new LiveTurns(() => state.busy);
  const store = {
    bots: [bot], taskByThread: (b: string, t: string) => b === bot.id && t === task.threadId ? task : undefined,
    activePath: () => events, projectBotForTask: () => bot, createTask: vi.fn(),
  } as unknown as Store;
  const snapshot = (threadId = task.threadId) =>
    new MozeWorkbench(dir, (id) => live.running(id)).run(store, () => state.busy, {
      action: "detail", botId: bot.id, threadId,
    }) as { botId: string; threadId: string; status: string; turnId?: string; resume?: { sendId: string; expectedActiveLeafId: string; expectedApprovalMode: string } };
  return { snapshot, task, state, events, bot, live, store };
}

it("reads a live run without dispatching and never stops the replacement turn", () => {
  const { snapshot, state, live, store } = fixture();
  state.busy = true;
  expect(snapshot().turnId).toBeUndefined();
  live.onEvent({ type: "turn.started", threadId: "thread", turnId: "a" });
  const seen = snapshot();
  expect(seen).toMatchObject({ botId: "bot", threadId: "thread", status: "running", turnId: "a" });
  expect(seen.resume).toBeUndefined();
  expect(snapshot()).toEqual(seen);
  expect(stopReachesLiveTurn(seen.turnId, live.running("thread"))).toBe(true);
  live.dispatchStarted("thread");
  live.onEvent({ type: "turn.started", threadId: "thread", turnId: "b" });
  live.onEvent({ type: "turn.completed", threadId: "thread", turnId: "a" });
  expect(snapshot().turnId).toBe("b");
  expect(stopReachesLiveTurn(seen.turnId, live.running("thread"))).toBe(false);
  expect(store.createTask).not.toHaveBeenCalled();
});

it("uses one receipt per branch tip across reconnects and coalesces concurrent confirmations", async () => {
  const { snapshot, events } = fixture();
  const a = snapshot().resume!;
  const b = snapshot().resume!;
  expect(a).toEqual(b);
  expect(a).toMatchObject({ expectedActiveLeafId: "result", expectedApprovalMode: "ask" });
  expect(parseSendId(a.sendId)).toBe(a.sendId);
  const sender = new SendSequencer();
  const dispatch = vi.fn(async () => "sent");
  await Promise.all([a, b].map((r) => sender.run(r.sendId, "resume", dispatch)));
  expect(dispatch).toHaveBeenCalledOnce();
  const saved = [{ role: "user", kind: "text", sendId: a.sendId, text: "resume" }] as Message[];
  expect(acceptedSendMatch(saved, b.sendId, "resume").kind).toBe("match");
  expect(acceptedSendMatch(saved, b.sendId, "other").kind).toBe("conflict");
  events[0].id = "other";
  expect(snapshot().resume?.sendId).not.toBe(a.sendId);
});

it("withholds continuation for ambiguous, parked, busy, unauthorized or outdated tasks", () => {
  const { snapshot, task, bot, state, events } = fixture();
  for (task.activity of ["waiting-on-you", "no-signal", "parked.computer"]) expect(snapshot().resume).toBeUndefined();
  task.activity = "";
  state.busy = true;
  expect(snapshot().resume).toBeUndefined();
  state.busy = false;
  bot.alwaysAllow = ["fixture"];
  expect(snapshot().resume).toBeUndefined();
  bot.approvalMode = "custom";
  expect(snapshot().resume).toBeUndefined();
  bot.approvalMode = "full";
  expect(snapshot().resume?.expectedApprovalMode).toBe("full");
  events.length = 0;
  expect(snapshot().resume).toBeUndefined();
  expect(() => snapshot("elsewhere")).toThrow(/No such conversation/);
  task.archivedAt = 1;
  expect(() => snapshot()).toThrow(/No such conversation/);
});
