import type { GroupTask as GroupTaskRecord } from "../shared/wire.ts";
import { newId } from "./contracts.ts";
import * as mdb from "./message-db.ts";
import type { BotRecord, Message, TaskRecord } from "./store.ts";
import { buildTask, isIncognitoExpired, isIncognitoTask } from "./task-record.ts";
import { titleFromMessage } from "./thread-title.ts";
import type { ApprovalMode } from "../shared/approval-mode.ts";

function isSettledForkAnchor(message: Message): boolean {
  if (message.kind !== "text") return false;
  if (message.role !== "user" && message.role !== "bot") return false;
  if (message.requestPending === true) return false;
  if (message.role === "bot" && message.turnId !== undefined && message.turnTerminal === false) return false;
  return true;
}

function isCompletedHistoryRow(message: Message): boolean {
  if (message.requestPending === true) return false;
  if (message.kind === "activity") {
    if (message.tool?.ok === undefined) return false;
    if (message.tool.rescue && !message.tool.rescue.settled && !message.tool.rescue.over) return false;
  }
  if (message.kind === "goal.run" && message.goalRun?.status === "working") return false;
  if (message.kind === "routine.run" && message.routineRun?.status === "running") return false;
  if (message.kind === "burst" && (message.burst?.phase === "running" || message.burst?.phase === "merging")) return false;
  return true;
}

export function forkHistoryStatus(path: Message[], sourceMessageId: string | undefined):
  | { ok: true; history: Message[]; messageId: string }
  | { ok: false; reason: "not_found" | "not_settled" } {
  if (sourceMessageId !== undefined) {
    const anchor = path.findLastIndex((message) => message.id === sourceMessageId);
    if (anchor < 0) return { ok: false, reason: "not_found" };
    if (!isSettledForkAnchor(path[anchor]!)) return { ok: false, reason: "not_settled" };
    const history = structuredClone(path.slice(0, anchor + 1)).filter((item) => item.id === sourceMessageId || isCompletedHistoryRow(item));
    return { ok: true, history, messageId: path[anchor]!.id };
  }
  const anchor = path.findLastIndex(isSettledForkAnchor);
  if (anchor < 0) return { ok: false, reason: "not_found" };
  const targetId = path[anchor]!.id;
  const history = structuredClone(path.slice(0, anchor + 1)).filter((item) => item.id === targetId || isCompletedHistoryRow(item));
  return { ok: true, history, messageId: targetId };
}

function forkHistory(path: Message[], sourceMessageId: string | undefined) {
  const res = forkHistoryStatus(path, sourceMessageId);
  return res.ok ? { history: res.history, messageId: res.messageId } : null;
}

function resolveForkTitle(explicitTitle: string | undefined, fallbackText: string): string {
  const cleaned = explicitTitle?.trim().slice(0, 80);
  return cleaned || titleFromMessage(fallbackText);
}

function registerImportedFork<T extends { threadId: string }>(task: T, history: Message[], messageId: string,
  register: (task: T) => void, options?: { skipFts?: boolean; incognito?: boolean }): void {
  mdb.importThread(task.threadId, history, messageId, undefined, options);
  try {
    register(task);
  } catch (error) {
    try { mdb.deleteThread(task.threadId); } catch (cleanupError) {
      throw new AggregateError([error, cleanupError], "could not roll back the imported fork");
    }
    throw error;
  }
}

export function createGroupFork(source: GroupTaskRecord, path: Message[], sourceMessageId: string | undefined,
  register: (task: GroupTaskRecord) => void, options?: { title?: string }): GroupTaskRecord | null {
  const fork = forkHistory(path, sourceMessageId);
  if (!fork) return null;
  const { history, messageId } = fork;
  const createdAt = Date.now();
  const task: GroupTaskRecord = {
    threadId: newId(),
    title: resolveForkTitle(options?.title, history.at(-1)?.text ?? ""),
    createdAt,
    updatedAt: createdAt,
    origin: { threadId: source.threadId, messageId },
    lastReadMessageId: messageId,
    ...(source.pinnedCwd !== undefined ? { pinnedCwd: source.pinnedCwd } : {}),
  };
  registerImportedFork(task, history, messageId, register);
  return task;
}

export function createBotFork(bot: BotRecord, source: TaskRecord, path: Message[], sourceMessageId: string | undefined,
  approval: { mode: ApprovalMode; alwaysAllow: string[] },
  register: (task: TaskRecord) => void, options?: { title?: string }): TaskRecord | null {
  const sourceIncognito = isIncognitoTask(source);
  if (sourceIncognito && isIncognitoExpired(source)) return null;
  const fork = forkHistory(path, sourceMessageId);
  if (!fork) return null;
  const { history, messageId } = fork;
  const task = buildTask(bot, resolveForkTitle(options?.title, history.at(-1)?.text ?? ""), source.projectId, undefined,
    undefined, source.modelSelection, source.cwd, sourceIncognito ? structuredClone(source.incognito) : undefined);
  // A fork starts with the source's effective permissions, including an Ask mask for an unconfirmed grant.
  task.approvalMode = approval.mode;
  task.autoApprove = approval.mode === "auto";
  task.alwaysAllow = structuredClone(approval.alwaysAllow);
  task.outside = source.outside;
  task.botApi = source.botApi;
  if (source.botApiAsOwner) task.botApiAsOwner = true;
  if (source.surface && source.surfaceSource !== "auto") {
    task.surface = source.surface;
    if (source.surfaceSource) task.surfaceSource = source.surfaceSource;
  }
  task.origin = { threadId: source.threadId, messageId };
  task.lastReadMessageId = messageId;
  registerImportedFork(task, history, messageId, register, sourceIncognito ? { skipFts: true, incognito: true } : undefined);
  return task;
}
