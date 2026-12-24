import { spawn } from "node:child_process";
import { closeSync, copyFileSync, existsSync, openSync, readFileSync, writeFileSync } from "node:fs";
import { join } from "node:path";
import { fileURLToPath } from "node:url";
import { expect, it } from "vitest";
import { launchVerificationServer, verificationServerEnvironment } from "../scripts/control-omb.ts";
import { PERSON_STOPPED_TURN_NAME } from "../shared/client-cancel.ts";
import { waitForExit } from "./testing/cleanup.ts";
import { openSse } from "./testing/sse.ts";

/**
 * Real server + real ACP child process for OpenCode's cancel signature
 * ({ ok: true, stopReason: "cancelled" } on turn.completed).
 * Complements person-stop.e2e.test.ts, which sets FAKE_ACP_CANCEL_STOP_REASON="end_turn".
 * Proves:
 *  - silent stalled turn stopped by the person -> digest.turnSucceeded === false, stopped: row, answer-status "stopped"
 *  - partial-text turn stopped -> both digest and terminal text row have turnSucceeded === false, partial text kept
 *  - the next normal turn on the same thread still has turnSucceeded === true
 */
it("persists ACP cancelled turns (ok:true, stopReason:cancelled) with turnSucceeded: false and recovers on the next message", async () => {
  const fixture = await launchVerificationServer(process.env, undefined, undefined, undefined, undefined, undefined, ["customAcp"]);
  const { dataDir, url, logPath } = fixture.info;
  const held = join(dataDir, "held-silent-prompt");
  let server: ReturnType<typeof spawn> | undefined;
  let stream: Awaited<ReturnType<typeof openSse>> | undefined;
  const api = async (method: string, path: string, body?: unknown, status = 200) => {
    const response = await fetch(url + path, {
      method, headers: { "content-type": "application/json", origin: url },
      ...(body === undefined ? {} : { body: JSON.stringify(body) }), signal: AbortSignal.timeout(30_000),
    });
    const value = await response.json() as any;
    expect(response.status, `${method} ${path}: ${JSON.stringify(value)}`).toBe(status);
    return value;
  };
  const messages = async (threadId: string) =>
    (await api("GET", `/api/threads/${threadId}/messages?limit=100`)).messages as any[];

  try {
    await waitForExit(fixture.child, { signal: "SIGTERM" });
    const configPath = join(dataDir, "config.json");
    const config = JSON.parse(readFileSync(configPath, "utf8"));
    const baseEnv = config.instances.myAgent.environment ?? {};
    config.instances.myAgent = {
      ...config.instances.myAgent,
      environment: {
        ...baseEnv,
        FAKE_ACP_MODE: "echo-gated",
        FAKE_ACP_HANG_ON: "Hold this one",
        FAKE_ACP_HANG_ONCE_FILE: held,
        FAKE_ACP_CANCEL_STOP_REASON: "cancelled",
      },
    };
    config.instances["myAgent-stall"] = {
      driver: "customAcp", displayName: "Custom ACP stall fixture",
      config: { cli: fileURLToPath(new URL("./testing/fake-acp-cli.ts", import.meta.url)) },
      environment: {
        FAKE_ACP_MODELS: "fixture-fast,fixture-deep",
        FAKE_ACP_MODE: "stall-after-text",
        FAKE_ACP_CANCEL_STOP_REASON: "cancelled",
      },
    };
    writeFileSync(configPath, JSON.stringify(config));
    const log = openSync(logPath, "a", 0o600);
    server = spawn(process.execPath, ["--experimental-strip-types", fileURLToPath(new URL("./index.ts", import.meta.url))], {
      cwd: fileURLToPath(new URL("..", import.meta.url)),
      env: verificationServerEnvironment({}, dataDir, Number(new URL(url).port)), stdio: ["ignore", log, log],
    });
    closeSync(log);
    await expect.poll(async () => {
      try { return (await fetch(url + "/api/health", { signal: AbortSignal.timeout(1_000) })).ok; } catch { return false; }
    }, { timeout: 25_000 }).toBe(true);
    stream = await openSse(`${url}/api/events`, { origin: url });

    const instances = (await api("GET", "/api/instances")).instances as any[];
    const custom = instances.find((instance) => instance.instanceId === "myAgent");
    const customStall = instances.find((instance) => instance.instanceId === "myAgent-stall");
    const customModel = custom.models.default ?? custom.models.options?.[0]?.id;
    const stallModel = customStall.models.default ?? customStall.models.options?.[0]?.id;
    expect(customModel).toBeTruthy();
    expect(stallModel).toBeTruthy();

    // 1) Silent stall (the 02:22 phone incident): zero model output, user presses Stop, ACP returns ok:true/stopReason:"cancelled".
    const { bot } = await api("POST", "/api/bots", { name: "SilentStop", modelSelection: { instanceId: "myAgent", model: customModel } }, 201);
    const threadId = bot.threadId as string;
    const sent1 = await api("POST", `/api/bots/${bot.id}/messages`, { threadId, text: "Hold this one, please." }, 202);
    await expect.poll(() => existsSync(held), { timeout: 20_000 }).toBe(true);
    const turn1 = (await stream.until((frame) => frame.kind === "runtime" && frame.event?.type === "turn.started" && frame.event.threadId === threadId)).event.turnId;
    expect(await api("POST", `/api/bots/${bot.id}/interrupt`, { threadId, turnId: turn1 })).toEqual({ ok: true });

    await expect.poll(async () =>
      (await messages(threadId)).find((m) => m.kind === "digest" && m.turnId === turn1),
    { timeout: 25_000, interval: 250 }).toBeTruthy();
    const after1 = await messages(threadId);
    const digest1 = after1.find((m) => m.kind === "digest" && m.turnId === turn1);
    expect(digest1.turnSucceeded).toBe(false);
    expect(after1.filter((m) => m.turnId === turn1 && m.tool?.name === PERSON_STOPPED_TURN_NAME)).toHaveLength(1);
    const user1 = after1.find((m) => m.id === (sent1.messageId ?? sent1.message?.id)) ?? after1.find((m) => m.role === "user" && m.text === "Hold this one, please.");
    const status1 = await api("GET", `/api/threads/${threadId}/answer-status?messageId=${encodeURIComponent(user1.id)}`);
    expect(status1.state).toBe("stopped");

    // 2) Same thread, next normal turn must succeed cleanly with turnSucceeded: true.
    await api("POST", `/api/bots/${bot.id}/messages`, { threadId, text: "Next normal message" }, 202);
    await stream.until((frame) => frame.kind === "runtime" && frame.event?.type === "turn.completed"
      && frame.event.threadId === threadId && frame.event.turnId !== turn1, 30_000);
    await expect.poll(async () =>
      (await messages(threadId)).find((m) => m.kind === "digest" && m.turnId !== turn1),
    { timeout: 25_000, interval: 250 }).toBeTruthy();
    const after2 = await messages(threadId);
    const digest2 = after2.find((m) => m.kind === "digest" && m.turnId !== turn1);
    const reply2 = after2.find((m) => m.role === "bot" && m.kind === "text" && /^echo: .*Next normal message/s.test(m.text ?? ""));
    expect(reply2).toBeTruthy();
    expect(digest2.turnSucceeded).toBe(true);
    expect(after2.find((m) => m.id === reply2.id)?.turnSucceeded).toBe(true);

    // 3) Partial text then silence, then Stop: partial text kept but terminal row and digest say turnSucceeded: false.
    const { bot: partialBot } = await api("POST", "/api/bots", { name: "PartialStop", modelSelection: { instanceId: "myAgent-stall", model: stallModel } }, 201);
    const partialThread = partialBot.threadId as string;
    await api("POST", `/api/bots/${partialBot.id}/messages`, { threadId: partialThread, text: "Start, then stall." }, 202);
    const turn3 = (await stream.until((frame) => frame.kind === "runtime" && frame.event?.type === "content.delta" && frame.event.threadId === partialThread)).event.turnId;
    await api("POST", `/api/bots/${partialBot.id}/interrupt`, { threadId: partialThread, turnId: turn3 });

    await expect.poll(async () =>
      (await messages(partialThread)).find((m) => m.kind === "digest" && m.turnId === turn3),
    { timeout: 25_000, interval: 250 }).toBeTruthy();
    const after3 = await messages(partialThread);
    const digest3 = after3.find((m) => m.kind === "digest" && m.turnId === turn3);
    expect(digest3.turnSucceeded).toBe(false);
    const partialRow = after3.find((m) => m.kind === "text" && m.turnId === turn3 && m.text === "half an answer, then silence");
    expect(partialRow).toBeTruthy();
    expect(partialRow.turnSucceeded).toBe(false);
    expect(after3.filter((m) => m.turnId === turn3 && m.tool?.name === PERSON_STOPPED_TURN_NAME)).toHaveLength(1);
  } catch (error) {
    try { copyFileSync(logPath, "/tmp/turn-outcome-cancel-e2e-server.log"); } catch { /* keep original failure */ }
    throw error;
  } finally {
    stream?.close();
    if (server) await waitForExit(server, { signal: "SIGTERM" });
    await fixture.close();
  }
}, 120_000);
