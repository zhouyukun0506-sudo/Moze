// The Moze board tools on real turns, in an isolated fixture: a chat turn and a routine run both advertise
// moze_board_list/create/put and carry the boards guidance in their prompt, and the calls an engine would make
// against the turn's own agents server write, update in place, and refuse what this conversation may not touch.
// The fake engine dumps what it was launched with and holds the turn open, so the turn's capability is still good
// while this test starts that agents server itself. Nothing here touches a person's OpenMausBot: the server, its
// data, its home and the fake engine are the fixture's.
import { spawn } from "node:child_process";
import { existsSync, readFileSync, rmSync } from "node:fs";
import { join } from "node:path";
import { expect, it } from "vitest";
import { launchVerificationServer, runControlOmb } from "../scripts/control-omb.ts";
import { MOZE_BOARDS_PROMPT } from "./drivers/agents-moze-board-tools.ts";
import { waitForExit } from "./testing/cleanup.ts";
import { hostTimeout } from "./testing/host-timeout.ts";
import { childEnv } from "./testing/omb-env.ts";

type McpServer = { command: string; args: string[]; env: Record<string, string> };
type Launched = { pid: number; systemPrompt: string; systemPromptFile: string; mcpConfig: { mcpServers: Record<string, McpServer> } };
type Answer = {
  id: number;
  result?: { tools?: Array<{ name: string }>; content?: Array<{ text: string }>; isError?: boolean };
  error?: { code: number; message: string };
};
type Ask = (method: string, params?: unknown) => Promise<Answer>;
type Board = { id: string; title: string; revision: number; blocks: Array<{ id: string; version: number; author: string; sourceThreadId?: string; type: string; content: unknown }> };

async function withFixture(run: (helpers: {
  api(method: string, path: string, body?: unknown): Promise<{ status: number; body: any }>;
  control(args: string[]): Promise<any>;
  /** What the fake engine was launched with for the most recent turn. */
  launched(): Promise<Launched>;
  /** The fixture's own Moze board file, as the App would read it back. */
  savedBoards(): Board[];
}) => Promise<void>, env: Record<string, string> = {}) {
  const fixture = await launchVerificationServer({
    ...process.env, OMB_MOZE_BOARD: "1", FAKE_CLAUDE_MODE: "hang", ENABLE_TOOL_SEARCH: "false", ...env,
  });
  try {
    await run({
      api: async (method, path, body) => {
        const response = await fetch(`${fixture.info.url}${path}`, {
          method, headers: { "content-type": "application/json", origin: fixture.info.url },
          ...(body === undefined ? {} : { body: JSON.stringify(body) }),
        });
        return { status: response.status, body: await response.json() };
      },
      control: (args) => runControlOmb([...args, "--url", fixture.info.url]),
      launched: async () => {
        await expect.poll(() => existsSync(fixture.fixtureDumpPath), { timeout: 30_000 }).toBe(true);
        const value = JSON.parse(readFileSync(fixture.fixtureDumpPath, "utf8")) as Launched;
        rmSync(fixture.fixtureDumpPath, { force: true });
        return value;
      },
      savedBoards: () => (JSON.parse(readFileSync(join(fixture.info.dataDir, "moze-presentation-boards.json"), "utf8")) as { boards: Board[] }).boards,
    });
  } finally { await fixture.close(); }
}

/** One MCP server exactly as the engine was told to start it, asked one request at a time. */
async function withServer(server: McpServer, run: (ask: Ask) => Promise<void>): Promise<void> {
  const child = spawn(server.command, server.args, { env: childEnv(server.env), stdio: ["pipe", "pipe", "inherit"] });
  const waiting = new Map<number, { resolve(answer: Answer): void; reject(error: Error): void }>();
  let buffer = "";
  let nextId = 1;
  child.stdout.setEncoding("utf8");
  child.stdout.on("data", (chunk: string) => {
    buffer += chunk;
    let newline;
    while ((newline = buffer.indexOf("\n")) !== -1) {
      const answer = JSON.parse(buffer.slice(0, newline)) as Answer;
      buffer = buffer.slice(newline + 1);
      waiting.get(answer.id)?.resolve(answer);
      waiting.delete(answer.id);
    }
  });
  const stopped = (why: string) => { for (const entry of waiting.values()) entry.reject(new Error(why)); waiting.clear(); };
  child.on("error", (error) => stopped(String(error)));
  child.on("exit", (code) => stopped(`the agents server exited (${code}) before answering`));
  try {
    await run((method, params) => new Promise<Answer>((resolve, reject) => {
      const id = nextId++;
      waiting.set(id, { resolve, reject });
      child.stdin.write(`${JSON.stringify({ jsonrpc: "2.0", id, method, ...(params === undefined ? {} : { params }) })}\n`);
    }));
  } finally { await waitForExit(child, { signal: "SIGTERM" }); }
}

const listedNames = (answer: Answer) => answer.result!.tools!.map((tool) => tool.name);
const textOf = (answer: Answer) => answer.result!.content![0]!.text;
const call = (ask: Ask, name: string, args: unknown) => ask("tools/call", { name, arguments: args });
/** A call the tool refused: a failed tool call the model reads, never a protocol error, and its words. */
const refusalOf = (answer: Answer): string => {
  expect(answer.error).toBeUndefined();
  expect(answer.result!.isError).toBe(true);
  return textOf(answer);
};
const boardTools = ["moze_board_list", "moze_board_create", "moze_board_put"];

it("advertises the Moze board tools on a chat turn and lets it write, update in place, and be refused outside its own boards", async () => {
  await withFixture(async ({ api, control, launched, savedBoards }) => {
    const { bot } = await control(["new-bot", "--name", "Boards fixture"]);
    await control(["send", "--bot", bot.id, "--text", "Put the checklist and the comparison on a board."]);
    const turn = await launched();
    const agents = turn.mcpConfig.mcpServers.agents!;
    expect(agents.env.OMB_MOZE_BOARD).toBe("1");
    expect(agents.env.OMB_THREAD_ID).toBe(bot.activeTaskId);
    expect(turn.systemPrompt).toContain(MOZE_BOARDS_PROMPT.trim());

    await withServer(agents, async (ask) => {
      expect(listedNames(await ask("tools/list"))).toEqual(expect.arrayContaining(boardTools));

      // (a) first write: a new board, and a block the fixture's own board file now holds
      const created = JSON.parse(textOf(await call(ask, "moze_board_create", { title: "Fixture results" }))) as { board: Board };
      expect(created.board.id).toEqual(expect.any(String));
      const first = JSON.parse(textOf(await call(ask, "moze_board_put", {
        board_id: created.board.id, block_id: "steps",
        block: { type: "markdown", title: "Steps", content: { markdown: "- one" } },
      }))) as { block: { id: string; version: number } };
      expect(first.block).toMatchObject({ id: "steps", version: 1 });
      const written = savedBoards().find((board) => board.id === created.board.id)!;
      expect(written.blocks).toEqual([expect.objectContaining({
        id: "steps", version: 1, author: "agent", sourceThreadId: bot.activeTaskId, type: "markdown", content: { markdown: "- one" },
      })]);

      // (b) the same block_id updates that card in place: one block, version bumped, every block id stable
      const second = JSON.parse(textOf(await call(ask, "moze_board_put", {
        board_id: created.board.id, block_id: "steps",
        block: { type: "markdown", title: "Steps", content: { markdown: "- one\n- two" } },
      }))) as { block: { id: string; version: number } };
      expect(second.block).toMatchObject({ id: "steps", version: 2 });
      const updated = savedBoards().find((board) => board.id === created.board.id)!;
      expect(updated.blocks.map((block) => block.id)).toEqual(["steps"]);
      expect(updated.blocks[0]).toMatchObject({ version: 2, content: { markdown: "- one\n- two" } });
      expect(updated.revision).toBeGreaterThan(written.revision);

      // (c) a board that belongs to no conversation of this turn is not writable here
      const outside = await api("POST", "/api/moze/boards", { title: "Someone else's board" });
      expect(outside.status).toBe(201);
      const refused = await call(ask, "moze_board_put", {
        board_id: outside.body.board.id, block_id: "steps",
        block: { type: "markdown", title: "Steps", content: { markdown: "- not mine" } },
      });
      expect(refusalOf(refused)).toBe("No board is available to this conversation or task.");
      expect(savedBoards().find((board) => board.id === outside.body.board.id)!.blocks).toEqual([]);

      // (d) a refused block leaves the board exactly as it was
      const before = savedBoards().find((board) => board.id === created.board.id)!;
      const invalid = await call(ask, "moze_board_put", {
        board_id: created.board.id, block_id: "compare",
        block: { type: "table", title: "Compare", content: { columns: ["A", "B"], rows: [["1"]] } },
      });
      expect(refusalOf(invalid)).toBe("A table row must have one cell per column.");
      expect(savedBoards().find((board) => board.id === created.board.id)).toEqual(before);
    });

    // A turn that has ended cannot write either, and leaves the board as it was.
    const before = savedBoards().find((board) => board.title === "Fixture results")!;
    await control(["interrupt", "--bot", bot.id]);
    await control(["wait", "--bot", bot.id, "--timeout", "30"]);
    await withServer(agents, async (ask) => {
      const ended = await call(ask, "moze_board_put", {
        board_id: before.id, block_id: "steps",
        block: { type: "markdown", title: "Steps", content: { markdown: "- after the turn" } },
      });
      expect(refusalOf(ended)).toMatch(/unauthorized|ended/i);
      expect(savedBoards().find((board) => board.id === before.id)).toEqual(before);
    });
  });
}, hostTimeout(120_000));

it("advertises the same board tools on a routine run, refuses create to it, and lets it write a board linked to that routine", async () => {
  await withFixture(async ({ api, control, launched, savedBoards }) => {
    const { bot } = await control(["new-bot", "--name", "Boards routine fixture"]);
    const { routine } = (await api("POST", "/api/routines", {
      name: "Board routine", prompt: "Write today's results on the board.", botId: bot.id, enabled: false,
      schedule: { type: "interval", everyMinutes: 60, anchorAt: Date.now() + 3_600_000 },
    })).body as { routine: { id: string } };
    // A board the person linked to this routine from the App: the routine's cards go here.
    const { board } = (await api("POST", "/api/moze/boards", { title: "Routine results" })).body as { board: Board };
    expect((await api("PATCH", `/api/moze/boards/${board.id}`, { routineIds: [routine.id] })).status).toBe(200);
    const { run } = (await api("POST", `/api/routines/${routine.id}/run`)).body as { run: { id: string } };

    const turn = await launched();
    const agents = turn.mcpConfig.mcpServers.agents!;
    expect(agents.env.OMB_MOZE_BOARD).toBe("1");
    // Only automation drives this conversation: no computer pick, but the boards are still there.
    expect(agents.env.OMB_COMPUTER_SELECTION).toBe("0");
    expect(turn.systemPrompt).toContain(MOZE_BOARDS_PROMPT.trim());

    await withServer(agents, async (ask) => {
      expect(listedNames(await ask("tools/list"))).toEqual(expect.arrayContaining(boardTools));

      // The internal route keeps create to the person's own turn; a routine run may only use boards linked to it.
      expect(refusalOf(await call(ask, "moze_board_create", { title: "A new board" }))).toBe("Add results to a board the owner connected to this task.");
      const listed = JSON.parse(textOf(await call(ask, "moze_board_list", {}))) as { boards: Board[] };
      expect(listed.boards.map((row) => row.id)).toEqual([board.id]);
      const written = JSON.parse(textOf(await call(ask, "moze_board_put", {
        board_id: board.id, block_id: "today",
        block: { type: "markdown", title: "Today", content: { markdown: "Routine ran." } },
      }))) as { block: { id: string; version: number } };
      expect(written.block).toMatchObject({ id: "today", version: 1 });
      // The routine's own run card is on the linked board too, so only the agent's card is this call's to assert.
      const blocks = savedBoards().find((row) => row.id === board.id)!.blocks;
      expect(blocks.filter((block) => block.id === "today")).toEqual([expect.objectContaining({
        id: "today", version: 1, author: "agent", type: "markdown", content: { markdown: "Routine ran." },
      })]);
    });

    // Stop the hung fixture run before the fixture shuts down around it.
    const cancelled = await api("POST", `/api/routine-runs/${run.id}/cancel`);
    expect([200, 404]).toContain(cancelled.status);
  });
}, hostTimeout(150_000));

it("lists no board tool and says nothing about boards on a server without them", async () => {
  await withFixture(async ({ control, launched }) => {
    const { bot } = await control(["new-bot", "--name", "No boards fixture"]);
    await control(["send", "--bot", bot.id, "--text", "Keep the result somewhere."]);
    const turn = await launched();
    const agents = turn.mcpConfig.mcpServers.agents!;
    expect(agents.env.OMB_MOZE_BOARD).toBe("0");
    expect(turn.systemPrompt).not.toContain(MOZE_BOARDS_PROMPT.trim());
    await withServer(agents, async (ask) => {
      expect(listedNames(await ask("tools/list")).filter((name) => name.startsWith("moze_board_"))).toEqual([]);
    });
    await control(["interrupt", "--bot", bot.id]);
    await control(["wait", "--bot", bot.id, "--timeout", "30"]);
  }, { OMB_MOZE_BOARD: "0" });
}, hostTimeout(60_000));
