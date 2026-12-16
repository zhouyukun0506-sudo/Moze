import { afterEach, expect, it, vi } from "vitest";
import { mkdtempSync, rmSync } from "node:fs";
import { tmpdir } from "node:os";
import { join } from "node:path";
import { MozeWorkbench, workbenchRoutes } from "./moze-workbench.ts";
import type { RouteContext } from "./routes/table.ts";
import type { Message, Store } from "./store.ts";

const roots: string[] = [];
afterEach(() => {
  vi.unstubAllEnvs();
  vi.unstubAllGlobals();
  for (const root of roots.splice(0)) rmSync(root, { recursive: true, force: true });
});

function detailFixture() {
  const root = mkdtempSync(join(tmpdir(), "workbench-takeover-"));
  roots.push(root);
  const messages = Array.from({ length: 260 }, (_, i) => ({
    id: "m" + i,
    at: 1000 + i,
    role: i % 2 === 0 ? "user" : "bot",
    kind: "text",
    text: "msg " + i,
    parentId: i ? "m" + (i - 1) : null,
    turnSucceeded: i % 2 ? true : undefined,
  } as unknown as Message));
  const task = { threadId: "thread", title: "T", createdAt: 1, updatedAt: 1000 };
  const store = {
    bots: [{ id: "bot", name: "Host", modelSelection: { model: "m", instanceId: "i" } }],
    tasks: () => [task],
    taskByThread: () => task,
    activePath: () => messages,
    messagesTail: () => null,
    projectBotForTask: () => undefined,
  } as unknown as Store;
  const work = new MozeWorkbench(root);
  const run = (input: Record<string, unknown>) => work.run(store, () => false, { botId: "bot", threadId: "thread", ...input }) as any;
  return { work, store, run, messages };
}

it("pages older active-path events in bounded slices without changing the detail shape", () => {
  const { run, messages } = detailFixture();
  const detail = run({ action: "detail" });
  expect(detail.earlier).toBe(true);
  expect(detail.events.map((event: any) => event.id)).toEqual(messages.slice(160).map((m) => m.id));
  expect(detail.lastEvent).toBe("m259");

  const firstOlder = run({ action: "detailEvents", before: detail.events[0].id });
  expect(firstOlder.earlier).toBe(true);
  expect(firstOlder.events.map((event: any) => event.id)).toEqual(messages.slice(60, 160).map((m) => m.id));
  expect(firstOlder.status).toBe(detail.status);
  expect(firstOlder.lastEvent).toBe("m259");

  const lastOlder = run({ action: "detailEvents", before: firstOlder.events[0].id });
  expect(lastOlder.earlier).toBe(false);
  expect(lastOlder.events.map((event: any) => event.id)).toEqual(messages.slice(0, 60).map((m) => m.id));

  // eventsBefore on detail selects the same older window; small limits stay bounded.
  const viaDetail = run({ action: "detail", eventsBefore: firstOlder.events[0].id });
  expect(viaDetail.events.map((event: any) => event.id)).toEqual(lastOlder.events.map((event: any) => event.id));
  const limited = run({ action: "detailEvents", before: "m160", limit: 10 });
  expect(limited.events.map((event: any) => event.id)).toEqual(messages.slice(150, 160).map((m) => m.id));
  expect(limited.earlier).toBe(true);
  expect(() => run({ action: "detailEvents", before: "m160", limit: 101 })).toThrow();
  expect(() => run({ action: "detailEvents", before: "missing" })).toThrow();

  const all = [...detail.events, ...firstOlder.events, ...lastOlder.events].map((event: any) => event.id);
  expect(new Set(all).size).toBe(260);
});

it("applies redaction and excerpt bounds to older event pages", () => {
  const { run, messages } = detailFixture();
  messages[0] = { ...messages[0], text: "甲".repeat(799) + "限Authorization: Bearer sk-abcdefghijklmnop123456789012345678" } as Message;
  const lastOlder = run({ action: "detailEvents", before: "m60" });
  const first = lastOlder.events[0];
  expect(first.id).toBe("m0");
  expect(first.text.length).toBeLessThanOrEqual(600);
  expect(first.clipped).toBe(true);
  expect(first.noteRef).toMatch(/^[a-f0-9]{64}$/);
  expect(first.text).not.toContain("sk-abcdefghijklmnop");
  // The clipped older excerpt can still be expanded only with its matching ref.
  const expanded = run({ action: "noteSource", message: "m0", ref: first.noteRef });
  expect(expanded.text.length).toBeGreaterThan(600);
  expect(() => run({ action: "noteSource", message: "m0", ref: "e".repeat(64) })).toThrow();
});

it("serves detailEvents through the owner route without calling beforeWrite", async () => {
  const { work, store } = detailFixture();
  const beforeWrite = vi.fn(() => { throw Error("changed"); });
  const route = workbenchRoutes(work, store, () => false, beforeWrite);
  const json = vi.fn();
  await route({
    req: { headers: {} }, res: { setHeader: vi.fn() }, path: "/api/moze/workbench", method: "POST",
    auth: { kind: "session", scopes: ["admin"] }, json,
    readBody: async () => ({ action: "detailEvents", botId: "bot", threadId: "thread", before: "m160" }),
  } as unknown as RouteContext);
  expect(beforeWrite).not.toHaveBeenCalled();
  expect(json.mock.calls[0][1]).toBe(200);
  expect(json.mock.calls[0][2].events).toHaveLength(100);
});
