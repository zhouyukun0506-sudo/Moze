import { randomUUID } from "node:crypto";
import { describe, expect, it } from "vitest";
import { createPhoneRelay, validPhoneRequest } from "../src/phone-relay.ts";
const id = "paired_phone";
const subject = {botId:"bot", threadId:"chat"};
const grant = (grantId:string, scopes=["chat"]) => ({v:1, grantId, scopes, remainingMs:60_000});
const manual = {v:1};
const submit = (kind:string, body:object, grantId?:string) => (
  {v:1, kind, body, ...(grantId ? {grantId} : {})}
);
const read = (g:string) => submit("chat.read",subject,g);
const receipt = (lease:object) => ({...lease,status:"ok",body:{draft:"",title:"test",messages:[],attachmentNames:["note.md"]}});
describe("device-scoped opt-in",()=>{
  it("keeps the manual mailbox separate; historical queued requests can never acquire consent",()=>{
    let t=100;
    const relay=createPhoneRelay(()=>t);
    const key=randomUUID();
    expect(relay.request(id,read(key))).toBeNull();
    const pending=relay.request(id,submit("chat.read",subject));
    expect(pending).toBeTruthy();
    expect(relay.poll(id, grant(key))).toEqual({v:1,deviceId:id,request:null,grantId:key});
    expect(relay.state(id)).toMatchObject({delegated:true,grantId:key,scopes:["chat"],expiresAt:60100});
    expect(relay.request(id,read(key))).toBeTruthy();
    const job=relay.poll(id,grant(key))!.request!;
    const foreground=relay.poll(id,manual)!.request!;
    expect(job.id).not.toBe(foreground.id);
    expect(relay.check(id,{v:1,id:job.id})).toBeNull();
    expect(relay.check(id,{v:1,id:foreground.id,grantId:key})).toBeNull();
    expect(relay.check("wrong",{v:1,id:job.id,grantId:key})).toBeNull();
    const lease={v:1,id:job.id,grantId:key};
    expect(relay.check(id,lease)).toBeTruthy();
    expect(relay.finish(id,receipt(lease))).toMatchObject({accepted:true});
    expect(relay.finish(id,receipt(lease))).toBeNull();
    expect(relay.result(id,job.id).status).toBe("ok");
    expect(relay.disconnect(id,{v:1,grantId:key})).toBeTruthy();
    expect(relay.result(id,job.id).status).toBe("expired");
    expect(relay.check(id,{v:1,id:foreground.id})).toBeTruthy();
    expect(relay.request(id,read(key))).toBeNull();
    expect(relay.poll(id,grant(key))).toBeNull();
    expect(relay.state(id)).not.toHaveProperty("grantId");
    relay.clear(id);
  });
  it("rejects stale authorizations on rotation, wrong scopes, unknown grants and sensitive background operations",()=>{
    const relay=createPhoneRelay();
    const key=randomUUID(), next=randomUUID();
    for(const invalid of [{...grant(key),scopes:[]},{...grant(key),scopes:["chat","chat"]},
      {...grant(key),scopes:["terminal.input"]},{...grant(key),remainingMs:0},
      {...grant(key),remainingMs:2592000001},{...grant(key),unexpected:true},
      {...grant(key),grantId:"abc"}]) expect(relay.poll(id,invalid)).toBeNull();
    relay.poll(id,grant(key));
    expect(relay.poll(id, grant(key,["chat","files"]))).toBeNull();
    for(const [kind,body] of [
      ["terminal.read",{}],["search.read",{query:"text"}],["file.list",{}],
      ["notice.list",{}],["clipboard.read",{}],["photo.capture",{}],
      ["terminal.input",{sessionId:"s",text:"abc"}],["photo.recent",{}],
    ] as const)expect(relay.request(id,submit(kind,body,key))).toBeNull();
    expect(relay.request("other",read(key))).toBeNull();
    expect(relay.request(id,read(randomUUID()))).toBeNull();
    expect(relay.request(id,read(key))).toBeTruthy();
    const job=relay.poll(id,grant(key))!.request!;
    expect(relay.poll(id,grant(next,["tasks"]))).not.toBeNull();
    expect(relay.finish(id,receipt({v:1,id:job.id,grantId:key}))).toBeNull();
    expect(relay.result(id,job.id).status).toBe("expired");
    expect(relay.disconnect(id,{v:1,grantId:key})).toBeNull();
    expect(relay.poll(id,grant(key))).toBeNull();
    expect(relay.state(id)).toMatchObject({grantId:next,scopes:["tasks"]});
    relay.clear(id);
  });
  it("does not slide the end time, clears stale snapshots and never delivers a late success",()=>{
    let t=100;
    const cleared:string[]=[];
    const relay=createPhoneRelay(()=>t,d=>cleared.push(d));
    const key=randomUUID();
    relay.poll(id,{...grant(key),remainingMs:100});
    relay.request(id,read(key)); t+=40;
    const job=relay.poll(id,grant(key))!.request!;
    expect(job.remainingMs).toBe(60);
    expect(relay.state(id)).toMatchObject({expiresAt:200});
    t+=60;
    expect(relay.finish(id,receipt({v:1,id:job.id,grantId:key}))).toBeNull();
    expect(relay.state(id)).toEqual({v:1,deviceId:id,connected:false});
    expect(relay.request(id,read(key))).toBeNull();
    expect(cleared).toContain(id);
    expect(relay.poll(id,grant(key))).toBeNull();
    const other=randomUUID(); relay.poll(id,grant(other)); t+=16000;
    expect(relay.state(id).connected).toBe(false);
    expect(relay.request(id,read(other))).toBeNull();
    relay.clear(id);
  });
  it("limits offline send IDs and validates foreground-only selected photos",()=>{
    const clientId="moze_"+"a".repeat(64);
    expect(validPhoneRequest("chat.send",{...subject,text:"x",clientId})).toBe(true);
    expect(validPhoneRequest("chat.send",{...subject,text:"x",clientId:"wrong"})).toBe(false);
    expect(validPhoneRequest("chat.photo",{...subject,text:"",photoId:randomUUID(),clientId})).toBe(true);
    expect(validPhoneRequest("photo.recent",{path:"/"})).toBe(false);
    const relay=createPhoneRelay();
    relay.request(id,submit("photo.recent",{}));
    const job=relay.poll(id,manual)!.request!;
    const finish=(data:string)=>relay.finish(id,{v:1,id:job.id,status:"ok",body:{items:[{id:randomUUID(),data}]}});
    expect(finish("YQ==")).toBeNull();
    expect(finish(Buffer.alloc(16385).toString("base64"))).toBeNull();
    expect(finish("/9j/2Q==")).toBeTruthy();
    relay.clear(id);
  });
});

import {createPhoneSnapshotStore} from "../src/phone-workspace-snapshot.ts";
it("bounds the delegated thread index to the current credential, chat scope and heartbeat",()=>{
  let time=1;
  const store = createPhoneSnapshotStore(()=>time);
  const relay = createPhoneRelay(()=>time,store.clear);
  const key = randomUUID();
  relay.poll(id,grant(key,["tasks"]));
  expect(relay.snapshotLease(id,key)).toBe(0);
  const next=randomUUID();
  relay.poll(id,grant(next));
  const valid={v:1,deviceId:id,snapshotId:randomUUID(),rows:[]};
  expect(relay.snapshotLease(id,key)).toBe(0);
  expect(relay.snapshotLease("someone_else",next)).toBe(0);
  expect(store.put(id,valid,relay.snapshotLease(id,key))).toBeNull();
  const lease=relay.snapshotLease(id,next);
  expect(store.put(id,valid,lease)).toMatchObject({accepted:true});
  expect(store.put(id,valid,lease)).toBeNull();
  expect(store.get(id)?.remainingMs).toBe(15000);
  time+=15000;
  expect(store.get(id)).toBeNull();
  expect(relay.snapshotLease(id,next)).toBe(0);
  relay.clear(id);
});

it("authenticated in-flight checks bridge long operations without extending the grant, leasing another job or crossing revoke",()=>{
  let now=1_000;
  const relay=createPhoneRelay(()=>now);
  const key=randomUUID();
  relay.poll(id,grant(key));
  relay.request(id,read(key));
  const first=relay.poll(id,grant(key))!.request!;
  const lease={v:1,id:first.id,grantId:key};
  relay.request(id,submit("chat.anchor",{...subject,messageId:"m"},key));
  for(let elapsed=5_000;elapsed<=25_000;elapsed+=5_000){
    now=1_000+elapsed;
    expect(relay.check(id,lease)).toEqual({v:1,deviceId:id,remainingMs:60_000-elapsed});
    expect(relay.state(id)).toMatchObject({grantId:key,expiresAt:61_000});
  }
  expect(relay.finish(id,receipt(lease))).toMatchObject({accepted:true});
  const second=relay.poll(id,grant(key))!.request!;
  expect(second.kind).toBe("chat.anchor");
  const readMark={...lease,id:second.id};
  now+=8_000;
  expect(relay.check(id,readMark)).toMatchObject({remainingMs:27_000});
  expect(relay.disconnect(id,{v:1,grantId:key})).toBeTruthy();
  expect(relay.check(id,readMark)).toBeNull();
  expect(relay.finish(id,{...readMark,status:"ok",body:{saved:true}})).toBeNull();
  expect(relay.paused(id,grant(key))).toBe(true);
  const next=randomUUID();
  relay.poll(id,grant(next));
  relay.request(id,read(next));
  const current=relay.poll(id,grant(next))!.request!;
  now+=10_000;
  expect(relay.check(id,{v:1,id:current.id,grantId:key})).toBeNull();
  now+=5_000;
  expect(relay.check(id,{v:1,id:current.id,grantId:next})).toBeNull();
  expect(relay.state(id).connected).toBe(false);
  relay.clear(id);
});
