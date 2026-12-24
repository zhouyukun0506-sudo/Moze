import { mkdtempSync, readFileSync, rmSync, statSync, unlinkSync } from "node:fs";
import { tmpdir } from "node:os";
import { join } from "node:path";
import { afterEach, describe, expect, it } from "vitest";

import { createControlServer } from "../src/control.ts";
import { DeviceRegistry } from "../src/devices.ts";
import { acknowledgeCompanionTlsChange, companionTlsIdentityChanged, ensureCompanionTls } from "../src/tls.ts";

const dirs: string[] = [];
const tempDir = () => {
  const dir = mkdtempSync(join(tmpdir(), "omb-companion-tls-"));
  dirs.push(dir);
  return dir;
};
afterEach(() => {
  for (const dir of dirs.splice(0)) rmSync(dir, { recursive: true, force: true });
});

describe("companion TLS identity", () => {
  it("creates an owner-only certificate and reports the same identity on reuse", () => {
    const dir = tempDir();
    const first = ensureCompanionTls(dir);
    expect(first.fingerprint).toMatch(/^[0-9a-f]{64}$/);
    expect(first.changed).toBe(false);
    expect(statSync(join(dir, "tls-key.pem")).mode & 0o077).toBe(0);
    expect(statSync(join(dir, "tls-cert.pem")).mode & 0o077).toBe(0);

    const again = ensureCompanionTls(dir);
    expect(again.fingerprint).toBe(first.fingerprint);
    expect(again.changed).toBe(false);
    expect(companionTlsIdentityChanged(dir)).toBe(false);
  });

  it("marks a regenerated certificate as changed until the owner acknowledges and re-pairs", () => {
    const dir = tempDir();
    const first = ensureCompanionTls(dir);
    unlinkSync(join(dir, "tls-key.pem"));
    unlinkSync(join(dir, "tls-cert.pem"));
    const rotated = ensureCompanionTls(dir);
    expect(rotated.fingerprint).not.toBe(first.fingerprint);
    expect(rotated.changed).toBe(true);
    expect(rotated.previousFingerprint).toBe(first.fingerprint);
    expect(companionTlsIdentityChanged(dir)).toBe(true);
    // The marker persists across restarts until acknowledged.
    expect(ensureCompanionTls(dir).changed).toBe(true);

    expect(acknowledgeCompanionTlsChange(dir)).toBe(true);
    expect(companionTlsIdentityChanged(dir)).toBe(false);
    const after = ensureCompanionTls(dir);
    expect(after.fingerprint).toBe(rotated.fingerprint);
    expect(after.changed).toBe(false);
    expect(after.previousFingerprint).toBeUndefined();
    expect(readFileSync(join(dir, "tls-identity.json"), "utf8")).toContain(rotated.fingerprint);
  });
});

describe("companion control protocol and identity reporting", () => {
  it("reports https and the fingerprint only for an active TLS listener", async () => {
    const fp = "a".repeat(64);
    let required = true;
    let fingerprint: string | null = fp;
    let error: string | null = null;
    let listening = true;
    let changed = true;
    const token = "d".repeat(43);
    const server = createControlServer({
      devices: new DeviceRegistry(),
      controlToken: () => token,
      companionPort: 8810,
      discovery: () => ({ advertising: false, name: "Test" }),
      tlsFingerprint: () => fingerprint,
      tlsRequired: () => required,
      tlsError: () => error,
      tlsIdentityChanged: () => changed,
      acknowledgeTlsIdentity: () => { changed = false; return true; },
      directListening: () => listening,
    });
    await new Promise<void>((resolve) => server.listen(0, "127.0.0.1", resolve));
    try {
      const port = (server.address() as { port: number }).port;
      const call = async (method: string, path: string) => {
        const res = await fetch(`http://127.0.0.1:${port}${path}`, {
          method, headers: { "x-openmausbot-control-token": token },
        });
        return { status: res.status, body: await res.json() as Record<string, any> };
      };
      const active = await call("GET", "/state");
      expect(active.status).toBe(200);
      expect(active.body.protocol).toBe("https");
      expect(active.body.tls).toBe(true);
      expect(active.body.tlsRequired).toBe(true);
      expect(active.body.tlsFingerprint).toBe(fp);
      expect(active.body.tlsIdentityChanged).toBe(true);
      expect(active.body.listening).toBe(true);
      expect(active.body.endpoints.every((entry: { url: string }) => entry.url.startsWith("https://"))).toBe(true);
      expect(active.body.hosts.length).toBeGreaterThan(0);
      const acked = await call("POST", "/tls/reverify");
      expect(acked.status).toBe(200);
      expect(acked.body.tlsIdentityChanged).toBeUndefined();
      expect(changed).toBe(false);

      fingerprint = null;
      error = "certificate init failed";
      listening = false;
      const disabled = await call("GET", "/state");
      expect(disabled.body.protocol).toBe("disabled");
      expect(disabled.body.listening).toBe(false);
      expect(disabled.body.tls).toBe(false);
      expect(disabled.body.tlsError).toBe("certificate init failed");
      expect(disabled.body.endpoints).toEqual([]);
      expect(disabled.body.hosts).toEqual([]);
      expect((await call("POST", "/pairing")).status).toBe(503);
    } finally {
      await new Promise<void>((resolve) => server.close(() => resolve()));
    }
  });
});
