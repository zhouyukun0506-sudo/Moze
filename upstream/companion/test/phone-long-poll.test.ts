import { randomUUID } from "node:crypto";
import { describe, expect, it, vi } from "vitest";
import { createPhoneRelay, validPhoneRequest } from "../src/phone-relay.ts";

const device = "fixture_phone";
const chat = { botId: "a", threadId: "b" };
const subject = (grantId = randomUUID(), opts: Record<string, unknown> = {}) =>
  ({ v: 1, grantId, remainingMs: 60000, scopes: ["chat"], waitMs: 10000, progress: true, ...opts });
const ask = (grantId: string, kind = "chat.progress", body: object = { ...chat, cursor: "" }) =>
  ({ v: 1, grantId, kind, body });
const hex = (n = 1) => String(n).repeat(64);
const sample = {
  cursor: hex(2), revision: hex(3), runId: hex(), messageId: "m", busy: true,
  text: "one", thinking: "正在整理", elapsedMs: 1234, changed: true,
  tools: [{ id: "step", name: "检索", status: "running" }],
};
const enabled = () => true;
const socket = () => new AbortController();
const idOf = (x: ReturnType<ReturnType<typeof createPhoneRelay>["request"]>) => {
  if (!x || typeof x === "string") throw new Error("request failed");
  return x.id;
};

describe("503 delegated relay", () => {
  it("delivers a pending job on enqueue, then wakes all result readers on finish; no duplicate write", async () => {
    const relay = createPhoneRelay(), grant = subject();
    const waiting = relay.waitForPoll(device, grant, socket().signal, enabled);
    expect(relay.state(device)).toMatchObject({ connected: true, delegated: true, progress: true });
    const request = ask(grant.grantId);
    const id = idOf(relay.request(device, request));
    expect(idOf(relay.request(device, request))).toBe(id);
    expect((await waiting)?.request).toMatchObject({ kind: "chat.progress", id, body: request.body });
    const read = () => relay.waitForResult(device, id, 3500, socket().signal).then(() => relay.result(device, id));
    const first = read(), second = read();
    expect(relay.finish(device, { v: 1, id, grantId: grant.grantId, status: "ok", body: sample })).toBeTruthy();
    for (const reader of [first, second]) expect(await reader).toEqual({ v: 1, status: "ok", body: sample });
    const send = ask(grant.grantId, "chat.send", { ...chat, text: "hello" });
    expect(idOf(relay.request(device, send))).toBeTruthy();
    expect(relay.request(device, send)).toBe("duplicate");
    expect((await relay.waitForPoll(device, grant, socket().signal, enabled))?.request?.kind).toBe("chat.send");
    expect(relay.poll(device, grant)?.request).toBeNull();
    relay.clear(device);
  });

  it("reroutes a lost read on a fresh pull without ever replaying a write or stop", () => {
    let now = 90;
    const relay = createPhoneRelay(() => now), grant = subject();
    relay.poll(device, grant);
    const lost = idOf(relay.request(device, ask(grant.grantId)));
    expect(relay.poll(device, grant)?.request?.id).toBe(lost);
    now += 100;
    const recovered = idOf(relay.request(device, ask(grant.grantId)));
    expect(recovered).not.toBe(lost);
    expect(relay.poll(device, grant)?.request?.id).toBe(recovered);
    expect(relay.finish(device, {v:1,id:recovered,grantId:grant.grantId,status:"ok",body:sample})).toBeTruthy();
    const stop = ask(grant.grantId, "chat.stop", {...chat, runId: hex()});
    const once = idOf(relay.request(device, stop));
    expect(relay.poll(device, grant)?.request?.id).toBe(once);
    now += 3501;
    expect(relay.result(device, lost).status).toBe("expired");
    expect(relay.finish(device, {v:1,id:lost,grantId:grant.grantId,status:"ok",body:sample})).toBeNull();
    expect(relay.result(device, recovered).status).toBe("ok");
    expect(relay.request(device, stop)).toBe("duplicate");
    expect(relay.poll(device, grant)?.request).toBeNull();
    const missingRead = idOf(relay.request(device, ask(grant.grantId, "chat.read", chat)));
    now += 8001;
    expect(relay.result(device, missingRead).status).toBe("expired");
    relay.clear(device);
  });

  it("renews a posted index after a parked poll without moving the consent deadline", () => {
    let now = 100;
    const relay = createPhoneRelay(() => now), grant = subject(randomUUID(), {remainingMs: 22000});
    relay.poll(device, grant);
    now += 10000;
    expect(relay.snapshotLease(device, randomUUID(), true)).toBe(0);
    expect(relay.snapshotLease(device, grant.grantId)).toBe(5000);
    expect(relay.snapshotLease(device, grant.grantId, true)).toBe(12000);
    now += 10000;
    expect(relay.snapshotLease(device, grant.grantId, true)).toBe(2000);
    now += 2000;
    expect(relay.snapshotLease(device, grant.grantId, true)).toBe(0);
    expect(relay.state(device).connected).toBe(false);
    relay.clear(device);
  });

  it("supports cancelled sockets, reconnection and a changed token without orphaning queued work", async () => {
    const relay = createPhoneRelay(), grant = subject();
    const first = relay.waitForPoll(device, grant, socket().signal, enabled);
    const s = socket();
    const current = relay.waitForPoll(device, grant, s.signal, enabled);
    expect((await first)?.request).toBeNull();
    s.abort();
    expect(await current).toBeNull();
    let authorized = true;
    const beforeChange = relay.waitForPoll(device, grant, socket().signal, () => authorized);
    authorized = false;
    const id = idOf(relay.request(device, ask(grant.grantId)));
    expect(await beforeChange).toBeNull();
    expect((await relay.waitForPoll(device, grant, socket().signal, enabled))?.request?.id).toBe(id);
    const failed = socket();
    const read = relay.waitForResult(device, id, 3500, failed.signal);
    failed.abort();
    await read;
    expect(relay.result(device, id).status).toBe("pending");
    relay.clear(device);
  });

  it("does not let another device, a foreground visit, another grant or expired grant wake/consume a job", async () => {
    let now = 100;
    const relay = createPhoneRelay(() => now), grant = subject();
    let answered = false;
    const pending = relay.waitForPoll(device, grant, socket().signal, enabled).then(v => { answered = true; return v; });
    relay.poll("second", grant);
    relay.request("second", ask(grant.grantId));
    relay.request(device, { v: 1, kind: "chat.read", body: chat });
    await Promise.resolve();
    expect(answered).toBe(false);
    const next = subject();
    relay.poll(device, next);
    expect(await pending).toBeNull();
    expect(relay.paused(device, grant)).toBe(true);
    const item = idOf(relay.request(device, ask(next.grantId)));
    const result = relay.waitForResult(device, item, 3500, socket().signal);
    relay.disconnect(device, { v: 1, grantId: next.grantId });
    await result;
    expect(relay.result(device, item).status).toBe("expired");
    expect(relay.poll(device, {v: 1})?.request?.kind).toBe("chat.read");
    const third = subject(randomUUID(), { remainingMs: 400 });
    const slow = relay.waitForPoll(device, third, socket().signal, enabled);
    now += 400;
    expect(relay.request(device, ask(third.grantId))).toBeNull();
    expect(await slow).toBeNull();
    relay.clear(device);
    relay.clear("second");
  });

  it("timeouts leave the delegation deadline fixed and receipt pending; released waiters do not retain timers", async () => {
    vi.useFakeTimers();
    try {
      const relay = createPhoneRelay(), grant = subject();
      const started = Date.now();
      const pending = relay.waitForPoll(device, grant, socket().signal, enabled);
      await vi.advanceTimersByTimeAsync(10000);
      expect((await pending)?.request).toBeNull();
      expect(relay.state(device).expiresAt).toBe(started + 60000);
      expect(vi.getTimerCount()).toBe(0);
      // A full read retains its 8s budget across a 3.5s result wait. The
      // progress-specific 3.5s hard deadline is tested independently above.
      const id = idOf(relay.request(device, ask(grant.grantId, "chat.read", chat)));
      const late = relay.waitForResult(device, id, 3500, socket().signal);
      await vi.advanceTimersByTimeAsync(3500);
      await late;
      expect(relay.result(device, id).status).toBe("pending");
      await vi.advanceTimersByTimeAsync(1500);
      expect(relay.state(device).connected).toBe(false);
      expect(relay.result(device, id).status).toBe("expired");
      expect(vi.getTimerCount()).toBe(0);
      relay.clear(device);
    } finally {
      vi.useRealTimers();
    }
  });

  it("validates wait limits and declines unadvertised, manual and cross-scope streaming operations", async () => {
    const relay = createPhoneRelay(), grant = subject();
    for (const waitMs of [-1, 10001, "500", NaN, 0.1, null, true]) {
      expect(relay.poll(device, { ...grant, waitMs })).toBeNull();
    }
    for (const extra of [{ progress: "true" }, { progress: 1 }, { scopes: ["terminal"] }]) {
      expect(relay.poll(device, { ...grant, ...extra })).toBeNull();
    }
    expect(relay.poll(device, { v: 1, waitMs: 100 })).toBeNull();
    expect(relay.poll(device, {v:1, grantId:grant.grantId, scopes:["chat"], remainingMs:60000})).toBeTruthy();
    const stop = ask(grant.grantId, "chat.stop", { ...chat, runId: hex() });
    expect(relay.request(device, stop)).toBeNull();
    expect(relay.request(device, ask(grant.grantId))).toBeNull();
    expect(await relay.waitForPoll(device, { ...grant, waitMs: 0 }, socket().signal, enabled)).toBeTruthy();
    for (const request of [ask(grant.grantId), stop]) {
      expect(relay.request(device, { ...request, grantId: undefined })).toBeNull();
      expect(relay.request(device, { ...request, grantId: randomUUID() })).toBeNull();
      expect(relay.request(device, { ...request, body: {...request.body, path:"anything"} })).toBeNull();
    }
    expect(validPhoneRequest("chat.stop", { ...chat, runId: "" })).toBe(false);
    expect(validPhoneRequest("chat.progress", { ...chat, cursor: "not-a-cursor" })).toBe(false);
    const ticket = idOf(relay.request(device, stop));
    expect(relay.poll(device, grant)?.request?.id).toBe(ticket);
    const send = {v:1,grantId:grant.grantId,id:ticket,status:"ok"};
    expect(relay.finish(device, {...send,body:{accepted:true,anything:1}})).toBeNull();
    expect(relay.finish(device, {...send,body:{accepted:true}})).toBeTruthy();
    relay.clear(device);
  });

  it("accepts only bounded, cursor-matched progress frames and never caches unrelated fields", () => {
    const relay = createPhoneRelay(), grant = subject();
    relay.poll(device, grant);
    const open = (cursor: string) => {
      const id = idOf(relay.request(device, ask(grant.grantId, "chat.progress", { ...chat, cursor })));
      expect(relay.poll(device, grant)?.request?.id).toBe(id);
      return (body: unknown) => relay.finish(device, {v:1,grantId:grant.grantId,id,status:"ok",body});
    };
    const finish = open(hex(4));
    const append = { ...sample, append: true, baseCursor: hex(4) };
    for (const bad of [
      {token:"bad"}, {runId:"not a digest"}, {elapsedMs:-1}, {elapsedMs:1.5}, {busy:null},
      {tools:[{...sample.tools[0],args:"no"}]}, {tools:[{...sample.tools[0],status:"unknown"}]},
      {tools:[sample.tools[0],sample.tools[0]]}, {tools:[{...sample.tools[0],name:"x".repeat(65)}]},
      {text:"a".repeat(131073)}, {thinking:"a".repeat(8193)}, {changed:false}, {cursor:hex(4)},
      {revision:"bad"}, {messageId:"../bad"}, {baseCursor:hex(4)}, {append:true}, {append:true,baseCursor:hex(1)},
      {append:true,baseCursor:hex(4),runId:""},
    ]) expect(finish({...sample,...bad})).toBeNull();
    expect(finish(append)).toBeTruthy();
    const unchanged = open(sample.cursor);
    expect(unchanged({...sample,changed:false,text:"",tools:[],thinking:""})).toBeTruthy();
    const reset = open("");
    expect(reset({...sample,busy:false,messageId:"",runId:"",text:"",tools:[],thinking:""})).toBeTruthy();
    relay.clear(device);
  });

  it("limits concurrent queue waits globally and per ticket", async () => {
    vi.useFakeTimers();
    try {
      const relay = createPhoneRelay(), grant = subject();
      const pending = Array.from({length: 40}, (_, i) => relay.waitForPoll("p" + i, grant, socket().signal, enabled));
      expect(vi.getTimerCount()).toBeLessThanOrEqual(32);
      const id = idOf(relay.request("p0",ask(grant.grantId)));
      await pending[0];
      const waiting = Array.from({length: 1000}, () => relay.waitForResult("p0", id, 3500, socket().signal));
      expect(vi.getTimerCount()).toBeLessThanOrEqual(36);
      for (let i=0; i<40; ++i) relay.clear("p" + i);
      await Promise.all([...pending,...waiting]);
      expect(vi.getTimerCount()).toBe(0);
    } finally { vi.useRealTimers(); }
  });
});
