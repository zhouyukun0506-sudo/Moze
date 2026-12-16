import { existsSync, readFileSync } from "node:fs";
import { homedir } from "node:os";
import { dirname, join } from "node:path";
import { fileURLToPath } from "node:url";
import type { ModelPrice, PriceList, PricedTurn } from "./prices.ts";
import { antigravityRateModel } from "./drivers/antigravity-models.ts";
import { codexTierOf } from "./drivers/codex-tier.ts";
import { SNAPSHOT_FILE } from "./model-catalog/catalog.ts";
import { unpackCatalog, type CatalogProviders } from "./model-catalog/trim.ts";
import { currentPrices } from "./model-manifest/manifest.ts";
import { billableFor } from "./prices.ts";

let catalogCache: CatalogProviders | null | undefined;

function readCatalogProviders(): CatalogProviders | null {
  if (catalogCache !== undefined) return catalogCache;
  const here = dirname(fileURLToPath(import.meta.url));
  const candidates = [
    join(process.env.XDG_CACHE_HOME || join(homedir(), ".cache"), "opencode", "models.json"),
    join(here, "model-catalog", SNAPSHOT_FILE),
    join(here, SNAPSHOT_FILE),
  ];
  const merged: CatalogProviders = {};
  for (const path of candidates) {
    if (!existsSync(path)) continue;
    try {
      const raw = JSON.parse(readFileSync(path, "utf8")) as { providers?: unknown } | Record<string, unknown>;
      const source = raw && typeof raw === "object" && "providers" in raw && raw.providers
        ? unpackCatalog(raw.providers)
        : raw;
      if (!source || typeof source !== "object") continue;
      for (const [providerId, provider] of Object.entries(source as Record<string, unknown>)) {
        if (merged[providerId] || !provider || typeof provider !== "object") continue;
        merged[providerId] = provider as CatalogProviders[string];
      }
    } catch {
    }
  }
  catalogCache = Object.keys(merged).length ? merged : null;
  return catalogCache;
}

function openCodeCatalogPriceFor(model: string): ModelPrice | null {
  const slash = model.indexOf("/");
  if (slash <= 0 || slash >= model.length - 1) return null;
  const providerId = model.slice(0, slash).trim();
  const modelId = model.slice(slash + 1).trim();
  const providers = readCatalogProviders();
  const entry = providers?.[providerId]?.models?.[modelId] as { cost?: Record<string, unknown> } | undefined;
  const cost = entry?.cost;
  if (!cost || typeof cost.input !== "number" || typeof cost.output !== "number") return null;
  if (!Number.isFinite(cost.input) || !Number.isFinite(cost.output) || cost.input < 0 || cost.output < 0) return null;
  const cached = typeof cost.cache_read === "number" && Number.isFinite(cost.cache_read) && cost.cache_read >= 0
    ? cost.cache_read
    : undefined;
  return {
    inputPerMillion: cost.input,
    outputPerMillion: cost.output,
    ...(cached !== undefined ? { cachedInputPerMillion: cached } : {}),
  };
}

export interface ListPrice extends ModelPrice {
  asOf: string;
  source: string;
  changes?: ReadonlyArray<ModelPrice & { from: string }>;
}

export function listPrices(): Readonly<Record<string, ListPrice>> {
  return currentPrices().prices;
}

export function listPriceFor(model: string, at: Date = new Date()): ModelPrice | null {
  const { prices, aliases } = currentPrices();
  const key = model.trim().toLowerCase();
  const entry = prices[aliases.get(key) ?? key];
  if (!entry) return null;
  const day = at.toISOString().slice(0, 10);
  const change = entry.changes?.filter((candidate) => candidate.from <= day).at(-1);
  const current = change ?? entry;
  return {
    inputPerMillion: current.inputPerMillion,
    outputPerMillion: current.outputPerMillion,
    ...(current.cachedInputPerMillion !== undefined ? { cachedInputPerMillion: current.cachedInputPerMillion } : {}),
  };
}

export type CostSource = "reported" | "estimated";

export function estimatePriceFor(turn: Pick<PricedTurn, "driverKind" | "model">, operatorPrices: PriceList | null, at: Date = new Date()): ModelPrice | null {
  // A Codex Fast row (`gpt-5.5+priority`) costs what its base model costs; the usage row keeps the full id.
  const model = turn.driverKind === "codex" ? codexTierOf(turn.model)?.model ?? turn.model
    : turn.driverKind === "antigravityAgent" ? antigravityRateModel(turn.model) : turn.model;
  return operatorPrices?.[`${turn.driverKind}/${turn.model}`] ?? operatorPrices?.[turn.model] ??
    operatorPrices?.[`${turn.driverKind}/${model}`] ?? operatorPrices?.[model] ??
    listPriceFor(model, at) ??
    (turn.driverKind === "opencodeGo" ? openCodeCatalogPriceFor(model) : null) ??
    operatorPrices?.default ?? null;
}

export function ledgerCost(
  turn: PricedTurn & { costUsd: number | null | undefined },
  operatorPrices: PriceList | null,
  at: Date = new Date(),
): { costUsd: number | null; costSource?: CostSource } {
  if (typeof turn.costUsd === "number" && Number.isFinite(turn.costUsd) && turn.costUsd >= 0) {
    return { costUsd: turn.costUsd, costSource: "reported" };
  }
  const unit = estimatePriceFor(turn, operatorPrices, at);
  if (!unit) return { costUsd: null };
  return { costUsd: billableFor(turn, { [turn.model]: unit }), costSource: "estimated" };
}
