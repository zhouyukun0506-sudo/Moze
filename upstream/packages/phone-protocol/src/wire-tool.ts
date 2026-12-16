import type { PlaceRow } from "./place-view.ts";
import type { ServerToolText } from "./server-text.ts";

/** One Super-Brain decision terminal's report, persisted with the turn's activity row. */
export interface WireSuperBrainTerminal {
  id: string;
  role: "proposer" | "skeptic" | "verifier";
  modelLabel: string;
  ok: boolean;
  output: string;
  elapsedMs: number;
}

/** The full `tool.superBrain` payload: what the council is doing, then what it concluded. */
export interface WireSuperBrainActivity {
  checkpoint?: "tool_progress" | "loop" | "follow_up" | "long_running";
  delivery?: "steered" | "refused" | "indeterminate" | "expired" | "failed";
  phase: "running" | "done";
  triggeredBy: "manual_always" | "high_stakes" | "watchdog_stuck" | "on_demand";
  mode: "multi_terminal" | "clean_slate_structured";
  roundsUsed: number;
  elapsedMs: number;
  terminals: WireSuperBrainTerminal[];
  decision: string;
  fastPass?: boolean;
  antiPatternNote?: string;
  /** Epoch ms the review started; lets a client show the running state across a refresh. */
  startedAt?: number;
}

/** An activity chip serialized beside a transcript line. */
export interface WireTool extends ServerToolText {
  name: string; ok?: boolean; spoken?: string; setup?: boolean; terminal?: boolean; summary?: string; input?: string; output?: string;
  /** What the call works on, as its live status said it: the chip's and the "Now" card's specific words. `whose`: the person whose own app or MCP server the call used. */
  step?: import("./turn-progress.ts").LiveStep; whose?: { person: string; app: string };
  /** error rows: the installed Claude Code is too old for the model, and
   * the UI can offer to update it in place. notice rows: `rescue`, a turn that heard nothing from its AI for a while. */
  claudeUpdate?: boolean; rescue?: import("./first-reply-rescue.ts").FirstReplyRescue;
  /** error rows: the place this turn could not use. */
  place?: PlaceRow;
  /** error rows: epoch ms when the usage limit that stopped the turn resets. */
  limitResetsAt?: number;
  /** A failed step on an MCP server, in the reader's language: which server, why, and what to do. */
  problem?: string;
  /** Provider item identity, scoped to the owning turn. */
  itemId?: string;
  /** Whether the harness captured the full redacted result. Private
   * server-local spill paths are not exposed to clients. */
  fullResult?: boolean;
  /** Super-Brain review rows: the running/done state, every terminal report and the final decision. */
  superBrain?: WireSuperBrainActivity;
}
