import type { FreehandMeter } from "./transcript.ts";

function formatCompactTokens(tokens: number): string {
  if (tokens >= 1_000_000) return `${(tokens / 1_000_000).toFixed(2)}M`;
  if (tokens >= 1_000) return `${(tokens / 1_000).toFixed(1)}k`;
  return String(tokens);
}

/**
 * Formats Freehand's lightweight 1-line resource meter footer so the model
 * can self-monitor context pressure, spend, and latency on every turn.
 */
export function formatFreehandMeterLine(meter: FreehandMeter, transcriptPath?: string): string {
  const ctx = `${formatCompactTokens(meter.contextTokens)}/${formatCompactTokens(meter.contextWindow)} (${meter.usagePercent.toFixed(1)}%)`;
  const cost = `$${meter.totalCostUsd.toFixed(4)}`;
  const elapsed = `${(meter.lastElapsedMs / 1000).toFixed(2)}s`;
  const base = `[freehand-meter] turn=${meter.turn} | ctx=${ctx} | cost=${cost} | last=${elapsed}`;
  return transcriptPath ? `${base} | transcript=${transcriptPath}` : base;
}
