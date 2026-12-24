import { mkdtempSync, rmSync } from "node:fs";
import { createServer, type Server } from "node:http";
import { createServer as createHttpsServer } from "node:https";
import type { AddressInfo } from "node:net";
import { tmpdir } from "node:os";
import { join } from "node:path";
import { afterEach, describe, expect, it } from "vitest";
import { json } from "./harness/http.ts";
import {
  createMozeLocalLlm,
  DEFAULT_LOCAL_LLM_MODEL,
  externalConsentSatisfied,
  isExternalLocalLlmService,
} from "./moze-local-llm.ts";
import type { Message } from "./store.ts";

const dirs: string[] = [];
const servers: Server[] = [];

afterEach(async () => {
  await Promise.all(servers.splice(0).map((server) => new Promise((done) => server.close(done))));
  for (const dir of dirs.splice(0)) rmSync(dir, { recursive: true, force: true });
});

function tempDir() {
  const dir = mkdtempSync(join(tmpdir(), "moze-local-check-"));
  dirs.push(dir);
  return dir;
}

type SeenRequest = { method: string; url: string; body: string };

async function listen(server: Server): Promise<string> {
  servers.push(server);
  await new Promise<void>((done) => server.listen(0, "127.0.0.1", done));
  return `127.0.0.1:${(server.address() as AddressInfo).port}`;
}

async function fakeService(input: {
  models?: Array<string | null>;
  modelsStatus?: number;
  healthStatus?: number;
  chatStatus?: number;
  reply?: string;
}) {
  const seen: SeenRequest[] = [];
  const host = await listen(createServer(async (req, res) => {
    const chunks: Buffer[] = [];
    await new Promise<void>((done) => {
      req.on("data", (chunk: Buffer | string) => chunks.push(Buffer.isBuffer(chunk) ? chunk : Buffer.from(chunk)));
      req.on("end", () => done());
      req.on("error", () => done());
    });
    const raw = Buffer.concat(chunks).toString("utf8");
    seen.push({ method: req.method ?? "", url: req.url ?? "", body: raw });
    if (req.url === "/health" && req.method === "GET") {
      return json(res, input.healthStatus ?? 200, { status: "ok" });
    }
    if (req.url === "/v1/models" && req.method === "GET") {
      if (input.modelsStatus && input.modelsStatus !== 200) return json(res, input.modelsStatus, { error: "denied" });
      return json(res, 200, { data: (input.models ?? [DEFAULT_LOCAL_LLM_MODEL]).map((id) => (id === null ? null : { id })) });
    }
    if (req.url === "/v1/chat/completions" && req.method === "POST") {
      if (input.chatStatus && input.chatStatus !== 200) return json(res, input.chatStatus, { error: "failed" });
      return json(res, 200, {
        model: "fixture-model",
        choices: [{ message: { content: input.reply ?? "先别急，慢慢来。" } }],
      });
    }
    return json(res, 404, { error: "not found" });
  }));
  return { url: `http://${host}/v1`, seen };
}

function fakeStore(initial: Message[]) {
  const rows = initial.map((row) => ({ ...row }));
  const patches: Array<{ messageId: string; patch: Partial<Message> }> = [];
  const previews: Message[] = [];
  return {
    rows,
    patches,
    previews,
    activePath: () => rows,
    messagesFor: () => rows,
    previewMessage: (_threadId: string, message: Message) => { previews.push(message); },
    patchMessage: (_threadId: string, messageId: string, patch: Partial<Message>) => {
      const index = rows.findIndex((row) => row.id === messageId);
      if (index < 0) return null;
      rows[index] = { ...rows[index], ...patch };
      patches.push({ messageId, patch });
      return rows[index];
    },
  };
}

// Synthetic self-signed localhost certificate for the TLS classification test only.
const TEST_KEY = `-----BEGIN PRIVATE KEY-----
MIIEvQIBADANBgkqhkiG9w0BAQEFAASCBKcwggSjAgEAAoIBAQCPAYcmEF37W2mE
8fjnR/pBYOJMfuPUYK044xjcPCnuFbwsKcCNufh9ZuvPYFqRG9wzwN8yVK2m1hqv
7fRhqnKzTy9MBxfj3BFGOHlsVl9XDSQgnG95qf4jUABGac6BTysKej3B/G1guQ72
x64RTX2Ux9ih5rFj7/GLNJDTawbRyKQyW7+dCUFrbMlORQnJudzr8AJXkso8xFzO
DPU/w2f85p8ODCT+WJT78nxtDE0fDiexr9L2fvaF1HCiANTNfCdTS24SmqLqIbiJ
MNsori8D94yk6gPmNGqzv//+RL+huW9abheeFi8ePSqfXex5Ygan7dgHMdFIIeOj
f+OcIioPAgMBAAECggEACoQL2O2BlU1p7pZcinIgiCFq6Q64civ2kPHu9UL3Ul3T
mIVf3QwjDOJxZ+GnlBDlM5xBmjhGP+s+l/FHjZo0rqE3OSZl+1UTcBzdaobV1YqB
1zDc6A8E2rpNsUY8757pHojrdN67ErTvaylqNpuCjVsLJkMKIe8vzXmJrM8R97Sz
oN2+4mmsPI+k37VWnihr1ivzolq304iW3Kx/DdxFG8iIYnkfKIZjI8yN+MoikpFz
0ff1d6WOYNsmAtAqP+eehJ4khS6U+WfzWJPP01aUMzSaGb/LW0tVBjwIZUSJ/ZB2
HWHqoaS6MacRDeFMFC/rOGTuA8eadc9c8h/eHjYGAQKBgQC/4GHp9FWKYINLAip7
QzZYEzyd5j9SASqy3BkTeJApcUyhhGgF+yIhYY65VVUFi7nX5x1TsgEI9jtG3feT
gpBV25gEfVRBYmDFqMagTcaDU7G2voPTT3cxieiWy4O+D8CcruIyNrIJjNUijDT9
qbN2UeeHPKQfPL4aaYy+3gK9aQKBgQC+zB+VvE5N/+lqyIBh+SLGiT5CtI7vJXra
nyklDXurwkrlJ6YTBqhnKbRpZU8ndAIJ6j53+qRdaVrsVr8ge0SilMalPegtxRy+
fh9UUDIQexv97zkKxc9lG1YfseWXugsn8q8q6MkAAIK+40TKpxkByRkDfpxoaFxU
iVU2hfoktwKBgQCIQsOmDnMU4vc6NF6QzKlyIK8ifxmmldeJz04riqnuFFzUMyBg
ZvjU9eASc6v+VTz0O1eTUUz03VA5QnaIFeeEYX7yaUKFcGTC2dm8i58XMj95RJB/
ZuaBkqtPM1XqimtBmdxexoLmz1GoyCL1pSciNoYSfxkaadujDCP8g9M0SQKBgA/Q
a23FxdfBNl+bbsiwFanPBlIRFSfNO3mTZ52imHWMDRkhSCqbiqnCUynJM95ZRzH7
MGJRa/4yFU8xgXX3waCYJD7d+riQdel0GrSqUPv8uD077sZtztragTDvVdBVo0cU
XmB4GvDdGfkobTM+1lvHh0M640vkGoMHPwDd6fXRAoGAEUXlDsaAgaG7jUCXnzeL
HV17lK/aGogg5i0XNOeNXFwU3yj2ptgSTAdNAexoDwv42OdAJjX42fst2OmiwjEy
flS8/izrXkmYBLy7SNuA+ZHO28nt/AfJbQuQeEqIIK2oScOm6XYZaSi+bZmv2RNO
6SkrqZDmVTlW/j4E45Fuc3c=
-----END PRIVATE KEY-----`;
const TEST_CERT = `-----BEGIN CERTIFICATE-----
MIIC+zCCAeOgAwIBAgIUFIuQUtJgnb0quvZlbMgHzPuHrTYwDQYJKoZIhvcNAQEL
BQAwFDESMBAGA1UEAwwJMTI3LjAuMC4xMCAXDTI2MTIxNzEzNTQzMFoYDzIxMjYx
MTIzMTM1NDMwWjAUMRIwEAYDVQQDDAkxMjcuMC4wLjEwggEiMA0GCSqGSIb3DQEB
AQUAA4IBDwAwggEKAoIBAQCPAYcmEF37W2mE8fjnR/pBYOJMfuPUYK044xjcPCnu
FbwsKcCNufh9ZuvPYFqRG9wzwN8yVK2m1hqv7fRhqnKzTy9MBxfj3BFGOHlsVl9X
DSQgnG95qf4jUABGac6BTysKej3B/G1guQ72x64RTX2Ux9ih5rFj7/GLNJDTawbR
yKQyW7+dCUFrbMlORQnJudzr8AJXkso8xFzODPU/w2f85p8ODCT+WJT78nxtDE0f
Diexr9L2fvaF1HCiANTNfCdTS24SmqLqIbiJMNsori8D94yk6gPmNGqzv//+RL+h
uW9abheeFi8ePSqfXex5Ygan7dgHMdFIIeOjf+OcIioPAgMBAAGjQzBBMB0GA1Ud
DgQWBBQh9mkwx1r9lkx7M2ujxAjX5kPavDAPBgNVHRMBAf8EBTADAQH/MA8GA1Ud
EQQIMAaHBH8AAAEwDQYJKoZIhvcNAQELBQADggEBAHqVsuZRlH7nIlZlo+0YHIBF
dEsBpg7WaDuiEdSvn7v82U74JyW1LJSqFUtPhd0dfd8JynuKoDdsoKlqqkki7fcW
MdosUTyRM7uM2Y8RzzU/xdlOOZ3xM/SparcPyThhgf7ErW+HTAGHYQwvTiH6gAWG
0xO/HJPugYyD3t0MGhhOhXG1ARsdUutalL5STTnN4AshhiUvT5tTmKBAsPpLTrQp
UTUzZVwIQnt43bTmqU4q1x65usJbzrNIbci8kc3An2yWptZz9dfvicpjzi3endgf
XExRB6TivbuUNLdYkUoOOcZPPhQQjh5i4LEhfFDLIt3mV6RMRbo93WQT61Miiag=
-----END CERTIFICATE-----`;

describe("local model credential handling", () => {
  it("never echoes credentials from endpoint validation errors", () => {
    const llm = createMozeLocalLlm(tempDir());
    let message = "";
    try {
      llm.saveConfig({
        endpoint: "https://user:sk-synthetic-SECRET@example.test/v1",
        allowRemoteEndpoint: true,
      });
    } catch (error) {
      message = error instanceof Error ? error.message : String(error);
    }
    expect(message).toMatch(/credentials|query/i);
    expect(message).not.toContain("sk-synthetic-SECRET");
    expect(message).not.toContain("user:");
  });
});

describe("local model self-check classification", () => {
  it("distinguishes unconfigured BYO from an unreachable service without sending content", async () => {
    const llm = createMozeLocalLlm(tempDir(), { byoOnly: true });
    expect(await llm.health()).toMatchObject({
      reachable: false,
      status: "needs_configuration",
      reason: "unconfigured",
    });

    // Reserve and release a loopback port so the next connection is refused.
    const closed = createServer();
    const host = await listen(closed);
    await new Promise<void>((done) => closed.close(() => done()));
    const daily = createMozeLocalLlm(tempDir());
    daily.saveConfig({ endpoint: `http://${host}/v1` });
    const unreachable = await daily.health();
    expect(unreachable).toMatchObject({ reachable: false, status: "offline", reason: "connect_failed" });
  });

  it("classifies a self-signed certificate as tls_untrusted", async () => {
    const server = createHttpsServer({ key: TEST_KEY, cert: TEST_CERT }, (req, res) => {
      if (req.url === "/health") return json(res, 200, { status: "ok" });
      if (req.url === "/v1/models") return json(res, 200, { data: [{ id: DEFAULT_LOCAL_LLM_MODEL }] });
      return json(res, 404, {});
    });
    servers.push(server);
    await new Promise<void>((done) => server.listen(0, "127.0.0.1", done));
    const port = (server.address() as AddressInfo).port;
    const llm = createMozeLocalLlm(tempDir());
    llm.saveConfig({ endpoint: `https://127.0.0.1:${port}/v1` });
    const result = await llm.health();
    expect(result).toMatchObject({ reachable: false, reason: "tls_untrusted" });
    expect(result.models).toEqual([]);
  });

  it("distinguishes auth_failed, model_missing and ok while only reading status and the catalog", async () => {
    const denied = await fakeService({ modelsStatus: 401 });
    const deniedLlm = createMozeLocalLlm(tempDir());
    deniedLlm.saveConfig({ endpoint: denied.url });
    expect(await deniedLlm.health()).toMatchObject({
      reachable: false,
      status: "http_401",
      reason: "auth_failed",
    });
    expect(denied.seen.map((request) => `${request.method} ${request.url}`)).toEqual([
      "GET /health",
      "GET /v1/models",
    ]);
    expect(denied.seen.every((request) => request.body === "")).toBe(true);

    const missing = await fakeService({ models: ["some-other-model"] });
    const missingLlm = createMozeLocalLlm(tempDir());
    missingLlm.saveConfig({ endpoint: missing.url });
    const missingHealth = await missingLlm.health();
    expect(missingHealth).toMatchObject({ reachable: false, reason: "model_missing", models: ["some-other-model"] });
    expect(missing.seen.some((request) => request.url === "/v1/chat/completions")).toBe(false);

    const ok = await fakeService({ models: [DEFAULT_LOCAL_LLM_MODEL] });
    const okLlm = createMozeLocalLlm(tempDir());
    okLlm.saveConfig({ endpoint: ok.url });
    expect(await okLlm.health()).toMatchObject({
      reachable: true,
      reason: "ok",
      models: [DEFAULT_LOCAL_LLM_MODEL],
    });
    expect(ok.seen.map((request) => `${request.method} ${request.url}`)).toEqual([
      "GET /health",
      "GET /v1/models",
    ]);
    expect(ok.seen.map((request) => request.body)).toEqual(["", ""]);
  });
});

describe("external humanizer consent and data recipient", () => {
  const original: Message = {
    id: "m1",
    role: "bot",
    kind: "text",
    text: "当然可以！以下是完整建议，希望能帮到您，请随时反馈。",
    at: 1,
  };

  it("keeps the built-in local engine exempt and requires explicit consent for external services", async () => {
    const local = createMozeLocalLlm(tempDir());
    expect(local.externalStatus()).toEqual({
      externalService: false,
      externalConsentValid: true,
      externalConsentRequired: false,
    });
    expect(isExternalLocalLlmService({ endpoint: "http://127.0.0.1:8891/v1" }, false)).toBe(false);
    expect(isExternalLocalLlmService({ endpoint: "http://127.0.0.1:8891/v1" }, true)).toBe(true);

    const service = await fakeService({});
    const llm = createMozeLocalLlm(tempDir());
    llm.saveConfig({ endpoint: service.url });
    expect(llm.externalStatus()).toMatchObject({
      externalService: true,
      externalConsentValid: false,
      externalConsentRequired: true,
    });
    expect(externalConsentSatisfied(llm.getConfig(), false)).toBe(false);

    const store = fakeStore([
      { id: "u1", role: "user", kind: "text", text: "今天有点累", at: 0 },
      original,
    ]);
    await expect(llm.streamHumanizeMessage({ store, threadId: "t", messageId: "m1", mode: "manual" }))
      .rejects.toMatchObject({ status: 409 });
    expect(store.rows).toEqual([
      { id: "u1", role: "user", kind: "text", text: "今天有点累", at: 0 },
      original,
    ]);
    expect(store.patches).toHaveLength(0);
    expect(store.previews.at(-1)).toEqual(original);
    expect(await llm.autoHumanizeMessage({
      store,
      threadId: "t",
      messageId: "m1",
      text: original.text!,
      sourceInstanceId: "openai",
    })).toBe(false);
    expect(store.rows[1]).toEqual(original);
    expect(service.seen.some((request) => request.url === "/v1/chat/completions")).toBe(false);
  });

  it("rejects mismatched consent and invalidates it on address or context expansion", async () => {
    const first = await fakeService({});
    const second = await fakeService({});
    const dir = tempDir();
    const llm = createMozeLocalLlm(dir);
    llm.saveConfig({ endpoint: first.url });

    expect(() => llm.saveConfig({
      externalConsent: { endpoint: second.url, contextTurns: 6, autoHumanize: true },
    })).toThrow(/does not match/);
    expect(() => llm.saveConfig({
      externalConsent: { endpoint: first.url, contextTurns: 4, autoHumanize: true },
    })).toThrow(/does not match/);
    expect(llm.getConfig().externalConsent).toBeUndefined();

    const granted = llm.saveConfig({
      externalConsent: { endpoint: first.url, contextTurns: 6, autoHumanize: true },
    });
    expect(granted.externalConsent).toMatchObject({
      endpoint: first.url,
      contextTurns: 6,
      autoHumanize: true,
    });
    expect(llm.externalStatus().externalConsentValid).toBe(true);

    // Persisted consent survives reload and keeps allowing the same scope.
    const reloaded = createMozeLocalLlm(dir);
    expect(reloaded.externalStatus().externalConsentValid).toBe(true);

    // Changing the address clears consent; the old grant cannot be carried over.
    const moved = llm.saveConfig({ endpoint: second.url });
    expect(moved.externalConsent).toBeUndefined();
    expect(llm.externalStatus().externalConsentValid).toBe(false);

    // Re-grant for the new address, then expand the context scope: consent invalidates.
    llm.saveConfig({ externalConsent: { endpoint: second.url, contextTurns: 6, autoHumanize: true } });
    const expanded = llm.saveConfig({ humanizerContextTurns: 10 });
    expect(expanded.externalConsent).toBeUndefined();
    expect(llm.externalStatus().externalConsentRequired).toBe(true);
    llm.saveConfig({ externalConsent: { endpoint: second.url, contextTurns: 10, autoHumanize: true } });
    // Shrinking within the confirmed scope keeps the confirmation.
    expect(llm.saveConfig({ humanizerContextTurns: 4 }).externalConsent?.contextTurns).toBe(10);
    expect(llm.externalStatus().externalConsentValid).toBe(true);

    // Widening the data scope to automatic rewriting needs fresh confirmation too.
    llm.saveConfig({ autoHumanize: true });
    expect(llm.externalStatus().externalConsentValid).toBe(true);
  });

  it("invalidates consent when automatic rewriting is newly enabled after a manual-only confirmation", async () => {
    const service = await fakeService({});
    const llm = createMozeLocalLlm(tempDir());
    llm.saveConfig({ endpoint: service.url, autoHumanize: false });
    llm.saveConfig({ externalConsent: { endpoint: service.url, contextTurns: 6, autoHumanize: false } });
    expect(llm.externalStatus().externalConsentValid).toBe(true);
    const enabled = llm.saveConfig({ autoHumanize: true });
    expect(enabled.externalConsent).toBeUndefined();
    expect(llm.externalStatus().externalConsentRequired).toBe(true);
  });

  it("sends reply plus recent turns only after confirmation and keeps the original on failure", async () => {
    const service = await fakeService({ reply: "先别急，慢慢来。", chatStatus: 500 });
    const llm = createMozeLocalLlm(tempDir());
    llm.saveConfig({
      endpoint: service.url,
      humanizerContextTurns: 4,
      externalConsent: { endpoint: service.url, contextTurns: 4, autoHumanize: true },
    });
    expect(llm.externalStatus().externalConsentValid).toBe(true);
    const store = fakeStore([
      { id: "u1", role: "user", kind: "text", text: "部署老失败怎么办", at: 0 },
      { id: "u2", role: "user", kind: "text", text: "今天又报错了", at: 2 },
      original,
    ]);
    await expect(llm.streamHumanizeMessage({ store, threadId: "t", messageId: "m1", mode: "manual" }))
      .rejects.toMatchObject({ status: 500 });
    expect(store.patches).toHaveLength(0);
    expect(store.rows[2]).toEqual(original);
    expect(store.previews.at(-1)).toEqual(original);
    expect(await llm.autoHumanizeMessage({
      store,
      threadId: "t",
      messageId: "m1",
      text: original.text!,
      sourceInstanceId: "openai",
    })).toBe(false);
    expect(store.patches).toHaveLength(0);
    expect(store.rows[2]).toEqual(original);
    expect(llm.externalStatus().externalConsentValid).toBe(true);
    const chatRequest = service.seen.find((request) => request.url === "/v1/chat/completions");
    expect(chatRequest).toBeDefined();
    const body = JSON.parse(chatRequest!.body);
    const userMessage = body.messages.find((message: { role: string }) => message.role === "user").content as string;
    expect(userMessage).toContain("最近对话上下文");
    expect(userMessage).toContain("今天又报错了");
    expect(userMessage).toContain("以下是完整建议");
  });

  it("rewrites after confirmation and keeps the exact original for later revert", async () => {
    const service = await fakeService({ reply: "先别急，慢慢来。" });
    const llm = createMozeLocalLlm(tempDir());
    llm.saveConfig({
      endpoint: service.url,
      externalConsent: { endpoint: service.url, contextTurns: 6, autoHumanize: true },
    });
    const store = fakeStore([original]);
    expect(await llm.autoHumanizeMessage({
      store,
      threadId: "t",
      messageId: "m1",
      text: original.text!,
      sourceInstanceId: "openai",
    })).toBe(true);
    expect(store.patches).toHaveLength(1);
    expect(store.rows[0]!.text).toBe("先别急，慢慢来。");
    expect(store.rows[0]!.humanized?.originalText).toBe(original.text);
    expect(service.seen.filter((request) => request.url === "/v1/chat/completions")).toHaveLength(1);
  });

  it("does not auto-humanize in a mode that disables it even with consent", async () => {
    const service = await fakeService({});
    const llm = createMozeLocalLlm(tempDir());
    llm.saveConfig({
      mode: "chat",
      endpoint: service.url,
      externalConsent: { endpoint: service.url, contextTurns: 6, autoHumanize: true },
    });
    const store = fakeStore([original]);
    expect(await llm.autoHumanizeMessage({
      store,
      threadId: "t",
      messageId: "m1",
      text: original.text!,
      sourceInstanceId: "openai",
    })).toBe(false);
    expect(service.seen.some((request) => request.url === "/v1/chat/completions")).toBe(false);
    expect(store.rows).toEqual([original]);
  });
});
