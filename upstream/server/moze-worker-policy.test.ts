import { mkdtempSync, rmSync } from "node:fs";
import { tmpdir } from "node:os";
import { join } from "node:path";
import { afterEach, describe, expect, it, vi } from "vitest";
import {
  createMozeLocalLlm, LOCAL_LLM_INSTANCE_ID, pickLocalLlmWorker,
  type LocalLlmConfig, type WorkerCandidateInstance,
} from "./moze-local-llm.ts";
import { assertLocalDispatch, executionForReply, planLocalTurn } from "./moze-worker-policy.ts";

const dirs: string[] = [];
afterEach(() => {
  for (const d of dirs.splice(0)) rmSync(d, { recursive: true, force: true });
});

const a = { instanceId: "codex", model: "model-a" };
const b = { instanceId: "opencodeGo", model: "model-b" };
const pinned = { delegateTasks: true, workerInstanceId: a.instanceId, workerModel: a.model, workerConsent: a };
const auto = { delegateTasks: true, workerInstanceId: "", workerModel: "", workerConsent: b };
const code = "用HTML给我画一个圣诞树";

function fixture() {
  const dir = mkdtempSync(join(tmpdir(), "moze-policy-"));
  dirs.push(dir);
  const llm = createMozeLocalLlm(dir);
  const candidates: WorkerCandidateInstance[] = [a, b].map(({ instanceId, model }) => ({
    instanceId, driverKind: instanceId, models: { default: model, options: [{ id: model }] },
    snapshot: { state: "available", authenticated: true },
  }));
  const local = vi.fn(), external = vi.fn();
  const choose = vi.fn((config: LocalLlmConfig) =>
    pickLocalLlmWorker(candidates, {}, [], config));
  function run(text: string, history = "", beforeDispatch?: () => void) {
    const resolve = () => {
      const config = llm.getConfig();
      return planLocalTurn(config, text, history, () => choose(config));
    };
    const { execution } = resolve();
    beforeDispatch?.();
    const endpoint = llm.getConfig().endpoint;
    assertLocalDispatch(execution, resolve().execution, execution, endpoint, endpoint);
    (execution.instanceId === LOCAL_LLM_INSTANCE_ID ? local : external)(execution.instanceId, execution.model);
    return executionForReply(execution, execution.instanceId);
  }
  return { dir, llm, candidates, local, external, choose, run };
}

describe("local chat dispatch boundary", () => {
  it("keeps conversation, coding and follow-ups local without even consulting external engines", () => {
    const f = fixture();
    expect(f.run("晚安")).toMatchObject({ mode: "local", instanceId: LOCAL_LLM_INSTANCE_ID });
    f.run(code);
    f.run("那你画啊", code);
    expect(f.local).toHaveBeenCalledTimes(3);
    expect(f.choose).not.toHaveBeenCalled();
    expect(f.external).not.toHaveBeenCalled();
  });
  it.each(["signed-out", "unknown", "unavailable", "policy", "model removed"])("never substitutes a pinned worker: %s", fault => {
    const f = fixture();
    f.llm.saveConfig(pinned);
    const target = f.candidates[0];
    if (fault === "signed-out") target.snapshot!.authenticated = false;
    if (fault === "unknown") target.snapshot = undefined;
    if (fault === "unavailable") target.snapshot!.state = "unavailable";
    if (fault === "policy") target.policyRefused = true;
    if (fault === "model removed") target.models = { default: "replacement", options: [] };
    expect(() => f.run(code)).toThrow(/不可用/);
    expect(f.external).not.toHaveBeenCalled();
    expect(f.local).not.toHaveBeenCalled();
  });
  it("pins the approved model, including follow-ups, but leaves ordinary chat on-device", () => {
    const f = fixture();
    f.llm.saveConfig(pinned);
    expect(f.run("晚安")?.mode).toBe("local");
    expect(f.run("那你画啊", code)).toEqual({ ...a, mode: "pinned" });
    expect(f.external.mock.calls).toEqual([[a.instanceId, a.model]]);
  });
  it("records the actual automatic choice and pauses if it changes", () => {
    const f = fixture();
    f.llm.saveConfig(auto);
    expect(f.run(code)).toEqual({ ...b, mode: "auto" });
    f.candidates[1].snapshot!.authenticated = false;
    expect(() => f.run(code)).toThrow(/确认/);
    expect(f.external.mock.calls).toEqual([[b.instanceId, b.model]]);
  });
  it("prefers the previously consented auto worker while it is ready and pauses after fallback", () => {
    const f = fixture();
    f.llm.saveConfig({ delegateTasks: true, workerInstanceId: "", workerModel: "", workerConsent: a });
    expect(f.run(code)).toEqual({ ...a, mode: "auto" });
    // Consented worker goes offline; auto falls back to higher-priority b under the stale consent, which must pause.
    f.candidates[0].snapshot!.authenticated = false;
    expect(() => f.run(code)).toThrow(/确认/);
    expect(f.external.mock.calls).toEqual([[a.instanceId, a.model]]);
  });
  it("cannot delegate based on a legacy toggle or reuse permission after revocation", () => {
    const f = fixture();
    f.llm.saveConfig({ delegateTasks: true });
    expect(() => f.run(code)).toThrow(/确认/);
    f.llm.saveConfig(pinned);
    expect(createMozeLocalLlm(f.dir).getConfig().workerConsent).toEqual(a);
    f.llm.saveConfig({ delegateTasks: false });
    f.llm.saveConfig({ delegateTasks: true });
    expect(() => f.run(code)).toThrow(/确认/);
    expect(f.external).not.toHaveBeenCalled();
  });
  it("honors a local-only change during setup", () => {
    const f = fixture();
    f.llm.saveConfig(pinned);
    expect(() => f.run(code, "", () => f.llm.saveConfig({ delegateTasks: false }))).toThrow(/变化/);
    expect(f.external).not.toHaveBeenCalled();
  });
  it("requires explicit consent for a remote endpoint and refuses mismatched runtime config", () => {
    const f = fixture();
    expect(() => f.llm.saveConfig({ endpoint: "https://example.invalid/v1" })).toThrow(/allowRemoteEndpoint/);
    expect(f.llm.getConfig().endpoint).toBe("http://127.0.0.1:8891/v1");
    f.llm.saveConfig({ endpoint: "https://example.invalid/v1", allowRemoteEndpoint: true });
    expect(f.llm.getConfig()).toMatchObject({ endpoint: "https://example.invalid/v1", allowRemoteEndpoint: true });
    expect(f.run("晚安")).toMatchObject({ mode: "local", instanceId: LOCAL_LLM_INSTANCE_ID });
    // Defense in depth if an unconsented remote endpoint is supplied directly to the turn planner.
    const direct = fixture();
    const remoteCfg = { ...direct.llm.getConfig(), endpoint: "https://example.invalid/v1", allowRemoteEndpoint: false };
    expect(() => planLocalTurn(remoteCfg, "晚安", "", () => null)).toThrow(/本机地址/);
    const local = { instanceId: LOCAL_LLM_INSTANCE_ID, model: "on-device", mode: "local" as const };
    expect(() => assertLocalDispatch(local, local, local, "https://other.invalid", "http://localhost")).toThrow(/变化/);
    expect(direct.local).not.toHaveBeenCalled();
  });
  it("does not report the intended model when a different provider emitted the reply", () => {
    const route = { ...a, mode: "pinned" as const };
    expect(executionForReply(route, b.instanceId)).toEqual({ instanceId: b.instanceId, mode: "other" });
    expect(() => assertLocalDispatch(route, route, b, "", "")).toThrow(/变化/);
  });
  it("avoids a stale model from the app or bot default", () => {
    const f = fixture();
    const stale = { instanceId: a.instanceId, model: "removed" };
    const autoWithoutConsent = { delegateTasks: true, workerInstanceId: "", workerModel: "" };
    expect(pickLocalLlmWorker(f.candidates, { defaultModelSelection: stale }, [], autoWithoutConsent)).toMatchObject(a);
    expect(pickLocalLlmWorker(f.candidates, {}, [{ modelSelection: stale }], autoWithoutConsent)).toMatchObject(a);
  });
});
