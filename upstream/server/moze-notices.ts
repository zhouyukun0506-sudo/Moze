import { createHash } from "node:crypto";
import { readFileSync } from "node:fs";
import { z } from "zod";
import { writeFileAtomic } from "./atomic.ts";

const scope = z.string().regex(/^[\w-]{1,160}$/);
const entry = z.object({
  id: z.string().regex(/^[0-9a-f]{64}$/),
  botId: scope,
  threadId: scope,
  success: z.boolean(),
  at: z.number().int().positive(),
  read: z.boolean(),
}).strict();
const limit = 256;
const journal = z.object({ version: z.literal(1), entries: z.array(entry).max(limit) }).strict();
// Scope-only gap markers survive restarts and never contain chat text or ids.
const gap = z.object({ botId: scope, threadId: scope }).strict();
const gapsSchema = z.array(gap).max(limit);
type Notice = z.infer<typeof entry>;
type Gap = z.infer<typeof gap>;
const gapKey = (g: { botId: string; threadId: string }) => JSON.stringify([g.botId, g.threadId]);

// Single-host, synchronous writes, in a file separate from user-editable policy
// revisions. No content, bearer credentials, run IDs or commands are persisted.
// Reading after restart only returns pending cards; it cannot redispatch a turn.
export class MozeNotices {
  private readonly file: string;
  private readonly gapFile: string;
  constructor(file: string) {
    this.file = file;
    this.gapFile = file + ".gaps";
  }

  private read(): Notice[] {
    try {
      return journal.parse(JSON.parse(readFileSync(this.file, "utf8"))).entries;
    } catch (error) {
      if ((error as NodeJS.ErrnoException).code === "ENOENT") return [];
      throw error; // Never overwrite an unreadable or newer-format journal.
    }
  }

  private save(entries: Notice[]) {
    writeFileAtomic(this.file, JSON.stringify({ version: 1, entries }), { mode: 0o600 });
  }

  private readGaps(): Gap[] {
    try {
      return gapsSchema.parse(JSON.parse(readFileSync(this.gapFile, "utf8")));
    } catch (error) {
      if ((error as NodeJS.ErrnoException).code === "ENOENT") return [];
      throw error; // Never overwrite an unreadable or newer-format marker file.
    }
  }

  private saveGaps(gaps: Gap[]) {
    writeFileAtomic(this.gapFile, JSON.stringify(gaps.slice(-limit)), { mode: 0o600 });
  }

  private addGap(gaps: Gap[], botId: string, threadId: string): Gap[] {
    const key = JSON.stringify([botId, threadId]);
    const next = gaps.filter((row) => gapKey(row) !== key);
    next.push({ botId, threadId });
    // Bound deletion markers too: the oldest scope warning is dropped first.
    return next.slice(-limit);
  }

  record(botId: string, threadId: string, turnId: string, success: boolean) {
    const id = createHash("sha256").update(JSON.stringify([botId, threadId, turnId])).digest("hex");
    const rows = this.read();
    if (rows.some((row) => row.id === id)) return false;
    const notice = entry.parse({ id, botId, threadId, success, at: Date.now(), read: false });
    const all = [notice, ...rows];
    const evictedUnread = all.slice(limit).filter((row) => !row.read);
    if (evictedUnread.length) {
      try {
        let gaps = this.readGaps();
        for (const row of evictedUnread) gaps = this.addGap(gaps, row.botId, row.threadId);
        this.saveGaps(gaps);
      } catch {
        // An unreadable marker file stays untouched; the bounded journal still saves.
      }
    }
    this.save(all.slice(0, limit));
    return true;
  }

  scopeKeys(): Set<string> {
    try {
      return new Set(this.read().filter(n => !n.read).map(n => JSON.stringify([n.botId,n.threadId])));
    } catch { return new Set(); }
  }

  pending(tasks: { botId: string; threadId: string }[]) {
    try {
      const allowed = new Set(tasks.map((t) => JSON.stringify([t.botId, t.threadId])));
      return this.read().filter((n) => !n.read && allowed.has(JSON.stringify([n.botId, n.threadId])));
    } catch {
      return null;
    }
  }

  hasGap(): boolean {
    try {
      return this.readGaps().length > 0;
    } catch {
      return true; // Fail closed: an unreadable marker cannot prove nothing was lost.
    }
  }

  matchTurn(botId: string, threadId: string, id: string) {
    const n = this.read().find(row => row.botId === botId && row.threadId === threadId && row.id === id);
    if (n) return (turn: string, success: boolean) => n.success === success &&
      createHash("sha256").update(JSON.stringify([botId, threadId, turn])).digest("hex") === id;
  }

  markRead(botId: string, threadId: string, id: string) {
    const rows = this.read();
    const found = rows.find((n) => n.botId === botId && n.threadId === threadId && n.id === id);
    if (!found) return false;
    if (!found.read) {
      found.read = true;
      this.save(rows);
    }
    // Once the scope has no unread cards left, its lost-card warning is acknowledged
    // too; otherwise markers would pile up forever.
    try {
      if (!rows.some((n) => !n.read && n.botId === botId && n.threadId === threadId)) {
        const gaps = this.readGaps();
        const next = gaps.filter((row) => row.botId !== botId || row.threadId !== threadId);
        if (next.length !== gaps.length) this.saveGaps(next);
      }
    } catch {
      // Never fail acknowledging a card because its optional gap marker is unreadable.
    }
    return true;
  }
}
