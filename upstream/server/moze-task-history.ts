import { createHmac, randomBytes } from "node:crypto";
import { z } from "zod";
import type { Peer } from "./moze-draft-handoff.ts";
import type { Message, Store, TaskRecord } from "./store.ts";

const id = z.string().regex(/^[\w-]{1,160}$/);
const position = z.tuple([z.number().finite(), id, id]);
const listPosition = z.tuple([z.number().int().min(0).max(3), position]);
type ListKey = z.infer<typeof listPosition>;
const rank = (a: ListKey, b: ListKey) => a[0] - b[0] || compare(a[1], b[1]);
const scanLimit = 40;
export const historyRequest = z.object({
  action: z.literal("history"),
  botId: id.optional(),
  // null means unfiled, absence means every project.
  projectId: id.nullable().optional(),
  query: z.string().trim().max(120).default(""),
  status: z.enum(["all", "done", "failed", "issues", "stopped", "interrupted", "older"]).default("all"),
  verify: z.boolean().default(false),
  limit: z.number().int().min(1).max(25).default(16),
  cursor: z.string().min(1).max(768).optional(),
}).strict();
type Query = z.infer<typeof historyRequest>;
type Key = z.infer<typeof position>;
type Candidate = { key: Key; task: TaskRecord; botName: string; projectName?: string; model: string };

function stale(): never {
  throw Object.assign(new Error("历史范围已变化，请刷新。"), { status: 409 });
}
function compare(a: Key, b: Key) {
  return b[0] - a[0] || (a[1] < b[1] ? -1 : a[1] > b[1] ? 1 : a[2] < b[2] ? -1 : a[2] > b[2] ? 1 : 0);
}
function normalized(value: string) { return value.normalize("NFKC").toLowerCase(); }

// Follow only the current branch inside the bounded tail. An older/evicted
// branch tip is unknown, never the status of a newer sibling.
export function activeTail(store: Store, threadId: string, limit = 32) {
  const tail = store.messagesTail(threadId, limit);
  if (!tail) return { rows: [], incomplete: true };
  const byId = new Map(tail.messages.map((message) => [message.id, message]));
  const seen = new Set<string>();
  const rows: Message[] = [];
  let next = tail.activeLeafId;
  while (next && !seen.has(next)) {
    const row = byId.get(next);
    if (!row) break;
    seen.add(next);
    rows.push(row);
    if (row.role === "user" && !row.steered) { next = null; break; }
    next = row.parentId ?? null;
  }
  return { rows: rows.reverse(), incomplete: Boolean(next) || (!rows.length && tail.messages.length > 0) };
}

export class TaskHistory {
  // Process-local binding, not a credential. A restart or workspace change
  // invalidates previous cursors and source links. Visibility is checked anew.
  private readonly key = randomBytes(32);
  private sign(peer: Peer, value: unknown) {
    return createHmac("sha256", this.key).update(JSON.stringify([peer.origin, peer.device, value])).digest("base64url");
  }
  private source(peer: Peer, botId: string, task: TaskRecord) {
    return this.sign(peer, ["source", botId, task.threadId, task.projectId, task.updatedAt ?? task.createdAt]);
  }
  verify(peer: Peer, botId: string, task: TaskRecord, ref: string) {
    if (this.source(peer, botId, task) !== ref || task.private || task.botApi || task.routineRunId) stale();
  }
  list(store: Store, busy: (botId: string, threadId: string) => boolean, peer: Peer,
       cursor: string | undefined, reviews: ReadonlySet<string>, notices: ReadonlySet<string>) {
    let after: ListKey | undefined;
    if (cursor) {
      const [body, signature, ...extra] = cursor.split(".");
      if (!body || extra.length || this.sign(peer, ["list", body]) !== signature) stale();
      try { after = listPosition.parse(JSON.parse(Buffer.from(body, "base64url").toString())); }
      catch { stale(); }
    }
    type Row = { key: ListKey; bot: Store["bots"][number]; t: TaskRecord; running: boolean; updated: number };
    const top: Row[] = [];
    const related = new Map<string, Pick<Row, "bot" | "t">>();
    let total = 0, pending = 0;
    for (const bot of store.bots) {
      if (bot.hidden) continue;
      for (const t of store.tasks(bot.id)) {
        if (t.archivedAt || t.private || t.botApi || t.routineRunId) continue;
        const key = reviews.size || notices.size ? JSON.stringify([bot.id,t.threadId]) : "";
        const review = reviews.has(key);
        if (review || notices.has(key)) related.set(key, {bot,t});
        const running = busy(bot.id,t.threadId);
        const priority = review ? 0 : t.activity === "waiting-on-you" || t.activity === "parked.computer" ? 1 : running ? 2 : 3;
        if (priority <= 1) pending++;
        total++;
        const updated = t.updatedAt ?? t.createdAt ?? 0;
        const item: ListKey = [priority, [updated,bot.id,t.threadId]];
        if (after && rank(item, after) <= 0 || top.length > 60 && rank(item,top[60].key) >= 0) continue;
        let lo = 0, hi = top.length;
        while (lo < hi) {
          const mid = (lo + hi) >>> 1;
          if (rank(top[mid].key, item) < 0) lo = mid + 1;
          else hi = mid;
        }
        top.splice(lo,0,{key:item,bot,t,updated,running});
        if (top.length > 61) top.pop();
      }
    }
    let next: string | undefined;
    if (top.length > 60) {
      top.pop();
      const body = Buffer.from(JSON.stringify(top[59].key)).toString("base64url");
      next = body + "." + this.sign(peer, ["list",body]);
    }
    return { top, next, total, pending, related };
  }

  read(store: Store, busy: (botId: string, threadId: string) => boolean, peer: Peer, q: Query,
       statusOf: (task: TaskRecord, running: boolean, messages: Message[]) => string) {
    if (q.projectId !== undefined && !q.botId) stale();
    const query = normalized(q.query);
    const scope = [q.botId, q.projectId === undefined ? "*" : q.projectId, query, q.status, q.verify];
    let after: Key | undefined;
    if (q.cursor) {
      const [body, signature, extra] = q.cursor.split(".");
      if (!body || extra !== undefined || this.sign(peer, [scope, body]) !== signature) stale();
      try { after = position.parse(JSON.parse(Buffer.from(body, "base64url").toString())); } catch { stale(); }
    }
    // Metadata only: retain a bounded top-k plus one lookahead even for a
    // large project. Transcript reads happen after visibility + text filtering.
    const top: Candidate[] = [];
    for (const bot of store.bots) {
      if (bot.hidden || (q.botId && q.botId !== bot.id)) continue;
      const projects = new Map((bot.projects ?? []).map((p) => [p.id, p.name]));
      for (const task of store.tasks(bot.id)) {
        if (task.archivedAt || task.private || task.botApi || task.routineRunId ||
            (q.projectId !== undefined && (task.projectId ?? null) !== q.projectId)) continue;
        const key: Key = [task.updatedAt ?? task.createdAt, bot.id, task.threadId];
        if ((after && compare(key, after) <= 0) || (top.length > scanLimit && compare(key, top[scanLimit].key) >= 0)) continue;
        const projectName = task.projectId ? projects.get(task.projectId) : undefined;
        const model = (task.modelSelection ?? bot.modelSelection).model;
        if (query && !normalized([task.title, bot.name, model, projectName].join(" ")).includes(query)) continue;
        let lo = 0, hi = top.length;
        while (lo < hi) {
          const mid = (lo + hi) >>> 1;
          if (compare(top[mid].key, key) < 0) lo = mid + 1;
          else hi = mid;
        }
        top.splice(lo, 0, { key, task, botName: bot.name, projectName, model });
        if (top.length > scanLimit + 1) top.pop();
      }
    }
    const tasks = [];
    let scanned = 0, unresolved = 0;
    for (const { key, task, botName, projectName, model } of top) {
      if (scanned === scanLimit || tasks.length === q.limit) break;
      scanned++;
      const [updated, botId, threadId] = key;
      const running = busy(botId, threadId);
      let { rows, incomplete } = running ? { rows: [], incomplete: false } : activeTail(store, threadId);
      let observed = statusOf(task, running, rows);
      let needsCheck = incomplete && observed === "idle";
      if (q.verify && needsCheck) {
        ({ rows, incomplete } = activeTail(store, threadId, 128));
        observed = statusOf(task, running, rows);
        // Re-evaluate after the wider read: a verified branch may have resolved.
        needsCheck = incomplete && observed === "idle";
      }
      const status = incomplete && observed === "idle" ? "older" : observed;
      if (status === "older") unresolved++;
      if (q.status === "issues" ? !["stopped", "interrupted", "failed"].includes(status)
          : q.status === "older" ? !needsCheck : q.status !== "all" && q.status !== status) continue;
      tasks.push({ botId, botName, threadId, title: task.title, updated, projectId: task.projectId, projectName, model,
        busy: running, status, historyRef: this.source(peer, botId, task) });
    }
    let cursor: string | undefined;
    if (scanned < top.length) {
      const body = Buffer.from(JSON.stringify(top[scanned - 1].key)).toString("base64url");
      cursor = body + "." + this.sign(peer, [scope, body]);
    }
    return { tasks, cursor, scanned, unresolved };
  }
}
