// An in-memory mailbox, not a tunnel. A request is inert until the paired
// phone pulls it and grants an operation there. No paths or methods supplied
// by a client can turn into a host request, shell command or file access here.
import { createHash, randomBytes, randomUUID } from "node:crypto";
import { chmodSync, existsSync, lstatSync, mkdirSync, readFileSync, renameSync, unlinkSync, writeFileSync } from "node:fs";
import { dirname } from "node:path";
import type { IncomingMessage } from "node:http";
import { workspaceId } from "./phone-workspace-snapshot.ts";

type Dict = Record<string, unknown>;
const object = (x: unknown): x is Dict =>
  typeof x === "object" && x !== null && !Array.isArray(x) && Object.getPrototypeOf(x) === Object.prototype;
const exact = (o: Dict, ...fields: string[]) => Object.keys(o).every(k => fields.includes(k));
const version = (o: unknown): o is Dict => object(o) && o.v === 1;
export const relayId = (id: unknown): id is string =>
  typeof id === "string" && /^[0-9a-f]{8}-[0-9a-f]{4}-4[0-9a-f]{3}-[89ab][0-9a-f]{3}-[0-9a-f]{12}$/.test(id);

const MAX_BYTES = 2 * 1024 * 1024;
const FILE_BYTES = 256 * 1024;
const REQUEST_MS = 90_000;
const RESULT_MS = 60_000;
const text = (x: unknown, limit = 8192, empty = false): x is string =>
  typeof x === "string" && (empty || x.length > 0) && Buffer.byteLength(x) <= limit &&
  !/[\u0000\uD800-\uDFFF]/u.test(x);
const fileData = (x: unknown) => {
  if (typeof x !== "string" || x.length > Math.ceil(FILE_BYTES / 3) * 4 || x.length % 4 !== 0) return false;
  const bytes = Buffer.from(x, "base64");
  return bytes.length <= FILE_BYTES && bytes.toString("base64") === x;
};
const filename = (x: unknown) => text(x, 720) && x.length <= 180 && x === x.trim() &&
  x !== "." && x !== ".." && !/[\\/\p{Cc}\p{Cf}\p{Zl}\p{Zp}]/u.test(x);
const clientId = (x: unknown) => typeof x === "string" && /^moze_[0-9a-f]{64}$/.test(x);
const optionalId = (x: unknown) => x === undefined || workspaceId(x);

export function validPhoneRequest(kind: string, b: Dict): boolean {
  const chat = workspaceId(b.botId) && workspaceId(b.threadId);
  switch (kind) {
    case "chat.read": return chat && exact(b, "botId", "threadId");
    case "chat.progress": return chat && exact(b, "botId", "threadId", "cursor") &&
      (b.cursor === "" || digest(b.cursor));
    case "chat.stop": return chat && exact(b, "botId", "threadId", "runId") && digest(b.runId);
    case "chat.anchor": return chat && exact(b, "botId", "threadId", "messageId") && workspaceId(b.messageId);
    case "chat.attach": return chat && exact(b, "botId", "threadId", "name", "data") &&
      filename(b.name) && fileData(b.data);
    case "chat.send": return chat && exact(b, "botId", "threadId", "text", "clientId") &&
      (b.clientId === undefined || clientId(b.clientId)) && text(b.text) && !!b.text.trim();
    case "photo.recent": return exact(b);
    case "chat.file": return chat && exact(b, "botId", "threadId", "name", "data", "text", "clientId") &&
      filename(b.name) && fileData(b.data) && clientId(b.clientId) && text(b.text,8192,true);
    case "chat.photo": return chat && exact(b,"botId","threadId","photoId","text","clientId") &&
      relayId(b.photoId) && clientId(b.clientId) && text(b.text,8192,true);
    case "search.read": return exact(b,"query") && text(b.query,480) && b.query.length <= 120 &&
      b.query.trim() === b.query && !/[\p{Cc}\p{Cf}]/u.test(b.query);
    case "chat.draft":
      return chat && exact(b, "botId", "threadId", "text", "expectedDraft") &&
        text(b.text, 8192, true) && text(b.expectedDraft, 8192, true);
    case "file.list": return exact(b, "folderId") && optionalId(b.folderId);
    case "file.read": return exact(b, "fileId") && workspaceId(b.fileId);
    case "file.write":
      return exact(b, "folderId", "name", "data") && optionalId(b.folderId) && filename(b.name) && fileData(b.data);
    case "clipboard.offer": return exact(b, "text") && text(b.text, 16384);
    case "clipboard.read":
    case "photo.capture":
    case "task.list":
    case "notice.list": return exact(b);
    case "terminal.read": return exact(b, "sessionId") && optionalId(b.sessionId);
    case "terminal.input":
      return exact(b, "sessionId", "text") && workspaceId(b.sessionId) && text(b.text) &&
        !/[\u0000-\u0008\u000b\u000c\u000e-\u001f]/u.test(b.text);
    case "notice.decide":
      return chat && exact(b, "botId", "threadId", "requestId", "decision", "reviewedSha256") &&
        workspaceId(b.requestId) && (b.decision === "allow" || b.decision === "deny") &&
        (b.reviewedSha256 === undefined ||
         (typeof b.reviewedSha256 === "string" && /^[0-9a-f]{64}$/i.test(b.reviewedSha256)));
    default: return false;
  }
}

// Match native projections before any data enters the result cache. In
// particular, listing terminals must never include a terminal's contents.
function rows(values: unknown, max: number, validate: (item: Dict) => boolean, scoped = false) {
  if (!Array.isArray(values) || values.length > max) return false;
  const ids = new Set<string>();
  for (const item of values) {
    if (!object(item) || !workspaceId(item.id) || !validate(item)) return false;
    const key = scoped ? [item.botId, item.threadId, item.id].join(":") : item.id;
    if (ids.has(key)) return false;
    ids.add(key);
  }
  return true;
}
const label = (x: unknown) => text(x, 1024, true);
const digest = (x: unknown) => typeof x === "string" && /^[a-f0-9]{64}$/.test(x);
const legacyId = (x: unknown) => x == null || x === "" || workspaceId(x);

const liveChat = (kind: string) => kind === "chat.progress" || kind === "chat.stop";

// A frame is a projection, never a raw provider event. No invocation arguments,
// results, routing metadata, files or private state enter the desktop mailbox.
function validProgress(entry: Entry, b: Dict): boolean {
  if (!exact(b, "cursor", "revision", "changed", "runId", "messageId", "busy", "text", "thinking",
      "tools", "elapsedMs", "append", "baseCursor") ||
      !digest(b.cursor) || !digest(b.revision) || b.changed !== (b.cursor !== entry.cursor) ||
      !(b.runId === "" || digest(b.runId)) || !(b.messageId === "" || workspaceId(b.messageId)) ||
      typeof b.busy !== "boolean" || typeof b.elapsedMs !== "number" || !Number.isSafeInteger(b.elapsedMs) ||
      b.elapsedMs < 0 || b.elapsedMs > 2_592_000_000 || !text(b.text, 131072, true) ||
      !text(b.thinking, 8192, true) || !Array.isArray(b.tools) ||
      !rows(b.tools, 8, m => exact(m, "id", "name", "status") && text(m.name, 256) &&
        m.name.length <= 64 && !/[\p{Cc}\p{Cf}\p{Zl}\p{Zp}]/u.test(m.name) &&
        (m.status === "running" || m.status === "done" || m.status === "error"))) return false;
  if (!b.changed && (b.text !== "" || b.thinking !== "" || b.tools.length)) return false;
  if (b.append !== undefined || b.baseCursor !== undefined) {
    return b.append === true && b.changed && digest(b.runId) && digest(b.baseCursor) &&
      b.baseCursor === entry.cursor;
  }
  return true;
}

function validSuccess(entry: Entry, b: Dict): boolean {
  switch (entry.kind) {
    case "chat.read":
      return exact(b, "title", "draft", "messages", "anchor", "attachmentNames", "revision") &&
        (b.revision === undefined || (!!entry.grantId && digest(b.revision))) &&
        (b.attachmentNames === undefined || (Array.isArray(b.attachmentNames) && b.attachmentNames.length <= 32 &&
          b.attachmentNames.every(filename))) && label(b.title) && text(b.draft, 8192, true) &&
        rows(b.messages, 64, m => exact(m, "id", "role", "text") &&
          (m.role === "user" || m.role === "assistant") &&
          text(m.text, m.role === "assistant" && entry.grantId && b.revision !== undefined ? 131072 : 32768, true)) &&
        (b.anchor == null || (b.messages as Dict[]).some(m => m.id === b.anchor));
    case "chat.progress": return validProgress(entry, b);
    case "chat.stop": return exact(b, "accepted") && b.accepted === true;
    case "chat.anchor":
    case "chat.attach":
    case "chat.draft": return exact(b, "saved") && b.saved === true;
    case "photo.recent":
      return exact(b,"items") && rows(b.items,6,m => exact(m,"id","data") && relayId(m.id) &&
        typeof m.data === "string" && m.data.startsWith("/9j/") && m.data.length <= 21848 &&
        fileData(m.data) && Buffer.from(m.data,"base64").length <= 16384);
    case "search.read":
      return exact(b,"items") && Array.isArray(b.items) && b.items.length <= 40 && b.items.every(m =>
        object(m) && exact(m,"kind","title","snippet","botId","threadId","messageId") &&
        text(m.title,480) && m.title.length <= 120 && text(m.snippet,960,true) && m.snippet.length <= 240 &&
        !/[\p{Cc}\p{Cf}]/u.test(m.title + m.snippet) &&
        (m.kind === "message" ? workspaceId(m.botId) && workspaceId(m.threadId) && workspaceId(m.messageId) :
          (m.kind === "file" || m.kind === "task") && m.botId === "" && m.threadId === "" && m.messageId === ""));
    case "chat.photo":
    case "chat.file":
    case "chat.send":
    case "clipboard.offer":
    case "terminal.input":
    case "notice.decide": return exact(b, "accepted") && b.accepted === true;
    case "file.list":
      return exact(b, "items", "truncated") && (b.truncated === undefined || typeof b.truncated === "boolean") &&
        rows(b.items, 128, m => exact(m, "id", "name", "directory", "size") && filename(m.name) &&
          typeof m.directory === "boolean" && (m.size == null ||
            (typeof m.size === "number" && Number.isSafeInteger(m.size) && m.size >= 0 && m.size <= FILE_BYTES)));
    case "file.read": return exact(b, "name", "data") && filename(b.name) && fileData(b.data);
    case "photo.capture": return exact(b, "name", "data") && filename(b.name) &&
      (b.name as string).endsWith(".jpg") && fileData(b.data) && (b.data as string).startsWith("/9j/");
    case "file.write": return exact(b, "saved", "name") && b.saved === true && filename(b.name);
    case "clipboard.read": return exact(b, "text") && text(b.text, 16384);
    case "task.list":
      return exact(b, "items") && rows(b.items, 500, m =>
        exact(m, "id", "title", "state") && label(m.title) && label(m.state));
    case "notice.list":
      return exact(b, "items") && rows(b.items, 500, m =>
        exact(m, "id", "title", "state", "botId", "threadId", "reviewedSha256") &&
        label(m.title) && label(m.state) && (m.reviewedSha256 == null || digest(m.reviewedSha256)) &&
        (m.state === "approval" ? workspaceId(m.botId) && workspaceId(m.threadId) :
          legacyId(m.botId) && legacyId(m.threadId)), true);
    case "terminal.read":
      return rows(b.sessions, 4, m => exact(m, "id", "label") && label(m.label)) &&
        (entry.sessionId ? exact(b, "sessions", "text") && text(b.text, 131072, true) &&
          (b.sessions as Dict[]).some(m => m.id === entry.sessionId) : exact(b, "sessions"));
    default: return false;
  }
}

// Enforce wire size on encoded bytes (including chunked requests), not
// UTF-16 length. Neither parse errors nor HTTP errors echo the payload.
export async function readPhoneRelayBody(req: IncomingMessage, small = false): Promise<unknown> {
  const limit = small ? 1024 : MAX_BYTES;
  if (!/^application\/json(?:\s*;\s*charset\s*=\s*"?utf-8"?)?$/i.test(req.headers["content-type"] ?? "") ||
      req.headers["content-encoding"] !== undefined || Number(req.headers["content-length"] ?? 0) > limit) {
    req.resume();
    throw new Error("invalid relay envelope");
  }
  const chunks: Buffer[] = [];
  let bytes = 0;
  for await (const part of req.iterator({ destroyOnReturn: false })) {
    bytes += part.length;
    if (bytes > limit) {
      req.resume();
      throw new Error("relay envelope too large");
    }
    chunks.push(part);
  }
  return JSON.parse(new TextDecoder("utf-8", {fatal: true}).decode(Buffer.concat(chunks)));
}

// A grant nonce is a generation marker, never a credential. Only the existing
// paired, pinned LAN channel may advertise it. A desktop request must name
// the exact generation it observed; omitting it keeps the one-shot UI route.
type Delegation = {id:string; scopes:string[]; expiresAt:number; liveUntil:number; progress:boolean};
const knownScopes = new Set(["chat","files","tasks","terminal"]);
const grants = (scopes:string[], kind:string) => {
  switch (kind) {
    case "chat.progress": case "chat.stop":
    case "chat.read": case "chat.anchor": case "chat.draft": case "chat.send":
    case "chat.attach": return scopes.includes("chat");
    case "file.list": case "file.read": case "file.write": return scopes.includes("files");
    case "task.list": case "notice.list": return scopes.includes("tasks");
    case "terminal.read": return scopes.includes("terminal");
    case "search.read": return ["chat","files","tasks"].every(scope => scopes.includes(scope));
    default: return false; // PTY writes, approvals, clipboard and media are foreground-only
  }
};
type Entry = {
  grantId?: string;
  subject: string;
  kind: string;
  until: number;
  timer: ReturnType<typeof setTimeout>;
  fingerprint: string;
  deliveryKey?: string;
  sessionId?: string;
  cursor?: string;
  pending?: Dict;
  result?: { status: "ok" | "denied" | "failed"; body: Dict };
  retrieved: boolean;
};

// One suspended socket per delegated device. For reads only, the same ticket
// can have a small number of observers (main pane, split pane and detached
// window). No body, credentials or socket is stored in a persistent queue.
function createWaits(perKey: number) {
  const parked = new Map<string, Set<(ready: boolean) => void>>();
  function wake(key: string, ready: boolean) {
    parked.get(key)?.forEach(done => done(ready));
  }
  function wait(key: string, ms: number, signal: AbortSignal) {
    if (signal.aborted || ms <= 0 || (!parked.has(key) && parked.size >= 32)) return Promise.resolve(false);
    const group = parked.get(key) ?? new Set<(ready: boolean) => void>();
    if (group.size >= perKey) return Promise.resolve(false);
    return new Promise<boolean>(resolve => {
      const cancel = () => settle(false);
      const timer = setTimeout(cancel, ms).unref();
      function settle(ready: boolean) {
        if (!group.delete(settle)) return;
        clearTimeout(timer);
        signal.removeEventListener("abort", cancel);
        if (!group.size) parked.delete(key);
        resolve(ready);
      }
      group.add(settle);
      parked.set(key, group);
      signal.addEventListener("abort", cancel, { once: true });
    });
  }
  return { wake, wait };
}

export function createPhoneRelay(now = Date.now, clearSnapshot?: (id: string) => void) {
  const polls = createWaits(1);
  const readers = createWaits(4);
  const entries = new Map<string, Entry>();
  const heartbeats = new Map<string, number>();
  const active = new Map<string, Delegation>();
  const retired = new Map<string,number>();
  const revoke = (subject:string, remember:boolean) => {
    const current = active.get(subject);
    if (!current) return;
    if (remember) {
      if (retired.size >= 512) retired.delete(retired.keys().next().value!);
      retired.set(subject+":"+current.id,Math.max(now()+300_000,current.expiresAt));
    }
    for (const [id,entry] of entries) if (entry.subject === subject && entry.grantId) erase(id);
    active.delete(subject);
    polls.wake(subject, false);
    clearSnapshot?.(subject);
  };
  const erase = (id: string) => {
    const entry = entries.get(id);
    if (entry) clearTimeout(entry.timer);
    entries.delete(id);
    readers.wake(id, false);
  };
  const trim = () => {
    const time = now();
    for (const [key,until] of retired) if (until <= time) retired.delete(key);
    for (const [key,grant] of active) {
      if (grant.expiresAt <= time || grant.liveUntil <= time) revoke(key, grant.expiresAt <= time);
    }
    for (const [id, entry] of entries) if (entry.until <= time) erase(id);
    for (const [id, until] of heartbeats) if (until <= time) heartbeats.delete(id);
    return time;
  };
  const timer = (id: string, ms: number) => setTimeout(() => erase(id), ms).unref();
  const clear = (subject: string) => {
    for (const [id, entry] of entries) if (entry.subject === subject) erase(id);
    heartbeats.delete(subject);
    if (active.has(subject)) revoke(subject,true);
    else clearSnapshot?.(subject);
  };
  const leased = (subject: string, id: string, generation: unknown) => {
    const item = entries.get(id);
    return item?.subject === subject && !item.pending && !item.result &&
      item.grantId === generation && (!item.grantId || active.get(subject)?.id === generation) ? item : null;
  };
  // Only evict results that the desktop already fetched. An unread result
  // counts against admission limits until collected or expired.
  const room = (subject: string | null, limit: number) => {
    let count = 0;
    let discard: string | undefined;
    for (const [id, entry] of entries) {
      if (subject !== null && subject !== entry.subject) continue;
      count++;
      if (entry.retrieved) discard ??= id;
    }
    if (count < limit) return true;
    if (!discard) return false;
    erase(discard);
    return true;
  };
  const take = (subject: string, grantId: string | undefined, time: number, until: number) => {
    for (const [id, entry] of entries) {
      if (entry.subject !== subject || !entry.pending || entry.grantId !== grantId) continue;
      entry.until = Math.min(entry.until, until);
      const request = {id, kind: entry.kind, body: entry.pending, remainingMs: entry.until - time};
      // At most once. Never replay a write after a lost reply.
      delete entry.pending;
      return request;
    }
    return null;
  };
  return {
    clear,
    state(subject: string) {
      trim();
      const grant = active.get(subject);
      return {v: 1, deviceId: subject, connected: !!grant || heartbeats.has(subject),
        ...(grant ? {delegated:true,grantId:grant.id,scopes:[...grant.scopes],expiresAt:grant.expiresAt} : {}),
        ...(grant?.progress ? {progress: true} : {})};
    },
    snapshotLease(subject:string, grantId:unknown, authenticatedPost = false) {
      const time = trim();
      const current=active.get(subject);
      if (!current || current.id !== grantId || !current.scopes.includes("chat")) return 0;
      // Receiving this pinned, authenticated publication is a fresh liveness
      // signal. A preceding idle wait must not leave only a few seconds of
      // visibility for a newly published index. Never extend the consent TTL.
      if (authenticatedPost) current.liveUntil = Math.min(current.expiresAt, time + 15000);
      return Math.min(current.expiresAt, current.liveUntil) - time;
    },
    paused(subject:string, raw: unknown) {
      trim();
      return version(raw) && relayId(raw.grantId) && retired.has(subject+":"+raw.grantId);
    },
    disconnect(subject: string, raw: unknown, foregroundOnly = false) {
      if (!workspaceId(subject) || !version(raw) || !exact(raw, "v","grantId")) return null;
      trim();
      if (raw.grantId !== undefined) {
        if (!relayId(raw.grantId) || active.get(subject)?.id !== raw.grantId) return null;
        revoke(subject,true);
      } else {
        // Clearing a one-shot foreground visit must not revoke a separately granted device session.
        if (!foregroundOnly || !active.has(subject)) clear(subject);
        else {
          for (const [id,entry] of entries) if (entry.subject === subject && !entry.grantId) erase(id);
          heartbeats.delete(subject);
        }
      }
      return {v: 1, deviceId: subject, cleared: true};
    },
    request(subject: string, raw: unknown) {
      if (!workspaceId(subject) || !version(raw) || !exact(raw, "v", "kind", "body", "grantId") ||
          typeof raw.kind !== "string" || !object(raw.body) || !validPhoneRequest(raw.kind, raw.body)) return null;
      const time = trim();
      const grantId = raw.grantId;
      if (grantId !== undefined) {
        const current = active.get(subject);
        if (!relayId(grantId) || !current || current.id !== grantId || !grants(current.scopes,raw.kind) ||
            (liveChat(raw.kind) && !current.progress)) return null;
      } else if (liveChat(raw.kind)) return null;
      const fingerprint = createHash("sha256")
        .update(JSON.stringify(raw.body, Object.keys(raw.body).sort())).digest("hex");
      // Only a currently delegated, idempotent outbox write may rejoin a
      // ticket. Never re-dispatch it or extend its grant/receipt lifetime.
      const deliveryKey = grantId && raw.kind === "chat.send" && clientId(raw.body.clientId)
        ? createHash("sha256").update(String(raw.body.clientId)).digest("hex") : undefined;
      for (const [id, entry] of entries) {
        if (entry.subject !== subject || entry.kind !== raw.kind || entry.grantId !== grantId) continue;
        if (deliveryKey && entry.deliveryKey === deliveryKey) {
          if (entry.fingerprint !== fingerprint) return "duplicate" as const;
          return {v: 1, id};
        }
        if (!entry.result && entry.fingerprint === fingerprint) {
          // Coalesce identical reads only until a phone takes them. A broken
          // socket after delivery must not strand a new lookup on the old id.
          if (grantId && (raw.kind === "chat.read" || raw.kind === "chat.progress")) {
            if (entry.pending) return {v: 1, id};
            continue;
          }
          // Foreground prompts and all side effects stay single-shot.
          return "duplicate" as const;
        }
      }
      if (!room(subject, 8) || !room(null, 32)) return "full" as const;
      const id = randomUUID();
      // Short-lived projections may be requested anew after a radio change.
      // Never shorten the consent/receipt window of an already issued write.
      const ttl = grantId && active.get(subject)?.progress
        ? raw.kind === "chat.progress" ? 3500 : raw.kind === "chat.read" ? 8000 : REQUEST_MS
        : REQUEST_MS;
      entries.set(id, {
        subject, grantId, kind: raw.kind, pending: {...raw.body}, fingerprint, deliveryKey, retrieved: false,
        sessionId: typeof raw.body.sessionId === "string" ? raw.body.sessionId : undefined,
        cursor: raw.kind === "chat.progress" ? raw.body.cursor as string : undefined,
        until: time + ttl, timer: timer(id, ttl),
      });
      if (grantId) polls.wake(subject, true);
      return {v: 1, id};
    },
    poll(subject: string, raw: unknown) {
      if (!workspaceId(subject) || !version(raw)) return null;
      const time = trim();
      let until = time + REQUEST_MS;
      const proof: {grantId?:string} = {};
      if (raw.grantId !== undefined) {
        const key=raw.grantId, scopes=raw.scopes, remaining=raw.remainingMs;
        if (!exact(raw,"v","grantId","scopes","remainingMs","waitMs","progress") || !relayId(key) ||
            (raw.waitMs !== undefined && (typeof raw.waitMs !== "number" ||
              !Number.isInteger(raw.waitMs) || raw.waitMs < 0 || raw.waitMs > 10000)) ||
            (raw.progress !== undefined && (raw.progress !== true || !Array.isArray(scopes) || !scopes.includes("chat"))) ||
            !Array.isArray(scopes) || scopes.length < 1 || scopes.length > 4 ||
            scopes.some(scope => typeof scope !== "string" || !knownScopes.has(scope)) ||
            new Set(scopes).size !== scopes.length || typeof remaining !== "number" ||
            !Number.isSafeInteger(remaining) || remaining < 1 || remaining > 2_592_000_000 ||
            retired.has(subject+":"+key)) return null;
        const current=active.get(subject);
        if (current && current.id !== key) revoke(subject,true);
        const previous=active.get(subject);
        const ordered=[...scopes].sort();
        if (previous && previous.scopes.join(",") !== ordered.join(",")) return null;
        until = Math.min(time+remaining, previous?.expiresAt ?? Infinity);
        const progress = raw.progress === true;
        if (previous?.progress && !progress) {
          for (const [id, entry] of entries) {
            if (entry.subject === subject && entry.grantId === key && liveChat(entry.kind)) erase(id);
          }
        }
        // A new socket supersedes an idle one, never a delivered operation.
        polls.wake(subject, false);
        active.set(subject,{id:key,scopes:ordered,expiresAt:until,liveUntil:time+15_000,progress});
        proof.grantId=key;
      } else {
        if (!exact(raw,"v")) return null;
        heartbeats.set(subject,time+10_000);
      }
      return {v: 1, deviceId: subject, request: take(subject, proof.grantId, time, until), ...proof};
    },
    async waitForPoll(subject: string, raw: unknown, signal: AbortSignal, authorized: () => boolean) {
      if (signal.aborted || !authorized()) return null;
      const first = this.poll(subject, raw);
      if (!first || first.request || !first.grantId || !version(raw) ||
          typeof raw.waitMs !== "number" || !raw.waitMs) return first;
      const generation = active.get(subject)!;
      const ms = Math.min(raw.waitMs, generation.expiresAt - now());
      // No await between inspecting the mailbox and parking: an enqueue cannot
      // fall into a lost-wakeup gap. Waking must NOT re-advertise a stale grant.
      const ready = await polls.wait(subject, ms, signal);
      if (signal.aborted || !authorized()) return null;
      const time = trim();
      const current = active.get(subject);
      if (!current || current.id !== generation.id) return null;
      if (!ready || current !== generation) return first;
      return {...first, request: take(subject, current.id, time, current.expiresAt)};
    },
    async waitForResult(subject: string, id: string, ms: number, signal: AbortSignal) {
      const time = trim();
      const item = entries.get(id);
      if (!item || item.subject !== subject || item.result || !Number.isInteger(ms) || ms <= 0) return;
      const grant = item.grantId ? active.get(subject) : undefined;
      const remaining = Math.min(item.until, grant?.expiresAt ?? Infinity, grant?.liveUntil ?? Infinity) - time;
      await readers.wait(id, Math.min(ms, remaining, 5000), signal);
      // No payload captured or read here: control re-authenticates the viewer
      // before retrieving a non-stale result (including expiry or revoke).
    },
    check(subject: string, raw: unknown) {
      if (!workspaceId(subject) || !version(raw) || !exact(raw, "v", "id", "grantId") || !relayId(raw.id)) return null;
      const time = trim();
      const entry = leased(subject, raw.id,raw.grantId);
      // This authenticated check proves liveness for one previously delivered
      // request. Never move either the grant expiry or the operation deadline.
      const current=active.get(subject);
      if (entry?.grantId && current && current.id === entry.grantId) {
        current.liveUntil = Math.min(current.expiresAt,time + 15_000);
      }
      return entry ? {v: 1, deviceId: subject, remainingMs: entry.until - time} : null;
    },
    finish(subject: string, raw: unknown) {
      if (!workspaceId(subject) || !version(raw) || !exact(raw, "v", "id", "status", "body", "grantId") ||
          !relayId(raw.id) || (raw.status !== "ok" && raw.status !== "failed" && raw.status !== "denied")) return null;
      const time = trim();
      const entry = leased(subject, raw.id,raw.grantId);
      if (!entry || !object(raw.body) ||
          !(raw.status === "ok" ? validSuccess(entry, raw.body) : exact(raw.body)) ||
          Buffer.byteLength(JSON.stringify(raw.body)) > MAX_BYTES) return null;
      entry.result = {status: raw.status, body: raw.body};
      if (!entry.deliveryKey) entry.fingerprint = "";
      clearTimeout(entry.timer);
      entry.until = time + RESULT_MS;
      entry.timer = timer(raw.id, RESULT_MS);
      readers.wake(raw.id, true);
      return {v: 1, accepted: true};
    },
    result(subject: string, id: string) {
      trim();
      const item = entries.get(id);
      if (item?.subject !== subject) return {v: 1, status: "expired", body: {}};
      if (!item.result) return {v: 1, status: "pending", body: {}};
      item.retrieved = true;
      return {v: 1, ...item.result};
    },
  };
}
export type PhoneRelay = ReturnType<typeof createPhoneRelay>;

export type ContinuationDirection = "phoneToMac" | "macToPhone";
export type ContinuationStatus = "pending" | "accepted" | "later" | "rejected" | "revoked" | "expired";
export interface ContinuationAttachmentMeta {
  id: string;
  name: string;
  size: number;
  sha256?: string;
}
export interface ContinuationLocation {
  kind: "chat" | "doc" | "composer";
  botId?: string;
  groupId?: string;
  threadId?: string;
  messageId?: string;
  docId?: string;
  docVersionId?: string;
  cursorOffset?: number;
  title?: string;
}
export interface ContinuationDocCopy {
  docId: string;
  title: string;
  markdown: string;
  versionLabel?: string;
}
export interface ContinuationConsent {
  includeLocation: boolean;
  includeDraft: boolean;
  includeDocCopy: boolean;
  includeAttachments: boolean;
}
export interface ContinuationHandoffItem {
  schemaVersion: 1;
  handoffId: string;
  transferId?: string;
  direction: ContinuationDirection;
  deviceId: string;
  deviceLabel: string;
  workspaceScope: string;
  hasSharedWorkspaceAccess: boolean;
  location: ContinuationLocation;
  contentConsent: ContinuationConsent;
  draftText?: string;
  docCopy?: ContinuationDocCopy;
  attachments?: ContinuationAttachmentMeta[];
  digestSha256: string;
  status: ContinuationStatus;
  writeCount: number;
  createdAt: number;
  updatedAt: number;
  expiresAt: number;
  confirmedAt?: number;
}

const HANDOFF_ID_RE = /^[A-Za-z0-9_.:-]{8,96}$/;
const TRANSFER_ID_RE = /^tx_[0-9a-f]{16,40}$/;
const SCOPE_RE = /^(local|mac:[A-Za-z0-9_-]{1,80})$/;
const HANDOFF_TTL_MS = 24 * 60 * 60_000;
const HANDOFF_TERMINAL_RETENTION_MS = 7 * 24 * 60 * 60_000;

export function createContinuationHandoffStore(now = Date.now, storagePath?: string) {
  const items = new Map<string, ContinuationHandoffItem>();
  let diskWrites = 0;

  const persist = () => {
    if (!storagePath) return;
    const dir = dirname(storagePath);
    let tmp = "";
    try {
      mkdirSync(dir, { recursive: true, mode: 0o700 });
      if (existsSync(storagePath) && lstatSync(storagePath).isSymbolicLink()) {
        return;
      }
      const payload = JSON.stringify({
        schemaVersion: 1,
        items: [...items.values()],
      });
      tmp = `${storagePath}.${randomBytes(6).toString("hex")}.tmp`;
      writeFileSync(tmp, payload, { encoding: "utf8", mode: 0o600 });
      chmodSync(tmp, 0o600);
      renameSync(tmp, storagePath);
      chmodSync(storagePath, 0o600);
      diskWrites += 1;
    } catch {
      if (tmp) {
        try { unlinkSync(tmp); } catch {}
      }
    }
  };

  const loadPersisted = () => {
    if (!storagePath) return;
    try {
      if (!existsSync(storagePath) || lstatSync(storagePath).isSymbolicLink()) return;
      const raw = JSON.parse(readFileSync(storagePath, "utf8")) as unknown;
      if (!object(raw) || raw.schemaVersion !== 1 || !Array.isArray(raw.items)) return;
      for (const row of raw.items) {
        if (!object(row)) continue;
        if (typeof row.handoffId !== "string" || !HANDOFF_ID_RE.test(row.handoffId)) continue;
        if (typeof row.deviceId !== "string" || !workspaceId(row.deviceId)) continue;
        if (typeof row.workspaceScope !== "string" || !SCOPE_RE.test(row.workspaceScope)) continue;
        if (row.direction !== "phoneToMac" && row.direction !== "macToPhone") continue;
        if (typeof row.digestSha256 !== "string" || !/^[0-9a-f]{64}$/.test(row.digestSha256)) continue;
        if (typeof row.status !== "string" || !["pending", "accepted", "later", "rejected", "revoked", "expired"].includes(row.status)) continue;
        // Strip any unexpected fields (never persist credentials/tokens).
        const item = structuredClone(row) as unknown as ContinuationHandoffItem;
        items.set(`${item.deviceId}:${item.handoffId}`, item);
      }
    } catch {
      // Corrupted or unreadable state starts empty without blocking Companion startup.
    }
  };

  loadPersisted();

  const pruneExpired = (allowPersist = false) => {
    const t = now();
    let changed = false;
    for (const [key, item] of items) {
      if ((item.status === "pending" || item.status === "later") && item.expiresAt <= t) {
        item.status = "expired";
        item.updatedAt = t;
        changed = true;
      } else if (
        (item.status === "expired" || item.status === "revoked" || item.status === "rejected" || item.status === "accepted") &&
        t - item.updatedAt > HANDOFF_TERMINAL_RETENTION_MS
      ) {
        items.delete(key);
        changed = true;
      }
    }
    if (items.size > 128) {
      const oldest = [...items.values()].sort((a, b) => a.updatedAt - b.updatedAt);
      for (const item of oldest.slice(0, items.size - 128)) {
        items.delete(`${item.deviceId}:${item.handoffId}`);
        changed = true;
      }
    }
    if (changed && allowPersist) persist();
    return t;
  };

  const validStr = (v: unknown, maxBytes: number, allowEmpty = false): v is string =>
    typeof v === "string" && (allowEmpty || v.length > 0) && Buffer.byteLength(v) <= maxBytes &&
    !/[\u0000\uD800-\uDFFF]/u.test(v);

  const sanitizeLocation = (raw: unknown): ContinuationLocation | null => {
    if (!object(raw)) return null;
    if (raw.kind !== "chat" && raw.kind !== "doc" && raw.kind !== "composer") return null;
    const out: ContinuationLocation = { kind: raw.kind };
    for (const k of ["botId", "groupId", "threadId", "messageId", "docId", "docVersionId"] as const) {
      if (raw[k] !== undefined) {
        if (!workspaceId(raw[k])) return null;
        out[k] = raw[k] as string;
      }
    }
    if (raw.cursorOffset !== undefined) {
      if (typeof raw.cursorOffset !== "number" || !Number.isSafeInteger(raw.cursorOffset) || raw.cursorOffset < 0 || raw.cursorOffset > 1_000_000) return null;
      out.cursorOffset = raw.cursorOffset;
    }
    if (raw.title !== undefined) {
      if (!validStr(raw.title, 480, true)) return null;
      out.title = raw.title.slice(0, 120);
    }
    return out;
  };

  return {
    offer(
      deviceId: string,
      deviceLabel: string,
      direction: ContinuationDirection,
      raw: unknown,
    ): { ok: true; handoff: ContinuationHandoffItem; deduplicated: boolean } | { ok: false; status: number; code: string; error: string } {
      const t = pruneExpired();
      if (!workspaceId(deviceId) || !object(raw)) {
        return { ok: false, status: 400, code: "handoff_bad_request", error: "Invalid continuation handoff payload." };
      }
      if (raw.schemaVersion !== undefined && raw.schemaVersion !== 1) {
        return { ok: false, status: 400, code: "handoff_bad_schema", error: "Unsupported handoff schemaVersion." };
      }
      if (typeof raw.handoffId !== "string" || !HANDOFF_ID_RE.test(raw.handoffId)) {
        return { ok: false, status: 400, code: "handoff_bad_id", error: "Invalid handoffId." };
      }
      if (raw.transferId !== undefined && (typeof raw.transferId !== "string" || !TRANSFER_ID_RE.test(raw.transferId))) {
        return { ok: false, status: 400, code: "handoff_bad_transfer_id", error: "Invalid transferId." };
      }
      if (typeof raw.workspaceScope !== "string" || !SCOPE_RE.test(raw.workspaceScope)) {
        return { ok: false, status: 400, code: "handoff_bad_scope", error: "Invalid workspaceScope." };
      }
      const location = sanitizeLocation(raw.location);
      if (!location || !object(raw.contentConsent)) {
        return { ok: false, status: 400, code: "handoff_bad_location", error: "Invalid location or contentConsent." };
      }
      const consent: ContinuationConsent = {
        includeLocation: raw.contentConsent.includeLocation !== false,
        includeDraft: raw.contentConsent.includeDraft === true,
        includeDocCopy: raw.contentConsent.includeDocCopy === true,
        includeAttachments: raw.contentConsent.includeAttachments === true,
      };
      const hasSharedWorkspaceAccess = raw.hasSharedWorkspaceAccess === true;
      if (!hasSharedWorkspaceAccess && (consent.includeDraft || consent.includeAttachments) && !consent.includeDocCopy) {
        return {
          ok: false,
          status: 403,
          code: "handoff_workspace_restricted",
          error: "Peer lacks access to this workspace; only location or an authorized document copy may be handed off.",
        };
      }
      let draftText: string | undefined;
      if (consent.includeDraft) {
        if (!validStr(raw.draftText, 32 * 1024, true)) {
          return { ok: false, status: 400, code: "handoff_bad_draft", error: "Draft text missing or exceeds 32 KiB." };
        }
        draftText = raw.draftText;
      }
      let docCopy: ContinuationDocCopy | undefined;
      if (consent.includeDocCopy) {
        if (!object(raw.docCopy) || !workspaceId(raw.docCopy.docId) || !validStr(raw.docCopy.title, 480) || !validStr(raw.docCopy.markdown, 256 * 1024, true)) {
          return { ok: false, status: 400, code: "handoff_bad_doc", error: "Authorized document copy is invalid or exceeds 256 KiB." };
        }
        docCopy = {
          docId: raw.docCopy.docId,
          title: raw.docCopy.title.slice(0, 120),
          markdown: raw.docCopy.markdown,
          ...(validStr(raw.docCopy.versionLabel, 120) ? { versionLabel: raw.docCopy.versionLabel } : {}),
        };
      }
      let attachments: ContinuationAttachmentMeta[] | undefined;
      if (consent.includeAttachments) {
        if (!Array.isArray(raw.attachments) || raw.attachments.length > 24) {
          return { ok: false, status: 400, code: "handoff_bad_attachments", error: "Invalid attachment metadata list." };
        }
        attachments = [];
        for (const a of raw.attachments) {
          if (!object(a) || typeof a.id !== "string" || !workspaceId(a.id) ||
              typeof a.name !== "string" || !filename(a.name) ||
              typeof a.size !== "number" || !Number.isSafeInteger(a.size) || a.size < 0 || a.size > 1024 * 1024 * 1024) {
            return { ok: false, status: 400, code: "handoff_bad_attachment_item", error: "Invalid attachment item." };
          }
          if (a.sha256 !== undefined && !digest(a.sha256)) {
            return { ok: false, status: 400, code: "handoff_bad_attachment_sha", error: "Invalid attachment sha256." };
          }
          attachments.push({
            id: a.id,
            name: a.name,
            size: a.size,
            ...(typeof a.sha256 === "string" ? { sha256: a.sha256 } : {}),
          });
        }
      }

      const canonicalPayload = JSON.stringify({
        direction,
        workspaceScope: raw.workspaceScope,
        hasSharedWorkspaceAccess,
        location,
        consent,
        draftText: draftText ?? null,
        docCopy: docCopy ?? null,
        attachments: attachments ?? null,
      });
      const digestSha256 = createHash("sha256").update(canonicalPayload).digest("hex");
      const key = `${deviceId}:${raw.handoffId}`;
      const existing = items.get(key);
      if (existing) {
        if (existing.digestSha256 !== digestSha256 || existing.direction !== direction) {
          return { ok: false, status: 409, code: "handoff_id_conflict", error: "Handoff ID already exists with different content." };
        }
        return { ok: true, handoff: structuredClone(existing), deduplicated: true };
      }

      const item: ContinuationHandoffItem = {
        schemaVersion: 1,
        handoffId: raw.handoffId,
        ...(typeof raw.transferId === "string" ? { transferId: raw.transferId } : {}),
        direction,
        deviceId,
        deviceLabel: cleanLabel(deviceLabel),
        workspaceScope: raw.workspaceScope,
        hasSharedWorkspaceAccess,
        location,
        contentConsent: consent,
        ...(draftText !== undefined ? { draftText } : {}),
        ...(docCopy !== undefined ? { docCopy } : {}),
        ...(attachments !== undefined ? { attachments } : {}),
        digestSha256,
        status: "pending",
        writeCount: 0,
        createdAt: t,
        updatedAt: t,
        expiresAt: t + HANDOFF_TTL_MS,
      };
      items.set(key, item);
      persist();
      return { ok: true, handoff: structuredClone(item), deduplicated: false };
    },

    list(deviceId?: string): ContinuationHandoffItem[] {
      pruneExpired();
      const rows: ContinuationHandoffItem[] = [];
      for (const item of items.values()) {
        if (deviceId && item.deviceId !== deviceId) continue;
        rows.push(structuredClone(item));
      }
      rows.sort((a, b) => b.updatedAt - a.updatedAt);
      return rows;
    },

    getReadOnly(deviceId: string, handoffId: string): ContinuationHandoffItem | null {
      pruneExpired();
      const item = items.get(`${deviceId}:${handoffId}`);
      return item ? structuredClone(item) : null;
    },

    findReadOnlyById(handoffId: string): ContinuationHandoffItem | null {
      pruneExpired();
      for (const item of items.values()) {
        if (item.handoffId === handoffId) return structuredClone(item);
      }
      return null;
    },

    respond(
      deviceId: string | undefined,
      handoffId: string,
      decision: unknown,
      expectedDirection?: ContinuationDirection,
    ): { ok: true; handoff: ContinuationHandoffItem } | { ok: false; status: number; code: string; error: string } {
      const t = pruneExpired();
      if (decision !== "accept" && decision !== "later" && decision !== "reject") {
        return { ok: false, status: 400, code: "handoff_bad_decision", error: "Decision must be accept, later, or reject." };
      }
      let target: ContinuationHandoffItem | undefined;
      if (deviceId) {
        target = items.get(`${deviceId}:${handoffId}`);
      } else {
        for (const candidate of items.values()) {
          if (candidate.handoffId === handoffId) { target = candidate; break; }
        }
      }
      if (!target || (expectedDirection && target.direction !== expectedDirection)) {
        return { ok: false, status: 404, code: "handoff_not_found", error: "Handoff item not found." };
      }
      if (target.status === "revoked" || target.status === "expired") {
        return { ok: false, status: 409, code: `handoff_${target.status}`, error: `Cannot respond to ${target.status} handoff.` };
      }
      if (decision === "accept") {
        if (target.status !== "accepted") {
          target.writeCount += 1;
          target.confirmedAt = t;
        }
        target.status = "accepted";
      } else if (decision === "later") {
        if (target.status === "accepted") {
          return { ok: false, status: 409, code: "already_accepted", error: "Handoff was already accepted." };
        }
        target.status = "later";
      } else {
        if (target.status === "accepted") {
          return { ok: false, status: 409, code: "already_accepted", error: "Handoff was already accepted." };
        }
        target.status = "rejected";
      }
      target.updatedAt = t;
      persist();
      return { ok: true, handoff: structuredClone(target) };
    },

    revoke(
      deviceId: string | undefined,
      handoffId: string,
      expectedDirection?: ContinuationDirection,
    ): { ok: true; handoff: ContinuationHandoffItem } | { ok: false; status: number; code: string; error: string; handoff?: ContinuationHandoffItem } {
      const t = pruneExpired();
      let target: ContinuationHandoffItem | undefined;
      if (deviceId) {
        target = items.get(`${deviceId}:${handoffId}`);
      } else {
        for (const candidate of items.values()) {
          if (candidate.handoffId === handoffId) { target = candidate; break; }
        }
      }
      if (!target || (expectedDirection && target.direction !== expectedDirection)) {
        return { ok: false, status: 404, code: "handoff_not_found", error: "Handoff item not found." };
      }
      if (target.status === "accepted") {
        return {
          ok: false,
          status: 409,
          code: "already_accepted",
          error: "The receiving device already accepted this handoff; revoking cannot delete the accepted copy on that device.",
          handoff: structuredClone(target),
        };
      }
      if (target.status === "pending" || target.status === "later") {
        target.status = "revoked";
        target.updatedAt = t;
        persist();
      }
      return { ok: true, handoff: structuredClone(target) };
    },

    clearDevice(deviceId: string): void {
      let deleted = false;
      for (const [key, item] of items) {
        if (item.deviceId === deviceId) {
          items.delete(key);
          deleted = true;
        }
      }
      if (deleted) persist();
    },

    diskWriteCount(): number {
      return diskWrites;
    },
  };
}
export type ContinuationHandoffStore = ReturnType<typeof createContinuationHandoffStore>;

function cleanLabel(raw: string): string {
  // eslint-disable-next-line no-control-regex
  const s = raw.replace(/[\u0000-\u001f\u007f]/g, " ").trim().slice(0, 60);
  return s || "Device";
}
