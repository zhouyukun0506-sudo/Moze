import { existsSync, mkdirSync, readFileSync } from "node:fs";
import { dirname, join } from "node:path";
import { writeFileAtomic } from "../atomic.ts";
import { PASS, type RouteHandler } from "../routes/table.ts";

export interface ContextSavingsStats {
  version: 1;
  turnsOptimized: number;
  blobsCreated: number;
  blobSavedChars: number;
  dedupHits: number;
  dedupSavedChars: number;
  promptBytesSaved: number;
  superBrainInterventions: number;
  updatedAt: string;
}

function statsPath(dataDir: string): string {
  return join(dataDir, "context-savings.json");
}

function emptyStats(): ContextSavingsStats {
  return {
    version: 1,
    turnsOptimized: 0,
    blobsCreated: 0,
    blobSavedChars: 0,
    dedupHits: 0,
    dedupSavedChars: 0,
    promptBytesSaved: 0,
    superBrainInterventions: 0,
    updatedAt: new Date().toISOString(),
  };
}

export class ContextSavingsLedger {
  private stats: ContextSavingsStats;
  private readonly filePath: string;
  private dirty = false;

  constructor(dataDir: string) {
    this.filePath = statsPath(dataDir);
    this.stats = this.load();
  }

  private load(): ContextSavingsStats {
    if (!existsSync(this.filePath)) return emptyStats();
    try {
      const raw = JSON.parse(readFileSync(this.filePath, "utf8")) as Partial<ContextSavingsStats>;
      if (!raw || typeof raw !== "object") return emptyStats();
      return {
        version: 1,
        turnsOptimized: Number(raw.turnsOptimized) || 0,
        blobsCreated: Number(raw.blobsCreated) || 0,
        blobSavedChars: Number(raw.blobSavedChars) || 0,
        dedupHits: Number(raw.dedupHits) || 0,
        dedupSavedChars: Number(raw.dedupSavedChars) || 0,
        promptBytesSaved: Number(raw.promptBytesSaved) || 0,
        superBrainInterventions: Number(raw.superBrainInterventions) || 0,
        updatedAt: typeof raw.updatedAt === "string" ? raw.updatedAt : new Date().toISOString(),
      };
    } catch {
      return emptyStats();
    }
  }

  recordTurn(delta: {
    blobsCreated?: number;
    blobSavedChars?: number;
    dedupHits?: number;
    dedupSavedChars?: number;
    promptBytesSaved?: number;
    superBrainIntervention?: boolean;
  }): void {
    this.stats.turnsOptimized += 1;
    this.stats.blobsCreated += delta.blobsCreated ?? 0;
    this.stats.blobSavedChars += delta.blobSavedChars ?? 0;
    this.stats.dedupHits += delta.dedupHits ?? 0;
    this.stats.dedupSavedChars += delta.dedupSavedChars ?? 0;
    this.stats.promptBytesSaved += delta.promptBytesSaved ?? 0;
    if (delta.superBrainIntervention) this.stats.superBrainInterventions += 1;
    this.stats.updatedAt = new Date().toISOString();
    this.dirty = true;
    this.flush();
  }

  flush(): void {
    if (!this.dirty) return;
    mkdirSync(dirname(this.filePath), { recursive: true });
    writeFileAtomic(this.filePath, `${JSON.stringify(this.stats, null, 2)}\n`);
    this.dirty = false;
  }

  snapshot(): ContextSavingsStats & { approxSavedTokens: number } {
    const totalChars = this.stats.blobSavedChars + this.stats.dedupSavedChars + this.stats.promptBytesSaved;
    return {
      ...this.stats,
      approxSavedTokens: Math.round(totalChars / 4),
    };
  }
}

export function createContextEngineRoutes(deps: {
  ledger: ContextSavingsLedger;
  config: () => {
    promptMode?: string;
    toolOutputInlineMaxChars?: number;
    dedupRepeatedToolReads?: boolean;
    intentToolGating?: boolean;
  } | undefined;
}): RouteHandler {
  return async ({ res, path, method, json }) => {
    if (method === "GET" && path === "/api/context-engine/status") {
      const cfg = deps.config();
      return json(res, 200, {
        config: {
          promptMode: cfg?.promptMode ?? "balanced",
          toolOutputInlineMaxChars: cfg?.toolOutputInlineMaxChars ?? 4000,
          dedupRepeatedToolReads: cfg?.dedupRepeatedToolReads !== false,
          intentToolGating: cfg?.intentToolGating !== false,
        },
        savings: deps.ledger.snapshot(),
      });
    }
    return PASS;
  };
}
