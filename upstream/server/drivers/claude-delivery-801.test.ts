import { chmodSync, mkdtempSync, writeFileSync } from "node:fs";
import { tmpdir } from "node:os";
import { dirname, join } from "node:path";
import { fileURLToPath } from "node:url";
import { afterAll, beforeAll, describe, expect, it } from "vitest";

import { ensureDirs } from "../config.ts";
import { removeTempDir } from "../testing/cleanup.ts";
import { recordEvents } from "../testing/events.ts";
import { liveReplyScripts } from "../testing/live-reply-cases.ts";
import { ClaudeDriver } from "./claude.ts";

const FAKE_CLI = join(dirname(fileURLToPath(import.meta.url)), "..", "testing", "fake-claude-cli.ts");
let scratch: string;
let scripts: string;

beforeAll(() => {
  ensureDirs();
  chmodSync(FAKE_CLI, 0o755);
  scratch = mkdtempSync(join(tmpdir(), "omb-claude-delivery-801-"));
  scripts = join(scratch, "scripts.json");
  writeFileSync(scripts, JSON.stringify(liveReplyScripts()));
});
afterAll(async () => { await removeTempDir(scratch); });

describe("Claude 801 delivery classification", () => {
  it("marks native text_delta chunks as delivery=delta and never as final", async () => {
    const instance = await ClaudeDriver.create({
      instanceId: "claude-delta-801",
      displayName: "Claude delta",
      environment: { FAKE_STREAM_SCRIPT: scripts, FAKE_STREAM_CADENCE: "7:0" },
      enabled: true,
      config: { cli: FAKE_CLI, permissionMode: "acceptEdits" },
    });
    const recorder = recordEvents(instance.adapter);
    try {
      const threadId = "claude-delta-801";
      const { turnId } = await instance.adapter.sendTurn({ threadId, text: "Please answer #case-long", approvalMode: "full" });
      await recorder.until((event) => event.type === "turn.completed" && event.turnId === turnId, 30_000);
      const deltas = recorder.events.filter((e) => e.type === "content.delta" && e.turnId === turnId && e.streamKind === "assistant_text");
      expect(deltas.length).toBeGreaterThanOrEqual(2);
      for (const d of deltas) {
        expect(d).toMatchObject({ delivery: "delta" });
      }
      const done = recorder.events.filter((e) => e.type === "item.completed" && e.turnId === turnId && e.itemType === "assistant_text");
      expect(done.length).toBeGreaterThanOrEqual(1);
    } finally {
      recorder.stop();
      await instance.dispose();
    }
  }, 60_000);

  it("marks the no-native-delta whole-packet fallback as delivery=final exactly once", async () => {
    const wholeText = "整包回退正文，没有原生增量，只发一次。";
    const instance = await ClaudeDriver.create({
      instanceId: "claude-final-801",
      displayName: "Claude final",
      environment: { FAKE_CLAUDE_REPLIES: JSON.stringify([wholeText]) },
      enabled: true,
      config: { cli: FAKE_CLI, permissionMode: "acceptEdits" },
    });
    const recorder = recordEvents(instance.adapter);
    try {
      const threadId = "claude-final-801";
      const { turnId } = await instance.adapter.sendTurn({ threadId, text: "Only final packet please", approvalMode: "full" });
      await recorder.until((event) => event.type === "turn.completed" && event.turnId === turnId, 30_000);
      const deltas = recorder.events.filter((e) => e.type === "content.delta" && e.turnId === turnId && e.streamKind === "assistant_text");
      expect(deltas).toHaveLength(1);
      expect(deltas[0]).toMatchObject({ delivery: "final", delta: wholeText });
    } finally {
      recorder.stop();
      await instance.dispose();
    }
  }, 60_000);
});
