import { createHash } from "node:crypto";

const MIN_DEDUP_CHARS = 320;

function blockHash(text: string): string {
  return createHash("sha256").update(text.trim()).digest("hex").slice(0, 16);
}

/**
 * L1 Context Deduplication:
 * Walks transcript entries from newest to oldest. When an identical large
 * message/tool output (> 320 chars) appeared in a newer turn, the older
 * duplicate is collapsed to a 1-line marker while preserving turn order.
 */
export function dedupTranscriptEntries<T extends { role: "user" | "assistant"; text: string }>(
  entries: readonly T[],
): { entries: T[]; dedupHits: number; savedChars: number } {
  const seenAtIndex = new Map<string, number>();
  const reversed = [...entries].reverse();
  let dedupHits = 0;
  let savedChars = 0;

  const processedReversed = reversed.map((entry, revIdx) => {
    const origIdx = entries.length - 1 - revIdx;
    const trimmed = entry.text.trim();
    if (trimmed.length < MIN_DEDUP_CHARS) return entry;
    const h = blockHash(trimmed);
    const newerIdx = seenAtIndex.get(h);
    if (newerIdx !== undefined) {
      const marker = `[dedup: identical ${entry.role} payload kept in newer turn #${newerIdx + 1}, omitted ${trimmed.length} chars]`;
      dedupHits += 1;
      savedChars += Math.max(0, trimmed.length - marker.length);
      return { ...entry, text: marker };
    }
    seenAtIndex.set(h, origIdx);
    return entry;
  });

  return {
    entries: processedReversed.reverse(),
    dedupHits,
    savedChars,
  };
}
