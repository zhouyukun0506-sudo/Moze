import { createHash } from "node:crypto";

export interface WatchdogAssessment {
  stuck: boolean;
  reason?: "semantic_oscillation" | "edit_pingpong" | "tool_streak";
  similarity?: number;
  consecutiveFailures: number;
  pingPongTarget?: string;
  evidence?: string;
}

interface ThreadWatchState {
  assistantTurns: Array<{ hash: string; text: string; shingles: Set<string> }>;
  toolFailures: Array<{ key: string; outputHash: string; preview: string }>;
  editHistory: Map<string, string[]>; // targetPath -> recent content/diff hashes
  consecutiveOscillations: number;
}

const MAX_THREADS = 500;
const MAX_TURN_HISTORY = 6;
const MAX_FAIL_HISTORY = 12;

function normalizeForShingles(text: string): string {
  return text.toLowerCase().replace(/\s+/g, " ").trim().slice(0, 4000);
}

/**
 * Generates mixed word + character-trigram shingles so similarity works cleanly
 * across English, code, and CJK text without external dependencies.
 */
export function buildShingles(text: string): Set<string> {
  const norm = normalizeForShingles(text);
  const out = new Set<string>();
  if (!norm) return out;
  const tokens = norm.split(" ").filter(Boolean);
  for (let i = 0; i <= tokens.length - 3; i += 1) {
    out.add(`w:${tokens[i]}_${tokens[i + 1]}_${tokens[i + 2]}`);
  }
  const compact = norm.replace(/\s+/g, "");
  for (let i = 0; i <= compact.length - 4; i += 2) {
    out.add(`c:${compact.slice(i, i + 4)}`);
  }
  if (out.size === 0) out.add(`raw:${compact}`);
  return out;
}

export function jaccardSimilarity(a: ReadonlySet<string>, b: ReadonlySet<string>): number {
  if (a.size === 0 && b.size === 0) return 1;
  if (a.size === 0 || b.size === 0) return 0;
  let intersection = 0;
  const [smaller, larger] = a.size <= b.size ? [a, b] : [b, a];
  for (const item of smaller) {
    if (larger.has(item)) intersection += 1;
  }
  const union = a.size + b.size - intersection;
  return union === 0 ? 0 : intersection / union;
}

export function shingleSimilarity(a: string, b: string): number {
  return jaccardSimilarity(buildShingles(a), buildShingles(b));
}

function shaShort(text: string): string {
  return createHash("sha256").update(text).digest("hex").slice(0, 12);
}

export class SemanticWatchdog {
  private readonly threads = new Map<string, ThreadWatchState>();

  private stateFor(threadId: string): ThreadWatchState {
    let state = this.threads.get(threadId);
    if (!state) {
      state = {
        assistantTurns: [],
        toolFailures: [],
        editHistory: new Map(),
        consecutiveOscillations: 0,
      };
      this.threads.set(threadId, state);
      if (this.threads.size > MAX_THREADS) {
        const oldest = this.threads.keys().next().value;
        if (oldest) this.threads.delete(oldest);
      }
    }
    return state;
  }

  recordAssistantTurn(threadId: string, text: string, threshold = 0.82): void {
    const trimmed = text.trim();
    if (!trimmed) return;
    const state = this.stateFor(threadId);
    const shingles = buildShingles(trimmed);
    const hash = shaShort(trimmed);
    const prev = state.assistantTurns.at(-1);
    const prev2 = state.assistantTurns.at(-2);
    const sim1 = prev ? jaccardSimilarity(shingles, prev.shingles) : 0;
    const sim2 = prev2 ? jaccardSimilarity(shingles, prev2.shingles) : 0;
    if (Math.max(sim1, sim2) >= threshold) {
      state.consecutiveOscillations += 1;
    } else {
      state.consecutiveOscillations = 0;
    }
    state.assistantTurns.push({ hash, text: trimmed.slice(0, 1500), shingles });
    if (state.assistantTurns.length > MAX_TURN_HISTORY) state.assistantTurns.shift();
  }

  recordToolOutcome(params: {
    threadId: string;
    toolName: string;
    targetKey?: string;
    ok: boolean;
    outputPreview?: string;
    contentHash?: string;
  }): void {
    const state = this.stateFor(params.threadId);
    if (params.targetKey && params.contentHash) {
      const list = state.editHistory.get(params.targetKey) ?? [];
      list.push(params.contentHash);
      if (list.length > 8) list.shift();
      state.editHistory.set(params.targetKey, list);
    }
    if (params.ok) {
      state.toolFailures.length = 0;
      return;
    }
    const key = `${params.toolName}:${params.targetKey ?? "*"}`;
    const preview = (params.outputPreview ?? "").trim().slice(0, 400);
    state.toolFailures.push({ key, outputHash: shaShort(preview), preview });
    if (state.toolFailures.length > MAX_FAIL_HISTORY) state.toolFailures.shift();
  }

  assess(threadId: string, threshold = 0.82): WatchdogAssessment {
    const state = this.threads.get(threadId);
    if (!state) return { stuck: false, consecutiveFailures: 0 };

    // 1. Check semantic oscillation (A -> A or A -> B -> A)
    const last = state.assistantTurns.at(-1);
    const prev = state.assistantTurns.at(-2);
    const prev2 = state.assistantTurns.at(-3);
    const liveSim = last ? Math.max(
      prev ? jaccardSimilarity(last.shingles, prev.shingles) : 0,
      prev2 ? jaccardSimilarity(last.shingles, prev2.shingles) : 0,
    ) : 0;
    if (state.consecutiveOscillations >= 2 || (state.assistantTurns.length >= 3 && liveSim >= threshold && prev && prev2 && jaccardSimilarity(prev.shingles, prev2.shingles) >= threshold)) {
      return {
        stuck: true,
        reason: "semantic_oscillation",
        similarity: Math.round(liveSim * 1000) / 1000,
        consecutiveFailures: state.toolFailures.length,
        evidence: last?.text.slice(0, 300),
      };
    }

    // 2. Check edit ping-pong (A -> B -> A on same target while failing)
    for (const [target, hashes] of state.editHistory.entries()) {
      if (hashes.length >= 3) {
        const n = hashes.length;
        if (hashes[n - 1] === hashes[n - 3] && hashes[n - 1] !== hashes[n - 2] && state.toolFailures.length > 0) {
          return {
            stuck: true,
            reason: "edit_pingpong",
            consecutiveFailures: state.toolFailures.length,
            pingPongTarget: target,
            evidence: state.toolFailures.at(-1)?.preview,
          };
        }
      }
    }

    // 3. Check consecutive tool failure streak (>= 3 failures without success)
    if (state.toolFailures.length >= 3) {
      return {
        stuck: true,
        reason: "tool_streak",
        consecutiveFailures: state.toolFailures.length,
        evidence: state.toolFailures.slice(-2).map((f) => `[${f.key}] ${f.preview}`).join("\n"),
      };
    }

    return {
      stuck: false,
      consecutiveFailures: state.toolFailures.length,
    };
  }

  snapshot(threadId: string, threshold = 0.82): WatchdogAssessment & { turnsTracked: number } {
    const base = this.assess(threadId, threshold);
    return {
      ...base,
      turnsTracked: this.threads.get(threadId)?.assistantTurns.length ?? 0,
    };
  }

  reset(threadId: string): void {
    this.threads.delete(threadId);
  }
}
