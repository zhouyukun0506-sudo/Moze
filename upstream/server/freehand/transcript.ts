import { existsSync, mkdirSync, readFileSync, rmSync } from "node:fs";
import { dirname, join } from "node:path";
import { writeFileAtomic } from "../atomic.ts";
import { redactSecretsInText } from "../redact.ts";

export interface FreehandMeter {
  turn: number;
  contextTokens: number;
  contextWindow: number;
  usagePercent: number;
  totalCostUsd: number;
  lastElapsedMs: number;
  updatedAt: string;
}

export interface FreehandTranscriptEntry {
  id: string;
  role: "user" | "assistant" | "memory";
  text: string;
  pinned?: boolean;
  editedByModel?: boolean;
  at?: string;
}

export interface FreehandTranscriptDoc {
  version: 1;
  botId: string;
  threadId: string;
  updatedAt: string;
  knownStoreIds: string[];
  meter: FreehandMeter;
  entries: FreehandTranscriptEntry[];
}

export interface FreehandConfig {
  enabled?: boolean;
  minimalPrompt?: boolean;
  editableTranscript?: boolean;
  resourceMeter?: boolean;
  singleBashSurface?: boolean;
}

function safeSegment(value: string): string {
  return value.replace(/[^a-zA-Z0-9._-]/g, "_").slice(0, 96) || "default";
}

export function freehandTranscriptPath(params: {
  dataDir: string;
  botId: string;
  threadId: string;
  cwd?: string | null;
}): string {
  const file = `${safeSegment(params.threadId)}.json`;
  if (params.cwd && params.cwd.trim()) {
    return join(params.cwd.trim(), ".openmausbot", "freehand", file);
  }
  return join(params.dataDir, "freehand", safeSegment(params.botId), file);
}

function emptyDoc(botId: string, threadId: string): FreehandTranscriptDoc {
  const now = new Date().toISOString();
  return {
    version: 1,
    botId,
    threadId,
    updatedAt: now,
    knownStoreIds: [],
    meter: {
      turn: 0,
      contextTokens: 0,
      contextWindow: 128_000,
      usagePercent: 0,
      totalCostUsd: 0,
      lastElapsedMs: 0,
      updatedAt: now,
    },
    entries: [],
  };
}

export function readFreehandTranscript(filePath: string, botId: string, threadId: string): FreehandTranscriptDoc {
  if (!existsSync(filePath)) return emptyDoc(botId, threadId);
  try {
    const raw = JSON.parse(readFileSync(filePath, "utf8")) as Partial<FreehandTranscriptDoc>;
    if (!raw || typeof raw !== "object" || !Array.isArray(raw.entries)) {
      return emptyDoc(botId, threadId);
    }
    const entries: FreehandTranscriptEntry[] = [];
    for (const item of raw.entries) {
      if (!item || typeof item !== "object") continue;
      const role = item.role === "user" || item.role === "assistant" || item.role === "memory" ? item.role : "assistant";
      const text = typeof item.text === "string" ? redactSecretsInText(item.text) : "";
      if (!text.trim()) continue;
      entries.push({
        id: typeof item.id === "string" && item.id.trim() ? item.id.trim() : `fh-${entries.length + 1}`,
        role,
        text,
        ...(item.pinned ? { pinned: true } : {}),
        ...(item.editedByModel ? { editedByModel: true } : {}),
        ...(typeof item.at === "string" ? { at: item.at } : {}),
      });
    }
    const knownStoreIds = Array.isArray(raw.knownStoreIds)
      ? raw.knownStoreIds.filter((id): id is string => typeof id === "string" && id.length > 0)
      : [];
    const meter: FreehandMeter = {
      turn: typeof raw.meter?.turn === "number" && Number.isFinite(raw.meter.turn) ? raw.meter.turn : 0,
      contextTokens: typeof raw.meter?.contextTokens === "number" && Number.isFinite(raw.meter.contextTokens) ? raw.meter.contextTokens : 0,
      contextWindow: typeof raw.meter?.contextWindow === "number" && raw.meter.contextWindow > 0 ? raw.meter.contextWindow : 128_000,
      usagePercent: typeof raw.meter?.usagePercent === "number" && Number.isFinite(raw.meter.usagePercent) ? raw.meter.usagePercent : 0,
      totalCostUsd: typeof raw.meter?.totalCostUsd === "number" && Number.isFinite(raw.meter.totalCostUsd) ? raw.meter.totalCostUsd : 0,
      lastElapsedMs: typeof raw.meter?.lastElapsedMs === "number" && Number.isFinite(raw.meter.lastElapsedMs) ? raw.meter.lastElapsedMs : 0,
      updatedAt: typeof raw.meter?.updatedAt === "string" ? raw.meter.updatedAt : new Date().toISOString(),
    };
    return {
      version: 1,
      botId,
      threadId,
      updatedAt: typeof raw.updatedAt === "string" ? raw.updatedAt : new Date().toISOString(),
      knownStoreIds,
      meter,
      entries,
    };
  } catch {
    return emptyDoc(botId, threadId);
  }
}

export function writeFreehandTranscript(filePath: string, doc: FreehandTranscriptDoc): void {
  mkdirSync(dirname(filePath), { recursive: true });
  writeFileAtomic(filePath, `${JSON.stringify(doc, null, 2)}\n`);
}

/**
 * Bidirectionally syncs OpenMausBot's store replay entries with the model-editable
 * `freehand-transcript.json`.
 * - Existing entries keep whatever edits/condensing/pruning the model performed.
 * - New store entries (not in `knownStoreIds`) are appended with secrets redacted.
 * - Returns the curated transcript in OpenMausBot's `{ role, text }` wire format.
 */
export function syncFreehandTranscript(params: {
  filePath: string;
  botId: string;
  threadId: string;
  storeEntries: ReadonlyArray<{ id: string; role: "user" | "assistant"; text: string }>;
}): {
  doc: FreehandTranscriptDoc;
  transcript: Array<{ role: "user" | "assistant"; text: string }>;
  appended: number;
} {
  const doc = readFreehandTranscript(params.filePath, params.botId, params.threadId);
  const known = new Set(doc.knownStoreIds);
  let appended = 0;
  for (const entry of params.storeEntries) {
    if (!entry.id || known.has(entry.id)) continue;
    known.add(entry.id);
    const cleaned = redactSecretsInText(entry.text);
    if (!cleaned.trim()) continue;
    doc.entries.push({
      id: entry.id,
      role: entry.role,
      text: cleaned,
      at: new Date().toISOString(),
    });
    appended += 1;
  }
  if (appended > 0 || !existsSync(params.filePath)) {
    doc.knownStoreIds = [...known];
    doc.updatedAt = new Date().toISOString();
    writeFreehandTranscript(params.filePath, doc);
  }
  const transcript: Array<{ role: "user" | "assistant"; text: string }> = doc.entries.map((entry) => ({
    role: entry.role === "user" ? "user" : "assistant",
    text: entry.role === "memory" ? `[freehand-memory] ${entry.text}` : entry.text,
  }));
  return { doc, transcript, appended };
}

export function recordFreehandTurnResult(params: {
  filePath: string;
  botId: string;
  threadId: string;
  userMessageId?: string;
  userText?: string;
  assistantMessageId?: string;
  assistantText?: string;
  contextTokens?: number;
  contextWindow?: number;
  costUsd?: number;
  elapsedMs?: number;
}): FreehandTranscriptDoc {
  const doc = readFreehandTranscript(params.filePath, params.botId, params.threadId);
  const known = new Set(doc.knownStoreIds);
  if (params.userMessageId && !known.has(params.userMessageId)) {
    known.add(params.userMessageId);
    const cleanedUser = params.userText ? redactSecretsInText(params.userText) : "";
    if (cleanedUser.trim()) {
      doc.entries.push({
        id: params.userMessageId,
        role: "user",
        text: cleanedUser,
        at: new Date().toISOString(),
      });
    }
  }
  if (params.assistantMessageId && !known.has(params.assistantMessageId)) {
    known.add(params.assistantMessageId);
    const cleaned = params.assistantText ? redactSecretsInText(params.assistantText) : "";
    if (cleaned.trim()) {
      doc.entries.push({
        id: params.assistantMessageId,
        role: "assistant",
        text: cleaned,
        at: new Date().toISOString(),
      });
    }
  }
  const window = params.contextWindow && params.contextWindow > 0 ? params.contextWindow : doc.meter.contextWindow || 128_000;
  const approxTokens = doc.entries.reduce((sum, e) => sum + Math.ceil(Buffer.byteLength(e.text) / 4), 0);
  const contextTokens = typeof params.contextTokens === "number" && params.contextTokens > 0
    ? params.contextTokens
    : approxTokens;
  const usagePercent = Math.min(100, Math.round((contextTokens / window) * 1000) / 10);
  const now = new Date().toISOString();
  doc.knownStoreIds = [...known];
  doc.updatedAt = now;
  doc.meter = {
    turn: doc.meter.turn + 1,
    contextTokens,
    contextWindow: window,
    usagePercent,
    totalCostUsd: Math.round((doc.meter.totalCostUsd + (params.costUsd ?? 0)) * 100_000) / 100_000,
    lastElapsedMs: typeof params.elapsedMs === "number" && params.elapsedMs >= 0 ? Math.round(params.elapsedMs) : doc.meter.lastElapsedMs,
    updatedAt: now,
  };
  writeFreehandTranscript(params.filePath, doc);
  return doc;
}

export function resetFreehandTranscript(filePath: string): boolean {
  if (!existsSync(filePath)) return false;
  rmSync(filePath, { force: true });
  return true;
}
