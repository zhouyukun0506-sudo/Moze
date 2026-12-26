import { afterEach, describe, expect, it, vi } from "vitest";
import { androidTerminalOnlyCli, optionalAndroidCliCommand } from "./android-cli-policy.ts";
import { augmentedPath, findCliCandidates, resetPathCacheForTests, resolveCliSpawn } from "./env-path.ts";
import { installNpmEngine, serverInstallFor } from "./engine-install.ts";
import { installStandaloneEngine } from "./engine-standalone.ts";

afterEach(() => {
  vi.unstubAllEnvs();
  resetPathCacheForTests();
});
function communityAndroid() {
  vi.stubEnv("MOZE_RUNTIME_PROFILE", "community-byo");
  vi.stubEnv("OMB_ANDROID_APP", "1");
  vi.stubEnv("PATH", "/system/bin:/data/user/0/app.moze.android/files/home/.moze-npm/commands");
}
describe("optional Community Android CLI", () => {
  it("limits the policy to the public phone backend", () => {
    expect(androidTerminalOnlyCli({ MOZE_RUNTIME_PROFILE: "community-byo" })).toBe(false);
    expect(androidTerminalOnlyCli({ MOZE_RUNTIME_PROFILE: "daily", OMB_ANDROID_APP: "1" })).toBe(false);
    communityAndroid();
    expect(androidTerminalOnlyCli()).toBe(true);
  });
  it("keeps terminal packages out of backend discovery and refuses installer aliases", () => {
    communityAndroid();
    expect(augmentedPath()).toBe("/system/bin");
    expect(findCliCandidates("/private/tools/codex")).toEqual([]);
    expect(optionalAndroidCliCommand("libdsh_cli.so")).toBe(true);
    expect(() => resolveCliSpawn("dsh --profile acp", [])).toThrow(/terminal-only/);
    expect(() => resolveCliSpawn("npx @openai/codex", [])).toThrow(/terminal-only/);
    expect(() => resolveCliSpawn("node", ["/data/home/.moze-npm/bin/opencode"])).toThrow(/terminal-only/);
    expect(resolveCliSpawn("node", ["/internal/harnesses/android-mcp/server.mjs"]).command).toBe("node");
  });
  it("refuses backend downloading/installing npm and native archives without touching the inputs", async () => {
    communityAndroid();
    expect(serverInstallFor({ npmPackage: "test-engine" }, true)).toBeNull();
    await expect(installNpmEngine("test-engine")).rejects.toThrow(/terminal-only/);
    await expect(installStandaloneEngine(undefined as never)).rejects.toThrow(/terminal-only/);
  });
});
