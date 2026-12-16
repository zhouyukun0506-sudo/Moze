import { randomUUID } from "node:crypto";
import { EventEmitter } from "node:events";
import { readFileSync, renameSync, rmSync, writeFileSync } from "node:fs";
import { join } from "node:path";
import { z } from "zod";
import type { RoutineRun } from "../shared/routines.ts";

const id = z.string().regex(/^[\w-]{1,100}$/u);
const title = z.string().trim().min(1).max(160);
const markdown = z.string().max(48_000);
const fields = {
  title,
  section: z.string().trim().max(100).optional(),
  pinned: z.boolean().optional(),
};
const data = z.union([z.string().max(2000), z.number().finite(), z.boolean(), z.null()]);
const webLink = z.url({ protocol: /^https?$/u }).max(4_096);
const attachment = z.object({ path: z.string().min(1).max(4096), name: title, mime: z.string().max(120).optional() }).strict();
const spec = z.object({ kind: z.string().min(1).max(50) }).catchall(z.unknown());
const block = z.discriminatedUnion("type", [
  z.object({ ...fields, type: z.literal("note"), content: z.object({ markdown }).strict() }).strict(),
  z.object({ ...fields, type: z.literal("markdown"), content: z.object({ markdown }).strict() }).strict(),
  z.object({ ...fields, type: z.literal("checklist"), content: z.object({
    items: z.array(z.object({ id, text: z.string().min(1).max(2000), done: z.boolean() }).strict()).max(100),
  }).strict() }).strict(),
  z.object({ ...fields, type: z.literal("attachment"), content: z.object({ attachments: z.array(attachment).min(1).max(20) }).strict() }).strict(),
  z.object({ ...fields, type: z.literal("link"), content: z.object({ url: webLink, label: title.optional() }).strict() }).strict(),
  z.object({ ...fields, type: z.literal("metric"), content: z.object({
    value: z.union([z.number().finite(), z.string().max(160)]), unit: z.string().max(80).optional(), detail: z.string().max(2000).optional(),
    delta: z.string().trim().max(60).optional(), trend: z.enum(["up", "down", "flat"]).optional(),
  }).strict() }).strict(),
  z.object({ ...fields, type: z.literal("table"), content: z.object({
    columns: z.array(z.string().max(160)).min(1).max(24), rows: z.array(z.array(data).max(24)).max(300),
  }).strict() }).strict(),
  z.object({ ...fields, type: z.enum(["chart", "function", "calculator", "interactive"]), content: z.object({ spec }).strict() }).strict(),
  z.object({ ...fields, type: z.literal("opencode-go"), content: z.object({}).strict() }).strict(),
  z.object({ ...fields, type: z.literal("usage"), content: z.object({
    service: z.string().trim().min(1).max(80),
    badge: z.string().trim().max(40).optional(),
    status: z.enum(["ok", "warning", "limit", "stale", "error"]).optional(),
    meters: z.array(z.object({
      label: z.string().trim().min(1).max(80),
      percent: z.number().finite().min(0).max(100).optional(),
      usedText: z.string().trim().max(120).optional(),
      resetsAt: z.string().trim().max(80).optional(),
      detail: z.string().trim().max(240).optional(),
      tone: z.enum(["normal", "good", "warn", "danger"]).optional(),
    }).strict()).min(1).max(12),
    note: z.string().max(500).optional(),
    updatedAt: z.union([z.number().finite(), z.string().max(80)]).optional(),
    refreshPrompt: z.string().trim().min(1).max(500).optional(),
  }).strict() }).strict(),
  z.object({ ...fields, type: z.literal("status"), content: z.object({
    summary: z.string().max(240).optional(),
    items: z.array(z.object({
      label: z.string().trim().min(1).max(80),
      state: z.enum(["ok", "warn", "error", "idle", "unknown"]),
      value: z.string().trim().max(120).optional(),
      detail: z.string().trim().max(240).optional(),
    }).strict()).min(1).max(20),
    updatedAt: z.union([z.number().finite(), z.string().max(80)]).optional(),
    refreshPrompt: z.string().trim().min(1).max(500).optional(),
  }).strict() }).strict(),
  z.object({ ...fields, type: z.literal("kv"), content: z.object({
    items: z.array(z.object({
      label: z.string().trim().min(1).max(80),
      value: z.string().max(500),
      copyable: z.boolean().optional(),
      badge: z.string().trim().max(40).optional(),
    }).strict()).min(1).max(30),
    note: z.string().max(500).optional(),
  }).strict() }).strict(),
  z.object({ ...fields, type: z.literal("progress"), content: z.object({
    percent: z.number().finite().min(0).max(100).optional(),
    summary: z.string().max(240).optional(),
    steps: z.array(z.object({
      label: z.string().trim().min(1).max(160),
      state: z.enum(["done", "active", "pending", "blocked", "skipped"]),
      detail: z.string().trim().max(240).optional(),
    }).strict()).min(1).max(20),
    refreshPrompt: z.string().trim().min(1).max(500).optional(),
  }).strict() }).strict(),
  z.object({ ...fields, type: z.literal("task"), content: z.object({
    name: title, status: z.string().max(40), threadId: id.optional(), botId: id.optional(), runId: id,
    startedAt: z.number().optional(), finishedAt: z.number().optional(), error: z.string().max(4000).optional(),
    trigger: z.string().max(40).optional(), output: z.string().max(6000).optional(),
  }).strict() }).strict(),
]);

export const boardCreate = z.object({ title, threadId: id.optional() }).strict();
export const boardEdit = z.object({
  title: title.optional(), order: z.array(id).max(250).optional(), routineIds: z.array(id).max(50).optional(),
  linkThreadId: id.optional(), unlinkThreadId: id.optional(),
  expectedRevision: z.number().int().nonnegative().optional(),
}).strict();
const expectedVersion = z.number().int().nonnegative();
export const boardToolInput = z.object({
  board_id: id.optional(), block_id: id.optional(), title: title.optional(), block: z.unknown().optional(),
  expected_version: expectedVersion.optional(), expectedVersion: expectedVersion.optional(),
}).strict();

type BlockInput = z.infer<typeof block>;
export type BoardBlock = BlockInput & {
  id: string;
  author: "person" | "agent" | "routine";
  sourceThreadId?: string;
  updatedAt: number;
  version: number;
};
type Summary = { id: string; title: string; threadId?: string; linkedThreadIds?: string[]; revision: number; updatedAt: number; routineIds: string[] };
export type MozeBoard = Summary & { blocks: BoardBlock[] };
type Change = {
  revision: number; board?: Summary; block?: BoardBlock; removedBlockId?: string; order?: string[];
};

export class BoardError extends Error {
  readonly status: number;
  constructor(status: number, message: string) {
    super(message);
    this.status = status;
  }
}

export function parseBoardBlock(raw: unknown) {
  if (Buffer.byteLength(JSON.stringify(raw) ?? "") > 96_000) throw new BoardError(413, "This board block is too large.");
  const result = block.safeParse(raw);
  if (!result.success) throw new BoardError(400, result.error.issues[0]?.message ?? "Invalid board block.");
  if (result.data.type === "table") {
    const { rows, columns } = result.data.content;
    if (rows.some((row) => row.length !== columns.length)) throw new BoardError(400, "A table row must have one cell per column.");
  }
  if (result.data.type === "checklist" && new Set(result.data.content.items.map((item) => item.id)).size !== result.data.content.items.length) {
    throw new BoardError(400, "Checklist item IDs must be unique.");
  }
  return result.data;
}

export function boardSummary(board: MozeBoard): Summary {
  const { blocks: _blocks, ...summary } = board;
  return summary;
}

export function createMozeBoards(dataDir: string) {
  const file = join(dataDir, "moze-presentation-boards.json");
  const boards = new Map<string, MozeBoard>();
  const deleted = new Set<string>();
  try {
    const raw = JSON.parse(readFileSync(file, "utf8")) as unknown;
    if (!raw || typeof raw !== "object" || Array.isArray(raw) || !Array.isArray((raw as { boards?: unknown }).boards)) {
      throw new Error("invalid boards file");
    }
    const saved = raw as { boards: unknown[]; deletedBoardIds?: unknown };
    if (saved.deletedBoardIds !== undefined && !Array.isArray(saved.deletedBoardIds)) {
      throw new Error("invalid deleted board list");
    }
    for (const boardId of (saved.deletedBoardIds as unknown[] | undefined) ?? []) {
      if (typeof boardId === "string") deleted.add(boardId);
    }
    for (const board of saved.boards) {
      if (board && typeof board === "object" && typeof (board as { id?: unknown }).id === "string" && !deleted.has((board as { id: string }).id)) {
        boards.set((board as { id: string }).id, board as MozeBoard);
      }
    }
  } catch (error) {
    if ((error as NodeJS.ErrnoException).code !== "ENOENT") {
      const stamp = new Date().toISOString().replace(/[:.]/gu, "-");
      const backup = `${file}.corrupt-${stamp}-${randomUUID().slice(0, 8)}`;
      const reason = error instanceof Error ? error.message : String(error);
      try {
        renameSync(file, backup);
        console.warn(`Moze boards: could not read ${file} (${reason}). Moved it to ${backup} and started with empty boards.`);
      } catch (renameError) {
        const renameReason = renameError instanceof Error ? renameError.message : String(renameError);
        console.warn(`Moze boards: could not read ${file} (${reason}) or quarantine it (${renameReason}). Started with empty boards.`);
      }
    }
  }
  const events = new EventEmitter();
  events.setMaxListeners(0);
  const journals = new Map<string, Change[]>();

  function persist(all: MozeBoard[]) {
    const temp = file + ".tmp";
    try {
      writeFileSync(temp, JSON.stringify({ boards: all, deletedBoardIds: [...deleted] }), { mode: 0o600 });
      renameSync(temp, file);
    } finally {
      rmSync(temp, { force: true });
    }
  }
  function commit(next: MozeBoard, change: Omit<Change, "revision">) {
    persist([...boards.values()].filter((board) => board.id !== next.id).concat(next));
    boards.set(next.id, next);
    const recent = journals.get(next.id) ?? [];
    recent.push({ ...change, revision: next.revision });
    journals.set(next.id, recent.slice(-80));
    events.emit(next.id);
    return next;
  }
  function get(boardId: string) {
    const board = deleted.has(boardId) ? undefined : boards.get(boardId);
    if (!board) throw new BoardError(404, "No such board.");
    return board;
  }
  function list() {
    return [...boards.values()].sort((a, b) => b.updatedAt - a.updatedAt);
  }
  function create({ title, threadId }: z.infer<typeof boardCreate>) {
    if (boards.size >= 250) throw new BoardError(409, "This workspace has reached its board limit.");
    const next = { id: randomUUID(), title, threadId, revision: 1, updatedAt: Date.now(), routineIds: [], blocks: [] };
    return commit(next, { board: boardSummary(next) });
  }
  function advance(board: MozeBoard) {
    return { ...board, revision: board.revision + 1, updatedAt: Date.now() };
  }
  function edit(boardId: string, edit: z.infer<typeof boardEdit>) {
    const current = get(boardId);
    if (edit.expectedRevision !== undefined && current.revision !== edit.expectedRevision) {
      throw new BoardError(409, "This board changed. Refresh it before applying the edit.");
    }
    let blocks = current.blocks;
    if (edit.order) {
      const lookup = new Map(blocks.map((item) => [item.id, item]));
      if (edit.order.length !== blocks.length || new Set(edit.order).size !== blocks.length || edit.order.some((key) => !lookup.has(key))) {
        throw new BoardError(409, "The board blocks changed. Refresh before reordering.");
      }
      blocks = edit.order.map((key) => lookup.get(key)!);
    }
    const linked = new Set(current.linkedThreadIds ?? []);
    if (edit.linkThreadId && edit.linkThreadId !== current.threadId) linked.add(edit.linkThreadId);
    if (edit.unlinkThreadId) linked.delete(edit.unlinkThreadId);
    if (linked.size > 32) throw new BoardError(409, "This board has reached its conversation limit.");
    const next = {
      ...advance(current), title: edit.title ?? current.title, linkedThreadIds: [...linked],
      routineIds: edit.routineIds ? [...new Set(edit.routineIds)] : current.routineIds, blocks,
    };
    return commit(next, { board: boardSummary(next), ...(edit.order ? { order: edit.order } : {}) });
  }
  function put(boardId: string, blockId: string, data: BlockInput, source: Pick<BoardBlock, "author" | "sourceThreadId">, expectedVersion?: number) {
    const current = get(boardId);
    const index = current.blocks.findIndex((item) => item.id === blockId);
    const previous = current.blocks[index];
    if (expectedVersion !== undefined && expectedVersion !== (previous?.version ?? 0)) {
      throw new BoardError(409, "This block changed. Refresh it before applying the edit.");
    }
    if (previous && source.author !== "person" && previous.author !== source.author) {
      throw new BoardError(409, "This block belongs to a person or another writer. Use a different block ID.");
    }
    const metadataOnly = previous && source.author === "person" && previous.type === data.type &&
      previous.title === data.title && JSON.stringify(previous.content) === JSON.stringify(data.content);
    const item: BoardBlock = {
      ...data, id: blockId, author: metadataOnly ? previous.author : source.author,
      sourceThreadId: source.sourceThreadId ?? previous?.sourceThreadId,
      section: data.section ?? previous?.section,
      pinned: source.author !== "person" && previous ? previous.pinned : data.pinned ?? previous?.pinned,
      updatedAt: Date.now(), version: (previous?.version ?? 0) + 1,
    };
    const blocks = [...current.blocks];
    if (index < 0) {
      if (blocks.length >= 250) throw new BoardError(409, "This board has reached its block limit.");
      blocks.push(item);
    } else {
      blocks[index] = item;
    }
    const next = { ...advance(current), blocks };
    commit(next, { block: item, board: boardSummary(next) });
    return item;
  }
  function remove(boardId: string, blockId: string, expectedVersion?: number) {
    const current = get(boardId);
    const target = current.blocks.find((item) => item.id === blockId);
    if (!target) throw new BoardError(404, "No such board block.");
    if (expectedVersion !== undefined && target.version !== expectedVersion) {
      throw new BoardError(409, "This block changed. Refresh it before deleting.");
    }
    const next = { ...advance(current), blocks: current.blocks.filter((item) => item.id !== blockId) };
    return commit(next, { removedBlockId: blockId, board: boardSummary(next) });
  }
  function removeBoard(boardId: string, expectedRevision?: number) {
    const board = get(boardId);
    if (expectedRevision !== undefined && board.revision !== expectedRevision) {
      throw new BoardError(409, "This board changed. Refresh it before deleting.");
    }
    deleted.add(boardId);
    try {
      persist([...boards.values()].filter((row) => row.id !== boardId));
    } catch (error) {
      deleted.delete(boardId);
      throw error;
    }
    boards.delete(boardId);
    journals.delete(boardId);
    events.emit(boardId);
    return board;
  }
  function changes(boardId: string, after: number) {
    const board = get(boardId);
    const journal = journals.get(boardId) ?? [];
    const revision = board.revision;
    if (after === revision) return { revision, changes: [] };
    if (after > revision || !journal.length || after < journal[0]!.revision - 1) return { revision, changes: [], board };
    if (after === 0) return { revision, changes: [], board };
    return { revision, changes: journal.filter((row) => row.revision > after) };
  }
  function wait(boardId: string, after: number, signal: AbortSignal) {
    if (signal.aborted || get(boardId).revision !== after) return Promise.resolve();
    return new Promise<void>((resolve) => {
      const done = () => {
        clearTimeout(timer);
        events.removeListener(boardId, done);
        signal.removeEventListener("abort", done);
        resolve();
      };
      const timer = setTimeout(done, 15_000);
      events.once(boardId, done);
      signal.addEventListener("abort", done, { once: true });
    });
  }
  function routineChanged(run: RoutineRun) {
    const safeId = (value: unknown) => {
      if (typeof value !== "string") return undefined;
      const trimmed = value.trim();
      return /^[\w-]{1,100}$/u.test(trimmed) ? trimmed : undefined;
    };
    const bounded = (value: unknown, max: number) => typeof value === "string" ? value.slice(0, max) : undefined;
    const finite = (value: unknown) => typeof value === "number" && Number.isFinite(value) ? value : undefined;
    const name = typeof run.routineName === "string" ? run.routineName.trim().slice(0, 160) : "";
    const runId = safeId(run.id);
    if (!name || !runId) return;
    let task: ReturnType<typeof parseBoardBlock>;
    try {
      task = parseBoardBlock({
        type: "task", title: name, section: "Tasks",
        content: {
          name, status: bounded(run.status, 40) ?? "", runId,
          threadId: safeId(run.threadId), botId: safeId(run.botId),
          startedAt: finite(run.startedAt), finishedAt: finite(run.finishedAt),
          output: bounded(run.output, 6000), error: bounded(run.error, 4000), trigger: bounded(run.triggerSource, 40),
        },
      });
    } catch (error) {
      if (error instanceof BoardError) {
        console.warn("Moze boards: skipped an invalid routine task block", error.message);
        return;
      }
      throw error;
    }
    for (const board of list()) {
      if (!board.routineIds.includes(run.routineId) && !(run.webhookId && board.routineIds.includes(run.webhookId))) continue;
      const key = `routine-${runId}`;
      const previous = board.blocks.find((item) => item.id === key);
      if (previous && previous.author !== "routine") continue;
      put(board.id, key, task, { author: "routine", sourceThreadId: safeId(run.threadId) });
    }
  }

  return { get, list, create, edit, put, remove, removeBoard, changes, wait, routineChanged };
}

export type MozeBoards = ReturnType<typeof createMozeBoards>;
