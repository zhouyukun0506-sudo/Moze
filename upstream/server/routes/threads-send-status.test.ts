import { rmSync } from "node:fs";
import { createServer, type Server } from "node:http";
import type { AddressInfo } from "node:net";
import { afterEach, beforeEach, describe, expect, it } from "vitest";

import { DATA_DIR } from "../config.ts";
import type { ModelSelection } from "../contracts.ts";
import { json, readBody } from "../harness/http.ts";
import { messagePages, pageSize } from "../host/message-pages.ts";
import { closeMessageDb } from "../message-db.ts";
import type { RequestAuth } from "../request-auth.ts";
import { Store, type BotRecord } from "../store.ts";
import { dispatchRoutes } from "./table.ts";
import { createThreadRoutes, type ThreadRouteDeps } from "./threads.ts";

const sonnet: ModelSelection = { instanceId: "claude", model: "claude-sonnet-5" };
const servers: Server[] = [];

beforeEach(() => {
  closeMessageDb();
  rmSync(DATA_DIR, { recursive: true, force: true });
});
afterEach(async () => {
  await Promise.all(servers.splice(0).map((server) => new Promise((done) => server.close(done))));
});

async function serve(store: Store, status = (_threadId: string, input: { sendId: string; text: string; replyToId?: string; mode: "chat" | "goal" }) => {
  if (input.text === "conflict") return { state: "conflict" as const };
  if (input.text === "confirmed") return { state: "confirmed" as const, messageId: "m-1" };
  if (input.text === "queued") return { state: "confirmed" as const, messageId: "q-1", queued: true };
  if (input.text === "cancelled") return { state: "cancelled" as const };
  return { state: "absent" as const };
}) {
  const deps = {
    store, viewerFor: () => ({}),
    visibleTo: () => ({ everything: true, bot: () => true, group: () => true, thread: () => true, sections: () => [] }),
    workspaceAccess: () => null, desktopMutationToken: () => undefined, companionMutationToken: () => undefined, cliOwnerToken: () => undefined,
    groupUsageReader: { refresh: () => {} },
    pageSize, defaultPage: 50, ...messagePages(store),
    wireBot: (bot: BotRecord) => ({ id: bot.id, threadId: bot.threadId, name: bot.name }),
    publicBotQueuedMessages: () => ({}),
    publicGroupState: () => ({}),
    botComputerControlSnapshot: () => ({ held: false, helpReason: null }),
    sendStatus: status,
  } as unknown as ThreadRouteDeps;
  const routes = [createThreadRoutes(deps)];
  const server = createServer(async (req, res) => {
    const url = new URL(req.url ?? "/", "http://localhost");
    const auth = { kind: "loopback", scopes: ["admin"] } as RequestAuth;
    const handled = await dispatchRoutes(routes, { req, res, url, path: url.pathname, method: req.method ?? "GET", auth, json, readBody });
    if (!handled) json(res, 404, { from: "inline routes" });
  });
  servers.push(server);
  await new Promise<void>((ready) => server.listen(0, "127.0.0.1", ready));
  return `http://127.0.0.1:${(server.address() as AddressInfo).port}`;
}

const sendId = "send_1234567890123456";
const post = (base: string, thread: string, body: unknown) => fetch(`${base}/api/threads/${thread}/send-status`, {
  method: "POST",
  headers: { "content-type": "application/json" },
  body: JSON.stringify(body),
});

describe("POST /api/threads/:threadId/send-status", () => {
  it("answers confirmed, queued, absent, conflict and cancelled without echoing message bodies", async () => {
    const store = new Store(() => sonnet);
    const bot = store.createBot({ name: "Scout" }, { seedMessages: false });
    const base = await serve(store);
    const ask = async (text: string) => {
      const response = await post(base, bot.threadId, { sendId, text });
      expect(response.status).toBe(200);
      return await response.json();
    };
    expect(await ask("confirmed")).toEqual({ verified: true, state: "confirmed", messageId: "m-1" });
    expect(await ask("queued")).toEqual({ verified: true, state: "confirmed", messageId: "q-1", queued: true });
    expect(await ask("absent")).toEqual({ verified: true, state: "absent" });
    expect(await ask("conflict")).toEqual({ verified: true, state: "conflict" });
    expect(await ask("cancelled")).toEqual({ verified: true, state: "cancelled" });
  });

  it("fails closed for unknown threads, malformed ids, missing text and unavailable verification", async () => {
    const store = new Store(() => sonnet);
    const bot = store.createBot({ name: "Scout" }, { seedMessages: false });
    const base = await serve(store);
    expect((await post(base, "missing", { sendId, text: "hello" })).status).toBe(404);
    expect((await post(base, bot.threadId, { sendId: "short", text: "hello" })).status).toBe(400);
    expect((await post(base, bot.threadId, { sendId })).status).toBe(400);
    expect((await post(base, bot.threadId, { sendId, text: "hello", mode: "other" })).status).toBe(400);
    const unavailable = await serve(store, (() => null) as never);
    const response = await post(unavailable, bot.threadId, { sendId, text: "hello" });
    expect(response.status).toBe(503);
    expect(await response.json()).toEqual({ verified: false, error: "send status is unavailable" });
  });
});
