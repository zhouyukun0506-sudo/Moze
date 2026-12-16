import { afterEach, expect, it, vi } from "vitest";
import type { WireSuperBrainActivity } from "../../shared/wire-tool.ts";
import type { CouncilTextRunner, SuperBrainConfig } from "./council.ts";
import { LiveCouncil } from "./live.ts";
import { SemanticWatchdog } from "./watchdog.ts";

afterEach(() => { vi.useRealTimers(); });

function scenario(mode: SuperBrainConfig["triggerMode"] = "always", generateText: CouncilTextRunner["generateText"] = async () => "Check the result") {
  const rows = new Map<string, WireSuperBrainActivity>();
  const config = { enabled: true, triggerMode: mode };
  const state = { current: true, blocked: false };
  const watchdog = new SemanticWatchdog();
  const steer = vi.fn(async (): Promise<"steered" | "refused" | "indeterminate"> => "steered");
  const live = new LiveCouncil({
    generation: "request", instanceId: "test", model: "fixture", request: "Test the export.",
    config: () => config, assessment: () => watchdog.assess("test"),
    current: () => state.current, blocked: () => state.blocked,
    steer, runner: { generateText },
    write: (tool, _, id = String(rows.size)) => { rows.set(id, tool.superBrain!); return id; },
    resolvedLoop: () => watchdog.reset("test"),
  });
  live.start("turn");
  const step = (i: number, ok = true) => {
    watchdog.recordToolOutcome({ threadId: "test", toolName: "read", ok });
    live.tool("turn", String(i), "read", ok);
  };
  return { live, rows, step, state, config, steer };
}

it("uses fresh results, deduplicates events, and caps checks without blocking user follow-ups", async () => {
  const { live, rows, step, steer } = scenario();
  step(1); step(1); live.tool("stale", "2", "Read", true);
  expect(rows.size).toBe(0);
  step(2);
  await vi.waitFor(() => expect(rows.get("0")?.delivery).toBe("steered"));
  expect(rows.get("0")?.checkpoint).toBe("tool_progress");
  live.followUp("Also cover exports");
  await vi.waitFor(() => expect(rows.get("1")?.delivery).toBe("steered"));
  expect(rows.get("1")?.checkpoint).toBe("follow_up");
  for (let i = 3; i < 20; i++) step(i);
  expect(steer).toHaveBeenCalledTimes(2);
  live.stop();
});

it("reacts to three consecutive failures inside the turn and honors the configured mode", async () => {
  const { live, rows, step } = scenario("on_stuck");
  step(1); step(2); step(3, false); step(4, false);
  expect(rows.size).toBe(0);
  step(5, false);
  await vi.waitFor(() => expect(rows.get("0")).toMatchObject({ checkpoint: "loop", delivery: "steered", triggeredBy: "watchdog_stuck" }));
  step(6, false);
  expect(rows.size).toBe(1);
  live.stop();
});

it("reevaluates high stakes on a new instruction", async () => {
  const { live, rows, step } = scenario("high_stakes");
  step(1); step(2);
  expect(rows.size).toBe(0);
  live.followUp("计划重构这一段");
  await vi.waitFor(() => expect(rows.get("0")?.triggeredBy).toBe("high_stakes"));
  live.stop();
});

it.each(["refused", "indeterminate"] as const)("does not replay a %s steer", async (result) => {
  const { live, rows, steer, step } = scenario();
  steer.mockResolvedValue(result);
  step(1); step(2);
  await vi.waitFor(() => expect(rows.get("0")?.delivery).toBe(result));
  live.followUp("now check logs");
  expect(steer).toHaveBeenCalledTimes(1);
  live.stop();
});

it.each(["disabled", "blocked", "new generation", "stopped"] as const)("discards late results when %s", async (reason) => {
  vi.useFakeTimers();
  let signal: AbortSignal | undefined;
  const { live, step, config, rows, state, steer } = scenario("always", async (_i, _m, _p, opts) => {
    signal = opts?.signal;
    await new Promise(resolve => setTimeout(resolve, 100));
    return "late advice";
  });
  step(1); step(2);
  expect(rows.get("0")?.phase).toBe("running");
  if (reason === "disabled") config.enabled = false;
  if (reason === "blocked") state.blocked = true;
  if (reason === "new generation") state.current = false;
  if (reason === "stopped") { live.stop(); expect(signal?.aborted).toBe(true); }
  await vi.advanceTimersByTimeAsync(300);
  expect(rows.get("0")?.delivery).toBe("expired");
  expect(steer).not.toHaveBeenCalled();
  live.stop();
});

it("keeps a fast review when another terminal times out and skips tasks already answering", async () => {
  vi.useFakeTimers();
  const run = scenario("always", async (_i, _m, p) => p.includes("Terminal A") ? "fast report" : new Promise(() => {}));
  const reply = scenario();
  reply.live.answering("turn");
  await vi.advanceTimersByTimeAsync(36_500);
  expect(run.rows.get("0")).toMatchObject({ decision: "[proposer] fast report", delivery: "steered", checkpoint: "long_running" });
  expect(reply.rows.size).toBe(0);
  run.live.stop(); reply.live.stop();
});
