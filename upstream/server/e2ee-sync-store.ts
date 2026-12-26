// Persistent SQLite-backed E2EE oplog sync store.
// Only encrypted AES-256-GCM envelopes are written to disk; plaintext payloads never hit SQLite.
// Incognito/excluded entities are blocked from capture, rejected on push, and purged on revocation.
import { randomUUID } from "node:crypto";
import { mkdirSync } from "node:fs";
import { dirname } from "node:path";
import { DatabaseSync } from "node:sqlite";

import {
  decryptOpEnvelope,
  encryptOpEnvelope,
  materializeSyncState,
  type EncryptedOpEnvelope,
  type MaterializedSyncState,
  type SyncAction,
  type SyncEntityKind,
  type SyncOperation,
} from "./e2ee-oplog-sync.ts";

export interface E2eeSyncStoreOptions {
  path: string;
  deviceId?: string;
  syncKeyHex?: string;
  isEntityExcluded?: (entityKind: SyncEntityKind, entityId: string) => boolean;
}

export interface RecordLocalChangeInput {
  entityKind: SyncEntityKind;
  entityId: string;
  action: SyncAction;
  payload?: unknown;
  isIncognito?: boolean;
  keyHex?: string;
  updatedAtMs?: number;
}

export interface PushEnvelopesResult {
  imported: number;
  duplicates: number;
  rejected: number;
  excluded: number;
  lamportClock: number;
  state: MaterializedSyncState;
}

export class E2eeSyncStore {
  readonly db: DatabaseSync;
  readonly path: string;
  private readonly defaultKeyHex?: string;
  private readonly isEntityExcluded?: (entityKind: SyncEntityKind, entityId: string) => boolean;
  private closed = false;

  constructor(options: E2eeSyncStoreOptions) {
    this.path = options.path;
    this.defaultKeyHex = options.syncKeyHex?.trim() || undefined;
    this.isEntityExcluded = options.isEntityExcluded;
    if (this.path !== ":memory:") {
      mkdirSync(dirname(this.path), { recursive: true });
    }
    this.db = new DatabaseSync(this.path);
    this.db.exec(`
      CREATE TABLE IF NOT EXISTS sync_meta (
        key TEXT PRIMARY KEY,
        value TEXT NOT NULL
      );
      CREATE TABLE IF NOT EXISTS sync_envelopes (
        op_id TEXT PRIMARY KEY,
        device_id TEXT NOT NULL,
        lamport_clock INTEGER NOT NULL,
        entity_kind TEXT NOT NULL,
        entity_id TEXT NOT NULL,
        envelope_json TEXT NOT NULL,
        created_at_ms INTEGER NOT NULL
      );
      CREATE INDEX IF NOT EXISTS idx_sync_envelopes_clock ON sync_envelopes(lamport_clock);
      CREATE INDEX IF NOT EXISTS idx_sync_envelopes_entity ON sync_envelopes(entity_kind, entity_id);
    `);
    const existingDevice = this.getMeta("device_id");
    if (!existingDevice) {
      this.setMeta("device_id", options.deviceId?.trim() || `dev_${randomUUID().replaceAll("-", "").slice(0, 16)}`);
    } else if (options.deviceId?.trim() && existingDevice !== options.deviceId.trim()) {
      this.setMeta("device_id", options.deviceId.trim());
    }
    if (this.getMeta("lamport_clock") === null) {
      this.setMeta("lamport_clock", "0");
    }
  }

  private assertOpen(): void {
    if (this.closed) throw new Error("E2eeSyncStore is closed");
  }

  private resolveKey(overrideKeyHex?: string): string {
    const key = overrideKeyHex?.trim() || this.defaultKeyHex;
    if (!key) throw new Error("E2EE sync keyHex is required");
    return key;
  }

  private getMeta(key: string): string | null {
    const row = this.db.prepare("SELECT value FROM sync_meta WHERE key = ?").get(key) as { value: string } | undefined;
    return row ? row.value : null;
  }

  private setMeta(key: string, value: string): void {
    this.db.prepare(
      "INSERT INTO sync_meta (key, value) VALUES (?, ?) ON CONFLICT(key) DO UPDATE SET value = excluded.value",
    ).run(key, value);
  }

  deviceId(): string {
    this.assertOpen();
    return this.getMeta("device_id") ?? "dev_unknown";
  }

  lamportClock(): number {
    this.assertOpen();
    const raw = Number(this.getMeta("lamport_clock") ?? "0");
    return Number.isFinite(raw) ? raw : 0;
  }

  envelopeCount(): number {
    this.assertOpen();
    const row = this.db.prepare("SELECT COUNT(*) AS count FROM sync_envelopes").get() as { count: number };
    return Number(row.count);
  }

  recordLocalChange(input: RecordLocalChangeInput): { envelope: EncryptedOpEnvelope; lamportClock: number } | null {
    this.assertOpen();
    if (input.isIncognito === true || this.isEntityExcluded?.(input.entityKind, input.entityId)) {
      return null;
    }
    const keyHex = this.resolveKey(input.keyHex);
    const nextClock = this.lamportClock() + 1;
    const deviceId = this.deviceId();
    const op: SyncOperation = {
      opId: `${deviceId}:${nextClock}:${randomUUID().slice(0, 8)}`,
      deviceId,
      lamportClock: nextClock,
      entityKind: input.entityKind,
      entityId: input.entityId,
      action: input.action,
      payload: input.action === "delete" ? null : (input.payload ?? {}),
      updatedAtMs: input.updatedAtMs ?? Date.now(),
    };
    const envelope = encryptOpEnvelope(op, keyHex);
    this.db.exec("BEGIN IMMEDIATE");
    try {
      this.db.prepare(
        `INSERT INTO sync_envelopes
          (op_id, device_id, lamport_clock, entity_kind, entity_id, envelope_json, created_at_ms)
         VALUES (?, ?, ?, ?, ?, ?, ?)`,
      ).run(op.opId, op.deviceId, op.lamportClock, op.entityKind, op.entityId, JSON.stringify(envelope), op.updatedAtMs);
      this.setMeta("lamport_clock", String(nextClock));
      this.db.exec("COMMIT");
    } catch (error) {
      try {
        this.db.exec("ROLLBACK");
      } catch {
        // no active transaction
      }
      throw error;
    }
    return { envelope, lamportClock: nextClock };
  }

  pullEnvelopes(sinceClock = 0, limit = 500): { envelopes: EncryptedOpEnvelope[]; maxClock: number } {
    this.assertOpen();
    const safeLimit = Math.min(Math.max(Math.floor(limit), 1), 2_000);
    const rows = this.db.prepare(
      `SELECT lamport_clock AS clock, envelope_json AS envelopeJson
       FROM sync_envelopes
       WHERE lamport_clock > ?
       ORDER BY lamport_clock ASC, op_id ASC
       LIMIT ?`,
    ).all(sinceClock, safeLimit) as Array<{ clock: number; envelopeJson: string }>;
    const envelopes: EncryptedOpEnvelope[] = [];
    let maxClock = sinceClock;
    for (const row of rows) {
      envelopes.push(JSON.parse(row.envelopeJson) as EncryptedOpEnvelope);
      if (row.clock > maxClock) maxClock = row.clock;
    }
    return { envelopes, maxClock };
  }

  pushEnvelopes(envelopes: readonly EncryptedOpEnvelope[], keyHex?: string): PushEnvelopesResult {
    this.assertOpen();
    const resolvedKey = this.resolveKey(keyHex);
    let imported = 0;
    let duplicates = 0;
    let rejected = 0;
    let excluded = 0;
    let maxClock = this.lamportClock();

    const insert = this.db.prepare(
      `INSERT OR IGNORE INTO sync_envelopes
        (op_id, device_id, lamport_clock, entity_kind, entity_id, envelope_json, created_at_ms)
       VALUES (?, ?, ?, ?, ?, ?, ?)`,
    );
    this.db.exec("BEGIN IMMEDIATE");
    try {
      for (const envelope of envelopes) {
        let op: SyncOperation;
        try {
          op = decryptOpEnvelope(envelope, resolvedKey);
        } catch {
          rejected += 1;
          continue;
        }
        if (this.isEntityExcluded?.(op.entityKind, op.entityId)) {
          excluded += 1;
          continue;
        }
        const res = insert.run(
          op.opId,
          op.deviceId,
          op.lamportClock,
          op.entityKind,
          op.entityId,
          JSON.stringify(envelope),
          op.updatedAtMs,
        );
        if (Number(res.changes) > 0) imported += 1;
        else duplicates += 1;
        if (op.lamportClock > maxClock) maxClock = op.lamportClock;
      }
      this.setMeta("lamport_clock", String(maxClock));
      this.db.exec("COMMIT");
    } catch (error) {
      try {
        this.db.exec("ROLLBACK");
      } catch {
        // no active transaction
      }
      throw error;
    }
    return {
      imported,
      duplicates,
      rejected,
      excluded,
      lamportClock: maxClock,
      state: this.materializedState(resolvedKey),
    };
  }

  materializedState(keyHex?: string): MaterializedSyncState {
    this.assertOpen();
    const resolvedKey = this.resolveKey(keyHex);
    const rows = this.db.prepare(
      "SELECT envelope_json AS envelopeJson FROM sync_envelopes ORDER BY lamport_clock ASC, op_id ASC",
    ).all() as Array<{ envelopeJson: string }>;
    const ops: SyncOperation[] = [];
    for (const row of rows) {
      const envelope = JSON.parse(row.envelopeJson) as EncryptedOpEnvelope;
      const op = decryptOpEnvelope(envelope, resolvedKey);
      if (this.isEntityExcluded?.(op.entityKind, op.entityId)) continue;
      ops.push(op);
    }
    return materializeSyncState(ops);
  }

  purgeEntity(entityKind: SyncEntityKind, entityId: string): number {
    this.assertOpen();
    const res = this.db.prepare("DELETE FROM sync_envelopes WHERE entity_kind = ? AND entity_id = ?").run(entityKind, entityId);
    return Number(res.changes);
  }

  close(): void {
    if (!this.closed) {
      this.db.close();
      this.closed = true;
    }
  }
}
