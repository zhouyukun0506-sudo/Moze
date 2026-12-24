// Buffers streamed assistant_text deltas that have not yet landed as a persisted
// `item.completed` row, so a person's Stop keeps the partial answer they already
// saw instead of dropping it on reload or restart.
export class LiveAssistantPartialBuffer {
  readonly #limit: number;
  readonly #entries = new Map<string, { text: string; flushedChars: number }>();

  constructor(limitChars = 240_000) {
    this.#limit = limitChars;
  }

  recordDelta(threadId: string, delta: string): void {
    if (!threadId || !delta) return;
    const cur = this.#entries.get(threadId) ?? { text: '', flushedChars: 0 };
    cur.text += delta;
    if (cur.text.length > this.#limit) {
      const overflow = cur.text.length - this.#limit;
      cur.text = cur.text.slice(overflow);
      cur.flushedChars = Math.max(0, cur.flushedChars - overflow);
    }
    this.#entries.set(threadId, cur);
  }

  /** Marks deltas received up to now as covered by a persisted item.completed row. */
  markCompleted(threadId: string): void {
    const cur = this.#entries.get(threadId);
    if (cur) cur.flushedChars = cur.text.length;
  }

  /** Atomically drains unflushed text so repeated stop events never persist it twice. */
  takeUnflushed(threadId: string): string {
    const cur = this.#entries.get(threadId);
    if (!cur) return '';
    const pending = cur.text.slice(cur.flushedChars);
    cur.flushedChars = cur.text.length;
    return pending.trim().length > 0 ? pending : '';
  }

  clear(threadId: string): void {
    this.#entries.delete(threadId);
  }
}
