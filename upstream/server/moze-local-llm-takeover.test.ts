import { mkdtempSync, readdirSync, readFileSync, rmSync, writeFileSync } from "node:fs";
import { createServer, type Server } from "node:http";
import type { AddressInfo } from "node:net";
import { tmpdir } from "node:os";
import { join } from "node:path";
import { afterEach, describe, expect, it } from "vitest";
import { json } from "./harness/http.ts";
import {
  createMozeLocalLlm,
  DEFAULT_LOCAL_LLM_ENDPOINT,
  DEFAULT_LOCAL_LLM_MODEL,
  needsAgentWorker,
  normalizeLocalEndpoint,
  pickLocalLlmWorker,
  type WorkerCandidateInstance,
} from "./moze-local-llm.ts";
import { planLocalTurn } from "./moze-worker-policy.ts";

const dirs: string[] = [];
const servers: Server[] = [];

afterEach(async () => {
  await Promise.all(servers.splice(0).map((server) => new Promise((done) => server.close(done))));
  for (const dir of dirs.splice(0)) rmSync(dir, { recursive: true, force: true });
});

function tempDir() {
  const dir = mkdtempSync(join(tmpdir(), "moze-takeover-"));
  dirs.push(dir);
  return dir;
}

function worker(instanceId: string, model: string, displayName = instanceId): WorkerCandidateInstance {
  return {
    instanceId,
    driverKind: instanceId,
    displayName,
    models: { default: model, options: [{ id: model }] },
    snapshot: { state: "available", authenticated: true },
  };
}

async function startLlamaServer(input: {
  models: Array<string | { id?: string; owned_by?: string }>;
  healthStatus?: number;
}) {
  const server = createServer((req, res) => {
    if (req.url === "/health" && req.method === "GET") {
      if (input.healthStatus !== undefined && input.healthStatus !== 200) {
        return json(res, input.healthStatus, { error: "no health" });
      }
      return json(res, 200, { status: "ok" });
    }
    if (req.url === "/v1/models" && req.method === "GET") {
      const data = input.models.map((row) => (typeof row === "string" ? { id: row } : row));
      return json(res, 200, { object: "list", data });
    }
    return json(res, 404, { error: "Not found" });
  });
  servers.push(server);
  await new Promise<void>((done) => server.listen(0, "127.0.0.1", done));
  return `http://127.0.0.1:${(server.address() as AddressInfo).port}/v1`;
}

describe("local LLM worker task detection", () => {
  it.each([
    "你好，今晚睡不着有点累",
    "今天好累，帮我查一下附近有什么好吃的",
    "你帮我搜索一下记忆里的美好",
    "我昨天运行了十公里",
    "这个政策执行起来好难",
    "做自己就好，别想太多",
    "帮我做个饭吧",
    "帮我做个决定",
    "你提醒我明天要开心",
    "谢谢你的提醒",
    "这个网页打不开",
    "打开网页好慢",
    "我今天写了一个函数",
    "你做的网页真好看",
    "你写代码真厉害",
    "帮我看看这个问题",
    "这个函数好难",
    "我今天发了一封邮件",
    "发邮件好麻烦",
    "我整理文件",
    "运行这个脚本很慢",
    "这个脚本运行很慢",
    "帮我查下天气",
    "搜索历史记录怎么清",
    "我在网页上看到一段话",
    "帮我发布朋友圈",
    "这个程序执行不了",
    "我在终端里学习",
    "我想学Python",
  ])("keeps everyday chat local: %s", (text) => {
    expect(needsAgentWorker(text)).toBe(false);
  });

  it.each([
    "你能不能用HTML给我画一个华美的圣诞树",
    "用HTML给我画一个圣诞树",
    "帮我写一个 Python 脚本",
    "写个脚本",
    "写代码",
    "帮我画一只猫",
    "帮我做一个网站",
    "做个网页",
    "帮我做一个交互式页面",
    "帮我写个函数",
    "用 Python 写个爬虫",
    "帮我用 JS 实现快速排序",
    "帮我做一个能计数的计算器",
    "帮我部署这个项目",
    "帮我部署到 VPS",
    "用浏览器打开 example.com",
    "帮我打开网页",
    "帮我整理一下下载文件夹",
    "在终端里运行 npm test",
    "帮我发邮件给老板",
    "帮我设一个每天早上的定时提醒",
    "每天早上八点提醒我喝水",
    "提醒我明天开会",
    "帮我创建一个定时任务",
    "帮我看看这段代码",
    "帮我修复这个登录页的bug",
    "debug this bug",
    "build me a website",
    "write a script",
    "draw a cat",
    "帮我运行这个脚本",
  ])("preserves genuine worker tasks: %s", (text) => {
    expect(needsAgentWorker(text)).toBe(true);
  });

  it("only accepts follow-ups when recent history actually contained a task", () => {
    expect(needsAgentWorker("继续", "user: 用HTML给我画一个圣诞树")).toBe(true);
    expect(needsAgentWorker("开始吧", "user: 帮我写个脚本")).toBe(true);
    expect(needsAgentWorker("那你画啊", "user: 用HTML给我画一个圣诞树")).toBe(true);
    expect(needsAgentWorker("继续", "user: 今晚心情好差")).toBe(false);
    expect(needsAgentWorker("继续", "user: 我昨天运行了十公里")).toBe(false);
    expect(needsAgentWorker("继续", "")).toBe(false);
  });
});

describe("local LLM remote endpoint consent", () => {
  it("rejects public endpoints by default and accepts them only with allowRemoteEndpoint", () => {
    expect(normalizeLocalEndpoint("http://127.0.0.1:8891/v1")).toBe("http://127.0.0.1:8891/v1");
    expect(normalizeLocalEndpoint("http://192.168.1.20:8891/v1")).toBe("http://192.168.1.20:8891/v1");
    expect(() => normalizeLocalEndpoint("https://models.example.com/v1")).toThrow(/allowRemoteEndpoint/);
    expect(() => normalizeLocalEndpoint("http://models.example.com/v1")).toThrow(/https/);
    expect(() => normalizeLocalEndpoint("http://models.example.com/v1", true)).toThrow(/https/);
    expect(normalizeLocalEndpoint("https://models.example.com/v1", true)).toBe("https://models.example.com/v1");
  });

  it("persists, reloads and patches allowRemoteEndpoint with a strict schema", async () => {
    const dir = tempDir();
    const llm = createMozeLocalLlm(dir);
    expect(llm.getConfig()).toMatchObject({
      endpoint: DEFAULT_LOCAL_LLM_ENDPOINT,
      allowRemoteEndpoint: false,
    });
    expect(() => llm.saveConfig({ endpoint: "https://models.example.com/v1" }))
      .toThrow(/allowRemoteEndpoint/);
    expect(llm.getConfig().endpoint).toBe(DEFAULT_LOCAL_LLM_ENDPOINT);
    expect(() => llm.saveConfig({ allowRemoteEndpoint: "yes" })).toThrow();
    await expect(llm.health("https://models.example.com/v1")).rejects.toMatchObject({ status: 400 });

    const saved = llm.saveConfig({ endpoint: "https://models.example.com/v1", allowRemoteEndpoint: true });
    expect(saved).toMatchObject({
      endpoint: "https://models.example.com/v1",
      allowRemoteEndpoint: true,
    });
    expect(JSON.parse(readFileSync(join(dir, "moze-local-llm.json"), "utf8"))).toMatchObject({
      endpoint: "https://models.example.com/v1",
      allowRemoteEndpoint: true,
    });
    expect(createMozeLocalLlm(dir).getConfig()).toMatchObject({
      endpoint: "https://models.example.com/v1",
      allowRemoteEndpoint: true,
    });
    expect(() => llm.saveConfig({ allowRemoteEndpoint: false })).toThrow(/allowRemoteEndpoint/);
    expect(llm.getConfig()).toMatchObject({
      endpoint: "https://models.example.com/v1",
      allowRemoteEndpoint: true,
    });
  });

  it("rejects a stored public endpoint when allowRemoteEndpoint is absent or false", () => {
    const dir = tempDir();
    writeFileSync(join(dir, "moze-local-llm.json"), JSON.stringify({
      mode: "chat",
      endpoint: "https://models.example.com/v1",
      model: "custom-model",
    }), "utf8");
    const llm = createMozeLocalLlm(dir);
    const cfg = llm.getConfig();
    expect(cfg.allowRemoteEndpoint).toBe(false);
    expect(cfg.endpoint).toBe(DEFAULT_LOCAL_LLM_ENDPOINT);
    expect(cfg.mode).toBe("chat");

    const dir2 = tempDir();
    writeFileSync(join(dir2, "moze-local-llm.json"), JSON.stringify({
      mode: "chat",
      endpoint: "https://models.example.com/v1",
      allowRemoteEndpoint: true,
      model: "custom-model",
    }), "utf8");
    expect(createMozeLocalLlm(dir2).getConfig()).toMatchObject({
      endpoint: "https://models.example.com/v1",
      allowRemoteEndpoint: true,
    });
  });
});

describe("local LLM worker consent validation", () => {
  const a = { instanceId: "codex", model: "model-a" };
  const b = { instanceId: "opencodeGo", model: "model-b" };

  it("clears stale consent on target, mode, or delegation changes and keeps matching consent", () => {
    const dir = tempDir();
    const llm = createMozeLocalLlm(dir);

    expect(llm.saveConfig({
      delegateTasks: true,
      workerInstanceId: a.instanceId,
      workerModel: a.model,
      workerConsent: a,
    }).workerConsent).toEqual(a);

    // Target changes while the old consent is still present must atomically clear that consent.
    expect(llm.saveConfig({
      workerInstanceId: b.instanceId,
      workerModel: b.model,
      workerConsent: a,
    }).workerConsent).toBeUndefined();
    expect(llm.getConfig().workerConsent).toBeUndefined();

    // Instance mismatch and model mismatch are both rejected as stale.
    expect(llm.saveConfig({
      workerInstanceId: a.instanceId,
      workerModel: a.model,
      workerConsent: a,
    }).workerConsent).toEqual(a);
    expect(llm.saveConfig({
      workerInstanceId: b.instanceId,
      workerConsent: a,
    }).workerConsent).toBeUndefined();
    expect(llm.saveConfig({
      workerInstanceId: a.instanceId,
      workerModel: a.model,
      workerConsent: a,
    }).workerConsent).toEqual(a);
    expect(llm.saveConfig({
      workerModel: b.model,
      workerConsent: a,
    }).workerConsent).toBeUndefined();

    // Matching new target and consent together is accepted and persisted.
    expect(llm.saveConfig({
      workerInstanceId: b.instanceId,
      workerModel: b.model,
      workerConsent: b,
    }).workerConsent).toEqual(b);
    expect(createMozeLocalLlm(dir).getConfig().workerConsent).toEqual(b);

    // Disabling delegation while a stale consent is still supplied clears it instead of keeping it.
    const disabled = llm.saveConfig({ delegateTasks: false, workerConsent: b });
    expect(disabled.delegateTasks).toBe(false);
    expect(disabled.workerConsent).toBeUndefined();
    expect(createMozeLocalLlm(dir).getConfig().workerConsent).toBeUndefined();

    // Leaving chat/both modes also clears consent.
    const auto = llm.saveConfig({
      mode: "chat",
      delegateTasks: true,
      workerInstanceId: "",
      workerModel: "",
      workerConsent: b,
    });
    expect(auto.workerConsent).toEqual(b);
    const humanizerOnly = llm.saveConfig({ mode: "humanizer", workerConsent: b });
    expect(humanizerOnly.workerConsent).toBeUndefined();
    expect(createMozeLocalLlm(dir).getConfig().workerConsent).toBeUndefined();
  });
});

describe("local LLM corrupt config preservation", () => {
  it("backs up corrupt JSON before the next save and writes the new config", () => {
    const dir = tempDir();
    const file = join(dir, "moze-local-llm.json");
    writeFileSync(file, "{ definitely not json", "utf8");
    const llm = createMozeLocalLlm(dir);
    expect(llm.getConfig()).toMatchObject({ mode: "both", endpoint: DEFAULT_LOCAL_LLM_ENDPOINT });
    expect(readdirSync(dir).filter((name) => name.includes(".corrupt-"))).toHaveLength(0);

    llm.saveConfig({ mode: "chat" });
    const backups = readdirSync(dir).filter((name) => name.startsWith("moze-local-llm.json.corrupt-"));
    expect(backups).toHaveLength(1);
    expect(readFileSync(join(dir, backups[0]!), "utf8")).toBe("{ definitely not json");
    expect(JSON.parse(readFileSync(file, "utf8"))).toMatchObject({ mode: "chat" });
    expect(createMozeLocalLlm(dir).getConfig().mode).toBe("chat");
  });

  it("also preserves a schema-invalid config file before overwriting it", () => {
    const dir = tempDir();
    const file = join(dir, "moze-local-llm.json");
    const original = JSON.stringify({ mode: "chat", ctxSize: "not-a-number" });
    writeFileSync(file, original, "utf8");
    const llm = createMozeLocalLlm(dir);
    expect(llm.getConfig().ctxSize).toBe(8192);
    llm.saveConfig({ model: "custom-model" });
    const backups = readdirSync(dir).filter((name) => name.startsWith("moze-local-llm.json.corrupt-"));
    expect(backups).toHaveLength(1);
    expect(readFileSync(join(dir, backups[0]!), "utf8")).toBe(original);
    expect(JSON.parse(readFileSync(file, "utf8"))).toMatchObject({ model: "custom-model" });
  });
});

describe("local LLM auto worker consent preference", () => {
  it("prefers the consented instance/model when auto is ready, otherwise falls back and requires fresh consent", () => {
    const codex = worker("codex", "model-a", "Codex");
    const opencode = worker("opencodeGo", "model-b", "OpenCode");
    const candidates = [codex, opencode];
    const consent = { instanceId: "codex", model: "model-a" };
    const autoConsent = {
      delegateTasks: true,
      workerInstanceId: "",
      workerModel: "",
      workerConsent: consent,
    };
    expect(pickLocalLlmWorker(candidates, {}, [{ modelSelection: { instanceId: "opencodeGo", model: "model-b" } }], autoConsent))
      .toEqual({ instanceId: "codex", model: "model-a", displayName: "Codex" });

    // Consented worker goes offline: normal priority returns opencodeGo, which does not match consent.
    codex.snapshot = { state: "available", authenticated: false };
    expect(pickLocalLlmWorker(candidates, {}, [], autoConsent))
      .toEqual({ instanceId: "opencodeGo", model: "model-b", displayName: "OpenCode" });

    const dir = tempDir();
    const cfg = {
      ...createMozeLocalLlm(dir).getConfig(),
      delegateTasks: true,
      workerInstanceId: "",
      workerModel: "",
      workerConsent: consent,
    };
    expect(() => planLocalTurn(cfg, "用HTML给我画一个圣诞树", "", () => pickLocalLlmWorker(candidates, {}, [], cfg)))
      .toThrow(/确认/);

    // Consented model removed while instance is ready: do not silently reuse consent for another model.
    codex.snapshot = { state: "available", authenticated: true };
    codex.models = { default: "model-c", options: [{ id: "model-c" }] };
    expect(pickLocalLlmWorker(candidates, {}, [], autoConsent))
      .toEqual({ instanceId: "opencodeGo", model: "model-b", displayName: "OpenCode" });
  });
});

describe("local LLM health model verification", () => {
  it("rejects a reachable endpoint that does not serve the configured model or alias", async () => {
    const url = await startLlamaServer({ models: ["some-other-model"] });
    const llm = createMozeLocalLlm(tempDir());
    llm.saveConfig({ endpoint: url });
    const health = await llm.health();
    expect(health.reachable).toBe(false);
    expect(health.models).toEqual(["some-other-model"]);
    expect(health.error).toMatch(/not serving/);
    expect(health.error).toContain("some-other-model");
  });

  it("accepts the configured model or the human-friend alias and keeps /health fallback behavior", async () => {
    const url = await startLlamaServer({ models: [{ id: DEFAULT_LOCAL_LLM_MODEL }], healthStatus: 404 });
    const llm = createMozeLocalLlm(tempDir());
    llm.saveConfig({ endpoint: url, model: "custom-model" });
    const health = await llm.health();
    expect(health).toMatchObject({
      reachable: true,
      models: [DEFAULT_LOCAL_LLM_MODEL],
      status: "http_404",
    });
    expect(health.error).toBeUndefined();

    const customUrl = await startLlamaServer({ models: ["custom-model"] });
    llm.saveConfig({ endpoint: customUrl, model: "custom-model" });
    expect(await llm.health()).toMatchObject({ reachable: true, models: ["custom-model"] });

    const wrongUrl = await startLlamaServer({ models: ["other-model"] });
    llm.saveConfig({ endpoint: wrongUrl, model: "custom-model" });
    const wrong = await llm.health();
    expect(wrong.reachable).toBe(false);
    expect(wrong.error).toMatch(/custom-model/);
  });
});
