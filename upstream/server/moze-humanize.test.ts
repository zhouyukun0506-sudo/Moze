import { mkdtempSync, rmSync } from "node:fs";
import { IncomingMessage, ServerResponse } from "node:http";
import { Socket } from "node:net";
import { tmpdir } from "node:os";
import { join } from "node:path";
import { afterEach, describe, expect, it, vi } from "vitest";
import { createMozeLocalLlm } from "./moze-local-llm.ts";
import type { RequestAuth } from "./request-auth.ts";
import { mozeLocalLlmRoutes } from "./routes/moze-local-llm.ts";
import type { Message } from "./store.ts";

const dirs: string[] = [];
afterEach(() => {
  vi.restoreAllMocks();
  for (const dir of dirs.splice(0)) rmSync(dir, { recursive: true, force: true });
});

const original: Message = { id: "m", role: "bot", kind: "text", text: "完整的原始回答", at: 1 };
const headers = { "content-type": "text/event-stream" };
const frame = (data: unknown) => "data: " + JSON.stringify(data) + "\r\n\r\n";
const delta = (content: unknown) => frame({ choices: [{ delta: { content }, index: 0 }] });
const partial = delta("回答到一半");
const stop = frame({ choices: [{ finish_reason: "stop" }] });
const done = "data: [DONE]\n\n";
const final = delta("完整的新回答") + stop + done;

function delayedResponse() {
  let resolve!: (response: Response) => void;
  const promise = new Promise<Response>(done => { resolve = done; });
  return { promise, resolve };
}

function setup() {
  const dir = mkdtempSync(join(tmpdir(), "moze-humanize-"));
  dirs.push(dir);
  const local = createMozeLocalLlm(dir);
  const rows = [{ ...original }];
  const store = {
    activePath: () => rows,
    messagesFor: () => rows,
    previewMessage: vi.fn<(_thread: string, _message: Message) => void>(),
    patchMessage: vi.fn((_thread: string, _id: string, patch: Partial<Message>) => {
      rows[0] = { ...rows[0], ...patch };
      return rows[0];
    }),
  };
  const fetch = vi.spyOn(globalThis, "fetch").mockRejectedValue(new Error("unmocked request"));
  const run = () => local.streamHumanizeMessage({ store, threadId: "t", messageId: "m", mode: "manual" });
  return { local, rows, store, fetch, run };
}

describe("humanizer finalization", () => {
  it.each([
    ["missing marker", ""],
    ["length", frame({ choices: [{ finish_reason: "length" }] }) + done],
    ["malformed JSON", "data: {\n\n" + done],
    ["missing data prefix", "garbled\n\n" + done],
    ["stream error", "event: error\n\n" + done],
    ["wrong object", frame({ unexpected: true }) + done],
    ["wrong delta type", delta({ text: "lost" }) + done],
    ["invalid choice", frame({ choices: [{ index: 1, delta: { content: "other" } }] }) + done],
    ["partial reasoning", delta("<think>secret") + done],
    ["late token after stop", stop + delta("oops") + done],
    ["late token after DONE", done + delta("oops")],
    ["duplicate terminal marker", done + done],
    ["invalid UTF-8", Buffer.concat([Buffer.from('data: {"choices":[{"delta":{"content":"'), Buffer.from([0xff]), Buffer.from('"}}]}\n\n' + done)])],
  ] as const)("restores the preview without persisting on %s", async (_, tail) => {
    const { store, rows, fetch, run } = setup();
    fetch.mockResolvedValueOnce(new Response(Buffer.concat([Buffer.from(partial), Buffer.from(tail)]), { headers }));
    await expect(run()).rejects.toMatchObject({ status: 502 });
    expect(store.patchMessage).not.toHaveBeenCalled();
    expect(rows).toEqual([original]);
    expect(store.previewMessage).toHaveBeenLastCalledWith("t", original);
  });

  it("waits for the complete response even across UTF-8 splits and the final usage frame", async () => {
    const { store, rows, fetch, run } = setup();
    const bytes = new TextEncoder().encode(": keepalive\n\n" + delta("完整的新回答") + stop
      + frame({ choices: [], usage: { completion_tokens: 9 } }) + done.trim());
    const stream = new ReadableStream<Uint8Array>({ start(controller) {
      for (const byte of bytes) controller.enqueue(Uint8Array.of(byte));
      controller.close();
    } });
    fetch.mockResolvedValueOnce(new Response(stream, { headers }));
    store.previewMessage.mockImplementation(() => expect(rows).toEqual([original]));
    await run();
    expect(store.previewMessage).toHaveBeenCalled();
    expect(store.patchMessage).toHaveBeenCalledTimes(1);
    expect(rows[0]).toMatchObject({ text: "完整的新回答", humanized: { streaming: false, originalText: original.text } });
  });

  it("discards a completed prefix when the reader fails", async () => {
    const { store, rows, fetch, run } = setup();
    const stream = new ReadableStream<Uint8Array>({
      start(controller) { controller.enqueue(new TextEncoder().encode(partial + stop)); },
      pull(controller) { controller.error(new Error("connection reset")); },
    });
    fetch.mockResolvedValueOnce(new Response(stream, { headers }));
    await expect(run()).rejects.toMatchObject({ status: 502 });
    expect(store.patchMessage).not.toHaveBeenCalled();
    expect(rows).toEqual([original]);
  });

  it("cancels only the disconnected manual request", async () => {
    const { local, store, rows, fetch } = setup();
    const route = mozeLocalLlmRoutes({ localLlm: local, on: () => true, store, syncInstance: async () => {} });
    const req = new IncomingMessage(new Socket());
    const res = new ServerResponse(req);
    const url = new URL("http://127.0.0.1/api/moze/local-llm/messages/humanize");
    const json = vi.fn();
    fetch.mockImplementationOnce(async () => {
      res.emit("close");
      return new Response(final, { headers });
    });
    await route({
      req, res, path: url.pathname, url, method: "POST", json,
      auth: { kind: "loopback", scopes: ["admin", "client"] } as RequestAuth,
      readBody: async () => ({ threadId: "t", messageId: "m" }),
    });
    expect(fetch.mock.calls[0]?.[1]?.signal?.aborted).toBe(true);
    expect(json).not.toHaveBeenCalled();
    expect(store.patchMessage).not.toHaveBeenCalled();
    expect(rows).toEqual([original]);
  });

  it("keeps the exact original including indentation for a later revert", async () => {
    const { rows, fetch, run } = setup();
    rows[0].text = "  原文  ";
    fetch.mockResolvedValueOnce(new Response(final, { headers }));
    await run();
    expect(rows[0].humanized?.originalText).toBe("  原文  ");
  });

  it("aborts the model request on cancellation, even if the model replies late", async () => {
    const { local, store, rows, fetch, run } = setup();
    const late = delayedResponse();
    fetch.mockReturnValueOnce(late.promise);
    const pending = run();
    local.cancelHumanize("t", "m");
    late.resolve(new Response(final, { headers }));
    await expect(pending).rejects.toMatchObject({ status: 409 });
    expect(fetch.mock.calls[0]?.[1]?.signal?.aborted).toBe(true);
    expect(store.patchMessage).not.toHaveBeenCalled();
    expect(rows).toEqual([original]);
  });

  it("does not overwrite a message replaced with the same text while waiting", async () => {
    const { store, rows, fetch, run } = setup();
    fetch.mockResolvedValueOnce(new Response(final, { headers }));
    const pending = run();
    rows[0] = { ...original, at: 2 };
    await expect(pending).rejects.toMatchObject({ status: 409 });
    expect(store.patchMessage).not.toHaveBeenCalled();
    expect(rows[0]).toEqual({ ...original, at: 2 });
  });

  it("leaves the latest preview and commit alone when a superseded request fails", async () => {
    const { store, rows, fetch, run } = setup();
    const late = delayedResponse();
    fetch.mockReturnValueOnce(late.promise).mockResolvedValueOnce(new Response(final, { headers }));
    const pending = run();
    await run();
    const previews = store.previewMessage.mock.calls.length;
    late.resolve(new Response(partial, { headers }));
    await expect(pending).rejects.toMatchObject({ status: 409 });
    expect(store.previewMessage).toHaveBeenCalledTimes(previews);
    expect(store.patchMessage).toHaveBeenCalledTimes(1);
    expect(rows[0].text).toBe("完整的新回答");
  });
});
