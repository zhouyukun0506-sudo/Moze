// Companion can only propose plain text. Appending to a pre-existing human
// draft requires an independent local owner decision on the exact preview.
// Neither operation dispatches a chat turn, tool, agent, file path or command.
import { createHash, randomUUID } from "node:crypto";
import { readFileSync } from "node:fs";
import type { IncomingMessage } from "node:http";
import { join } from "node:path";
import { z } from "zod";
import { writeFileAtomic } from "./atomic.ts";
import type { MozeBoards } from "./moze-boards.ts";
import { ownerOrAdmin, type RequestAuth } from "./request-auth.ts";

const id = z.string().regex(/^[\w-]{1,160}$/);
const digest = z.string().regex(/^[a-f0-9]{64}$/);
const revision = z.number().int().nonnegative();
const binding = z.object({
  protocol: z.literal(1), workspaceId: id, targetId: id, device: digest, attempt: id.optional(),
  botId: id, threadId: id, leaf: id, boardId: id, blockId: id, boardRevision: revision, version: revision,
}).strict();
const common = { botId: id, threadId: id, binding, receipt: digest };
export const draftActions = [
  z.object({ action: z.literal("draftReconcile"), botId: id, threadId: id, receipt: digest,
    proof: digest, observed: z.enum(["saved", "notWritten"]) }).strict(),
  z.object({ action: z.literal("draftAbandon"), botId: id, threadId: id, receipt: digest, proof: digest.optional(),
    confirm: z.literal(true), reason: z.string().trim().min(1).max(200).optional() }).strict(),
  z.object({ action: z.literal("draftPropose"), ...common, text: z.string().trim().min(1).max(1600) }).strict(),
  z.object({ action: z.literal("draftDecision"), ...common, proposal: digest, approve: z.boolean() }).strict(),
] as const;
type Action = z.infer<(typeof draftActions)[number]>;
type Binding = z.infer<typeof binding>;
type Task = { botId: string; threadId: string; leaf?: string; eligible: boolean };
type Pending = { binding: Binding; receipt: string; proposal: string; text: string; expires: number };
const pendingRecord = z.object({
  binding, receipt: digest, proposal: digest, text: z.string().min(1).max(1600), expires: revision,
}).strict();
const pendingLedger = z.object({
  version: z.literal(1),
  pending: z.array(pendingRecord).max(64),
  offers: z.array(z.object({ key: digest, attempt: id }).strict()).max(512).optional(),
}).strict();
const record = z.object({
  binding, receipt: digest, proposal: digest, outcome: z.enum(["unknown", "saved", "declined", "abandoned"]), at: revision,
  before: digest.optional(), after: digest.optional(), notWritten: z.boolean().optional(), reason: z.string().max(200).optional(),
}).strict();
type Receipt = z.infer<typeof record>;
const ledger = z.object({ workspaceId: id, entries: z.array(record).max(1024) }).strict();
export type Peer = { origin: "companion" | "host" | "local"; device?: string; verifiedCompanion?: boolean };
const hash = (value: unknown) => createHash("sha256").update(JSON.stringify(value)).digest("hex");
function fail(message: string, status = 409): never { throw Object.assign(new Error(message), { status }); }

export function draftPeer(auth: RequestAuth, req: IncomingMessage): Peer {
  const verified = auth.kind === "loopback" ? auth.companionDevice : undefined;
  const headers = req.headers ?? {};
  if (verified || headers["x-openmausbot-companion"] !== undefined) {
    // Standalone Companion replaces this header with the paired registry id.
    // A header alone can NEVER grant local approval or a board write.
    const device = verified ?? headers["x-openmausbot-companion-device"];
    return { origin: "companion", verifiedCompanion: !!verified, device: auth.kind === "loopback" && ownerOrAdmin(auth) &&
      typeof device === "string" && /^[\w-]{1,128}$/.test(device) ? device : undefined };
  }
  const local = ["127.0.0.1", "::1", "::ffff:127.0.0.1"].includes(req.socket?.remoteAddress ?? "");
  return local && auth.kind === "session" && auth.via === "bearer" && ownerOrAdmin(auth) &&
    auth.session.label === "Moze local desktop" ? { origin: "host" } : { origin: "local" };
}

export class DraftHandoff {
  private readonly file: string;
  private readonly pendingFile: string;
  private readonly boards?: MozeBoards;
  private readonly targetId = randomUUID(); // an offer is invalid after a host restart
  private state: z.infer<typeof ledger> = { workspaceId: randomUUID(), entries: [] };
  private readonly pending = new Map<string, Pending>();
  // Offer nonces prevent stale approvals, including a resubmission after expiry.
  private readonly offers = new Map<string, string>();
  private offersChanged = false;
  private readonly changed = new Map<string, number>();
  private touch(b: Binding) {
    const task = JSON.stringify([b.botId, b.threadId]);
    this.changed.set(task, (this.changed.get(task) ?? 0) + 1);
  }
  stamp(t: Pick<Task,"botId"|"threadId">) {
    if (!this.boards) return "";
    this.prune();
    return hash([this.targetId, this.changed.get(JSON.stringify([t.botId, t.threadId])) ?? 0]);
  }
  private base(b: Binding) { const {attempt: _, ...scope} = b; return hash(scope); }
  private issue(b: Binding) {
    const key = this.base(b);
    let attempt = this.offers.get(key);
    if (!attempt) {
      if (this.offers.size >= 512) {
        const active = new Set([...this.pending.values()].map(p => this.base(p.binding)));
        const oldest = [...this.offers.keys()].find(k => !active.has(k));
        if (oldest) this.offers.delete(oldest);
      }
      attempt = randomUUID();
      this.offers.set(key, attempt);
      this.offersChanged = true;
    }
    return binding.parse({ ...b, attempt });
  }
  reviewTasks(peer: Peer) {
    if (peer.origin !== "host" || this.unavailable) return [];
    this.prune();
    const result = new Map<string, {botId:string;threadId:string;unknown:boolean;expires?:number}>();
    for (const p of this.pending.values()) {
      const {botId,threadId} = p.binding;
      result.set(JSON.stringify([botId,threadId]), {botId,threadId,unknown:false,expires:p.expires});
    }
    for (const row of this.state.entries) if (row.outcome === "unknown") {
      const {botId,threadId} = row.binding;
      result.set(JSON.stringify([botId,threadId]), {botId,threadId,unknown:true});
    }
    return [...result.values()];
  }
  private unavailable = false;

  constructor(directory: string, boards?: MozeBoards) {
    this.file = join(directory, "moze-draft-receipts.json");
    this.pendingFile = join(directory, "moze-draft-pending.json");
    this.boards = boards;
    if (!boards) return;
    try {
      this.state = ledger.parse(JSON.parse(readFileSync(this.file, "utf8")));
    } catch (error) {
      if ((error as NodeJS.ErrnoException).code !== "ENOENT") this.unavailable = true;
      else {
        try { this.persist(this.state.entries); } catch { this.unavailable = true; }
      }
    }
    if (!this.unavailable) this.loadPending();
  }
  private loadPending() {
    let stored: z.infer<typeof pendingLedger>;
    try {
      stored = pendingLedger.parse(JSON.parse(readFileSync(this.pendingFile, "utf8")));
    } catch (error) {
      if ((error as NodeJS.ErrnoException).code !== "ENOENT") this.unavailable = true;
      return;
    }
    for (const offer of stored.offers ?? []) this.offers.set(offer.key, offer.attempt);
    const now = Date.now();
    let changed = false;
    for (const row of stored.pending) {
      if (row.expires <= now || row.binding.workspaceId !== this.state.workspaceId) {
        changed = true;
        continue;
      }
      // Pending proposals survive a restart, but old grant attempts never do:
      // re-issue them against the new host target so stale receipts stay invalid.
      const fresh = this.issue(binding.parse({ ...row.binding, targetId: this.targetId }));
      const receipt = hash(fresh);
      if (this.pending.has(receipt)) continue;
      this.pending.set(receipt, { binding: fresh, receipt, proposal: hash([receipt, row.text]), text: row.text, expires: row.expires });
      changed = true;
    }
    if (changed || this.offersChanged) {
      try { this.savePending(); } catch { this.unavailable = true; }
    }
  }
  private persist(entries: Receipt[]) {
    const next = { workspaceId: this.state.workspaceId, entries };
    writeFileAtomic(this.file, JSON.stringify(next), { mode: 0o600 });
    this.state = next;
  }
  private savePending() {
    const next = pendingLedger.parse({
      version: 1,
      pending: [...this.pending.values()],
      offers: [...this.offers.entries()].map(([key, attempt]) => ({ key, attempt })),
    });
    writeFileAtomic(this.pendingFile, JSON.stringify(next), { mode: 0o600 });
    this.offersChanged = false;
  }
  private save(row: Receipt) {
    const rest = this.state.entries.filter((entry) => entry.receipt !== row.receipt);
    if (rest.length >= 1024) {
      const removable = rest.findIndex((entry) => entry.outcome !== "unknown");
      if (removable === -1) fail("请在原设备核对未确认的草稿。");
      rest.splice(removable, 1);
    }
    this.persist([...rest, row]);
  }
  private device(peer: Peer) { return peer.device ? hash([this.state.workspaceId, peer.device]) : undefined; }
  private current(t: Task, b: Binding) {
    if (!this.boards || this.unavailable || !t.eligible || t.leaf !== b.leaf || t.threadId !== b.threadId ||
        t.botId !== b.botId || b.workspaceId !== this.state.workspaceId || b.targetId !== this.targetId)
      fail("任务或设备已变化，请刷新。");
    const board = this.boards.get(b.boardId);
    const block = board.blocks.find((entry) => entry.id === b.blockId);
    if (board.threadId !== t.threadId || board.revision !== b.boardRevision || !block || block.version !== b.version ||
        block.author !== "person" || (block.sourceThreadId && block.sourceThreadId !== t.threadId) ||
        (block.type !== "markdown" && block.type !== "note")) fail("请在原设备重新核对草稿。");
    return block;
  }
  private sameTask(t: Task, b: Binding) { return b.botId === t.botId && b.threadId === t.threadId; }
  private prune() {
    let changed = false;
    for (const [key, row] of this.pending) if (row.expires <= Date.now()) {
      this.pending.delete(key);
      this.offers.delete(this.base(row.binding));
      this.touch(row.binding);
      changed = true;
    }
    if (changed) {
      try { this.savePending(); } catch {}
    }
  }
  // Recovery only reconciles a receipt. No caller can request a write here.
  // An old journal lacking either digest stays locked rather than guessing.
  private observation(t: Task, row: Receipt) {
    const b = row.binding;
    if (!this.boards || !t.eligible || this.unavailable || row.outcome !== "unknown" ||
        !this.sameTask(t,b) || b.workspaceId !== this.state.workspaceId || !row.before || !row.after) return;
    try {
      const board = this.boards.get(b.boardId);
      const block = board.blocks.find(item => item.id === b.blockId);
      if (!block || board.threadId !== t.threadId || block.author !== "person" ||
          (block.sourceThreadId && block.sourceThreadId !== t.threadId) ||
          (block.type !== "note" && block.type !== "markdown")) return;
      const value = hash([block.title, block.type, block.content.markdown]);
      const observed = block.version === b.version + 1 && board.revision === b.boardRevision + 1 && row.after === value
        ? "saved" : block.version === b.version && board.revision === b.boardRevision && row.before === value
          ? "notWritten" : undefined;
      if (!observed) return;
      return { receipt: row.receipt, observed, title: board.title + " / " + block.title, version: block.version,
        excerpt: block.content.markdown.slice(-240),
        proof: hash([this.targetId, row.receipt, t.leaf, board.revision, value, observed]) };
    } catch { return; }
  }
  snapshot(t: Task, peer: Peer) {
    this.prune();
    const device = this.device(peer);
    const source = this.boards ? { origin: peer.origin, workspaceId: this.state.workspaceId, targetId: this.targetId }
      : { origin: peer.origin };
    const empty = { handoffSource: source, draftHandoff: undefined };
    if (!this.boards || this.unavailable || (peer.origin !== "host" && !(peer.origin === "companion" && device))) return empty;
    const visible = (b: Binding) => this.sameTask(t, b) && (peer.origin === "host" || device === b.device);
    const entries = this.state.entries.filter((entry) => this.sameTask(t, entry.binding));
    // Uncertain writes freeze this task even for another phone or a newer branch.
    const unknown = entries.some((entry) => entry.outcome === "unknown");
    const last = entries.findLast((entry) => visible(entry.binding));
    const drafts: Array<{ title: string; binding: Binding; receipt: string; proposal?: string; text?: string }> = [];
    if (t.eligible && t.leaf && !unknown) {
      for (const board of this.boards.list()) {
        if (board.threadId !== t.threadId) continue;
        for (const block of board.blocks) {
          if (block.author !== "person" || (block.sourceThreadId && block.sourceThreadId !== t.threadId) ||
              (block.type !== "note" && block.type !== "markdown")) continue;
          const title = board.title + " / " + block.title;
          for (const pending of this.pending.values()) {
            const b = pending.binding;
            if (b.targetId === this.targetId && b.workspaceId === this.state.workspaceId &&
                visible(b) && b.boardId === board.id && b.blockId === block.id && b.boardRevision === board.revision &&
                b.version === block.version && b.leaf === t.leaf) drafts.push({ title, ...pending });
          }
          if (device && peer.origin === "companion") {
            const b = this.issue(binding.parse({ protocol: 1, workspaceId: this.state.workspaceId, targetId: this.targetId, device, botId: t.botId, threadId: t.threadId,
              leaf: t.leaf, boardId: board.id, blockId: block.id, boardRevision: board.revision, version: block.version }));
            const receipt = hash(b);
            if (!this.pending.has(receipt) && !entries.some((item) => item.receipt === receipt)) drafts.push({ title, binding: b, receipt });
          }
          if (drafts.length >= 12) break;
        }
        if (drafts.length >= 12) break;
      }
    }
    if (this.offersChanged) {
      try { this.savePending(); } catch {}
    }
    const unresolved = entries.find(row => row.outcome === "unknown");
    return { handoffSource: source, draftHandoff: { protocol: 1, drafts, unknown, now: Date.now(),
      ...(peer.origin === "host" && unresolved ? { reconcile: this.observation(t, unresolved) } : {}),
      last: last && { receipt: last.receipt, outcome: last.notWritten ? "notWritten" : last.outcome, at: last.at } } };
  }
  handle(t: Task, peer: Peer, a: Action) {
    this.prune();
    if (a.action === "draftAbandon") {
      if (peer.origin !== "host") fail("请在原 Mac 核对。", 403);
      if (a.confirm !== true) fail("请确认放弃未确认的草稿。", 400);
      if (this.unavailable) fail("草稿记录不可用。", 503);
      const row = this.state.entries.find((item) => item.receipt === a.receipt);
      if (!row) fail("未找到要放弃的草稿记录。", 404);
      if (!this.sameTask(t, row.binding) || row.binding.workspaceId !== this.state.workspaceId)
        fail("草稿记录不属于当前任务。", 403);
      if (row.outcome !== "unknown") fail("草稿结果已确认，无需放弃。");
      // Explicit host acknowledgement of an unknown receipt: mark it abandoned
      // for audit and unfreeze the task. No board write or replay is attempted.
      this.save({ ...row, outcome: "abandoned", reason: a.reason ?? "abandoned by host", at: Date.now() });
      this.touch(row.binding);
      return { receipt: a.receipt, outcome: "abandoned" };
    }
    if (a.action === "draftReconcile") {
      if (peer.origin !== "host") fail("请在原 Mac 核对。", 403);
      const row = this.state.entries.find(item => item.receipt === a.receipt);
      const actual = row && this.observation(t, row);
      if (!row || !actual || actual.proof !== a.proof || actual.observed !== a.observed)
        fail("草稿或核对凭据已改变，请刷新。");
      this.save({ ...row, outcome: a.observed === "saved" ? "saved" : "declined",
        notWritten: a.observed === "notWritten", at: Date.now() });
      this.touch(row.binding);
      return { receipt: a.receipt, outcome: a.observed };
    }
    const b = a.binding;
    const phone = a.action === "draftPropose";
    if (!this.boards || this.unavailable || (phone ? peer.origin !== "companion" || this.device(peer) !== b.device :
        peer.origin !== "host") || !this.sameTask(t, b) || b.workspaceId !== this.state.workspaceId || a.receipt !== hash(b))
      fail("请在已授权的原设备确认。", 403);
    const proposal = phone ? hash([a.receipt, a.text]) : a.proposal;
    const prior = this.state.entries.find((item) => item.receipt === a.receipt);
    if (prior) {
      if (prior.proposal !== proposal) fail("申请已变更，请重新确认。");
      return { receipt: prior.receipt, outcome: prior.outcome };
    }
    if (this.state.entries.some((item) => item.outcome === "unknown" && this.sameTask(t, item.binding))) fail("写入结果未知，请到原设备核实。");
    if (!b.attempt || this.offers.get(this.base(b)) !== b.attempt) fail("申请已更新，请重新提交。");
    const block = this.current(t, b);
    const pending = this.pending.get(a.receipt);
    if (phone) {
      if (pending && pending.proposal !== proposal) fail("已有待确认的申请。");
      if (!pending) {
        if (this.pending.size >= 64) fail("待确认草稿过多，请稍后重试。");
        if (block.content.markdown.length + a.text.length + 2 > 48_000) fail("草稿已超过长度限制。");
        this.touch(b);
        this.pending.set(a.receipt, { binding: b, receipt: a.receipt, proposal, text: a.text, expires: Date.now() + 600_000 });
        try { this.savePending(); } catch {
          this.pending.delete(a.receipt);
          fail("草稿申请无法保存，请稍后重试。", 503);
        }
      }
      return { receipt: a.receipt, outcome: "pending" };
    }
    if (!pending || pending.proposal !== proposal) fail("申请不存在或已过期。");
    const row: Receipt = { binding: b, receipt: a.receipt, proposal, outcome: a.approve ? "unknown" : "declined", at: Date.now(),
      ...(a.approve ? { before: hash([block.title, block.type, block.content.markdown]),
        after: hash([block.title, block.type, block.content.markdown + "\n\n" + pending.text]) } : {}) };
    // Write-ahead barrier: on a crash or a missing acknowledgement never replay.
    this.save(row);
    this.pending.delete(a.receipt);
    this.offers.delete(this.base(b));
    this.offersChanged = true;
    this.touch(b);
    this.savePending();
    if (a.approve) {
      try {
        const saved = this.boards.put(b.boardId, b.blockId, {
          title: block.title, type: block.type, content: { markdown: block.content.markdown + "\n\n" + pending.text },
        }, { author: "person" }, b.version);
        if (saved.version !== b.version + 1) fail("版本未知。");
        this.save({ ...row, outcome: "saved" });
        return { receipt: row.receipt, outcome: "saved" };
      } catch { return { receipt: row.receipt, outcome: "unknown" }; }
    }
    return { receipt: row.receipt, outcome: row.outcome };
  }
}
