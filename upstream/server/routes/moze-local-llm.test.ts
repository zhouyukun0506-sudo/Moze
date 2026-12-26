import { existsSync, mkdtempSync, readFileSync, rmSync, writeFileSync } from "node:fs";
import { createServer, type Server } from "node:http";
import type { AddressInfo } from "node:net";
import { tmpdir } from "node:os";
import { join } from "node:path";
import { afterEach, describe, expect, it, vi } from "vitest";
import type { AppConfig } from "../config.ts";
import type { InstanceConfigMap } from "../contracts.ts";
import { json, readBody } from "../harness/http.ts";
import {
  buildHumanizerContext,
  createMozeLocalLlm,
  LOCAL_LLM_INSTANCE_ID,
  needsAgentWorker,
  pickLocalLlmWorker,
  protectNonProse,
  restoreNonProse,
  restoreNonProseStreaming,
  shouldAutoHumanize,
  stripThinkTags,
  syncLocalLlmInstance,
  trimTranscriptForLocalLlm,
  type WorkerCandidateInstance,
} from "../moze-local-llm.ts";
import type { RequestAuth } from "../request-auth.ts";
import type { Message } from "../store.ts";
import { mozeLocalLlmRoutes } from "./moze-local-llm.ts";
import { dispatchRoutes } from "./table.ts";

const OWNER = { kind: "loopback", scopes: ["admin", "client"] } as unknown as RequestAuth;
const GUEST = { kind: "session", via: "cookie", scopes: ["client"], session: { id: "s1", email: "guest@acme.test" } } as unknown as RequestAuth;

const servers: Server[] = [];
const dirs: string[] = [];

afterEach(async () => {
  await Promise.all(servers.splice(0).map((server) => new Promise((done) => server.close(done))));
  for (const dir of dirs.splice(0)) rmSync(dir, { recursive: true, force: true });
});

async function createFakeLlamaServer(options?: { failChat?: boolean; reply?: (userContent: string) => string }) {
  const calls: Array<{ url: string; body: unknown }> = [];
  const server = createServer(async (req, res) => {
    const raw = await readBody(req, 1024 * 1024).catch(() => undefined);
    calls.push({ url: req.url ?? "", body: raw });
    if (req.url === "/health" && req.method === "GET") {
      return json(res, 200, { status: "ok" });
    }
    if (req.url === "/v1/models" && req.method === "GET") {
      return json(res, 200, { object: "list", data: [{ id: "human-friend-q35-4b", owned_by: "llamacpp" }] });
    }
    if (req.url === "/v1/chat/completions" && req.method === "POST") {
      if (options?.failChat) return json(res, 500, { error: { message: "boom" } });
      const reqBody = raw as { messages?: Array<{ role: string; content: string }> };
      const userMsg = reqBody.messages?.find((m) => m.role === "user")?.content ?? "";
      const content = options?.reply
        ? options.reply(userMsg)
        : `<think>hidden internal reasoning</think>\n别太勉强自己，先把这段跑通再说。\n\n[[MOZE_KEEP_0]]\n[[MOZE_KEEP_1]]`;
      return json(res, 200, {
        model: "human-friend-q35-4b",
        choices: [{ message: { role: "assistant", content } }],
      });
    }
    return json(res, 404, { error: "Not found" });
  });
  servers.push(server);
  await new Promise<void>((done) => server.listen(0, "127.0.0.1", done));
  return { url: `http://127.0.0.1:${(server.address() as AddressInfo).port}/v1`, calls };
}

function createFakeStore(initial: Message[]) {
  const rows = initial.map((row) => ({ ...row }));
  const patches: Array<{ threadId: string; messageId: string; patch: Partial<Message> }> = [];
  return {
    rows,
    previews: [] as Message[],
    previewMessage(_threadId: string, message: Message) { this.previews.push(message); },
    patches,
    activePath: () => rows,
    messagesFor: () => rows,
    patchMessage: (threadId: string, messageId: string, patch: Partial<Message>) => {
      const idx = rows.findIndex((m) => m.id === messageId);
      if (idx === -1) return null;
      const updated = { ...rows[idx], ...patch };
      rows[idx] = updated;
      patches.push({ threadId, messageId, patch });
      return updated;
    },
  };
}

async function createHarness(
  auth: RequestAuth = OWNER,
  initialMessages: Message[] = [],
  options?: { failSync?: () => boolean },
) {
  const dir = mkdtempSync(join(tmpdir(), "moze-local-llm-"));
  dirs.push(dir);
  const localLlm = createMozeLocalLlm(dir);
  const store = createFakeStore(initialMessages);
  const appConfig: AppConfig = { instances: {} } as AppConfig;
  const persisted: InstanceConfigMap[] = [];
  const routes = [
    mozeLocalLlmRoutes({
      localLlm,
      on: () => true,
      store,
      syncInstance: async (localConfig) => {
        if (options?.failSync?.()) throw new Error("instance sync failed");
        await syncLocalLlmInstance({
          appConfig,
          localConfig,
          persistProviderInstance: async (id, instances) => {
            appConfig.instances = instances;
            persisted.push(structuredClone(instances));
            expect(Object.hasOwn(instances, id)).toBe(true);
          },
        });
      },
    }),
  ];
  const server = createServer((req, res) => {
    const url = new URL(req.url ?? "/", "http://127.0.0.1");
    void dispatchRoutes(routes, { req, res, url, path: url.pathname, method: req.method ?? "GET", auth, json, readBody })
      .then((handled) => {
        if (!handled) json(res, 404, { error: "not routed" });
      });
  });
  servers.push(server);
  await new Promise<void>((done) => server.listen(0, "127.0.0.1", done));
  const base = `http://127.0.0.1:${(server.address() as AddressInfo).port}`;
  const call = async (method: string, path: string, body?: unknown) => {
    const response = await fetch(`${base}${path}`, {
      method,
      ...(body === undefined ? {} : { headers: { "content-type": "application/json" }, body: JSON.stringify(body) }),
    });
    return { status: response.status, body: (await response.json()) as Record<string, any> };
  };
  return { dir, localLlm, store, appConfig, persisted, call };
}

describe("moze local llm dual-mode", () => {
  it("preserves fenced code blocks, inline code, markdown links, and bare URLs cleanly", () => {
    const input = [
      "当然可以！请访问 [官方文档](https://example.com/docs) 或 https://sites.example.test/s/demo/，",
      "运行 `npm run dev`，完整示例：",
      "```ts",
      "const x = 'https://keep.me';",
      "```",
    ].join("\n");
    const masked = protectNonProse(input);
    expect(masked.tokens).toHaveLength(4);
    expect(masked.masked).not.toContain("https://example.com/docs");
    expect(masked.masked).not.toContain("npm run dev");
    expect(masked.masked).not.toContain("const x = 'https://keep.me'");

    // Even if model omits one placeholder, restoreNonProse appends it rather than dropping code/links.
    const partial = "看看 [[MOZE_KEEP_0]]，跑一下 [[MOZE_KEEP_2]] 就行了。";
    const restored = restoreNonProse(partial, masked.tokens);
    expect(restored).toContain("[官方文档](https://example.com/docs)");
    expect(restored).toContain("https://sites.example.test/s/demo/");
    expect(restored).toContain("`npm run dev`");
    expect(restored).toContain("const x = 'https://keep.me';");
  });

  it("strips thinking tags and skips IUI widgets, short texts, and self-originated replies", () => {
    expect(stripThinkTags("<think>\ninternal plan\n</think>\n\n说点实在的。")).toBe("说点实在的。");
    expect(shouldAutoHumanize("短", { mode: "both", autoHumanize: true })).toBe(false);
    expect(shouldAutoHumanize("这是一段正常的测试回复，长度完全足够被改写。", { mode: "chat", autoHumanize: true })).toBe(false);
    expect(
      shouldAutoHumanize("这是一段正常的测试回复，长度完全足够被改写。", { mode: "both", autoHumanize: true }, { sourceInstanceId: LOCAL_LLM_INSTANCE_ID }),
    ).toBe(false);
    expect(shouldAutoHumanize("```iui\n{\"title\":\"Card\"}\n```\n下面是说明文字，长度也足够。", { mode: "both", autoHumanize: true })).toBe(false);
    expect(shouldAutoHumanize("```intelligence-ui\n{\"kind\":\"status\",\"items\":[]}\n```\n说明文字也在这里，长度超过二十字符。", { mode: "both", autoHumanize: true })).toBe(false);
    expect(shouldAutoHumanize("~~~intelligence-ui\n{\"kind\":\"cards\"}\n~~~\n说明文字超过二十字符，应跳过改写。", { mode: "both", autoHumanize: true })).toBe(false);
    expect(shouldAutoHumanize("<!doctype html><html><body><div>tree</div></body></html>", { mode: "both", autoHumanize: true })).toBe(false);
    expect(shouldAutoHumanize("当然可以！以下是您需要的三点建议，请查收并随时反馈。", { mode: "both", autoHumanize: true })).toBe(true);
  });

  it("detects coding/tool requests and selects an authenticated Worker while keeping casual chat local", () => {
    expect(needsAgentWorker("你好，今晚睡不着有点累")).toBe(false);
    expect(needsAgentWorker("你能不能用HTML给我画一个华美的圣诞树")).toBe(true);
    expect(needsAgentWorker("那你画啊", "user: 用HTML给我画一个圣诞树")).toBe(true);
    expect(needsAgentWorker("那你画啊", "user: 今晚心情好差")).toBe(false);

    const candidates: WorkerCandidateInstance[] = [
      { instanceId: LOCAL_LLM_INSTANCE_ID, driverKind: "openai-compat", displayName: "Local", models: { default: "human-friend-q35-4b", options: [] }, snapshot: { state: "available", authenticated: true } },
      { instanceId: "deepseek", driverKind: "deepseekAgent", displayName: "DeepSeek", models: { default: "deepseek-v4", options: [{ id: "deepseek-v4" }] }, snapshot: { state: "available", authenticated: false } },
      { instanceId: "opencodeGo", driverKind: "opencodeGo", displayName: "OpenCode", models: { default: "opencode-go/deepseek-v4.1-flash", options: [{ id: "opencode-go/deepseek-v4.1-flash" }] }, snapshot: { state: "available", authenticated: true } },
      { instanceId: "codex", driverKind: "codex", displayName: "Codex", models: { default: "gpt-6.2-sol", options: [{ id: "gpt-6.2-sol" }] }, snapshot: { state: "available", authenticated: true } },
    ];
    expect(pickLocalLlmWorker(candidates, {}, [{ modelSelection: { instanceId: "opencodeGo", model: "opencode-go/deepseek-v4.1-flash" } }], {
      delegateTasks: true,
      workerInstanceId: "",
      workerModel: "",
    })).toEqual({
      instanceId: "opencodeGo",
      model: "opencode-go/deepseek-v4.1-flash",
      displayName: "OpenCode",
    });

    expect(pickLocalLlmWorker(candidates, {}, [], {
      delegateTasks: true,
      workerInstanceId: "deepseek",
      workerModel: "",
    })).toBeNull();
    expect(pickLocalLlmWorker(candidates, {}, [], {
      delegateTasks: true,
      workerInstanceId: "codex",
      workerModel: "gpt-6.2-sol",
    })).toEqual({
      instanceId: "codex",
      model: "gpt-6.2-sol",
      displayName: "Codex",
    });
    expect(pickLocalLlmWorker(candidates, {}, [], {
      delegateTasks: false,
      workerInstanceId: "codex",
      workerModel: "",
    })).toBeNull();
  });

  it("preserves all defaults when migrating a legacy moze-local-llm.json missing new keys", () => {
    const dir = mkdtempSync(join(tmpdir(), "moze-local-llm-legacy-"));
    dirs.push(dir);
    writeFileSync(join(dir, "moze-local-llm.json"), JSON.stringify({
      mode: "both",
      endpoint: "http://127.0.0.1:8891/v1",
      model: "human-friend-q35-4b",
    }), "utf8");
    const legacy = createMozeLocalLlm(dir);
    const cfg = legacy.getConfig();
    expect(cfg.delegateTasks).toBe(false);
    expect(cfg.allowRemoteEndpoint).toBe(false);
    expect(cfg.workerInstanceId).toBe("");
    expect(cfg.workerModel).toBe("");
    expect(cfg.ctxSize).toBe(8192);
    expect(cfg.streamHumanize).toBe(true);
    expect(pickLocalLlmWorker([
      { instanceId: "opencodeGo", driverKind: "opencodeGo", displayName: "OpenCode", models: { default: "opencode-go/deepseek-v4.1-flash", options: [] }, snapshot: { state: "available", authenticated: true } },
    ], {}, [], cfg)).toBeNull();
  });

  it("configures endpoints, syncs provider instance on mode changes, and supports manual humanize + revert", async () => {
    const fakeLlama = await createFakeLlamaServer();
    const initial: Message[] = [
      { id: "u1", role: "user", kind: "text", text: "部署老失败我好烦", at: 1 },
      {
        id: "m1",
        role: "bot",
        kind: "text",
        text: "当然可以！以下是排查步骤：\n```bash\ncurl https://example.com/check\n```\n详见 https://example.com/help",
        at: 2,
      },
    ];
    const { dir, appConfig, call, store } = await createHarness(OWNER, initial);

    const saved = await call("PUT", "/api/moze/local-llm/config", {
      mode: "both",
      endpoint: fakeLlama.url,
      autoHumanize: true,
      externalConsent: {
        endpoint: fakeLlama.url,
        contextTurns: 6,
        autoHumanize: true,
      },
    });
    expect(saved.status).toBe(200);
    expect(saved.body.config.allowRemoteEndpoint).toBe(false);
    expect(saved.body.health.reachable).toBe(true);
    expect(saved.body.health.models).toEqual(["human-friend-q35-4b"]);
    expect(existsSync(join(dir, "moze-local-llm.json"))).toBe(true);
    expect(readFileSync(join(dir, "moze-local-llm.json"), "utf8")).toContain(fakeLlama.url);
    expect(appConfig.instances?.[LOCAL_LLM_INSTANCE_ID]).toMatchObject({
      driver: "openai-compat",
      hidden: false,
    });

    const humanizedMsg = await call("POST", "/api/moze/local-llm/messages/humanize", {
      threadId: "t1",
      messageId: "m1",
    });
    expect(humanizedMsg.status).toBe(200);
    expect(humanizedMsg.body.message.text).not.toContain("<think>");
    expect(humanizedMsg.body.message.text).toContain("别太勉强自己");
    expect(humanizedMsg.body.message.text).toContain("curl https://example.com/check");
    expect(humanizedMsg.body.message.text).toContain("https://example.com/help");
    expect(humanizedMsg.body.message.humanized.originalText).toContain("当然可以");

    // Re-running revert restores the exact original text.
    const reverted = await call("POST", "/api/moze/local-llm/messages/revert", {
      threadId: "t1",
      messageId: "m1",
    });
    expect(reverted.status).toBe(200);
    expect(reverted.body.message.text).toContain("当然可以");
    expect(reverted.body.message.humanized).toBeUndefined();
    expect(store.rows[1]!.text).toContain("当然可以");

    // Switching to humanizer-only hides the chat instance without removing it.
    const humanizerOnly = await call("PUT", "/api/moze/local-llm/config", { mode: "humanizer" });
    expect(humanizerOnly.status).toBe(200);
    expect(appConfig.instances?.[LOCAL_LLM_INSTANCE_ID]?.hidden).toBe(true);
  });

  it("exposes self-check reason and external consent, blocking humanize until confirmed and keeping originals for revert", async () => {
    const fakeLlama = await createFakeLlamaServer();
    const initial: Message[] = [
      { id: "u1", role: "user", kind: "text", text: "部署老失败", at: 1 },
      { id: "m1", role: "bot", kind: "text", text: "当然可以，请先检查端口和权限，希望能帮到您。", at: 2 },
    ];
    const { call, store } = await createHarness(OWNER, initial);
    const saved = await call("PUT", "/api/moze/local-llm/config", {
      mode: "both",
      endpoint: fakeLlama.url,
      autoHumanize: true,
    });
    expect(saved.status).toBe(200);
    expect(saved.body).toMatchObject({
      externalService: true,
      externalConsentValid: false,
      externalConsentRequired: true,
      health: { reachable: true, reason: "ok" },
    });
    const config = await call("GET", "/api/moze/local-llm/config");
    expect(config.body).toMatchObject({
      externalService: true,
      externalConsentRequired: true,
      health: { reason: "ok", models: ["human-friend-q35-4b"] },
    });
    const refused = await call("POST", "/api/moze/local-llm/messages/humanize", {
      threadId: "t1",
      messageId: "m1",
    });
    expect(refused.status).toBe(409);
    expect(fakeLlama.calls.some((entry) => entry.url === "/v1/chat/completions")).toBe(false);
    expect(store.rows[1]!.text).toBe(initial[1]!.text);
    expect(store.patches).toHaveLength(0);

    const confirmed = await call("PUT", "/api/moze/local-llm/config", {
      externalConsent: { endpoint: fakeLlama.url, contextTurns: 6, autoHumanize: true },
    });
    expect(confirmed.status).toBe(200);
    expect(confirmed.body).toMatchObject({
      externalConsentValid: true,
      externalConsentRequired: false,
      config: { externalConsent: { endpoint: fakeLlama.url, contextTurns: 6, autoHumanize: true } },
    });
    const humanized = await call("POST", "/api/moze/local-llm/messages/humanize", {
      threadId: "t1",
      messageId: "m1",
    });
    expect(humanized.status).toBe(200);
    expect(humanized.body.message.humanized.originalText).toBe(initial[1]!.text);
    const reverted = await call("POST", "/api/moze/local-llm/messages/revert", {
      threadId: "t1",
      messageId: "m1",
    });
    expect(reverted.status).toBe(200);
    expect(reverted.body.message.text).toBe(initial[1]!.text);
    expect(reverted.body.message.humanized).toBeUndefined();
  });

  it("rolls back local config to the previous settings when syncInstance fails on PUT", async () => {
    let failSync = false;
    const { dir, localLlm, call, persisted } = await createHarness(OWNER, [], { failSync: () => failSync });
    const initial = await call("PUT", "/api/moze/local-llm/config", {
      mode: "both",
      endpoint: "http://127.0.0.1:8891/v1",
      model: "human-friend-q35-4b",
    });
    expect(initial.status).toBe(200);
    const before = localLlm.getConfig();
    const persistedBefore = persisted.length;

    failSync = true;
    const failed = await call("PUT", "/api/moze/local-llm/config", {
      endpoint: "http://127.0.0.1:8892/v1",
      model: "other-model",
      delegateTasks: true,
      workerInstanceId: "codex",
      workerModel: "model-a",
      workerConsent: { instanceId: "codex", model: "model-a" },
      allowRemoteEndpoint: true,
    });
    expect(failed.status).toBe(500);
    expect(failed.body.error).toContain("instance sync failed");
    expect(persisted).toHaveLength(persistedBefore);

    const after = localLlm.getConfig();
    expect(after.endpoint).toBe(before.endpoint);
    expect(after.model).toBe(before.model);
    expect(after.delegateTasks).toBe(before.delegateTasks);
    expect(after.workerInstanceId).toBe(before.workerInstanceId);
    expect(after.workerConsent).toBeUndefined();
    expect(after.allowRemoteEndpoint).toBe(false);
    const onDisk = JSON.parse(readFileSync(join(dir, "moze-local-llm.json"), "utf8"));
    expect(onDisk.endpoint).toBe(before.endpoint);
    expect(onDisk.model).toBe(before.model);
    expect(onDisk.delegateTasks).toBe(false);

    // Fresh instance reloads the rolled-back values too.
    expect(createMozeLocalLlm(dir).getConfig()).toMatchObject({
      endpoint: before.endpoint,
      model: before.model,
      allowRemoteEndpoint: false,
    });
  });

  it("enforces owner auth and falls back safely when local llama-server is offline", async () => {
    const guestHarness = await createHarness(GUEST);
    expect((await guestHarness.call("GET", "/api/moze/local-llm/config")).status).toBe(403);

    const fakeLlama = await createFakeLlamaServer({ failChat: true });
    const dir = mkdtempSync(join(tmpdir(), "moze-local-llm-auto-"));
    dirs.push(dir);
    const localLlm = createMozeLocalLlm(dir);
    localLlm.saveConfig({ mode: "both", endpoint: fakeLlama.url, autoHumanize: true });
    const store = createFakeStore([
      { id: "u1", role: "user", kind: "text", text: "怎么办", at: 1 },
      { id: "m2", role: "bot", kind: "text", text: "当然可以，以下是完整建议，希望可以帮到您解决当前的问题。", at: 2 },
    ]);
    const ok = await localLlm.autoHumanizeMessage({
      store,
      threadId: "t1",
      messageId: "m2",
      text: store.rows[1]!.text!,
      sourceInstanceId: "anthropic",
    });
    expect(ok).toBe(false);
    expect(store.patches).toHaveLength(0);
  });

  it("streams SSE humanize patches cleanly and holds back <think> and partial keep tokens", async () => {
    // Pure streaming helper check
    expect(restoreNonProseStreaming("<think>reasoning", [])).toBe("");
    expect(restoreNonProseStreaming("<think>ok</think>先别急，看 [[MOZE_KEEP_", ["https://example.com"])).toBe("先别急，看 ");
    expect(restoreNonProseStreaming("<think>ok</think>先看 [[MOZE_KEEP_0]] 再说", ["https://example.com"])).toBe("先看 https://example.com 再说");

    const sseServer = createServer(async (req, res) => {
      if (req.url === "/health") return json(res, 200, { status: "ok" });
      if (req.url === "/v1/models") return json(res, 200, { data: [{ id: "human-friend-q35-4b" }] });
      if (req.url === "/v1/chat/completions") {
        res.writeHead(200, { "content-type": "text/event-stream; charset=utf-8" });
        const chunks = [
          "<think>plan",
          "</think>别太",
          "焦虑，先",
          "跑下 ",
          "[[MOZE_KEEP_",
          "0]] 就行。",
        ];
        for (const piece of chunks) {
          res.write(`data: ${JSON.stringify({ model: "human-friend-q35-4b", choices: [{ delta: { content: piece } }] })}\n\n`);
          await new Promise((r) => setTimeout(r, 45));
        }
        res.write(`data: ${JSON.stringify({ timings: { predicted_per_second: 14.2 }, usage: { completion_tokens: 18 } })}\n\n`);
        res.write("data: [DONE]\n\n");
        res.end();
        return;
      }
      json(res, 404, {});
    });
    servers.push(sseServer);
    await new Promise<void>((done) => sseServer.listen(0, "127.0.0.1", done));
    const url = `http://127.0.0.1:${(sseServer.address() as AddressInfo).port}/v1`;

    const initial: Message[] = [
      { id: "u1", role: "user", kind: "text", text: "今天上线老报错", at: 1 },
      { id: "b1", role: "bot", kind: "text", text: "之前好像是端口问题", at: 2 },
      { id: "u2", role: "user", kind: "text", text: "现在又挂了", at: 3 },
      { id: "m1", role: "bot", kind: "text", text: "当然可以，请参考 https://example.com/fix，希望能帮到您！", at: 4 },
    ];
    const { call, store } = await createHarness(OWNER, initial);
    await call("PUT", "/api/moze/local-llm/config", {
      endpoint: url,
      streamHumanize: true,
      humanizerContextTurns: 4,
      externalConsent: { endpoint: url, contextTurns: 4, autoHumanize: true },
    });

    const ctx = buildHumanizerContext(initial, "m1", 4);
    expect(ctx).toContain("用户：今天上线老报错");
    expect(ctx).toContain("助手：之前好像是端口问题");
    expect(ctx).not.toContain("希望能帮到您");

    const res = await call("POST", "/api/moze/local-llm/messages/humanize", { threadId: "t1", messageId: "m1" });
    expect(res.status).toBe(200);
    expect(res.body.tokensPerSecond).toBe(14.2);
    expect(res.body.message.text).toBe("别太焦虑，先跑下 https://example.com/fix 就行。");
    expect(res.body.message.humanized.streaming).toBe(false);
    expect(store.patches).toHaveLength(1);
    expect(store.previews.some(p => p.humanized?.streaming && !String(p.text).includes("[[MOZE_KEEP"))).toBe(true);
  });

  const sse = (content: string, end: string) => new Response(
    `data: ${JSON.stringify({ choices: [{ delta: { content } }] })}\n\n${end}`,
    { headers: { "content-type": "text/event-stream" } },
  );
  const original: Message = { id: "m", role: "bot", kind: "text", text: "完整的原始答复", at: 1 };
  const target = { threadId: "t", messageId: "m", mode: "manual" as const };

  it.each([
    ["EOF", ""],
    ["length", 'data: {"choices":[{"finish_reason":"length"}]}\n\ndata: [DONE]\n\n'],
    ["error", 'data: {"error":{"message":"failed"}}\n\ndata: [DONE]\n\n'],
    ["broken", "data: {\n\ndata: [DONE]\n\n"],
  ])("keeps the original on %s without persisting a partial message", async (_, end) => {
    const { store, localLlm } = await createHarness(OWNER, [original]);
    const mock = vi.spyOn(globalThis, "fetch").mockResolvedValueOnce(sse("改写到一半", end));
    try {
      await expect(localLlm.streamHumanizeMessage({ store, ...target })).rejects.toMatchObject({ status: 502 });
      expect(store.rows).toEqual([original]);
      expect(store.patches).toHaveLength(0);
      expect(store.previews.at(-1)).toEqual(original);
    } finally { mock.mockRestore(); }
  });

  it.each(["revert", "retry", "edit"])("rejects a late completion after %s", async action => {
    const { store, localLlm } = await createHarness(OWNER, [original]);
    let resolveLate!: (value: Response) => void;
    const latePromise = new Promise<Response>((resolve) => { resolveLate = resolve; });
    const mock = vi.spyOn(globalThis, "fetch").mockReturnValueOnce(latePromise)
      .mockResolvedValueOnce(sse("最新结果", 'data: {"choices":[{"finish_reason":"stop"}]}\n\n'));
    try {
      const result = localLlm.streamHumanizeMessage({ store, ...target });
      if (action === "retry") await localLlm.streamHumanizeMessage({ store, ...target });
      if (action === "revert") localLlm.cancelHumanize("t", "m");
      if (action === "edit") store.patchMessage("t", "m", { text: "手动编辑" });
      resolveLate(sse("过期结果", "data: [DONE]\n\n"));
      await expect(result).rejects.toMatchObject({ status: 409 });
      expect(store.rows[0].text).toBe(action === "retry" ? "最新结果" : action === "edit" ? "手动编辑" : original.text);
    } finally { mock.mockRestore(); }
  });

  it("trims conversation transcript smoothly inside local ctxSize budget", () => {
    const history = Array.from({ length: 16 }, (_, idx) => ({
      role: idx % 2 === 0 ? "user" as const : "assistant" as const,
      text: `第 ${idx + 1} 轮测试消息：` + "这是一段用于测试滑动窗口裁剪的长文本内容。".repeat(25),
    }));
    const trimmed = trimTranscriptForLocalLlm(history, {
      systemPrompt: "深夜朋友提示词",
      currentUserText: "今天还是有点累",
      ctxSize: 4096,
      maxOutputTokens: 700,
      maxTurns: 12,
    });
    expect(trimmed.length).toBeGreaterThanOrEqual(2);
    expect(trimmed.length).toBeLessThan(history.length);
    expect(trimmed.at(-1)?.text).toContain("第 16 轮");
  });
});
