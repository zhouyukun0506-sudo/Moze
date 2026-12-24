// Derived run records for the task detail view. Everything here comes from
// persisted messages: tool activities, turn outcomes, attachment snapshots and
// the exact request/turn identifiers. Nothing is inferred from assistant prose.
import { createHash } from "node:crypto";
import { accessSync, constants, readFileSync } from "node:fs";
import { join } from "node:path";
import { failedTurnCause } from "../shared/failed-turn.ts";
import { isStoppedTurnName } from "../shared/client-cancel.ts";
import { isOutboundTool, isReadOnlyTool } from "../shared/outbound.ts";
import { writeFileAtomic } from "./atomic.ts";
import { z } from "zod";
import type { Message } from "./store.ts";

const SERVER_VERSION = (() => {
  try {
    const pkg = JSON.parse(readFileSync(new URL("../package.json", import.meta.url), "utf8"));
    return typeof pkg.version === "string" && pkg.version ? pkg.version : "unknown";
  } catch {
    return "unknown";
  }
})();

type Attachment = NonNullable<Message["attachments"]>[number];
type Tool = NonNullable<Message["tool"]>;

export type RunStatus = "done" | "failed" | "stopped" | "interrupted" | "running" | "waiting" | "unknown";
export type RunFailureCategory =
  | "permission_revoked"
  | "network_unreachable"
  | "model_not_configured"
  | "quota_exhausted"
  | "file_moved"
  | "user_stopped"
  | "unknown";
export type RunArtifactStatus = "available" | "moved" | "offline" | "no_permission" | "unknown";
export type RunRetryReason =
  | ""
  | "running"
  | "not_failed"
  | "unverified"
  | "verify_side_effect"
  | "fix_permission"
  | "configure_model"
  | "quota_exhausted"
  | "file_moved"
  | "superseded"
  | "no_step"
  | "busy"
  | "device_not_allowed"
  | "side_effect";

export type ArtifactProbeInput = {
  attachment: Attachment;
  message: Message;
  runId: string;
  surface: string;
};
export type ArtifactProbe = (input: ArtifactProbeInput) => RunArtifactStatus;

/** Read-only filesystem probe. Never returns paths or stat details to clients. */
export function localArtifactProbe({ attachment }: ArtifactProbeInput): RunArtifactStatus {
  const path = typeof attachment.path === "string" ? attachment.path : "";
  if (!path || /^[A-Za-z][A-Za-z0-9+.-]*:\/\//.test(path) || !/^(?:\/|[A-Za-z]:[\\/])/.test(path)) return "unknown";
  try {
    accessSync(path, constants.F_OK);
  } catch (error) {
    const code = (error as NodeJS.ErrnoException).code;
    return code === "EACCES" || code === "EPERM" ? "no_permission" : "moved";
  }
  try {
    accessSync(path, constants.R_OK);
  } catch (error) {
    const code = (error as NodeJS.ErrnoException).code;
    return code === "EACCES" || code === "EPERM" ? "no_permission" : "unknown";
  }
  return "available";
}

function clip(text: string, max: number) {
  return text.length > max ? text.slice(0, max - 1) + "…" : text;
}

/** Tool names may carry commands, arguments or local paths. Keep a short,
 * secret- and path-redacted label for summaries and copied diagnostics. */
export function safeStepLabel(raw: string, clean: (text: string) => string): string {
  let text = clean(raw)
    .replace(/[\u0000-\u001F\u007F]/g, " ")
    .replace(/\s+/g, " ")
    .trim();
  text = text.replace(/(--?(?:password|passwd|token|secret|api[-_]?key|authorization|bearer|cookie)\s*=?\s*)([^\s"']+)/gi, "$1«redacted»");
  text = text.replace(/\b(Bearer|Basic)\s+[A-Za-z0-9._~+/=-]+/gi, "$1 «redacted»");
  text = text.replace(/[A-Za-z][A-Za-z0-9+.-]*:\/\/[^\s"'<>]+/g, "[url]");
  text = text.replace(/(^|\s)(?:\/(?:Users|home|private|var|tmp|Volumes|storage|sdcard|etc|opt|root)\/[^\s"'`]+|[A-Za-z]:\\[^\s"'`]+)/g, "$1[path]");
  return clip(text || "tool", 120);
}

export function stepHasSideEffect(name: string): boolean {
  if (isOutboundTool(name)) return true;
  if (isReadOnlyTool(name)) return false;
  const text = name.trim();
  if (!text) return false;
  if (/^(?:bash|shell|exec|execute|terminal|run_command|run_shell_command|write|edit|write_file|edit_file|apply_patch)$/i.test(text)) return true;
  return /(?:^|[\s_.-])(?:write|edit|patch|create|delete|remove|move|copy|rename|save|mkdir|touch|publish|deploy|upload|commit|push|install|pay|payment|charge|transfer|refund|send|post|share|bash|shell|exec|execute|terminal|command)(?:$|[\s_.-])/i.test(text);
}

function isFailureTool(tool: Tool): boolean {
  return failedTurnCause(tool.name) !== null;
}
function isStopTool(tool: Tool): boolean {
  return isStoppedTurnName(tool.name);
}
function isNonStepTool(tool: Tool): boolean {
  const name = tool.name.trim();
  if (!name) return true;
  if (isFailureTool(tool) || isStopTool(tool)) return true;
  if (/^(?:notice|recovery):/i.test(name) || /^retrying(?:\s|—|-)/i.test(name)) return true;
  return false;
}

function hasPermission(toolName: string) {
  return /\b(?:EACCES|EPERM)\b|permission (?:denied|revoked|required|missing)|access (?:denied|revoked|forbidden)|not permitted|grant (?:revoked|expired|denied)|approval (?:revoked|expired|denied)|authorization (?:revoked|expired)|forbidden to (?:read|write|access)|not allowed to (?:read|write|access)|权限(?:已被)?撤销|权限不足|没有权限|无权限|无权访问|拒绝访问/i.test(toolName);
}
function hasFileMoved(toolName: string) {
  return /\bENOENT\b|\bno such file\b|\bfile (?:was |is )?(?:not found|missing|moved|removed)\b|\bfolder (?:was |is )?(?:not found|missing|moved|removed)\b|\bpath (?:not found|missing|does not exist)\b|\bsource file (?:was |is )?(?:not found|missing|moved)\b|文件(?:已被)?(?:移走|移动|删除)|找不到文件|文件不存在|路径不存在/i.test(toolName);
}
function hasQuota(toolName: string, tool?: Tool) {
  if (tool?.limitResetsAt || tool?.nameCode && /usageLimit|claudeLimit|claudeExtraUsage|claudeExtra/i.test(tool.nameCode)) return true;
  return /\busage limit\b|\bquota\b|\bout of credits?\b|\bpayment required\b|\binsufficient (?:account )?(?:funds|balance|credits?)\b|\bcredit balance\b|\bhit your [\w'’-]+ limit\b|\bout of (?:usage|extra usage|credits)\b|\brate limit\b|\btoo many requests\b|\bHTTP 402\b|\b402\b|\bHTTP 429\b|\b429\b|额度不足|配额不足|余额不足|额度已用尽|用完额度|用量上限/i.test(toolName);
}
function hasModelNotConfigured(toolName: string, tool?: Tool) {
  if (tool?.setup || tool?.claudeUpdate) return true;
  if (tool?.nameCode && /modelNoRoute/i.test(tool.nameCode)) return true;
  return /\b(?:model (?:is )?(?:not configured|not found|unavailable|missing|unknown)|unknown model|unsupported model|no (?:available )?model|no (?:api )?key|missing (?:api )?key|invalid api key|authentication required|isn't signed in|is signed out|sign in again|sign-in has expired|not logged in|logged out|unauthorized|forbidden|401|403|unsupported package for|provider\.no-route|can't use (?:the|this bot's) model|model does not exist)\b|模型(?:未配置|不存在|不可用|无法使用)|未配置模型|未登录|已退出登录|请重新登录/i.test(toolName);
}
function hasNetwork(toolName: string) {
  return /\b(?:ENOTFOUND|EAI_AGAIN|ECONNREFUSED|ECONNRESET|EHOSTUNREACH|ENETUNREACH|ETIMEDOUT|EPIPE)\b|network (?:is )?(?:unreachable|error|unavailable|offline|failed)|network unreachable|fetch failed|failed to fetch|socket hang up|connection (?:refused|reset|timed out|closed)|unable to connect|cannot connect|timed out|timeout|offline|unreachable|网络(?:不可达|不可用|断开|异常|错误)|无法连接|连接失败|连接超时|请求超时/i.test(toolName);
}

export function classifyRunFailure(input: {
  status: RunStatus;
  stopped: boolean;
  cancelled?: boolean;
  failureTool?: Tool;
  failedStepName?: string;
}): RunFailureCategory {
  if (input.stopped || input.cancelled) return "user_stopped";
  const cause = input.failureTool ? failedTurnCause(input.failureTool.name) ?? input.failureTool.name : "";
  const text = [cause, input.failureTool?.nameCode ?? "", input.failedStepName ?? ""].filter(Boolean).join(" ");
  if (!text) return "unknown";
  if (hasPermission(text)) return "permission_revoked";
  if (hasFileMoved(text)) return "file_moved";
  if (hasQuota(text, input.failureTool)) return "quota_exhausted";
  if (hasModelNotConfigured(text, input.failureTool)) return "model_not_configured";
  if (hasNetwork(text)) return "network_unreachable";
  return "unknown";
}

export type FailureAction = { id: "permissions" | "reconnect" | "model" | "quota" | "files"; route: string };
export function failureActionFor(category: RunFailureCategory): FailureAction | null {
  switch (category) {
    case "permission_revoked": return { id: "permissions", route: "app-permissions" };
    case "network_unreachable": return { id: "reconnect", route: "devices" };
    case "model_not_configured": return { id: "model", route: "ai" };
    case "quota_exhausted": return { id: "quota", route: "plan" };
    case "file_moved": return { id: "files", route: "files" };
    default: return null;
  }
}

export type RunStep = {
  index: number;
  id: string;
  label: string;
  state: "ok" | "failed" | "unknown";
  at: number | null;
  sideEffect: boolean;
};

export type RunArtifact = {
  id: string;
  messageId: string;
  ordinal: number;
  name: string;
  kind: string;
  ref?: string;
  status: RunArtifactStatus;
  at: number | null;
};

export type RunRetry = {
  reread: { enabled: boolean; reason: RunRetryReason };
  step: { enabled: boolean; reason: RunRetryReason; stepId: string | null };
  task: { enabled: boolean; reason: RunRetryReason };
  verifyFirst: boolean;
  reason: RunRetryReason;
};

export type RunRecord = {
  id: string;
  turnId?: string;
  requestId?: string;
  status: RunStatus;
  startedAt?: number;
  endedAt?: number;
  elapsedMs?: number;
  failureCategory?: RunFailureCategory;
  failureAction: FailureAction | null;
  steps: RunStep[];
  stepsKnown: boolean;
  failedStep: RunStep | null;
  lastSuccessfulStep: RunStep | null;
  artifacts: RunArtifact[];
  executor: { device: "workspace"; surface: string };
  resultVerifiable: boolean;
  retryable: boolean;
  retry: RunRetry;
  diagnostics: { category: string; steps: string[]; serverVersion: string };
  latest: boolean;
};

export type TaskRunHistory = {
  runs: RunRecord[];
  runsEarlier: boolean;
  runTarget: { id: string; found: boolean; status?: RunStatus } | null;
};

export type FileRefFn = (message: Message, ordinal: number, attachment: Attachment) => string;

export function deriveTaskRunHistory(input: {
  botId: string;
  threadId: string;
  path: readonly Message[];
  windowIds?: ReadonlySet<string>;
  task?: { surface?: string } | null;
  running: boolean;
  liveTurnId?: string;
  clean: (text: string) => string;
  probe?: ArtifactProbe;
  fileRef?: FileRefFn;
  runId?: string;
  dispatchAllowed?: boolean;
  now?: number;
}): TaskRunHistory {
  const clean = input.clean;
  const probe = input.probe ?? localArtifactProbe;
  const surface = typeof input.task?.surface === "string" && input.task.surface ? input.task.surface : "local";
  type Draft = {
    id: string;
    turnId?: string;
    requestId?: string;
    request?: Message;
    msgs: Message[];
    cancelled: boolean;
    pending: boolean;
    hasTurnMessages: boolean;
  };
  const drafts: Draft[] = [];
  let pendingRequest: Message | undefined;
  let requestConsumed = false;
  let current: Draft | undefined;
  const touch = (draft: Draft, message: Message) => {
    draft.msgs.push(message);
  };
  const start = (id: string, turnId: string | undefined): Draft => {
    const request = pendingRequest;
    const draft: Draft = {
      id,
      ...(turnId ? { turnId } : {}),
      ...(request?.id ? { requestId: request.id } : {}),
      msgs: [],
      cancelled: request?.requestCancelled === true,
      pending: request?.requestPending === true,
      hasTurnMessages: false,
    };
    if (request && !requestConsumed) {
      draft.request = request;
      draft.msgs.push(request);
      requestConsumed = true;
    }
    drafts.push(draft);
    current = draft;
    return draft;
  };
  for (const message of input.path ?? []) {
    if (!message || typeof message !== "object") continue;
    if (message.role === "user" && !message.steered && !message.peerAsk) {
      current = undefined;
      pendingRequest = message;
      requestConsumed = false;
      continue;
    }
    if (message.role === "user") {
      if (current) touch(current, message);
      continue;
    }
    if (message.role !== "bot") continue;
    if (!pendingRequest && !current) continue;
    const turnId = typeof message.turnId === "string" && message.turnId.trim() ? message.turnId.trim() : undefined;
    if (turnId) {
      if (current && !current.turnId && current.id.startsWith("anchor:")) {
        // A failure row stored before any turn-tagged line belongs to the
        // first recorded turn of this request, not a separate run.
        current.turnId = turnId;
        current.id = turnId;
        current.hasTurnMessages = true;
      } else if (!current || current.turnId !== turnId) {
        const draft = start(turnId, turnId);
        draft.hasTurnMessages = true;
      }
      touch(current!, message);
    } else {
      if (!current) {
        const anchor = pendingRequest?.id ?? message.id ?? "run";
        start("anchor:" + anchor, undefined);
      }
      touch(current!, message);
    }
  }
  if (pendingRequest && !requestConsumed) {
    const live = input.running && input.liveTurnId ? input.liveTurnId : undefined;
    start(live ?? "anchor:" + (pendingRequest.id ?? "run"), live);
  }

  const built = drafts.map((draft) => {
    const msgs = draft.msgs;
    const outcomeMessage = msgs.findLast((m) => m.role === "bot" && m.turnSucceeded !== undefined);
    const outcome = outcomeMessage ? outcomeMessage.turnSucceeded === true : undefined;
    const terminalText = msgs.findLast((m) => m.role === "bot" && m.kind === "text" && m.turnSucceeded !== undefined);
    const stopRow = msgs.find((m) => m.kind === "activity" && m.tool && isStopTool(m.tool));
    const cancelled = draft.cancelled || msgs.some((m) => m.requestCancelled === true);
    const stopped = Boolean(stopRow) || cancelled || msgs.some((m) => m.stoppedBy != null);
    const failureMessage = msgs.findLast((m) => m.kind === "activity" && m.tool && isFailureTool(m.tool));
    const failureTool = failureMessage?.tool;
    const isLast = draft === drafts.at(-1);
    const runningNow = input.running && isLast && !stopped && outcome === undefined && !failureTool;
    const steps: RunStep[] = [];
    const artifacts: RunArtifact[] = [];
    for (const message of msgs) {
      if (message.role !== "bot") continue;
      if (message.kind === "activity" && message.tool && !isNonStepTool(message.tool)) {
        const name = message.tool.name ?? "";
        const state: RunStep["state"] = message.tool.ok === false ? "failed" : message.tool.ok === true ? "ok" : "unknown";
        steps.push({
          index: steps.length + 1,
          id: typeof message.id === "string" ? message.id : "step-" + (steps.length + 1),
          label: safeStepLabel(name, clean),
          state,
          at: typeof message.at === "number" && Number.isFinite(message.at) ? message.at : null,
          sideEffect: stepHasSideEffect(name),
        });
      }
      if (Array.isArray(message.attachments) && message.attachments.length) {
        const files = message.attachments.filter((f) => f && !("fromTool" in f && f.fromTool));
        files.forEach((attachment, ordinal) => {
          const kind = typeof attachment.kind === "string" ? attachment.kind : "";
          if (kind !== "image" && kind !== "audio" && kind !== "file") return;
          const rawName = "name" in attachment && typeof attachment.name === "string" && attachment.name.trim() ? attachment.name : kind;
          const parts = rawName.split(/[/\\]/);
          const name = (parts[parts.length - 1] ?? "").replace(/[\x00-\x1F\x7F\u202A-\u202E\u2066-\u2069]/g, "").trim();
          const status = probe({ attachment, message, runId: draft.id, surface });
          artifacts.push({
            id: (typeof message.id === "string" ? message.id : "message") + ":" + ordinal,
            messageId: typeof message.id === "string" ? message.id : "",
            ordinal,
            name: clip(name || kind, 120),
            kind,
            ...(input.fileRef ? { ref: input.fileRef(message, ordinal, attachment) } : {}),
            status: ["available", "moved", "offline", "no_permission", "unknown"].includes(status) ? status : "unknown",
            at: typeof message.at === "number" && Number.isFinite(message.at) ? message.at : null,
          });
        });
      }
    }
    let status: RunStatus;
    if (stopped) status = "stopped";
    else if (runningNow) status = "running";
    else if (outcome === true) status = "done";
    else if (outcome === false) status = "failed";
    else if (failureTool) status = "failed";
    else if (draft.pending) status = "interrupted";
    else if (msgs.some((m) => m.role === "bot")) status = "interrupted";
    else status = input.running && isLast ? "running" : "interrupted";
    const failedStep = status === "failed" ? steps.findLast((step) => step.state === "failed") ?? null : null;
    const lastSuccessfulStep = steps.findLast((step) => step.state === "ok") ?? null;
    const failureCategory: RunFailureCategory | undefined = status === "failed" || status === "stopped" || status === "interrupted"
      ? classifyRunFailure({ status, stopped: status === "stopped", cancelled, failureTool, failedStepName: failedStep?.label })
      : undefined;
    const times = msgs.map((m) => typeof m.at === "number" && Number.isFinite(m.at) ? m.at : null).filter((v): v is number => v !== null);
    const startedAt = times.length ? Math.min(...times) : undefined;
    const terminalEnd = terminalText && typeof terminalText.turnCompletedAt === "number" && Number.isFinite(terminalText.turnCompletedAt)
      ? terminalText.turnCompletedAt
      : undefined;
    const endedAt = status === "running" ? undefined : (terminalEnd ?? (times.length ? Math.max(...times) : undefined));
    const elapsedMs = startedAt !== undefined && endedAt !== undefined && endedAt >= startedAt ? endedAt - startedAt : undefined;
    const hasTerminalOutcome = outcome !== undefined;
    const resultVerifiable = status !== "running" && (hasTerminalOutcome || steps.length > 0 || artifacts.length > 0);
    const hasFailedSideEffect = steps.some((step) => step.sideEffect && step.state !== "ok");
    const hasAnySideEffect = steps.some((step) => step.sideEffect);
    const verifyFirst = hasFailedSideEffect;
    const action = failureCategory ? failureActionFor(failureCategory) : null;
    const diagnostics = {
      category: failureCategory ?? "none",
      steps: steps.map((step) => step.index + ". " + step.label + " · " + step.state),
      serverVersion: SERVER_VERSION,
    };
    return {
      record: {
        id: draft.id,
        ...(draft.turnId ? { turnId: draft.turnId } : {}),
        ...(draft.requestId ? { requestId: draft.requestId } : {}),
        status,
        ...(startedAt !== undefined ? { startedAt } : {}),
        ...(endedAt !== undefined ? { endedAt } : {}),
        ...(elapsedMs !== undefined ? { elapsedMs } : {}),
        ...(failureCategory ? { failureCategory } : {}),
        failureAction: action,
        steps,
        stepsKnown: steps.length > 0,
        failedStep,
        lastSuccessfulStep,
        artifacts,
        executor: { device: "workspace" as const, surface },
        resultVerifiable,
        retryable: false,
        retry: {
          reread: { enabled: false, reason: "" },
          step: { enabled: false, reason: "", stepId: null },
          task: { enabled: false, reason: "" },
          verifyFirst: false,
          reason: "",
        },
        diagnostics,
        latest: false,
      } as RunRecord,
      msgIds: new Set(msgs.map((m) => typeof m.id === "string" ? m.id : "").filter(Boolean)),
      hasFailedSideEffect,
      hasAnySideEffect,
      verifyFirst,
      ring: false,
    };
  });

  // Newest first, matching the task detail activity list.
  built.reverse();
  built.forEach((entry, index) => {
    const run = entry.record;
    const isLatest = index === 0;
    run.latest = isLatest;
    const isRunning = run.status === "running";
    const resultVerifiable = run.resultVerifiable;
    const category = run.failureCategory;
    const blocked: RunRetryReason = category === "permission_revoked" ? "fix_permission"
      : category === "model_not_configured" ? "configure_model"
        : category === "quota_exhausted" ? "quota_exhausted"
          : category === "file_moved" ? "file_moved" : "";
    let reason: RunRetryReason = "";
    if (isRunning) reason = "running";
    else if (!["failed", "stopped", "interrupted"].includes(run.status)) reason = "not_failed";
    else if (!resultVerifiable) reason = "unverified";
    else if (entry.verifyFirst) reason = "verify_side_effect";
    else if (blocked) reason = blocked;
    else if (!isLatest) reason = "superseded";
    else if (input.running) reason = "busy";
    else if (input.dispatchAllowed === false) reason = "device_not_allowed";

    const rereadEnabled = resultVerifiable && !isRunning;
    const stepEnabled = reason === "" && run.failedStep !== null && !run.failedStep.sideEffect;
    const stepReason: RunRetryReason = stepEnabled ? "" : (reason || (run.failedStep === null ? "no_step" : "side_effect"));
    const taskDisabledBySideEffect = !reason && entry.hasAnySideEffect;
    const taskEnabled = reason === "" && !entry.hasAnySideEffect;
    const taskReason: RunRetryReason = taskEnabled ? "" : (reason || (taskDisabledBySideEffect ? "side_effect" : ""));
    run.retryable = stepEnabled || taskEnabled;
    run.retry = {
      reread: { enabled: rereadEnabled, reason: rereadEnabled ? "" : (isRunning ? "running" : "unverified") },
      step: { enabled: stepEnabled, reason: stepReason, stepId: run.failedStep?.id ?? null },
      task: { enabled: taskEnabled, reason: taskReason },
      verifyFirst: entry.verifyFirst,
      reason: run.retryable ? "" : (reason || stepReason || taskReason || "not_failed"),
    };
  });

  const allRuns = built;
  let included = allRuns;
  let runsEarlier = false;
  if (input.windowIds) {
    included = allRuns.filter((entry) => [...entry.msgIds].some((messageId) => input.windowIds!.has(messageId)));
    if (!included.length) runsEarlier = allRuns.length > 0;
    else {
      const lastIndex = Math.max(...included.map((entry) => allRuns.indexOf(entry)));
      runsEarlier = lastIndex >= 0 && lastIndex < allRuns.length - 1;
    }
  }
  const runs = included.map((entry) => entry.record);
  let runTarget: TaskRunHistory["runTarget"] = null;
  if (input.runId) {
    const found = allRuns.find((entry) => entry.record.id === input.runId);
    runTarget = { id: input.runId, found: Boolean(found), ...(found ? { status: found.record.status } : {}) };
  }
  return { runs, runsEarlier, runTarget };
}

export function retryLedgerKey(input: { botId: string; threadId: string; runId: string; mode: "step" | "task"; leaf: string; approvalMode: string }) {
  return createHash("sha256")
    .update(JSON.stringify([input.botId, input.threadId, input.runId, input.mode, input.leaf, input.approvalMode]))
    .digest("hex");
}

const ledgerEntry = z.object({
  key: z.string().regex(/^[0-9a-f]{64}$/),
  at: z.number().int().nonnegative(),
}).strict();
const ledgerFile = z.object({
  version: z.literal(1),
  entries: z.array(ledgerEntry).max(256),
}).strict();
type LedgerEntry = z.infer<typeof ledgerEntry>;

/** One accepted retry guard per run/mode/branch tip. Only hashed keys and
 * timestamps are stored; no chat text, model prose or file paths. */
export class RunRetryLedger {
  private readonly file: string;
  private entries: LedgerEntry[] | null = null;
  constructor(directory: string) {
    this.file = join(directory, "moze-run-retries.json");
  }
  private load(): LedgerEntry[] {
    if (this.entries !== null) return this.entries;
    try {
      this.entries = ledgerFile.parse(JSON.parse(readFileSync(this.file, "utf8"))).entries;
    } catch (error) {
      if ((error as NodeJS.ErrnoException).code === "ENOENT") this.entries = [];
      else throw Object.assign(new Error("重试记录不可用，请稍后再试。"), { status: 503 });
    }
    return this.entries;
  }
  accept(key: string): { duplicate: boolean } {
    const entries = this.load();
    if (entries.some((entry) => entry.key === key)) return { duplicate: true };
    const next = [...entries, { key, at: Date.now() }].slice(-256);
    try {
      writeFileAtomic(this.file, JSON.stringify({ version: 1, entries: next }), { mode: 0o600 });
    } catch {
      throw Object.assign(new Error("重试记录无法保存，请稍后再试。"), { status: 503 });
    }
    this.entries = next;
    return { duplicate: false };
  }
}
