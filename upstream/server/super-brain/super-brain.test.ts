import { mkdtempSync, rmSync } from "node:fs";
import { tmpdir } from "node:os";
import { join } from "node:path";
import { describe, expect, it, vi } from "vitest";
import { freehandTranscriptPath, readFreehandTranscript, syncFreehandTranscript } from "../freehand/transcript.ts";
import { type SuperBrainConfig, FIRST_ROUND_EVIDENCE_PROTOCOL, runSuperBrainCouncil, runTurnCouncil, shouldTriggerCouncil } from "./council.ts";
import { createOpeningReplies, deepSeekOpening, openCodeGenerateText, openingReplyEnabled } from "./opening.ts";
import { SemanticWatchdog, shingleSimilarity } from "./watchdog.ts";

describe("super-brain watchdog & council", () => {
  it("recognizes Chinese high-stakes requests", () => {
    const cfg = { enabled: true, triggerMode: "high_stakes" as const };
    const state = { stuck: false, consecutiveFailures: 0 };
    expect(shouldTriggerCouncil(cfg, state, "请重构这个模块").trigger).toBe(true);
    expect(shouldTriggerCouncil(cfg, state, "检查这个模块").trigger).toBe(false);
  });
  it("keeps an automatic review's added wait short while an on-demand review keeps the full window", async () => {
    vi.useFakeTimers();
    try {
      for (const [triggeredBy, expected] of [["high_stakes", 9_000], ["manual_always", 9_000]] as const) {
        let signal: AbortSignal | undefined;
        const pending = runTurnCouncil({
          cfg: { enabled: true },
          triggeredBy,
          userRequest: "Ship the release",
          fallbackInstanceId: "opencodeGo",
          fallbackModel: "opencode-go/deepseek-v4.1-flash",
          runner: { generateText: (_instance, _model, _prompt, options) => {
            signal = options?.signal;
            return new Promise(() => {});
          } },
        });
        await vi.advanceTimersByTimeAsync(expected - 100);
        expect(signal?.aborted).toBe(false);
        await vi.advanceTimersByTimeAsync(150);
        expect(signal?.aborted).toBe(true);
        await pending;
      }
    } finally {
      vi.useRealTimers();
    }
  });

  it("bounds automatic council review while retaining the watchdog's grounded fallback", async () => {
    vi.useFakeTimers();
    try {
      let signal: AbortSignal | undefined;
      const verdict = runTurnCouncil({
        cfg: { enabled: true },
        triggeredBy: "watchdog_stuck",
        userRequest: "Fix the stalled build",
        evidence: "Three repeated compiler failures",
        fallbackInstanceId: "opencodeGo",
        fallbackModel: "opencode-go/deepseek-v4.1-flash",
        runner: { generateText: (_instance, _model, _prompt, options) => {
          signal = options?.signal;
          return new Promise(() => {});
        } },
      });
      await vi.advanceTimersByTimeAsync(900);
      expect(signal?.aborted).toBe(true);
      expect((await verdict).injectedPromptBlock).toContain("Three repeated compiler failures");
    } finally {
      vi.useRealTimers();
    }
  });

  it("detects semantic oscillation and edit ping-pong", () => {
    const wd = new SemanticWatchdog();
    const repeated = "I will edit server/index.ts to add the missing import and rerun tests now.";
    wd.recordAssistantTurn("th-1", repeated, 0.8);
    wd.recordAssistantTurn("th-1", repeated, 0.8);
    wd.recordAssistantTurn("th-1", repeated, 0.8);
    const osc = wd.assess("th-1", 0.8);
    expect(osc.stuck).toBe(true);
    expect(osc.reason).toBe("semantic_oscillation");
    expect(shingleSimilarity(repeated, repeated)).toBe(1);

    const wd2 = new SemanticWatchdog();
    wd2.recordToolOutcome({ threadId: "th-2", toolName: "edit", targetKey: "foo.ts", ok: true, contentHash: "h1" });
    wd2.recordToolOutcome({ threadId: "th-2", toolName: "edit", targetKey: "foo.ts", ok: true, contentHash: "h2" });
    wd2.recordToolOutcome({ threadId: "th-2", toolName: "edit", targetKey: "foo.ts", ok: false, contentHash: "h1", outputPreview: "TS2304" });
    const pp = wd2.assess("th-2");
    expect(pp.stuck).toBe(true);
    expect(pp.reason).toBe("edit_pingpong");
  });

  it("respects manual enable flag and runs multi-terminal cross-validation with Freehand memory pinning", async () => {
    expect(shouldTriggerCouncil({ enabled: false, triggerMode: "always" }, { stuck: true, consecutiveFailures: 4 }, "fix bug").trigger).toBe(false);
    expect(shouldTriggerCouncil({ enabled: true, triggerMode: "on_stuck" }, { stuck: false, consecutiveFailures: 0 }, "hello").trigger).toBe(false);
    expect(shouldTriggerCouncil({ enabled: true, triggerMode: "always" }, { stuck: false, consecutiveFailures: 0 }, "hello")).toEqual({ trigger: true, reason: "manual_always" });

    const dir = mkdtempSync(join(tmpdir(), "omb-sb-"));
    try {
      const fhPath = freehandTranscriptPath({ dataDir: dir, botId: "b1", threadId: "t1", cwd: dir });
      syncFreehandTranscript({
        filePath: fhPath,
        botId: "b1",
        threadId: "t1",
        storeEntries: [{ id: "u1", role: "user", text: "Fix build failure" }],
      });

      const verdict = await runSuperBrainCouncil({
        cfg: {
          enabled: true,
          triggerMode: "on_stuck",
          preferredFastEngine: { instanceId: "opencode", model: "deepseek-chat", effort: "low" },
          maxDebateRounds: 2,
        },
        triggeredBy: "watchdog_stuck",
        userRequest: "Fix build failure",
        evidence: "Error: duplicate export in config.ts",
        fallbackInstanceId: "opencode",
        fallbackModel: "deepseek-chat",
        freehandTranscriptPath: fhPath,
        botId: "b1",
        threadId: "t1",
        runner: {
          generateText: async (_inst, _mod, prompt) => {
            if (prompt.includes("Terminal A")) return "Plan A: remove duplicate line.";
            if (prompt.includes("Terminal B")) return "CHALLENGE: check index.ts as well.";
            if (prompt.includes("Terminal C")) return "Verify via tsc --noEmit.";
            return "Directive: deduplicate config.ts and index.ts.\nAVOID: do not patch dist-server manually.";
          },
        },
      });

      expect(verdict.mode).toBe("multi_terminal");
      expect(verdict.fastPass).toBe(false);
      expect(verdict.roundsUsed).toBe(2);
      expect(verdict.antiPatternNote).toContain("AVOID:");
      const doc = readFreehandTranscript(fhPath, "b1", "t1");
      expect(doc.entries.some((e) => e.role === "memory" && e.pinned && e.text.includes("super-brain-breakout"))).toBe(true);
    } finally {
      rmSync(dir, { recursive: true, force: true });
    }
  });

  it("separates tool-verifiable facts from genuinely private human preferences in round one", async () => {
    const prompts: string[] = [];
    const verdict = await runSuperBrainCouncil({
      cfg: { enabled: true, maxDebateRounds: 2 },
      triggeredBy: "high_stakes",
      userRequest: "The deploy failed; fix it.",
      fallbackInstanceId: "opencode",
      fallbackModel: "fast",
      runner: {
        generateText: async (_instance, _model, prompt) => {
          prompts.push(prompt);
          if (prompt.includes("Terminal A")) return "Plan: inspect logs.";
          if (prompt.includes("Terminal B")) return "CHALLENGE: check the schema.";
          if (prompt.includes("Terminal C")) return "Verify: run tests.";
          return "Directive: inspect logs, then run tests.";
        },
      },
    });
    expect(prompts.length).toBeGreaterThanOrEqual(4);
    for (const prompt of prompts.slice(0, 3)) {
      expect(prompt).toContain(FIRST_ROUND_EVIDENCE_PROTOCOL);
      expect(prompt).toContain("never block");
      expect(prompt).toContain("private human preference");
    }
    expect(verdict.injectedPromptBlock).toContain("Directive: inspect logs");
  });
});

describe("Super-Brain opening reply", () => {
  const request = { apiKey: "local-fixture-key", threadId: "thread-a", text: "Opening chat takes too long.", history: [] };

  it("is off by default and only runs when superBrain.openingReply is explicitly true", () => {
    expect(openingReplyEnabled(undefined)).toBe(false);
    expect(openingReplyEnabled({})).toBe(false);
    const councilOnly: SuperBrainConfig = { enabled: true };
    expect(openingReplyEnabled(councilOnly)).toBe(false);
    expect(openingReplyEnabled({ openingReply: false })).toBe(false);
    expect(openingReplyEnabled({ openingReply: true })).toBe(true);
  });

  it("sends only bounded, redacted context to DeepSeek Flash on Go with low effort", async () => {
    const otherKey = "oc_" + "x".repeat(48);
    const response = await deepSeekOpening({ ...request,
      history: [{ role: "user", text: `Credentials were ${request.apiKey} and ${otherKey}` }],
      signal: new AbortController().signal,
    }, async (url, options) => {
      expect(url).toBe("https://opencode.ai/inference/go/openai/v1/chat/completions");
      expect(options?.headers).toMatchObject({ "x-opencode-session": "moze-opening-thread-a" });
      expect(JSON.parse(String(options?.body))).toMatchObject({ model: "deepseek-v4.1-flash", reasoning_effort: "low" });
      expect(options?.body).not.toContain(request.apiKey);
      expect(options?.body).not.toContain(otherKey);
      return Response.json({ choices: [{ message: { content: "Measure the delay before the first visible token." } }] });
    });
    expect(response).toBe("Measure the delay before the first visible token.");
  });

  it("drops late output after stop and skips exact-format turns", async () => {
    let finish!: (line: string) => void;
    const run = vi.fn(({ signal }: { signal: AbortSignal }) => {
      expect(signal.aborted).toBe(false);
      return new Promise<string>((resolve) => { finish = resolve; });
    });
    const replies = createOpeningReplies(run);
    const publish = vi.fn();
    replies.start({ ...request, text: "Reply with exactly ONE." }, publish);
    expect(run).not.toHaveBeenCalled();
    replies.start(request, publish);
    replies.stop(request.threadId);
    finish("Measure first-token delay.");
    await Promise.resolve();
    expect(publish).not.toHaveBeenCalled();
    replies.start(request, publish);
    finish("Measure first-token delay.");
    await Promise.resolve();
    expect(publish).toHaveBeenCalledOnce();
  });

  it("supports HTTP text generation for OpenCode Go and Zen council terminals", async () => {
    const out = await openCodeGenerateText({
      apiKey: request.apiKey,
      model: "opencode-go/deepseek-v4.1-flash",
      prompt: `Secret ${request.apiKey} check build`,
      threadId: "t-council",
    }, async (url, options) => {
      expect(url).toBe("https://opencode.ai/inference/go/openai/v1/chat/completions");
      expect(JSON.parse(String(options?.body))).toMatchObject({ model: "deepseek-v4.1-flash" });
      expect(options?.body).not.toContain(request.apiKey);
      return Response.json({ choices: [{ message: { content: "CHALLENGE: check compiled bundle" } }] });
    });
    expect(out).toBe("CHALLENGE: check compiled bundle");
  });

  it("streams terminal completion progress via onProgress during round one", async () => {
    const progressCounts: number[] = [];
    const verdict = await runSuperBrainCouncil({
      cfg: { enabled: true, triggerMode: "always", maxDebateRounds: 1 },
      triggeredBy: "manual_always",
      userRequest: "Plan verification",
      fallbackInstanceId: "opencodeGo",
      fallbackModel: "opencode-go/deepseek-v4.1-flash",
      onProgress: (update) => progressCounts.push(update.terminals.length),
      runner: {
        generateText: async (_inst, _model, prompt) =>
          prompt.includes("Skeptic") ? "AGREE: Solid plan" : "PROPOSAL: Step 1",
      },
    });
    expect(verdict.mode).toBe("multi_terminal");
    expect(progressCounts).toEqual([1, 2, 3]);
  });
});
