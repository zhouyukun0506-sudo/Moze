import { existsSync, mkdirSync, readFileSync, unlinkSync, writeFileSync } from "node:fs";
import { mkdtempSync } from "node:fs";
import { tmpdir } from "node:os";
import { join } from "node:path";
import { afterEach, describe, expect, it } from "vitest";
import { removeTempDir } from "../../testing/cleanup.ts";
import { ENGINE_VERSIONS, LATEST } from "../../engine-versions.ts";
import { KimiAgentDriver, kimiAcpSupport } from "./kimi.ts";

const scratchDirs: string[] = [];
afterEach(async () => {
  for (const dir of scratchDirs.splice(0)) await removeTempDir(dir);
});

describe("Kimi Code provider catalog metadata", () => {
  it("is presented as Kimi Code and installed at the current release rather than an old pin", () => {
    expect(kimiAcpSupport.displayName).toBe("Kimi Code");
    expect(ENGINE_VERSIONS.kimiAgent?.target).toBe(LATEST);
  });

  it("attaches context windows and per-model thinking variants from config.toml to manifest and extra models", async () => {
    const home = mkdtempSync(join(tmpdir(), "kimi-catalog-"));
    scratchDirs.push(home);
    const dataRoot = join(home, ".kimi-code");
    mkdirSync(dataRoot, { recursive: true });
    writeFileSync(join(dataRoot, "config.toml"), [
      '[models."kimi-code/k3"]',
      'max_context_size = 262144',
      'support_efforts = [ "low", "high", "max" ]',
      'display_name = "K3"',
      '',
      '[models."kimi-code/custom-1m"]',
      'max_context_size = 1048576',
      'display_name = "Custom 1M"',
      'capabilities = [ "thinking", "tool_use" ]',
      '',
      '[models."kimi-code/no-think"]',
      'max_context_size = 131072',
      'capabilities = [ "tool_use" ]',
      '',
      '[models."Other Provider/with space"]',
      'max_context_size = 100000',
    ].join("\n"));
    const catalog = await kimiAcpSupport.resolveModels!({ HOME: home, KIMI_CODE_HOME: dataRoot }, KimiAgentDriver.decodeConfig({}), "kimi-test");
    const byId = new Map(catalog.options.map((o) => [o.id, o]));
    expect(byId.get("kimi-code/k3")).toMatchObject({ contextWindow: 262144, variants: [{ id: "low", label: "Low" }, { id: "high", label: "High" }, { id: "max", label: "Max" }] });
    expect(byId.get("kimi-code/custom-1m")).toMatchObject({ contextWindow: 1048576, label: "Custom 1M", variants: [{ id: "low" }, { id: "high" }, { id: "max" }] });
    expect(byId.get("kimi-code/no-think")?.contextWindow).toBe(131072);
    expect(byId.get("kimi-code/no-think")?.variants).toBeUndefined();
    expect(byId.has("Other Provider/with space")).toBe(false);
  });
});

describe("Kimi mainland region default and VPN-off proxy resilience", () => {
  it("pins mainland-cn marker over timezone guess cache and drops dead loopback proxies", () => {
    const home = mkdtempSync(join(tmpdir(), "kimi-region-"));
    scratchDirs.push(home);
    const dataRoot = join(home, ".kimi-code");
    mkdirSync(dataRoot, { recursive: true });
    writeFileSync(join(dataRoot, "region.json"), JSON.stringify({ version: 1, authState: "logged-out", region: "global", source: "local-signals" }));
    const env: Record<string, string | undefined> = {
      HOME: home, KIMI_CODE_HOME: dataRoot, TZ: "Asia/Tokyo", LANG: "C.UTF-8",
      HTTP_PROXY: "http://127.0.0.1:7890", HTTPS_PROXY: "http://127.0.0.1:7890", ALL_PROXY: "http://127.0.0.1:7890",
      NO_PROXY_KEEP: "x",
    };
    kimiAcpSupport.transformEnv!(env, KimiAgentDriver.decodeConfig({}), "kimi-test", {});
    expect(readFileSync(join(dataRoot, "region"), "utf8").trim()).toBe("mainland-cn");
    expect(existsSync(join(dataRoot, "region.json"))).toBe(false);
    expect(env.HTTP_PROXY).toBeUndefined();
    expect(env.HTTPS_PROXY).toBeUndefined();
    expect(env.ALL_PROXY).toBeUndefined();
    expect(kimiAcpSupport.deviceSignIn?.loginArgs).toEqual(["login", "--region", "mainland-cn"]);
  });

  it("keeps non-loopback corporate proxy and respects an explicit global marker", () => {
    const home = mkdtempSync(join(tmpdir(), "kimi-region-global-"));
    scratchDirs.push(home);
    const dataRoot = join(home, ".kimi-code");
    mkdirSync(dataRoot, { recursive: true });
    writeFileSync(join(dataRoot, "region"), "global\n");
    const globalEnv: Record<string, string | undefined> = { HOME: home, HTTP_PROXY: "http://127.0.0.1:7890" };
    kimiAcpSupport.transformEnv!(globalEnv, KimiAgentDriver.decodeConfig({}), "kimi-test", {});
    expect(readFileSync(join(dataRoot, "region"), "utf8").trim()).toBe("global");
    expect(globalEnv.HTTP_PROXY).toBe("http://127.0.0.1:7890");

    try { unlinkSync(join(dataRoot, "region")); } catch { /* absent */ }
    writeFileSync(join(dataRoot, "region"), "mainland-cn\n");
    const corpEnv: Record<string, string | undefined> = { HOME: home, HTTP_PROXY: "http://proxy.corp.example.com:8080", HTTPS_PROXY: "http://127.0.0.1:7890" };
    kimiAcpSupport.transformEnv!(corpEnv, KimiAgentDriver.decodeConfig({}), "kimi-test", {});
    expect(corpEnv.HTTP_PROXY).toBe("http://proxy.corp.example.com:8080");
    expect(corpEnv.HTTPS_PROXY).toBeUndefined();
  });
});

