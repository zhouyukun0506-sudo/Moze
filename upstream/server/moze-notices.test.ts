import { expect, it, afterEach, vi } from "vitest";
import { mkdtempSync, readFileSync, rmSync, writeFileSync, statSync } from "node:fs";
import { tmpdir } from "node:os";
import { join } from "node:path";
import { MozeWorkbench } from "./moze-workbench.ts";
import { MozeNotices } from "./moze-notices.ts";
import type { Store } from "./store.ts";

const dirs: string[] = [];
afterEach(() => {
  vi.unstubAllEnvs();
  vi.unstubAllGlobals();
  for (const dir of dirs.splice(0)) rmSync(dir, { recursive: true, force: true });
});

const scope = { botId: "bot", threadId: "thread" };
const store = {
  bots: [{ id: "bot", name: "Host", modelSelection: { model: "m", instanceId: "i" } }],
  tasks: () => [{ threadId: "thread", title: "Private text", createdAt: 1 }],
  taskByThread: (_b: string, tid: string) => ({ threadId: tid }),
  messagesTail: () => null,
} as unknown as Store;
const run = (state: MozeWorkbench, input: unknown) => state.run(store, () => false, input);
const list = (state: MozeWorkbench) => run(state, { action: "list" }) as { notices: { id: string; success: boolean }[] | null; revision: number; noticeGap: boolean };

function setup() {
  const root = mkdtempSync(join(tmpdir(), "moze-notice-"));
  dirs.push(root);
  const descriptor = join(root, "bridge.json");
  writeFileSync(descriptor, JSON.stringify({ port: 12345, token: "a".repeat(64) }));
  vi.stubEnv("OMB_ANDROID_APP", "1");
  vi.stubEnv("OMB_ANDROID_BRIDGE_FILE", descriptor);
  const send = vi.fn(async () => new Response("{}"));
  vi.stubGlobal("fetch", send);
  const state = new MozeWorkbench(root);
  run(state, { action: "watch", ...scope, enabled: true, revision: 0 });
  return { root, state, send, file: join(root, "moze-workbench.json.notices") };
}

it("persists watched receipts, never chat text, and never replays actions after restart", async () => {
  const { root, state, send, file } = setup();
  await state.settled("bot", "other", "no", true);
  await state.settled("bot", "thread", "first-private-turn", true);
  await state.settled("bot", "thread", "second-private-turn", false);
  expect(send).toHaveBeenCalledTimes(2);
  const restarted = new MozeWorkbench(root);
  await restarted.settled("bot", "thread", "first-private-turn", true);
  const pending = list(restarted).notices!;
  expect(pending.map((n) => n.success)).toEqual([false, true]);
  const ack = { action: "readNotice", ...scope, id: pending[0].id };
  expect(() => run(restarted, { ...ack, threadId: "other" })).toThrow("No such notice");
  expect(() => run(restarted, { ...ack, command: "resume" })).toThrow("Invalid workspace request");
  expect(run(restarted, ack)).toEqual({ read: true, id: ack.id });
  expect(run(restarted, ack)).toEqual({ read: true, id: ack.id });
  const fresh = new MozeWorkbench(root);
  await fresh.settled("bot", "thread", "second-private-turn", false);
  expect(list(fresh).notices).toEqual([pending[1]]);
  expect(list(fresh).revision).toBe(1);
  expect(send).toHaveBeenCalledTimes(2);
  expect(readFileSync(file, "utf8")).not.toMatch(/private-turn|Private text|command|token/);
  if (process.platform !== "win32") expect(statSync(file).mode & 0o777).toBe(0o600);
});

it("retains updates when delivery fails or the Android bridge is offline", async () => {
  const { state, root, send } = setup();
  send.mockRejectedValueOnce(new Error("offline"));
  await state.settled("bot", "thread", "a", false);
  vi.stubEnv("OMB_ANDROID_BRIDGE_FILE", "");
  await state.settled("bot", "thread", "b", true);
  expect(list(new MozeWorkbench(root)).notices).toHaveLength(2);
  expect(send).toHaveBeenCalledTimes(1);
});

it("filters hidden and archived scope and preserves a corrupt journal", async () => {
  const { file, state, send } = setup();
  await state.settled("bot", "thread", "a", true);
  const journal = new MozeNotices(file);
  expect(journal.pending([])).toEqual([]);
  expect(journal.pending([{ botId: "hidden", threadId: "thread" }])).toEqual([]);
  writeFileSync(file, "preserve me");
  await state.settled("bot", "thread", "b", false);
  expect(list(state).notices).toBeNull();
  expect(send).toHaveBeenCalledTimes(2);
  expect(readFileSync(file, "utf8")).toBe("preserve me");
});

it("limits the journal and deduplicates per bot and thread", () => {
  const { file } = setup();
  const journal = new MozeNotices(file);
  const entries = Array.from({length: 256}, (_, i) => ({
    ...scope, id: i.toString(16).padStart(64, "0"), success: true, at: 10, read: false,
  }));
  writeFileSync(file, JSON.stringify({version: 1, entries}));
  expect(journal.record("bot", "thread", "same", true)).toBe(true);
  expect(journal.record("bot", "thread", "same", true)).toBe(false);
  expect(journal.record("bot2", "thread", "same", true)).toBe(true);
  expect(journal.pending([scope])).toHaveLength(255);
  expect(journal.pending([scope, {botId:"bot2", threadId:"thread"}])).toHaveLength(256);
});

it("persists a gap marker when unread journal entries are evicted and clears it once acknowledged", async () => {
  const { root, file, state, send } = setup();
  const entries = Array.from({ length: 256 }, (_, i) => ({
    ...scope, id: i.toString(16).padStart(64, "0"), success: true, at: 10, read: false,
  }));
  writeFileSync(file, JSON.stringify({ version: 1, entries }));
  const journal = new MozeNotices(file);
  expect(journal.hasGap()).toBe(false);
  expect(journal.record("bot", "thread", "overflow-turn", true)).toBe(true);
  expect(journal.hasGap()).toBe(true);
  expect(list(state).noticeGap).toBe(true);
  const restarted = new MozeWorkbench(root);
  expect(list(restarted).noticeGap).toBe(true);
  expect(send).not.toHaveBeenCalled();
  const pending = journal.pending([scope])!;
  expect(pending).toHaveLength(256);
  for (const row of pending) expect(journal.markRead("bot", "thread", row.id)).toBe(true);
  expect(journal.hasGap()).toBe(false);
  expect(list(new MozeWorkbench(root)).noticeGap).toBe(false);
  expect(readFileSync(file, "utf8")).not.toContain("overflow-turn");
  const marker = join(root, "moze-workbench.json.notices.gaps");
  expect(readFileSync(marker, "utf8")).toBe("[]");
});
