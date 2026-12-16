import { mkdtempSync, rmSync } from "node:fs";
import { tmpdir } from "node:os";
import { join } from "node:path";
import { describe, expect, it } from "vitest";
import {
  activeKeyForSection,
  maskApiKey,
  maskedVaultSnapshot,
  readKeyVault,
  reportKeyFailure,
  selectKeyForDispatch,
  writeKeyVault,
} from "./multi-keys.ts";

describe("multi-keys smart pool", () => {
  it("stores, masks, rotates round-robin, and fails over on 429 cooldown", () => {
    const dir = mkdtempSync(join(tmpdir(), "omb-keys-"));
    try {
      writeKeyVault(dir, {
        version: 1,
        providers: {
          openai: {
            activeId: "k1",
            strategy: "round_robin",
            keys: [
              { id: "k1", label: "Personal", key: "sk-personal-12345678", enabled: true, createdAt: "2026-01-01T00:00:00Z", updatedAt: "2026-01-01T00:00:00Z" },
              { id: "k2", label: "Work", key: "sk-work-abcdefgh", enabled: true, createdAt: "2026-01-01T00:00:00Z", updatedAt: "2026-01-01T00:00:00Z" },
            ],
          },
        },
      });
      const vault = readKeyVault(dir);
      expect(activeKeyForSection(vault, "openai")?.id).toBe("k1");
      const snap = maskedVaultSnapshot(vault, (s) => (s === "anthropic" ? "sk-ant-99998888" : undefined));
      expect(snap.openai.keys[1]?.maskedKey).toBe(maskApiKey("sk-work-abcdefgh"));
      expect(JSON.stringify(snap)).not.toContain("sk-work-abcdefgh");
      expect(snap.anthropic.keys[0]?.label).toBe("Default");

      // Round-robin dispatch cycles k1 -> k2
      const first = selectKeyForDispatch(dir, "openai", 1_000);
      const second = selectKeyForDispatch(dir, "openai", 2_000);
      expect(first.profile?.id).toBe("k1");
      expect(second.profile?.id).toBe("k2");
      expect(second.rotated).toBe(true);

      // 429 on k2 puts k2 into cooldown and fails over back to k1
      const failover = reportKeyFailure({
        dataDir: dir,
        section: "openai",
        keyId: "k2",
        kind: "rate_limit",
        error: "HTTP 429",
        cooldownMs: 30_000,
        now: 3_000,
      });
      expect(failover.nextActive?.id).toBe("k1");
      const afterSnap = maskedVaultSnapshot(readKeyVault(dir), undefined, 5_000);
      expect(afterSnap.openai.keys.find((k) => k.id === "k2")?.status).toBe("cooldown");
      expect(afterSnap.openai.keys.find((k) => k.id === "k2")?.cooldownRemainingSec).toBe(28);
    } finally {
      rmSync(dir, { recursive: true, force: true });
    }
  });
});
