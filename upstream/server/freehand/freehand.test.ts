import { mkdtempSync, rmSync } from "node:fs";
import { tmpdir } from "node:os";
import { join } from "node:path";
import { describe, expect, it } from "vitest";
import { formatFreehandMeterLine } from "./meter.ts";
import { buildFreehandSystemPrompt } from "./prompt.ts";
import {
  freehandTranscriptPath,
  readFreehandTranscript,
  recordFreehandTurnResult,
  resetFreehandTranscript,
  syncFreehandTranscript,
  writeFreehandTranscript,
} from "./transcript.ts";

describe("freehand context & meter", () => {
  it("preserves model-edited transcript entries across store syncs", () => {
    const dir = mkdtempSync(join(tmpdir(), "omb-fh-"));
    try {
      const filePath = freehandTranscriptPath({ dataDir: dir, botId: "bot-1", threadId: "th-1", cwd: dir });
      const first = syncFreehandTranscript({
        filePath,
        botId: "bot-1",
        threadId: "th-1",
        storeEntries: [
          { id: "m1", role: "user", text: "List files in repo" },
          { id: "m2", role: "assistant", text: "Very long raw log output..." },
        ],
      });
      expect(first.appended).toBe(2);
      expect(first.transcript).toHaveLength(2);

      // Simulate model editing its own transcript via bash: pruning m2 and adding a memory entry
      const doc = readFreehandTranscript(filePath, "bot-1", "th-1");
      doc.entries = [
        doc.entries[0]!,
        { id: "mem-1", role: "memory", text: "Repo has server/ and android/.", editedByModel: true },
      ];
      writeFreehandTranscript(filePath, doc);

      // Next turn arrives with m3
      const second = syncFreehandTranscript({
        filePath,
        botId: "bot-1",
        threadId: "th-1",
        storeEntries: [
          { id: "m1", role: "user", text: "List files in repo" },
          { id: "m2", role: "assistant", text: "Very long raw log output..." },
          { id: "m3", role: "user", text: "Now run tests" },
        ],
      });
      expect(second.appended).toBe(1);
      expect(second.transcript.map((e) => e.text)).toEqual([
        "List files in repo",
        "[freehand-memory] Repo has server/ and android/.",
        "Now run tests",
      ]);

      const after = recordFreehandTurnResult({
        filePath,
        botId: "bot-1",
        threadId: "th-1",
        userMessageId: "m3b",
        userText: "Also check Android build",
        assistantMessageId: "m4",
        assistantText: "All tests pass.",
        contextTokens: 12_400,
        contextWindow: 128_000,
        costUsd: 0.0142,
        elapsedMs: 1840,
      });
      expect(after.entries.map((e) => `${e.role}:${e.id}`).slice(-2)).toEqual(["user:m3b", "assistant:m4"]);
      expect(after.meter.turn).toBe(1);
      expect(after.meter.usagePercent).toBe(9.7);
      expect(formatFreehandMeterLine(after.meter, filePath)).toContain("[freehand-meter] turn=1 | ctx=12.4k/128.0k (9.7%) | cost=$0.0142 | last=1.84s");
      expect(resetFreehandTranscript(filePath)).toBe(true);
    } finally {
      rmSync(dir, { recursive: true, force: true });
    }
  });

  it("builds minimalist ~200-word Freehand prompt", () => {
    const prompt = buildFreehandSystemPrompt({
      botName: "Maus",
      soul: "Be concise.",
      cwd: "/workspace",
      transcriptPath: "/workspace/.openmausbot/freehand/t1.json",
      editableTranscript: true,
      resourceMeter: true,
      androidApp: true,
    });
    expect(prompt.text.split(/\s+/).length).toBeLessThan(200);
    expect(prompt.text).toContain("Editable Context Memory");
    expect(prompt.text).toContain("Resource Meter");
  });
});
