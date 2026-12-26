import { execFileSync, spawnSync } from "node:child_process";
import { createServer, type Server } from "node:http";
import { existsSync, mkdtempSync, readFileSync, rmSync, writeFileSync } from "node:fs";
import { tmpdir } from "node:os";
import { join } from "node:path";
import { afterEach, describe, expect, it } from "vitest";

import { launchVerificationServer, type VerificationServer } from "../scripts/control-omb.ts";
import { resolveSeatbeltSpawn } from "./bot-box/seatbelt-spawn.ts";
import { TurnUsageLedger } from "./cost-circuit-breaker.ts";
import { VaultStore } from "./vault-store.ts";
import { CredentialProxyError, CredentialProxyManager } from "./vault/credential-proxy.ts";

let fx: VerificationServer | null = null;
let mockServer: Server | null = null;

afterEach(async () => {
  if (fx) {
    await fx.close();
    fx = null;
  }
  if (mockServer) {
    await new Promise<void>((resolve) => mockServer!.close(() => resolve()));
    mockServer = null;
  }
});

describe("Wave 2: live TurnCostBreaker, real macOS Seatbelt, and scoped Credential Proxy", () => {
  it("enforces live TurnCostBreaker pause/approve/reject on real server and deduplicates TurnUsageLedger by turnId", async () => {
    fx = await launchVerificationServer();
    const origin = new URL(fx.info.url).origin;
    const api = async (path: string, body?: unknown) => {
      const res = await fetch(new URL(path, fx!.info.url), {
        method: body !== undefined ? "POST" : "GET",
        headers: { "content-type": "application/json", origin },
        body: body !== undefined ? JSON.stringify(body) : undefined,
        signal: AbortSignal.timeout(15_000),
      });
      return { status: res.status, data: await res.json() as Record<string, any> };
    };

    const caps = await api("/api/moze/v1/capabilities");
    expect(caps.status).toBe(200);
    expect(caps.data.capabilities.costCircuitBreaker).toBe(true);
    expect(caps.data.capabilities.credentialProxy).toBe(true);
    if (process.platform === "darwin") {
      expect(caps.data.capabilities.macosSeatbelt).toBe(true);
    }

    const bot = (await api("/api/bots", { name: "BreakerBot" })).data.bot;
    const limits = await api("/api/moze/v1/breaker/limits", {
      maxUsdPerTurn: 0.02,
      maxOutputTokensPerTurn: 500,
    });
    expect(limits.status).toBe(200);
    expect(limits.data.limits.maxUsdPerTurn).toBe(0.02);

    const tripped = await api("/api/moze/v1/breaker/event", {
      threadId: bot.threadId,
      botId: bot.id,
      outputTokens: 120,
      usd: 0.03,
    });
    expect(tripped.status).toBe(200);
    expect(tripped.data.tripped).toBe(true);
    expect(tripped.data.payload.code).toBe("usd_limit_reached");

    // Subsequent billable send MUST be blocked while paused.
    const blocked = await api(`/api/bots/${bot.id}/messages`, {
      threadId: bot.threadId,
      mode: "chat",
      sendId: "breaker-blocked-1",
      text: "should be refused while paused",
    });
    expect(blocked.status).toBe(409);
    expect(blocked.data.code).toBe("turn_circuit_breaker_tripped");

    // Approving unblocks the thread.
    const approved = await api("/api/moze/v1/breaker/approve", {
      threadId: bot.threadId,
      extraLimits: { maxUsdPerTurn: 1.0 },
    });
    expect(approved.status).toBe(200);
    expect(approved.data.unblocked).toBe(true);

    const allowed = await api(`/api/bots/${bot.id}/messages`, {
      threadId: bot.threadId,
      mode: "chat",
      sendId: "breaker-allowed-2",
      text: "approved continuation",
    });
    expect(allowed.status).toBe(202);

    // Reject clears state cleanly.
    const rejected = await api("/api/moze/v1/breaker/reject", { threadId: bot.threadId });
    expect(rejected.status).toBe(200);
    expect(rejected.data.rejected).toBe(true);

    // TurnUsageLedger idempotency by turnId.
    const ledger = new TurnUsageLedger(":memory:");
    try {
      const r1 = ledger.recordUsage({ turnId: "turn-dup-1", tier: "cloud_value", model: "m", inputTokens: 100, outputTokens: 50, usd: 0.12 });
      const r2 = ledger.recordUsage({ turnId: "turn-dup-1", tier: "cloud_value", model: "m", inputTokens: 100, outputTokens: 50, usd: 0.12 });
      expect(r2.id).toBe(r1.id);
      const summary = ledger.summary();
      expect(summary.count).toBe(1);
      expect(summary.totalUsd).toBeCloseTo(0.12, 6);
    } finally {
      ledger.close();
    }
  }, 30_000);

  it.skipIf(process.platform !== "darwin")("enforces real macOS Seatbelt kernel isolation on workspace vs denied secret path", () => {
    const base = mkdtempSync(join(tmpdir(), "moze-wave2-sb-"));
    const workspace = join(base, "workspace");
    const secretDir = join(base, "secrets");
    const outsideDir = join(base, "outside");
    try {
      execFileSync("mkdir", ["-p", workspace, secretDir, outsideDir]);
      const secretFile = join(secretDir, "token.txt");
      writeFileSync(secretFile, "TOP_SECRET_KERNEL_TEST_VALUE", "utf8");

      // Invalid traversal path fails closed before spawning.
      expect(() =>
        resolveSeatbeltSpawn(process.execPath, ["-e", "1"], {
          workspaceRoot: `${workspace}/../escape`,
          require: true,
        }),
      ).toThrow();

      // Write/read inside workspaceRoot succeeds.
      const okCmd = resolveSeatbeltSpawn(
        process.execPath,
        ["-e", `const fs=require('node:fs'); fs.writeFileSync(${JSON.stringify(join(workspace, "ok.txt"))}, 'inside-ok');`],
        { workspaceRoot: workspace, deniedSecretPaths: [secretDir], require: true },
      );
      expect(okCmd.sandboxed).toBe(true);
      const okRes = spawnSync(okCmd.command, okCmd.args, { encoding: "utf8", timeout: 10_000 });
      expect(okRes.status).toBe(0);
      expect(readFileSync(join(workspace, "ok.txt"), "utf8")).toBe("inside-ok");

      // Reading denied secretDir is blocked by Seatbelt kernel.
      const secretCmd = resolveSeatbeltSpawn(
        process.execPath,
        ["-e", `process.stdout.write(require('node:fs').readFileSync(${JSON.stringify(secretFile)}, 'utf8'))`],
        { workspaceRoot: workspace, deniedSecretPaths: [secretDir], require: true },
      );
      const secretRes = spawnSync(secretCmd.command, secretCmd.args, { encoding: "utf8", timeout: 10_000 });
      expect(secretRes.status).not.toBe(0);
      expect(secretRes.stdout).not.toContain("TOP_SECRET_KERNEL_TEST_VALUE");

      // Writing outside workspaceRoot is blocked by Seatbelt kernel.
      const escapeTarget = join(outsideDir, "escaped.txt");
      const escapeCmd = resolveSeatbeltSpawn(
        process.execPath,
        ["-e", `require('node:fs').writeFileSync(${JSON.stringify(escapeTarget)}, 'nope')`],
        { workspaceRoot: workspace, deniedSecretPaths: [secretDir], require: true },
      );
      const escapeRes = spawnSync(escapeCmd.command, escapeCmd.args, { encoding: "utf8", timeout: 10_000 });
      expect(escapeRes.status).not.toBe(0);
      expect(existsSync(escapeTarget)).toBe(false);
    } finally {
      rmSync(base, { recursive: true, force: true });
    }
  });

  it("proxies secrets via scoped opaque handles, scrubs echoed secrets, and blocks unauthorized access", async () => {
    const dir = mkdtempSync(join(tmpdir(), "moze-wave2-proxy-"));
    try {
      const secretValue = "sk-synthetic-wave2-proxy-secret-9999";
      const vault = new VaultStore({ dataDir: dir, masterKeyHex: "77".repeat(32), requireMasterKey: true });
      const saved = vault.saveSecret({ name: "API_TOKEN", value: secretValue, source: "settings", bots: "all" });

      let receivedAuth: string | undefined;
      let outboundCount = 0;
      mockServer = createServer((req, res) => {
        outboundCount += 1;
        receivedAuth = req.headers.authorization;
        res.writeHead(200, { "content-type": "application/json", "x-echo": receivedAuth ?? "" });
        res.end(JSON.stringify({ echoed: receivedAuth, ok: true }));
      });
      await new Promise<void>((resolve) => mockServer!.listen(0, "127.0.0.1", resolve));
      const port = (mockServer.address() as { port: number }).port;

      let now = 1_000_000;
      const proxy = new CredentialProxyManager({ vault, now: () => now });
      const grant = proxy.issue({
        secretId: saved.id,
        botId: "bot-1",
        toolName: "http_fetch",
        allowedHosts: ["127.0.0.1"],
        ttlMs: 60_000,
        maxUses: 2,
      });
      expect(grant.handle).toMatch(/^moze_cred_/);
      expect(JSON.stringify(grant)).not.toContain(secretValue);

      const allowed = await proxy.execute({
        handle: grant.handle,
        botId: "bot-1",
        toolName: "http_fetch",
        url: `http://127.0.0.1:${port}/test`,
      });
      expect(allowed.ok).toBe(true);
      expect(receivedAuth).toBe(`Bearer ${secretValue}`);
      expect(allowed.body).not.toContain(secretValue);
      expect(allowed.headers["x-echo"]).not.toContain(secretValue);
      expect(outboundCount).toBe(1);

      // Wrong host, wrong bot, wrong tool must all fail with zero outbound call.
      await expect(proxy.execute({ handle: grant.handle, botId: "bot-1", toolName: "http_fetch", url: "https://evil.example/steal" }))
        .rejects.toMatchObject({ code: "host_not_allowed" });
      await expect(proxy.execute({ handle: grant.handle, botId: "bot-2", toolName: "http_fetch", url: `http://127.0.0.1:${port}/test` }))
        .rejects.toMatchObject({ code: "bot_mismatch" });
      await expect(proxy.execute({ handle: grant.handle, botId: "bot-1", toolName: "other_tool", url: `http://127.0.0.1:${port}/test` }))
        .rejects.toMatchObject({ code: "tool_mismatch" });
      expect(outboundCount).toBe(1);

      // Revoked handle fails closed.
      expect(proxy.revoke(grant.handle)).toBe(true);
      await expect(proxy.execute({ handle: grant.handle, botId: "bot-1", toolName: "http_fetch", url: `http://127.0.0.1:${port}/test` }))
        .rejects.toBeInstanceOf(CredentialProxyError);
      expect(outboundCount).toBe(1);

      // Audit log must never contain raw secret value.
      expect(JSON.stringify(proxy.auditLog())).not.toContain(secretValue);
    } finally {
      rmSync(dir, { recursive: true, force: true });
    }
  });
});
