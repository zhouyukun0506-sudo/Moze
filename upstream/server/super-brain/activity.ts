import type { WireSuperBrainActivity, WireSuperBrainTerminal, WireTool } from "../../shared/wire-tool.ts";
import type { CouncilVerdict } from "./council.ts";

export type SuperBrainMessageLike = {
  id?: string;
  kind?: string;
  at?: number;
  tool?: { superBrain?: WireSuperBrainActivity } | null;
};

export interface SuperBrainStatusEntry {
  checkpoint?: WireSuperBrainActivity["checkpoint"];
  delivery?: WireSuperBrainActivity["delivery"];
  phase: "running" | "done";
  triggeredBy: WireSuperBrainActivity["triggeredBy"];
  mode: WireSuperBrainActivity["mode"];
  roundsUsed: number;
  elapsedMs: number;
  terminals: WireSuperBrainTerminal[];
  decision: string;
  fastPass?: boolean;
  antiPatternNote?: string;
  startedAt: number;
  updatedAt: number;
  messageId?: string;
}

function modeSummary(mode: WireSuperBrainActivity["mode"], rounds: number, elapsedMs: number): string {
  const shape = mode === "multi_terminal" ? "multi-terminal" : "clean-slate";
  return `Super Brain · ${shape} · ${rounds} round${rounds === 1 ? "" : "s"} · ${(elapsedMs / 1000).toFixed(1)}s`;
}

export function runningSuperBrainTool(params: {
  triggeredBy: WireSuperBrainActivity["triggeredBy"];
  startedAt: number;
  mode?: WireSuperBrainActivity["mode"];
  terminals?: WireSuperBrainTerminal[];
  roundsUsed?: number;
  elapsedMs?: number;
}): WireTool {
  const terminals = params.terminals ?? [];
  const elapsedMs = params.elapsedMs ?? Math.max(0, Date.now() - params.startedAt);
  const activity: WireSuperBrainActivity = {
    phase: "running",
    triggeredBy: params.triggeredBy,
    mode: params.mode ?? "multi_terminal",
    roundsUsed: params.roundsUsed ?? (terminals.length ? 1 : 0),
    elapsedMs,
    terminals,
    decision: "",
    startedAt: params.startedAt,
  };
  const label = terminals.length
    ? `Super Brain · reviewing (${terminals.length}/3)`
    : "Super Brain · reviewing";
  return { name: label, ok: true, summary: label, superBrain: activity };
}

export function doneSuperBrainTool(verdict: CouncilVerdict, startedAt: number, now = Date.now()): WireTool {
  const elapsedMs = Math.max(0, now - startedAt);
  const activity: WireSuperBrainActivity = {
    phase: "done",
    triggeredBy: verdict.triggeredBy,
    mode: verdict.mode,
    roundsUsed: verdict.roundsUsed,
    elapsedMs,
    terminals: verdict.terminals.map((terminal) => ({
      id: terminal.id,
      role: terminal.role,
      modelLabel: terminal.modelLabel,
      ok: terminal.ok,
      output: terminal.output,
      elapsedMs: terminal.elapsedMs,
    })),
    decision: verdict.decision,
    ...(verdict.fastPass ? { fastPass: true } : {}),
    ...(verdict.antiPatternNote ? { antiPatternNote: verdict.antiPatternNote } : {}),
    startedAt,
  };
  const summary = modeSummary(verdict.mode, verdict.roundsUsed, elapsedMs);
  return { name: summary, ok: true, summary, superBrain: activity };
}

export function statusFromVerdict(verdict: CouncilVerdict, params: { startedAt: number; messageId?: string; now?: number }): SuperBrainStatusEntry {
  return {
    phase: "done",
    triggeredBy: verdict.triggeredBy,
    mode: verdict.mode,
    roundsUsed: verdict.roundsUsed,
    elapsedMs: verdict.elapsedMs,
    terminals: verdict.terminals,
    decision: verdict.decision,
    ...(verdict.fastPass ? { fastPass: true } : {}),
    ...(verdict.antiPatternNote ? { antiPatternNote: verdict.antiPatternNote } : {}),
    startedAt: params.startedAt,
    updatedAt: params.now ?? Date.now(),
    ...(params.messageId ? { messageId: params.messageId } : {}),
  };
}

export function runningStatus(params: {
  triggeredBy: WireSuperBrainActivity["triggeredBy"];
  startedAt: number;
  mode?: WireSuperBrainActivity["mode"];
  messageId?: string;
  now?: number;
}): SuperBrainStatusEntry {
  return {
    phase: "running",
    triggeredBy: params.triggeredBy,
    mode: params.mode ?? "multi_terminal",
    roundsUsed: 0,
    elapsedMs: 0,
    terminals: [],
    decision: "",
    startedAt: params.startedAt,
    updatedAt: params.now ?? params.startedAt,
    ...(params.messageId ? { messageId: params.messageId } : {}),
  };
}

export function lastSuperBrainActivity(messages: readonly SuperBrainMessageLike[]): { messageId: string; activity: WireSuperBrainActivity } | null {
  for (let index = messages.length - 1; index >= 0; index -= 1) {
    const message = messages[index];
    const activity = message?.tool?.superBrain;
    if (!message || !activity) continue;
    if (activity.phase !== "running" && activity.phase !== "done") continue;
    return { messageId: message.id ?? "", activity };
  }
  return null;
}
