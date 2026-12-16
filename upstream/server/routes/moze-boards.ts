import { pipeline } from "node:stream/promises";
import { ATTACHMENTS_DIR, FILE_MAX_BYTES } from "../attachments.ts";
import { openMessageFile } from "../message-file.ts";
import { BoardError, boardCreate, boardEdit, boardSummary, boardToolInput, parseBoardBlock, type MozeBoards } from "../moze-boards.ts";
import type { createMozeGoUsage } from "../moze-go-usage.ts";
import { ownerOrAdmin, type RequestAuth } from "../request-auth.ts";
import { PASS, type RouteContext, type RouteHandler } from "./table.ts";

const boardsPath = "/api/moze/boards";
const route = /^\/api\/moze\/boards\/([\w-]+)(?:\/(changes)|\/blocks\/([\w-]+)(?:\/files\/(\d+))?)?$/u;
const toolRoute = /^\/api\/internal\/moze-board\/(list|create|put)$/u;

function parseQueryVersion(raw: string | null, message: string): number | undefined {
  if (raw === null) return undefined;
  if (!/^\d{1,16}$/u.test(raw)) throw new BoardError(400, message);
  const value = Number(raw);
  if (!Number.isSafeInteger(value)) throw new BoardError(400, message);
  return value;
}

function parseBodyVersion(raw: unknown, message: string): number | undefined {
  if (raw === undefined) return undefined;
  if (typeof raw !== "number" || !Number.isSafeInteger(raw) || raw < 0) throw new BoardError(400, message);
  return raw;
}

async function readDeleteBody(req: RouteContext["req"], readBody: RouteContext["readBody"]): Promise<Record<string, unknown>> {
  try {
    const body = await readBody(req, 4096);
    return body && typeof body === "object" && !Array.isArray(body) ? body as Record<string, unknown> : {};
  } catch (error) {
    const status = (error as { status?: unknown }).status;
    if (typeof status === "number") throw new BoardError(400, "Invalid JSON body.");
    throw error;
  }
}

export function mozeBoardRoutes(deps: {
  boards: MozeBoards;
  on: () => boolean;
  hasThread: (auth: RequestAuth, threadId: string) => boolean;
  hasRoutine: (routineId: string) => boolean;
  usage: ReturnType<typeof createMozeGoUsage>;
}): RouteHandler {
  return async ({ req, res, url, path, method, auth, json, readBody }) => {
    if (!deps.on() || path !== "/api/moze/opencode-go/usage" && path !== boardsPath && !path.startsWith(boardsPath + "/")) return PASS;
    if (!ownerOrAdmin(auth)) return json(res, 403, { error: "The workspace owner can open these boards." });
    res.setHeader("Cache-Control", "private, no-store");
    if (path === "/api/moze/opencode-go/usage" && method === "GET") {
      return json(res, 200, await deps.usage(url.searchParams.get("refresh") === "1"));
    }
    const { boards } = deps;
    try {
      const visible = (threadId?: string) => !threadId || deps.hasThread(auth, threadId);
      if (path === boardsPath && method === "GET") {
        const thread = url.searchParams.get("threadId");
        return json(res, 200, { boards: boards.list().filter((row) => !thread || row.threadId === thread || row.linkedThreadIds?.includes(thread)).map(boardSummary) });
      }
      if (path === boardsPath && method === "POST") {
        const body = boardCreate.safeParse(await readBody(req));
        if (!body.success) throw new BoardError(400, "Provide a title and an optional conversation ID.");
        if (!visible(body.data.threadId)) throw new BoardError(404, "No such conversation.");
        return json(res, 201, { board: boards.create(body.data) });
      }

      const match = route.exec(path);
      if (!match) return PASS;
      const [, boardId, changes, blockId, fileIndex] = match;
      const board = boards.get(boardId!);
      if (changes && method === "GET") {
        const after = Number(url.searchParams.get("after") ?? 0);
        if (!Number.isSafeInteger(after) || after < 0) throw new BoardError(400, "Invalid board revision.");
        if (after === board.revision) {
          const disconnect = new AbortController();
          const close = () => disconnect.abort();
          res.once("close", close);
          try { await boards.wait(board.id, after, disconnect.signal); }
          finally { res.removeListener("close", close); }
          if (disconnect.signal.aborted) return;
        }
        return json(res, 200, boards.changes(board.id, after));
      }
      if (changes) return PASS;
      if (blockId && fileIndex !== undefined && method === "GET") {
        const block = board.blocks.find((item) => item.id === blockId);
        const attachment = block?.type === "attachment" ? block.content.attachments[Number(fileIndex)] : undefined;
        if (!attachment) throw new BoardError(404, "No such attachment.");
        const file = await openMessageFile(attachment.path, [ATTACHMENTS_DIR], FILE_MAX_BYTES);
        try {
          res.writeHead(200, {
            "Content-Type": file.mime,
            "Content-Length": String(file.bytes),
            "Content-Disposition": "attachment",
            "X-Content-Type-Options": "nosniff",
          });
          if (file.bytes === 0) { res.end(); return; }
          try { await pipeline(file.handle.createReadStream({ autoClose: false }), res); }
          catch { res.destroy(); }
        } finally { await file.handle.close(); }
        return;
      }
      if (fileIndex !== undefined) return PASS;
      if (blockId && method === "PUT") {
        const body = await readBody(req);
        const { expectedVersion, ...raw } = body ?? {};
        if (expectedVersion !== undefined && (typeof expectedVersion !== "number" || !Number.isSafeInteger(expectedVersion) || expectedVersion < 0)) {
          throw new BoardError(400, "Invalid block version.");
        }
        const input = parseBoardBlock(raw);
        await verifyAttachments(input);
        return json(res, 200, { block: boards.put(board.id, blockId, input, { author: "person" }, expectedVersion), revision: boards.get(board.id).revision });
      }
      if (blockId && method === "DELETE") {
        const body = await readDeleteBody(req, readBody);
        const query = url.searchParams.get("expectedVersion");
        const expectedVersion = query !== null
          ? parseQueryVersion(query, "Invalid block version.")
          : parseBodyVersion(body.expectedVersion, "Invalid block version.");
        return json(res, 200, { revision: boards.remove(board.id, blockId, expectedVersion).revision });
      }
      if (blockId) return PASS;
      if (method === "DELETE") {
        const body = await readDeleteBody(req, readBody);
        const query = url.searchParams.get("expectedRevision");
        const expectedRevision = query !== null
          ? parseQueryVersion(query, "Invalid board revision.")
          : parseBodyVersion(body.expectedRevision, "Invalid board revision.");
        return json(res, 200, { ok: true, removedBoardId: boards.removeBoard(board.id, expectedRevision).id });
      }
      if (method === "GET") return json(res, 200, { board });
      if (method === "PATCH") {
        const body = boardEdit.safeParse(await readBody(req));
        if (!body.success) throw new BoardError(400, "Invalid board edit.");
        if (!visible(body.data.linkThreadId)) throw new BoardError(404, "No such conversation.");
        if (body.data.routineIds?.some((routineId) => !deps.hasRoutine(routineId))) throw new BoardError(404, "No such task.");
        return json(res, 200, { board: boards.edit(board.id, body.data) });
      }
      return PASS;
    } catch (error) {
      if (error instanceof BoardError) return json(res, error.status, { error: error.message });
      throw error;
    }
  };
}

async function verifyAttachments(input: ReturnType<typeof parseBoardBlock>) {
  if (input.type !== "attachment") return;
  for (const entry of input.content.attachments) {
    try {
      const file = await openMessageFile(entry.path, [ATTACHMENTS_DIR], FILE_MAX_BYTES);
      await file.handle.close();
    } catch {
      throw new BoardError(400, "First upload the file to Moze or attach it to this conversation.");
    }
  }
}

export function mozeBoardToolRoute(deps: {
  boards: MozeBoards;
  on: boolean;
  threadId: string;
  routineId?: string;
  webhookId?: string;
  mayCreate: boolean;
  requireActive: () => void;
  ownsAttachment: (path: string) => boolean;
  read: () => Promise<unknown>;
}): RouteHandler {
  return async ({ path, method, res, json }) => {
    const match = toolRoute.exec(path);
    if (!match || method !== "POST" || !deps.on) return PASS;
    const { boards, threadId, routineId, webhookId } = deps;
    const canWrite = (row: ReturnType<MozeBoards["get"]>) => row.threadId === threadId ||
      row.linkedThreadIds?.includes(threadId) || Boolean((routineId && row.routineIds.includes(routineId)) || (webhookId && row.routineIds.includes(webhookId)));
    try {
      const parsed = boardToolInput.safeParse(await deps.read());
      if (!parsed.success) throw new BoardError(400, "Invalid board tool arguments.");
      const body = parsed.data;
      deps.requireActive();
      if (match[1] === "list") {
        return json(res, 200, { boards: boards.list().filter(canWrite).map((row) => ({
          ...boardSummary(row), blocks: row.blocks.map(({ id, title, type, author }) => ({ id, title, type, author })),
        })) });
      }
      if (match[1] === "create") {
        if (!deps.mayCreate) throw new BoardError(403, "Add results to a board the owner connected to this task.");
        if (!body.title) throw new BoardError(400, "A board title is required.");
        const existing = boards.list().find((row) => row.threadId === threadId && row.title === body.title);
        return json(res, 200, { board: boardSummary(existing ?? boards.create({ threadId, title: body.title })) });
      }
      if (!body.board_id || !body.block_id) throw new BoardError(400, "A board and stable block ID are required.");
      if (body.expected_version !== undefined && body.expectedVersion !== undefined && body.expected_version !== body.expectedVersion) {
        throw new BoardError(400, "Conflicting block versions.");
      }
      const expectedVersion = body.expectedVersion ?? body.expected_version;
      const board = boards.get(body.board_id);
      if (!canWrite(board)) throw new BoardError(404, "No board is available to this conversation or task.");
      const input = parseBoardBlock(body.block);
      if (input.type === "task") throw new BoardError(403, "Task run cards are provided automatically.");
      if (input.type === "attachment" && input.content.attachments.some(({ path }) => !deps.ownsAttachment(path))) {
        throw new BoardError(403, "Attach this file to the current conversation first.");
      }
      await verifyAttachments(input);
      deps.requireActive();
      return json(res, 200, { block: boards.put(board.id, body.block_id, input, { author: "agent", sourceThreadId: threadId }, expectedVersion) });
    } catch (error) {
      if (error instanceof BoardError) return json(res, error.status, { error: error.message });
      throw error;
    }
  };
}
