import { randomUUID } from "node:crypto";
import { describe, expect, it } from "vitest";
import { createPhoneSnapshotStore, parsePhoneSnapshot } from "../src/phone-workspace-snapshot.ts";

const body = (patch: object = {}) => ({
  v: 1, deviceId: "fixture_phone", snapshotId: randomUUID(),
  rows: [{kind: "thread", id: "synthetic", title: "Synthetic title",
    botId: "fixture_bot", busy: true, unread: false, updatedAt: 0}],
  ...patch,
});
describe("foreground phone workspace metadata", () => {
  it("rejects a body identity differing from its paired transport subject", () => {
    expect(parsePhoneSnapshot("other_phone", body())).toBeNull();
    expect(parsePhoneSnapshot("", body())).toBeNull();
  });
  it("rejects unknown fields, duplicate handles, unsupported version and unsafe fields", () => {
    const snapshot = body();
    expect(parsePhoneSnapshot("fixture_phone", body({v: 2}))).toBeNull();
    expect(parsePhoneSnapshot("fixture_phone", body({bearer: "fixture"}))).toBeNull();
    expect(parsePhoneSnapshot("fixture_phone", body({rows: [...snapshot.rows, ...snapshot.rows]}))).toBeNull();
    for (const patch of [{id: "../synthetic"}, {content: "not allowed"},
      {updatedAt: Number.MAX_SAFE_INTEGER}, {title: "line\nbreak"}, {unread: 1}]) {
      expect(parsePhoneSnapshot("fixture_phone", body({rows: [{...snapshot.rows[0], ...patch}]}))).toBeNull();
    }
  });
  it("isolates peers, expires, clears, and rejects replays after a newer share", () => {
    let now = 1000;
    const store = createPhoneSnapshotStore(() => now);
    const a = body(), b = body();
    expect(store.put("fixture_phone", a)).toEqual({v: 1, deviceId: a.deviceId, snapshotId: a.snapshotId, accepted: true});
    expect(store.get("other_phone")).toBeNull();
    expect(store.put("fixture_phone", b)).toMatchObject({accepted: true});
    expect(store.put("fixture_phone", a)).toBeNull();
    expect(store.get("fixture_phone")).toMatchObject({snapshotId: b.snapshotId, remainingMs: 300000});
    store.clear("fixture_phone");
    expect(store.get("fixture_phone")).toBeNull();
    store.put("fixture_phone", b);
    now += 300000;
    expect(store.get("fixture_phone")).toBeNull();
  });
  it("bounds the number of snapshots retained per device", () => {
    const store = createPhoneSnapshotStore();
    for (let i = 0; i < 16; i++) expect(store.put("fixture_phone", body())).not.toBeNull();
    expect(store.put("fixture_phone", body())).toBeNull();
  });
});

import { mkdtempSync, rmSync } from "node:fs";
import { tmpdir } from "node:os";
import { join } from "node:path";
import { createServer as httpsServer, request as httpsRequest } from "node:https";
import { createServer as httpServer, type Server } from "node:http";
import { createProxyHandler } from "../src/proxy.ts";
import { ensureCompanionTls } from "../src/tls.ts";

const start = async (server: Server) => {
  await new Promise<void>((resolve) => server.listen(0, "127.0.0.1", resolve));
  const address = server.address();
  if (!address || typeof address === "string") throw new Error("missing fixture port");
  return address.port;
};
const close = (server: Server) => new Promise<void>(done => server.close(() => done()));
it("accepts only the expected device on actual pinned TLS and rejects plaintext and relay", async () => {
  const home = mkdtempSync(join(tmpdir(), "moze-snapshot-fixture-"));
  const tls = ensureCompanionTls(home);
  const store = createPhoneSnapshotStore();
  const proxy = createProxyHandler({
    harnessPort: 1,
    serverName: () => "Fixture",
    authenticate: token => token === "fixture-bearer" ? {
      id: "fixture_phone", browserControlAccess: false, cloudDesktopAccess: false,
    } : null,
    redeem: () => { throw new Error("pairing not exercised"); },
    acceptPhoneWorkspaceSnapshot: store.put,
  });
  const https = httpsServer(tls, (req, res) => proxy(req, res, "lan"));
  const plain = httpServer((req, res) => proxy(req, res, "lan"));
  const relay = httpsServer(tls, (req, res) => proxy(req, res, "origin"));
  const path = "/api/companion/phone/snapshot";
  const send = (port: number, payload: unknown, token?: string, url = path, method = "POST") =>
    new Promise<number>((resolve, reject) => {
      const data = JSON.stringify(payload);
      const req = httpsRequest({
        host: "127.0.0.1", port, path: url, method,
        ca: tls.cert, servername: "Moze Companion",
        checkServerIdentity: (_host, leaf) =>
          leaf.fingerprint256.replaceAll(":", "").toLowerCase() === tls.fingerprint
            ? undefined : new Error("wrong fixture leaf"),
        headers: {"content-type": "application/json", ...(token ? {authorization: "Bearer " + token} : {})},
      }, res => { res.resume(); res.on("end", () => resolve(res.statusCode ?? 0)); });
      req.on("error", reject);
      req.end(method === "GET" ? undefined : data);
    });
  try {
    const [a, b, c] = await Promise.all([start(https), start(plain), start(relay)]);
    expect(await send(a, body())).toBe(401);
    expect(await send(a, null, undefined, path, "GET")).toBe(401);
    expect(await send(a, null, "fixture-bearer", path, "GET")).toBe(200);
    expect(store.get("fixture_phone")).toBeNull();
    expect(await send(a, body({deviceId: "other_phone"}), "fixture-bearer")).toBe(400);
    expect(await send(a, body(), "fixture-bearer", path + "?extra=1")).toBe(404);
    expect(await send(c, body(), "fixture-bearer")).toBe(404);
    expect((await fetch("http://127.0.0.1:" + b + path, {method: "POST",
      headers: {authorization: "Bearer fixture-bearer"}, body: JSON.stringify(body())})).status).toBe(404);
    const good = body();
    expect(await send(a, good, "fixture-bearer")).toBe(200);
    expect(store.get("fixture_phone")?.snapshotId).toBe(good.snapshotId);
    expect(store.get("other_phone")).toBeNull();
  } finally {
    await Promise.all([close(https), close(plain), close(relay)]);
    rmSync(home, {recursive: true, force: true});
  }
}, 12000);
