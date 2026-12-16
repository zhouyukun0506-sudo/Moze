import { createHash } from "node:crypto";
import { existsSync, mkdirSync } from "node:fs";
import { join } from "node:path";
import { writeFileAtomic } from "../atomic.ts";
import { redactSecretsInText } from "../redact.ts";

export interface BlobExternalizeResult {
  text: string;
  externalized: boolean;
  blobPath?: string;
  savedChars: number;
}

export function blobStorageDir(dataDir: string, cwd?: string | null): string {
  if (cwd && cwd.trim()) return join(cwd.trim(), ".openmausbot", "context-blobs");
  return join(dataDir, "context-blobs");
}

/**
 * L2 Artifact Pointer Store:
 * Writes oversized payloads (> maxInlineChars) once to disk keyed by SHA-256
 * and returns a compact pointer card with head/tail previews + line-range slice
 * instructions so the model reads only what it actually needs.
 */
export function externalizeLargeText(params: {
  dataDir: string;
  cwd?: string | null;
  text: string;
  maxInlineChars: number;
  label?: string;
}): BlobExternalizeResult {
  const cleaned = redactSecretsInText(params.text);
  const limit = Math.max(400, params.maxInlineChars);
  if (cleaned.length <= limit) {
    return { text: cleaned, externalized: false, savedChars: 0 };
  }

  const hash = createHash("sha256").update(cleaned).digest("hex").slice(0, 12);
  const dir = blobStorageDir(params.dataDir, params.cwd);
  const filePath = join(dir, `${hash}.txt`);
  if (!existsSync(filePath)) {
    mkdirSync(dir, { recursive: true });
    writeFileAtomic(filePath, cleaned);
  }

  const lines = cleaned.split("\n");
  const head = cleaned.slice(0, 220).trimEnd();
  const tail = cleaned.slice(-220).trimStart();
  const tag = params.label ? `${params.label} ` : "";
  const pointer = [
    `[l2-blob:${hash} | ${tag}${lines.length} lines, ${cleaned.length} chars | path: ${filePath}]`,
    `Head:\n${head}`,
    `...\nTail:\n${tail}`,
    `Read slice via shell if needed: sed -n '1,120p' "${filePath}"`,
  ].join("\n");

  const savedChars = Math.max(0, cleaned.length - pointer.length);
  return { text: pointer, externalized: true, blobPath: filePath, savedChars };
}

export function applyBlobPointersToTranscript<T extends { role: "user" | "assistant"; text: string }>(
  transcript: readonly T[],
  options: {
    dataDir: string;
    cwd?: string | null;
    maxInlineChars: number;
    preserveRecent?: number;
  },
): { transcript: Array<T>; blobsCreated: number; savedChars: number } {
  const preserveRecent = options.preserveRecent ?? 2;
  const cutoff = Math.max(0, transcript.length - preserveRecent);
  let blobsCreated = 0;
  let savedChars = 0;

  const out = transcript.map((entry, idx) => {
    // Keep the most recent turns inline unless extremely large (3x threshold)
    const limit = idx >= cutoff ? options.maxInlineChars * 3 : options.maxInlineChars;
    if (entry.text.length <= limit) return entry;
    const res = externalizeLargeText({
      dataDir: options.dataDir,
      cwd: options.cwd,
      text: entry.text,
      maxInlineChars: limit,
      label: entry.role,
    });
    if (!res.externalized) return entry;
    blobsCreated += 1;
    savedChars += res.savedChars;
    return { ...entry, text: res.text };
  });

  return { transcript: out, blobsCreated, savedChars };
}
