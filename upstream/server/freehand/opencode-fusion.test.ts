import { mkdtempSync, readFileSync } from "node:fs";
import { tmpdir } from "node:os";
import { join } from "node:path";
import { fileURLToPath } from "node:url";
import { expect, it } from "vitest";
import { ensureDirs } from "../config.ts";
import type { AnyProviderDriver, ProviderInstance, SendTurnInput } from "../contracts.ts";
import { OpenCodeDriver } from "../drivers/acp/opencode-go.ts";
import { removeTempDir } from "../testing/cleanup.ts";
import { recordEvents } from "../testing/events.ts";
import { buildRecoveryText, buildTurnContext, replaysNatively } from "../turn-context.ts";
import { syncFreehandTranscript, writeFreehandTranscript } from "./transcript.ts";

it("carries curated Freehand history over OpenCode ACP on rebuild and recovery, only once", async () => {
  ensureDirs();
  const cwd = mkdtempSync(join(tmpdir(), "moze-fusion-"));
  const dump = join(cwd, "peer");
  const threadId = "fusion-probe";
  const driver: AnyProviderDriver = OpenCodeDriver;
  let instance: ProviderInstance | undefined;
  try {
    instance = await driver.create({
      instanceId: "fusion-probe", displayName: "Fusion fixture", enabled: true,
      environment: {
        HOME: cwd, USERPROFILE: cwd, XDG_DATA_HOME: join(cwd, "data"),
        OPENMAUSBOT_PROBE_LOCAL_INJECT: "0", FAKE_ACP_MODELS: "opencode/big-pickle",
        FAKE_ACP_DUMP: dump, FAKE_ACP_DUMP_PROMPT: "1", FAKE_ACP_LOAD_NULL: "1",
        FAKE_ACP_TEXT_REPLY: "OK", FAKE_ACP_RPC_APPEND_FILE: join(cwd, "rpc.jsonl"),
      },
      config: { cli: fileURLToPath(new URL("../testing/fake-acp-cli.ts", import.meta.url)) },
    } as never) as ProviderInstance;
    const adapter = instance.adapter;
    const events = recordEvents(adapter);
    const send = async (input: SendTurnInput) => {
      const { turnId } = await adapter.sendTurn(input);
      const done = await events.until(e => e.turnId === turnId && e.type === "turn.completed");
      expect(done).toMatchObject({ ok: true });
      const blocks = JSON.parse(readFileSync(dump + ".prompt.json", "utf8")) as { text: string }[];
      return blocks.map(b => b.text).join("\n");
    };
    const source = {
      filePath: join(cwd, "memory.json"), botId: "fixture", threadId,
      storeEntries: [{ id: "one", role: "user" as const, text: "Project name?" },
        { id: "two", role: "assistant" as const, text: "OBSOLETE_LOG" }],
    };
    const { doc } = syncFreehandTranscript(source);
    doc.entries.splice(1, 1, { id: "fact", role: "memory", text: "CURATED_FACT" });
    writeFreehandTranscript(source.filePath, doc);
    const { transcript } = syncFreehandTranscript(source);
    const base = { cwd, threadId, transcript };
    try {
      const baseline = await send({ ...base, text: "baseline" });
      expect(baseline).not.toContain("CURATED_FACT");

      const replay = buildTurnContext({ text: "rebuild", transcript, fresh: false, rewound: false,
        externallyUpdated: true, replaysNatively: replaysNatively(driver.driverKind) });
      const rebuilt = await send({ ...base, text: replay.turnText, sessionReset: !replay.resume });
      expect(rebuilt.match(/CURATED_FACT/g)).toHaveLength(1);
      expect(rebuilt).not.toContain("OBSOLETE_LOG");

      const followUp = await send({ ...base, text: "continue" });
      expect(followUp).not.toContain("CURATED_FACT");
      const recovered = await send({ ...base, text: "recover", resumeCursor: "missing-session",
        recoveryText: buildRecoveryText({ text: "recover", transcript }) });
      expect(recovered.match(/CURATED_FACT/g)).toHaveLength(1);
      expect(recovered).not.toContain("OBSOLETE_LOG");
      const rpc = readFileSync(join(cwd, "rpc.jsonl"), "utf8").trim().split("\n")
        .map(line => JSON.parse(line) as { pid: number; method: string });
      const turnPeers = new Set(rpc.filter(e => e.method === "session/prompt").map(e => e.pid));
      const methods = rpc.filter(e => turnPeers.has(e.pid)).map(e => e.method).filter(method => /^session\/(new|load|prompt)$/.test(method));
      expect(methods).toEqual(["session/new", "session/prompt", "session/new", "session/prompt",
        "session/prompt", "session/load", "session/new", "session/prompt"]);
    } finally {
      events.stop();
    }
  } finally {
    await instance?.dispose();
    await removeTempDir(cwd);
  }
}, 30000);
