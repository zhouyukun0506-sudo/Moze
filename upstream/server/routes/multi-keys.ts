import { randomUUID } from "node:crypto";
import { z } from "zod";
import { checkProviderKey, type ProviderKeyKind } from "../provider-key-check.ts";
import { PASS, type RouteHandler } from "./table.ts";
import {
  activeKeyForSection,
  isKeyPoolStrategy,
  isMultiKeySection,
  maskedVaultSnapshot,
  readKeyVault,
  writeKeyVault,
  type MultiKeySection,
} from "../multi-keys.ts";

const addKeySchema = z.object({
  label: z.string().trim().min(1).max(64),
  key: z.string().trim().min(1).max(1024),
  baseUrl: z.string().trim().max(512).optional(),
  activate: z.boolean().optional(),
});

const patchKeySchema = z.object({
  label: z.string().trim().min(1).max(64).optional(),
  key: z.string().trim().min(1).max(1024).optional(),
  baseUrl: z.string().trim().max(512).nullable().optional(),
  enabled: z.boolean().optional(),
  activate: z.boolean().optional(),
});

const strategySchema = z.object({
  strategy: z.enum(["manual", "failover", "round_robin"]),
});

const DIRECT_CHECK_KINDS = new Set<string>([
  "anthropic", "openai", "openrouter", "openaiCompat", "xai",
  "mistral", "cerebras", "groq", "greenference", "modelgo", "meta",
]);

async function testStoredKey(section: MultiKeySection, key: string, baseUrl?: string) {
  if (section === "deepseek") {
    return checkProviderKey({ provider: "openaiCompat", url: baseUrl || "https://api.deepseek.com/v1", key });
  }
  if (section === "opencodeGo") {
    const url = baseUrl || "https://opencode.ai/zen/v1";
    return checkProviderKey({ provider: "openaiCompat", url, key });
  }
  if (DIRECT_CHECK_KINDS.has(section)) {
    return checkProviderKey({ provider: section as ProviderKeyKind, key, ...(baseUrl ? { url: baseUrl } : {}) });
  }
  return { ok: false as const, reason: "unexpected" as const };
}

export function createMultiKeyRoutes(deps: {
  dataDir: string;
  configKeyFor: (section: MultiKeySection) => string | undefined;
  applyActiveKey: (section: MultiKeySection, key: string, baseUrl?: string) => void;
}): RouteHandler {
  const ensureSeededBucket = (vault: ReturnType<typeof readKeyVault>, section: MultiKeySection) => {
    const bucket = vault.providers[section] ?? { strategy: "failover" as const, keys: [] };
    if (bucket.keys.length === 0) {
      const seeded = deps.configKeyFor(section)?.trim();
      if (seeded) {
        const now = new Date().toISOString();
        bucket.keys.push({ id: `seed-${section}`, label: "Default", key: seeded, enabled: true, createdAt: now, updatedAt: now });
        bucket.activeId = `seed-${section}`;
      }
    }
    return bucket;
  };

  return async ({ req, res, path, method, json, readBody }) => {
    if (method === "GET" && path === "/api/keys") {
      const vault = readKeyVault(deps.dataDir);
      return json(res, 200, {
        providers: maskedVaultSnapshot(vault, deps.configKeyFor),
      });
    }

    const strategyMatch = path.match(/^\/api\/keys\/([a-zA-Z0-9]+)\/strategy$/);
    if (method === "PATCH" && strategyMatch) {
      const section = strategyMatch[1]!;
      if (!isMultiKeySection(section)) return json(res, 400, { error: `unknown provider section: ${section}` });
      const parsed = strategySchema.safeParse(await readBody(req, 2048));
      if (!parsed.success) return json(res, 400, { error: parsed.error.message });
      const vault = readKeyVault(deps.dataDir);
      const bucket = ensureSeededBucket(vault, section);
      bucket.strategy = isKeyPoolStrategy(parsed.data.strategy) ? parsed.data.strategy : "failover";
      vault.providers[section] = bucket;
      writeKeyVault(deps.dataDir, vault);
      return json(res, 200, {
        ok: true,
        provider: maskedVaultSnapshot(vault, deps.configKeyFor)[section],
      });
    }

    const testMatch = path.match(/^\/api\/keys\/([a-zA-Z0-9]+)\/([a-zA-Z0-9_-]+)\/test$/);
    if (method === "POST" && testMatch) {
      const section = testMatch[1]!;
      const id = testMatch[2]!;
      if (!isMultiKeySection(section)) return json(res, 400, { error: `unknown provider section: ${section}` });
      const vault = readKeyVault(deps.dataDir);
      const bucket = ensureSeededBucket(vault, section);
      const profile = bucket.keys.find((k) => k.id === id);
      if (!profile) return json(res, 404, { error: "key profile not found" });
      const verdict = await testStoredKey(section, profile.key, profile.baseUrl);
      profile.health = {
        ...profile.health,
        status: verdict.ok ? "healthy" : verdict.reason === "rejected" ? "error" : "cooldown",
        ...(verdict.ok ? { lastError: undefined, cooldownUntil: undefined } : { lastError: `${verdict.reason}${verdict.status ? ` (${verdict.status})` : ""}` }),
      };
      vault.providers[section] = bucket;
      writeKeyVault(deps.dataDir, vault);
      return json(res, 200, {
        ok: verdict.ok,
        verdict,
        provider: maskedVaultSnapshot(vault, deps.configKeyFor)[section],
      });
    }

    const addMatch = path.match(/^\/api\/keys\/([a-zA-Z0-9]+)$/);
    if (method === "POST" && addMatch) {
      const section = addMatch[1]!;
      if (!isMultiKeySection(section)) return json(res, 400, { error: `unknown provider section: ${section}` });
      const parsed = addKeySchema.safeParse(await readBody(req, 8192));
      if (!parsed.success) return json(res, 400, { error: parsed.error.message });
      const vault = readKeyVault(deps.dataDir);
      const bucket = ensureSeededBucket(vault, section);
      const now = new Date().toISOString();
      const id = randomUUID();
      const profile = {
        id,
        label: parsed.data.label,
        key: parsed.data.key,
        ...(parsed.data.baseUrl ? { baseUrl: parsed.data.baseUrl } : {}),
        enabled: true,
        createdAt: now,
        updatedAt: now,
      };
      bucket.keys.push(profile);
      if (parsed.data.activate !== false || !bucket.activeId) {
        bucket.activeId = id;
      }
      vault.providers[section] = bucket;
      writeKeyVault(deps.dataDir, vault);
      const active = activeKeyForSection(vault, section);
      deps.applyActiveKey(section, active?.key ?? "", active?.baseUrl);
      return json(res, 201, {
        ok: true,
        id,
        provider: maskedVaultSnapshot(vault, deps.configKeyFor)[section],
      });
    }

    const itemMatch = path.match(/^\/api\/keys\/([a-zA-Z0-9]+)\/([a-zA-Z0-9_-]+)$/);
    if (itemMatch && (method === "PATCH" || method === "DELETE")) {
      const section = itemMatch[1]!;
      const id = itemMatch[2]!;
      if (!isMultiKeySection(section)) return json(res, 400, { error: `unknown provider section: ${section}` });
      const vault = readKeyVault(deps.dataDir);
      const bucket = ensureSeededBucket(vault, section);
      const idx = bucket.keys.findIndex((k) => k.id === id);
      if (idx < 0) return json(res, 404, { error: "key profile not found" });

      if (method === "DELETE") {
        bucket.keys.splice(idx, 1);
        if (bucket.activeId === id) {
          bucket.activeId = bucket.keys.find((k) => k.enabled)?.id;
        }
        vault.providers[section] = bucket;
        writeKeyVault(deps.dataDir, vault);
        const active = activeKeyForSection(vault, section);
        deps.applyActiveKey(section, active?.key ?? "", active?.baseUrl);
        return json(res, 200, {
          ok: true,
          provider: maskedVaultSnapshot(vault, deps.configKeyFor)[section],
        });
      }

      const parsed = patchKeySchema.safeParse(await readBody(req, 8192));
      if (!parsed.success) return json(res, 400, { error: parsed.error.message });
      const current = bucket.keys[idx]!;
      const updated = {
        ...current,
        ...(parsed.data.label !== undefined ? { label: parsed.data.label } : {}),
        ...(parsed.data.key !== undefined ? { key: parsed.data.key, health: { status: "healthy" as const } } : {}),
        ...(parsed.data.baseUrl === null
          ? { baseUrl: undefined }
          : parsed.data.baseUrl !== undefined
            ? { baseUrl: parsed.data.baseUrl || undefined }
            : {}),
        ...(parsed.data.enabled !== undefined ? { enabled: parsed.data.enabled } : {}),
        updatedAt: new Date().toISOString(),
      };
      bucket.keys[idx] = updated;
      if (parsed.data.activate === true) {
        updated.enabled = true;
        bucket.activeId = updated.id;
      } else if (bucket.activeId === updated.id && !updated.enabled) {
        bucket.activeId = bucket.keys.find((k) => k.enabled)?.id;
      }
      vault.providers[section] = bucket;
      writeKeyVault(deps.dataDir, vault);
      const active = activeKeyForSection(vault, section);
      deps.applyActiveKey(section, active?.key ?? "", active?.baseUrl);
      return json(res, 200, {
        ok: true,
        provider: maskedVaultSnapshot(vault, deps.configKeyFor)[section],
      });
    }

    return PASS;
  };
}
