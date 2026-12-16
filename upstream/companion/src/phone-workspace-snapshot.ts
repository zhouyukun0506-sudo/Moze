// Explicit, short-lived phone metadata. This is never a reverse RPC transport.
type RecordValue = Record<string, unknown>;
const object = (x: unknown): x is RecordValue =>
  x !== null && typeof x === "object" && !Array.isArray(x);
export const workspaceId = (value: unknown): value is string =>
  typeof value === "string" && /^[A-Za-z0-9_-]{1,128}$/.test(value);
const uuid = (value: unknown): value is string =>
  typeof value === "string" && /^[a-f0-9]{8}(?:-[a-f0-9]{4}){3}-[a-f0-9]{12}$/i.test(value);
const exact = (value: RecordValue, keys: string[]) =>
  Object.keys(value).every((key) => keys.includes(key));

export function parsePhoneSnapshot(subject: string, raw: unknown) {
  if (!workspaceId(subject) || !object(raw) || raw.v !== 1 ||
      !exact(raw, ["v","deviceId","snapshotId","rows"]) || raw.deviceId !== subject ||
      !uuid(raw.snapshotId) || !Array.isArray(raw.rows) || raw.rows.length > 100) return null;
  const keys = new Set<string>();
  const rows = [];
  for (const row of raw.rows) {
    if (!object(row) || !exact(row, ["kind","id","title","botId","busy","unread","updatedAt"]) ||
        (row.kind !== "bot" && row.kind !== "thread") || !workspaceId(row.id) ||
        typeof row.title !== "string" || row.title.length < 1 || row.title.length > 200 ||
        /[\u0000-\u001f\u007f]/.test(row.title) ||
        (row.botId != null && !workspaceId(row.botId)) || typeof row.busy !== "boolean" ||
        typeof row.unread !== "boolean" ||
        (row.updatedAt != null && (!Number.isSafeInteger(row.updatedAt) || Number(row.updatedAt) < 0 || Number(row.updatedAt) > 8640000000000000))) return null;
    const key = row.kind + ":" + row.id;
    if (keys.has(key)) return null;
    keys.add(key);
    rows.push({kind: row.kind, id: row.id, title: row.title, botId: row.botId ?? null,
      busy: row.busy, unread: row.unread, updatedAt: row.updatedAt ?? null});
  }
  return {v: 1, deviceId: subject, snapshotId: raw.snapshotId, rows};
}

export function createPhoneSnapshotStore(now = Date.now) {
  const byDevice = new Map<string, {snapshot: NonNullable<ReturnType<typeof parsePhoneSnapshot>>; until: number}>();
  const seen = new Map<string, Map<string, number>>();
  const timers = new Map<string, ReturnType<typeof setTimeout>>();
  const erase = (id: string) => {
    const timer = timers.get(id);
    if (timer) clearTimeout(timer);
    timers.delete(id);
    byDevice.delete(id);
  };
  const trim = (time: number) => {
    for (const [id, item] of byDevice) if (item.until <= time) erase(id);
    for (const [id, snapshotIds] of seen) {
      for (const [snapshotId, until] of snapshotIds) if (until <= time) snapshotIds.delete(snapshotId);
      if (snapshotIds.size === 0) seen.delete(id);
    }
  };
  return {
    put(subject: string, body: unknown, delegatedMs?:number) {
      if (delegatedMs !== undefined &&
          (!Number.isSafeInteger(delegatedMs) || delegatedMs < 1 || delegatedMs > 15000)) return null;
      const snapshot = parsePhoneSnapshot(subject, body);
      if (!snapshot) return null;
      const time = now();
      trim(time);
      const ids = seen.get(subject) ?? new Map<string, number>();
      if (ids.has(snapshot.snapshotId) || ids.size >= (delegatedMs ? 32 : 16) ||
          (!seen.has(subject) && seen.size >= 16)) return null;
      const ttl = delegatedMs ?? 300000;
      const until = time + ttl;
      ids.set(snapshot.snapshotId, until);
      seen.set(subject, ids);
      erase(subject);
      byDevice.set(subject, {snapshot, until});
      timers.set(subject, setTimeout(() => {
        erase(subject);
        trim(now());
      }, ttl).unref());
      return {v: 1, deviceId: subject, snapshotId: snapshot.snapshotId, accepted: true};
    },
    get(subject: string) {
      const time = now();
      trim(time);
      const item = byDevice.get(subject);
      return item ? {...item.snapshot, remainingMs: item.until - time} : null;
    },
    clear(subject: string) { erase(subject); seen.delete(subject); },
  };
}
