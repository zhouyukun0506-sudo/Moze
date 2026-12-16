import { z } from "zod";
import { PASS, type RouteHandler } from "../routes/table.ts";
import { statusFromVerdict, type SuperBrainStatusEntry } from "./activity.ts";
import { runSuperBrainCouncil, type CouncilTextRunner, type SuperBrainConfig } from "./council.ts";
import type { SemanticWatchdog } from "./watchdog.ts";

const deliberateSchema = z.object({
  threadId: z.string().optional(),
  prompt: z.string().min(1).max(10_000),
  evidence: z.string().max(10_000).optional(),
  instanceId: z.string().optional(),
  model: z.string().optional(),
});

const resetSchema = z.object({
  threadId: z.string().min(1),
});

function lastVerdict(status: SuperBrainStatusEntry) {
  return {
    phase: status.phase,
    checkpoint: status.checkpoint,
    delivery: status.delivery,
    mode: status.mode,
    triggeredBy: status.triggeredBy,
    fastPass: status.fastPass === true,
    roundsUsed: status.roundsUsed,
    elapsedMs: status.elapsedMs,
    terminals: status.terminals,
    decision: status.decision,
    ...(status.antiPatternNote ? { antiPatternNote: status.antiPatternNote } : {}),
    startedAt: status.startedAt,
    updatedAt: status.updatedAt,
    ...(status.messageId ? { messageId: status.messageId } : {}),
  };
}

export function createSuperBrainRoutes(deps: {
  config: () => SuperBrainConfig | undefined;
  watchdog: SemanticWatchdog;
  statuses: ReadonlyMap<string, SuperBrainStatusEntry>;
  recordStatus: (threadId: string, status: SuperBrainStatusEntry) => void;
  runner: CouncilTextRunner;
  defaultSelection: () => { instanceId: string; model: string };
  transcriptPathFor?: (threadId: string) => { path: string; botId: string } | null;
}): RouteHandler {
  return async ({ req, res, path, method, json, readBody }) => {
    if (method === "GET" && path === "/api/super-brain/status") {
      const cfg = deps.config();
      const threshold = cfg?.semanticLoopThreshold ?? 0.82;
      const threads: Array<Record<string, unknown>> = [];
      for (const [threadId, status] of deps.statuses.entries()) {
        threads.push({
          threadId,
          phase: status.phase,
          watchdog: deps.watchdog.snapshot(threadId, threshold),
          status: lastVerdict(status),
          lastVerdict: lastVerdict(status),
        });
      }
      return json(res, 200, {
        config: {
          enabled: cfg?.enabled === true,
          triggerMode: cfg?.triggerMode ?? "on_stuck",
          openingReply: cfg?.openingReply === true,
          preferredFastEngine: cfg?.preferredFastEngine ?? null,
          maxDebateRounds: cfg?.maxDebateRounds ?? 2,
          semanticLoopThreshold: threshold,
          terminalCount: cfg?.terminals?.length ?? 3,
        },
        threads,
      });
    }

    if (method === "POST" && path === "/api/super-brain/deliberate") {
      const parsed = deliberateSchema.safeParse(await readBody(req, 32_768));
      if (!parsed.success) return json(res, 400, { error: parsed.error.message });
      const fallback = deps.defaultSelection();
      const targetThread = parsed.data.threadId?.trim();
      const fh = targetThread ? deps.transcriptPathFor?.(targetThread) : null;
      const verdict = await runSuperBrainCouncil({
        cfg: deps.config(),
        triggeredBy: "on_demand",
        userRequest: parsed.data.prompt,
        evidence: parsed.data.evidence,
        fallbackInstanceId: parsed.data.instanceId?.trim() || fallback.instanceId,
        fallbackModel: parsed.data.model?.trim() || fallback.model,
        runner: deps.runner,
        ...(fh ? { freehandTranscriptPath: fh.path, botId: fh.botId, threadId: targetThread } : {}),
      });
      if (targetThread) {
        deps.recordStatus(targetThread, statusFromVerdict(verdict, {
          startedAt: Date.now() - verdict.elapsedMs,
        }));
      }
      return json(res, 200, { ok: true, verdict });
    }

    if (method === "POST" && path === "/api/super-brain/reset") {
      const parsed = resetSchema.safeParse(await readBody(req, 4096));
      if (!parsed.success) return json(res, 400, { error: parsed.error.message });
      deps.watchdog.reset(parsed.data.threadId);
      return json(res, 200, { ok: true });
    }

    return PASS;
  };
}
