import { spawn, type ChildProcess } from "node:child_process";
import { mkdtempSync, rmSync, writeFileSync } from "node:fs";
import { createServer, type AddressInfo, type Server } from "node:net";
import { tmpdir } from "node:os";
import { dirname, join } from "node:path";
import { fileURLToPath } from "node:url";
import { afterEach, describe, expect, it } from "vitest";

const HERE = dirname(fileURLToPath(import.meta.url));
const ENTRY = join(HERE, "..", "src", "index.ts");
const controlToken = "c".repeat(43);
const dirs: string[] = [];
const children: ChildProcess[] = [];
afterEach(() => {
  for (const child of children.splice(0)) child.kill("SIGKILL");
  for (const dir of dirs.splice(0)) rmSync(dir, { recursive: true, force: true });
});

async function freePorts(count: number): Promise<number[]> {
  const servers: Server[] = [];
  try {
    for (let i = 0; i < count; i++) {
      const server = createServer();
      servers.push(server);
      await new Promise<void>((resolve, reject) => {
        server.once("error", reject);
        server.listen(0, "127.0.0.1", () => resolve());
      });
    }
    return servers.map((server) => (server.address() as AddressInfo).port);
  } finally {
    await Promise.all(servers.map((server) => new Promise<void>((resolve) => server.close(() => resolve()))));
  }
}

describe("companion TLS fail-closed startup", () => {
  it("keeps local control up but binds no plaintext listener when TLS cannot initialize", async () => {
    const home = mkdtempSync(join(tmpdir(), "omb-companion-tls-fail-"));
    dirs.push(home);
    // A file where the data directory should be makes ensureCompanionTls fail deterministically.
    const blockedDir = join(home, "not-a-directory");
    writeFileSync(blockedDir, "occupied");
    const [companionPort, controlPort] = await freePorts(2);
    const child = spawn(process.execPath, [ENTRY], {
      env: {
        PATH: process.env.PATH ?? "",
        HOME: home,
        USERPROFILE: home,
        OMB_COMPANION_DIR: blockedDir,
        OMB_PORT: "9150",
        OMB_COMPANION_PORT: String(companionPort),
        OMB_CONTROL_PORT: String(controlPort),
        OMB_CONTROL_TOKEN: controlToken,
        OMB_COMPANION_BONJOUR: "0",
        OMB_COMPANION_TLS: "1",
      },
      stdio: ["ignore", "pipe", "pipe"],
    });
    children.push(child);
    let stderr = "";
    child.stderr?.on("data", (chunk) => (stderr += String(chunk)));

    let state: Record<string, any> | null = null;
    const deadline = Date.now() + 15_000;
    while (Date.now() < deadline) {
      try {
        const res = await fetch(`http://127.0.0.1:${controlPort}/state`, {
          headers: { "x-openmausbot-control-token": controlToken },
        });
        if (res.ok) {
          state = await res.json() as Record<string, any>;
          break;
        }
      } catch {
      }
      await new Promise((resolve) => setTimeout(resolve, 100));
    }
    expect(state, stderr).not.toBeNull();
    expect(state!.tls).toBe(false);
    expect(state!.tlsRequired).toBe(true);
    expect(state!.protocol).toBe("disabled");
    expect(state!.listening).toBe(false);
    expect(state!.tlsError).toBeTruthy();
    expect(state!.endpoints).toEqual([]);
    expect(state!.hosts).toEqual([]);
    expect(state!.pairing).toBeNull();
    expect(stderr).toContain("TLS required but initialization failed");

    const pairing = await fetch(`http://127.0.0.1:${controlPort}/pairing`, {
      method: "POST",
      headers: { "x-openmausbot-control-token": controlToken },
    });
    expect(pairing.status).toBe(503);

    // No plaintext fallback listener may exist on the companion port.
    const connected = await new Promise<boolean>((resolve) => {
      import("node:net").then(({ connect }) => {
        const socket = connect({ host: "127.0.0.1", port: companionPort });
        socket.once("connect", () => { socket.destroy(); resolve(true); });
        socket.once("error", () => resolve(false));
        socket.setTimeout(1_000, () => { socket.destroy(); resolve(false); });
      });
    });
    expect(connected).toBe(false);
  }, 30_000);
});
