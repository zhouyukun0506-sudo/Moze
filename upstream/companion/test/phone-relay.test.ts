import { randomUUID } from "node:crypto";
import { createServer as httpServer, type Server } from "node:http";
import { createServer as httpsServer, request as httpsRequest } from "node:https";
import { describe, expect, it, vi } from "vitest";
import { CONTROL_TOKEN_HEADER, createControlServer } from "../src/control.ts";
import { DeviceRegistry } from "../src/devices.ts";
import { createE2EOrigin } from "../src/e2e/origin.ts";
import { createPhoneSnapshotStore } from "../src/phone-workspace-snapshot.ts";
import { createContinuationHandoffStore, createPhoneRelay, relayId, validPhoneRequest } from "../src/phone-relay.ts";
import { createProxyHandler } from "../src/proxy.ts";
import { ensureCompanionTls } from "../src/tls.ts";

const ver = {v: 1};
const chat = {botId: "bot", threadId: "thread"};
const envelope = (kind: string, body: object = {}) => ({v: 1, kind, body});
const cases: [string, Record<string, unknown>][] = [
  ["chat.read", chat], ["chat.send", {...chat, text: "明天见"}],
  ["chat.draft", {...chat, text: "", expectedDraft: "先前内容"}],
  ["file.list", {}], ["file.list", {folderId: "subfolder"}], ["file.read", {fileId: "f"}],
  ["file.write", {name: "测试.txt", data: "YQ=="}], ["clipboard.offer", {text: "a\nb"}],
  ["clipboard.read", {}], ["photo.capture", {}], ["chat.anchor", {botId: "bot", threadId: "thread", messageId: "m"}], ["chat.attach", {botId: "bot", threadId: "thread", name: "x.txt", data: "YWJj"}], ["task.list", {}], ["terminal.read", {}],
  ["terminal.read", {sessionId: "s"}], ["terminal.input", {sessionId: "s", text: "y"}],
  ["notice.list", {}], ["notice.decide", {...chat, requestId: "t", decision: "deny"}],
  ["notice.decide", {...chat, requestId: "t", decision: "allow", reviewedSha256: "a".repeat(64)}],
];
const queued = (result: ReturnType<ReturnType<typeof createPhoneRelay>["request"]>) => {
  if (!result || typeof result === "string") throw new Error("not queued");
  expect(relayId(result.id)).toBe(true);
  return result.id;
};

describe("native phone relay", () => {
  it("allowlists each operation and rejects unknown fields, arbitrary routes, path escapes and malformed data", () => {
    for (const [kind, body] of cases) {
      expect(validPhoneRequest(kind, body), kind).toBe(true);
      expect(validPhoneRequest(kind, {...body, method: "GET"}), kind).toBe(false);
      expect(validPhoneRequest(kind, {...body, deviceId: "other"}), kind).toBe(false);
    }
    const store = createPhoneRelay();
    for (const raw of [null, [], {}, {v: 2, kind: "task.list", body: {}},
      {...envelope("task.list"), id: randomUUID()}, envelope("task.list", []),
      envelope("chat.draft", {...chat, text: ""}), envelope("chat.send", {...chat, text: "   "}),
      envelope("file.list", {folderId: null}), envelope("file.read", {fileId: "../a"}),
      envelope("file.write", {name: "abc", data: "Yb=="}), envelope("task.list", {path: "/"}),
      envelope("terminal.input", {text: "abc"}), envelope("unknown"), envelope("exec"),
      envelope("notice.decide", {...chat, decision: "allow", requestId: "r", reviewedSha256: "bad"}),
      envelope("notice.decide", {...chat, decision: "approve", requestId: "r"}),
      envelope("clipboard.offer", {text: "\u0000"}), envelope("file.read", {fileId: "a".repeat(129)})]) {
      expect(store.request("fixture", raw)).toBeNull();
    }
    for (const name of ["", ".", "..", "a/b", "a\\b", "../file", "a\nb", "a\u202ee", "a".repeat(181)]) {
      expect(validPhoneRequest("file.write", {name, data: ""})).toBe(false);
    }
    for (const n of [262143, 262144, 262145]) {
      expect(validPhoneRequest("file.write", {name: "item", data: Buffer.alloc(n).toString("base64")})).toBe(n <= 262144);
    }
    for (const n of [8192, 8193, 16384, 16385]) {
      const text = "雪".repeat(Math.floor(n / 3)) + "a".repeat(n % 3);
      expect(validPhoneRequest("chat.send", {...chat, text})).toBe(n <= 8192);
      expect(validPhoneRequest("clipboard.offer", {text})).toBe(n <= 16384);
    }
  });

  it("only stores the requested projection; refuses other action data, credentials, undeclared fields and unrelated terminals", () => {
    const store = createPhoneRelay();
    const accepted = {accepted: true};
    const session = {id: "s", label: "PTY 1"};
    const chatResult = {title: "demo", draft: "", anchor: "m", messages: [{id: "m", role: "user", text: "hey"}]};
    const results = [
      chatResult, accepted, {saved: true},
      {items: [{id: "f", name: "a", directory: false, size: 3}], truncated: true},
      {items: [{id: "g", name: "dir", directory: true}]}, {name: "test", data: "YQ=="},
      {saved: true, name: "test.txt"}, accepted, {text: "文字"},
      {name: "capture.jpg", data: "/9j/2Q=="}, {saved: true}, {saved: true},
      {items: [{id: "t", title: "", state: "running"}]},
      {sessions: [session]}, {sessions: [session], text: "demo"}, accepted,
      {items: [{id: "r", title: "local", state: "read", botId: "", threadId: null},
               {id: "a", title: "approval", state: "approval", ...chat, reviewedSha256: null}]},
      accepted, accepted,
    ];
    for (const [i, [kind, body]] of cases.entries()) {
      const id = queued(store.request("A", envelope(kind, body)));
      store.poll("A", ver);
      expect(store.check("A", {v: 1, id})).toBeTruthy();
      const result = results[i];
      const success = {v: 1, id, status: "ok", body: result};
      expect(store.finish("A", {...success, status: "denied"})).toBeNull();
      expect(store.finish("A", {...success, body: {...result, token: "unexpected"}})).toBeNull();
      if (kind === "terminal.read") {
        expect(store.finish("A", {...success, body: {sessions: [], text: "no matching terminal"}})).toBeNull();
      }
      if (kind === "chat.read") {
        expect(store.finish("A", {...success, body: {...chatResult, anchor: "other"}})).toBeNull();
      }
      expect(store.finish("A", success), kind).toEqual({v: 1, accepted: true});
      expect(store.result("A", id)).toEqual({v: 1, status: "ok", body: result});
    }
    store.clear("A");
  });

  it("binds single-delivery leases to a peer; checks TTL, replay, failure states, and heartbeat independently", () => {
    let now = 101;
    const store = createPhoneRelay(() => now);
    const me = "phone", other = "other";
    const valid = envelope("chat.send", {...chat, text: "hello"});
    const id = queued(store.request(me, valid));
    const lease = {v: 1, id};
    const receipt = {...lease, status: "ok", body: {accepted: true}};
    expect(store.state(me).connected).toBe(false);
    expect(store.poll(me, {v: 1, deviceId: me})).toBeNull();
    expect(store.check(me, lease)).toBeNull();
    expect(store.finish(me, receipt)).toBeNull();
    expect(store.poll(other, ver)?.request).toBeNull();
    expect(store.request(me, envelope("chat.send", {text: "hello", ...chat}))).toBe("duplicate");
    now += 10;
    expect(store.poll(me, ver)).toEqual({v: 1, deviceId: me, request: {id, kind: valid.kind, body: valid.body, remainingMs: 89990}});
    expect(store.state(me).connected).toBe(true);
    expect(store.poll(me, ver)?.request).toBeNull();
    expect(store.check(other, lease)).toBeNull();
    expect(store.finish(other, receipt)).toBeNull();
    expect(store.result(other, id)).toEqual({v: 1, status: "expired", body: {}});
    now += 10000;
    expect(store.state(me).connected).toBe(false);
    expect(store.check(me, lease)).toEqual({v: 1, deviceId: me, remainingMs: 79990});
    for (const invalid of [{status: "pending"}, {id: randomUUID()}, {deviceId: me},
      {body: []}, {body: {token: "secret"}}, {body: {rows: Array(2001).fill("x")}},
      {body: {text: "a".repeat(2 * 1024 * 1024)}}]) {
      expect(store.finish(me, {...receipt, ...invalid})).toBeNull();
    }
    expect(store.finish(me, receipt)).toEqual({v: 1, accepted: true});
    expect(store.finish(me, receipt)).toBeNull();
    expect(store.check(me, lease)).toBeNull();
    expect(store.result(me, id)).toEqual({v: 1, status: "ok", body: receipt.body});
    now += 60000;
    expect(store.result(me, id).status).toBe("expired");
    const expired = queued(store.request(me, valid));
    store.poll(me, ver);
    now += 90000;
    expect(store.check(me, {v: 1, id: expired})).toBeNull();
    expect(store.finish(me, {...receipt, id: expired})).toBeNull();
    expect(store.result(me, expired).status).toBe("expired");
    for (const status of ["failed", "denied"]) {
      const latest = queued(store.request(me, valid));
      store.poll(me, ver);
      expect(store.finish(me, {v: 1, id: latest, status, body: {}})).toBeTruthy();
      expect(store.result(me, latest).status).toBe(status);
    }
    store.clear(me);
  });

  it("bounds backlog globally and per device without blocking frequent collected reads", () => {
    const store = createPhoneRelay();
    for (let i = 0; i < 36; i++) {
      const id = queued(store.request("A", envelope("task.list")));
      store.poll("A", ver);
      store.finish("A", {v: 1, id, status: "ok", body: {items: []}});
      expect(store.result("A", id).status).toBe("ok");
    }
    for (const device of ["A", "B", "C", "D"]) {
      for (let i = 0; i < 8; i++) queued(store.request(device, envelope("file.read", {fileId: String(i)})));
      expect(store.request(device, envelope("notice.list"))).toBe("full");
    }
    expect(store.request("E", envelope("notice.list"))).toBe("full");
    store.disconnect("A", ver);
    expect(store.poll("A", ver)?.request).toBeNull();
    expect(store.poll("B", ver)?.request).toBeTruthy();
    queued(store.request("E", envelope("notice.list")));
    for (const device of ["A", "B", "C", "D", "E"]) store.clear(device);
  });
});

const start = async (server: Server) => {
  await new Promise<void>(done => server.listen(0, "127.0.0.1", done));
  const addr = server.address();
  if (!addr || typeof addr === "string") throw new Error("no TCP port");
  return addr.port;
};
const close = (s: Server) => new Promise<void>(done => {
  s.close(() => done());
  s.closeAllConnections();
});

it("runs control → pinned local TLS → real paired registry → control; denies other routes and erases revoked work", async () => {
  const home = process.env.OMB_COMPANION_DIR;
  if (!home || !home.includes("omb-test-home-")) throw new Error("throwaway test home required");
  const registry = new DeviceRegistry();
  const pair = (label: string) => {
    const r = registry.redeem(registry.openPairing().token, label);
    if ("error" in r) throw new Error("fixture pairing failed");
    return r;
  };
  const phone = pair("one"), other = pair("two");
  const peer = phone.device.id;
  const tls = ensureCompanionTls(home);
  const snapshot = createPhoneSnapshotStore();
  const relay = createPhoneRelay(Date.now,snapshot.clear);
  let controlToken = "c".repeat(43);
  const control = createControlServer({
    devices: registry, controlToken: () => controlToken, phoneRelay: relay, tlsFingerprint: () => tls.fingerprint,
    companionPort: 1, disconnectDevice: relay.clear,
    discovery: () => ({advertising: false, name: "Fixture"}),
    hostFirewall: () => null, publicNetworks: () => new Set(),
  });
  const proxy = createProxyHandler({
    authenticate: t => registry.authenticate(t), serverName: () => "Fixture",
    harnessPort: 1, phoneRelay: relay, acceptPhoneWorkspaceSnapshot:snapshot.put, redeem: () => { throw new Error("unexpected pairing"); },
  });
  const lan = httpsServer(tls, (q, r) => proxy(q, r, "lan"));
  const plain = httpServer((q, r) => proxy(q, r, "lan"));
  const publicHost = httpsServer(tls, (q, r) => proxy(q, r, "origin"));
  const e2e = createE2EOrigin((q, r) => proxy(q, r), () => {});
  const all = [control, lan, plain, publicHost];
  try {
    const [local, direct, clear, hosted] = await Promise.all(all.map(start));
    const path = "/api/companion/phone/relay/";
    const root = "http://127.0.0.1:" + local;
    const livePeers = async () => {
      const response = await fetch(root + "/state", {headers: {[CONTROL_TOKEN_HEADER]: controlToken}});
      const state = await response.json() as {delegatedPhoneIds?: string[]};
      return state.delegatedPhoneIds ?? [];
    };
    const mac = async (action: string, data?: unknown, headers: Record<string, string> = {}, subject = peer) => {
      const response = await fetch(root + "/phone-relay/" + subject + "/" + action, {
        method: data === undefined ? "GET" : "POST",
        headers: {[CONTROL_TOKEN_HEADER]: controlToken, "content-type": "application/json", ...headers},
        body: JSON.stringify(data),
      });
      return {status: response.status, data: await response.json() as Record<string, unknown>};
    };
    const android = (action: string, raw: unknown, token = phone.token, port = direct, headers: Record<string, string> = {}) =>
      new Promise<{status: number; data: Record<string, unknown>}>((resolve, reject) => {
        const req = httpsRequest({
          host: "127.0.0.1", port, path: action === "snapshot" ? "/api/companion/phone/snapshot" : path + action, method: "POST",
          ca: tls.cert, servername: "Moze Companion",
          checkServerIdentity: (_host, leaf) =>
            leaf.fingerprint256.replaceAll(":", "").toLowerCase() === tls.fingerprint
              ? undefined : new Error("wrong fixture leaf"),
          headers: {"content-type": "application/json", ...(token ? {authorization: "Bearer " + token} : {}), ...headers},
        }, res => {
          let s = "";
          res.setEncoding("utf8").on("data", part => { s += part; });
          res.on("end", () => resolve({status: res.statusCode ?? 0, data: JSON.parse(s)}));
        });
        req.on("error", reject);
        req.end(JSON.stringify(raw));
      });
    expect((await mac("state")).data).toEqual({v: 1, deviceId: peer, connected: false});
    expect((await mac("request", envelope("task.list"), {[CONTROL_TOKEN_HEADER]: ""})).status).toBe(403);
    expect((await mac("request", envelope("task.list"), {origin: root})).status).toBe(403);
    expect((await mac("request", envelope("task.list"), {}, "unknown")).status).toBe(404);
    expect((await mac("request", envelope("task.list"), {"content-type": "text/plain"})).status).toBe(400);
    expect((await mac("request?debug=1", envelope("task.list"))).status).toBe(404);
    expect((await mac("request", envelope("task.list", {deviceId: peer}))).status).toBe(400);
    expect((await android("poll", ver, "")).status).toBe(401);
    expect((await android("poll", ver, "bad")).status).toBe(401);
    expect((await android("poll", ver, phone.token, hosted)).status).toBe(404);
    expect((await android("poll?extra=1", ver)).status).toBe(404);
    expect((await android("poll", ver, phone.token, direct, {origin: "null"})).status).toBe(403);
    expect((await android("poll", {v: 1, junk: "x".repeat(1024)})).status).toBe(400);
    expect((await android("poll", {v: 1, deviceId: peer})).status).toBe(400);
    expect((await fetch("http://127.0.0.1:" + clear + path + "poll", {
      method: "POST", headers: {authorization: "Bearer " + phone.token}, body: JSON.stringify(ver),
    })).status).toBe(404);
    const wire = await e2e.connect({peer: {kind: "device", id: peer}, route: "relay"});
    const e2eStatus = new Promise<string>(done => wire.once("data", data => done(data.toString().split("\r\n")[0])));
    wire.write("POST " + path + "poll HTTP/1.1\r\nHost: fixture\r\nAuthorization: Bearer " + phone.token +
      "\r\nConnection: close\r\nContent-Length: 7\r\nContent-Type: application/json\r\n\r\n" + JSON.stringify(ver));
    expect(await e2eStatus).toContain("404");
    wire.destroy();
    expect((await mac("state")).data.connected).toBe(false);
    expect((await android("poll", ver)).data).toEqual({v: 1, deviceId: peer, request: null});
    expect((await mac("state")).data.connected).toBe(true);
    const body = {name: "test.txt", data: Buffer.alloc(262144, 97).toString("base64")};
    const queuedFile = await mac("request", envelope("file.write", body));
    expect(queuedFile.status).toBe(200);
    const id = queuedFile.data.id;
    expect(relayId(id)).toBe(true);
    const ack = {v: 1, id, status: "ok", body: {saved: true, name: body.name}};
    expect((await mac("request", envelope("file.write", body))).status).toBe(409);
    expect((await android("finish", ack)).status).toBe(400);
    expect((await mac("result/" + id)).data.status).toBe("pending");
    expect((await android("poll", ver, other.token)).data.request).toBeNull();
    const delivery = await android("poll", ver);
    expect(delivery.data.request).toMatchObject({id, kind: "file.write", body});
    expect((await android("check", {v: 1, id}, other.token)).status).toBe(400);
    expect((await android("check", {v: 1, id})).data).toMatchObject({v: 1, deviceId: peer});
    expect((await android("finish", ack, other.token)).status).toBe(400);
    expect((await android("finish", ack)).data).toEqual({v: 1, accepted: true});
    expect((await android("finish", ack)).status).toBe(400);
    expect((await mac("result/" + id)).data).toEqual({v: 1, status: "ok", body: ack.body});
    expect((await mac("result/" + id, undefined, {}, other.device.id)).data.status).toBe("expired");
    expect((await android("disconnect", ver)).data.cleared).toBe(true);
    expect((await mac("result/" + id)).data.status).toBe("expired");
    const next = (await mac("request", envelope("notice.list"))).data.id;
    expect((await android("poll", ver)).data.request).toMatchObject({id: next});
    expect((await mac("disconnect", ver)).data.cleared).toBe(true);
    expect((await android("check", {v: 1, id: next})).status).toBe(400);
    // 501: exact authenticated generation, read scope, LAN and post-revocation fences.
    const grantId = randomUUID();
    const delegated = {v:1,grantId,scopes:["chat"],remainingMs:60_000};
    const ask = {...envelope("chat.read",chat),grantId};
    const projection = {v:1,deviceId:peer,grantId,snapshotId:randomUUID(),rows:[]};
    expect((await android("poll", delegated, "", direct)).status).toBe(401);
    expect((await android("poll", delegated, phone.token, hosted)).status).toBe(404);
    expect((await android("snapshot", projection)).status).toBe(403);
    expect((await android("poll", delegated)).data).toMatchObject({grantId,deviceId:peer,request:null});
    expect((await mac("state")).data).toMatchObject({connected:true,delegated:true,grantId,scopes:["chat"]});
    expect((await android("snapshot",projection,other.token)).status).toBe(403);
    expect((await android("snapshot",projection)).status).toBe(200);
    expect(snapshot.get(peer)?.remainingMs).toBeLessThanOrEqual(15_000);
    expect((await mac("request",{...envelope("terminal.read"),grantId})).status).toBe(400);
    expect((await mac("request",ask,{},other.device.id)).status).toBe(400);
    const rid = (await mac("request",ask)).data.id;
    expect(relayId(rid)).toBe(true);
    expect((await android("poll",ver)).data.request).toBeNull();
    expect((await android("disconnect",ver)).data.cleared).toBe(true);
    expect((await android("poll",delegated)).data.request).toMatchObject({kind:"chat.read",id:rid});
    expect((await android("check",{v:1,id:rid})).status).toBe(400);
    expect((await android("check",{v:1,id:rid,grantId},other.token)).status).toBe(400);
    expect((await android("check",{v:1,id:rid,grantId})).status).toBe(200);
    expect((await mac("disconnect",ver)).status).toBe(200);
    expect((await android("poll",delegated)).status).toBe(409);
    expect((await android("finish",{v:1,id:rid,grantId,status:"failed",body:{}})).status).toBe(400);
    expect((await mac("result/" + rid)).data.status).toBe("expired");
    expect(snapshot.get(peer)).toBeNull();
    const nextGrant = {...delegated,grantId:randomUUID()};
    expect((await android("poll",nextGrant)).status).toBe(200);
    expect((await android("snapshot",{...projection,snapshotId:randomUUID()})).status).toBe(403);
    // Real loopback control + pinned LAN sockets, not a callback-only test.
    // Register the wait *before* triggering the opposite end in each direction.
    const pulls = vi.spyOn(relay, "waitForPoll");
    const readers = vi.spyOn(relay, "waitForResult");
    const hanging = {...nextGrant, waitMs:10000, progress:true};
    const waiting = android("poll", hanging);
    await vi.waitFor(() => expect(pulls).toHaveBeenCalledTimes(1), {interval: 5, timeout: 3000});
    expect((await mac("state")).data).toMatchObject({progress:true, grantId:nextGrant.grantId});
    expect(await livePeers()).toEqual([peer]); // background grant, no UI SSE connection
    const observed = {...envelope("chat.progress", {...chat, cursor:""}), grantId:nextGrant.grantId};
    const progressId = (await mac("request", observed)).data.id;
    expect(relayId(progressId)).toBe(true);
    expect((await waiting).data.request).toMatchObject({kind:"chat.progress",id:progressId});
    const deliveryHeaders = {"x-moze-wait-ms":"3500"};
    const get = () => mac("result/" + progressId, undefined, deliveryHeaders);
    expect((await mac("result/" + progressId, undefined, {"x-moze-wait-ms":"5001"})).status).toBe(400);
    const waitingResult = get();
    await vi.waitFor(() => expect(readers).toHaveBeenCalledTimes(1), {interval: 5, timeout: 3000});
    const progressBody = {cursor:"a".repeat(64), revision:"b".repeat(64), runId:"c".repeat(64), messageId:"m",
                          busy:true, changed:true, elapsedMs:123, thinking:"整理中", text:"部分正文",
                          tools:[{id:"t",name:"检索",status:"running"}]};
    const lease = {v:1,id:progressId,grantId:nextGrant.grantId};
    expect((await android("check",lease)).status).toBe(200);
    expect((await android("finish",{...lease,status:"ok",body:progressBody})).status).toBe(200);
    expect((await waitingResult).data).toEqual({v:1,status:"ok",body:progressBody});
    const stopId = (await mac("request", {
      ...envelope("chat.stop", {...chat,runId:progressBody.runId}), grantId:nextGrant.grantId
    })).data.id;
    expect((await android("poll", hanging)).data.request).toMatchObject({kind:"chat.stop",id:stopId});
    const rotated = mac("result/" + stopId, undefined, deliveryHeaders);
    await vi.waitFor(() => expect(readers).toHaveBeenCalledTimes(2), {interval: 5, timeout: 3000});
    controlToken = "d".repeat(43);
    expect((await android("finish",{...lease,id:stopId,status:"ok",body:{accepted:true}})).status).toBe(200);
    expect((await rotated).status).toBe(403);
    expect((await mac("result/" + stopId)).data.status).toBe("ok");
    const sleep = android("poll", hanging);
    await vi.waitFor(() => expect(pulls).toHaveBeenCalledTimes(3), {interval: 5, timeout: 3000});
    expect((await mac("disconnect",ver)).status).toBe(200);
    expect((await sleep).status).toBe(409);
    expect(await livePeers()).toEqual([]);
    expect((await get()).data.status).toBe("expired");
    pulls.mockRestore();
    readers.mockRestore();
    const pending = (await mac("request", envelope("task.list"))).data.id;
    expect((await android("poll", ver)).data.request).toMatchObject({id: pending});
    expect((await fetch(root + "/devices/" + peer, {
      method: "DELETE", headers: {[CONTROL_TOKEN_HEADER]: controlToken},
    })).status).toBe(200);
    expect(relay.result(peer, String(pending)).status).toBe("expired");
    expect((await android("finish", {...ack, id: pending})).status).toBe(401);
    expect((await android("poll",nextGrant)).status).toBe(401);
    expect((await mac("result/" + pending)).status).toBe(404);
    expect((await mac("state")).status).toBe(404);
  } finally {
    e2e.close();
    await Promise.all(all.map(close));
    relay.clear(peer);
    relay.clear(other.device.id);
  }
}, 15000);

it("gates bidirectional continuation handoff independently, deduplicates lost receipts, and refuses revoking accepted copies", async () => {
  const {mkdtempSync, rmSync} = await import("node:fs");
  const {tmpdir} = await import("node:os");
  const {join} = await import("node:path");
  const dir = mkdtempSync(join(tmpdir(), "omb-handoff-600-"));
  vi.resetModules();
  vi.stubEnv("HOME", dir);
  vi.stubEnv("OMB_DATA_DIR", dir);
  const { DeviceRegistry: FreshDevices } = await import("../src/devices.ts");
  const devices = new FreshDevices();
  const handoffs = createContinuationHandoffStore();
  const controlToken = "t".repeat(43);
  const tls = ensureCompanionTls(dir);
  const proxy = createProxyHandler({
    continuationHandoffs: handoffs,
    harnessPort: 9,
    authenticate: (t) => devices.authenticate(t),
    confirmClientCapabilities: (id, v) => { devices.confirmClientCapabilities(id, v); },
    redeem: (c, n, r, rep, v) => devices.redeem(c, n, r, rep, v),
    serverName: () => "Mac-QA",
    desktop: () => null,
  });
  const control = createControlServer({
    continuationHandoffs: handoffs,
    devices,
    controlToken: () => controlToken,
    companionPort: 0,
    discovery: () => ({ advertising: false, name: "Mac-QA" }),
  });
  const listenSrv = (s: Server) => new Promise<number>((res) => s.listen(0, "127.0.0.1", () => res((s.address() as { port: number }).port)));
  const lan = httpsServer({ key: tls.key, cert: tls.cert }, (req, res) => proxy(req, res, "lan"));
  const lanPort = await listenSrv(lan);
  const ctrlPort = await listenSrv(control);

  const phoneReq = (method: string, path: string, token: string, body?: object) =>
    new Promise<{ status: number; data: Record<string, unknown> }>((resolve, reject) => {
      const payload = body ? JSON.stringify(body) : "";
      const req = httpsRequest({
        hostname: "127.0.0.1", port: lanPort, path, method, rejectUnauthorized: false,
        headers: {
          authorization: `Bearer ${token}`,
          "x-moze-client-capabilities": "2",
          ...(body ? { "content-type": "application/json", "content-length": Buffer.byteLength(payload) } : {}),
        },
      }, (res) => {
        const chunks: Buffer[] = [];
        res.on("data", (c: Buffer) => chunks.push(c));
        res.on("end", () => resolve({ status: res.statusCode ?? 0, data: JSON.parse(Buffer.concat(chunks).toString("utf8")) }));
      });
      req.on("error", reject);
      if (payload) req.write(payload);
      req.end();
    });

  const ctrlReq = async (method: string, path: string, body?: object) => {
    const res = await fetch(`http://127.0.0.1:${ctrlPort}${path}`, {
      method,
      headers: {
        [CONTROL_TOKEN_HEADER]: controlToken,
        ...(body ? { "content-type": "application/json" } : {}),
      },
      ...(body ? { body: JSON.stringify(body) } : {}),
    });
    return { status: res.status, data: await res.json() as Record<string, unknown> };
  };

  try {
    const win = devices.openPairing();
    const paired = devices.redeem(win.code, "Phone-QA", undefined, undefined, 2);
    if ("error" in paired) throw new Error(paired.error);
    const { device, token } = paired;
    expect(device.continuationHandoffAccess).toBe(false);

    // Even if desktopControl is turned on, continuationHandoff must NOT be inherited!
    expect((await ctrlReq("POST", `/devices/${device.id}/desktop-control`)).status).toBe(200);
    const offerBody = {
      schemaVersion: 1,
      handoffId: "handoff_phone_1",
      workspaceScope: "local",
      hasSharedWorkspaceAccess: true,
      location: { kind: "composer", botId: "bot1", threadId: "t1", cursorOffset: 12 },
      contentConsent: { includeLocation: true, includeDraft: true, includeDocCopy: false, includeAttachments: false },
      draftText: "请先确认预算表格",
    };
    expect((await phoneReq("POST", "/api/companion/handoff/offer", token, offerBody)).status).toBe(403);

    // Explicitly enable continuationHandoffAccess.
    expect((await ctrlReq("POST", `/devices/${device.id}/continuation-handoff`)).status).toBe(200);
    const firstOffer = await phoneReq("POST", "/api/companion/handoff/offer", token, offerBody);
    expect(firstOffer.status).toBe(201);
    expect(firstOffer.data.deduplicated).toBe(false);

    // Lost-receipt retry with identical handoffId + payload deduplicates (no second copy).
    const retryOffer = await phoneReq("POST", "/api/companion/handoff/offer", token, offerBody);
    expect(retryOffer.status).toBe(200);
    expect(retryOffer.data.deduplicated).toBe(true);

    // Mac accepts once -> writeCount == 1; read-only status verify never increments writeCount.
    const accepted = await ctrlReq("POST", "/handoff/handoff_phone_1/respond", { decision: "accept" });
    expect(accepted.status).toBe(200);
    expect((accepted.data.handoff as { status: string; writeCount: number }).status).toBe("accepted");
    expect((accepted.data.handoff as { writeCount: number }).writeCount).toBe(1);

    const readVerify = await phoneReq("GET", "/api/companion/handoff/handoff_phone_1", token);
    expect(readVerify.status).toBe(200);
    expect((readVerify.data.handoff as { writeCount: number }).writeCount).toBe(1);

    // Revoking an already-accepted handoff must fail honestly without claiming remote copy deletion.
    const revokeAccepted = await phoneReq("POST", "/api/companion/handoff/handoff_phone_1/revoke", token, {});
    expect(revokeAccepted.status).toBe(409);
    expect(revokeAccepted.data.code).toBe("already_accepted");

    // Mac -> Phone handoff + revoke while pending succeeds.
    const macOffer = await ctrlReq("POST", "/handoff/offer-to-phone", {
      deviceId: device.id,
      schemaVersion: 1,
      handoffId: "handoff_mac_1",
      workspaceScope: "local",
      hasSharedWorkspaceAccess: false,
      location: { kind: "doc", docId: "doc_1", cursorOffset: 0 },
      contentConsent: { includeLocation: true, includeDraft: false, includeDocCopy: true, includeAttachments: false },
      docCopy: { docId: "doc_1", title: "Pitch", markdown: "# Pitch\nHello" },
    });
    expect(macOffer.status).toBe(201);
    const macRevoke = await ctrlReq("POST", "/handoff/handoff_mac_1/revoke");
    expect(macRevoke.status).toBe(200);
    expect((macRevoke.data.handoff as { status: string }).status).toBe("revoked");

    // Non-shared workspace cannot send draft without docCopy.
    const restricted = await phoneReq("POST", "/api/companion/handoff/offer", token, {
      ...offerBody,
      handoffId: "handoff_restricted",
      hasSharedWorkspaceAccess: false,
    });
    expect(restricted.status).toBe(403);
    expect(restricted.data.code).toBe("handoff_workspace_restricted");
  } finally {
    await new Promise<void>((r) => lan.close(() => r()));
    await new Promise<void>((r) => control.close(() => r()));
    vi.unstubAllEnvs();
    rmSync(dir, { recursive: true, force: true });
  }
}, 15000);

it("persists continuation handoffs across restart with zero writes on read-only verify", async () => {
  const { mkdtempSync, rmSync, statSync } = await import("node:fs");
  const { tmpdir } = await import("node:os");
  const { join } = await import("node:path");
  const dir = mkdtempSync(join(tmpdir(), "omb-handoff-persist-601-"));
  const file = join(dir, "continuation-handoffs.json");
  try {
    const storeA = createContinuationHandoffStore(Date.now, file);
    const offered = storeA.offer("dev_1", "Pixel", "phoneToMac", {
      schemaVersion: 1,
      handoffId: "hoff_persist_001",
      workspaceScope: "mac:qa",
      hasSharedWorkspaceAccess: true,
      location: { kind: "chat", threadId: "t_friday", messageId: "m_21", title: "Friday" },
      contentConsent: { includeLocation: true, includeDraft: true },
      draftText: "继续修改预算段落",
    });
    expect(offered.ok).toBe(true);
    if (!offered.ok) return;
    const accepted = storeA.respond("dev_1", "hoff_persist_001", "accept", "phoneToMac");
    expect(accepted.ok).toBe(true);
    const writesBeforeRestart = storeA.diskWriteCount();
    expect(writesBeforeRestart).toBe(2);
    const mode = statSync(file).mode & 0o777;
    expect(mode).toBe(0o600);
    const mtimeBefore = statSync(file).mtimeMs;

    // Simulate Companion restart with brand-new store reading persisted file.
    const storeB = createContinuationHandoffStore(Date.now, file);
    const readBack = storeB.getReadOnly("dev_1", "hoff_persist_001");
    expect(readBack).not.toBeNull();
    expect(readBack?.digestSha256).toBe(offered.handoff.digestSha256);
    expect(readBack?.status).toBe("accepted");
    expect(readBack?.writeCount).toBe(1);
    expect(storeB.diskWriteCount()).toBe(0);
    expect(statSync(file).mtimeMs).toBe(mtimeBefore);
  } finally {
    rmSync(dir, { recursive: true, force: true });
  }
});
