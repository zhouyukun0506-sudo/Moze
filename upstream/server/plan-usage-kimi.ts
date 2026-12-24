// Kimi Code subscription windows from the CLI's own /usages endpoint.
// Tokens stay in request headers and the local credential file, never in the JSON result.
import { existsSync, readdirSync, readFileSync, renameSync, writeFileSync } from "node:fs";
import { homedir } from "node:os";
import { join } from "node:path";

import type {
  PlanAccount,
  PlanCredential,
  PlanExtra,
  PlanProviderRow,
  PlanUsageDeps,
  PlanWindow,
  PlanWindows,
} from "./plan-usage.ts";

export const KIMI_DEFAULT_USAGE_BASE = "https://api.kimi.com/coding/v1";
export const KIMI_DEFAULT_OAUTH_BASE = "https://auth.kimi.com";
export const KIMI_CODE_CLIENT_ID = "17e5f671-d194-4dfb-9706-5516cb48c098";
const KIMI_TIMEOUT_MS = 8_000;

function asRecord(value: unknown): Record<string, unknown> | null {
  return value && typeof value === "object" && !Array.isArray(value) ? value as Record<string, unknown> : null;
}

function clampPercent(value: number): number {
  return Math.min(100, Math.max(0, Math.round(value * 10) / 10));
}

function isoOrNull(value: unknown): string | null {
  if (typeof value !== "string" || !value.trim()) return null;
  const ms = Date.parse(value.trim());
  return Number.isNaN(ms) ? null : new Date(ms).toISOString();
}

function openWindow(usedRatio: number, resetsAt: unknown): PlanWindow {
  const used = clampPercent(usedRatio * 100);
  return { available: true, usedPercent: used, remainingPercent: clampPercent(100 - used), resetsAt: isoOrNull(resetsAt) };
}

const closedWindow = (): PlanWindow =>
  ({ available: false, remainingPercent: null, usedPercent: null, resetsAt: null });

function ratioWindow(value: unknown): PlanWindow | null {
  const record = asRecord(value);
  if (!record) return null;
  const raw = record.used_ratio;
  const ratio = typeof raw === "number" && Number.isFinite(raw) ? raw : null;
  if (ratio === null) return null;
  return openWindow(ratio, record.reset_time ?? record.resetAt);
}

function limitEntryWindow(entry: unknown): PlanWindow | null {
  const record = asRecord(entry);
  const detail = asRecord(record?.detail);
  if (!detail) return null;
  const used = Number(detail.used);
  const limit = Number(detail.limit);
  if (Number.isFinite(used) && Number.isFinite(limit) && limit > 0) {
    return openWindow(used / limit, detail.resetTime ?? detail.reset_time);
  }
  return null;
}

function extraLine(label: string, window: PlanWindow): PlanExtra {
  return {
    label,
    remainingPercent: window.remainingPercent ?? 0,
    usedPercent: window.usedPercent ?? 0,
    resetsAt: window.resetsAt,
  };
}

export function parseKimiUsage(body: unknown): PlanWindows {
  const root = asRecord(body);
  const usages = asRecord(root?.usages);
  let fiveHour = (usages && ratioWindow(usages.limit_5h)) || null;
  let weekly = (usages && ratioWindow(usages.limit_7d)) || null;
  const limits = Array.isArray(root?.limits) ? root!.limits : [];
  for (const entry of limits) {
    const win = asRecord(asRecord(entry)?.window);
    if (!win) continue;
    const duration = Number(win.duration);
    if (!Number.isFinite(duration) || duration <= 0) continue;
    const unit = String(win.timeUnit ?? "TIME_UNIT_MINUTE");
    const seconds = unit.includes("SECOND") ? duration : unit.includes("HOUR") ? duration * 3600 : duration * 60;
    if (!fiveHour && Math.abs(seconds - 5 * 3600) <= 3600) fiveHour = limitEntryWindow(entry);
    if (!weekly && Math.abs(seconds - 7 * 86400) <= 86400) weekly = limitEntryWindow(entry);
  }

  const extra: PlanExtra[] = [];
  const monthTotal = usages ? ratioWindow(usages.limit_month_total) : null;
  const monthCode = usages ? ratioWindow(usages.limit_month_code) : null;
  if (monthTotal) extra.push(extraLine("Monthly total", monthTotal));
  if (monthCode && (monthCode.usedPercent !== monthTotal?.usedPercent || monthCode.resetsAt !== monthTotal?.resetsAt)) {
    extra.push(extraLine("Monthly code", monthCode));
  }

  return {
    plan: "Kimi Code",
    fiveHour: fiveHour ?? closedWindow(),
    weekly: weekly ?? closedWindow(),
    extra,
    models: [],
  };
}

function kimiCredentialsDir(env: Record<string, string | undefined>, configDir?: string): string {
  const home = (env.KIMI_CODE_HOME && env.KIMI_CODE_HOME.trim()) || configDir || join(env.HOME || homedir(), ".kimi-code");
  return join(home, "credentials");
}

function kimiTokenFilePath(env: Record<string, string | undefined>, configDir?: string): string | null {
  const dir = kimiCredentialsDir(env, configDir);
  const primary = join(dir, "kimi-code.json");
  if (existsSync(primary)) return primary;
  try {
    const alt = readdirSync(dir).filter((n) => /^kimi-code(?:-env-[0-9a-f]+)?\.json$/.test(n)).sort()[0];
    return alt ? join(dir, alt) : primary;
  } catch {
    return primary;
  }
}

function credentialFromJson(record: Record<string, unknown> | null, path: string, now: number): PlanCredential {
  if (!record) return { token: null, accountId: null, expired: false };
  const token = typeof record.access_token === "string" && record.access_token.trim() ? record.access_token : null;
  const refreshToken = typeof record.refresh_token === "string" && record.refresh_token.trim() ? record.refresh_token : null;
  const rawExp = record.expires_at;
  const expSec = typeof rawExp === "number" && Number.isFinite(rawExp) ? (rawExp > 1e12 ? rawExp / 1000 : rawExp) : null;
  const expired = expSec !== null ? expSec * 1000 - 30_000 <= now : false;
  return { token, accountId: null, expired, refreshToken, credentialPath: path };
}

export function readKimiPlanCredential(
  env: NodeJS.ProcessEnv,
  readText: (path: string) => string | null,
  now: number,
  configDir?: string,
): PlanCredential {
  const path = kimiTokenFilePath(env, configDir);
  if (!path) return { token: null, accountId: null, expired: false };
  let text = readText(path);
  if (text === null && path.endsWith("kimi-code.json")) {
    try {
      const dir = kimiCredentialsDir(env, configDir);
      const alt = readdirSync(dir).filter((n) => /^kimi-code(?:-env-[0-9a-f]+)?\.json$/.test(n)).sort()[0];
      if (alt) return credentialFromJson(parseJsonSafe(readText(join(dir, alt))), join(dir, alt), now);
    } catch { /* unreadable dir */ }
  }
  return credentialFromJson(parseJsonSafe(text), path, now);
}

function parseJsonSafe(text: string | null): Record<string, unknown> | null {
  if (!text) return null;
  try {
    return asRecord(JSON.parse(text) as unknown);
  } catch {
    return null;
  }
}

/** Appends the local signed-in Kimi CLI account when no Kimi instance account already covers it. */
export function appendLocalKimiAccount(
  accounts: PlanAccount[],
  env: NodeJS.ProcessEnv = process.env,
  fileExists: (path: string) => boolean = existsSync,
): PlanAccount[] {
  if (accounts.some((a) => a.driver === "kimi")) return accounts;
  const path = kimiTokenFilePath(env);
  if (!path || !fileExists(path)) return accounts;
  return [...accounts, { id: "kimi-local", name: "Kimi Code", driver: "kimi", environment: {} }];
}

function kimiRow(account: PlanAccount, ok: boolean, windows: PlanWindows | null, error: string | null): PlanProviderRow {
  return {
    id: account.id,
    name: account.name,
    driver: account.driver,
    ok,
    error,
    plan: windows?.plan ?? null,
    fiveHour: windows?.fiveHour ?? closedWindow(),
    weekly: windows?.weekly ?? closedWindow(),
    extra: windows?.extra ?? [],
    models: windows?.models ?? [],
  };
}

async function postKimiRefresh(account: PlanAccount, refreshToken: string, deps: PlanUsageDeps): Promise<Record<string, unknown> | null> {
  const oauthBase = (
    account.environment.KIMI_CODE_OAUTH_HOST || account.environment.KIMI_OAUTH_HOST || KIMI_DEFAULT_OAUTH_BASE
  ).replace(/\/+$/, "");
  const body = new URLSearchParams({
    grant_type: "refresh_token",
    refresh_token: refreshToken,
    client_id: KIMI_CODE_CLIENT_ID,
  }).toString();
  const timeoutMs = deps.timeoutMs ?? KIMI_TIMEOUT_MS;
  try {
    const res = await deps.fetch(`${oauthBase}/api/oauth/token`, {
      method: "POST",
      headers: { "Content-Type": "application/x-www-form-urlencoded", Accept: "application/json" },
      body,
      signal: AbortSignal.timeout(timeoutMs),
    });
    if (!res.ok) return null;
    const parsed = parseJsonSafe(await res.text());
    return parsed && typeof parsed.access_token === "string" && parsed.access_token.trim() ? parsed : null;
  } catch {
    return null;
  }
}

async function persistKimiRefresh(path: string | null | undefined, prevRefresh: string, data: Record<string, unknown>): Promise<void> {
  if (!path) return;
  try {
    const current = parseJsonSafe(readFileSync(path, "utf8")) ?? {};
    const nowSec = Math.floor(Date.now() / 1000);
    const expiresIn = typeof data.expires_in === "number" && Number.isFinite(data.expires_in) ? data.expires_in : 900;
    const next = {
      ...current,
      access_token: data.access_token,
      refresh_token: typeof data.refresh_token === "string" && data.refresh_token.trim() ? data.refresh_token : prevRefresh,
      expires_in: expiresIn,
      expires_at: nowSec + expiresIn,
    };
    const tmp = `${path}.tmp-${process.pid}`;
    writeFileSync(tmp, JSON.stringify(next, null, 2), { mode: 0o600 });
    renameSync(tmp, path);
  } catch { /* in-memory token still serves this report read */ }
}

async function refreshKimiToken(account: PlanAccount, credential: PlanCredential, deps: PlanUsageDeps): Promise<string | null> {
  const refreshToken = credential.refreshToken;
  if (!refreshToken) return null;
  const data = await postKimiRefresh(account, refreshToken, deps);
  if (!data) return null;
  await persistKimiRefresh(credential.credentialPath, refreshToken, data);
  return typeof data.access_token === "string" ? data.access_token : null;
}

async function getKimiUsages(account: PlanAccount, token: string, deps: PlanUsageDeps) {
  const base = (account.environment.KIMI_CODE_BASE_URL || KIMI_DEFAULT_USAGE_BASE).replace(/\/+$/, "");
  const timeoutMs = deps.timeoutMs ?? KIMI_TIMEOUT_MS;
  try {
    const res = await deps.fetch(`${base}/usages`, {
      headers: { Authorization: `Bearer ${token}`, Accept: "application/json", "User-Agent": "kimi-code/2.11.0" },
      signal: AbortSignal.timeout(timeoutMs),
    });
    let text = "";
    try {
      text = await res.text();
    } catch { /* empty body */ }
    return { status: res.status, ok: res.ok, body: parseJsonSafe(text) };
  } catch {
    return { status: 0, ok: false, body: null as Record<string, unknown> | null };
  }
}

export async function fetchKimiPlanUsage(
  account: PlanAccount,
  credential: PlanCredential,
  deps: PlanUsageDeps,
): Promise<PlanProviderRow> {
  let token: string | null = null;
  let refreshed = false;
  if (credential.expired || !credential.token) {
    token = await refreshKimiToken(account, credential, deps);
    refreshed = true;
  } else {
    token = credential.token;
  }
  if (!token) return kimiRow(account, false, null, "Sign in again in Kimi Code");

  let result = await getKimiUsages(account, token, deps);
  if ((result.status === 401 || result.status === 403) && !refreshed) {
    const fresh = await refreshKimiToken(account, credential, deps);
    if (fresh) {
      token = fresh;
      result = await getKimiUsages(account, token, deps);
    }
  }
  if (result.status === 401 || result.status === 403) return kimiRow(account, false, null, "Sign in again in Kimi Code");
  if (!result.ok || !result.body) {
    const unreachable = result.status === 0 || result.status >= 500;
    return kimiRow(account, false, null, unreachable ? "Could not reach Kimi Code" : "Kimi Code returned an unexpected usage response");
  }
  return kimiRow(account, true, parseKimiUsage(result.body), null);
}

