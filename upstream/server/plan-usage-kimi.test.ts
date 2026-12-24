import { mkdtempSync, readFileSync, rmSync, writeFileSync, mkdirSync, statSync } from "node:fs";
import { tmpdir } from "node:os";
import { join } from "node:path";
import { afterEach, describe, expect, it, vi } from "vitest";

import {
  appendLocalKimiAccount,
  fetchKimiPlanUsage,
  KIMI_CODE_CLIENT_ID,
  parseKimiUsage,
  readKimiPlanCredential,
} from "./plan-usage-kimi.ts";
import type { PlanAccount, PlanCredential, PlanUsageDeps } from "./plan-usage.ts";
import { createStatusRoutes } from "./routes/status.ts";
import { clearPlanUsageCache } from "./plan-usage.ts";

const NOW = Date.UTC(2026, 11, 23, 12, 0, 0);
const CLEANUP: string[] = [];

afterEach(() => {
  vi.unstubAllGlobals();
  clearPlanUsageCache();
  while (CLEANUP.length) rmSync(CLEANUP.pop()!, { recursive: true, force: true });
});

function tempHome(): string {
  const dir = mkdtempSync(join(tmpdir(), "omb-kimi-quota-"));
  CLEANUP.push(dir);
  return dir;
}

const REAL_USAGES_BODY = {
  usages: {
    limit_5h: { used_ratio: 0.0519, reset_time: "2026-12-23T19:22:28Z" },
    limit_month_total: { used_ratio: 0.1328, reset_time: "2027-01-22T00:00:00Z" },
    limit_month_code: { used_ratio: 0.1328, reset_time: "2027-01-22T00:00:00Z" },
  },
  limits: [
    {
      window: { duration: 300, timeUnit: "TIME_UNIT_MINUTE" },
      detail: { limit: "100", used: "5", remaining: "95", resetTime: "2026-12-23T19:22:28.505576Z" },
    },
  ],
};

const ACCOUNT: PlanAccount = { id: "kimi-local", name: "Kimi Code", driver: "kimi", environment: {} };

describe("Kimi Code plan usage", () => {
  it("parses verified /usages fields into fiveHour and monthly extras", () => {
    const w = parseKimiUsage(REAL_USAGES_BODY);
    expect(w.fiveHour.available).toBe(true);
    expect(w.fiveHour.usedPercent).toBeCloseTo(5.2, 1);
    expect(w.fiveHour.remainingPercent).toBeCloseTo(94.8, 1);
    expect(w.fiveHour.resetsAt).toBe("2026-12-23T19:22:28.000Z");
    expect(w.weekly.available).toBe(false);
    expect(w.extra).toHaveLength(1);
    expect(w.extra[0]!.label).toBe("Monthly total");
    expect(w.extra[0]!.usedPercent).toBeCloseTo(13.3, 1);
  });

  it("falls back to limits[] array ratios when usages object is absent", () => {
    const w = parseKimiUsage({ limits: REAL_USAGES_BODY.limits });
    expect(w.fiveHour.available).toBe(true);
    expect(w.fiveHour.usedPercent).toBe(5);
    expect(w.fiveHour.remainingPercent).toBe(95);
  });

  it("reads non-expired local credential and fetches /usages directly without refresh or token leak", async () => {
    const home = tempHome();
    mkdirSync(join(home, "credentials"), { recursive: true });
    writeFileSync(join(home, "credentials", "kimi-code.json"), JSON.stringify({
      access_token: "secret-access-token-123",
      refresh_token: "secret-refresh-token-123",
      expires_at: Math.floor(NOW / 1000) + 600,
      expires_in: 900,
    }), { mode: 0o600 });
    const calls: Array<{ url: string; init: { headers: Record<string, string> } }> = [];
    const deps: PlanUsageDeps = {
      now: () => NOW,
      credentials: { read: async () => ({ token: null, accountId: null, expired: false }) },
      fetch: async (url, init) => {
        calls.push({ url, init: init as never });
        return { ok: true, status: 200, text: async () => JSON.stringify(REAL_USAGES_BODY) };
      },
    };
    const cred = readKimiPlanCredential({ KIMI_CODE_HOME: home } as NodeJS.ProcessEnv, (p) => {
      try { return readFileSync(p, "utf8"); } catch { return null; }
    }, NOW);
    expect(cred.expired).toBe(false);
    const row = await fetchKimiPlanUsage({ ...ACCOUNT, environment: { KIMI_CODE_HOME: home } }, cred, deps);
    expect(row.ok).toBe(true);
    expect(row.fiveHour.usedPercent).toBeCloseTo(5.2, 1);
    expect(calls).toHaveLength(1);
    expect(calls[0]!.url).toBe("https://api.kimi.com/coding/v1/usages");
    expect(calls[0]!.init.headers.Authorization).toBe("Bearer secret-access-token-123");
    expect(JSON.stringify(row)).not.toContain("secret-access-token");
    expect(JSON.stringify(row)).not.toContain("secret-refresh-token");
  });

  it("refreshes an expired token via form-encoded OAuth POST, persists rotated tokens at 0600, then reads usages", async () => {
    const home = tempHome();
    mkdirSync(join(home, "credentials"), { recursive: true });
    const credPath = join(home, "credentials", "kimi-code.json");
    writeFileSync(credPath, JSON.stringify({
      access_token: "expired-token",
      refresh_token: "old-refresh-token",
      expires_at: Math.floor(NOW / 1000) - 120,
    }), { mode: 0o600 });
    const calls: Array<{ url: string; method?: string; body?: string }> = [];
    const deps: PlanUsageDeps = {
      now: () => NOW,
      credentials: { read: async () => ({ token: null, accountId: null, expired: false }) },
      fetch: async (url, init) => {
        calls.push({ url, method: init.method, body: init.body });
        if (url.includes("/api/oauth/token")) {
          return {
            ok: true,
            status: 200,
            text: async () => JSON.stringify({
              access_token: "fresh-access-token",
              refresh_token: "rotated-refresh-token",
              expires_in: 900,
              token_type: "Bearer",
            }),
          };
        }
        return { ok: true, status: 200, text: async () => JSON.stringify(REAL_USAGES_BODY) };
      },
    };
    const credPathResolved = credPath;
    const cred: PlanCredential = {
      token: "expired-token",
      accountId: null,
      expired: true,
      refreshToken: "old-refresh-token",
      credentialPath: credPathResolved,
    };
    const row = await fetchKimiPlanUsage(ACCOUNT, cred, deps);
    expect(row.ok).toBe(true);
    expect(calls).toHaveLength(2);
    expect(calls[0]!.url).toBe("https://auth.kimi.com/api/oauth/token");
    expect(calls[0]!.method).toBe("POST");
    const form = new URLSearchParams(calls[0]!.body);
    expect(form.get("grant_type")).toBe("refresh_token");
    expect(form.get("client_id")).toBe(KIMI_CODE_CLIENT_ID);
    expect(form.get("refresh_token")).toBe("old-refresh-token");
    const saved = JSON.parse(readFileSync(credPath, "utf8"));
    expect(saved.access_token).toBe("fresh-access-token");
    expect(saved.refresh_token).toBe("rotated-refresh-token");
    expect(saved.expires_at).toBeGreaterThan(Math.floor(Date.now() / 1000));
    expect(statSync(credPath).mode & 0o777).toBe(0o600);
  });

  it("retries /usages once after refresh on HTTP 401 and never loops on repeated 401", async () => {
    let usageCalls = 0;
    let refreshCalls = 0;
    const deps: PlanUsageDeps = {
      now: () => NOW,
      credentials: { read: async () => ({ token: null, accountId: null, expired: false }) },
      fetch: async (url) => {
        if (url.includes("/api/oauth/token")) {
          refreshCalls++;
          return { ok: true, status: 200, text: async () => JSON.stringify({ access_token: "fresh2", expires_in: 900 }) };
        }
        usageCalls++;
        return usageCalls === 1
          ? { ok: false, status: 401, text: async () => "{}" }
          : { ok: true, status: 200, text: async () => JSON.stringify(REAL_USAGES_BODY) };
      },
    };
    const row = await fetchKimiPlanUsage(ACCOUNT, { token: "tok", accountId: null, expired: false, refreshToken: "rt" }, deps);
    expect(row.ok).toBe(true);
    expect(usageCalls).toBe(2);
    expect(refreshCalls).toBe(1);
  });

  it("appendLocalKimiAccount only adds local Kimi when absent and credential file exists", () => {
    const env = { HOME: "/nonexistent-home-for-test" } as NodeJS.ProcessEnv;
    expect(appendLocalKimiAccount([], env, () => false)).toHaveLength(0);
    const added = appendLocalKimiAccount([], env, () => true);
    expect(added).toHaveLength(1);
    expect(added[0]!.driver).toBe("kimi");
    expect(appendLocalKimiAccount(added, env, () => true)).toHaveLength(1);
  });

  it("serves /api/moze/plan-usage via direct API with ownerOrAdmin auth and real refresh bypassing TTL cache", async () => {
    const home = tempHome();
    writeFileSync(join(home, "auth.json"), JSON.stringify({
      tokens: { access_token: "test-codex-token", account_id: "acct-1" },
    }), { mode: 0o600 });
    clearPlanUsageCache();
    let fetchCount = 0;
    vi.stubGlobal("fetch", vi.fn(async () => {
      fetchCount++;
      return new Response(JSON.stringify({
        plan_type: "plus",
        rate_limit: { primary_window: { used_percent: 12, reset_at: 1799000000, limit_window_seconds: 18000 } },
      }), { status: 200, headers: { "content-type": "application/json" } });
    }));
    const handler = createStatusRoutes({
      cfg: { instances: { codex: { driver: "codex", displayName: "ChatGPT", environment: { CODEX_HOME: home }, config: {} } } },
      store: {},
    } as never);
    const run = async (auth: Record<string, unknown>, refreshParam: string) => {
      const captured: { status?: number; body?: { providers?: unknown[] } } = {};
      const res = { setHeader: () => {} };
      await handler({
        req: {}, res,
        url: new URL(`http://localhost/api/moze/plan-usage?refresh=${refreshParam}`),
        path: "/api/moze/plan-usage", method: "GET", auth,
        json: (_res: unknown, status: number, body: never) => { captured.status = status; captured.body = body; return body; },
        readBody: async () => ({}),
      } as never);
      return captured;
    };
    const forbidden = await run({ kind: "session", scopes: ["client"] }, "1");
    expect(forbidden.status).toBe(403);
    expect(fetchCount).toBe(0);
    const first = await run({ kind: "session", scopes: ["admin"] }, "0");
    expect(first.status).toBe(200);
    expect(fetchCount).toBe(1);
    expect(JSON.stringify(first.body)).not.toContain("test-codex-token");
    await run({ kind: "session", scopes: ["admin"] }, "0");
    expect(fetchCount).toBe(1);
    const forced = await run({ kind: "session", scopes: ["admin"] }, "1");
    expect(forced.status).toBe(200);
    expect(fetchCount).toBe(2);
  });
});
