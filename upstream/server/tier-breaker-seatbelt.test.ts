import { mkdtempSync, rmSync, writeFileSync } from "node:fs";
import { tmpdir } from "node:os";
import { join } from "node:path";
import { spawnSync } from "node:child_process";
import { afterEach, describe, expect, it, vi } from "vitest";

import {
  CLASSIFY_MODEL_JSON_SCHEMA,
  estimatePromptTokens,
  routeSmartTier,
  routeSmartTierHeuristic,
} from "./smart-tier-router.ts";
import { TurnCostBreaker, TurnUsageLedger } from "./cost-circuit-breaker.ts";
import {
  buildMacosSeatbeltProfile,
  buildSandboxExecArgs,
  defaultMacosDeniedSecretPaths,
  validateSandboxPath,
  validateSeatbeltSyntax,
} from "./bot-box/macos-seatbelt.ts";

function escapeRe(s: string): string {
  return s.replace(/[.*+?^${}()|[\]\\]/g, "\\$&");
}

const tempDirs: string[] = [];
function makeTempDir(): string {
  const dir = mkdtempSync(join(tmpdir(), "moze-tier-breaker-test-"));
  tempDirs.push(dir);
  return dir;
}

afterEach(() => {
  while (tempDirs.length > 0) {
    const dir = tempDirs.pop()!;
    rmSync(dir, { recursive: true, force: true });
  }
});

describe("smart-tier-router", () => {
  it("routes short casual companion chat to local_free with local-only hints and zero cost weight", async () => {
    for (const prompt of ["你好呀", "今天有点累，想找人聊聊", "hi there", "晚安"]) {
      const result = await routeSmartTier({ prompt });
      expect(result.tier).toBe("local_free");
      expect(result.estimatedCostWeight).toBe(0);
      expect(result.reason.length).toBeGreaterThan(0);
      expect(result.allowedModelsHint.length).toBeGreaterThan(0);
      expect(result.allowedModelsHint.every((h) => h.startsWith("local/"))).toBe(true);
    }
  });

  it("routes moderate code generation to cloud_value and multi-step tool workflows above local", async () => {
    const code = await routeSmartTier({ prompt: "Write a python script and a function to parse CSV files" });
    expect(code.tier).toBe("cloud_value");
    expect(code.estimatedCostWeight).toBeGreaterThan(0);

    const toolFlow = await routeSmartTier({
      prompt: "First fetch the pages then summarize them into a report",
      requiresTools: true,
      toolNames: ["web_fetch", "file_write"],
      multiStepHint: true,
    });
    expect(toolFlow.tier).not.toBe("local_free");
    expect(toolFlow.allowedModelsHint.every((h) => !h.startsWith("local/"))).toBe(true);
  });

  it("routes unified diffs + multi-file refactor requests to flagship_council", async () => {
    const prompt = [
      "Refactor this across files and fix the concurrency race condition:",
      "diff --git a/src/pool.ts b/src/pool.ts",
      "@@ -12,6 +12,9 @@ export class Pool {",
      "-  this.run();",
      "+  await this.runLocked();",
    ].join("\n");
    const result = await routeSmartTier({ prompt });
    expect(result.tier).toBe("flagship_council");
    expect(result.estimatedCostWeight).toBeGreaterThan(
      (await routeSmartTier({ prompt: "写个 python 脚本统计字数" })).estimatedCostWeight,
    );
  });

  it("escalates explicit user risk signals (production DB / destructive / financial) to flagship", async () => {
    const byPrompt = await routeSmartTier({ prompt: "Run DROP TABLE users on the production database now" });
    expect(byPrompt.tier).toBe("flagship_council");

    const byFlag = await routeSmartTier({ prompt: "帮我处理一下这件事", highRisk: true });
    expect(byFlag.tier).toBe("flagship_council");

    const bySignal = await routeSmartTier({ prompt: "改个配置", riskSignals: ["irreversible-payment"] });
    expect(bySignal.tier).toBe("flagship_council");
  });

  it("enforces incognitoLocalOnly even for diffs, tools, high risk, and external model hooks", async () => {
    const hook = vi.fn(async () => ({ tier: "flagship_council" as const, reason: "cloud wants this" }));
    const result = await routeSmartTier({
      prompt: "diff --git a/x b/x\nRun DROP TABLE users on production and deploy to prod",
      requiresTools: true,
      highRisk: true,
      incognitoLocalOnly: true,
      classifyWithModel: hook,
    });
    expect(result.tier).toBe("local_free");
    expect(result.estimatedCostWeight).toBe(0);
    expect(result.reason).toContain("incognito_local_only");
    expect(result.allowedModelsHint.every((h) => h.startsWith("local/"))).toBe(true);
    expect(hook).not.toHaveBeenCalled();
  });

  it("accepts a valid classifyWithModel result, enforces risk floor, and falls back strictly on bad output", async () => {
    const good = await routeSmartTier({
      prompt: "今天有点累",
      classifyWithModel: async () => ({ tier: "cloud_value", reason: "needs nuance" }),
    });
    expect(good.tier).toBe("cloud_value");
    expect(good.reason).toContain("needs nuance");

    const riskFloor = await routeSmartTier({
      prompt: "DROP TABLE orders in production",
      classifyWithModel: async () => ({ tier: "local_free", reason: "looks short" }),
    });
    expect(riskFloor.tier).toBe("flagship_council");

    const invalid = await routeSmartTier({
      prompt: "Write a python script to parse CSV files",
      classifyWithModel: async () => ({ tier: "gpt-4-unknown" as never, reason: "" }),
    });
    const heuristic = routeSmartTierHeuristic({ prompt: "Write a python script to parse CSV files" });
    expect(invalid.tier).toBe(heuristic.decision.tier);
    expect(invalid.reason).toContain("model_classifier_fallback");

    const throwing = await routeSmartTier({
      prompt: "Write a python script to parse CSV files",
      classifyWithModel: async () => {
        throw new Error("network down");
      },
    });
    expect(throwing.tier).toBe(heuristic.decision.tier);
    expect(throwing.reason).toContain("network down");

    const hanging = await routeSmartTier({
      prompt: "Write a python script to parse CSV files",
      classifierTimeoutMs: 20,
      classifyWithModel: () => new Promise(() => {}),
    });
    expect(hanging.tier).toBe(heuristic.decision.tier);
    expect(hanging.reason).toContain("classifier_timeout");

    expect(CLASSIFY_MODEL_JSON_SCHEMA.schema.properties.tier.enum).toEqual([
      "local_free",
      "cloud_value",
      "flagship_council",
    ]);
  });

  it("estimates prompt tokens for CJK and Latin text", () => {
    expect(estimatePromptTokens("你好世界")).toBe(4);
    expect(estimatePromptTokens("hello world")).toBeGreaterThan(0);
  });
});

describe("TurnCostBreaker", () => {
  it("accumulates tokens, USD and tool steps without tripping below limits", () => {
    const breaker = new TurnCostBreaker({
      maxUsdPerTurn: 1,
      maxOutputTokensPerTurn: 1000,
      maxToolStepsPerTurn: 10,
    });
    expect(breaker.tripReason()).toBeNull();
    const r1 = breaker.recordDelta({ inputTokens: 500, outputTokens: 100, usd: 0.2, toolSteps: 2 });
    expect(r1).toEqual({ tripped: false, spentUsd: 0.2, remainingUsd: 0.8 });
    const r2 = breaker.recordDelta({ outputTokens: 300, usdDelta: 0.3, stepCount: 3 });
    expect(r2.tripped).toBe(false);
    expect(r2.spentUsd).toBeCloseTo(0.5);
    expect(r2.remainingUsd).toBeCloseTo(0.5);
    expect(breaker.usage()).toEqual({ inputTokens: 500, outputTokens: 400, usdSpent: 0.5, stepCount: 5 });
    expect(breaker.tripReason()).toBeNull();
  });

  it("trips on USD limit and emits a structured approval-pause payload that latches", () => {
    const breaker = new TurnCostBreaker({ maxUsdPerTurn: 0.5, maxOutputTokensPerTurn: 10000, maxToolStepsPerTurn: 100 });
    breaker.recordDelta({ usd: 0.3 });
    const tripped = breaker.recordDelta({ inputTokens: 1000, outputTokens: 500, usd: 0.25, toolSteps: 4 });
    expect(tripped.tripped).toBe(true);
    expect(tripped.reason).toContain("maxUsdPerTurn");
    expect(tripped.remainingUsd).toBe(0);

    const payload = breaker.tripReason();
    expect(payload).not.toBeNull();
    expect(payload!.kind).toBe("approval_pause");
    expect(payload!.tripped).toBe(true);
    expect(payload!.code).toBe("usd_limit_reached");
    expect(payload!.usage.stepCount).toBe(4);
    expect(payload!.limits.maxUsdPerTurn).toBe(0.5);
    expect(payload!.resumeAction).toBe("approve_continuation");

    const afterMore = breaker.recordDelta({ usd: 0.01 });
    expect(afterMore.tripped).toBe(true);
    expect(breaker.tripReason()!.code).toBe("usd_limit_reached");

    breaker.approveContinuation({ maxUsdPerTurn: 2 });
    expect(breaker.tripped).toBe(false);
    expect(breaker.tripReason()).toBeNull();
  });

  it("trips on output token and tool step limits, supports pre-flight wouldTrip and reset", () => {
    const tokenBreaker = new TurnCostBreaker({ maxOutputTokensPerTurn: 100 });
    expect(tokenBreaker.wouldTrip({ outputTokens: 100 }).tripped).toBe(true);
    expect(tokenBreaker.usage().outputTokens).toBe(0);
    expect(tokenBreaker.recordDelta({ outputTokens: 100 }).tripped).toBe(true);
    expect(tokenBreaker.tripReason()!.code).toBe("output_tokens_limit_reached");

    const stepBreaker = new TurnCostBreaker({ maxToolStepsPerTurn: 3 });
    stepBreaker.recordDelta({ toolSteps: 2 });
    const tripped = stepBreaker.recordDelta({ toolSteps: 1 });
    expect(tripped.tripped).toBe(true);
    expect(tripped.reason).toContain("maxToolStepsPerTurn");
    expect(stepBreaker.tripReason()!.code).toBe("tool_steps_limit_reached");
    stepBreaker.reset();
    expect(stepBreaker.usage()).toEqual({ inputTokens: 0, outputTokens: 0, usdSpent: 0, stepCount: 0 });
    expect(stepBreaker.tripped).toBe(false);
  });

  it("estimates token cost from configured per-million prices and rejects negative/NaN deltas", () => {
    const breaker = new TurnCostBreaker({
      maxUsdPerTurn: 0.5,
      inputPricePerMillionUsd: 2,
      outputPricePerMillionUsd: 10,
    });
    const r = breaker.recordDelta({ inputTokens: 100_000, outputTokens: 10_000 });
    expect(r.spentUsd).toBeCloseTo(0.3);
    expect(breaker.recordDelta({ outputTokens: 30_000 }).tripped).toBe(true);

    expect(() => breaker.recordDelta({ usd: -0.01 })).toThrow(RangeError);
    expect(() => breaker.recordDelta({ outputTokens: Number.NaN })).toThrow(RangeError);
  });
});

describe("TurnUsageLedger", () => {
  it("records usage transactionally and summarizes totalUsd, localSavedUsd and per-tier breakdown", () => {
    const ledger = new TurnUsageLedger(":memory:");
    try {
      ledger.recordUsage({ tier: "local_free", inputTokens: 1_000_000, outputTokens: 500_000, usd: 0, turnId: "t1" });
      ledger.recordUsage({ tier: "local_free", inputTokens: 100_000, outputTokens: 100_000, usd: 0.01 });
      ledger.recordUsage({ tier: "cloud_value", inputTokens: 200_000, outputTokens: 50_000, usd: 0.4 });
      ledger.recordUsage({ tier: "flagship_council", inputTokens: 50_000, outputTokens: 20_000, usd: 1.6, localSavedUsd: 0.2 });

      const summary = ledger.summary();
      expect(summary.totalUsd).toBeCloseTo(2.01);
      // local tier 1 saved 3.0, local tier 2 saved 0.5-0.01=0.49, flagship explicit saved 0.2
      expect(summary.localSavedUsd).toBeCloseTo(3.69);
      expect(summary.count).toBe(4);
      expect(summary.byTier.local_free.count).toBe(2);
      expect(summary.byTier.local_free.localSavedUsd).toBeCloseTo(3.49);
      expect(summary.byTier.cloud_value.usd).toBeCloseTo(0.4);
      expect(summary.byTier.flagship_council.usd).toBeCloseTo(1.6);
      expect(summary.perTier.flagship_council.usd).toBeCloseTo(1.6);

      expect(() =>
        ledger.recordUsage({ tier: "cloud_value", usd: -5, inputTokens: 10 }),
      ).toThrow(RangeError);
      expect(ledger.summary().count).toBe(4);
    } finally {
      ledger.close();
    }
  });

  it("filters summary by sinceMs (both epoch timestamp and relative duration)", () => {
    const ledger = new TurnUsageLedger();
    try {
      const now = Date.now();
      ledger.recordUsage({ tier: "cloud_value", usd: 5, timestampMs: now - 3_600_000 });
      ledger.recordUsage({ tier: "cloud_value", usd: 0.5, timestampMs: now });

      const sinceEpoch = ledger.summary({ sinceMs: now - 60_000 });
      expect(sinceEpoch.totalUsd).toBeCloseTo(0.5);
      expect(sinceEpoch.count).toBe(1);

      const sinceRelative = ledger.summary({ sinceMs: 60_000 });
      expect(sinceRelative.totalUsd).toBeCloseTo(0.5);
      expect(ledger.summary().totalUsd).toBeCloseTo(5.5);
    } finally {
      ledger.close();
    }
  });

  it("persists usage in a file-backed usage-ledger.db across reopen", () => {
    const dir = makeTempDir();
    const dbPath = join(dir, "usage-ledger.db");
    const first = new TurnUsageLedger(dbPath);
    first.recordUsage({ tier: "cloud_value", usd: 1.25, inputTokens: 10, outputTokens: 20 });
    first.close();

    const reopened = new TurnUsageLedger(dbPath);
    try {
      const summary = reopened.summary();
      expect(summary.totalUsd).toBeCloseTo(1.25);
      expect(summary.byTier.cloud_value.count).toBe(1);
    } finally {
      reopened.close();
    }
  });
});

describe("macos-seatbelt", () => {
  it("generates a default-deny SBPL profile with subpath whitelists, secret denies and loopback-only network", () => {
    const ws = makeTempDir();
    const ro = makeTempDir();
    const tmp = makeTempDir();
    const extraSecret = join(makeTempDir(), "my-creds");

    const profile = buildMacosSeatbeltProfile({
      workspaceRoot: ws,
      readOnlyRoots: [ro],
      tempRoot: tmp,
      allowLoopbackOnly: true,
      deniedSecretPaths: [extraSecret],
    });

    const wsCanonical = validateSandboxPath(ws);
    const roCanonical = validateSandboxPath(ro);
    expect(validateSeatbeltSyntax(profile)).toEqual({ ok: true });
    expect(profile).toContain("(version 1)");
    expect(profile).toContain("(deny default)");
    expect(profile).toContain(`(subpath "${wsCanonical}")`);
    expect(profile).toMatch(new RegExp(`\\(allow file-read\\* file-write\\*[^\\n]*\\(subpath "${escapeRe(wsCanonical)}"\\)`));
    expect(profile).toMatch(new RegExp(`\\(allow file-read\\*[^\\n]*\\(subpath "${escapeRe(roCanonical)}"\\)`));
    expect(profile).toMatch(new RegExp(`\\(deny file-write\\*[^\\n]*\\(subpath "${escapeRe(roCanonical)}"\\)`));
    expect(profile).toContain(`(subpath "${extraSecret}")`);
    expect(profile).toContain('(deny file-read*');
    expect(profile).toContain("Library/Keychains");
    expect(profile).toContain(".ssh");

    // Loopback-only: has loopback allows, and no unrestricted network allow.
    expect(profile).toContain('(remote ip "localhost:*")');
    expect(profile).toContain('(local ip "localhost:*")');
    expect(profile).not.toContain("(allow network*)");
    expect(profile).not.toMatch(/\(allow network-outbound\s*\)/);
    expect(profile).not.toMatch(/\(allow network\s*\)/);

    const openNet = buildMacosSeatbeltProfile({ workspaceRoot: ws, allowLoopbackOnly: false });
    expect(openNet).toContain("(allow network*)");
  });

  it("includes all default credential directories in denied subpaths", () => {
    const ws = makeTempDir();
    const profile = buildMacosSeatbeltProfile({ workspaceRoot: ws });
    for (const secretPath of defaultMacosDeniedSecretPaths()) {
      expect(profile).toContain(`(subpath "${secretPath}")`);
    }
  });

  it("rejects path traversal, NUL, quotes, backslashes, relative paths and root workspace", () => {
    const badPaths = [
      "/tmp/../etc",
      "../secret",
      "workspace/relative",
      "/tmp/a\0b",
      '/tmp/a"b',
      '/tmp/"); (allow default); ("',
      "/tmp/evil\\",
      "/tmp/line\n(allow default)",
      "/",
    ];
    for (const bad of badPaths) {
      expect(() => validateSandboxPath(bad)).toThrow();
      expect(() => buildMacosSeatbeltProfile({ workspaceRoot: bad })).toThrow();
    }
    expect(() =>
      buildMacosSeatbeltProfile({ workspaceRoot: "/tmp/ok", deniedSecretPaths: ["/tmp/../etc/passwd"] }),
    ).toThrow();
  });

  it("builds safe sandbox-exec argv arrays and rejects malformed profiles or NUL args", () => {
    const profile = buildMacosSeatbeltProfile({ workspaceRoot: makeTempDir() });
    const args = buildSandboxExecArgs(profile, "/usr/bin/python3", ["-c", "print('hi; rm -rf /')", "a b"]);
    expect(args[0]).toBe("-p");
    expect(args[1]).toBe(profile);
    expect(args[2]).toBe("/usr/bin/python3");
    expect(args.slice(3)).toEqual(["-c", "print('hi; rm -rf /')", "a b"]);

    expect(() => buildSandboxExecArgs("(version 1)\n(deny default)\n(", "/bin/echo")).toThrow();
    expect(() => buildSandboxExecArgs(profile, "")).toThrow();
    expect(() => buildSandboxExecArgs(profile, "/bin/echo", ["bad\0arg"])).toThrow();

    expect(validateSeatbeltSyntax('(version 1) (deny default) (subpath "/unclosed)').ok).toBe(false);
    expect(validateSeatbeltSyntax("(deny default)").ok).toBe(false);
    expect(validateSeatbeltSyntax("(version 1) (allow default)").ok).toBe(false);
  });

  it("compiles cleanly with sandbox-exec on darwin and enforces real filesystem boundaries when runtime works", () => {
    if (process.platform !== "darwin") return;
    const ws = makeTempDir();
    const outsideDir = makeTempDir();
    const insideFile = join(ws, "inside.txt");
    const outsideFile = join(outsideDir, "outside-secret.txt");
    writeFileSync(insideFile, "inside-data");
    writeFileSync(outsideFile, "outside-secret");

    const profile = buildMacosSeatbeltProfile({
      workspaceRoot: ws,
      allowLoopbackOnly: true,
    });
    const trueProbe = spawnSync("/usr/bin/sandbox-exec", buildSandboxExecArgs(profile, "/usr/bin/true"), {
      encoding: "utf8",
      timeout: 5000,
    });
    const stderr = String(trueProbe.stderr ?? "");
    expect(stderr).not.toMatch(/syntax error|unbound variable|illegal argument|invalid.*profile/i);
    if (trueProbe.status !== 0) return; // Host lacks working Seatbelt runtime (e.g. nested sandbox).

    const insideCat = spawnSync(
      "/usr/bin/sandbox-exec",
      buildSandboxExecArgs(profile, "/bin/cat", [insideFile]),
      { encoding: "utf8", timeout: 5000 },
    );
    expect(insideCat.status).toBe(0);
    expect(insideCat.stdout).toBe("inside-data");

    const outsideCat = spawnSync(
      "/usr/bin/sandbox-exec",
      buildSandboxExecArgs(profile, "/bin/cat", [outsideFile]),
      { encoding: "utf8", timeout: 5000 },
    );
    expect(outsideCat.status).not.toBe(0);
    expect(outsideCat.stderr).toContain("Operation not permitted");
  });
});
