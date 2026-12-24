import { z } from "zod";
import { LocalLlmError, type MozeLocalLlm, type ResolvedLocalWorker } from "../moze-local-llm.ts";
import { ownerOrAdmin } from "../request-auth.ts";
import type { Message } from "../store.ts";
import { PASS, type RouteHandler } from "./table.ts";

const basePath = "/api/moze/local-llm";

const humanizeBodySchema = z.object({
  text: z.string().trim().min(1).max(12_000),
  context: z.string().max(1_000).optional(),
  systemPrompt: z.string().max(4_000).optional(),
}).strict();

const messageTargetSchema = z.object({
  threadId: z.string().trim().min(1).max(200),
  messageId: z.string().trim().min(1).max(200),
}).strict();

export function mozeLocalLlmRoutes(deps: {
  localLlm: MozeLocalLlm;
  on: () => boolean;
  store: {
    activePath: (threadId: string) => Message[];
    messagesFor: (threadId: string) => Message[];
    patchMessage: (threadId: string, messageId: string, patch: Partial<Message>) => Message | null;
  };
  syncInstance: (config: ReturnType<MozeLocalLlm["getConfig"]>) => Promise<void>;
  workerSummary?: (config: ReturnType<MozeLocalLlm["getConfig"]>) => {
    worker: ResolvedLocalWorker | null;
    autoWorker?: ResolvedLocalWorker | null;
    availableWorkers: Array<{ instanceId: string; displayName: string; defaultModel: string }>;
  };
}): RouteHandler {
  return async ({ req, res, path, method, auth, json, readBody }) => {
    if (!deps.on() || (path !== basePath && !path.startsWith(`${basePath}/`))) return PASS;
    if (!ownerOrAdmin(auth)) {
      return json(res, 403, { error: "The workspace owner can manage local model settings." });
    }
    res.setHeader("Cache-Control", "private, no-store");
    const { localLlm, store } = deps;

    try {
      if (path === `${basePath}/config` && method === "GET") {
        const config = localLlm.getConfig();
        const health = await localLlm.health();
        if (health.reachable) await deps.syncInstance(config);
        const workerInfo = deps.workerSummary?.(config);
        return json(res, 200, { config, health, ...localLlm.externalStatus(), ...(workerInfo ?? {}) });
      }
      if (path === `${basePath}/config` && method === "PUT") {
        const body = await readBody(req, 32_768);
        const previous = localLlm.getConfig();
        const config = localLlm.saveConfig(body);
        try {
          await deps.syncInstance(config);
        } catch (error) {
          try {
            if (typeof localLlm.restoreConfig === "function") {
              localLlm.restoreConfig(previous);
            } else {
              const { updatedAt: _updatedAt, ...previousPatch } = previous;
              localLlm.saveConfig(previousPatch);
            }
          } catch {
            // Best-effort rollback: the sync failure below remains the actionable error.
          }
          throw new LocalLlmError(
            error instanceof LocalLlmError ? error.status : 500,
            error instanceof Error && error.message ? error.message : "Failed to sync local model instance.",
          );
        }
        const health = await localLlm.health();
        const workerInfo = deps.workerSummary?.(config);
        return json(res, 200, { config, health, ...localLlm.externalStatus(), ...(workerInfo ?? {}) });
      }
      if (path === `${basePath}/humanize` && method === "POST") {
        const parsed = humanizeBodySchema.safeParse(await readBody(req, 65_536));
        if (!parsed.success) {
          throw new LocalLlmError(400, parsed.error.issues[0]?.message ?? "Invalid humanize request.");
        }
        return json(res, 200, await localLlm.humanizeText(parsed.data));
      }
      if (path === `${basePath}/messages/humanize` && method === "POST") {
        const parsed = messageTargetSchema.safeParse(await readBody(req, 8_192));
        if (!parsed.success) {
          throw new LocalLlmError(400, parsed.error.issues[0]?.message ?? "Invalid message reference.");
        }
        const { threadId, messageId } = parsed.data;
        if (res.destroyed) return;
        const request = new AbortController();
        const disconnected = () => request.abort();
        res.once("close", disconnected);
        try {
          const result = await localLlm.streamHumanizeMessage({
            store,
            threadId,
            messageId,
            mode: "manual",
            signal: request.signal,
          });
          return json(res, 200, result);
        } catch (error) {
          if (!request.signal.aborted) throw error;
        } finally {
          res.off("close", disconnected);
        }
        return;
      }
      if (path === `${basePath}/messages/revert` && method === "POST") {
        const parsed = messageTargetSchema.safeParse(await readBody(req, 8_192));
        if (!parsed.success) {
          throw new LocalLlmError(400, parsed.error.issues[0]?.message ?? "Invalid message reference.");
        }
        const { threadId, messageId } = parsed.data;
        localLlm.cancelHumanize(threadId, messageId);
        const msg = store.messagesFor(threadId).find((row) => row.id === messageId);
        if (!msg) throw new LocalLlmError(404, "Message not found.");
        if (!msg.humanized?.originalText) {
          return json(res, 200, { message: msg });
        }
        const updated = store.patchMessage(threadId, messageId, {
          text: msg.humanized.originalText,
          humanized: undefined,
        });
        return json(res, 200, { message: updated });
      }
      return PASS;
    } catch (error) {
      if (error instanceof LocalLlmError) return json(res, error.status, { error: error.message });
      throw error;
    }
  };
}
