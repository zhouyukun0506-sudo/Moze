// Answer recovery protocol (506 items 20-23).
//
// The 505 send-status endpoint verifies a user's *send* request against the
// sendId ledger. This module is deliberately separate: it verifies the
// *answer* belonging to a request/turn, tracks the live partial answer so a
// read-only snapshot can return it, and guards an explicit, idempotent
// continuation. It never starts inference while answering a read.
import { createHash } from "node:crypto";
import { mkdirSync, readFileSync } from "node:fs";
import { dirname } from "node:path";

import { isStoppedTurnName, PERSON_STOPPED_TURN_NAME } from "../shared/client-cancel.ts";
import { failedTurnCause } from "../shared/failed-turn.ts";
import { writeFileAtomic } from "./atomic.ts";
import type { RuntimeEvent } from "./contracts.ts";
import type { Message } from "./store.ts";

export type AnswerRunState = "generating" | "completed" | "interrupted" | "stopped" | "unknown";

export type AnswerReason =
  | "live"
  | "terminal_ok"
  | "legacy_reply"
  | "user_stopped"
  | "client_stopped"
  | "terminal_failed"
  | "failed_turn"
  | "later_user_message"
  | "run_interrupted"
  | "no_terminal"
  | "no_evidence"
  | "missing_request";

export interface AnswerTarget {
  sendId?: string;
  messageId?: string;
  turnId?: string;
}

export interface RecoveryCapabilities {
  version: 1;
  answerStatus: true;
  snapshot: true;
  safeContinue: boolean;
  idempotentContinue: boolean;
}

export interface LiveToolCard {
  itemId: string;
  name: string;
  status: "running" | "done" | "failed";
}

export interface LiveAnswerView {
  busy: boolean;
  turnId: string | null;
  requestMessageId: string | null;
  startedAt: number | null;
  updatedAt: number;
  partialText: string;
  appliedEventIds: string[];
  toolCards: LiveToolCard[];
  ended?: "completed" | "interrupted" | "stopped";
}

export interface AnswerStatus {
  state: AnswerRunState;
  reason: AnswerReason;
  /** Server-stable provider turn id for the answer (absent when unknown). */
  runId: string | null;
  requestMessageId: string | null;
  replyMessageId: string | null;
  /** Only present when state is "completed". */
  replyText: string | null;
  /** Text already received: live partial, or the last stored answer text. */
  partialText: string;
  startedAt: number | null;
  updatedAt: number | null;
  canContinue: boolean;
  capabilities: RecoveryCapabilities;
  live: LiveAnswerView | null;
}

export function recoveryCapabilities(input: { safeContinue?: boolean; idempotentContinue?: boolean } = {}): RecoveryCapabilities {
  const idempotentContinue = input.idempotentContinue === true;
  return {
    version: 1,
    answerStatus: true,
    snapshot: true,
    safeContinue: input.safeContinue === true && idempotentContinue,
    idempotentContinue,
  };
}

const MAX_PARTIAL_CHARS = 1_000_000;
const MAX_APPLIED_IDS = 256;

function lastOf<T>(items: readonly T[], test: (item: T) => boolean): T | undefined {
  for (let i = items.length - 1; i >= 0; i -= 1) {
    const item = items[i]!;
    if (test(item)) return item;
  }
  return undefined;
}

function isUserText(message: Message): boolean {
  return message.role === "user" && message.kind === "text" && !message.peerAsk;
}

function latestBotText(messages: readonly Message[]): string {
  const row = lastOf(messages, (m) => m.role === "bot" && m.kind === "text" && typeof m.text === "string" && m.text.trim().length > 0);
  return row?.text ?? "";
}

function cloneLive(live: LiveAnswerView): LiveAnswerView {
  return {
    ...live,
    appliedEventIds: [...live.appliedEventIds],
    toolCards: live.toolCards.map((card) => ({ ...card })),
  };
}

/**
 * Decide the answer state for a request represented by sendId, messageId or
 * turnId. Pure: all evidence comes from stored rows plus the optional live
 * view. A run without a terminal row and without explicit stop/failure
 * evidence is "unknown", never guessed as interrupted.
 */
export function resolveAnswerStatus(input: {
  messages: readonly Message[];
  target?: AnswerTarget;
  live?: LiveAnswerView | null;
  threadBusy?: boolean;
  personStopped?: boolean;
  capabilities?: { safeContinue?: boolean; idempotentContinue?: boolean };
}): AnswerStatus {
  const messages = input.messages;
  const target = input.target ?? {};
  const capabilities = recoveryCapabilities(input.capabilities ?? {});
  const finish = (partial: Omit<AnswerStatus, "capabilities" | "canContinue">): AnswerStatus => ({
    ...partial,
    capabilities,
    canContinue: partial.state === "interrupted" && capabilities.safeContinue && capabilities.idempotentContinue,
  });
  const unknown = (reason: AnswerReason, extra: Partial<AnswerStatus> = {}) => finish({
    state: "unknown",
    reason,
    runId: null,
    requestMessageId: null,
    replyMessageId: null,
    replyText: null,
    partialText: "",
    startedAt: null,
    updatedAt: null,
    live: null,
    ...extra,
  });

  const sendId = typeof target.sendId === "string" && target.sendId ? target.sendId : undefined;
  const messageId = typeof target.messageId === "string" && target.messageId ? target.messageId : undefined;
  const targetTurnId = typeof target.turnId === "string" && target.turnId ? target.turnId : undefined;
  if (sendId !== undefined) {
    const matched = lastOf(messages, (m) => m.role === "user" && m.sendId === sendId);
    if (!matched) return unknown("missing_request");
  }
  if (messageId !== undefined && !lastOf(messages, (m) => m.id === messageId)) {
    if (targetTurnId === undefined) return unknown("missing_request");
  }

  let explicitTurnId = targetTurnId;
  let requestIdHint: string | undefined;
  let request: Message | undefined;
  if (sendId !== undefined) {
    request = lastOf(messages, (m) => m.role === "user" && m.sendId === sendId);
  }
  if (messageId !== undefined) {
    const byId = lastOf(messages, (m) => m.id === messageId);
    if (byId) {
      if (byId.role === "user") request = byId;
      else {
        if (!explicitTurnId && byId.turnId) explicitTurnId = byId.turnId;
        if (byId.requestMessageId) requestIdHint = byId.requestMessageId;
      }
    }
  }
  if (!request && requestIdHint) request = lastOf(messages, (m) => m.id === requestIdHint);
  if (!request && explicitTurnId) {
    const row = lastOf(messages, (m) => m.turnId === explicitTurnId && typeof m.requestMessageId === "string");
    if (row?.requestMessageId) {
      requestIdHint = row.requestMessageId;
      request = lastOf(messages, (m) => m.id === requestIdHint);
    }
  }
  if (!request && sendId === undefined && messageId === undefined && !explicitTurnId) {
    request = lastOf(messages, isUserText);
  }
  if (!request && !explicitTurnId) return unknown("missing_request");

  const requestIndex = request ? messages.findLastIndex((m) => m.id === request.id) : -1;
  const afterRequest = requestIndex >= 0 ? messages.slice(requestIndex + 1) : messages.slice();
  const nextUserIndex = afterRequest.findIndex((m) => isUserText(m));
  const segmentRows = nextUserIndex >= 0 ? afterRequest.slice(0, nextUserIndex) : afterRequest;
  const latestRequest = request !== undefined && requestIndex >= 0 && nextUserIndex < 0;

  const linkedRows = request ? messages.filter((m) => m.requestMessageId === request.id && m.id !== request.id) : [];
  const linkedTurnIds: string[] = [];
  for (const row of linkedRows) {
    if (row.turnId && !linkedTurnIds.includes(row.turnId)) linkedTurnIds.push(row.turnId);
  }

  const live = input.live ?? null;
  const liveTurnId = live?.turnId ?? null;
  const liveActive = live?.busy === true;
  const liveRequestMatch = Boolean(live && request && (
    (live.requestMessageId !== null && live.requestMessageId === request.id) ||
    (live.requestMessageId === null && liveActive && latestRequest)
  ));
  const liveTurnMatches = Boolean(live && (
    (explicitTurnId !== undefined && liveTurnId === explicitTurnId) ||
    (explicitTurnId === undefined && liveTurnId !== null && linkedTurnIds.includes(liveTurnId))
  ));
  const liveMatches = Boolean(live) && (
    liveTurnMatches ||
    (liveRequestMatch && (explicitTurnId === undefined || liveTurnId === explicitTurnId || liveTurnId === null)) ||
    (explicitTurnId === undefined && liveActive && liveTurnId === null && latestRequest)
  );
  let runId: string | null = explicitTurnId ?? (linkedTurnIds.length ? linkedTurnIds[linkedTurnIds.length - 1]! : null);
  if (explicitTurnId === undefined && liveActive && liveTurnId && (liveRequestMatch || liveTurnMatches)) {
    runId = liveTurnId;
  }
  if (runId === null && liveMatches && liveTurnId) runId = liveTurnId;

  const scopeRows = segmentRows.filter((m) => {
    if (explicitTurnId !== undefined) return m.turnId === explicitTurnId || m.turnId === undefined;
    if (runId === null) return true;
    return m.turnId === undefined || m.turnId === runId;
  });

  const liveForTarget = liveMatches ? live : null;
  const startedAt = liveForTarget?.startedAt ?? request?.at ?? null;
  const lastRow = scopeRows.length ? scopeRows[scopeRows.length - 1] : request;
  const updatedAt = liveForTarget?.updatedAt ?? lastRow?.at ?? null;
  const livePartial = liveForTarget?.partialText ?? "";

  const runRows = runId === null ? [] : segmentRows.filter((m) => m.turnId === runId);
  const runStartAt: number | undefined = runId === null || explicitTurnId !== undefined
    ? undefined
    : runRows.length
      ? runRows[0]!.at
      : liveActive && liveMatches && liveTurnId === runId
        ? (live?.startedAt ?? Number.POSITIVE_INFINITY)
        : undefined;
  const belongsToRun = (m: Message): boolean => {
    if (runId === null) return true;
    if (m.turnId === runId) return true;
    if (m.turnId !== undefined) return false;
    if (explicitTurnId !== undefined) return true;
    if (runStartAt === undefined) return true;
    return m.at >= runStartAt;
  };

  const stoppedRow = lastOf(segmentRows, (m) =>
    m.role === "bot" && m.kind === "activity" && Boolean(m.tool) && isStoppedTurnName(m.tool!.name) &&
    belongsToRun(m));
  const stoppedByPerson = stoppedRow
    ? stoppedRow.tool?.name === PERSON_STOPPED_TURN_NAME || stoppedRow.stoppedBy !== undefined
    : false;
  const liveStopped = input.personStopped === true && liveMatches && liveActive;
  if (stoppedByPerson || liveStopped) {
    return finish({
      state: "stopped",
      reason: "user_stopped",
      runId,
      requestMessageId: request?.id ?? requestIdHint ?? null,
      replyMessageId: null,
      replyText: null,
      partialText: livePartial || latestBotText(scopeRows) || latestBotText(segmentRows),
      startedAt,
      updatedAt,
      live: liveForTarget ? cloneLive(liveForTarget) : null,
    });
  }
  if (stoppedRow) {
    return finish({
      state: "interrupted",
      reason: "client_stopped",
      runId,
      requestMessageId: request?.id ?? requestIdHint ?? null,
      replyMessageId: null,
      replyText: null,
      partialText: livePartial || latestBotText(scopeRows) || latestBotText(segmentRows),
      startedAt,
      updatedAt,
      live: liveForTarget ? cloneLive(liveForTarget) : null,
    });
  }

  const terminalOk = lastOf(scopeRows, (m) =>
    m.role === "bot" && m.kind === "text" && m.turnSucceeded === true &&
    (runId === null || m.turnId === runId));
  if (terminalOk) {
    return finish({
      state: "completed",
      reason: "terminal_ok",
      runId,
      requestMessageId: request?.id ?? requestIdHint ?? terminalOk.requestMessageId ?? null,
      replyMessageId: terminalOk.id,
      replyText: terminalOk.text ?? "",
      partialText: "",
      startedAt,
      updatedAt: terminalOk.turnCompletedAt ?? terminalOk.at,
      live: null,
    });
  }

  const terminalFailed = lastOf(scopeRows, (m) =>
    m.role === "bot" && m.kind === "text" && m.turnSucceeded === false &&
    (runId === null || m.turnId === runId));
  const failedRow = lastOf(segmentRows, (m) =>
    m.role === "bot" && m.kind === "activity" && Boolean(m.tool) && failedTurnCause(m.tool!.name) !== null &&
    belongsToRun(m));

  // A live run matching this request is still generating even when an earlier
  // attempt of the same request left a failure row behind (a continuation).
  const liveGenerating = liveActive && liveMatches;
  const generating = liveGenerating ||
    (input.threadBusy === true && latestRequest && !stoppedRow && !terminalFailed && !failedRow);
  if (generating) {
    return finish({
      state: "generating",
      reason: "live",
      runId,
      requestMessageId: request?.id ?? requestIdHint ?? null,
      replyMessageId: null,
      replyText: null,
      partialText: livePartial || latestBotText(scopeRows),
      startedAt,
      updatedAt,
      live: liveForTarget ? cloneLive(liveForTarget) : null,
    });
  }

  if (terminalFailed || failedRow) {
    return finish({
      state: "interrupted",
      reason: terminalFailed ? "terminal_failed" : "failed_turn",
      runId,
      requestMessageId: request?.id ?? requestIdHint ?? null,
      replyMessageId: null,
      replyText: null,
      partialText: livePartial || latestBotText(scopeRows) || terminalFailed?.text || latestBotText(segmentRows),
      startedAt,
      updatedAt,
      live: liveForTarget ? cloneLive(liveForTarget) : null,
    });
  }

  // Messages written before turnId/requestMessageId existed: a bot text after
  // the request is all the server can attest to.
  if (explicitTurnId === undefined && runId === null && nextUserIndex < 0) {
    const legacy = lastOf(segmentRows, (m) => m.role === "bot" && m.kind === "text" && Boolean(m.text?.trim()));
    if (legacy) {
      return finish({
        state: "completed",
        reason: "legacy_reply",
        runId: legacy.turnId ?? null,
        requestMessageId: request?.id ?? null,
        replyMessageId: legacy.id,
        replyText: legacy.text ?? "",
        partialText: "",
        startedAt,
        updatedAt: legacy.at,
        live: null,
      });
    }
  }

  if (nextUserIndex >= 0) {
    return finish({
      state: "interrupted",
      reason: "later_user_message",
      runId,
      requestMessageId: request?.id ?? requestIdHint ?? null,
      replyMessageId: null,
      replyText: null,
      partialText: livePartial || latestBotText(scopeRows) || latestBotText(segmentRows),
      startedAt,
      updatedAt,
      live: liveForTarget ? cloneLive(liveForTarget) : null,
    });
  }

  if (liveForTarget?.ended === "interrupted" || liveForTarget?.ended === "stopped") {
    return finish({
      state: "interrupted",
      reason: "run_interrupted",
      runId: runId ?? liveForTarget.turnId,
      requestMessageId: request?.id ?? requestIdHint ?? null,
      replyMessageId: null,
      replyText: null,
      partialText: livePartial || latestBotText(scopeRows),
      startedAt,
      updatedAt,
      live: cloneLive(liveForTarget),
    });
  }

  return finish({
    state: "unknown",
    reason: runId === null ? "no_evidence" : "no_terminal",
    runId,
    requestMessageId: request?.id ?? requestIdHint ?? null,
    replyMessageId: null,
    replyText: null,
    partialText: livePartial || latestBotText(scopeRows),
    startedAt,
    updatedAt,
    live: liveForTarget ? cloneLive(liveForTarget) : null,
  });
}

/**
 * In-memory answer snapshot fed by runtime events. This is the authoritative
 * partial text a reconnecting client reads; it is never persisted (bodies are
 * not silently copied into a new store) and never triggers inference.
 */
export class LiveAnswerTracker {
  private readonly byThread = new Map<string, LiveAnswerView & { appliedSet: Set<string> }>();
  private readonly maxThreads: number;

  constructor(maxThreads = 64) {
    this.maxThreads = maxThreads;
  }

  onEvent(event: RuntimeEvent): void {
    const threadId = event.threadId;
    if (!threadId) return;
    const now = Date.now();
    const parseTime = (value: string | undefined): number => {
      const parsed = value ? Date.parse(value) : NaN;
      return Number.isFinite(parsed) && parsed > 0 ? parsed : now;
    };
    const prev = this.byThread.get(threadId);
    if (event.type === "turn.started") {
      if (prev && event.turnId && prev.turnId === event.turnId) return;
      const next: LiveAnswerView & { appliedSet: Set<string> } = {
        busy: true,
        turnId: event.turnId ?? null,
        requestMessageId: null,
        startedAt: parseTime(event.createdAt),
        updatedAt: now,
        partialText: "",
        appliedEventIds: [],
        toolCards: [],
        appliedSet: new Set<string>(),
      };
      this.touch(threadId, next);
      return;
    }
    if (!prev) return;
    if (event.turnId && prev.turnId && event.turnId !== prev.turnId) return;
    let dirty = false;
    const recordEvent = (): boolean => {
      if (!event.eventId) return true;
      if (prev.appliedSet.has(event.eventId)) return false;
      prev.appliedSet.add(event.eventId);
      prev.appliedEventIds.push(event.eventId);
      if (prev.appliedEventIds.length > MAX_APPLIED_IDS) {
        const oldest = prev.appliedEventIds.shift();
        if (oldest) prev.appliedSet.delete(oldest);
      }
      return true;
    };
    switch (event.type) {
      case "content.delta":
        if (event.streamKind !== "assistant_text" || !event.delta) return;
        if (prev.ended) return;
        if (!recordEvent()) return;
        prev.partialText = (prev.partialText + event.delta).slice(-MAX_PARTIAL_CHARS);
        prev.busy = true;
        dirty = true;
        break;
      case "item.completed":
        if (event.itemType === "assistant_text") {
          if (!recordEvent()) return;
          prev.partialText = event.text.slice(0, MAX_PARTIAL_CHARS);
          dirty = true;
        } else if (event.itemType === "tool") {
          const itemId = event.itemId ?? event.eventId;
          const card = prev.toolCards.find((entry) => entry.itemId === itemId);
          const status = event.ok ? "done" : "failed";
          if (card) card.status = status;
          else prev.toolCards.push({ itemId, name: "tool", status });
          dirty = true;
        }
        break;
      case "item.started":
        if (event.itemType === "tool") {
          const itemId = event.itemId ?? event.eventId;
          if (!prev.toolCards.some((entry) => entry.itemId === itemId)) {
            prev.toolCards.push({ itemId, name: event.title ?? "tool", status: "running" });
          }
          dirty = true;
        }
        break;
      case "turn.completed":
        if (!recordEvent()) return;
        prev.busy = false;
        prev.ended = event.ok && event.stopReason !== "interrupted" ? "completed" : "interrupted";
        dirty = true;
        break;
      case "runtime.error":
        if (event.terminal !== true) return;
        if (!recordEvent()) return;
        prev.busy = false;
        prev.ended = "interrupted";
        dirty = true;
        break;
      case "session.exited":
        if (!prev.busy) return;
        if (!recordEvent()) return;
        prev.busy = false;
        prev.ended = prev.ended ?? "interrupted";
        dirty = true;
        break;
      default:
        return;
    }
    if (dirty) {
      prev.updatedAt = now;
      this.touch(threadId, prev);
    }
  }

  markStopped(threadId: string): void {
    const prev = this.byThread.get(threadId);
    if (!prev) return;
    prev.busy = false;
    prev.ended = "stopped";
    prev.updatedAt = Date.now();
  }

  setRequest(threadId: string, requestMessageId: string | null): void {
    const prev = this.byThread.get(threadId);
    if (!prev || prev.requestMessageId === requestMessageId) return;
    prev.requestMessageId = requestMessageId;
  }

  view(threadId: string): LiveAnswerView | null {
    const state = this.byThread.get(threadId);
    if (!state) return null;
    const { appliedSet: _appliedSet, ...view } = state;
    return {
      ...view,
      appliedEventIds: [...state.appliedEventIds],
      toolCards: state.toolCards.map((card) => ({ ...card })),
    };
  }

  private touch(threadId: string, state: LiveAnswerView & { appliedSet: Set<string> }): void {
    this.byThread.delete(threadId);
    this.byThread.set(threadId, state);
    if (this.byThread.size <= this.maxThreads) return;
    for (const [id, entry] of this.byThread) {
      if (this.byThread.size <= this.maxThreads) break;
      if (!entry.busy) this.byThread.delete(id);
    }
  }
}

/** The server-authored instruction for a continuation turn. Clients cannot supply it. */
export const CONTINUE_ANSWER_PROMPT =
  "Continue the interrupted answer from where it stopped. Keep what was already shown to the person; do not repeat it. Finish the unfinished work and complete the answer.";

export function parseContinueId(value: unknown): string {
  if (typeof value !== "string" || !/^[A-Za-z0-9_-]{16,80}$/.test(value)) {
    throw Object.assign(new Error("continueId must be a client-generated id"), { status: 400 });
  }
  return value;
}

export function continueFingerprint(threadId: string, sourceTurnId: string, requestMessageId: string): string {
  return createHash("sha256").update(JSON.stringify([threadId, sourceTurnId, requestMessageId])).digest("hex");
}

export type ContinueReceiptState = "starting" | "started" | "unknown";

/** Identifiers and outcome only: never a prompt, body, or partial text. */
export interface ContinueReceipt {
  continueId: string;
  threadId: string;
  sourceTurnId: string;
  requestMessageId: string;
  fingerprint: string;
  state: ContinueReceiptState;
  turnId: string | null;
  createdAt: number;
  updatedAt: number;
}

export type ContinueStartResult =
  | { status: "started"; receipt: ContinueReceipt; replayed: false }
  | { status: "replayed"; receipt: ContinueReceipt; replayed: true }
  | { status: "in_progress"; receipt: ContinueReceipt }
  | { status: "already"; receipt: ContinueReceipt }
  | { status: "conflict"; existing: ContinueReceipt }
  | { status: "unknown"; receipt: ContinueReceipt }
  | { status: "unavailable"; reason: string };

function isValidReceipt(value: unknown): value is ContinueReceipt {
  if (!value || typeof value !== "object" || Array.isArray(value)) return false;
  const row = value as Record<string, unknown>;
  return typeof row.continueId === "string" && /^[A-Za-z0-9_-]{16,80}$/.test(row.continueId) &&
    typeof row.threadId === "string" && row.threadId.length > 0 && row.threadId.length <= 120 &&
    typeof row.sourceTurnId === "string" && row.sourceTurnId.length > 0 && row.sourceTurnId.length <= 200 &&
    typeof row.requestMessageId === "string" && row.requestMessageId.length > 0 && row.requestMessageId.length <= 200 &&
    typeof row.fingerprint === "string" && /^[0-9a-f]{64}$/.test(row.fingerprint) &&
    (row.state === "starting" || row.state === "started" || row.state === "unknown") &&
    (row.turnId === null || (typeof row.turnId === "string" && row.turnId.length <= 200)) &&
    typeof row.createdAt === "number" && Number.isFinite(row.createdAt) &&
    typeof row.updatedAt === "number" && Number.isFinite(row.updatedAt);
}

/**
 * Durable single-flight ledger for answer continuation. A receipt is written
 * (atomically) before the continuation turn is started, so:
 * - two devices continuing at once start at most one turn; the second gets
 *   "already" (different continueId) or the same receipt (same continueId);
 * - a retry after a lost response replays the stored turn instead of starting
 *   another; a crash between intent and outcome stays "starting"/"unknown" and
 *   is never retried blindly.
 * Without a writable file the ledger reports unreliable and callers must
 * downgrade to read-only recovery.
 */
export class ContinueReceiptLedger {
  private readonly file?: string;
  private readonly now: () => number;
  private readonly max: number;
  private readonly maxAgeMs: number;
  private readonly entries = new Map<string, ContinueReceipt>();
  private readonly inFlight = new Map<string, Promise<ContinueStartResult>>();
  private loadProblem: string | null = null;

  constructor(options: { file?: string; now?: () => number; max?: number; maxAgeMs?: number } = {}) {
    this.file = options.file;
    this.now = options.now ?? Date.now;
    this.max = options.max ?? 256;
    this.maxAgeMs = options.maxAgeMs ?? 7 * 24 * 60 * 60 * 1000;
    if (this.file) this.load();
  }

  get reliable(): boolean {
    return Boolean(this.file) && this.loadProblem === null;
  }

  get size(): number {
    return this.entries.size;
  }

  private load(): void {
    if (!this.file) return;
    let text: string;
    try {
      text = readFileSync(this.file, "utf8");
    } catch (error) {
      if ((error as NodeJS.ErrnoException | null)?.code === "ENOENT") return;
      this.loadProblem = "unreadable";
      return;
    }
    try {
      const parsed: unknown = JSON.parse(text);
      if (!parsed || typeof parsed !== "object" || Array.isArray(parsed)) throw new Error("shape");
      const record = parsed as { v?: unknown; receipts?: unknown };
      if (record.v !== 1 || !Array.isArray(record.receipts)) throw new Error("shape");
      for (const raw of record.receipts) {
        if (!isValidReceipt(raw)) throw new Error("receipt");
        this.entries.set(raw.continueId, { ...raw });
      }
    } catch {
      this.entries.clear();
      this.loadProblem = "malformed";
    }
  }

  private persist(): void {
    if (!this.file) throw new Error("continue ledger has no file");
    mkdirSync(dirname(this.file), { recursive: true });
    writeFileAtomic(this.file, JSON.stringify({ v: 1, receipts: [...this.entries.values()] }), { mode: 0o600 });
  }

  private prune(): void {
    const cutoff = this.now() - this.maxAgeMs;
    for (const [id, receipt] of this.entries) {
      if (receipt.updatedAt < cutoff && receipt.state !== "starting") this.entries.delete(id);
    }
    while (this.entries.size > this.max) {
      let removed = false;
      for (const [id, receipt] of this.entries) {
        if (receipt.state === "starting") continue;
        this.entries.delete(id);
        removed = true;
        break;
      }
      if (!removed) break;
    }
  }

  run(input: {
    continueId: string;
    threadId: string;
    sourceTurnId: string;
    requestMessageId: string;
    start: () => Promise<{ turnId: string | null }>;
  }): Promise<ContinueStartResult> {
    const key = `${input.threadId}:${input.continueId}`;
    const pending = this.inFlight.get(key);
    if (pending) {
      return pending.then((result) =>
        result.status === "started" ? { status: "replayed", receipt: result.receipt, replayed: true } : result);
    }
    if (!this.reliable) {
      return Promise.resolve({ status: "unavailable", reason: this.loadProblem ?? "no_reliable_ledger" });
    }
    this.prune();
    const fingerprint = continueFingerprint(input.threadId, input.sourceTurnId, input.requestMessageId);
    const existing = this.entries.get(input.continueId);
    if (existing) {
      if (existing.threadId !== input.threadId || existing.sourceTurnId !== input.sourceTurnId ||
          existing.requestMessageId !== input.requestMessageId || existing.fingerprint !== fingerprint) {
        return Promise.resolve({ status: "conflict", existing: { ...existing } });
      }
      if (existing.state === "started") return Promise.resolve({ status: "replayed", receipt: { ...existing }, replayed: true });
      if (existing.state === "starting") return Promise.resolve({ status: "in_progress", receipt: { ...existing } });
      return Promise.resolve({ status: "unknown", receipt: { ...existing } });
    }
    for (const receipt of this.entries.values()) {
      if (receipt.threadId === input.threadId && receipt.sourceTurnId === input.sourceTurnId) {
        const status = receipt.state === "starting" ? "in_progress" : "already";
        return Promise.resolve({ status, receipt: { ...receipt } });
      }
    }
    const now = this.now();
    const receipt: ContinueReceipt = {
      continueId: input.continueId,
      threadId: input.threadId,
      sourceTurnId: input.sourceTurnId,
      requestMessageId: input.requestMessageId,
      fingerprint,
      state: "starting",
      turnId: null,
      createdAt: now,
      updatedAt: now,
    };
    this.entries.set(input.continueId, receipt);
    try {
      this.persist();
    } catch {
      this.entries.delete(input.continueId);
      return Promise.resolve({ status: "unavailable", reason: "ledger_write_failed" });
    }
    const work = Promise.resolve().then(async (): Promise<ContinueStartResult> => {
      try {
        const outcome = await input.start();
        receipt.turnId = outcome.turnId ?? null;
        receipt.state = "started";
        receipt.updatedAt = this.now();
        try {
          this.persist();
        } catch {
          receipt.state = "unknown";
          return { status: "unknown", receipt: { ...receipt } };
        }
        return { status: "started", receipt: receipt, replayed: false };
      } catch (error) {
        const status = (error as { status?: unknown } | null)?.status;
        if (typeof status === "number" && [400, 403, 404, 409, 422].includes(status)) {
          this.entries.delete(input.continueId);
          try {
            this.persist();
          } catch {
            // The in-memory removal still stops a second start in this process.
          }
          throw error;
        }
        receipt.state = "unknown";
        receipt.updatedAt = this.now();
        try {
          this.persist();
        } catch {
          // Fail closed in memory too: "unknown" is never auto-retried.
        }
        return { status: "unknown", receipt: { ...receipt } };
      } finally {
        this.inFlight.delete(key);
      }
    });
    this.inFlight.set(key, work);
    return work;
  }
}
