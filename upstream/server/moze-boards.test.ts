import { mkdtempSync, readdirSync, readFileSync, rmSync, writeFileSync } from "node:fs";
import { tmpdir } from "node:os";
import { join } from "node:path";
import { afterEach, describe, expect, it, vi } from "vitest";
import { BoardError, createMozeBoards, parseBoardBlock } from "./moze-boards.ts";
import { createMozeGoUsage } from "./moze-go-usage.ts";
import type { RoutineRun } from "../shared/routines.ts";

const dirs: string[] = [];
afterEach(() => { for (const dir of dirs.splice(0)) rmSync(dir, { recursive: true, force: true }); });

function storage() {
  const dir = mkdtempSync(join(tmpdir(), "moze-boards-"));
  dirs.push(dir);
  const boards = createMozeBoards(dir);
  return { dir, boards, board: boards.create({ title: "Daily results", threadId: "chat" }) };
}

const note = (markdown: string) => parseBoardBlock({ type: "note", title: "Notes", content: { markdown } });

describe("Moze boards", () => {
  it("pushes a stable block update to a waiting reader and reloads after restart", async () => {
    const { dir, boards, board } = storage();
    const pending = boards.wait(board.id, board.revision, new AbortController().signal);
    boards.put(board.id, "result", note("Draft"), { author: "agent", sourceThreadId: "chat" });
    await pending;
    const first = boards.changes(board.id, 1);
    expect(first).toMatchObject({ revision: 2, changes: [{ block: { id: "result", version: 1 } }] });
    const restarted = createMozeBoards(dir);
    expect(restarted.changes(board.id, 1)).toMatchObject({ board: { blocks: [{ content: { markdown: "Draft" } }] } });
    restarted.put(board.id, "result", note("Finished"), { author: "agent", sourceThreadId: "chat" });
    expect(restarted.get(board.id).blocks).toMatchObject([{ id: "result", version: 2, content: { markdown: "Finished" } }]);
  });

  it("keeps user changes and ordering while the agent updates its own blocks", () => {
    const { boards, board } = storage();
    boards.put(board.id, "result", note("Draft"), { author: "agent" });
    boards.put(board.id, "personal", note("Remember to check"), { author: "person" });
    boards.put(board.id, "result", { ...note("Draft"), pinned: true }, { author: "person" }, 1);
    boards.edit(board.id, { order: ["personal", "result"] });
    boards.put(board.id, "result", note("Finished"), { author: "agent" });
    expect(boards.get(board.id).blocks.map(({ id }) => id)).toEqual(["personal", "result"]);
    expect(boards.get(board.id).blocks[1]).toMatchObject({ pinned: true, author: "agent" });
    expect(() => boards.put(board.id, "personal", note("Overwritten"), { author: "agent" })).toThrow(/belongs to a person/);
    expect(() => boards.put(board.id, "result", note("Old edit"), { author: "person" }, 1)).toThrow(/block changed/i);
  });

  it("accepts web links and rectangular tables and refuses unsupported link schemes", () => {
    expect(parseBoardBlock({ type: "link", title: "Docs", content: { url: "https://example.test" } }).type).toBe("link");
    expect(() => parseBoardBlock({ type: "link", title: "File", content: { url: "file:///private/test" } })).toThrow();
    expect(() => parseBoardBlock({ type: "table", title: "Table", content: { columns: ["One", "Two"], rows: [[1]] } })).toThrow(/one cell per column/);
  });
});

const routineRun = (routineId = "routine-1") => ({
  id: "routine-run-1", routineId, routineName: "Morning report", target: "bot", botId: "bot-1",
  runOn: "maus", scheduledFor: 1, status: "completed", manual: false, threadId: "routine-thread",
  startedAt: 1, finishedAt: 2, output: "Done", triggerSource: "schedule",
}) as RoutineRun;

describe("Moze board deletion", () => {
  it("deletes a board with its blocks and refuses every later read or write", () => {
    const { dir, boards, board } = storage();
    boards.put(board.id, "result", note("Draft"), { author: "agent", sourceThreadId: "chat" });
    expect(boards.removeBoard(board.id)).toMatchObject({ id: board.id, title: "Daily results" });
    expect(() => boards.get(board.id)).toThrow(/No such board/);
    expect(boards.list()).toEqual([]);
    expect(() => boards.changes(board.id, 1)).toThrow(/No such board/);
    expect(() => boards.wait(board.id, board.revision, new AbortController().signal)).toThrow(/No such board/);
    expect(() => boards.put(board.id, "late", note("Late"), { author: "agent" })).toThrow(/No such board/);
    expect(() => boards.edit(board.id, { title: "Renamed" })).toThrow(/No such board/);
    expect(() => boards.remove(board.id, "result")).toThrow(/No such board/);
    const saved = JSON.parse(readFileSync(join(dir, "moze-presentation-boards.json"), "utf8")) as {
      boards: { id: string }[]; deletedBoardIds: string[];
    };
    expect(saved.boards).toEqual([]);
    expect(saved.deletedBoardIds).toContain(board.id);
  });

  it("wakes a reader waiting on the board and keeps it deleted after a restart", async () => {
    const { dir, boards, board } = storage();
    let woke = false;
    const pending = boards.wait(board.id, board.revision, new AbortController().signal).then(() => { woke = true; });
    boards.removeBoard(board.id);
    await pending;
    expect(woke).toBe(true);
    expect(() => boards.changes(board.id, board.revision)).toThrow(/No such board/);
    const restarted = createMozeBoards(dir);
    expect(restarted.list()).toEqual([]);
    expect(() => restarted.get(board.id)).toThrow(/No such board/);
    expect(() => restarted.put(board.id, "late", note("Late"), { author: "person" })).toThrow(/No such board/);
    expect(restarted.create({ title: "Fresh" }).title).toBe("Fresh");
    expect(restarted.list().map(({ title }) => title)).toEqual(["Fresh"]);
  });

  it("answers a board that is already gone as not found without touching the other boards", () => {
    const { boards, board } = storage();
    const other = boards.create({ title: "Other board" });
    boards.put(board.id, "result", note("Keep"), { author: "person" });
    boards.put(other.id, "result", note("Other"), { author: "person" });
    boards.removeBoard(other.id);
    expect(boards.list().map(({ id }) => id)).toEqual([board.id]);
    expect(boards.get(board.id).blocks).toMatchObject([{ content: { markdown: "Keep" } }]);
    const status = (fn: () => unknown) => {
      try { fn(); } catch (error) { return error instanceof BoardError ? error.status : 0; }
      return 200;
    };
    expect(status(() => boards.removeBoard("missing-board"))).toBe(404);
    expect(status(() => boards.removeBoard(other.id))).toBe(404);
  });

  it("does not bring a deleted board back from a late routine result, and keeps live routine boards working", () => {
    const { boards, board } = storage();
    const routineBoard = boards.create({ title: "Routine board" });
    boards.edit(routineBoard.id, { routineIds: ["routine-1"] });
    boards.removeBoard(routineBoard.id);
    boards.routineChanged(routineRun());
    expect(boards.list().map(({ id }) => id)).toEqual([board.id]);
    expect(() => boards.get(routineBoard.id)).toThrow(/No such board/);
    boards.edit(board.id, { routineIds: ["routine-1"] });
    boards.routineChanged(routineRun());
    expect(boards.get(board.id).blocks).toMatchObject([
      { id: "routine-routine-run-1", type: "task", title: "Morning report", content: { name: "Morning report", status: "completed" } },
    ]);
  });
});

describe("OpenCode Go board card", () => {
  const meter = { status: "ok", percent: 36, resetsAt: "2026-12-09T07:00:00Z" };
  const usage = { rolling: meter, weekly: meter, monthly: meter };

  it("uses the official usage endpoint, caches data and never returns authentication material", async () => {
    let key: string | undefined = "fixture-only";
    const request = vi.fn<typeof fetch>().mockResolvedValueOnce(Response.json({ usage }))
      .mockResolvedValueOnce(Response.json({}, { status: 403 })).mockRejectedValueOnce(new Error("fixture failure"));
    const get = createMozeGoUsage(() => key, request);
    expect(await get(false)).toMatchObject({ status: "ok", usage });
    expect(await get(false)).toMatchObject({ status: "ok" });
    expect(request).toHaveBeenCalledTimes(1);
    expect(request.mock.calls[0]).toMatchObject(["https://opencode.ai/inference/go/v1/usage", {
      headers: { authorization: "Bearer fixture-only" },
    }]);
    const onError = await get(true);
    expect(onError).toMatchObject({ status: "stale", usage });
    expect(JSON.stringify(onError)).not.toContain(key);
    key = "second-fixture";
    expect(await get(false)).toEqual({ status: "unavailable", error: "Could not reach OpenCode." });
    key = undefined;
    expect(await get(false)).toEqual({ status: "unconfigured" });
  });
});


function statusOf(fn: () => unknown) {
  try { fn(); } catch (error) { return error instanceof BoardError ? error.status : 0; }
  return 200;
}

function blockDefinition(row: Record<string, unknown>) {
  const { id: _id, author: _author, sourceThreadId: _source, updatedAt: _updated, version: _version, ...definition } = row;
  return definition;
}

describe("Moze board storage recovery", () => {
  it("quarantines a corrupt or malformed boards file with a timestamped backup and starts empty", () => {
    const dir = mkdtempSync(join(tmpdir(), "moze-boards-corrupt-"));
    dirs.push(dir);
    const file = join(dir, "moze-presentation-boards.json");
    const warn = vi.spyOn(console, "warn").mockImplementation(() => {});
    try {
      writeFileSync(file, "{ not valid json");
      const boards = createMozeBoards(dir);
      expect(boards.list()).toEqual([]);
      expect(warn).toHaveBeenCalled();
      const backups = readdirSync(dir).filter((name) => name.startsWith("moze-presentation-boards.json.corrupt-"));
      expect(backups).toHaveLength(1);
      expect(readFileSync(join(dir, backups[0]!), "utf8")).toBe("{ not valid json");
      expect(() => readFileSync(file, "utf8")).toThrow();

      // New writes work and reload cleanly without touching the quarantined file.
      const board = boards.create({ title: "Fresh" });
      expect(createMozeBoards(dir).get(board.id).title).toBe("Fresh");
      expect(readFileSync(join(dir, backups[0]!), "utf8")).toBe("{ not valid json");

      // A structurally malformed file is quarantined separately too (never deleted).
      writeFileSync(file, JSON.stringify({ boards: "nope" }));
      expect(createMozeBoards(dir).list()).toEqual([]);
      const after = readdirSync(dir).filter((name) => name.startsWith("moze-presentation-boards.json.corrupt-"));
      expect(after).toHaveLength(2);
      expect(readFileSync(join(dir, after.find((name) => name !== backups[0])!), "utf8")).toBe(JSON.stringify({ boards: "nope" }));
    } finally {
      warn.mockRestore();
    }
  });
});

describe("Moze board optimistic concurrency", () => {
  it("requires a matching expected version/revision for direct deletes and leaves stale targets intact", () => {
    const { boards, board } = storage();
    boards.put(board.id, "result", note("Keep"), { author: "person" });
    const version = boards.get(board.id).blocks[0]!.version;
    expect(statusOf(() => boards.remove(board.id, "result", version + 1))).toBe(409);
    expect(() => boards.remove(board.id, "result", version + 1)).toThrow(/block changed/i);
    expect(boards.get(board.id).blocks).toHaveLength(1);
    boards.remove(board.id, "result", version);
    expect(boards.get(board.id).blocks).toHaveLength(0);

    const revision = boards.get(board.id).revision;
    expect(statusOf(() => boards.removeBoard(board.id, revision + 1))).toBe(409);
    expect(() => boards.removeBoard(board.id, revision + 1)).toThrow(/board changed/i);
    expect(boards.get(board.id).id).toBe(board.id);
    boards.removeBoard(board.id, revision);
    expect(() => boards.get(board.id)).toThrow(/No such board/);
  });
});

describe("Moze routine board cards", () => {
  it("bounds routine fields into valid task blocks and skips invalid runs without throwing", () => {
    const { dir, boards, board } = storage();
    boards.edit(board.id, { routineIds: ["routine-1"] });
    const warn = vi.spyOn(console, "warn").mockImplementation(() => {});
    try {
      const rawRun = {
        ...routineRun(),
        id: "routine-run-2",
        routineName: "  " + "R".repeat(300) + "  ",
        threadId: "bad thread id with spaces",
        botId: "b".repeat(150),
        status: "s".repeat(100),
        output: "o".repeat(10_000),
        error: "e".repeat(5_000),
        triggerSource: "t".repeat(100),
        startedAt: Number.NaN,
        finishedAt: Number.POSITIVE_INFINITY,
      } as unknown as RoutineRun;
      expect(() => boards.routineChanged(rawRun)).not.toThrow();
      const stored = boards.get(board.id).blocks.find((item) => item.id === "routine-routine-run-2");
      expect(stored).toBeTruthy();
      expect(() => parseBoardBlock(blockDefinition(stored as unknown as Record<string, unknown>))).not.toThrow();
      expect(stored!.title).toBe("R".repeat(160));
      expect(stored!.section).toBe("Tasks");
      if (stored!.type !== "task") throw new Error("expected a task block");
      expect(stored!.content.name).toBe(stored!.title);
      expect(stored!.content.status).toHaveLength(40);
      expect(stored!.content.threadId).toBeUndefined();
      expect(stored!.content.botId).toBeUndefined();
      expect(stored!.content.startedAt).toBeUndefined();
      expect(stored!.content.finishedAt).toBeUndefined();
      expect(stored!.content.output).toHaveLength(6000);
      expect(stored!.content.error).toHaveLength(4000);
      expect(stored!.content.trigger).toHaveLength(40);

      const saved = JSON.parse(readFileSync(join(dir, "moze-presentation-boards.json"), "utf8")) as {
        boards: Array<{ id: string; blocks: Array<Record<string, unknown>> }>;
      };
      const savedBoard = saved.boards.find((row) => row.id === board.id)!;
      expect(savedBoard.blocks).toHaveLength(1);
      expect(() => parseBoardBlock(blockDefinition(savedBoard.blocks[0]!))).not.toThrow();

      const before = boards.get(board.id).blocks.length;
      expect(() => boards.routineChanged({ ...routineRun(), id: "bad id", routineName: "Morning report" } as RoutineRun)).not.toThrow();
      expect(boards.get(board.id).blocks).toHaveLength(before);
      expect(() => boards.routineChanged({ ...routineRun(), id: "routine-run-3", routineName: "   " } as RoutineRun)).not.toThrow();
      expect(boards.get(board.id).blocks).toHaveLength(before);
    } finally {
      warn.mockRestore();
    }
  });
});
