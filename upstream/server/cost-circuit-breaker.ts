import { DatabaseSync } from "node:sqlite";
import type { SmartTier } from "./smart-tier-router.ts";

export interface TurnCostBreakerLimits {
  maxUsdPerTurn: number;
  maxOutputTokensPerTurn: number;
  maxToolStepsPerTurn: number;
}

export interface TurnCostBreakerOptions extends Partial<TurnCostBreakerLimits> {
  inputPricePerMillionUsd?: number;
  outputPricePerMillionUsd?: number;
}

export interface TurnUsageDelta {
  inputTokens?: number;
  outputTokens?: number;
  usd?: number;
  usdDelta?: number;
  costUsd?: number;
  toolSteps?: number;
  stepCount?: number;
}

export interface BreakerCheckResult {
  tripped: boolean;
  reason?: string;
  spentUsd: number;
  remainingUsd: number;
}

export interface TurnBreakerUsageSnapshot {
  inputTokens: number;
  outputTokens: number;
  usdSpent: number;
  stepCount: number;
}

export type BreakerTripCode =
  | "usd_limit_reached"
  | "output_tokens_limit_reached"
  | "tool_steps_limit_reached"
  | "manual_trip";

export interface TurnApprovalPausePayload {
  kind: "approval_pause";
  type: "turn_circuit_breaker_tripped";
  tripped: true;
  code: BreakerTripCode;
  reason: string;
  spentUsd: number;
  remainingUsd: number;
  usage: TurnBreakerUsageSnapshot;
  limits: TurnCostBreakerLimits;
  trippedAtMs: number;
  resumeAction: "approve_continuation";
}

export const DEFAULT_TURN_LIMITS: TurnCostBreakerLimits = {
  maxUsdPerTurn: 5,
  maxOutputTokensPerTurn: 32768,
  maxToolStepsPerTurn: 40,
};

function assertNonNegativeFinite(value: number, field: string): void {
  if (typeof value !== "number" || !Number.isFinite(value) || value < 0) {
    throw new RangeError(`${field} must be a finite non-negative number, got ${String(value)}`);
  }
}

export class TurnCostBreaker {
  limits: TurnCostBreakerLimits;
  private readonly inputPricePerMillionUsd: number;
  private readonly outputPricePerMillionUsd: number;
  private inputTokens = 0;
  private outputTokens = 0;
  private usdSpent = 0;
  private stepCount = 0;
  private trippedFlag = false;
  private code: BreakerTripCode | null = null;
  private reason: string | null = null;
  private trippedAtMs: number | null = null;

  constructor(options: TurnCostBreakerOptions = {}) {
    this.limits = {
      maxUsdPerTurn: options.maxUsdPerTurn ?? DEFAULT_TURN_LIMITS.maxUsdPerTurn,
      maxOutputTokensPerTurn: options.maxOutputTokensPerTurn ?? DEFAULT_TURN_LIMITS.maxOutputTokensPerTurn,
      maxToolStepsPerTurn: options.maxToolStepsPerTurn ?? DEFAULT_TURN_LIMITS.maxToolStepsPerTurn,
    };
    for (const [k, v] of Object.entries(this.limits)) assertNonNegativeFinite(v, k);
    this.inputPricePerMillionUsd = options.inputPricePerMillionUsd ?? 0;
    this.outputPricePerMillionUsd = options.outputPricePerMillionUsd ?? 0;
    assertNonNegativeFinite(this.inputPricePerMillionUsd, "inputPricePerMillionUsd");
    assertNonNegativeFinite(this.outputPricePerMillionUsd, "outputPricePerMillionUsd");
  }

  get tripped(): boolean {
    return this.trippedFlag;
  }

  get remainingUsd(): number {
    return Math.max(0, this.limits.maxUsdPerTurn - this.usdSpent);
  }

  usage(): TurnBreakerUsageSnapshot {
    return {
      inputTokens: this.inputTokens,
      outputTokens: this.outputTokens,
      usdSpent: this.usdSpent,
      stepCount: this.stepCount,
    };
  }

  snapshot(): TurnBreakerUsageSnapshot & BreakerCheckResult {
    return { ...this.usage(), ...this.currentResult() };
  }

  private evaluateLimits(): { tripped: boolean; code?: BreakerTripCode; reason?: string } {
    if (this.limits.maxUsdPerTurn > 0 && this.usdSpent >= this.limits.maxUsdPerTurn) {
      return {
        tripped: true,
        code: "usd_limit_reached",
        reason: `Turn USD spend $${this.usdSpent.toFixed(6)} reached maxUsdPerTurn $${this.limits.maxUsdPerTurn}`,
      };
    }
    if (this.limits.maxOutputTokensPerTurn > 0 && this.outputTokens >= this.limits.maxOutputTokensPerTurn) {
      return {
        tripped: true,
        code: "output_tokens_limit_reached",
        reason: `Turn output tokens ${this.outputTokens} reached maxOutputTokensPerTurn ${this.limits.maxOutputTokensPerTurn}`,
      };
    }
    if (this.limits.maxToolStepsPerTurn > 0 && this.stepCount >= this.limits.maxToolStepsPerTurn) {
      return {
        tripped: true,
        code: "tool_steps_limit_reached",
        reason: `Turn tool steps ${this.stepCount} reached maxToolStepsPerTurn ${this.limits.maxToolStepsPerTurn}`,
      };
    }
    return { tripped: false };
  }

  private currentResult(): BreakerCheckResult {
    const remainingUsd = this.remainingUsd;
    if (this.trippedFlag) {
      return { tripped: true, reason: this.reason ?? "Turn circuit breaker tripped", spentUsd: this.usdSpent, remainingUsd };
    }
    return { tripped: false, spentUsd: this.usdSpent, remainingUsd };
  }

  recordDelta(delta: TurnUsageDelta = {}): BreakerCheckResult {
    const inputDelta = delta.inputTokens ?? 0;
    const outputDelta = delta.outputTokens ?? 0;
    const stepDelta = delta.toolSteps ?? delta.stepCount ?? 0;
    assertNonNegativeFinite(inputDelta, "inputTokens");
    assertNonNegativeFinite(outputDelta, "outputTokens");
    assertNonNegativeFinite(stepDelta, "toolSteps");

    const explicitUsd = delta.usd ?? delta.usdDelta ?? delta.costUsd;
    let usdDelta: number;
    if (explicitUsd !== undefined) {
      assertNonNegativeFinite(explicitUsd, "usd");
      usdDelta = explicitUsd;
    } else {
      usdDelta =
        (inputDelta * this.inputPricePerMillionUsd) / 1_000_000 +
        (outputDelta * this.outputPricePerMillionUsd) / 1_000_000;
    }

    this.inputTokens += inputDelta;
    this.outputTokens += outputDelta;
    this.stepCount += stepDelta;
    this.usdSpent += usdDelta;

    const check = this.evaluateLimits();
    if (!this.trippedFlag && check.tripped && check.code && check.reason) {
      this.trippedFlag = true;
      this.code = check.code;
      this.reason = check.reason;
      this.trippedAtMs = Date.now();
    }
    return this.currentResult();
  }

  wouldTrip(delta: TurnUsageDelta = {}): BreakerCheckResult {
    const saved = { ...this.usage() };
    const savedTrip = { tripped: this.trippedFlag, code: this.code, reason: this.reason, at: this.trippedAtMs };
    try {
      this.trippedFlag = false;
      this.code = null;
      this.reason = null;
      return this.recordDelta(delta);
    } finally {
      this.inputTokens = saved.inputTokens;
      this.outputTokens = saved.outputTokens;
      this.usdSpent = saved.usdSpent;
      this.stepCount = saved.stepCount;
      this.trippedFlag = savedTrip.tripped;
      this.code = savedTrip.code;
      this.reason = savedTrip.reason;
      this.trippedAtMs = savedTrip.at;
    }
  }

  tripManual(reason = "Manual turn pause requested"): void {
    if (!this.trippedFlag) {
      this.trippedFlag = true;
      this.code = "manual_trip";
      this.reason = reason;
      this.trippedAtMs = Date.now();
    }
  }

  tripReason(): TurnApprovalPausePayload | null {
    if (!this.trippedFlag || this.code === null) return null;
    return {
      kind: "approval_pause",
      type: "turn_circuit_breaker_tripped",
      tripped: true,
      code: this.code,
      reason: this.reason ?? "Turn circuit breaker tripped",
      spentUsd: this.usdSpent,
      remainingUsd: this.remainingUsd,
      usage: this.usage(),
      limits: { ...this.limits },
      trippedAtMs: this.trippedAtMs ?? Date.now(),
      resumeAction: "approve_continuation",
    };
  }

  approveContinuation(extraLimits: Partial<TurnCostBreakerLimits> = {}): TurnBreakerUsageSnapshot {
    for (const [k, v] of Object.entries(extraLimits)) {
      if (v !== undefined) assertNonNegativeFinite(v, k);
    }
    this.limits = {
      maxUsdPerTurn: extraLimits.maxUsdPerTurn ?? Math.max(this.limits.maxUsdPerTurn, this.usdSpent + 1),
      maxOutputTokensPerTurn:
        extraLimits.maxOutputTokensPerTurn ?? Math.max(this.limits.maxOutputTokensPerTurn, this.outputTokens + 1024),
      maxToolStepsPerTurn:
        extraLimits.maxToolStepsPerTurn ?? Math.max(this.limits.maxToolStepsPerTurn, this.stepCount + 5),
    };
    this.trippedFlag = false;
    this.code = null;
    this.reason = null;
    this.trippedAtMs = null;
    return this.usage();
  }

  reset(): void {
    this.inputTokens = 0;
    this.outputTokens = 0;
    this.usdSpent = 0;
    this.stepCount = 0;
    this.trippedFlag = false;
    this.code = null;
    this.reason = null;
    this.trippedAtMs = null;
  }
}

export interface TurnUsageRecordInput {
  turnId?: string;
  tier: SmartTier | string;
  model?: string;
  inputTokens?: number;
  outputTokens?: number;
  usd?: number;
  usdSpent?: number;
  localSavedUsd?: number;
  estimatedCloudUsd?: number;
  timestampMs?: number;
}

export interface TurnUsageRecord {
  id: number;
  turnId: string | null;
  tier: string;
  model: string | null;
  inputTokens: number;
  outputTokens: number;
  usd: number;
  localSavedUsd: number;
  createdAtMs: number;
}

export interface TierUsageSummary {
  usd: number;
  localSavedUsd: number;
  inputTokens: number;
  outputTokens: number;
  count: number;
}

export interface UsageLedgerSummary {
  totalUsd: number;
  localSavedUsd: number;
  totalInputTokens: number;
  totalOutputTokens: number;
  count: number;
  byTier: Record<string, TierUsageSummary>;
  perTier: Record<string, TierUsageSummary>;
}

export interface TurnUsageLedgerOptions {
  path?: string;
  localReferenceInputUsdPerMillion?: number;
  localReferenceOutputUsdPerMillion?: number;
}

const ALL_TIERS: SmartTier[] = ["local_free", "cloud_value", "flagship_council"];

export class TurnUsageLedger {
  readonly db: DatabaseSync;
  readonly path: string;
  private readonly refInUsdPerMillion: number;
  private readonly refOutUsdPerMillion: number;
  private closed = false;

  constructor(options: string | TurnUsageLedgerOptions = ":memory:") {
    const opts: TurnUsageLedgerOptions = typeof options === "string" ? { path: options } : options;
    this.path = opts.path ?? ":memory:";
    this.refInUsdPerMillion = opts.localReferenceInputUsdPerMillion ?? 1.0;
    this.refOutUsdPerMillion = opts.localReferenceOutputUsdPerMillion ?? 4.0;
    this.db = new DatabaseSync(this.path);
    this.db.exec(`
      CREATE TABLE IF NOT EXISTS usage_events (
        id INTEGER PRIMARY KEY AUTOINCREMENT,
        turn_id TEXT,
        tier TEXT NOT NULL,
        model TEXT,
        input_tokens INTEGER NOT NULL DEFAULT 0,
        output_tokens INTEGER NOT NULL DEFAULT 0,
        usd REAL NOT NULL DEFAULT 0,
        local_saved_usd REAL NOT NULL DEFAULT 0,
        created_at_ms INTEGER NOT NULL
      );
      CREATE INDEX IF NOT EXISTS idx_usage_events_created_at ON usage_events(created_at_ms);
      CREATE INDEX IF NOT EXISTS idx_usage_events_tier ON usage_events(tier);
      CREATE UNIQUE INDEX IF NOT EXISTS idx_usage_events_turn_id ON usage_events(turn_id) WHERE turn_id IS NOT NULL;
    `);
  }

  recordUsage(entry: TurnUsageRecordInput): TurnUsageRecord {
    if (this.closed) throw new Error("TurnUsageLedger is closed");
    const tier = String(entry.tier ?? "").trim();
    if (!tier) throw new RangeError("tier is required");

    const inputTokens = entry.inputTokens ?? 0;
    const outputTokens = entry.outputTokens ?? 0;
    assertNonNegativeFinite(inputTokens, "inputTokens");
    assertNonNegativeFinite(outputTokens, "outputTokens");
    if (!Number.isInteger(inputTokens) || !Number.isInteger(outputTokens)) {
      throw new RangeError("inputTokens and outputTokens must be integers");
    }
    const usd = entry.usd ?? entry.usdSpent ?? 0;
    assertNonNegativeFinite(usd, "usd");

    let localSavedUsd: number;
    if (entry.localSavedUsd !== undefined) {
      assertNonNegativeFinite(entry.localSavedUsd, "localSavedUsd");
      localSavedUsd = entry.localSavedUsd;
    } else if (tier === "local_free") {
      const estimatedCloud =
        entry.estimatedCloudUsd ??
        (inputTokens * this.refInUsdPerMillion + outputTokens * this.refOutUsdPerMillion) / 1_000_000;
      assertNonNegativeFinite(estimatedCloud, "estimatedCloudUsd");
      localSavedUsd = Math.max(0, estimatedCloud - usd);
    } else {
      localSavedUsd = 0;
    }

    const timestampMs = entry.timestampMs ?? Date.now();
    assertNonNegativeFinite(timestampMs, "timestampMs");
    const turnId = entry.turnId ?? null;
    const model = entry.model ?? null;

    this.db.exec("BEGIN IMMEDIATE");
    try {
      if (turnId !== null) {
        const existing = this.db
          .prepare(
            `SELECT id, turn_id AS turnId, tier, model, input_tokens AS inputTokens, output_tokens AS outputTokens,
                    usd, local_saved_usd AS localSavedUsd, created_at_ms AS createdAtMs
             FROM usage_events WHERE turn_id = ? LIMIT 1`,
          )
          .get(turnId) as unknown as TurnUsageRecord | undefined;
        if (existing) {
          this.db.exec("COMMIT");
          return existing;
        }
      }
      const res = this.db
        .prepare(
          `INSERT INTO usage_events
            (turn_id, tier, model, input_tokens, output_tokens, usd, local_saved_usd, created_at_ms)
           VALUES (?, ?, ?, ?, ?, ?, ?, ?)`,
        )
        .run(turnId, tier, model, inputTokens, outputTokens, usd, localSavedUsd, timestampMs);
      this.db.exec("COMMIT");
      return {
        id: Number(res.lastInsertRowid),
        turnId,
        tier,
        model,
        inputTokens,
        outputTokens,
        usd,
        localSavedUsd,
        createdAtMs: timestampMs,
      };
    } catch (error) {
      try {
        this.db.exec("ROLLBACK");
      } catch {
        // no active transaction left to roll back
      }
      throw error;
    }
  }

  summary(options: { sinceMs?: number } = {}): UsageLedgerSummary {
    if (this.closed) throw new Error("TurnUsageLedger is closed");
    let cutoffMs = 0;
    if (options.sinceMs !== undefined) {
      assertNonNegativeFinite(options.sinceMs, "sinceMs");
      // Values below 1e11 are durations in ms from now; larger values are absolute epoch ms timestamps.
      cutoffMs = options.sinceMs < 1e11 ? Date.now() - options.sinceMs : options.sinceMs;
    }

    const rows = this.db
      .prepare(
        `SELECT tier,
                COUNT(*) AS count,
                COALESCE(SUM(input_tokens), 0) AS inputTokens,
                COALESCE(SUM(output_tokens), 0) AS outputTokens,
                COALESCE(SUM(usd), 0) AS usd,
                COALESCE(SUM(local_saved_usd), 0) AS localSavedUsd
         FROM usage_events
         WHERE created_at_ms >= ?
         GROUP BY tier`,
      )
      .all(cutoffMs) as unknown as Array<{
      tier: string;
      count: number;
      inputTokens: number;
      outputTokens: number;
      usd: number;
      localSavedUsd: number;
    }>;

    const byTier: Record<string, TierUsageSummary> = {};
    for (const t of ALL_TIERS) byTier[t] = { usd: 0, localSavedUsd: 0, inputTokens: 0, outputTokens: 0, count: 0 };

    let totalUsd = 0;
    let localSavedUsd = 0;
    let totalInputTokens = 0;
    let totalOutputTokens = 0;
    let count = 0;

    for (const row of rows) {
      const bucket: TierUsageSummary = {
        usd: row.usd,
        localSavedUsd: row.localSavedUsd,
        inputTokens: row.inputTokens,
        outputTokens: row.outputTokens,
        count: row.count,
      };
      byTier[row.tier] = bucket;
      totalUsd += row.usd;
      localSavedUsd += row.localSavedUsd;
      totalInputTokens += row.inputTokens;
      totalOutputTokens += row.outputTokens;
      count += row.count;
    }

    return {
      totalUsd,
      localSavedUsd,
      totalInputTokens,
      totalOutputTokens,
      count,
      byTier,
      perTier: { ...byTier },
    };
  }

  close(): void {
    if (!this.closed) {
      this.db.close();
      this.closed = true;
    }
  }
}
