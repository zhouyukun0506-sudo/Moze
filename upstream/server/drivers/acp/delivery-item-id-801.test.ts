import { chmodSync, mkdtempSync, writeFileSync } from "node:fs";
import { tmpdir } from "node:os";
import { dirname, join } from "node:path";
import { fileURLToPath } from "node:url";
import { afterAll, beforeAll, describe, expect, it } from "vitest";

import { ensureDirs } from "../../config.ts";
import { removeTempDir } from "../../testing/cleanup.ts";
import { recordEvents } from "../../testing/events.ts";
import { liveReplyScripts } from "../../testing/live-reply-cases.ts";
import { createAcpDriver, type AcpSupport } from "./core.ts";

const FAKE_CLI = join(dirname(fileURLToPath(import.meta.url)), "..", "..", "testing", "fake-acp-cli.ts");
const SUPPORT: AcpSupport = {
  driverKind: "delivery801Test",
  displayName: "Delivery 801 Test",
  models: { default: "m-one", options: [{ id: "m-one", label: "One" }] },
  defaultCli: "fake-delivery-801",
  nativeSource: "test.acp",
  loginNote: "never reached",
  spawnArgs: () => [],
  pickAuthMethod: () => null,
  authFailure: "continue",
  isAuthenticated: () => true,
};
const Driver = createAcpDriver(SUPPORT);

let scratch: string;
let scripts: string;
beforeAll(() => {
  ensureDirs();
  chmodSync(FAKE_CLI, 0o755);
  scratch = mkdtempSync(join(tmpdir(), "omb-acp-delivery-801-"));
  scripts = join(scratch, "scripts.json");
  writeFileSync(scripts, JSON.stringify(liveReplyScripts()));
});
afterAll(async () => { await removeTempDir(scratch); });

describe("ACP 801 delivery and textItemId continuity", () => {
  it("marks native chunks delivery=delta, shares itemId with item.completed per segment, and uses new itemId after a tool", async () => {
    const home = mkdtempSync(join(scratch, "home-"));
    const instance = await Driver.create({
      instanceId: "acp-delivery-801",
      displayName: "ACP delivery 801",
      enabled: true,
      environment: {
        HOME: home,
        USERPROFILE: home,
        FAKE_ACP_AUTOPILOT: "1",
        FAKE_STREAM_SCRIPT: scripts,
        FAKE_STREAM_CADENCE: "7:0",
      },
      config: { cli: FAKE_CLI, fullAuto: true },
    });
    const recorder = recordEvents(instance.adapter);
    try {
      // #case-tools has assistant text, tool call, then assistant text again.
      const threadId = "acp-delivery-tools";
      const { turnId } = await instance.adapter.sendTurn({ threadId, text: "Please answer #case-tools", cwd: home, approvalMode: "full" });
      await recorder.until((event) => event.type === "turn.completed" && event.turnId === turnId, 30_000);
      const events = recorder.events.filter((e) => e.turnId === turnId);
      const deltas = events.filter((e) => e.type === "content.delta" && e.streamKind === "assistant_text");
      expect(deltas.length).toBeGreaterThan(0);
      for (const d of deltas) {
        expect(d).toMatchObject({ delivery: "delta" });
        expect(typeof (d as { itemId?: string }).itemId).toBe("string");
        expect((d as { itemId?: string }).itemId!.length).toBeGreaterThan(0);
      }
      const completions = events.filter((e) => e.type === "item.completed" && e.itemType === "assistant_text");
      expect(completions.length).toBeGreaterThanOrEqual(2);

      // Group deltas into segments in emission order; each segment's itemId equals its item.completed itemId.
      const segments: string[] = [];
      for (const e of events) {
        if (e.type === "content.delta" && e.streamKind === "assistant_text") {
          const iid = (e as { itemId?: string }).itemId!;
          if (segments[segments.length - 1] !== iid) segments.push(iid);
        }
      }
      const doneIds = completions.map((e) => (e as { itemId?: string }).itemId!);
      expect(segments).toEqual(doneIds);
      expect(new Set(segments).size).toBe(segments.length); // Each segment has its own distinct itemId.
    } finally {
      recorder.stop();
      await instance.dispose();
    }
  }, 60_000);

  it("keeps consecutive message chunks without a tool boundary in one item with one shared itemId", async () => {
    const home = mkdtempSync(join(scratch, "pair-"));
    const instance = await Driver.create({
      instanceId: "acp-pair-801",
      displayName: "ACP pair 801",
      enabled: true,
      environment: { HOME: home, USERPROFILE: home, FAKE_ACP_AUTOPILOT: "1", FAKE_STREAM_SCRIPT: scripts, FAKE_STREAM_CADENCE: "7:0" },
      config: { cli: FAKE_CLI, fullAuto: true },
    });
    const recorder = recordEvents(instance.adapter);
    try {
      const threadId = "acp-pair-801";
      const { turnId } = await instance.adapter.sendTurn({ threadId, text: "Please answer #case-pair", cwd: home, approvalMode: "full" });
      await recorder.until((event) => event.type === "turn.completed" && event.turnId === turnId, 30_000);
      const events = recorder.events.filter((e) => e.turnId === turnId);
      const deltas = events.filter((e) => e.type === "content.delta" && e.streamKind === "assistant_text");
      const completions = events.filter((e) => e.type === "item.completed" && e.itemType === "assistant_text");
      // ACP chunks carry no messageId here, so consecutive text chunks form one assistant message by design.
      expect(completions).toHaveLength(1);
      const id0 = (completions[0] as { itemId?: string }).itemId;
      expect(id0).toBeTruthy();
      for (const d of deltas) {
        expect((d as { itemId?: string }).itemId).toBe(id0);
        expect((d as { delivery?: string }).delivery).toBe("delta");
      }
      expect((completions[0] as { text?: string }).text).toContain("T9M1 is the first message.");
      expect((completions[0] as { text?: string }).text).toContain("T9M2 is the second message.");
    } finally {
      recorder.stop();
      await instance.dispose();
    }
  }, 60_000);
});
