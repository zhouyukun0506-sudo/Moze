import { approvalModeFor, type ApprovalMode } from "../shared/approval-mode.ts";
import { sameModelSelection } from "../shared/thread-model.ts";
import type { TaskOpenedBy, ThreadIncognito } from "../shared/wire.ts";
import { newId, type ModelSelection } from "./contracts.ts";
import { mainThread } from "./main-thread.ts";
import type { BotRecord, TaskRecord } from "./store.ts";

export const UNTITLED_THREAD = "New thread";
const TASK_TITLE_MAX = 80;

export function threadTitleFrom(title?: string): string {
  return title?.trim().slice(0, TASK_TITLE_MAX) || UNTITLED_THREAD;
}

export function unreadTargetTask(bot: BotRecord, active: TaskRecord | undefined, unread: boolean | undefined): TaskRecord | undefined {
  if (unread !== true) return active && !active.routineRunId ? active : undefined;
  if (active && !active.routineRunId && active.archivedAt === undefined) return active;
  // The main thread as saved for the bot: the one kept for it under its current choice, else that choice.
  const kept = bot.mainThreadKept?.id && bot.mainThreadKept.under === bot.mainThreadChoice ? bot.mainThreadKept.id : bot.mainThreadChoice;
  const fallbackId = mainThread(bot.tasks ?? [], kept);
  return bot.tasks?.find((task) => task.threadId === fallbackId && !task.routineRunId && task.archivedAt === undefined);
}

/** A new thread starts at its bot's level. A pending grant is not that level: a composer grant belongs to its own
 * thread, and a bot-wide one may still roll back, so a thread made meanwhile follows the bot live instead of keeping
 * the Ask mask the grant shows (or a Full access that was never confirmed). */
function botLevel(bot: BotRecord): Pick<TaskRecord, "approvalMode" | "autoApprove" | "alwaysAllow"> {
  if (bot.approvalGrant && !bot.approvalGrant.threadOnly) return {};
  return { approvalMode: approvalModeFor({ ...bot, approvalGrant: undefined }), autoApprove: Boolean(bot.autoApprove), alwaysAllow: [...(bot.alwaysAllow ?? [])] };
}

/** The level a new thread opens at, when not its bot's: exactly "ask" or "full" with no saved grants (a Bot API thread, an
 * engine its bot's level does not carry to, a level picked for it), or `from` the conversation that opened it, with the bot's
 * own saved grants (spawn-level.ts). */
export type NewThreadLevel = "ask" | "full" | { from: ApprovalMode };

const levelFrom = (bot: BotRecord, mode: ApprovalMode) => ({ approvalMode: mode, autoApprove: mode === "auto", alwaysAllow: [...(bot.alwaysAllow ?? [])] });

export type IncognitoInput = Omit<ThreadIncognito, "startedAt"> & { startedAt?: number };

export function normalizeIncognito(input: IncognitoInput, now: number = Date.now()): ThreadIncognito {
  const startedAt = typeof input.startedAt === "number" && Number.isFinite(input.startedAt) ? input.startedAt : now;
  const ttlMs = typeof input.ttlMs === "number" && Number.isFinite(input.ttlMs) && input.ttlMs > 0 ? input.ttlMs : undefined;
  const expiresAt = typeof input.expiresAt === "number" && Number.isFinite(input.expiresAt)
    ? input.expiresAt
    : ttlMs !== undefined ? startedAt + ttlMs : undefined;
  return {
    ...(ttlMs !== undefined ? { ttlMs } : {}),
    ...(expiresAt !== undefined ? { expiresAt } : {}),
    ...(input.localOnly !== undefined ? { localOnly: Boolean(input.localOnly) } : {}),
    startedAt,
  };
}

/**
 * Merges a partial incognito patch onto an existing incognito setting.
 * Changing `ttlMs` (without an explicit `expiresAt`) resets `startedAt = now`
 * and recomputes `expiresAt = now + ttlMs` so the new TTL takes effect immediately.
 */
export function mergeIncognito(
  existing: ThreadIncognito | undefined,
  incoming: IncognitoInput,
  now: number = Date.now(),
): ThreadIncognito {
  const ttlChanged = incoming.ttlMs !== undefined && incoming.ttlMs !== existing?.ttlMs;
  const hasExplicitExpires = incoming.expiresAt !== undefined;
  const mergedLocalOnly = incoming.localOnly !== undefined ? Boolean(incoming.localOnly) : existing?.localOnly;
  const mergedTtl = incoming.ttlMs !== undefined ? incoming.ttlMs : existing?.ttlMs;
  const startedAt: number = hasExplicitExpires
    ? (incoming.startedAt ?? existing?.startedAt ?? now)
    : ttlChanged || !existing
      ? (incoming.startedAt ?? now)
      : existing.startedAt ?? now;
  const expiresAt = hasExplicitExpires
    ? incoming.expiresAt
    : ttlChanged
      ? (typeof mergedTtl === "number" && mergedTtl > 0 ? startedAt + mergedTtl : undefined)
      : existing?.expiresAt ?? (typeof mergedTtl === "number" && mergedTtl > 0 ? startedAt + mergedTtl : undefined);
  return normalizeIncognito({
    ...(mergedTtl !== undefined ? { ttlMs: mergedTtl } : {}),
    ...(expiresAt !== undefined ? { expiresAt } : {}),
    ...(mergedLocalOnly !== undefined ? { localOnly: mergedLocalOnly } : {}),
    startedAt,
  }, now);
}

export function isIncognitoTask(task: { incognito?: unknown } | null | undefined): boolean {
  return Boolean(task && task.incognito && typeof task.incognito === "object");
}

export function isIncognitoExpired(task: { incognito?: { expiresAt?: number } } | null | undefined, now: number = Date.now()): boolean {
  const expiresAt = task?.incognito?.expiresAt;
  return isIncognitoTask(task) && typeof expiresAt === "number" && expiresAt <= now;
}

export function buildTask(bot: BotRecord, title?: string, projectId?: string, openedBy?: TaskOpenedBy,
  approvalMode?: NewThreadLevel, modelSelection?: ModelSelection, cwd?: string | null, incognito?: IncognitoInput): TaskRecord {
  const createdAt = Date.now();
  return {
    threadId: newId(),
    title: threadTitleFrom(title),
    createdAt,
    updatedAt: createdAt,
    ...(cwd !== undefined ? { cwd } : {}),
    ...(projectId ? { projectId } : {}),
    ...(openedBy ? { openedBy: structuredClone(openedBy) } : {}),
    resumeCursors: {},
    ...(incognito ? { incognito: normalizeIncognito(incognito, createdAt) } : {}),
    ...(modelSelection && !sameModelSelection(modelSelection, bot.modelSelection) ? { modelSelection: structuredClone(modelSelection) } : {}),
    ...(typeof approvalMode === "string" ? { approvalMode, autoApprove: false, alwaysAllow: [] } : approvalMode ? levelFrom(bot, approvalMode.from) : botLevel(bot)),
    unread: false,
    activity: "idle",
    busy: false,
  };
}
