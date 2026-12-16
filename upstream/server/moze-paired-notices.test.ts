import { afterEach, expect, it, vi } from "vitest";
import { mkdtempSync, readFileSync, writeFileSync, rmSync, statSync } from "node:fs";
import { join } from "node:path";
import { tmpdir } from "node:os";
import { MozeWorkbench, workbenchRoutes } from "./moze-workbench.ts";
import type { RouteContext } from "./routes/table.ts";
import type { Store } from "./store.ts";
const roots: string[] = [];
afterEach(() => {
  vi.unstubAllGlobals();
  vi.unstubAllEnvs();
  for (const dir of roots.splice(0)) rmSync(dir, { recursive: true, force: true });
});

const ids = {botId:"a",threadId:"task"};
const list = {action:"list"};
const detail = {action:"detail", ...ids};
const phone = "phone-one";
const other = "phone-two";
const ack = (id: string) => ({action:"readNotice", ...ids, id});
const watch = (binding:string, enabled=true) => ({action:"pairedWatch", ...ids, binding, enabled});

function setup() {
  const dir = mkdtempSync(join(tmpdir(),"paired-notices-"));
  roots.push(dir);
  const file = join(dir,"moze-workbench.json.paired-notices");
  vi.stubEnv("OMB_ANDROID_APP","0");
  const send = vi.fn(async () => { throw Error("no network"); });
  vi.stubGlobal("fetch", send);
  const bot = { id:"a", name:"Bot", hidden:false, modelSelection:{ model:"m" } };
  const task = { threadId:"task", title:"private title", outside:false, archivedAt:0, shared:false };
  const store = {
    bots:[bot],
    tasks:()=>[task],
    taskByThread:(b:string,t:string)=>b===bot.id && t===task.threadId ? task : null,
    messagesTail:()=>null,
    activePath:()=>[{id:"leaf", role:"bot",kind:"text",text:"private message",turnSucceeded:true}],
  } as unknown as Store;
  let runtime = new MozeWorkbench(dir);
  const restart = () => {runtime=new MozeWorkbench(dir);};
  const call = async (device: string, body:unknown, status=200) => {
    const reply=vi.fn();
    const auth = device==="guest" ? {kind:"session", scopes:["client"]} :
      {kind:"loopback",scopes:["admin"],...(!["header","local"].includes(device) ? {companionDevice:device} : {})};
    const req = {headers:device==="local"?{}:{"x-openmausbot-companion":"1","x-openmausbot-companion-device":phone}};
    await workbenchRoutes(runtime,store,()=>false,()=>{})({
      path:"/api/moze/workbench",method:"POST",req,auth,res:{setHeader:()=>{}},json:reply,readBody:async()=>body,
    } as unknown as RouteContext);
    expect(reply.mock.calls[0][1]).toBe(status);
    return reply.mock.calls[0][2];
  };
  const subscribe = async (device:string,enabled=true) => {
    const {pairedWatchBinding} = await call(device, detail);
    expect(pairedWatchBinding).toMatch(/^[a-f0-9]{64}$/);
    expect(await call(device,watch(pairedWatchBinding,enabled))).toEqual({watched:enabled});
  };
  const settle=(turn:string, ok=true)=>runtime.settled(ids.botId,ids.threadId,turn,ok,store);
  return {call,subscribe,settle,bot,task,send,file,restart,store};
}

it("catches up on reconnect with metadata only, no dispatch or replay after a restart",async()=>{
  const f=setup();
  await f.settle("before");
  await f.subscribe(phone);
  await f.settle("private-turn");
  await f.settle("private-turn");
  await f.settle("next",false);
  f.restart();
  await f.settle("private-turn");
  const rows=(await f.call(phone,list)).notices;
  expect(rows.map((r:{success:boolean})=>r.success)).toEqual([false,true]);
  expect(Object.keys(rows[0]).sort()).toEqual(["at","botId","id","success","threadId"]);
  expect((await f.call(phone,list)).notices).toEqual(rows);
  await f.call(phone,ack(rows[0].id));
  f.restart();
  expect(await f.call(phone,ack(rows[0].id))).toEqual({read:true,id:rows[0].id});
  await f.settle("next",false);
  expect((await f.call(phone,list)).notices).toEqual([rows[1]]);
  expect(f.send).not.toHaveBeenCalled();
  expect(readFileSync(f.file,"utf8")).not.toMatch(/phone-one|private title|private-turn|private message|command|attachment/);
  if(process.platform!=="win32") expect(statSync(f.file).mode & 0o777).toBe(0o600);
});

it("device-scoped reads, independent opt-in, no receipt takeover or legacy Android watch",async()=>{
  const f=setup();
  const token=(await f.call(phone,detail)).pairedWatchBinding;
  await f.call(other,watch(token),409);
  await f.call("local",watch(token),403);
  await f.call("header",watch(token),403);
  await f.call("guest",watch(token),403);
  await f.call(phone,{...watch(token),device:other},400);
  await f.call(phone,{action:"watch",...ids,enabled:true,revision:0},403);
  await f.call(phone,watch(token));
  await f.call(phone,watch(token,false),409);
  await f.settle("only-one");
  for (const peer of ["local","header",other]) {
    expect((await f.call(peer,list)).notices).toEqual([]);
  }
  await f.subscribe(other);
  await f.settle("both");
  const a=(await f.call(phone,list)).notices;
  const b=(await f.call(other,list)).notices;
  expect(a).toHaveLength(2);
  expect(b).toHaveLength(1);
  expect(a[0].id).not.toBe(b[0].id);
  await f.call(other,ack(a[0].id),404);
  await f.call("header",ack(a[0].id),403);
  await f.call(phone,ack(a[0].id));
  expect((await f.call(other,list)).notices).toEqual(b);
  await f.subscribe(phone,false);
  await f.subscribe(phone);
  await f.settle("both");
  expect((await f.call(phone,list)).notices).toEqual([]);
  expect((await f.call(other,list)).notices).toEqual(b);
});

it("checks current ownership on capture, list, read, and watch; restart rejects stale bindings",async()=>{
  const f=setup();
  await f.subscribe(phone);
  await f.settle("first");
  const row=(await f.call(phone,list)).notices[0];
  const token=(await f.call(phone,detail)).pairedWatchBinding;
  f.restart();
  await f.call(phone,watch(token,false),409);
  f.task.outside=true;
  await f.settle("outside");
  expect((await f.call(phone,detail)).canWatch).toBe(false);
  expect((await f.call(phone,list)).notices).toEqual([]);
  await f.call(phone,ack(row.id),403);
  await f.call(phone,watch(token),403);
  f.task.outside=false;
  f.task.shared=true;
  await f.settle("shared");
  expect((await f.call(phone,list)).notices).toEqual([]);
  f.task.shared=false;
  f.bot.hidden=true;
  await f.settle("hidden");
  expect((await f.call(phone,list)).notices).toEqual([]);
  f.bot.hidden=false;
  f.task.archivedAt=10;
  await f.settle("archived");
  expect((await f.call(phone,list)).notices).toEqual([]);
  f.task.archivedAt=0;
  expect((await f.call(phone,list)).notices).toEqual([row]);
});

it("corruption fails closed and never erases prior records",async()=>{
  const f=setup();
  await f.subscribe(phone);
  writeFileSync(f.file,"broken");
  f.restart();
  await f.settle("a");
  expect((await f.call(phone,list)).notices).toBeNull();
  expect((await f.call(phone,detail)).canWatch).toBe(false);
  expect(readFileSync(f.file,"utf8")).toBe("broken");
  expect(f.send).not.toHaveBeenCalled();
});

it("opens the exact failed turn while the task is currently complete",async()=>{
  const f=setup(); await f.subscribe(phone);await f.subscribe(other);
  const rows=Array.from({length:10},(_,n)=>({id:"m"+n,turnId:"private-"+n,role:"bot",kind:"text",text:"result "+n,turnSucceeded:n%2===1}));
  f.store.activePath=(()=>rows) as unknown as Store["activePath"];
  for(const r of rows) await f.settle(r.turnId,r.turnSucceeded);
  const notices=(await f.call(phone,list)).notices;
  for(const [i,n] of notices.entries()){
    const result=await f.call(phone,{...detail,noticeId:n.id});
    expect(result.noticeTurn).toMatchObject({id:n.id,message:"m"+(9-i),success:n.success});
    expect(result.status).toBe("done");
  }
  expect((await f.call(other,{...detail,noticeId:notices[0].id})).noticeTurn).toBeNull();
  rows.pop();
  expect((await f.call(phone,{...detail,noticeId:notices[0].id})).noticeTurn).toBeNull();
  expect(readFileSync(f.file,"utf8")).not.toContain("private-");
});

it("keeps independent 512-entry offline budgets and reports overflow",async()=>{
  const f=setup(); await f.subscribe(phone);await f.subscribe(other);
  for(let i=0;i<300;i++) await f.settle("turn"+i);
  for(const who of [phone,other]) expect((await f.call(who,list)).notices).toHaveLength(300);
  const ids=(await f.call(phone,list)).notices;
  await f.call(phone,ack(ids[0].id));
  for(let i=300;i<513;i++) await f.settle("turn"+i);
  f.restart();
  const a=await f.call(phone,list), b=await f.call(other,list);
  expect(a.notices).toHaveLength(512);expect(a.noticeGap).toBe(false);
  expect(b.notices).toHaveLength(512);expect(b.noticeGap).toBe(true);
  expect(a.notices.some((r:{id:string})=>r.id===ids.at(-1).id)).toBe(true);
  await f.settle("after-overflow");
  f.restart();
  expect((await f.call(other,list)).noticeGap).toBe(true);
},30000);

it("reports a failed main journal write after restart without repeating the task",async()=>{
  const f=setup();await f.subscribe(phone);
  const fs=await import("node:fs");
  const prior=readFileSync(f.file);
  fs.unlinkSync(f.file);fs.mkdirSync(f.file);
  await f.settle("write-error");
  expect((await f.call(phone,list)).noticeGap).toBe(true);
  fs.rmdirSync(f.file);writeFileSync(f.file,prior);
  f.restart();expect((await f.call(phone,list)).noticeGap).toBe(true);
  expect((await f.call(other,list)).noticeGap).toBe(false);
  expect(f.send).not.toHaveBeenCalled();
});

it("clears a persisted failed-save gap marker after a later successful record for that channel",async()=>{
  const f=setup();await f.subscribe(phone);
  const fs=await import("node:fs");
  const prior=readFileSync(f.file);
  fs.unlinkSync(f.file);fs.mkdirSync(f.file);
  await f.settle("write-error");
  expect((await f.call(phone,list)).noticeGap).toBe(true);
  fs.rmdirSync(f.file);writeFileSync(f.file,prior);
  f.restart();
  expect((await f.call(phone,list)).noticeGap).toBe(true);
  await f.settle("after-recovery");
  expect((await f.call(phone,list)).noticeGap).toBe(false);
  f.restart();
  expect((await f.call(phone,list)).noticeGap).toBe(false);
  expect(readFileSync(f.file+".gaps","utf8")).toBe("[]");
});
