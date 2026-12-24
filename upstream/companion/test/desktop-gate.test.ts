// Host-side authorization for the embedded Mac desktop surface, without booting the harness:
// every refusal must leave the desktop server untouched.
import { createServer, type Server } from "node:http";
import { describe, expect, it } from "vitest";

import { createProxyHandler } from "../src/proxy.ts";
import { workerPort } from "../../server/testing/worker-port.ts";

const freePorts = async (span = 1): Promise<number> => {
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

describe("embedded desktop per-device authorization", () => {
  it("gates every route by capability and aborts streams after revocation", async () => {
    const port = await freePorts(2);
    const calls: Array<{ method: string; url: string; token?: string; body?: unknown }> = [];
    const desktop = createServer(async (req, res) => {
      const chunks: Buffer[] = [];
      for await (const chunk of req) chunks.push(chunk as Buffer);
      const raw = Buffer.concat(chunks).toString("utf8");
      calls.push({
        method: req.method ?? "",
        url: req.url ?? "",
        token: req.headers["x-moze-desktop-token"] as string | undefined,
        ...(raw ? { body: JSON.parse(raw) } : {}),
      });
      if (req.url === "/stream") {
        res.writeHead(200, { "content-type": "text/plain" });
        res.write("frame-1\n");
        return;
      }
      res.writeHead(200, { "content-type": "application/json" });
      res.end('{"ok":true}');
    });
    type Caps = {
      id: string; cloudDesktopAccess: boolean; browserControlAccess: boolean;
      desktopAccess?: boolean; desktopViewAccess?: boolean; desktopControlAccess?: boolean; desktopFileAccess?: boolean;
      desktopExecAccess?: boolean; capabilitiesVersion?: number;
    };
    let current: Caps | null = {
      id: "d1", cloudDesktopAccess: false, browserControlAccess: false, desktopAccess: false, desktopExecAccess: false,
      capabilitiesVersion: 2,
    };
    const handler = createProxyHandler({
      harnessPort: 1,
      authenticate: (t) => (t === "tok" ? current : null),
      redeem: () => ({ error: "unused", code: "pairing_code_wrong" }),
      serverName: () => "Desktop gate test",
      desktopServer: { port, token: "fixture" },
    });
    const proxy = createServer(handler);
    try {
      await new Promise<void>((resolve) => desktop.listen(port, "127.0.0.1", resolve));
      await new Promise<void>((resolve) => proxy.listen(port + 1, "127.0.0.1", resolve));
      const call = async (method: string, path: string, token?: string) => {
        const res = await fetch(`http://127.0.0.1:${port + 1}${path}`, {
          method,
          headers: {
            ...(token ? { authorization: `Bearer ${token}` } : {}),
            ...(method === "POST" ? { "content-type": "application/json" } : {}),
          },
          ...(method === "POST" ? { body: JSON.stringify({ timeout_seconds: 5 }) } : {}),
        });
        await res.text();
        return res.status;
      };

      // Unpaired: never reaches the desktop.
      expect(await call("GET", "/api/companion/desktop/health")).toBe(401);
      expect(await call("POST", "/api/companion/desktop/exec", "wrong")).toBe(401);
      expect(calls).toHaveLength(0);

      // Paired-only (even with cloud desktop and browser grants): desktop surface denied.
      current = {
        id: "d1", cloudDesktopAccess: true, browserControlAccess: true, desktopAccess: false, desktopExecAccess: false,
        capabilitiesVersion: 2,
      };
      expect(await call("GET", "/api/companion/desktop/health", "tok")).toBe(403);
      expect(await call("POST", "/api/companion/desktop/input", "tok")).toBe(403);
      expect(await call("POST", "/api/companion/desktop/exec", "tok")).toBe(403);
      expect(calls).toHaveLength(0);

      // Desktop granted, shell execution still off: view/input work, /exec is refused.
      current = {
        id: "d1", cloudDesktopAccess: false, browserControlAccess: false, desktopAccess: true, desktopExecAccess: false,
        capabilitiesVersion: 2,
      };
      expect(await call("GET", "/api/companion/desktop/info", "tok")).toBe(200);
      expect(await call("POST", "/api/companion/desktop/input", "tok")).toBe(200);
      expect(calls.map((entry) => entry.url)).toEqual(["/info", "/input"]);
      expect(calls.every((entry) => entry.token === "fixture")).toBe(true);
      expect(await call("POST", "/api/companion/desktop/exec", "tok")).toBe(403);
      expect(calls).toHaveLength(2);

      // Shell execution is separate and also needs a desktop or assistant base grant.
      current = {
        id: "d1", cloudDesktopAccess: false, browserControlAccess: false, desktopAccess: false, desktopExecAccess: true,
        capabilitiesVersion: 2,
      };
      expect(await call("GET", "/api/companion/desktop/health", "tok")).toBe(403);
      expect(await call("POST", "/api/companion/desktop/exec", "tok")).toBe(403);
      expect(calls).toHaveLength(2);
      current = {
        id: "d1", cloudDesktopAccess: true, browserControlAccess: false, desktopAccess: false, desktopExecAccess: true,
        capabilitiesVersion: 2,
      };
      expect(await call("GET", "/api/companion/desktop/health", "tok")).toBe(403);
      expect(await call("POST", "/api/companion/desktop/exec", "tok")).toBe(200);
      expect(calls.map((entry) => entry.url)).toEqual(["/info", "/input", "/exec"]);

      // With both grants, an open stream works and a revocation closes it.
      current = {
        id: "d1", cloudDesktopAccess: false, browserControlAccess: false, desktopAccess: true, desktopExecAccess: true,
        capabilitiesVersion: 2,
      };
      const stream = await fetch(`http://127.0.0.1:${port + 1}/api/companion/desktop/stream`, {
        headers: { authorization: "Bearer tok" },
      });
      expect(stream.status).toBe(200);
      const reader = stream.body!.getReader();
      const first = await reader.read();
      expect(new TextDecoder().decode(first.value)).toContain("frame-1");
      expect(calls).toHaveLength(4);
      current = {
        id: "d1", cloudDesktopAccess: false, browserControlAccess: false, desktopAccess: false, desktopExecAccess: false,
        capabilitiesVersion: 2,
      };
      handler.disconnectDevice("d1");
      const closed = await Promise.race([
        reader.read().then(() => "closed", () => "closed"),
        new Promise<string>((resolve) => setTimeout(() => resolve("timeout"), 2_000)),
      ]);
      expect(closed).toBe("closed");
      // Disconnecting a device releases any held mouse or keys immediately.
      await new Promise((resolve) => setTimeout(resolve, 100));
      expect(calls).toHaveLength(5);
      expect(calls[4]).toMatchObject({ method: "POST", url: "/input", token: "fixture" });
      expect(JSON.stringify(calls[4].body)).toContain('"type":"release"');
      expect(JSON.stringify(calls[4].body)).toContain('"action":"up"');
      expect(await call("GET", "/api/companion/desktop/health", "tok")).toBe(403);
      expect(await call("POST", "/api/companion/desktop/exec", "tok")).toBe(403);
      expect(calls).toHaveLength(5);

      // Removing the device invalidates even an old credential.
      current = null;
      expect(await call("GET", "/api/companion/desktop/health", "tok")).toBe(401);
      expect(await call("POST", "/api/companion/desktop/exec", "tok")).toBe(401);
      expect(calls).toHaveLength(5);
    } finally {
      for (const server of [proxy, desktop]) await new Promise<void>((resolve) => server.close(() => resolve()));
    }
  });
});
