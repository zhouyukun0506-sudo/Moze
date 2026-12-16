import { existsSync, mkdtempSync, rmSync } from "node:fs";
import { tmpdir } from "node:os";
import { join } from "node:path";
import { describe, expect, it } from "vitest";
import { applyBlobPointersToTranscript, externalizeLargeText } from "./blob-pointers.ts";
import { CAPABILITY_INDEX_PROMPT, classifyTurnIntent, compilePromptParts } from "./prompt-compiler.ts";
import { ContextSavingsLedger } from "./savings-ledger.ts";
import { dedupTranscriptEntries } from "./tool-dedup.ts";

describe("3-tier cognitive context engine", () => {
  it("externalizes oversized payloads to L2 blobs and dedups repeated reads", () => {
    const dir = mkdtempSync(join(tmpdir(), "omb-ctx-"));
    try {
      const big = Array.from({ length: 120 }, (_, i) => `line ${i + 1}: payload data segment`).join("\n");
      const ext = externalizeLargeText({ dataDir: dir, cwd: dir, text: big, maxInlineChars: 500, label: "tool" });
      expect(ext.externalized).toBe(true);
      expect(ext.blobPath && existsSync(ext.blobPath)).toBe(true);
      expect(ext.savedChars).toBeGreaterThan(500);

      const repeated = "X".repeat(450);
      const dedup = dedupTranscriptEntries([
        { role: "assistant", text: repeated },
        { role: "user", text: "ok" },
        { role: "assistant", text: repeated },
      ]);
      expect(dedup.dedupHits).toBe(1);
      expect(dedup.entries[0]!.text).toContain("[dedup:");
      expect(dedup.entries[2]!.text).toBe(repeated);

      const blobRes = applyBlobPointersToTranscript(
        [
          { role: "assistant", text: big },
          { role: "user", text: "latest" },
        ],
        { dataDir: dir, cwd: dir, maxInlineChars: 500, preserveRecent: 1 },
      );
      expect(blobRes.blobsCreated).toBe(1);
      expect(blobRes.transcript[0]!.text).toContain("[l2-blob:");
    } finally {
      rmSync(dir, { recursive: true, force: true });
    }
  });

  it("keeps a lightweight capability index instead of deleting unrequested modules", () => {
    const dir = mkdtempSync(join(tmpdir(), "omb-ledger-"));
    try {
      const intent = classifyTurnIntent("explain this typescript function", { isRoom: false, browserMounted: true });
      expect(intent.needsBrowser).toBe(false);
      expect(intent.needsCoordination).toBe(false);
      expect(intent.uncertain).toBe(true);

      const compiled = compilePromptParts({
        parts: [
          { id: "setup", label: "Setup", text: "core" },
          { id: "browser", label: "Browser", text: "very long browser instructions...".repeat(10) },
          { id: "meetings", label: "Meetings", text: "meetings unavailable...".repeat(10) },
        ],
        mode: "balanced",
        intent,
        intentGating: true,
      });
      expect(compiled.parts.map((p) => p.id)).toEqual(["setup", "browser", "meetings", "capability-index"]);
      expect(compiled.parts.find((p) => p.id === "browser")?.text).toContain("Browser capability is available");
      expect(compiled.parts.find((p) => p.id === "meetings")?.text).toContain("Meetings are not available");
      expect(compiled.parts.find((p) => p.id === "capability-index")?.text).toBe(CAPABILITY_INDEX_PROMPT);
      expect(compiled.parts.find((p) => p.id === "capability-index")?.text).toContain("never removes permission");
      expect(compiled.savedBytes).toBeGreaterThan(20);

      const ledger = new ContextSavingsLedger(dir);
      ledger.recordTurn({ blobSavedChars: 2000, dedupSavedChars: 1000, promptBytesSaved: 1000, blobsCreated: 1, dedupHits: 1, superBrainIntervention: true });
      const snap = ledger.snapshot();
      expect(snap.turnsOptimized).toBe(1);
      expect(snap.approxSavedTokens).toBe(1000);
      expect(snap.superBrainInterventions).toBe(1);
    } finally {
      rmSync(dir, { recursive: true, force: true });
    }
  });

  it("uses thread history, attachments, and an active virtual browser as context clues", () => {
    const history = "I opened https://example.com in the browser and need the screenshot";
    expect(classifyTurnIntent("继续", { historyText: history, browserMounted: true }).needsBrowser).toBe(true);
    expect(classifyTurnIntent("再看下这个", { hasAttachments: true }).needsData).toBe(true);
    expect(classifyTurnIntent("这个呢", { virtualBrowserActive: true }).signals).toContain("virtual-browser-active");
    expect(classifyTurnIntent("this one", { isRoom: true }).needsCoordination).toBe(true);
    expect(classifyTurnIntent("repair the login page", { browserMounted: true }).needsBrowser).toBe(true);
  });

  it("never removes permission to use a tool for a short or pronoun-only turn", () => {
    const intent = classifyTurnIntent("fix it", {});
    expect(intent.uncertain).toBe(true);
    expect(intent.signals).toContain("short-or-deictic");
    const compiled = compilePromptParts({
      parts: [
        { id: "browser", label: "Browser", text: "heavy browser section" },
        { id: "data", label: "Data", text: "heavy data section" },
        { id: "email", label: "Email", text: "heavy email section" },
        { id: "learn", label: "Learn", text: "heavy learn section" },
        { id: "coordination", label: "Team", text: "heavy coordination section" },
      ],
      mode: "balanced",
      intent,
      intentGating: true,
    });
    expect(compiled.parts).toHaveLength(6);
    for (const id of ["browser", "data", "email", "learn", "coordination"]) {
      expect(compiled.parts.find((part) => part.id === id)?.text).toMatch(/available|on demand/i);
    }
  });

  it("keeps the full heavy section when the turn explicitly needs it", () => {
    const intent = classifyTurnIntent("open the browser and screenshot the page", { browserMounted: true });
    const compiled = compilePromptParts({
      parts: [
        { id: "browser", label: "Browser", text: "heavy browser section" },
        { id: "data", label: "Data", text: "heavy data section" },
      ],
      mode: "balanced",
      intent,
      intentGating: true,
    });
    expect(compiled.parts.find((part) => part.id === "browser")?.text).toBe("heavy browser section");
    expect(compiled.parts.find((part) => part.id === "data")?.text).toContain("Data capability is available");
  });
});
