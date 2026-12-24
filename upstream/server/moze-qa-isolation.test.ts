import { readFileSync } from "node:fs";
import { join } from "node:path";
import { afterEach, describe, expect, it, vi } from "vitest";
import { qaIsolated, sealedFixture } from "./env-path.ts";
import { backgroundAiChecks } from "./tested-ai.ts";
import { mergeLocalInject, probeLocalInjects } from "./drivers/local-inject.ts";
import { findOllama, probeOllama } from "./drivers/ollama.ts";
import { containerRuntimeStatus } from "./container-computer.ts";

describe("600 QA isolation and neutral copy", () => {
  afterEach(() => {
    vi.unstubAllEnvs();
  });

  it("blocks host probes when OMB_QA_ISOLATED=1", async () => {
    vi.stubEnv("OMB_QA_ISOLATED", "1");
    expect(qaIsolated()).toBe(true);
    expect(sealedFixture()).toBe(true);
    expect(backgroundAiChecks()).toBe(false);

    const fetchSpy = vi.fn(async () => {
      throw new Error("should not probe host loopback in QA isolation");
    });
    expect(await probeLocalInjects(process.env, fetchSpy as unknown as typeof fetch)).toEqual([]);
    expect(fetchSpy).not.toHaveBeenCalled();

    const catalog = { default: "m", options: [{ id: "m", label: "M" }] };
    expect(await mergeLocalInject(catalog, process.env, fetchSpy as unknown as typeof fetch)).toEqual(catalog);
    expect(fetchSpy).not.toHaveBeenCalled();

    expect(await probeOllama("http://127.0.0.1:11434")).toEqual({
      state: "not-running",
      url: "http://127.0.0.1:11434",
      models: [],
    });
    expect(await findOllama()).toEqual({
      state: "not-running",
      url: "http://127.0.0.1:11434",
      models: [],
    });
    expect(await containerRuntimeStatus()).toEqual({
      runtime: null,
      available: [],
      daemonUp: false,
    });
  });

  it("uses neutral VPS labels without location tags", () => {
    const toolsSrc = readFileSync(join(import.meta.dirname, "drivers/agents-moze-vps-tools.ts"), "utf8");
    const sitesSrc = readFileSync(join(import.meta.dirname, "moze-vps-sites.ts"), "utf8");
    expect(toolsSrc).not.toMatch(/Tokyo\s*(?:1G|VPS)/i);
    expect(sitesSrc).not.toMatch(/Tokyo\s*(?:1G|VPS)/i);
    expect(sitesSrc).toContain('config?.label ?? "VPS"');
  });
});
