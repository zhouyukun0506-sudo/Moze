import { createHash, randomBytes } from "node:crypto";
import { existsSync, mkdtempSync, readFileSync, rmSync, writeFileSync } from "node:fs";
import { tmpdir } from "node:os";
import { join } from "node:path";
import { afterEach, describe, expect, it } from "vitest";

import {
  compactSnapshot,
  decryptOpEnvelope,
  encryptOpEnvelope,
  materializeSyncState,
  mergeOpLogs,
  type SyncOperation,
} from "./e2ee-oplog-sync.ts";
import {
  defaultEngineCatalog,
  installStagedArtifact,
  installedInventory,
  removeEngine,
  verifyStagedArtifact,
  type EngineCatalogEntry,
} from "./engine-catalog-store.ts";

const tempDirs: string[] = [];

function makeTempDir(): string {
  const dir = mkdtempSync(join(tmpdir(), "moze-sync-test-"));
  tempDirs.push(dir);
  return dir;
}

afterEach(() => {
  while (tempDirs.length > 0) {
    rmSync(tempDirs.pop()!, { recursive: true, force: true });
  }
});

function op(partial: Partial<SyncOperation> & Pick<SyncOperation, "opId" | "deviceId" | "lamportClock" | "entityKind" | "entityId" | "action">): SyncOperation {
  return {
    payload: { value: partial.opId },
    updatedAtMs: 1_700_000_000_000 + partial.lamportClock,
    ...partial,
  };
}

describe("E2EE op-log envelope encryption", () => {
  const keyHex = randomBytes(32).toString("hex");

  it("round-trips an operation with AES-256-GCM and random IVs", () => {
    const original = op({
      opId: "op-1",
      deviceId: "device-A",
      lamportClock: 5,
      entityKind: "thread",
      entityId: "thread-1",
      action: "upsert",
      payload: { title: "私密对话", pinned: true, nested: { tags: ["a", "b"] } },
    });
    const env1 = encryptOpEnvelope(original, keyHex);
    const env2 = encryptOpEnvelope(original, keyHex);
    expect(env1.iv).not.toBe(env2.iv);
    expect(env1.ciphertext).not.toContain("私密对话");
    expect(decryptOpEnvelope(env1, keyHex)).toEqual(original);
    expect(decryptOpEnvelope(env2, keyHex)).toEqual(original);
  });

  it("fails closed on ciphertext, auth tag, AAD metadata tampering, and wrong keys", () => {
    const original = op({
      opId: "op-tamper",
      deviceId: "device-A",
      lamportClock: 2,
      entityKind: "memory",
      entityId: "mem-1",
      action: "upsert",
      payload: { text: "secret" },
    });
    const envelope = encryptOpEnvelope(original, keyHex);

    const wrongKey = randomBytes(32).toString("hex");
    expect(() => decryptOpEnvelope(envelope, wrongKey)).toThrow();

    const flippedCipher = Buffer.from(envelope.ciphertext, "base64");
    flippedCipher[0] = (flippedCipher[0] ?? 0) ^ 0xff;
    expect(() => decryptOpEnvelope({ ...envelope, ciphertext: flippedCipher.toString("base64") }, keyHex)).toThrow();

    const flippedTag = Buffer.from(envelope.authTag, "base64");
    flippedTag[0] = (flippedTag[0] ?? 0) ^ 0x01;
    expect(() => decryptOpEnvelope({ ...envelope, authTag: flippedTag.toString("base64") }, keyHex)).toThrow();

    expect(() => decryptOpEnvelope({ ...envelope, opId: "op-forged" }, keyHex)).toThrow();
    expect(() => decryptOpEnvelope({ ...envelope, deviceId: "device-evil" }, keyHex)).toThrow();
  });
});

describe("CRDT multi-device op-log convergence", () => {
  it("converges to bit-identical materialized state for out-of-order merges on devices A and B", () => {
    const opsA: SyncOperation[] = [
      op({ opId: "a1", deviceId: "A", lamportClock: 1, entityKind: "todo", entityId: "todo-1", action: "upsert", payload: { title: "draft", done: false } }),
      op({ opId: "a3", deviceId: "A", lamportClock: 4, entityKind: "todo", entityId: "todo-1", action: "upsert", payload: { title: "from A", done: true } }),
      op({ opId: "a5", deviceId: "A", lamportClock: 6, entityKind: "thread", entityId: "thread-x", action: "upsert", payload: { title: "A thread" } }),
      op({ opId: "a8", deviceId: "A", lamportClock: 9, entityKind: "folder", entityId: "folder-1", action: "upsert", payload: { name: "Inbox" } }),
    ];
    const opsB: SyncOperation[] = [
      op({ opId: "b1", deviceId: "B", lamportClock: 2, entityKind: "todo", entityId: "todo-1", action: "upsert", payload: { title: "from B early", done: false } }),
      op({ opId: "b4", deviceId: "B", lamportClock: 4, entityKind: "todo", entityId: "todo-1", action: "delete", payload: null }),
      op({ opId: "b6", deviceId: "B", lamportClock: 6, entityKind: "skill_burger", entityId: "burger-1", action: "upsert", payload: { layers: ["bun", "patty"] } }),
      op({ opId: "b7", deviceId: "A", lamportClock: 5, entityKind: "memory", entityId: "mem-9", action: "upsert", payload: { fact: "clock tie broken by deviceId then opId" } }),
    ];

    const mergedOnA = mergeOpLogs(opsA, opsB);
    const mergedOnB = mergeOpLogs(opsB, opsA);
    expect(JSON.stringify(mergedOnA)).toBe(JSON.stringify(mergedOnB));

    const shuffled = [...opsB.slice(2), ...opsA.slice(1), ...opsB.slice(0, 2), ...opsA.slice(3), opsA[0]!];
    const stateA = materializeSyncState(mergeOpLogs(opsA, opsB));
    const stateB = materializeSyncState(mergeOpLogs(mergeOpLogs(opsB, opsA), shuffled));
    expect(JSON.stringify(stateA)).toBe(JSON.stringify(stateB));

    const compactedA = compactSnapshot(mergeOpLogs(opsA, opsB));
    expect(compactedA.length).toBe(5);
    expect(compactedA.some((entry) => entry.entityId === "todo-1" && entry.action === "delete")).toBe(true);
    const stateAfterCompactA = materializeSyncState(mergeOpLogs(compactedA, []));
    const stateAfterCompactB = materializeSyncState(mergeOpLogs(opsB, compactSnapshot(opsA)));
    expect(stateAfterCompactA).toEqual(stateB);
    expect(stateAfterCompactB).toEqual(stateA);
  });
});

describe("On-demand engine catalog store", () => {
  function entryFor(payload: Buffer): EngineCatalogEntry {
    return {
      id: "codex-cli",
      version: "0.177.3",
      platform: "darwin",
      arch: "arm64",
      sizeBytes: payload.byteLength,
      sha256: createHash("sha256").update(payload).digest("hex"),
      url: "https://example.invalid/codex-cli",
      optional: true,
    };
  }

  it("verifies valid SHA-256 artifacts, rejects tampered/corrupt payloads, and manages disk footprint", async () => {
    const catalogRoot = makeTempDir();
    const stagingDir = makeTempDir();
    const goodBytes = randomBytes(256 * 1024);
    const stagedPath = join(stagingDir, "codex-cli.bin");
    writeFileSync(stagedPath, goodBytes);

    const entry = entryFor(goodBytes);
    const verification = await verifyStagedArtifact(stagedPath, entry.sha256, entry.sizeBytes);
    expect(verification.sha256).toBe(entry.sha256);
    expect(verification.sizeBytes).toBe(entry.sizeBytes);

    await expect(verifyStagedArtifact(stagedPath, entry.sha256, entry.sizeBytes + 1)).rejects.toThrow();

    const tamperedPath = join(stagingDir, "tampered.bin");
    const tampered = Buffer.from(goodBytes);
    tampered[10] = (tampered[10] ?? 0) ^ 0x80;
    writeFileSync(tamperedPath, tampered);
    await expect(verifyStagedArtifact(tamperedPath, entry.sha256, entry.sizeBytes)).rejects.toThrow();
    await expect(installStagedArtifact(catalogRoot, entry, tamperedPath)).rejects.toThrow();
    expect(installedInventory(catalogRoot)).toEqual([]);

    await installStagedArtifact(catalogRoot, entry, stagedPath);
    const inventory = installedInventory(catalogRoot);
    expect(inventory).toHaveLength(1);
    expect(inventory[0]).toMatchObject({ id: "codex-cli", version: "0.177.3", sha256: entry.sha256, optional: true });
    expect(readFileSync(inventory[0]!.artifactPath).equals(goodBytes)).toBe(true);

    expect(removeEngine(catalogRoot, "codex-cli")).toBe(true);
    expect(installedInventory(catalogRoot)).toEqual([]);
    expect(existsSync(join(catalogRoot, "codex-cli"))).toBe(false);
    expect(removeEngine(catalogRoot, "codex-cli")).toBe(false);
  });

  it("exposes optional catalog seed entries for core engines", () => {
    const catalog = defaultEngineCatalog("darwin", "arm64");
    const ids = catalog.map((entry) => entry.id);
    for (const expected of ["codex-cli", "opencode-cli", "dsh-browser", "llama-server-arm64", "qwen-3.5-4b-q4"]) {
      expect(ids).toContain(expected);
    }
    expect(catalog.every((entry) => entry.optional === true)).toBe(true);
  });
});
