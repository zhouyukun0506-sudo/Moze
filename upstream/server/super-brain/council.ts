import { existsSync } from "node:fs";
import type { TextGenerationOptions } from "../contracts.ts";
import { readFreehandTranscript, writeFreehandTranscript } from "../freehand/transcript.ts";
import type { WatchdogAssessment } from "./watchdog.ts";

export interface SuperBrainTerminalConfig {
  id: string;
  role: "proposer" | "skeptic" | "verifier";
  instanceId: string;
  model: string;
  effort?: "low" | "medium" | "high";
}

export interface SuperBrainConfig {
  enabled?: boolean;
  triggerMode?: "on_stuck" | "high_stakes" | "always";
  openingReply?: boolean;
  preferredFastEngine?: {
    instanceId: string;
    model: string;
    effort?: "low" | "medium" | "high";
  };
  terminals?: SuperBrainTerminalConfig[];
  arbiter?: {
    instanceId: string;
    model: string;
    effort?: "low" | "medium" | "high";
  };
  maxDebateRounds?: number;
  semanticLoopThreshold?: number;
}

export interface TerminalVerdict {
  id: string;
  role: "proposer" | "skeptic" | "verifier";
  modelLabel: string;
  ok: boolean;
  output: string;
  elapsedMs: number;
}

export interface CouncilVerdict {
  mode: "multi_terminal" | "clean_slate_structured";
  triggeredBy: "manual_always" | "high_stakes" | "watchdog_stuck" | "on_demand";
  fastPass: boolean;
  roundsUsed: number;
  terminals: TerminalVerdict[];
  decision: string;
  antiPatternNote?: string;
  injectedPromptBlock: string;
  elapsedMs: number;
  at: string;
}

export interface CouncilTextRunner {
  generateText(instanceId: string, model: string | undefined, prompt: string, options?: TextGenerationOptions): Promise<string | null>;
}

const HIGH_STAKES_RE = /\b(delete|rm\s+-rf|drop\s+table|migrate|refactor|architecture|schema|production|deploy|security|auth|credential|stuck|loop)\b|陷进去|重构|迁移|架构|删除/i;

export function shouldTriggerCouncil(
  cfg: SuperBrainConfig | undefined,
  assessment: WatchdogAssessment,
  userText: string,
): { trigger: boolean; reason?: CouncilVerdict["triggeredBy"] } {
  if (!cfg?.enabled) return { trigger: false };
  if (assessment.stuck) return { trigger: true, reason: "watchdog_stuck" };
  const mode = cfg.triggerMode ?? "on_stuck";
  if (mode === "always") return { trigger: true, reason: "manual_always" };
  if (mode === "high_stakes" && HIGH_STAKES_RE.test(userText)) {
    return { trigger: true, reason: "high_stakes" };
  }
  return { trigger: false };
}

export const FIRST_ROUND_EVIDENCE_PROTOCOL = [
  "Missing-information rule: separate (A) facts the assistant can verify itself with tools (files, shell, browser, web, email, logs, tests) from (B) a genuinely private human preference, credential, approval or decision.",
  "For (A), never block and never ask the person: name the exact tool/check and continue the investigation.",
  "For (B), state the single blocking question only after the tool-checkable facts are exhausted.",
].join("\n");

function terminalRolePrompt(
  role: SuperBrainTerminalConfig["role"],
  userRequest: string,
  evidence: string,
  proposerDraft?: string,
): string {
  if (role === "proposer") {
    return [
      "You are Decision Terminal A (Fast Proposer). Propose the cleanest, shortest actionable plan to solve the user's request. Be concrete and concise (<= 180 words).",
      FIRST_ROUND_EVIDENCE_PROTOCOL,
      `User Request:\n${userRequest.slice(0, 1500)}`,
      evidence ? `Observed Ground Evidence / Errors:\n${evidence.slice(0, 1800)}` : "",
    ].filter(Boolean).join("\n\n");
  }
  if (role === "skeptic") {
    return [
      "You are Decision Terminal B (Clean-Slate Adversarial Skeptic). Independently identify false assumptions, failure modes and alternative causes in the user's request and evidence. Start with `CHALLENGE:` and give concise checks (<= 180 words).",
      FIRST_ROUND_EVIDENCE_PROTOCOL,
      `User Request:\n${userRequest.slice(0, 1500)}`,
      evidence ? `Observed Ground Evidence / Errors:\n${evidence.slice(0, 1800)}` : "",
      proposerDraft ? `Candidate Plan to Cross-Examine:\n${proposerDraft.slice(0, 1200)}` : "",
    ].filter(Boolean).join("\n\n");
  }
  return [
    "You are Decision Terminal C (Grounding Verifier). Focus strictly on verifiable facts: exact files, commands, logs, and minimal verification steps needed to prove or falsify the fix. Do not speculate (<= 160 words).",
    FIRST_ROUND_EVIDENCE_PROTOCOL,
    `User Request:\n${userRequest.slice(0, 1500)}`,
    evidence ? `Observed Ground Evidence / Errors:\n${evidence.slice(0, 1800)}` : "",
    proposerDraft ? `Candidate Plan:\n${proposerDraft.slice(0, 1200)}` : "",
  ].filter(Boolean).join("\n\n");
}

function defaultTerminals(cfg: SuperBrainConfig | undefined, fallbackInstanceId: string, fallbackModel: string): SuperBrainTerminalConfig[] {
  if (cfg?.terminals && cfg.terminals.length > 0) return cfg.terminals.slice(0, 4);
  const fastInst = cfg?.preferredFastEngine?.instanceId || fallbackInstanceId;
  const fastModel = cfg?.preferredFastEngine?.model || fallbackModel;
  const fastEffort = cfg?.preferredFastEngine?.effort ?? "low";
  return [
    { id: "t-proposer", role: "proposer", instanceId: fastInst, model: fastModel, effort: fastEffort },
    { id: "t-skeptic", role: "skeptic", instanceId: fastInst, model: fastModel, effort: "medium" },
    { id: "t-verifier", role: "verifier", instanceId: fastInst, model: fastModel, effort: fastEffort },
  ];
}

export function pinBreakoutMemoryToFreehand(params: {
  transcriptPath?: string;
  botId: string;
  threadId: string;
  note: string;
}): boolean {
  if (!params.transcriptPath || !params.note.trim()) return false;
  if (!existsSync(params.transcriptPath)) return false;
  const doc = readFreehandTranscript(params.transcriptPath, params.botId, params.threadId);
  const id = `sb-${Date.now().toString(36)}`;
  doc.entries.push({
    id,
    role: "memory",
    text: params.note.trim(),
    pinned: true,
    editedByModel: true,
    at: new Date().toISOString(),
  });
  doc.updatedAt = new Date().toISOString();
  writeFreehandTranscript(params.transcriptPath, doc);
  return true;
}

export async function runTurnCouncil(params: Parameters<typeof runSuperBrainCouncil>[0] & { live?: boolean }): Promise<CouncilVerdict> {
  const startedAt = Date.now();
  params.signal?.throwIfAborted();
  const controller = new AbortController();
  const signal = params.signal ? AbortSignal.any([params.signal, controller.signal]) : controller.signal;
  let reported: TerminalVerdict[] = [];
  const onProgress: typeof params.onProgress = update => {
    if (signal.aborted) return;
    reported = update.terminals;
    params.onProgress?.(update);
  };
  const budgetMs = params.live ? 6500 : params.triggeredBy === "on_demand" ? 25_000
    : params.triggeredBy === "high_stakes" ? 9_000
      : params.triggeredBy === "manual_always" ? 9_000
        : 900;
  let timer: ReturnType<typeof setTimeout> | undefined;
  try {
    const timeLimit = new Promise<null>((resolve) => {
      timer = setTimeout(() => {
        resolve(null);
        controller.abort();
      }, budgetMs);
    });
    const verdict = await Promise.race([runSuperBrainCouncil({ ...params, signal, onProgress }), timeLimit]);
    params.signal?.throwIfAborted();
    if (!verdict && reported.length && params.live) {
      const decision = reported.map(r => "[" + r.role + "] " + r.output).join("\n");
      return {
        mode: "multi_terminal", triggeredBy: params.triggeredBy, fastPass: false, roundsUsed: 1,
        terminals: reported, decision, injectedPromptBlock: decision, elapsedMs: Date.now() - startedAt,
        at: new Date().toISOString(),
      };
    }
    const resolved = verdict ?? await runSuperBrainCouncil({ ...params, runner: { generateText: async () => null } });
    return { ...resolved, elapsedMs: Math.max(resolved.elapsedMs, Date.now() - startedAt) };
  } finally {
    clearTimeout(timer);
  }
}

export async function runSuperBrainCouncil(params: {
  cfg: SuperBrainConfig | undefined;
  triggeredBy: CouncilVerdict["triggeredBy"];
  userRequest: string;
  evidence?: string;
  fallbackInstanceId: string;
  fallbackModel: string;
  runner: CouncilTextRunner;
  freehandTranscriptPath?: string;
  botId?: string;
  threadId?: string;
  signal?: AbortSignal;
  onProgress?: (update: { phase: "running"; roundsUsed: number; terminals: TerminalVerdict[] }) => void;
}): Promise<CouncilVerdict> {
  const startedAt = Date.now();
  params.signal?.throwIfAborted();
  const maxRounds = Math.min(3, Math.max(1, params.cfg?.maxDebateRounds ?? 2));
  const terminals = defaultTerminals(params.cfg, params.fallbackInstanceId, params.fallbackModel);
  const evidence = params.evidence?.trim() ?? "";

  const proposerCfg = terminals.find((t) => t.role === "proposer") ?? terminals[0]!;
  const liveReports: TerminalVerdict[] = [];
  const reports = (await Promise.all(
    terminals.map(async (term): Promise<TerminalVerdict> => {
      const t0 = Date.now();
      const out = await params.runner.generateText(
        term.instanceId,
        term.model,
        terminalRolePrompt(term.role, params.userRequest, evidence),
        { signal: params.signal, timeoutMs: 12_000 },
      ).catch(() => null);
      const report: TerminalVerdict = {
        id: term.id,
        role: term.role,
        modelLabel: `${term.instanceId}/${term.model}`,
        ok: Boolean(out && out.trim()),
        output: out?.trim() ?? "",
        elapsedMs: Date.now() - t0,
      };
      if (report.ok && !params.signal?.aborted) {
        liveReports.push(report);
        params.onProgress?.({ phase: "running", roundsUsed: 1, terminals: [...liveReports] });
      }
      return report;
    }),
  )).filter((report) => report.ok);
  params.signal?.throwIfAborted();

  // If no terminal returned text (e.g. running pure ACP CLI without generateText), use clean-slate structured protocol
  if (reports.length === 0) {
    const reasonNote = params.triggeredBy === "watchdog_stuck"
      ? "Watchdog detected tunnel-vision/looping. Discard failed prior hypotheses and re-derive from ground-truth files/logs."
      : "Super-Brain Cross-Validation active: verify assumptions against ground truth before acting.";
    const antiPatternNote = `[super-brain-breakout] ${reasonNote}${evidence ? ` Evidence: ${evidence.slice(0, 240)}` : ""}`;
    if (params.freehandTranscriptPath && params.botId && params.threadId) {
      pinBreakoutMemoryToFreehand({
        transcriptPath: params.freehandTranscriptPath,
        botId: params.botId,
        threadId: params.threadId,
        note: antiPatternNote,
      });
    }
    const injectedPromptBlock = [
      "[super-brain-council | mode=clean_slate_structured]",
      `Trigger: ${params.triggeredBy}. Before executing any tool or finalizing your answer, run an explicit 3-terminal mental check:`,
      "1) Proposer: draft your primary action;",
      "2) Skeptic (Clean-Slate): challenge every assumption and ask what could disprove it;",
      "3) Verifier: cite exact file/command/log evidence that grounds your next move.",
      FIRST_ROUND_EVIDENCE_PROTOCOL,
      evidence ? `Ground Evidence:\n${evidence.slice(0, 1200)}` : "",
    ].filter(Boolean).join("\n");
    return {
      mode: "clean_slate_structured",
      triggeredBy: params.triggeredBy,
      fastPass: false,
      roundsUsed: 1,
      terminals: [],
      decision: reasonNote,
      antiPatternNote,
      injectedPromptBlock,
      elapsedMs: Date.now() - startedAt,
      at: new Date().toISOString(),
    };
  }

  const skepticReport = reports.find((r) => r.role === "skeptic");
  const proposerReport = reports.find((r) => r.role === "proposer");
  const fastPass = Boolean(proposerReport && skepticReport && /^AGREE:/i.test(skepticReport.output));
  let roundsUsed = 1;
  let decision = reports[0]!.output;

  const skipSecondRoundForLatency =
    params.triggeredBy !== "on_demand" && Date.now() - startedAt > 4_800;
  if (!fastPass && maxRounds >= 2 && !skipSecondRoundForLatency) {
    roundsUsed = 2;
    const arbiterInst = params.cfg?.arbiter?.instanceId || proposerCfg.instanceId;
    const arbiterModel = params.cfg?.arbiter?.model || proposerCfg.model;
    const arbiterPrompt = [
      "You are the Super-Brain Arbiter. Synthesize the independent Decision Terminal reports below, resolve contradictions using ground evidence, eliminate any stuck/circular pattern, and output a crisp final execution directive + one-line `AVOID:` anti-pattern rule (<= 160 words).",
      FIRST_ROUND_EVIDENCE_PROTOCOL,
      `User Request:\n${params.userRequest.slice(0, 1200)}`,
      evidence ? `Evidence:\n${evidence.slice(0, 1200)}` : "",
      ...reports.map((r) => `[Terminal ${r.role.toUpperCase()} (${r.modelLabel})]\n${r.output}`),
    ].filter(Boolean).join("\n\n");
    const arbiterOut = await params.runner.generateText(arbiterInst, arbiterModel, arbiterPrompt, {
      signal: params.signal,
      timeoutMs: 8_000,
    }).catch(() => null);
    params.signal?.throwIfAborted();
    if (arbiterOut && arbiterOut.trim()) {
      decision = arbiterOut.trim();
    } else {
      decision = reports.map((r) => `[${r.role}] ${r.output}`).join("\n\n");
    }
  } else if (fastPass) {
    decision = `${proposerReport!.output}\n[Cross-Check Passed: ${skepticReport!.output}]`;
  } else if (reports.length > 1) {
    decision = reports.map((r) => `[${r.role}] ${r.output}`).join("\n\n");
  }

  const avoidLine = decision.split("\n").find((line) => /^AVOID:/i.test(line.trim()))?.trim();
  const antiPatternNote = params.triggeredBy === "watchdog_stuck" || avoidLine
    ? `[super-brain-breakout] ${avoidLine ?? decision.slice(0, 260)}`
    : undefined;

  if (antiPatternNote && params.freehandTranscriptPath && params.botId && params.threadId) {
    pinBreakoutMemoryToFreehand({
      transcriptPath: params.freehandTranscriptPath,
      botId: params.botId,
      threadId: params.threadId,
      note: antiPatternNote,
    });
  }

  const injectedPromptBlock = [
    `[super-brain-council | trigger=${params.triggeredBy} | fastPass=${fastPass} | rounds=${roundsUsed}]`,
    decision,
  ].join("\n");

  return {
    mode: "multi_terminal",
    triggeredBy: params.triggeredBy,
    fastPass,
    roundsUsed,
    terminals: reports,
    decision,
    ...(antiPatternNote ? { antiPatternNote } : {}),
    injectedPromptBlock,
    elapsedMs: Date.now() - startedAt,
    at: new Date().toISOString(),
  };
}
