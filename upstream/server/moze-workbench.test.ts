import { expect, it, afterEach, vi } from "vitest";
import { mkdtempSync, readFileSync, rmSync, writeFileSync } from "node:fs";
import { tmpdir } from "node:os";
import { join } from "node:path";
import { launchVerificationServer, runControlOmb } from "../scripts/control-omb.ts";
import { MozeWorkbench, workStatus, reviewPlan, workbenchRoutes } from "./moze-workbench.ts";
import type { Store, Message, TaskRecord } from "./store.ts";
import type { RouteContext } from "./routes/table.ts";

const roots: string[] = [];
function temp() {
  const dir = mkdtempSync(join(tmpdir(), "moze-check-"));
  roots.push(dir);
  return dir;
}
afterEach(() => {
  vi.unstubAllEnvs();
  vi.unstubAllGlobals();
  for (const root of roots.splice(0)) rmSync(root, { recursive: true, force: true });
});
const botId = "fixture";
const projectId = "alpha";
const threadId = "tid";
const store = {
  bots: [{ id: botId }],
  project: (b: string, p: string) => (b === botId && p === projectId ? { id: p } : null),
  taskByThread: () => ({ threadId, projectId }),
} as unknown as Store;
const example = {
  action: "saveNote",
  botId,
  projectId,
  text: "Remember Alpha",
  kind: "fact",
  locked: true,
  expires: 0,
  revision: 0,
};
it("isolates project notes, honors lock, TTL and optimistic concurrency after restart", () => {
  const root = temp();
  const initial = new MozeWorkbench(root);
  initial.run(store, () => false, example);
  const state = new MozeWorkbench(root);
  const run = (body: unknown) => state.run(store, () => false, body) as any;
  expect(state.context(botId, projectId)).toContain("Remember Alpha");
  expect(state.context(botId, "other")).toBe("");
  expect(state.context("other", projectId)).toBe("");
  const id = run({ action: "notes", botId, projectId }).notes[0].id;
  expect(() => run({ ...example, revision: 1 })).toThrow(/已经存在/);
  expect(() => run({ ...example, id, revision: 1, text: "changed" })).toThrow(/解锁/);
  expect(() => run({ action: "removeNote", id, botId, projectId, revision: 1 })).toThrow(/解锁/);
  expect(() => run({ ...example, id, locked: false })).toThrow(/刷新/);
  run({ ...example, id, locked: false, revision: 1 });
  run({ ...example, id, locked: false, revision: 2, expires: 1000 });
  expect(state.context(botId, projectId, 999)).toContain("Remember Alpha");
  expect(state.context(botId, projectId, 1000)).toBe("");
  run({ action: "removeNote", id, botId, projectId, revision: 3 });
  expect(state.context(botId, projectId, 0)).toBe("");
  expect(() => run({ ...example, projectId: "elsewhere", revision: 4 })).toThrow(/project/);
});
it("does not overwrite damaged state or save recognized credentials", () => {
  const root = temp();
  const state = new MozeWorkbench(root);
  expect(() =>
    state.run(store, () => false, { ...example, text: "Authorization: Bearer sk-abcdefghijklmno123456789123456789" }),
  ).toThrow();
  const path = join(root, "moze-workbench.json");
  writeFileSync(path, "{");
  expect(() => new MozeWorkbench(root).run(store, () => false, example)).toThrow();
  expect(readFileSync(path, "utf8")).toBe("{");
});
it("shares the review allowance across concurrent calls and later checkpoints", async () => {
  const source = { generateText: vi.fn(async () => "ok") };
  const rule = { botId, threadId, mode: "team" as const, rounds: 1, calls: 2 };
  const plan = reviewPlan({}, rule, source);
  expect(plan.config?.maxDebateRounds).toBe(1);
  await Promise.all([1, 2, 3, 4].map(() => plan.runner.generateText("engine", "m", "review")));
  expect(plan.remaining()).toBe(false);
  expect(await plan.runner.generateText("engine", "m", "follow-up")).toBeNull();
  expect(source.generateText).toHaveBeenCalledTimes(2);
  expect(reviewPlan({ enabled: true }, { ...rule, mode: "solo" }, source).config?.enabled).toBe(false);
  expect(reviewPlan(undefined, undefined, source).config).toBeUndefined();
});
it("does not present idle, interrupted or waiting chats as finished", () => {
  const t = {} as TaskRecord;
  const events = [{ role: "bot", turnSucceeded: true }] as Message[];
  expect(workStatus(t, false, events)).toBe("done");
  expect(workStatus(t, false, [...events, { role: "user" } as Message])).toBe("idle");
  expect(workStatus({ ...t, activity: "waiting-on-you" }, true, [])).toBe("waiting");
  expect(workStatus({ ...t, activity: "no-signal" }, true, [])).toBe("interrupted");
  expect(workStatus(t, true, events)).toBe("running");
  expect(workStatus(t, false, [{ role: "bot", turnSucceeded: false } as Message])).toBe("failed");
  expect(workStatus(t, false, [{ role: "user", requestCancelled: true } as Message])).toBe("stopped");
});
it("denies non-owner sessions before reading or mutating state", async () => {
  const reply = vi.fn();
  const route = workbenchRoutes(
    new MozeWorkbench(temp()),
    store,
    () => false,
    () => {
      throw Error("changed");
    },
  );
  await route({
    path: "/api/moze/workbench",
    method: "POST",
    auth: { kind: "session", scopes: ["client"] },
    json: reply,
  } as unknown as RouteContext);
  expect(reply.mock.calls[0][1]).toBe(403);
});
it("notifies only watched turns and never includes chat text", async () => {
  const root = temp();
  const descriptor = join(root, "bridge.json");
  writeFileSync(descriptor, JSON.stringify({ port: 12345, token: "a".repeat(64) }));
  vi.stubEnv("OMB_ANDROID_APP", "1");
  vi.stubEnv("OMB_ANDROID_BRIDGE_FILE", descriptor);
  const send = vi.fn(async (..._args: unknown[]) => new Response("{}"));
  vi.stubGlobal("fetch", send);
  const state = new MozeWorkbench(root);
  await state.settled(botId, threadId, "first", true);
  state.run(store, () => false, { action: "watch", botId, threadId, enabled: true, revision: 0 });
  await state.settled(botId, threadId, "next", true);
  await state.settled(botId, threadId, "next", true);
  expect(send).toHaveBeenCalledTimes(1);
  const args = JSON.parse((send.mock.calls[0][1] as RequestInit).body as string).args;
  // 507: the watched-task notification carries its stable notice id (hash of
  // botId/threadId/turnId) so tapping it resolves the exact run, never chat text.
  expect(Object.keys(args).sort()).toEqual(["body", "botId", "noticeId", "threadId", "title"]);
  expect(args.threadId).toBe(threadId);
  expect(args.noticeId).toMatch(/^[0-9a-f]{64}$/);
});
it("queues watched local notifications durably and retries after failure until a 2xx", async () => {
  const root = temp();
  const descriptor = join(root, "bridge.json");
  writeFileSync(descriptor, JSON.stringify({ port: 12345, token: "a".repeat(64) }));
  vi.stubEnv("OMB_ANDROID_APP", "1");
  vi.stubEnv("OMB_ANDROID_BRIDGE_FILE", descriptor);
  const send = vi.fn();
  vi.stubGlobal("fetch", send);
  const listStore = {
    bots: [{ id: botId, name: "Bot", modelSelection: { model: "m" } }],
    tasks: () => [],
    taskByThread: (b: string, t: string) => b === botId && t === threadId ? { threadId, projectId } : undefined,
  } as unknown as Store;
  const state = new MozeWorkbench(root);
  state.run(listStore, () => false, { action: "watch", botId, threadId, enabled: true, revision: 0 });
  const outboxFile = join(root, "moze-workbench.notify-outbox.json");
  send.mockRejectedValueOnce(new Error("offline"));
  await state.settled(botId, threadId, "turn-queued", true);
  expect(send).toHaveBeenCalledTimes(1);
  expect(JSON.parse(readFileSync(outboxFile, "utf8")).entries).toHaveLength(1);
  expect(readFileSync(outboxFile, "utf8")).not.toContain("turn-queued");
  // A non-2xx response keeps the entry pending across restart and list().
  send.mockResolvedValueOnce(new Response("", { status: 503 }));
  const restarted = new MozeWorkbench(root);
  restarted.run(listStore, () => false, { action: "list" });
  await vi.waitFor(() => expect(send).toHaveBeenCalledTimes(2));
  await new Promise((resolve) => setTimeout(resolve, 10));
  expect(JSON.parse(readFileSync(outboxFile, "utf8")).entries).toHaveLength(1);
  // Next list() retries; a 2xx removes it and a replayed settled turn does not resend.
  send.mockResolvedValueOnce(new Response("{}"));
  restarted.run(listStore, () => false, { action: "list" });
  await vi.waitFor(() => expect(send).toHaveBeenCalledTimes(3));
  await vi.waitFor(() => expect(JSON.parse(readFileSync(outboxFile, "utf8")).entries).toEqual([]));
  await restarted.settled(botId, threadId, "turn-queued", true);
  expect(send).toHaveBeenCalledTimes(3);
  // A later settled() drains pending entries queued by another turn too.
  send.mockRejectedValueOnce(new Error("offline-2"));
  await restarted.settled(botId, threadId, "turn-next", false);
  expect(send).toHaveBeenCalledTimes(4);
  send.mockResolvedValue(new Response("{}"));
  await restarted.settled(botId, threadId, "turn-third", true);
  expect(send).toHaveBeenCalledTimes(6);
  await vi.waitFor(() => expect(JSON.parse(readFileSync(outboxFile, "utf8")).entries).toEqual([]));
  const bodies = send.mock.calls.map((call) => JSON.parse((call[1] as RequestInit).body as string).args);
  expect(bodies.find((args) => args.botId === botId && args.body.includes("问题"))).toBeTruthy();
});

it("runs project creation, real dispatch, scoped recall, task history and ungrouping on a disposable server", async () => {
  const fixture = await launchVerificationServer();
  const { url, dataDir } = fixture.info;
  const control = async (...args: string[]) => (await runControlOmb([...args, "--url", url])) as any;
  const call = async (body: object, status = 200) => {
    const res = await fetch(url + "/api/moze/workbench", {
      method: "POST",
      headers: { origin: url, "content-type": "application/json" },
      body: JSON.stringify(body),
    });
    const result = (await res.json()) as any;
    expect(res.status, JSON.stringify(result).slice(0, 250)).toBe(status);
    return result;
  };
  try {
    const bot = (await control("new-bot", "--name", "Project test")).bot;
    const botId = bot.id;
    const projectId = (await call({ action: "project", botId, name: "Sample" })).project.id;
    const threadId = (await call({ action: "newChat", botId, projectId })).threadId;
    const ids = { botId, threadId };
    await call({ ...example, botId, projectId, source: threadId });
    await call({ action: "policy", ...ids, mode: "solo", revision: 1, calls: 2, rounds: 1 });
    await call({ action: "move", ...ids }, 409);
    const send = async (tid: string) => {
      expect((await control("send", "--bot", botId, "--task", tid, "--text", "Hello fixture")).success).toBe(true);
      expect((await control("wait", "--bot", botId, "--task", tid, "--timeout", "25")).status).toBe("settled");
      return JSON.stringify(JSON.parse(readFileSync(join(dataDir, "fake-claude-dump.json"), "utf8")).prompt);
    };
    expect(await send(threadId)).toContain("Remember Alpha");
    const detail = await call({ action: "detail", ...ids });
    expect(detail.status).toBe("done");
    expect(detail.policy.mode).toBe("solo");
    expect(detail.events.some((e: any) => e.text.includes("Hello fixture"))).toBe(true);
    expect((await call({ action: "list" })).tasks.find((t: any) => t.threadId === threadId)).toMatchObject({
      projectId,
      busy: false,
      status: "done",
    });
    expect(await send(bot.threadId ?? bot.activeTaskId)).not.toContain("Remember Alpha");
    await call({ action: "move", ...ids, from: projectId });
    expect((await call({ action: "detail", ...ids })).projectId).toBeUndefined();
  } finally {
    await fixture.close();
  }
}, 120000);
