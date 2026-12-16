import { expect, it, vi } from "vitest";
import { MozeWorkbench, workbenchRoutes } from "./moze-workbench.ts";
import type { RouteContext } from "./routes/table.ts";
import type { Store, Message } from "./store.ts";
import type { Peer } from "./moze-draft-handoff.ts";
import { mkdtempSync, rmSync } from "node:fs";
import { tmpdir } from "node:os";
import { join } from "node:path";

function fixture() {
  const root = mkdtempSync(join(tmpdir(), "history-test-"));
  const bots = [
    { id: "b", name: "Lab", projects: [{ id: "p", name: "Physics" }], modelSelection: { model: "Reason" } },
    { id: "hidden", hidden: true },
  ];
  const tasks = Array.from({ length: 105 }, (_, i) => ({
    threadId: "t" + String(i).padStart(3, "0"), title: "Q " + i, createdAt: Math.floor((200-i)/2),
    projectId: i % 2 ? "p" : undefined, private: i === 101, archivedAt: i === 102 ? 9 : undefined,
    routineRunId: i === 103 ? "routine" : undefined, botApi: i === 104,
  }));
  const tail = vi.fn((threadId: string, _limit: number) => ({
    activeLeafId: "answer", hasMore: false,
    messages: [{ role: "bot", id: "answer", parentId: null, text: "NEVER RETURN", turnSucceeded: Number(threadId.slice(1)) < 91 }] as Message[],
  }));
  const store = { bots, tasks: (id: string) => {
      if (id !== "b") throw new Error("hidden");
      return tasks;
    }, taskByThread: (_: string, id: string) => tasks.find((t) => t.threadId === id),
    activePath: vi.fn(() => { throw new Error("unbounded hydration"); }), messagesTail: tail,
    project: (_: string, id: string) => bots[0].projects?.find((p) => p.id === id),
  } as unknown as Store;
  const work = new MozeWorkbench(root);
  rmSync(root, { force: true, recursive: true });
  const peer: Peer = { origin: "companion", device: "paired" };
  const read = (filters: Record<string, unknown> = {}, source: Peer = peer) =>
    work.run(store, () => false, { action: "history", ...filters }, source) as any;
  return { work, store, read, peer, tasks, tail };
}

it("pages tied timestamps without repeats and finds failures older than 60 under a hard read budget", () => {
  const { read, tail, store } = fixture();
  const ids: string[] = [];
  let cursor;
  do {
    tail.mockClear();
    const page = read({ cursor, limit: 13 });
    expect(page.scanned).toBeLessThanOrEqual(40);
    expect(page.tasks.length).toBeLessThanOrEqual(13);
    for (const row of page.tasks) ids.push(row.threadId);
    cursor = page.cursor;
  } while (cursor);
  expect(ids).toHaveLength(101);
  expect(new Set(ids).size).toBe(101);
  tail.mockClear();
  const one = read({ status: "failed" });
  expect(one.tasks).toEqual([]);
  expect(tail).toHaveBeenCalledTimes(40);
  expect(tail.mock.calls.every(([, limit]) => limit === 32)).toBe(true);
  const two = read({ status: "failed", cursor: one.cursor });
  const three = read({ status: "failed", cursor: two.cursor });
  expect(three.tasks[0]).toMatchObject({ threadId: "t091", status: "failed" });
  expect(three.tasks).toHaveLength(10);
  expect(three.cursor).toBeUndefined();
  expect(JSON.stringify(three)).not.toContain("NEVER RETURN");
  expect(store.activePath).not.toHaveBeenCalled();
});

it("isolates projects including unfiled; filters normalized metadata before reading status", () => {
  const { read, tail } = fixture();
  expect(read({ botId: "b", projectId: "p", query: "ＰＨＹＳＩＣＳ", status: "done" }).tasks.every((r: any) => r.projectId === "p")).toBe(true);
  expect(read({ botId: "b", projectId: null, query: "physics" }).tasks).toHaveLength(0);
  expect(read({ botId: "b", projectId: "p", query: "q 91" }).tasks[0].threadId).toBe("t091");
  tail.mockClear();
  expect(read({ query: "NEVER RETURN" }).tasks).toHaveLength(0);
  expect(read({ botId: "hidden" }).tasks).toHaveLength(0);
  expect(tail).not.toHaveBeenCalled();
});

it("rejects changed query, origin, stale item, tampering and excessive page limits", () => {
  const { work, store, read, tasks, peer } = fixture();
  const { cursor, tasks: [row] } = read({ limit: 1 });
  expect(() => read({ cursor, query: "lab" })).toThrow();
  expect(() => read({ cursor }, { origin: "companion", device: "other" })).toThrow();
  expect(() => read({ cursor: cursor + "x" })).toThrow();
  expect(() => read({ limit: 26 })).toThrow();
  expect(() => read({ projectId: "p" })).toThrow();
  tasks[0].projectId = "p";
  expect(() => work.run(store, () => false, {action: "detail", botId: row.botId, threadId: row.threadId, historyRef: row.historyRef}, peer)).toThrow(/刷新/);
});

it("follows only the active branch and reports an unresolved leaf without guessing", () => {
  const { read, tail } = fixture();
  const messages = [
    { role: "bot", id: "ok", parentId: null, turnSucceeded: true },
    { role: "bot", id: "sibling", parentId: null, turnSucceeded: false },
  ] as Message[];
  tail.mockReturnValue({ activeLeafId: "ok", hasMore: true, messages });
  expect(read({ limit: 1 }).tasks[0].status).toBe("done");
  tail.mockReturnValue({ activeLeafId: "evicted", hasMore: true, messages });
  expect(read({ limit: 1 })).toMatchObject({ unresolved: 1, tasks: [{ status: "older" }] });
  expect(read({ status: "failed" }).tasks).toHaveLength(0);
});

it("history never enters write checks, and refuses non-owners before body reads", async () => {
  const { work, store } = fixture();
  const writes = vi.fn();
  const route = workbenchRoutes(work, store, () => false, writes);
  const readBody = vi.fn(async () => ({ action: "history" }));
  const json = vi.fn();
  const call = (scope: string) => route({ req: { headers: {} }, res: { setHeader: vi.fn() }, path: "/api/moze/workbench",
    method: "POST", auth: { kind: "session", scopes: [scope] }, json, readBody } as unknown as RouteContext);
  await call("client");
  expect(readBody).not.toHaveBeenCalled();
  expect(json.mock.calls[0][1]).toBe(403);
  await call("admin");
  expect(json.mock.calls[1][1]).toBe(200);
  expect(writes).not.toHaveBeenCalled();
});

it("lists 10,000 tasks in bounded pages with old approvals first and no transcript fallback", () => {
  const { work, store, peer, tasks, tail } = fixture();
  tasks.splice(0, tasks.length);
  for (let i=0;i<10000;i++) tasks.push({threadId:"t"+i, createdAt:Math.floor(i/100), title:"Task",
    activity:i<65 ? "waiting-on-you" : ""} as any);
  const list = (cursor?: string, source = peer) => work.run(store,(_,id)=>id==="t70",
    { action:"list",cursor },source) as any;
  const first = list();
  expect(first).toMatchObject({total:10000,pending:65});
  expect(first.tasks).toHaveLength(60);
  expect(first.tasks.every((t:any) => t.status==="waiting")).toBe(true);
  expect(tail).toHaveBeenCalledTimes(60);
  expect(tail.mock.calls.every(([,limit])=>limit===16)).toBe(true);
  expect(() => list(first.cursor,{origin:"local"})).toThrow();
  expect(() => list(first.cursor+"x")).toThrow();
  const second = list(first.cursor);
  expect(second.tasks.slice(0,5).every((t:any)=>t.status==="waiting")).toBe(true);
  expect(second.tasks[5]).toMatchObject({threadId:"t70",status:"running"});
  expect(new Set([...first.tasks,...second.tasks].map((t:any)=>t.threadId)).size).toBe(120);
  expect(store.activePath).not.toHaveBeenCalled();
});

it("exposes unresolved active branches without accepting a sibling result", () => {
  const { work,store,peer,read,tail } = fixture();
  tail.mockImplementation(() => ({activeLeafId:"missing",hasMore:true,
    messages:[{id:"other",parentId:null,role:"bot",turnSucceeded:true}] as Message[]}));
  const page = work.run(store,()=>false,{ action:"list" },peer) as any;
  expect(page.total).toBe(101);
  expect(page.tasks.every((row:any)=>row.status==="older")).toBe(true);
  expect(read({status:"older"}).tasks).toHaveLength(16);
  expect(read({status:"done"}).tasks).toEqual([]);
  expect(store.activePath).not.toHaveBeenCalled();
});

it("checks only the original branch in a bounded second window, cursor-bound to verification mode",()=>{
  const {read,tail}=fixture();
  tail.mockImplementation((_threadId,limit)=>({activeLeafId:"main",hasMore:true,
    messages:[{id:"side",parentId:null,role:"bot",turnSucceeded:true},
      ...(limit===128?[{id:"main",parentId:null,role:"bot",turnSucceeded:false}]:[])] as Message[]}));
  const unresolved=read({status:"older"});
  expect(unresolved.tasks[0].status).toBe("older");
  expect(()=>read({status:"older",verify:true,cursor:unresolved.cursor})).toThrow();
  expect(read({status:"older",verify:true,query:"q 91"}).tasks).toEqual([]);
  expect(read({status:"all",verify:true,query:"q 91"}).tasks[0]).toMatchObject({threadId:"t091",status:"failed"});
  expect(read({status:"failed",verify:true,query:"q 91"}).tasks[0].status).toBe("failed");
  expect(tail.mock.calls.every(([,n])=>n===32||n===128)).toBe(true);
});

it("recomputes unresolved status after verify for both resolved and still-older branches", () => {
  const { read, tail } = fixture();
  tail.mockImplementation((_threadId, limit) => limit === 128
    ? { activeLeafId: "main", hasMore: true, messages: [{ id: "main", parentId: null, role: "bot", turnSucceeded: false }] as Message[] }
    : { activeLeafId: "main", hasMore: true, messages: [{ id: "side", parentId: null, role: "bot", turnSucceeded: true }] as Message[] });
  const resolved = read({ status: "older", verify: true, limit: 5 });
  expect(resolved.tasks).toEqual([]);
  expect(resolved.unresolved).toBe(0);
  expect(read({ status: "failed", verify: true, limit: 5 }).tasks.every((row: any) => row.status === "failed")).toBe(true);
  tail.mockImplementation(() => ({ activeLeafId: "evicted", hasMore: true,
    messages: [{ id: "side", parentId: null, role: "bot", turnSucceeded: true }] as Message[] }));
  const older = read({ status: "older", verify: true, limit: 5 });
  expect(older.unresolved).toBe(5);
  expect(older.tasks).toHaveLength(5);
  expect(older.tasks.every((row: any) => row.status === "older")).toBe(true);
  expect(read({ status: "done", verify: true, limit: 5 }).tasks).toEqual([]);
});

it("expands a redacted excerpt only after scope and active message identity are checked",()=>{
  const {store,work,peer}=fixture();
  let text="甲".repeat(799)+"限";
  store.activePath=()=>[{id:"m",role:"bot",kind:"text",text}] as Message[];
  const ids={botId:"b",threadId:"t002"};
  const detail=work.run(store,()=>false,{...ids,action:"detail"},peer) as any;
  expect(detail.events[0].text).toHaveLength(600);
  const input={...ids,action:"noteSource",message:"m",ref:detail.events[0].noteRef};
  expect(work.run(store,()=>false,input,peer)).toMatchObject({text});
  expect(()=>work.run(store,()=>false,input,{origin:"local"})).toThrow();
  text+="changed";
  expect(()=>work.run(store,()=>false,input,peer)).toThrow();
});
