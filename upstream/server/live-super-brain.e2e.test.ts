import { spawn, type ChildProcess } from "node:child_process";
import { closeSync, existsSync, unlinkSync, openSync, readFileSync, writeFileSync } from "node:fs";
import { join } from "node:path";
import { fileURLToPath } from "node:url";
import { expect, it } from "vitest";
import { launchVerificationServer, runControlOmb, verificationServerEnvironment } from "../scripts/control-omb.ts";
import { waitForExit } from "./testing/cleanup.ts";

it("reviews two consecutive OpenCode turns during execution without replaying the prompt", async () => {
  const fixture = await launchVerificationServer();
  const { dataDir, url, logPath } = fixture.info;
  let restarted: ChildProcess | undefined;
  const api = async (method: string, path: string, body?: unknown) => {
    const response = await fetch(`${url}${path}`, {
      method, headers: { "content-type": "application/json", origin: url },
      ...(body === undefined ? {} : { body: JSON.stringify(body) }), signal: AbortSignal.timeout(30_000),
    });
    const result = await response.json() as any;
    expect(response.ok, `${method} ${path}: ${JSON.stringify(result)}`).toBe(true);
    return result;
  };
  const control = async (...args: string[]) => {
    const result = await runControlOmb([...args, "--url", url]) as any;
    return result;
  };
  const restart = async () => {
    await waitForExit(restarted ?? fixture.child, { signal: "SIGTERM" });
    const log = openSync(logPath, "a", 0o600);
    restarted = spawn(process.execPath, ["--experimental-strip-types", fileURLToPath(new URL("./index.ts", import.meta.url))], {
      cwd: fileURLToPath(new URL("..", import.meta.url)),
      env: verificationServerEnvironment({}, dataDir, Number(new URL(url).port)), stdio: ["ignore", log, log],
    });
    closeSync(log);
    await expect.poll(async () => {
      try { return (await fetch(`${url}/api/health`, { signal: AbortSignal.timeout(1_000) })).ok; } catch { return false; }
    }, { timeout: 25_000 }).toBe(true);
  };
  try {
    await waitForExit(fixture.child, { signal: "SIGTERM" });
    const configPath = join(dataDir, "config.json");
    const config = JSON.parse(readFileSync(configPath, "utf8"));
    const gate = join(dataDir, "finish.gate");
    const rpc = join(dataDir, "methods.jsonl");
    config.superBrain = { enabled: true, triggerMode: "always" };
    config.instances.opencodeGo = {
      driver: "opencodeGo", displayName: "OpenCode fixture",
      config: { cli: fileURLToPath(new URL("./testing/fake-acp-cli.ts", import.meta.url)) },
      environment: { FAKE_ACP_MODELS: "opencode/big-pickle", FAKE_ACP_MODE: "opencode-steer",
        FAKE_ACP_GATE_FILE: gate, FAKE_ACP_STEER_STEPS: "1", FAKE_ACP_RPC_APPEND_FILE: rpc },
    };
    writeFileSync(configPath, JSON.stringify(config));
    await restart();
    await api("POST", "/api/instances/opencodeGo/refresh-models", {});
    const bot = (await control("new-bot", "--name", "Review fixture")).bot;
    const tid = bot.activeTaskId ?? bot.threadId;
    await api("PATCH", `/api/bots/${bot.id}/tasks/${tid}`, {
      modelSelection: { instanceId: "opencodeGo", model: "opencode/big-pickle" },
    });
    const reviews = async () => (await api("GET", `/api/threads/${tid}/messages?limit=80`)).messages
      .map((m: any) => m.tool?.superBrain).filter(Boolean);
    for (const n of [1, 2]) {
      if (existsSync(gate)) unlinkSync(gate);
      expect((await control("send", "--bot", bot.id, "--task", tid, "--text", "Inspect fixture " + n)).success).toBe(true);
      await expect.poll(async () => (await reviews()).map((r: any) => r.delivery ?? "opening"), { timeout: 12_000 })
        .toEqual(Array(n).fill(["opening", "steered"]).flat());
      writeFileSync(gate, "finish");
      expect((await control("wait", "--bot", bot.id, "--task", tid, "--timeout", "25")).status).toBe("settled");
      const messages = (await api("GET", `/api/threads/${tid}/messages?limit=80`)).messages;
      expect(messages.some((m: any) => m.text?.includes("steered: [Super Brain advisory"))).toBe(true);
    }
    const methods = readFileSync(rpc, "utf8").trim().split("\n").map(s => JSON.parse(s).method)
      .filter(m => m === "session/prompt" || m === "_session/steering");
    expect(methods).toEqual(["session/prompt", "_session/steering", "session/prompt", "_session/steering"]);
  } finally {
    await waitForExit(restarted, { signal: "SIGTERM" });
    await fixture.close();
  }
}, 120_000);
