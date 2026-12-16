import { mkdtempSync, readFileSync, rmSync } from "node:fs";
import { createServer, type Server } from "node:http";
import type { AddressInfo } from "node:net";
import { tmpdir } from "node:os";
import { join } from "node:path";
import { afterEach, describe, expect, it } from "vitest";

import { json, readBody } from "../harness/http.ts";
import { createMozeBoards } from "../moze-boards.ts";
import { createMozeGoUsage } from "../moze-go-usage.ts";
import { requiredScope, type RequestAuth } from "../request-auth.ts";
import { mozeBoardRoutes, mozeBoardToolRoute } from "./moze-boards.ts";
import { dispatchRoutes } from "./table.ts";

const OWNER = { kind: "loopback", scopes: ["admin", "client"] } as unknown as RequestAuth;
const GUEST = {
  kind: "session", via: "cookie", scopes: ["client"],
  session: { id: "s1", email: "guest@acme.test" },
} as unknown as RequestAuth;

const servers: Server[] = [];
const dirs: string[] = [];
afterEach(async () => {
  await Promise.all(servers.splice(0).map((server) => new Promise((done) => server.close(done))));
  for (const dir of dirs.splice(0)) rmSync(dir, { recursive: true, force: true });
});

async function fixture(auth: RequestAuth = OWNER) {
  const dir = mkdtempSync(join(tmpdir(), "moze-board-routes-"));
  dirs.push(dir);
  const boards = createMozeBoards(dir);
  let toolBody: unknown = {};
  const routes = [
    mozeBoardRoutes({
      boards,
      on: () => true,
      hasThread: () => true,
      hasRoutine: () => true,
      usage: createMozeGoUsage(() => undefined),
    }),
    mozeBoardToolRoute({
      boards,
      on: true,
      threadId: "chat",
      mayCreate: true,
      requireActive: () => {},
      ownsAttachment: () => true,
      read: async () => toolBody,
    }),
  ];
  const server = createServer((req, res) => {
    const url = new URL(req.url ?? "/", "http://127.0.0.1");
    void dispatchRoutes(routes, {
      req, res, url, path: url.pathname, method: req.method ?? "GET", auth, json, readBody,
    }).then((answered) => { if (!answered) json(res, 404, { error: "not routed" }); });
  });
  servers.push(server);
  await new Promise<void>((done) => server.listen(0, "127.0.0.1", done));
  const base = `http://127.0.0.1:${(server.address() as AddressInfo).port}`;
  const call = async (method: string, path: string, body?: unknown) => {
    const response = await fetch(`${base}${path}`, {
      method,
      ...(body === undefined ? {} : { headers: { "content-type": "application/json" }, body: JSON.stringify(body) }),
    });
    return { status: response.status, body: await response.json() as Record<string, any> };
  };
  const tool = async (action: string, body: unknown) => {
    toolBody = body;
    return call("POST", `/api/internal/moze-board/${action}`);
  };
  return { dir, boards, call, tool };
}

async function createBoard(call: Awaited<ReturnType<typeof fixture>>["call"]) {
  const answer = await call("POST", "/api/moze/boards", { title: "ZZ test board" });
  expect(answer.status).toBe(201);
  return answer.body.board as { id: string; revision: number };
}

describe("DELETE /api/moze/boards/:boardId", () => {
  it("removes the board, its blocks and every route that reads or writes it", async () => {
    const { call, dir } = await fixture();
    const board = await createBoard(call);
    expect((await call("PUT", `/api/moze/boards/${board.id}/blocks/result`, {
      type: "note", title: "Notes", content: { markdown: "Draft" },
    })).status).toBe(200);

    const removed = await call("DELETE", `/api/moze/boards/${board.id}`);
    expect(removed).toEqual({ status: 200, body: { ok: true, removedBoardId: board.id } });
    expect((await call("GET", `/api/moze/boards/${board.id}`)).status).toBe(404);
    expect(await call("GET", "/api/moze/boards")).toEqual({ status: 200, body: { boards: [] } });
    expect((await call("GET", `/api/moze/boards/${board.id}/changes?after=1`)).status).toBe(404);
    expect((await call("PUT", `/api/moze/boards/${board.id}/blocks/late`, {
      type: "note", title: "Late", content: { markdown: "Late" },
    })).status).toBe(404);
    expect((await call("PATCH", `/api/moze/boards/${board.id}`, { title: "Renamed" })).status).toBe(404);
    expect((await call("DELETE", `/api/moze/boards/${board.id}`)).status).toBe(404);
    expect(JSON.parse(readFileSync(join(dir, "moze-presentation-boards.json"), "utf8")).boards).toEqual([]);
  });

  it("releases a long-poll changes request with 404 instead of leaving the connection open", async () => {
    const { call } = await fixture();
    const board = await createBoard(call);
    const waiting = call("GET", `/api/moze/boards/${board.id}/changes?after=${board.revision}`);
    await new Promise((done) => setTimeout(done, 100));
    const started = Date.now();
    expect((await call("DELETE", `/api/moze/boards/${board.id}`)).status).toBe(200);
    const answer = await waiting;
    expect(answer.status).toBe(404);
    expect(answer.body.error).toMatch(/no such board/i);
    expect(Date.now() - started).toBeLessThan(3_000);
  }, 10_000);

  it("answers an unknown board as not found and leaves other paths to the next route", async () => {
    const { call } = await fixture();
    const unknown = await call("DELETE", "/api/moze/boards/missing-board");
    expect(unknown.status).toBe(404);
    expect(unknown.body.error).toMatch(/no such board/i);
    expect((await call("DELETE", "/api/moze/boards")).status).toBe(404);
    expect((await call("GET", "/api/moze/boardsx")).status).toBe(404);
  });

  it("is for the workspace owner, like the other board routes", async () => {
    expect(requiredScope("DELETE", "/api/moze/boards/abc")).toBe("admin");
    const { boards, call } = await fixture(GUEST);
    const board = boards.create({ title: "ZZ test board" });
    const removed = await call("DELETE", `/api/moze/boards/${board.id}`);
    expect(removed.status).toBe(403);
    expect((await call("GET", `/api/moze/boards/${board.id}`)).status).toBe(403);
    expect(boards.get(board.id).id).toBe(board.id);
  });
});

describe("PUT /api/moze/boards/:boardId/blocks/:blockId native blocks", () => {
  it("accepts usage, status, kv, progress, and metric with delta/trend", async () => {
    const { call } = await fixture();
    const board = await createBoard(call);

    const blocks: Array<[string, Record<string, unknown>]> = [
      ["chatgpt", {
        type: "usage",
        title: "ChatGPT",
        content: {
          service: "ChatGPT",
          badge: "Plus",
          status: "warning",
          meters: [
            { label: "5小时", percent: 1, resetsAt: "2026-12-12T14:23:00+09:00", tone: "good" },
            { label: "7天", percent: 89, usedText: "已用 89% · 剩 11%", resetsAt: "2026-12-12T21:28:00+09:00", tone: "warn" },
          ],
          updatedAt: 1797039074360,
          refreshPrompt: "刷新 ChatGPT 额度",
        },
      }],
      ["svc-health", {
        type: "status",
        title: "Services",
        content: {
          summary: "2 online",
          items: [
            { label: "Relay", state: "ok", value: "32ms" },
            { label: "Tunnel", state: "warn", value: "Retry", detail: "Waiting on handshake" },
          ],
          updatedAt: "2026-12-12T10:30:00+09:00",
          refreshPrompt: "Check service health",
        },
      }],
      ["env-info", {
        type: "kv",
        title: "VPS Info",
        content: {
          items: [
            { label: "Host", value: "203.0.113.10", copyable: true, badge: "Example" },
            { label: "SSH", value: "2222" },
          ],
          note: "Read-only summary",
        },
      }],
      ["rollout", {
        type: "progress",
        title: "Deploy",
        content: {
          summary: "2/3 complete",
          percent: 67,
          steps: [
            { label: "Build", state: "done" },
            { label: "Sync", state: "active", detail: "Uploading bundle" },
            { label: "Verify", state: "pending" },
          ],
          refreshPrompt: "Check deploy progress",
        },
      }],
      ["rev", {
        type: "metric",
        title: "Daily Active",
        content: { value: 1280, unit: "users", delta: "+14%", trend: "up", detail: "vs yesterday" },
      }],
    ];

    for (const [blockId, payload] of blocks) {
      const res = await call("PUT", `/api/moze/boards/${board.id}/blocks/${blockId}`, payload);
      expect(res.status, `PUT ${blockId}: ${JSON.stringify(res.body)}`).toBe(200);
      expect(res.body.block.type).toBe(payload.type);
    }

    const fetched = await call("GET", `/api/moze/boards/${board.id}`);
    expect(fetched.status).toBe(200);
    expect(fetched.body.board.blocks.map((b: { type: string }) => b.type)).toEqual([
      "usage",
      "status",
      "kv",
      "progress",
      "metric",
    ]);

    expect((await call("PUT", `/api/moze/boards/${board.id}/blocks/bad-usage`, {
      type: "usage",
      title: "Bad",
      content: { service: "X", meters: [] },
    })).status).toBe(400);
  });
});


describe("DELETE /api/moze/boards/:boardId optimistic concurrency", () => {
  it("honors expectedRevision from query or body and rejects stale or invalid preconditions without deleting", async () => {
    const { call } = await fixture();
    const board = await createBoard(call);

    const staleQuery = await call("DELETE", `/api/moze/boards/${board.id}?expectedRevision=${board.revision + 1}`);
    expect(staleQuery.status).toBe(409);
    expect(staleQuery.body.error).toMatch(/changed/i);
    expect((await call("GET", `/api/moze/boards/${board.id}`)).status).toBe(200);

    const patched = await call("PATCH", `/api/moze/boards/${board.id}`, { title: "Renamed" });
    expect(patched.status).toBe(200);
    expect(patched.body.board.revision).toBeGreaterThan(board.revision);

    const staleBody = await call("DELETE", `/api/moze/boards/${board.id}`, { expectedRevision: board.revision });
    expect(staleBody.status).toBe(409);
    expect(staleBody.body.error).toMatch(/changed/i);
    expect((await call("GET", `/api/moze/boards/${board.id}`)).status).toBe(200);

    expect((await call("DELETE", `/api/moze/boards/${board.id}?expectedRevision=abc`)).status).toBe(400);
    expect((await call("DELETE", `/api/moze/boards/${board.id}`, { expectedRevision: -1 })).status).toBe(400);
    expect((await call("DELETE", `/api/moze/boards/${board.id}`, { expectedRevision: "2" })).status).toBe(400);

    const freshQuery = await call("DELETE", `/api/moze/boards/${board.id}?expectedRevision=${patched.body.board.revision}`);
    expect(freshQuery).toEqual({ status: 200, body: { ok: true, removedBoardId: board.id } });
    expect((await call("GET", `/api/moze/boards/${board.id}`)).status).toBe(404);

    const second = await createBoard(call);
    expect((await call("DELETE", `/api/moze/boards/${second.id}`, { expectedRevision: second.revision + 5 })).status).toBe(409);
    expect((await call("GET", `/api/moze/boards/${second.id}`)).status).toBe(200);
    const freshBody = await call("DELETE", `/api/moze/boards/${second.id}`, { expectedRevision: second.revision });
    expect(freshBody).toEqual({ status: 200, body: { ok: true, removedBoardId: second.id } });
  });
});

describe("DELETE /api/moze/boards/:boardId/blocks/:blockId optimistic concurrency", () => {
  it("honors expectedVersion from JSON body or query and keeps preconditions optional", async () => {
    const { call } = await fixture();
    const board = await createBoard(call);
    const make = (markdown: string) => ({ type: "note", title: "Notes", content: { markdown } });

    const created = await call("PUT", `/api/moze/boards/${board.id}/blocks/result`, make("Draft"));
    expect(created.status).toBe(200);
    expect(created.body.block.version).toBe(1);

    const staleQuery = await call("DELETE", `/api/moze/boards/${board.id}/blocks/result?expectedVersion=2`);
    expect(staleQuery.status).toBe(409);
    expect(staleQuery.body.error).toMatch(/block changed/i);
    expect((await call("GET", `/api/moze/boards/${board.id}`)).body.board.blocks).toHaveLength(1);

    const staleBody = await call("DELETE", `/api/moze/boards/${board.id}/blocks/result`, { expectedVersion: 0 });
    expect(staleBody.status).toBe(409);
    expect((await call("GET", `/api/moze/boards/${board.id}`)).body.board.blocks).toHaveLength(1);

    expect((await call("DELETE", `/api/moze/boards/${board.id}/blocks/result?expectedVersion=abc`)).status).toBe(400);
    expect((await call("DELETE", `/api/moze/boards/${board.id}/blocks/result`, { expectedVersion: "1" })).status).toBe(400);
    expect((await call("DELETE", `/api/moze/boards/${board.id}/blocks/result`, { expectedVersion: -1 })).status).toBe(400);

    const updated = await call("PUT", `/api/moze/boards/${board.id}/blocks/result`, make("Updated"));
    expect(updated.body.block.version).toBe(2);
    expect((await call("DELETE", `/api/moze/boards/${board.id}/blocks/result`, { expectedVersion: 1 })).status).toBe(409);
    expect((await call("DELETE", `/api/moze/boards/${board.id}/blocks/result?expectedVersion=1`)).status).toBe(409);

    const removedByQuery = await call("DELETE", `/api/moze/boards/${board.id}/blocks/result?expectedVersion=2`);
    expect(removedByQuery.status).toBe(200);
    expect((await call("GET", `/api/moze/boards/${board.id}`)).body.board.blocks).toEqual([]);

    expect((await call("PUT", `/api/moze/boards/${board.id}/blocks/other`, make("Other"))).status).toBe(200);
    expect((await call("DELETE", `/api/moze/boards/${board.id}/blocks/other`, { expectedVersion: 1 })).status).toBe(200);
    expect((await call("PUT", `/api/moze/boards/${board.id}/blocks/plain`, make("Plain"))).status).toBe(200);
    expect((await call("DELETE", `/api/moze/boards/${board.id}/blocks/plain`)).status).toBe(200);
  });
});

describe("internal agent board tool optimistic concurrency", () => {
  it("accepts expected_version and expectedVersion and rejects stale or invalid writes", async () => {
    const { boards, tool } = await fixture();
    const board = boards.create({ title: "Agent board", threadId: "chat" });
    const block = (markdown: string) => ({ type: "note", title: "Notes", content: { markdown } });

    const created = await tool("put", { board_id: board.id, block_id: "result", block: block("Draft"), expected_version: 0 });
    expect(created.status).toBe(200);
    expect(created.body.block).toMatchObject({ id: "result", version: 1, author: "agent" });

    const updated = await tool("put", { board_id: board.id, block_id: "result", block: block("Second"), expected_version: 1 });
    expect(updated.status).toBe(200);
    expect(updated.body.block.version).toBe(2);

    const staleSnake = await tool("put", { board_id: board.id, block_id: "result", block: block("Stale"), expected_version: 1 });
    expect(staleSnake.status).toBe(409);
    expect(staleSnake.body.error).toMatch(/block changed/i);
    const staleCamel = await tool("put", { board_id: board.id, block_id: "result", block: block("Stale"), expectedVersion: 0 });
    expect(staleCamel.status).toBe(409);
    expect(boards.get(board.id).blocks[0]).toMatchObject({ version: 2, content: { markdown: "Second" } });

    const freshCamel = await tool("put", { board_id: board.id, block_id: "result", block: block("Third"), expectedVersion: 2 });
    expect(freshCamel.status).toBe(200);
    expect(freshCamel.body.block.version).toBe(3);

    const conflict = await tool("put", { board_id: board.id, block_id: "result", block: block("Conflict"), expected_version: 3, expectedVersion: 2 });
    expect(conflict.status).toBe(400);
    expect((await tool("put", { board_id: board.id, block_id: "result", block: block("Bad"), expected_version: "3" })).status).toBe(400);
    expect((await tool("put", { board_id: board.id, block_id: "result", block: block("Bad"), unexpected: true })).status).toBe(400);
    expect((await tool("put", { board_id: board.id, block_id: "result", block: block("Bad"), expected_version: -1 })).status).toBe(400);
    expect(boards.get(board.id).blocks[0]).toMatchObject({ version: 3, content: { markdown: "Third" } });

    // Existing calls without a precondition still work.
    const legacy = await tool("put", { board_id: board.id, block_id: "result", block: block("Legacy") });
    expect(legacy.status).toBe(200);
    expect(legacy.body.block.version).toBe(4);
  });
});
