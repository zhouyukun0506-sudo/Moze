// Pull-only receipts: a paired owner's explicit watch never requests a push,
// a chat replay or a file. No local Android notification permission is used.
import { randomUUID, createHash } from "node:crypto";
import { readFileSync } from "node:fs";
import { z } from "zod";
import { botOwner } from "../shared/bot-owner.ts";
import { writeFileAtomic } from "./atomic.ts";
import type { Store } from "./store.ts";
import type { Peer } from "./moze-draft-handoff.ts";

const id = z.string().regex(/^[\w-]{1,160}$/);
const hash = z.string().regex(/^[a-f0-9]{64}$/);
const watch = z.object({ botId: id, threadId: id, device: hash, channel: id }).strict();
const receipt = z.object({ id: hash, channel: id, read: z.boolean(), success: z.boolean(), at: z.number().int().positive() }).strict();
const state = z.object({
  version: z.literal(1),
  revision: z.number().int().nonnegative(),
  watches: z.array(watch).max(256),
  pending: z.array(receipt).max(256 * 512),
  seen: z.array(hash).max(4096),
  gaps: z.array(id).max(256).optional(),
}).strict();
export const pairedWatch = z.object({
  action: z.literal("pairedWatch"), botId: id, threadId: id, binding: hash, enabled: z.boolean(),
}).strict();

type State = z.infer<typeof state>;
type Scope = { botId: string; threadId: string };
type Watch = z.infer<typeof watch>;
const digest = (value: unknown) => createHash("sha256").update(JSON.stringify(value)).digest("hex");
const matches = (a: Scope, b: Scope) => a.botId === b.botId && a.threadId === b.threadId;
function fail(status: number, message: string): never {
  throw Object.assign(new Error(message), { status });
}
function owned(store: Store, scope: Scope): boolean {
  const bot = store.bots.find((b) => b.id === scope.botId);
  if (!bot || bot.hidden || botOwner(bot)) return false;
  const t = store.taskByThread(bot.id, scope.threadId);
  return !!t && t.threadId === scope.threadId && !t.archivedAt && !t.outside && !t.botApi && !t.botApiAsOwner &&
    !t.shared && !t.sharedWith && !t.sharedChat && !t.private && !t.askedBy && !t.openedBy && !t.routineRunId;
}
function key(peer: Peer): string | undefined {
  if (peer.origin !== "companion" || !peer.verifiedCompanion || !peer.device) return;
  return digest(["moze-inbox-1", peer.device]);
}

export class PairedNotices {
  private readonly file: string;
  private readonly epoch = randomUUID();
  private data: State = { version: 1, revision: 0, watches: [], pending: [], seen: [] };
  private unavailable = false;
  private failed = new Set<string>();
  private readonly gapFile: string;
  constructor(file: string) {
    this.file = file;
    this.gapFile = file + ".gaps";
    try { this.failed = new Set(z.array(id).max(256).parse(JSON.parse(readFileSync(this.gapFile, "utf8")))); }
    catch (error) { if ((error as NodeJS.ErrnoException).code !== "ENOENT") this.unavailable = true; }
    try {
      this.data = state.parse(JSON.parse(readFileSync(file, "utf8")));
    } catch (error) {
      if ((error as NodeJS.ErrnoException).code !== "ENOENT") this.unavailable = true;
    }
  }

  private save(next: State) {
    if (this.unavailable) fail(503, "Task updates unavailable");
    try {
      writeFileAtomic(this.file, JSON.stringify(next), { mode: 0o600 });
      this.data = next;
    } catch {
      fail(503, "Task updates unavailable");
    }
  }

  private binding(device: string, scope: Scope) {
    return digest([this.epoch, this.data.revision, device, scope.botId, scope.threadId]);
  }

  controls(store: Store, peer: Peer, scope: Scope) {
    const device = key(peer);
    if (!device || this.unavailable || !owned(store, scope)) return { canWatch: false, watched: false };
    return {
      canWatch: true,
      watched: this.data.watches.some((w) => w.device === device && matches(w, scope)),
      pairedWatchBinding: this.binding(device, scope),
    };
  }

  change(store: Store, peer: Peer, a: z.infer<typeof pairedWatch>) {
    const device = key(peer);
    if (!device || !owned(store, a)) fail(403, "Verified owner device required");
    if (this.binding(device, a) !== a.binding) fail(409, "Task or device changed. Refresh.");
    const previous = this.data.watches.find((w) => w.device === device && matches(w, a));
    if (!!previous === a.enabled) return { watched: a.enabled };
    const watches = this.data.watches.filter((w) => w !== previous);
    if (a.enabled) {
      if (watches.length >= 256) fail(409, "Too many watched tasks");
      watches.push({ botId: a.botId, threadId: a.threadId, device, channel: randomUUID() });
    }
    this.save({ ...this.data, revision: this.data.revision + 1, watches,
      pending: this.data.pending.filter((n) => n.channel !== previous?.channel),
      gaps: this.data.gaps?.filter(c => c !== previous?.channel) });
    if (previous && this.failed.delete(previous.channel)) this.persistGap();
    return { watched: a.enabled };
  }

  record(store: Store, scope: Scope, turnId: string, success: boolean) {
    const watches = this.data.watches.filter((w) => matches(w, scope));
    if (!watches.length || !turnId || !owned(store, scope)) return;
    const turn = digest([scope.botId, scope.threadId, turnId]);
    if (this.data.seen.includes(turn)) return;
    const at = Date.now();
    const rows = watches.map(({ channel }) => ({ id: digest([channel, turn]), channel, read: false, success, at }));
    const all = [...rows, ...this.data.pending];
    const devices = new Map(this.data.watches.map(w => [w.channel, w.device]));
    const count = new Map<string,number>();
    const gaps = new Set(this.data.gaps ?? []);
    const keep = new Set<string>();
    // Preserve each device's newest unread notices before retaining read dedup receipts.
    for (const read of [false, true]) for (const n of all) {
      const device = devices.get(n.channel);
      if (!device || n.read !== read || keep.has(n.id)) continue;
      const used = count.get(device) ?? 0;
      if (used >= 512) { if (!n.read) gaps.add(n.channel); continue; }
      count.set(device, used + 1);
      keep.add(n.id);
    }
    const pending = all.filter(row => keep.delete(row.id));
    try {
      this.save({ ...this.data, seen:[turn, ...this.data.seen].slice(0,4096), pending, gaps:[...gaps] });
    } catch (error) {
      for (const w of watches) this.failed.add(w.channel);
      this.persistGap();
      throw error;
    }
    // A later durable save for the channel replaces its failed-write marker with
    // real state; overflow gaps in data.gaps remain until the watch is removed.
    let healed = false;
    for (const w of watches) if (this.failed.delete(w.channel)) healed = true;
    if (healed) this.persistGap();
  }

  private persistGap() {
    // A separate marker contains only channel nonces. If the filesystem is
    // completely unavailable the in-memory warning remains until restart.
    try { writeFileAtomic(this.gapFile, JSON.stringify([...this.failed]), { mode: 0o600 }); } catch {}
  }

  hasGap(store: Store, peer: Peer) {
    const device = key(peer);
    if (!device) return false;
    const gaps = new Set([...(this.data.gaps ?? []), ...this.failed]);
    return this.data.watches.some(w => w.device === device && gaps.has(w.channel) && owned(store, w));
  }

  matchTurn(store: Store, peer: Peer, scope: Scope, id: string) {
    const device = key(peer);
    if (!device || this.unavailable || !owned(store,scope)) return;
    const w = this.data.watches.find(row => row.device === device && matches(row,scope));
    const n = w && this.data.pending.find(row => row.channel === w.channel && row.id === id);
    if (w && n) return (turn: string, success: boolean) => success === n.success &&
      digest([w.channel, digest([scope.botId,scope.threadId,turn])]) === id;
  }

  // A bounded visibility index for off-page receipts, never a source of authority.
  // pending() checks ownership again before returning any status or ID.
  scopeKeys(peer: Peer): Set<string> {
    const device = key(peer);
    return new Set(!device || this.unavailable ? [] : this.data.watches
      .filter(w => w.device === device).map(w => JSON.stringify([w.botId, w.threadId])));
  }

  pending(store: Store, peer: Peer, tasks: Scope[]) {
    const device = key(peer);
    if (!device) return [];
    if (this.unavailable) return null;
    const visible = new Set(tasks.map((t) => JSON.stringify([t.botId, t.threadId])));
    const watches = new Map<string, Watch>();
    for (const w of this.data.watches) {
      if (w.device === device && visible.has(JSON.stringify([w.botId, w.threadId])) && owned(store, w)) {
        watches.set(w.channel, w);
      }
    }
    return this.data.pending.flatMap(({ channel, id, success, at, read }) => {
      if (read) return [];
      const w = watches.get(channel);
      return w ? [{ id, success, at, botId: w.botId, threadId: w.threadId }] : [];
    });
  }

  read(store: Store, peer: Peer, input: Scope & { id: string }) {
    const device = key(peer);
    if (!device || !owned(store, input)) fail(403, "Verified owner device required");
    const w = this.data.watches.find((w) => w.device === device && matches(w, input));
    const row = this.data.pending.find((r) => r.channel === w?.channel && r.id === input.id);
    if (!row) fail(404, "No such notice");
    if (!row.read) {
      this.save({ ...this.data, pending: this.data.pending.map((r) => r === row ? { ...r, read: true } : r) });
      if (w && this.failed.delete(w.channel)) this.persistGap();
    }
    return { id: row.id, read: true };
  }
}
