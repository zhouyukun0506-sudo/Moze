import { describe, expect, it, vi } from "vitest";
import { companionState } from "../src/control.ts";
import { DeviceRegistry, PAIRING_TTL_MS, UNCONFIRMED_DEVICE_MS } from "../src/devices.ts";

// Running this spec alone (outside the normal test setup) must not touch
// a developer's on-disk fleet. Persistence is covered in devices.test.ts.
vi.mock("../src/state.ts", async (importOriginal) => ({
  ...await importOriginal<typeof import("../src/state.ts")>(),
  ensureDataDir: () => {},
  writeFileAtomic: () => {},
}));

function read(devices: DeviceRegistry) {
  return companionState({
    devices, companionPort: 8810,
    discovery: () => ({ advertising: false, name: "QA Mac" }),
    hostFirewall: () => null, publicNetworks: () => new Set(),
  });
}

describe("Mac control-plane pairing progress", () => {
  it.each(["code", "token"] as const)("acknowledges the exact %s window only after the phone uses its credential", (kind) => {
    const devices = new DeviceRegistry();
    const window = devices.openPairing();
    const open = read(devices).pairingProgress.openRef;
    expect(open).toMatch(/^[0-9a-f-]{36}$/);
    expect(read(devices).pairingProgress.openRef).toBe(open);
    const result = devices.redeem(window[kind], "PKC110", "fixture-124567890123456");
    if ("error" in result) throw new Error(result.error);
    const row = read(devices).devices.find((entry) => entry.id === result.device.id);
    expect(row).toMatchObject({name: "PKC110", pending: true});
    const waiting = read(devices).pairingProgress;
    expect(waiting).toEqual({openRef: null, receipt: {ref: open, id: result.device.id, confirmed: false}});
    expect(devices.authenticate("not-the-issued-token")).toBeNull();
    expect(read(devices).pairingProgress.receipt?.confirmed).toBe(false);
    expect(devices.authenticate(result.token)?.id).toBe(result.device.id);
    const claimed = read(devices);
    expect(claimed.pairingProgress.receipt).toEqual({ref: open, id: result.device.id, confirmed: true});
    expect(claimed.devices.find((entry) => entry.id === result.device.id)?.pending).toBe(false);
    expect(JSON.stringify(claimed.pairingProgress)).not.toMatch(/omb_|credential|tokenHash/);
    expect(devices.revoke(result.device.id)).toBe(true);
    expect(read(devices).pairingProgress.receipt).toBeNull();
  });

  it("does not conflate renewal, cancellation, expiry, a lost reply or a superseded offer", () => {
    vi.useFakeTimers();
    try {
      const devices = new DeviceRegistry();
      const first = devices.openPairing();
      const ref = read(devices).pairingProgress.openRef;
      devices.renewPairing();
      expect(read(devices).pairingProgress.openRef).not.toBe(ref);
      const lost = devices.redeem(first.token, "lost reply");
      if ("error" in lost) throw new Error(lost.error);
      expect(read(devices).pairingProgress.receipt).toEqual({ref, id: lost.device.id, confirmed: false});
      vi.advanceTimersByTime(UNCONFIRMED_DEVICE_MS + 1);
      expect(read(devices).pairingProgress.receipt).toBeNull();
      expect(devices.authenticate(lost.token)).toBeNull();
      devices.openPairing();
      devices.closePairing();
      expect(read(devices).pairingProgress).toEqual({openRef: null, receipt: null});
      devices.openPairing();
      vi.advanceTimersByTime(PAIRING_TTL_MS + 1);
      expect(read(devices).pairingProgress).toEqual({openRef: null, receipt: null});
    } finally {
      vi.useRealTimers();
    }
  });
});
