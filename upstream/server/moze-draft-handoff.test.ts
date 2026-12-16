import { afterEach, expect, it, vi } from "vitest";
import { mkdtempSync, readFileSync, rmSync, writeFileSync } from "node:fs";
import type { IncomingMessage } from "node:http";
import { tmpdir } from "node:os";
import { join } from "node:path";
import type { RouteContext } from "./routes/table.ts";
import { MozeWorkbench, workbenchRoutes } from "./moze-workbench.ts";
import { createMozeBoards } from "./moze-boards.ts";
import { draftPeer, type Peer } from "./moze-draft-handoff.ts";
import { denyReason } from "../companion/src/routes.ts";
import type { RequestAuth } from "./request-auth.ts";
import type { Store } from "./store.ts";

const paths: string[] = [];
afterEach(() => {
  for (const path of paths.splice(0)) rmSync(path, { force: true, recursive: true });
  vi.restoreAllMocks();
});
const phone: Peer = { origin: "companion", device: "phone-A" };
const host: Peer = { origin: "host" };
const ids = { botId: "bot", threadId: "task" };
function fixture() {
  const dir = mkdtempSync(join(tmpdir(), "draft-test-"));
  paths.push(dir);
  const boards = createMozeBoards(dir);
  const board = boards.create({ title: "Project", threadId: ids.threadId });
  const data = { title: "User draft", type: "note" as const, content: { markdown: "Original" } };
  boards.put(board.id, "draft", data, { author: "person" });
  boards.put(board.id, "not-mine", data, { author: "agent" });
  const task = { threadId: ids.threadId, activity: "" };
  const bot = { id: "bot", modelSelection: { model: "local" }, approvalMode: "ask" };
  const leaf = { id: "leaf", role: "bot", kind: "text", turnSucceeded: true };
  const store = { bots: [bot], taskByThread: (b: string, t: string) => b === bot.id && t === task.threadId ? task : undefined,
    projectBotForTask: () => bot, activePath: () => [leaf], createTask: vi.fn() } as unknown as Store;
  const start = () => new MozeWorkbench(dir, undefined, boards);
  let work = start();
  const run = (peer: Peer, args: Record<string, unknown>) => work.run(store, () => false, { ...ids, ...args }, peer) as any;
  const view = (peer = phone) => run(peer, { action: "detail" });
  const offer = view().draftHandoff.drafts[0];
  const request = { action: "draftPropose", binding: offer.binding, receipt: offer.receipt, text: "Notes" };
  const propose = () => run(phone, request);
  const decision = () => ({ action: "draftDecision", binding: offer.binding, receipt: offer.receipt,
    proposal: view(host).draftHandoff.drafts[0]?.proposal, approve: true });
  return { run, view, dir, request, propose, decision, task, leaf, board, boards, store, restart: () => { work = start(); } };
}

it("the companion permits only the existing workbench path, not generic guarded sends", () => {
  const post = (path: string) => denyReason({ authenticated: true, method: "POST", path });
  expect(post("/api/moze/workbench")).toBeNull();
  expect(post("/api/bots/bot/messages/guarded")?.status).toBe(404);
  expect(denyReason({ authenticated: false, method: "POST", path: "/api/moze/workbench" })?.status).toBe(401);
});

it("a forwarded header can never grant local approval; native grant needs owner bearer on loopback", () => {
  const owner = { kind: "session", via: "bearer", scopes: ["admin"], session: { label: "Moze local desktop" } } as unknown as RequestAuth;
  const request = (headers = {}, address = "127.0.0.1") => ({ headers, socket: { remoteAddress: address } }) as IncomingMessage;
  expect(draftPeer(owner, request()).origin).toBe("host");
  expect(draftPeer(owner, request({}, "192.0.2.1")).origin).not.toBe("host");
  expect(draftPeer(owner, request({ "x-openmausbot-companion": "1" })).origin).not.toBe("host");
  const proxy = { kind: "loopback", companionDevice: "phone-B", scopes: ["admin"] } as const;
  expect(draftPeer(proxy, request({ "x-openmausbot-companion-device": "A" })).device).toBe("phone-B");
  expect(draftPeer({ kind: "loopback", scopes: ["admin"] }, request()).origin).toBe("local");
});

it("user preview and one local decision append exactly once; a retry after restart returns its receipt", () => {
  const f = fixture();
  const snapshot = f.view();
  expect(snapshot.resume).toBeUndefined();
  expect(snapshot.draftHandoff.drafts).toHaveLength(1);
  expect(snapshot.handoffSource).toMatchObject({ origin: "companion", workspaceId: f.request.binding.workspaceId, targetId: f.request.binding.targetId });
  expect(f.propose().outcome).toBe("pending");
  expect(f.propose().outcome).toBe("pending");
  expect(f.boards.get(f.board.id).blocks[0].version).toBe(1);
  const yes = f.decision();
  expect(f.view(host).draftHandoff.drafts[0].text).toBe("Notes");
  expect(f.run(host, yes).outcome).toBe("saved");
  expect(f.run(host, yes).outcome).toBe("saved");
  f.restart();
  expect(f.propose().outcome).toBe("saved");
  expect(f.run(host, yes).outcome).toBe("saved");
  expect(f.boards.get(f.board.id).blocks[0]).toMatchObject({ version: 2, content: { markdown: "Original\n\nNotes" } });
  expect(f.store.createTask).not.toHaveBeenCalled();
});

it("denies absent grant, foreign phone, old protocol, injected fields and tampered bindings", () => {
  const f = fixture();
  expect(f.view({ origin: "companion" }).draftHandoff).toBeUndefined();
  expect(() => f.run(host, { ...f.decision(), proposal: "a".repeat(64) })).toThrow();
  expect(() => f.run({ origin: "companion", device: "phone-B" }, f.request)).toThrow();
  expect(() => f.run(phone, { ...f.request, command: "unexpected" })).toThrow();
  for (const [key, value] of Object.entries({ protocol: 0, workspaceId: "bad", targetId: "bad", threadId: "bad", version: 0, leaf: "bad" })) {
    expect(() => f.run(phone, { ...f.request, binding: { ...f.request.binding, [key]: value } })).toThrow();
  }
  f.propose();
  expect(() => f.run(phone, f.decision())).toThrow();
  expect(() => f.run(host, { ...f.decision(), proposal: "e".repeat(64) })).toThrow();
  expect(() => f.run(phone, { ...f.request, text: "different" })).toThrow();
  expect(f.boards.get(f.board.id).blocks[0].version).toBe(1);
});

it("declines without mutation and refuses to grant a declined receipt", () => {
  const f = fixture();
  f.propose();
  const yes = f.decision();
  expect(f.run(host, { ...yes, approve: false }).outcome).toBe("declined");
  expect(f.run(host, yes).outcome).toBe("declined");
  expect(f.boards.get(f.board.id).blocks[0].version).toBe(1);
});

it("rechecks the observed branch, state, expiry and board revision before a decision", () => {
  const f = fixture();
  f.propose();
  const yes = f.decision();
  f.leaf.id = "other";
  expect(() => f.run(host, yes)).toThrow();
  f.leaf.id = "leaf";
  f.task.activity = "no-signal";
  expect(() => f.run(host, yes)).toThrow();
  f.task.activity = "";
  f.boards.edit(f.board.id, { title: "Changed" });
  expect(() => f.run(host, yes)).toThrow();
  const second = fixture();
  second.propose();
  const expired = second.decision();
  vi.spyOn(Date, "now").mockReturnValue(Date.now() + 610_000);
  expect(() => second.run(host, expired)).toThrow();
});

it("an uncertain save freezes retries across restarts, including another client", () => {
  const f = fixture();
  f.propose();
  const yes = f.decision();
  const put = vi.spyOn(f.boards, "put").mockImplementation(() => { throw Error("missing acknowledgement"); });
  expect(f.run(host, yes).outcome).toBe("unknown");
  f.restart();
  expect(f.propose().outcome).toBe("unknown");
  expect(f.run(host, yes).outcome).toBe("unknown");
  expect(f.view({ origin: "companion", device: "phone-B" }).draftHandoff).toMatchObject({ unknown: true, drafts: [] });
  expect(put).toHaveBeenCalledOnce();
});

it("allows a fresh proposal after decline and rejects the old receipt after expiry", () => {
  const f=fixture();f.propose();
  const no={...f.decision(), approve:false};f.run(host,no);
  const next=f.view().draftHandoff.drafts[0];
  expect(next.receipt).not.toBe(f.request.receipt);
  expect(f.run(phone,{...f.request,binding:next.binding,receipt:next.receipt,text:"New"}).outcome).toBe("pending");
  expect(f.run(host,{...no,approve:true}).outcome).toBe("declined");
  const review=f.view(host).draftHandoff.drafts[0];
  expect(f.run(host,{...no,approve:true,receipt:review.receipt,proposal:review.proposal,binding:review.binding}).outcome).toBe("saved");
  expect(f.boards.get(f.board.id).blocks[0].content).toMatchObject({markdown:"Original\n\nNew"});
  const g=fixture();g.propose();const old=g.decision();
  vi.spyOn(Date,"now").mockReturnValue(Date.now()+610000);
  expect(g.view().draftHandoff.drafts[0].receipt).not.toBe(g.request.receipt);
  expect(()=>g.run(host,old)).toThrow();
  expect(()=>g.propose()).toThrow();
});

for (const landed of [true,false]) it("reconciles "+(landed ? "after" : "before")+" write without replay",()=>{
  const f=fixture(); f.propose();const yes=f.decision();
  const original=f.boards.put;
  const write=vi.spyOn(f.boards,"put").mockImplementation((...args)=>{
    if(landed) original(...args);
    throw Error("lost response");
  });
  expect(f.run(host,yes).outcome).toBe("unknown");
  f.restart();
  const check=f.view(host).draftHandoff.reconcile;
  expect(check.observed).toBe(landed?"saved":"notWritten");
  expect(f.view(phone).draftHandoff.reconcile).toBeUndefined();
  const action={action:"draftReconcile",proof:check.proof,receipt:check.receipt,observed:check.observed};
  expect(()=>f.run(phone,action)).toThrow();
  expect(()=>f.run(host,{...action,observed:landed?"notWritten":"saved"})).toThrow();
  expect(()=>f.run(host,{...action,proof:"e".repeat(64)})).toThrow();
  expect(f.run(host,action).outcome).toBe(check.observed);
  expect(()=>f.run(host,action)).toThrow();
  expect(f.view(host).draftHandoff.unknown).toBe(false);
  f.run(host,yes);
  expect(write).toHaveBeenCalledOnce();
  expect(f.boards.get(f.board.id).blocks[0].version).toBe(landed?2:1);
});

it("does not reconcile an intervening edit",()=>{
  const f=fixture(); f.propose();
  vi.spyOn(f.boards,"put").mockImplementationOnce(()=>{throw Error("no ack");});
  f.run(host,f.decision());
  const check=f.view(host).draftHandoff.reconcile;
  f.boards.edit(f.board.id,{title:"changed"});
  expect(f.view(host).draftHandoff.reconcile).toBeUndefined();
  expect(()=>f.run(host,{action:"draftReconcile",receipt:check.receipt,proof:check.proof,observed:check.observed})).toThrow();
  expect(f.view(host).draftHandoff.unknown).toBe(true);
});

it("disables draft continuation on a damaged journal without replacing it", () => {
  const f = fixture();
  writeFileSync(join(f.dir, "moze-draft-receipts.json"), "{");
  f.restart();
  expect(f.view().draftHandoff).toBeUndefined();
  expect(() => f.propose()).toThrow();
});

it("routes authenticated app requests through the workbench and never downgrades old callers", async () => {
  const f = fixture();
  const route = workbenchRoutes(new MozeWorkbench(f.dir, undefined, f.boards), f.store, () => false, () => {});
  const call = async (peer: "phone" | "mac" | "client", body: object) => {
    const json = vi.fn();
    const forwarded = peer === "phone";
    await route({
      path: "/api/moze/workbench", method: "POST",
      auth: forwarded ? { kind: "loopback", scopes: ["admin"] } :
        { kind: "session", via: "bearer", scopes: [peer === "mac" ? "admin" : "client"], session: { label: "Moze local desktop" } },
      req: { socket: { remoteAddress: "127.0.0.1" }, headers: forwarded ?
        { "x-openmausbot-companion": "1", "x-openmausbot-companion-device": "paired-phone" } : {} },
      res: { setHeader: vi.fn() }, json, readBody: async () => ({ ...ids, ...body }),
    } as unknown as RouteContext);
    const [, code, value] = json.mock.calls[0];
    return { code, value };
  };
  const detail = { action: "detail" };
  const phoneView = (await call("phone", detail)).value;
  expect(phoneView.handoffSource.origin).toBe("companion");
  expect(phoneView.resume).toBeUndefined();
  expect((await call("client", detail)).code).toBe(403);
  expect((await call("phone", { action: "draftPropose", text: "legacy" })).code).toBe(400);
  const { binding, receipt } = phoneView.draftHandoff.drafts[0];
  expect((await call("phone", { action: "draftPropose", text: "Exact", binding, receipt })).value.outcome).toBe("pending");
  const proposal = (await call("mac", detail)).value.draftHandoff.drafts[0].proposal;
  const yes = { action: "draftDecision", receipt, binding, proposal, approve: true };
  expect((await call("phone", yes)).code).toBe(403);
  expect((await call("mac", yes)).value.outcome).toBe("saved");
  expect((await call("mac", yes)).value.outcome).toBe("saved");
  expect(f.boards.get(f.board.id).blocks[0].version).toBe(2);
});

it("persists pending proposals across restart with expiry cleanup and old grants still rejected", () => {
  const f = fixture();
  f.propose();
  const pendingFile = join(f.dir, "moze-draft-pending.json");
  const before = JSON.parse(readFileSync(pendingFile, "utf8"));
  expect(before.pending).toHaveLength(1);
  expect(before.pending[0].text).toBe("Notes");
  f.restart();
  const hostView = f.view(host).draftHandoff;
  expect(hostView.unknown).toBe(false);
  expect(hostView.drafts).toHaveLength(1);
  expect(hostView.drafts[0].text).toBe("Notes");
  const draft = hostView.drafts[0];
  expect(f.run(host, { action: "draftDecision", binding: draft.binding, receipt: draft.receipt, proposal: draft.proposal, approve: true }).outcome).toBe("saved");
  expect(f.boards.get(f.board.id).blocks[0]).toMatchObject({ version: 2, content: { markdown: "Original\n\nNotes" } });
  const g = fixture();
  g.propose();
  vi.spyOn(Date, "now").mockReturnValue(Date.now() + 610_000);
  g.restart();
  expect(JSON.parse(readFileSync(join(g.dir, "moze-draft-pending.json"), "utf8")).pending).toEqual([]);
  expect(g.view(host).draftHandoff.drafts).toEqual([]);
});

it("lets the host explicitly abandon an unknown receipt after the board changed without replaying a write", () => {
  const f = fixture();
  f.propose();
  const yes = f.decision();
  const put = vi.spyOn(f.boards, "put").mockImplementation(() => { throw Error("lost acknowledgement"); });
  expect(f.run(host, yes).outcome).toBe("unknown");
  f.boards.edit(f.board.id, { title: "Changed" });
  f.restart();
  const frozen = f.view(host).draftHandoff;
  expect(frozen.unknown).toBe(true);
  expect(frozen.reconcile).toBeUndefined();
  expect(frozen.last).toMatchObject({ receipt: f.request.receipt, outcome: "unknown" });
  const version = f.boards.get(f.board.id).blocks[0].version;
  const abandon = { action: "draftAbandon", ...ids, receipt: f.request.receipt, confirm: true, reason: "board revision changed" };
  expect(() => f.run(phone, abandon)).toThrow();
  expect(() => f.run({ origin: "local" }, abandon)).toThrow();
  expect(() => f.run(host, { ...abandon, confirm: false })).toThrow();
  expect(() => f.run(host, { ...abandon, receipt: "e".repeat(64) })).toThrow();
  expect(f.run(host, abandon)).toEqual({ receipt: f.request.receipt, outcome: "abandoned" });
  const after = f.view(host).draftHandoff;
  expect(after.unknown).toBe(false);
  expect(after.last).toMatchObject({ receipt: f.request.receipt, outcome: "abandoned" });
  expect(f.boards.get(f.board.id).blocks[0].version).toBe(version);
  expect(put).toHaveBeenCalledOnce();
  const ledger = JSON.parse(readFileSync(join(f.dir, "moze-draft-receipts.json"), "utf8"));
  expect(ledger.entries.find((entry: { receipt: string }) => entry.receipt === f.request.receipt))
    .toMatchObject({ outcome: "abandoned", reason: "board revision changed" });
  f.restart();
  expect(f.view(host).draftHandoff.unknown).toBe(false);
  expect(f.run(host, yes).outcome).toBe("abandoned");
  expect(put).toHaveBeenCalledOnce();
  expect(f.view(phone).draftHandoff.drafts.length).toBeGreaterThan(0);
});

it("an unbound board and a restarted target cannot inherit a live grant", () => {
  const f = fixture();
  f.propose();
  const yes = f.decision();
  f.restart();
  expect(() => f.run(host, yes)).toThrow();
  expect(() => f.propose()).toThrow();
  f.boards.removeBoard(f.board.id);
  expect(f.view().draftHandoff.drafts).toHaveLength(0);
});
