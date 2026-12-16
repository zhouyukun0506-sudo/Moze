import { randomUUID } from "node:crypto";
import { existsSync, mkdirSync, readFileSync, statSync } from "node:fs";
import { dirname, join } from "node:path";
import { writeFileAtomic } from "./atomic.ts";

export const MULTI_KEY_SECTIONS = [
  "opencodeGo",
  "deepseek",
  "openai",
  "anthropic",
  "openrouter",
  "xai",
  "mistral",
  "cerebras",
  "groq",
  "greenference",
  "modelgo",
  "meta",
  "openaiCompat",
] as const;

export type MultiKeySection = (typeof MULTI_KEY_SECTIONS)[number];
export type KeyPoolStrategy = "manual" | "failover" | "round_robin";
export type KeyHealthStatus = "healthy" | "cooldown" | "error";

export interface ApiKeyProfile {
  id: string;
  label: string;
  key: string;
  baseUrl?: string;
  enabled: boolean;
  createdAt: string;
  updatedAt: string;
  health?: {
    status: KeyHealthStatus;
    cooldownUntil?: number;
    lastError?: string;
    requestCount?: number;
    lastUsedAt?: string;
  };
}

export interface ProviderKeyBucket {
  activeId?: string;
  strategy?: KeyPoolStrategy;
  rrIndex?: number;
  keys: ApiKeyProfile[];
}

export type ApiKeyVaultDoc = {
  version: 1;
  providers: Partial<Record<MultiKeySection, ProviderKeyBucket>>;
};

export interface MaskedApiKeyProfile {
  id: string;
  label: string;
  maskedKey: string;
  baseUrl?: string;
  enabled: boolean;
  active: boolean;
  status: KeyHealthStatus;
  cooldownRemainingSec?: number;
  lastError?: string;
  requestCount: number;
  createdAt: string;
  updatedAt: string;
}

export function isMultiKeySection(value: string): value is MultiKeySection {
  return (MULTI_KEY_SECTIONS as readonly string[]).includes(value);
}

export function isKeyPoolStrategy(value: unknown): value is KeyPoolStrategy {
  return value === "manual" || value === "failover" || value === "round_robin";
}

export function maskApiKey(key: string): string {
  const trimmed = key.trim();
  if (!trimmed) return "";
  if (trimmed.length <= 8) return "••••••••";
  return `${trimmed.slice(0, 4)}••••${trimmed.slice(-4)}`;
}

export function vaultFilePath(dataDir: string): string {
  return join(dataDir, "api-key-vault.json");
}

const vaultCache = new Map<string, { stamp: string; doc: ApiKeyVaultDoc }>();

function parseVaultRaw(raw: Partial<ApiKeyVaultDoc>): ApiKeyVaultDoc {
  if (!raw || typeof raw !== "object" || !raw.providers || typeof raw.providers !== "object") {
    return { version: 1, providers: {} };
  }
  const providers: Partial<Record<MultiKeySection, ProviderKeyBucket>> = {};
  for (const section of MULTI_KEY_SECTIONS) {
    const bucket = (raw.providers as Record<string, unknown>)[section] as Partial<ProviderKeyBucket> | undefined;
    if (!bucket || typeof bucket !== "object" || !Array.isArray(bucket.keys)) continue;
    const keys: ApiKeyProfile[] = [];
    for (const item of bucket.keys) {
      if (!item || typeof item !== "object") continue;
      const key = typeof item.key === "string" ? item.key.trim() : "";
      if (!key) continue;
      const healthRaw = item.health && typeof item.health === "object" ? item.health : undefined;
      const status: KeyHealthStatus = healthRaw?.status === "cooldown" || healthRaw?.status === "error" ? healthRaw.status : "healthy";
      keys.push({
        id: typeof item.id === "string" && item.id.trim() ? item.id.trim() : randomUUID(),
        label: typeof item.label === "string" && item.label.trim() ? item.label.trim().slice(0, 64) : "Key",
        key,
        ...(typeof item.baseUrl === "string" && item.baseUrl.trim() ? { baseUrl: item.baseUrl.trim() } : {}),
        enabled: item.enabled !== false,
        createdAt: typeof item.createdAt === "string" ? item.createdAt : new Date().toISOString(),
        updatedAt: typeof item.updatedAt === "string" ? item.updatedAt : new Date().toISOString(),
        ...(healthRaw ? {
          health: {
            status,
            ...(typeof healthRaw.cooldownUntil === "number" ? { cooldownUntil: healthRaw.cooldownUntil } : {}),
            ...(typeof healthRaw.lastError === "string" ? { lastError: healthRaw.lastError } : {}),
            ...(typeof healthRaw.requestCount === "number" ? { requestCount: healthRaw.requestCount } : {}),
            ...(typeof healthRaw.lastUsedAt === "string" ? { lastUsedAt: healthRaw.lastUsedAt } : {}),
          },
        } : {}),
      });
    }
    const activeId = typeof bucket.activeId === "string" && keys.some((k) => k.id === bucket.activeId)
      ? bucket.activeId
      : keys.find((k) => k.enabled)?.id;
    providers[section] = {
      ...(activeId ? { activeId } : {}),
      strategy: isKeyPoolStrategy(bucket.strategy) ? bucket.strategy : "failover",
      ...(typeof bucket.rrIndex === "number" && bucket.rrIndex >= 0 ? { rrIndex: bucket.rrIndex } : {}),
      keys,
    };
  }
  return { version: 1, providers };
}

export function readKeyVault(dataDir: string): ApiKeyVaultDoc {
  const path = vaultFilePath(dataDir);
  if (!existsSync(path)) {
    vaultCache.delete(path);
    return { version: 1, providers: {} };
  }
  try {
    const st = statSync(path);
    const stamp = `${st.mtimeMs}:${st.size}`;
    const hit = vaultCache.get(path);
    if (hit && hit.stamp === stamp) {
      return structuredClone(hit.doc);
    }
    const raw = JSON.parse(readFileSync(path, "utf8")) as Partial<ApiKeyVaultDoc>;
    const doc = parseVaultRaw(raw);
    vaultCache.set(path, { stamp, doc });
    return structuredClone(doc);
  } catch {
    return { version: 1, providers: {} };
  }
}

export function writeKeyVault(dataDir: string, doc: ApiKeyVaultDoc): void {
  const path = vaultFilePath(dataDir);
  mkdirSync(dirname(path), { recursive: true });
  writeFileAtomic(path, `${JSON.stringify(doc, null, 2)}\n`);
  try {
    const st = statSync(path);
    vaultCache.set(path, { stamp: `${st.mtimeMs}:${st.size}`, doc: structuredClone(doc) });
  } catch {
    vaultCache.delete(path);
  }
}

function isProfileAvailable(profile: ApiKeyProfile, now: number): boolean {
  if (!profile.enabled) return false;
  if (!profile.health) return true;
  if (profile.health.status === "error") return false;
  if (profile.health.status === "cooldown" && (profile.health.cooldownUntil ?? 0) > now) return false;
  return true;
}

export function activeKeyForSection(doc: ApiKeyVaultDoc, section: MultiKeySection, now = Date.now()): ApiKeyProfile | undefined {
  const bucket = doc.providers[section];
  if (!bucket || !bucket.keys.length) return undefined;
  const active = bucket.keys.find((k) => k.id === bucket.activeId);
  if (active && isProfileAvailable(active, now)) return active;
  return bucket.keys.find((k) => isProfileAvailable(k, now)) ?? bucket.keys.find((k) => k.enabled);
}

/**
 * Advances / rotates active key according to provider strategy (`manual`, `failover`, `round_robin`).
 * Returns the selected key profile (and whether `activeId` rotated).
 */
export function selectKeyForDispatch(
  dataDir: string,
  section: MultiKeySection,
  now = Date.now(),
): { profile?: ApiKeyProfile; rotated: boolean } {
  const doc = readKeyVault(dataDir);
  const bucket = doc.providers[section];
  if (!bucket || bucket.keys.length === 0) return { rotated: false };

  const strategy = bucket.strategy ?? "failover";
  const available = bucket.keys.filter((k) => isProfileAvailable(k, now));
  const pool = available.length > 0 ? available : bucket.keys.filter((k) => k.enabled);
  if (pool.length === 0) return { rotated: false };

  let chosen = pool.find((k) => k.id === bucket.activeId) ?? pool[0]!;
  let rotated = false;

  if (strategy === "round_robin" && pool.length > 1) {
    const idx = ((bucket.rrIndex ?? 0) % pool.length);
    chosen = pool[idx]!;
    bucket.rrIndex = (idx + 1) % pool.length;
    rotated = chosen.id !== bucket.activeId;
    bucket.activeId = chosen.id;
  } else if (strategy === "failover" && chosen.id !== bucket.activeId) {
    rotated = true;
    bucket.activeId = chosen.id;
  }

  chosen.health = {
    status: "healthy",
    requestCount: (chosen.health?.requestCount ?? 0) + 1,
    lastUsedAt: new Date(now).toISOString(),
  };
  writeKeyVault(dataDir, doc);
  return { profile: chosen, rotated };
}

/** Marks a key in cooldown (e.g. HTTP 429) or error, and fails over to the next healthy key if enabled. */
export function reportKeyFailure(params: {
  dataDir: string;
  section: MultiKeySection;
  keyId: string;
  kind: "rate_limit" | "auth_error";
  error: string;
  cooldownMs?: number;
  now?: number;
}): { nextActive?: ApiKeyProfile } {
  const now = params.now ?? Date.now();
  const doc = readKeyVault(params.dataDir);
  const bucket = doc.providers[params.section];
  if (!bucket) return {};
  const target = bucket.keys.find((k) => k.id === params.keyId);
  if (target) {
    target.health = {
      ...target.health,
      status: params.kind === "rate_limit" ? "cooldown" : "error",
      ...(params.kind === "rate_limit" ? { cooldownUntil: now + (params.cooldownMs ?? 60_000) } : {}),
      lastError: params.error.slice(0, 200),
    };
  }
  const strategy = bucket.strategy ?? "failover";
  let nextActive: ApiKeyProfile | undefined;
  if (strategy !== "manual") {
    nextActive = bucket.keys.find((k) => k.id !== params.keyId && isProfileAvailable(k, now));
    if (nextActive) bucket.activeId = nextActive.id;
  }
  writeKeyVault(params.dataDir, doc);
  return { nextActive };
}

export function maskedVaultSnapshot(
  doc: ApiKeyVaultDoc,
  seedFromConfig?: (section: MultiKeySection) => string | undefined,
  now = Date.now(),
): Record<MultiKeySection, { activeId: string | null; strategy: KeyPoolStrategy; keys: MaskedApiKeyProfile[] }> {
  const out = {} as Record<MultiKeySection, { activeId: string | null; strategy: KeyPoolStrategy; keys: MaskedApiKeyProfile[] }>;
  for (const section of MULTI_KEY_SECTIONS) {
    let bucket = doc.providers[section];
    if ((!bucket || bucket.keys.length === 0) && seedFromConfig) {
      const existing = seedFromConfig(section)?.trim();
      if (existing) {
        const iso = new Date(now).toISOString();
        const id = `seed-${section}`;
        bucket = {
          activeId: id,
          strategy: "failover",
          keys: [{ id, label: "Default", key: existing, enabled: true, createdAt: iso, updatedAt: iso }],
        };
      }
    }
    const active = bucket?.keys.find((k) => k.id === bucket?.activeId && k.enabled) ?? bucket?.keys.find((k) => k.enabled);
    const activeId = active?.id ?? null;
    out[section] = {
      activeId,
      strategy: bucket?.strategy ?? "failover",
      keys: (bucket?.keys ?? []).map((k) => {
        const cooldownUntil = k.health?.cooldownUntil ?? 0;
        const inCooldown = k.health?.status === "cooldown" && cooldownUntil > now;
        const status: KeyHealthStatus = k.health?.status === "error"
          ? "error"
          : inCooldown
            ? "cooldown"
            : "healthy";
        return {
          id: k.id,
          label: k.label,
          maskedKey: maskApiKey(k.key),
          ...(k.baseUrl ? { baseUrl: k.baseUrl } : {}),
          enabled: k.enabled,
          active: k.id === activeId,
          status,
          ...(inCooldown ? { cooldownRemainingSec: Math.ceil((cooldownUntil - now) / 1000) } : {}),
          ...(k.health?.lastError && status !== "healthy" ? { lastError: k.health.lastError } : {}),
          requestCount: k.health?.requestCount ?? 0,
          createdAt: k.createdAt,
          updatedAt: k.updatedAt,
        };
      }),
    };
  }
  return out;
}
