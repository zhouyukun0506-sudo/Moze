import { createCipheriv, createDecipheriv, createHash, randomBytes } from "node:crypto";

export type SyncEntityKind = "thread" | "memory" | "todo" | "skill_burger" | "folder";
export type SyncAction = "upsert" | "delete";

export interface SyncOperation {
  opId: string;
  deviceId: string;
  lamportClock: number;
  entityKind: SyncEntityKind;
  entityId: string;
  action: SyncAction;
  payload: unknown;
  updatedAtMs: number;
}

export interface EncryptedOpEnvelope {
  version: 1;
  opId: string;
  deviceId: string;
  iv: string;
  ciphertext: string;
  authTag: string;
}

export interface MaterializedEntity {
  entityKind: SyncEntityKind;
  entityId: string;
  payload: unknown;
  updatedAtMs: number;
  lamportClock: number;
  deviceId: string;
  opId: string;
}

export interface MaterializedTombstone {
  entityKind: SyncEntityKind;
  entityId: string;
  deletedAtMs: number;
  lamportClock: number;
  deviceId: string;
  opId: string;
}

export interface MaterializedSyncState {
  entities: Record<string, MaterializedEntity>;
  tombstones: Record<string, MaterializedTombstone>;
}

const IV_BYTES = 12;
const TAG_BYTES = 16;

function resolveKey(keyHex: string): Buffer {
  if (keyHex.length === 0) throw new Error("E2EE sync key must not be empty.");
  if (/^[0-9a-fA-F]{64}$/u.test(keyHex)) return Buffer.from(keyHex, "hex");
  return createHash("sha256").update(keyHex, "utf8").digest();
}

function aadFor(opId: string, deviceId: string): Buffer {
  return Buffer.from(`${opId}|${deviceId}`, "utf8");
}

export function encryptOpEnvelope(op: SyncOperation, keyHex: string): EncryptedOpEnvelope {
  const iv = randomBytes(IV_BYTES);
  const cipher = createCipheriv("aes-256-gcm", resolveKey(keyHex), iv);
  cipher.setAAD(aadFor(op.opId, op.deviceId));
  const ciphertext = Buffer.concat([cipher.update(JSON.stringify(op), "utf8"), cipher.final()]);
  return {
    version: 1,
    opId: op.opId,
    deviceId: op.deviceId,
    iv: iv.toString("base64"),
    ciphertext: ciphertext.toString("base64"),
    authTag: cipher.getAuthTag().toString("base64"),
  };
}

export function decryptOpEnvelope(envelope: EncryptedOpEnvelope, keyHex: string): SyncOperation {
  if (!envelope || envelope.version !== 1 || typeof envelope.opId !== "string" || typeof envelope.deviceId !== "string") {
    throw new Error("Invalid E2EE op envelope.");
  }
  const iv = Buffer.from(envelope.iv, "base64");
  const authTag = Buffer.from(envelope.authTag, "base64");
  if (iv.length !== IV_BYTES || authTag.length !== TAG_BYTES) {
    throw new Error("Invalid E2EE op envelope framing.");
  }
  const decipher = createDecipheriv("aes-256-gcm", resolveKey(keyHex), iv);
  decipher.setAAD(aadFor(envelope.opId, envelope.deviceId));
  decipher.setAuthTag(authTag);
  let plain: Buffer;
  try {
    plain = Buffer.concat([decipher.update(Buffer.from(envelope.ciphertext, "base64")), decipher.final()]);
  } catch {
    throw new Error("E2EE op envelope authentication failed.");
  }
  const op = JSON.parse(plain.toString("utf8")) as SyncOperation;
  if (!op || op.opId !== envelope.opId || op.deviceId !== envelope.deviceId || !Number.isFinite(op.lamportClock)) {
    throw new Error("E2EE op envelope identity mismatch.");
  }
  return op;
}

export function compareOps(a: SyncOperation, b: SyncOperation): number {
  if (a.lamportClock !== b.lamportClock) return a.lamportClock - b.lamportClock;
  if (a.deviceId !== b.deviceId) return a.deviceId < b.deviceId ? -1 : 1;
  if (a.opId !== b.opId) return a.opId < b.opId ? -1 : 1;
  return 0;
}

function entityKey(op: Pick<SyncOperation, "entityKind" | "entityId">): string {
  return `${op.entityKind}:${op.entityId}`;
}

export function mergeOpLogs(localOps: readonly SyncOperation[], remoteOps: readonly SyncOperation[]): SyncOperation[] {
  const byId = new Map<string, SyncOperation>();
  for (const op of [...localOps, ...remoteOps]) {
    if (!byId.has(op.opId)) byId.set(op.opId, op);
  }
  return [...byId.values()].sort(compareOps);
}

export function materializeSyncState(ops: readonly SyncOperation[]): MaterializedSyncState {
  const winners = new Map<string, SyncOperation>();
  for (const op of ops) {
    const key = entityKey(op);
    const current = winners.get(key);
    if (!current || compareOps(op, current) > 0) winners.set(key, op);
  }
  const entities: Record<string, MaterializedEntity> = {};
  const tombstones: Record<string, MaterializedTombstone> = {};
  for (const key of [...winners.keys()].sort()) {
    const op = winners.get(key)!;
    if (op.action === "delete") {
      tombstones[key] = {
        entityKind: op.entityKind,
        entityId: op.entityId,
        deletedAtMs: op.updatedAtMs,
        lamportClock: op.lamportClock,
        deviceId: op.deviceId,
        opId: op.opId,
      };
    } else {
      entities[key] = {
        entityKind: op.entityKind,
        entityId: op.entityId,
        payload: op.payload,
        updatedAtMs: op.updatedAtMs,
        lamportClock: op.lamportClock,
        deviceId: op.deviceId,
        opId: op.opId,
      };
    }
  }
  return { entities, tombstones };
}

export function compactSnapshot(ops: readonly SyncOperation[]): SyncOperation[] {
  const winners = new Map<string, SyncOperation>();
  for (const op of ops) {
    const key = entityKey(op);
    const current = winners.get(key);
    if (!current || compareOps(op, current) > 0) winners.set(key, op);
  }
  return [...winners.values()].sort(compareOps);
}
