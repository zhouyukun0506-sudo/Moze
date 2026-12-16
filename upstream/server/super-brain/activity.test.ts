import { describe, expect, it } from "vitest";
import type { RouteContext } from "../routes/table.ts";
import {
  doneSuperBrainTool,
  lastSuperBrainActivity,
  runningStatus,
  runningSuperBrainTool,
  statusFromVerdict,
} from "./activity.ts";
import { createSuperBrainRoutes } from "./routes.ts";
import type { CouncilVerdict, SuperBrainConfig } from "./council.ts";
import type { SemanticWatchdog } from "./watchdog.ts";

const verdict: CouncilVerdict = {
  mode: "multi_terminal",
  triggeredBy: "high_stakes",
  fastPass: false,
  roundsUsed: 2,
  terminals: [
    { id: "t-proposer", role: "proposer", modelLabel: "opencode/fast", ok: true, output: "Plan A", elapsedMs: 120 },
    { id: "t-skeptic", role: "skeptic", modelLabel: "opencode/fast", ok: true, output: "CHALLENGE: check B", elapsedMs: 90 },
    { id: "t-verifier", role: "verifier", modelLabel: "opencode/fast", ok: true, output: "Run tsc", elapsedMs: 80 },
  ],
  decision: "Directive: verify first.",
  antiPatternNote: "[super-brain-breakout] AVOID: guess",
  injectedPromptBlock: "[super-brain-council]\nDirective: verify first.",
  elapsedMs: 500,
  at: "2026-01-01T00:00:00.000Z",
};

describe("super-brain activity rows", () => {
  it("builds a running row and a done row with every terminal intact", () => {
    const startedAt = 1_000;
    const running = runningSuperBrainTool({ triggeredBy: "high_stakes", startedAt });
    expect(running.superBrain).toMatchObject({
      phase: "running",
      triggeredBy: "high_stakes",
      roundsUsed: 0,
      terminals: [],
    });
    expect(running.ok).toBe(true);

    const done = doneSuperBrainTool(verdict, startedAt, startedAt + 1_250);
    expect(done.superBrain).toMatchObject({
      phase: "done",
      triggeredBy: "high_stakes",
      mode: "multi_terminal",
      roundsUsed: 2,
      elapsedMs: 1_250,
      decision: "Directive: verify first.",
    });
    expect(done.superBrain?.fastPass).toBe(undefined);
    expect(done.superBrain?.terminals).toHaveLength(3);
    expect(done.superBrain?.terminals[1]).toMatchObject({ role: "skeptic", ok: true, output: "CHALLENGE: check B" });
    expect(done.name).toContain("multi-terminal");
    expect(done.name).toContain("2 rounds");
  });

  it("queries the newest persisted super-brain row across a refresh", () => {
    const messages = [
      { id: "m1", kind: "text", at: 1 },
      { id: "m2", kind: "activity", at: 2, tool: runningSuperBrainTool({ triggeredBy: "watchdog_stuck", startedAt: 10 }) },
      { id: "m3", kind: "activity", at: 3, tool: doneSuperBrainTool(verdict, 10, 20) },
    ];
    const found = lastSuperBrainActivity(messages);
    expect(found?.messageId).toBe("m3");
    expect(found?.activity.phase).toBe("done");
    expect(found?.activity.decision).toBe("Directive: verify first.");
    expect(lastSuperBrainActivity([])).toBeNull();
  });

  it("keeps the status endpoint in sync with the persisted verdict", async () => {
    const statuses = new Map([["th-1", statusFromVerdict(verdict, { startedAt: 1_000, messageId: "m3", now: 1_500 })]]);
    let payload: unknown;
    const handler = createSuperBrainRoutes({
      config: () => ({ enabled: true, triggerMode: "high_stakes", openingReply: false }) as SuperBrainConfig,
      watchdog: { snapshot: () => ({ stuck: false }) } as unknown as SemanticWatchdog,
      statuses,
      recordStatus: (threadId, status) => statuses.set(threadId, status),
      runner: { generateText: async () => null },
      defaultSelection: () => ({ instanceId: "opencode", model: "fast" }),
    });
    const json: RouteContext["json"] = (_res, _status, body) => { payload = body; };
    await handler({
      method: "GET",
      path: "/api/super-brain/status",
      json,
    } as never);
    const body = payload as {
      config: Record<string, unknown>;
      threads: Array<{ threadId: string; phase: string; lastVerdict: Record<string, unknown> & { terminals: unknown[] } }>;
    };
    expect(body.config.openingReply).toBe(false);
    expect(body.threads[0]).toMatchObject({ threadId: "th-1", phase: "done" });
    expect(body.threads[0]!.lastVerdict).toMatchObject({
      messageId: "m3",
      roundsUsed: 2,
      elapsedMs: 500,
      decision: "Directive: verify first.",
    });
    expect(body.threads[0]!.lastVerdict.terminals).toHaveLength(3);
  });

  it("reports a running thread before any verdict exists", () => {
    const status = runningStatus({ triggeredBy: "manual_always", startedAt: 42, messageId: "m-running", now: 50 });
    expect(status).toMatchObject({ phase: "running", triggeredBy: "manual_always", messageId: "m-running", roundsUsed: 0 });
  });
});
