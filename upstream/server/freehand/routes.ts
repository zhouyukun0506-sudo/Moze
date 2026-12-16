import { z } from "zod";
import { PASS, type RouteHandler } from "../routes/table.ts";
import {
  freehandTranscriptPath,
  readFreehandTranscript,
  resetFreehandTranscript,
  type FreehandConfig,
} from "./transcript.ts";

const resetSchema = z.object({
  botId: z.string().min(1),
  threadId: z.string().min(1),
});

export function createFreehandRoutes(deps: {
  dataDir: string;
  config: () => FreehandConfig | undefined;
  bots: () => ReadonlyArray<{ id: string; name: string; threadId: string; cwd?: string | null }>;
  threadCwd: (botId: string, threadId: string) => string | null | undefined;
}): RouteHandler {
  return async ({ req, res, path, method, json, readBody }) => {
    if (method === "GET" && path === "/api/freehand/status") {
      const cfg = deps.config() ?? {};
      const summaries = deps.bots().map((bot) => {
        const cwd = deps.threadCwd(bot.id, bot.threadId) ?? bot.cwd;
        const filePath = freehandTranscriptPath({
          dataDir: deps.dataDir,
          botId: bot.id,
          threadId: bot.threadId,
          cwd,
        });
        const doc = readFreehandTranscript(filePath, bot.id, bot.threadId);
        return {
          botId: bot.id,
          botName: bot.name,
          threadId: bot.threadId,
          transcriptPath: filePath,
          entryCount: doc.entries.length,
          meter: doc.meter,
        };
      });
      return json(res, 200, {
        experimental: true,
        config: {
          enabled: cfg.enabled === true,
          minimalPrompt: cfg.minimalPrompt !== false,
          editableTranscript: cfg.editableTranscript !== false,
          resourceMeter: cfg.resourceMeter !== false,
          singleBashSurface: cfg.singleBashSurface === true,
        },
        bots: summaries,
      });
    }

    if (method === "GET" && path === "/api/freehand/transcript") {
      const url = new URL(req.url ?? "/", "http://127.0.0.1");
      const botId = url.searchParams.get("botId")?.trim() ?? "";
      const threadId = url.searchParams.get("threadId")?.trim() ?? "";
      if (!botId || !threadId) return json(res, 400, { error: "botId and threadId are required" });
      const cwd = deps.threadCwd(botId, threadId);
      const filePath = freehandTranscriptPath({ dataDir: deps.dataDir, botId, threadId, cwd });
      const doc = readFreehandTranscript(filePath, botId, threadId);
      return json(res, 200, { transcriptPath: filePath, ...doc });
    }

    if (method === "POST" && path === "/api/freehand/reset") {
      const parsed = resetSchema.safeParse(await readBody(req, 4096));
      if (!parsed.success) return json(res, 400, { error: parsed.error.message });
      const cwd = deps.threadCwd(parsed.data.botId, parsed.data.threadId);
      const filePath = freehandTranscriptPath({
        dataDir: deps.dataDir,
        botId: parsed.data.botId,
        threadId: parsed.data.threadId,
        cwd,
      });
      const removed = resetFreehandTranscript(filePath);
      return json(res, 200, { ok: true, removed, transcriptPath: filePath });
    }

    return PASS;
  };
}
