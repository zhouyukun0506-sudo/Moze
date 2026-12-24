// Per-device fine-grained desktop grants, legacy client restriction, stream
// isolation and immediate release on control revocation.
import { createServer, type IncomingMessage, type Server, type ServerResponse } from "node:http";
import { afterEach, describe, expect, it } from "vitest";

import { createProxyHandler } from "../src/proxy.ts";
import { workerPort } from "../../server/testing/worker-port.ts";

const freePorts = async (span: number): Promise<number> => {
  const hold = (port: number): Promise<Server> =>
    new Promise((resolve, reject) => {
      const server = createServer();
      server.once("error", reject);
      server.listen(port, "127.0.0.1", () => resolve(server));
    });
  for (let attempt = 0; attempt < 40; attempt++) {
    const candidate = workerPort(20_000, 9_000);
    const held: Server[] = [];
    let free = true;
    for (let i = 0; i < span; i++) {
      try {
        held.push(await hold(candidate + i));
      } catch {
        free = false;
        break;
      }
    }
    for (const server of held) await new Promise<void>((r) => server.close(() => r()));
    if (free) return candidate;
  }
  throw new Error(`could not find ${span} free consecutive ports`);
};

interface Device {
  id: string;
  cloudDesktopAccess: boolean;
  browserControlAccess: boolean;
  desktopAccess?: boolean;
  desktopViewAccess?: boolean;
  desktopControlAccess?: boolean;
  desktopFileAccess?: boolean;
  desktopExecAccess?: boolean;
  capabilitiesVersion?: number;
}

const quiet = (res: ServerResponse, status: number, body: unknown) => {
  const text = JSON.stringify(body);
  res.writeHead(status, { "content-type": "application/json", "content-length": Buffer.byteLength(text) });
  res.end(text);
};

const waitFor = async (predicate: () => boolean, label: string, timeoutMs = 2_000): Promise<void> => {
  const deadline = Date.now() + timeoutMs;
  while (Date.now() < deadline) {
    if (predicate()) return;
    await new Promise((resolve) => setTimeout(resolve, 10));
  }
  throw new Error(`timed out waiting for ${label}`);
};

const closedWithin = (promise: Promise<unknown>, timeoutMs = 2_000): Promise<"closed" | "timeout"> =>
  Promise.race([
    promise.then(() => "closed" as const, () => "closed" as const),
    new Promise<"timeout">((resolve) => setTimeout(() => resolve("timeout"), timeoutMs)),
  ]);

describe("per-device fine-grained desktop grants", () => {
  const servers: Server[] = [];
  afterEach(async () => {
    for (const server of servers.splice(0)) await new Promise<void>((r) => server.close(() => r()));
  });

  async function fixture() {
    const base = await freePorts(3);
    const desktopPort = base;
    const proxyPort = base + 1;
    const harnessPort = base + 2;
    const calls: Array<{ method: string; url: string; token?: string; body?: any }> = [];
    const releases: any[] = [];
    const harnessCalls: Array<{ method: string; url: string }> = [];
    let current: Device | null = {
      id: "d1",
      cloudDesktopAccess: false,
      browserControlAccess: false,
      desktopViewAccess: false,
      desktopControlAccess: false,
      desktopFileAccess: false,
      desktopExecAccess: false,
      capabilitiesVersion: 2,
    };
    let streamRes: ServerResponse | null = null;
    let inputMode: "ok" | "hang" = "ok";

    const desktop = createServer(async (req: IncomingMessage, res: ServerResponse) => {
      const chunks: Buffer[] = [];
      for await (const chunk of req) chunks.push(chunk as Buffer);
      const raw = Buffer.concat(chunks).toString("utf8");
      let parsed: any = null;
      try {
        parsed = raw ? JSON.parse(raw) : null;
      } catch {
        parsed = null;
      }
      if (req.url === "/input" && parsed?.events?.[0]?.type === "release") {
        releases.push(parsed);
        quiet(res, 200, { ok: true, applied: 2 });
        return;
      }
      if (req.url === "/stream") {
        calls.push({ method: req.method ?? "", url: req.url ?? "", token: req.headers["x-moze-desktop-token"] as string | undefined });
        res.writeHead(200, { "content-type": "text/plain" });
        res.write("frame-1\n");
        streamRes = res;
        return;
      }
      if (req.url === "/info") {
        calls.push({ method: req.method ?? "", url: req.url ?? "", token: req.headers["x-moze-desktop-token"] as string | undefined });
        quiet(res, 200, {
          ok: true,
          running: true,
          accessibility: true,
          screenRecording: true,
          controlAvailable: true,
          capabilities: { picture: true, control: true, upload: true },
        });
        return;
      }
      if (req.url === "/exec" && inputMode === "hang") {
        calls.push({ method: req.method ?? "", url: req.url ?? "", token: req.headers["x-moze-desktop-token"] as string | undefined });
        return;
      }
      calls.push({
        method: req.method ?? "",
        url: req.url ?? "",
        token: req.headers["x-moze-desktop-token"] as string | undefined,
        ...(parsed ? { body: parsed } : {}),
      });
      quiet(res, 200, { ok: true, applied: 1 });
    });

    const harness = createServer(async (req: IncomingMessage, res: ServerResponse) => {
      for await (const _chunk of req) {
        // drain
      }
      harnessCalls.push({ method: req.method ?? "", url: req.url ?? "" });
      quiet(res, 200, { ok: true, joined: true });
    });

    const confirmations: Array<{ id: string; version: number }> = [];
    const redeemCalls: unknown[][] = [];
    const handler = createProxyHandler({
      harnessPort,
      authenticate: (token) => (token === "tok" ? current : null),
      confirmClientCapabilities: (id, version) => {
        confirmations.push({ id, version });
        if (current?.id === id) {
          current = { ...current, capabilitiesVersion: Math.max(current.capabilitiesVersion ?? 0, version) };
        }
      },
      redeem: (...args) => {
        redeemCalls.push(args);
        return { token: "paired", device: { id: "new-device" } };
      },
      serverName: () => "Capability test",
      desktopServer: { port: desktopPort, token: "fixture" },
    });
    const proxy = createServer(handler);
    servers.push(desktop, harness, proxy);
    await new Promise<void>((resolve) => desktop.listen(desktopPort, "127.0.0.1", resolve));
    await new Promise<void>((resolve) => harness.listen(harnessPort, "127.0.0.1", resolve));
    await new Promise<void>((resolve) => proxy.listen(proxyPort, "127.0.0.1", resolve));

    const call = async (
      method: string,
      path: string,
      options: { token?: string | null; body?: unknown; headers?: Record<string, string> } = {},
    ) => {
      const token = options.token === undefined ? "tok" : options.token;
      const res = await fetch(`http://127.0.0.1:${proxyPort}${path}`, {
        method,
        headers: {
          ...(token ? { authorization: `Bearer ${token}` } : {}),
          ...(method === "POST" ? { "content-type": "application/json" } : {}),
          ...(options.headers ?? {}),
        },
        ...(method === "POST" ? { body: JSON.stringify(options.body ?? {}) } : {}),
      });
      const text = await res.text();
      let json: any = null;
      try {
        json = text ? JSON.parse(text) : null;
      } catch {
        json = null;
      }
      return { status: res.status, json, text };
    };

    const setDevice = (patch: Partial<Device> | null) => {
      current = patch === null ? null : current ? { ...current, ...patch } : null;
    };

    return {
      proxyPort,
      handler,
      call,
      setDevice,
      current: () => current,
      calls,
      releases,
      harnessCalls,
      confirmations,
      redeemCalls,
      setStreamRes: (res: ServerResponse | null) => {
        streamRes = res;
      },
      streamRes: () => streamRes,
      setInputMode: (mode: "ok" | "hang") => {
        inputMode = mode;
      },
    };
  }

  it("allows only the matching capability and leaves the desktop untouched on refusal", async () => {
    const f = await fixture();

    // Paired-only confirmed device: every embedded desktop route is refused.
    expect((await f.call("GET", "/api/companion/desktop/info")).status).toBe(403);
    expect((await f.call("GET", "/api/companion/desktop/frame")).json.code).toBe("view_revoked");
    expect((await f.call("GET", "/api/companion/desktop/stream")).status).toBe(403);
    expect((await f.call("GET", "/api/companion/desktop/windows")).status).toBe(403);
    expect((await f.call("POST", "/api/companion/desktop/input")).json.code).toBe("control_revoked");
    expect((await f.call("POST", "/api/companion/desktop/window/focus")).json.code).toBe("control_revoked");
    expect((await f.call("POST", "/api/companion/desktop/upload", { body: { action: "verify" } })).json.code).toBe("file_revoked");
    expect((await f.call("POST", "/api/companion/desktop/exec", { body: { command: "true" } })).json.code).toBe("exec_revoked");
    expect((await f.call("POST", "/api/companion/desktop/request-permissions")).json.code).toBe("view_revoked");
    expect(f.calls).toHaveLength(0);

    // View grant only: picture routes work, input/file/exec stay refused.
    f.setDevice({ desktopViewAccess: true });
    expect((await f.call("GET", "/api/companion/desktop/info")).status).toBe(200);
    expect((await f.call("GET", "/api/companion/desktop/frame")).status).toBe(200);
    expect((await f.call("GET", "/api/companion/desktop/windows")).status).toBe(200);
    expect((await f.call("POST", "/api/companion/desktop/request-permissions")).status).toBe(200);
    expect(f.calls.map((entry) => entry.url)).toEqual(["/info", "/frame", "/windows", "/request-permissions"]);
    expect((await f.call("POST", "/api/companion/desktop/input")).status).toBe(403);
    expect((await f.call("POST", "/api/companion/desktop/window/focus")).status).toBe(403);
    expect((await f.call("POST", "/api/companion/desktop/upload", { body: { action: "verify" } })).status).toBe(403);
    expect((await f.call("POST", "/api/companion/desktop/exec", { body: { command: "true" } })).status).toBe(403);
    expect(f.calls).toHaveLength(4);

    // Control grant only: input/focus work, picture/file/exec stay refused.
    f.setDevice({ desktopViewAccess: false, desktopControlAccess: true });
    expect((await f.call("POST", "/api/companion/desktop/input", { body: { events: [] } })).status).toBe(200);
    expect((await f.call("POST", "/api/companion/desktop/window/focus", { body: { restore: true } })).status).toBe(200);
    expect(f.calls.slice(4).map((entry) => entry.url)).toEqual(["/input", "/window/focus"]);
    expect((await f.call("GET", "/api/companion/desktop/frame")).json.code).toBe("view_revoked");
    expect((await f.call("GET", "/api/companion/desktop/info")).status).toBe(403);
    expect((await f.call("POST", "/api/companion/desktop/upload", { body: { action: "verify" } })).status).toBe(403);
    expect((await f.call("POST", "/api/companion/desktop/exec", { body: { command: "true" } })).status).toBe(403);
    expect(f.calls).toHaveLength(6);

    // File grant only: upload actions pass, picture/input stay refused.
    f.setDevice({ desktopViewAccess: false, desktopControlAccess: false, desktopFileAccess: true });
    expect((await f.call("POST", "/api/companion/desktop/upload", { body: { action: "verify", id: "u1" } })).status).toBe(200);
    expect((await f.call("POST", "/api/companion/desktop/upload", { body: { action: "finish", id: "u1" } })).status).toBe(200);
    expect(f.calls.slice(6).map((entry) => `${entry.url}:${entry.body?.action}`)).toEqual([
      "/upload:verify", "/upload:finish",
    ]);
    expect((await f.call("GET", "/api/companion/desktop/frame")).status).toBe(403);
    expect((await f.call("POST", "/api/companion/desktop/input", { body: { events: [] } })).status).toBe(403);
    expect(f.calls).toHaveLength(8);

    // Unpaired token: never reaches the desktop or harness.
    f.setDevice(null);
    expect((await f.call("GET", "/api/companion/desktop/info")).status).toBe(401);
    expect((await f.call("POST", "/api/companion/desktop/input", { body: { events: [] } })).status).toBe(401);
    expect((await f.call("GET", "/api/companion/desktop/info", { token: "wrong" })).status).toBe(401);
    expect(f.calls).toHaveLength(8);
    expect(f.harnessCalls).toHaveLength(0);
  });

  it("revoking one grant leaves the other grants working and overlays info with current control rights", async () => {
    const f = await fixture();
    f.setDevice({ desktopViewAccess: true, desktopControlAccess: true, desktopFileAccess: true });

    expect((await f.call("POST", "/api/companion/desktop/input", { body: { events: [] } })).status).toBe(200);
    f.setDevice({ desktopControlAccess: false });
    const control = await f.call("POST", "/api/companion/desktop/input", { body: { events: [] } });
    expect(control.status).toBe(403);
    expect(control.json.code).toBe("control_revoked");
    expect(control.json.error).toContain("Control input");
    expect((await f.call("POST", "/api/companion/desktop/window/focus", { body: {} })).json.code).toBe("control_revoked");

    // Picture and upload keep working with control revoked, and /info tells the
    // phone that control is no longer available while picture is.
    const frame = await f.call("GET", "/api/companion/desktop/frame");
    expect(frame.status).toBe(200);
    expect((await f.call("POST", "/api/companion/desktop/upload", { body: { action: "verify" } })).status).toBe(200);
    const info = await f.call("GET", "/api/companion/desktop/info");
    expect(info.status).toBe(200);
    expect(info.json.controlAvailable).toBe(false);
    expect(info.json.capabilities).toMatchObject({ picture: true, control: false, upload: true });
    expect(f.calls.map((entry) => entry.url)).toEqual(["/input", "/frame", "/upload", "/info"]);

    // Revoke view while control stays allowed: picture refused, control passes.
    f.setDevice({ desktopViewAccess: false, desktopControlAccess: true });
    expect((await f.call("GET", "/api/companion/desktop/frame")).json.code).toBe("view_revoked");
    expect((await f.call("GET", "/api/companion/desktop/info")).status).toBe(403);
    expect((await f.call("POST", "/api/companion/desktop/input", { body: { events: [] } })).status).toBe(200);
    expect(f.calls).toHaveLength(5);
  });

  it("requires the shell grant plus a desktop or assistant base grant for command execution", async () => {
    const f = await fixture();

    f.setDevice({ desktopExecAccess: true });
    const noBase = await f.call("POST", "/api/companion/desktop/exec", { body: { command: "true" } });
    expect(noBase.status).toBe(403);
    expect(noBase.json.code).toBe("exec_revoked");
    expect(f.calls).toHaveLength(0);

    f.setDevice({ desktopExecAccess: false, desktopViewAccess: true });
    expect((await f.call("POST", "/api/companion/desktop/exec", { body: { command: "true" } })).status).toBe(403);
    expect(f.calls).toHaveLength(0);

    f.setDevice({ desktopExecAccess: true, desktopViewAccess: true });
    expect((await f.call("POST", "/api/companion/desktop/exec", { body: { command: "true" } })).status).toBe(200);
    expect(f.calls.map((entry) => entry.url)).toEqual(["/exec"]);

    f.setDevice({ desktopViewAccess: false, desktopControlAccess: true });
    expect((await f.call("POST", "/api/companion/desktop/exec", { body: { command: "true" } })).status).toBe(200);

    f.setDevice({ desktopControlAccess: false, cloudDesktopAccess: true });
    expect((await f.call("POST", "/api/companion/desktop/exec", { body: { command: "true" } })).status).toBe(200);
    expect(f.calls).toHaveLength(3);

    // Legacy phone with every stored desktop grant still needs the upgrade.
    f.setDevice({
      capabilitiesVersion: 0,
      desktopViewAccess: true,
      desktopControlAccess: true,
      desktopFileAccess: true,
      desktopExecAccess: true,
    });
    const legacy = await f.call("POST", "/api/companion/desktop/exec", { body: { command: "true" } });
    expect(legacy.status).toBe(403);
    expect(legacy.json.code).toBe("client_upgrade_required");
    expect(f.calls).toHaveLength(3);
  });

  it("restricts legacy paired phones with an upgrade hint but keeps explicit assistant grants working", async () => {
    const f = await fixture();
    f.setDevice({
      capabilitiesVersion: 0,
      desktopAccess: true,
      cloudDesktopAccess: true,
      browserControlAccess: true,
    });
    for (const [method, path, body] of [
      ["GET", "/api/companion/desktop/info", undefined],
      ["GET", "/api/companion/desktop/frame", undefined],
      ["POST", "/api/companion/desktop/input", { events: [] }],
      ["POST", "/api/companion/desktop/upload", { action: "verify" }],
      ["POST", "/api/companion/desktop/exec", { command: "true" }],
    ] as Array<[string, string, unknown]>) {
      const refused = await f.call(method, path, body === undefined ? {} : { body });
      expect(refused.status, `${method} ${path}`).toBe(403);
      expect(refused.json.code, `${method} ${path}`).toBe("client_upgrade_required");
      expect(refused.json.error).toContain("Update Moze on your phone");
    }
    expect(f.calls).toHaveLength(0);
    expect(f.confirmations).toEqual([]);

    // The two existing explicit assistant grants stay available to old phones.
    expect((await f.call("POST", "/api/bots/bot_1/computer/join", { body: {} })).status).toBe(200);
    expect((await f.call("POST", "/api/bots/bot_1/browser/action", { body: { action: "click" } })).status).toBe(200);
    expect(f.harnessCalls.map((entry) => `${entry.method} ${entry.url}`)).toEqual([
      "POST /api/bots/bot_1/computer/join",
      "POST /api/bots/bot_1/browser/action",
    ]);

    // Without explicit grants they remain refused, even with a fine-grained header.
    f.setDevice({ cloudDesktopAccess: false, browserControlAccess: false, capabilitiesVersion: 0 });
    expect((await f.call("POST", "/api/bots/bot_1/computer/join", { body: {} })).status).toBe(403);
    expect((await f.call("POST", "/api/bots/bot_1/browser/action", { body: {} })).status).toBe(403);
    expect(f.harnessCalls).toHaveLength(2);
  });

  it("confirms the fine-grained protocol from an authenticated header and pairing request", async () => {
    const f = await fixture();
    f.setDevice({
      capabilitiesVersion: 0,
      desktopViewAccess: false,
      desktopControlAccess: true,
    });
    // A forged or malformed header does not confirm anything.
    for (const value of ["", "0", "1", "-2", "two"]) {
      const refused = await f.call("POST", "/api/companion/desktop/input", {
        body: { events: [] },
        headers: { "x-moze-client-capabilities": value },
      });
      expect(refused.status, value).toBe(403);
      expect(refused.json.code).toBe("client_upgrade_required");
    }
    expect(f.confirmations).toEqual([]);
    expect(f.calls).toHaveLength(0);

    const confirmed = await f.call("POST", "/api/companion/desktop/input", {
      body: { events: [] },
      headers: { "x-moze-client-capabilities": "2" },
    });
    expect(confirmed.status).toBe(200);
    expect(f.confirmations).toEqual([{ id: "d1", version: 2 }]);
    expect(f.current()?.capabilitiesVersion).toBe(2);
    // The server recorded it: the header is not needed on later requests.
    expect((await f.call("POST", "/api/companion/desktop/input", { body: { events: [] } })).status).toBe(200);

    // Pairing carries the phone's version into redeem and reports the host's.
    const paired = await f.call("POST", "/api/pair", {
      token: null,
      body: { credential: "123456", deviceName: "New phone", capabilitiesVersion: 2 },
    });
    expect(paired.status).toBe(201);
    expect(paired.json.capabilitiesVersion).toBe(2);
    expect(f.redeemCalls.at(-1)?.[4]).toBe(2);
  });

  it("keeps picture streams open when control is revoked, releases input, and closes view streams only on view revoke", async () => {
    const f = await fixture();
    f.setDevice({ desktopViewAccess: true, desktopControlAccess: true });

    const stream = await fetch(`http://127.0.0.1:${f.proxyPort}/api/companion/desktop/stream`, {
      headers: { authorization: "Bearer tok" },
    });
    expect(stream.status).toBe(200);
    const reader = stream.body!.getReader();
    const decoder = new TextDecoder();
    expect(decoder.decode((await reader.read()).value)).toContain("frame-1");
    await waitFor(() => f.streamRes() !== null, "stream subscription");

    // Revoking control: release input immediately, keep the picture stream.
    f.setDevice({ desktopControlAccess: false });
    f.handler.revokeCapability("d1", "desktopControl");
    await waitFor(() => f.releases.length === 1, "release after control revoke");
    expect(JSON.stringify(f.releases[0])).toContain('"type":"release"');
    expect(JSON.stringify(f.releases[0])).toContain('"action":"up"');
    expect(JSON.stringify(f.releases[0])).toContain('"button":"left"');
    expect(f.streamRes()?.destroyed ?? true).toBe(false);
    f.streamRes()!.write("frame-2\n");
    const next = await Promise.race([
      reader.read().then((chunk) => ({ kind: "data" as const, value: decoder.decode(chunk.value) })),
      new Promise<{ kind: "timeout" }>((resolve) => setTimeout(() => resolve({ kind: "timeout" }), 1_500)),
    ]);
    expect(next.kind).toBe("data");
    expect(next.kind === "data" ? next.value : "").toContain("frame-2");
    const input = await f.call("POST", "/api/companion/desktop/input", { body: { events: [] } });
    expect(input.status).toBe(403);
    expect(input.json.code).toBe("control_revoked");
    expect(f.calls.filter((entry) => entry.url === "/input")).toHaveLength(0);

    // Revoking view closes the picture stream without another release.
    f.setDevice({ desktopViewAccess: false });
    f.handler.revokeCapability("d1", "desktopView");
    expect(await closedWithin(reader.read())).toBe("closed");
    expect(f.releases).toHaveLength(1);

    // Device disconnect closes remaining streams and releases input too.
    f.setDevice({ desktopViewAccess: true, desktopControlAccess: true });
    const second = await fetch(`http://127.0.0.1:${f.proxyPort}/api/companion/desktop/stream`, {
      headers: { authorization: "Bearer tok" },
    });
    expect(second.status).toBe(200);
    const secondReader = second.body!.getReader();
    await secondReader.read();
    f.setDevice(null);
    f.handler.disconnectDevice("d1");
    expect(await closedWithin(secondReader.read())).toBe("closed");
    await waitFor(() => f.releases.length === 2, "release after device disconnect");
    expect((await f.call("GET", "/api/companion/desktop/info")).status).toBe(401);
  });

  it("closes an in-flight command request when only the shell grant is revoked", async () => {
    const f = await fixture();
    f.setDevice({ desktopViewAccess: true, desktopExecAccess: true });
    f.setInputMode("hang");
    const pending = fetch(`http://127.0.0.1:${f.proxyPort}/api/companion/desktop/exec`, {
      method: "POST",
      headers: { authorization: "Bearer tok", "content-type": "application/json" },
      body: JSON.stringify({ command: "sleep 60" }),
    }).then((res) => {
      res.body?.cancel().catch(() => {});
      return res;
    });
    await waitFor(() => f.calls.some((entry) => entry.url === "/exec"), "exec starts");
    f.setDevice({ desktopExecAccess: false });
    f.handler.revokeCapability("d1", "desktopExec");
    expect(await closedWithin(pending)).toBe("closed");
    // Picture requests were never closed or touched by the exec revoke.
    f.setInputMode("ok");
    expect((await f.call("GET", "/api/companion/desktop/frame")).status).toBe(200);
  });
});
