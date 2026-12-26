import { DatabaseSync } from "node:sqlite";

export const IUI_BLOCK_KINDS = [
  "agenda",
  "tasks",
  "habit-tracker",
  "meeting-notes",
  "goal-review",
  "doc-review",
  "spreadsheet",
  "file-diff",
  "quiz",
  "flashcards",
  "study-steps",
] as const;

export interface PersistedIuiBlock<TState = unknown> {
  blockId: string;
  kind: string;
  title?: string;
  state: TState;
  revision: number;
  createdAt: number;
  updatedAt: number;
}

export interface SaveIuiBlockInput {
  blockId: string;
  kind?: string;
  state?: unknown;
  data?: unknown;
  title?: string;
  expectedRevision?: number;
}

export type SaveIuiBlockResult =
  | { ok: true; block: PersistedIuiBlock; revision: number }
  | { ok: false; conflict?: true; currentRevision?: number; error?: string };

export interface MeetingActionItem {
  id?: string;
  text?: string;
  title?: string;
  label?: string;
  owner?: string;
  assignee?: string;
  checked?: boolean;
  done?: boolean;
  due?: string;
  dueDate?: string;
  [key: string]: unknown;
}

export interface CommitMeetingActionItemsInput {
  blockId: string;
  ownerFilter?: string | string[];
  items?: MeetingActionItem[];
}

export interface CommitmentRecord {
  id: string;
  blockId: string;
  kind: "todo" | "followup";
  owner: string;
  status: string;
  text: string;
  dueDate: string | null;
  checked: boolean;
  revision: number;
  createdAt: number;
  updatedAt: number;
}

export interface CommitMeetingActionItemsResult {
  ok: true;
  count: number;
  ids: string[];
  records: CommitmentRecord[];
}

interface BlockRow {
  block_id: string;
  kind: string;
  title: string | null;
  state: string;
  revision: number;
  created_at: number;
  updated_at: number;
}

interface CommitmentRow {
  id: string;
  block_id: string;
  kind: string;
  owner: string;
  status: string;
  text: string;
  due_date: string | null;
  checked: number;
  revision: number;
  created_at: number;
  updated_at: number;
}

const ITEM_ARRAY_KEYS = ["actionItems", "action_items", "commitments", "action_items_list", "items", "todos", "tasks"];

function isRecord(value: unknown): value is Record<string, unknown> {
  return Boolean(value) && typeof value === "object" && !Array.isArray(value);
}

function rowToBlock(row: BlockRow): PersistedIuiBlock {
  return {
    blockId: row.block_id,
    kind: row.kind,
    ...(row.title !== null ? { title: row.title } : {}),
    state: JSON.parse(row.state) as unknown,
    revision: Number(row.revision),
    createdAt: Number(row.created_at),
    updatedAt: Number(row.updated_at),
  };
}

function rowToCommitment(row: CommitmentRow): CommitmentRecord {
  return {
    id: row.id,
    blockId: row.block_id,
    kind: row.kind === "todo" ? "todo" : "followup",
    owner: row.owner,
    status: row.status,
    text: row.text,
    dueDate: row.due_date,
    checked: Boolean(row.checked),
    revision: Number(row.revision),
    createdAt: Number(row.created_at),
    updatedAt: Number(row.updated_at),
  };
}

export class IuiPersistence {
  readonly db: DatabaseSync;

  constructor(pathOrOptions: string | { path?: string } = ":memory:") {
    const path = typeof pathOrOptions === "string" ? pathOrOptions : pathOrOptions.path ?? ":memory:";
    this.db = new DatabaseSync(path);
    this.db.exec(`
      CREATE TABLE IF NOT EXISTS iui_blocks (
        block_id TEXT PRIMARY KEY,
        kind TEXT NOT NULL,
        title TEXT,
        state TEXT NOT NULL,
        revision INTEGER NOT NULL,
        created_at INTEGER NOT NULL,
        updated_at INTEGER NOT NULL
      );
      CREATE TABLE IF NOT EXISTS iui_board_pins (
        board_id TEXT NOT NULL,
        block_id TEXT NOT NULL,
        position INTEGER NOT NULL DEFAULT 0,
        pinned_at INTEGER NOT NULL,
        PRIMARY KEY (board_id, block_id)
      );
      CREATE INDEX IF NOT EXISTS iui_board_pins_board_idx ON iui_board_pins (board_id, position, pinned_at);
      CREATE TABLE IF NOT EXISTS iui_commitments (
        id TEXT PRIMARY KEY,
        block_id TEXT NOT NULL,
        kind TEXT NOT NULL,
        owner TEXT NOT NULL,
        status TEXT NOT NULL,
        text TEXT NOT NULL,
        due_date TEXT,
        checked INTEGER NOT NULL DEFAULT 1,
        revision INTEGER NOT NULL DEFAULT 1,
        created_at INTEGER NOT NULL,
        updated_at INTEGER NOT NULL
      );
      CREATE INDEX IF NOT EXISTS iui_commitments_block_idx ON iui_commitments (block_id);
    `);
  }

  private runInTransaction<T>(fn: () => T): T {
    this.db.exec("BEGIN IMMEDIATE");
    try {
      const result = fn();
      this.db.exec("COMMIT");
      return result;
    } catch (error) {
      try {
        this.db.exec("ROLLBACK");
      } catch {}
      throw error;
    }
  }

  private readBlockRow(blockId: string): BlockRow | undefined {
    return this.db.prepare("SELECT * FROM iui_blocks WHERE block_id = ?").get(blockId) as unknown as BlockRow | undefined;
  }

  getBlock<TState = unknown>(blockId: string): PersistedIuiBlock<TState> | null {
    const row = this.readBlockRow(blockId);
    return row ? (rowToBlock(row) as PersistedIuiBlock<TState>) : null;
  }

  listBlocks(): PersistedIuiBlock[] {
    const rows = this.db.prepare("SELECT * FROM iui_blocks ORDER BY created_at ASC, block_id ASC").all() as unknown as BlockRow[];
    return rows.map(rowToBlock);
  }

  saveBlock(input: SaveIuiBlockInput): SaveIuiBlockResult {
    if (!input.blockId || typeof input.blockId !== "string") return { ok: false, error: "blockId is required" };
    return this.runInTransaction(() => {
      const now = Date.now();
      const existing = this.readBlockRow(input.blockId);
      const hasState = "state" in input && input.state !== undefined;
      const nextStateValue = hasState ? input.state : "data" in input && input.data !== undefined ? input.data : undefined;

      if (!existing) {
        if (input.expectedRevision !== undefined && input.expectedRevision !== 0) {
          return { ok: false as const, conflict: true as const, currentRevision: 0 };
        }
        if (!input.kind || typeof input.kind !== "string") return { ok: false as const, error: "kind is required when creating a block" };
        const stateJson = JSON.stringify(nextStateValue ?? {});
        this.db.prepare(
          "INSERT INTO iui_blocks (block_id, kind, title, state, revision, created_at, updated_at) VALUES (?, ?, ?, ?, 1, ?, ?)",
        ).run(input.blockId, input.kind, input.title ?? null, stateJson, now, now);
        return { ok: true as const, block: this.getBlock(input.blockId)!, revision: 1 };
      }

      if (input.expectedRevision !== undefined && input.expectedRevision !== Number(existing.revision)) {
        return { ok: false as const, conflict: true as const, currentRevision: Number(existing.revision) };
      }

      const nextKind = input.kind ?? existing.kind;
      const nextTitle = input.title !== undefined ? input.title : (existing.title ?? undefined);
      const stateJson = nextStateValue !== undefined ? JSON.stringify(nextStateValue) : existing.state;
      const nextRevision = Number(existing.revision) + 1;
      this.db.prepare(
        "UPDATE iui_blocks SET kind = ?, title = ?, state = ?, revision = ?, updated_at = ? WHERE block_id = ?",
      ).run(nextKind, nextTitle ?? null, stateJson, nextRevision, now, input.blockId);
      return { ok: true as const, block: this.getBlock(input.blockId)!, revision: nextRevision };
    });
  }

  upsertBlock(input: SaveIuiBlockInput): SaveIuiBlockResult {
    return this.saveBlock(input);
  }

  putBlock(input: SaveIuiBlockInput): SaveIuiBlockResult {
    return this.saveBlock(input);
  }

  updateBlock(input: SaveIuiBlockInput): SaveIuiBlockResult {
    return this.saveBlock(input);
  }

  deleteBlock(blockId: string): { ok: true } {
    this.db.prepare("DELETE FROM iui_board_pins WHERE block_id = ?").run(blockId);
    this.db.prepare("DELETE FROM iui_blocks WHERE block_id = ?").run(blockId);
    return { ok: true };
  }

  pinToBoard(blockId: string, boardId: string): { ok: true } | { ok: false; error: string } {
    if (!this.readBlockRow(blockId)) return { ok: false, error: `block ${blockId} does not exist` };
    this.db.prepare(
      "INSERT INTO iui_board_pins (board_id, block_id, position, pinned_at) VALUES (?, ?, (SELECT COALESCE(MAX(position), -1) + 1 FROM iui_board_pins WHERE board_id = ?), ?) ON CONFLICT(board_id, block_id) DO NOTHING",
    ).run(boardId, blockId, boardId, Date.now());
    return { ok: true };
  }

  unpinFromBoard(blockId: string, boardId: string): { ok: true } {
    this.db.prepare("DELETE FROM iui_board_pins WHERE board_id = ? AND block_id = ?").run(boardId, blockId);
    return { ok: true };
  }

  listBoardBlocks(boardId: string): PersistedIuiBlock[] {
    const rows = this.db.prepare(
      `SELECT b.* FROM iui_blocks b
       INNER JOIN iui_board_pins p ON p.block_id = b.block_id
       WHERE p.board_id = ?
       ORDER BY p.position ASC, p.pinned_at ASC, b.block_id ASC`,
    ).all(boardId) as unknown as BlockRow[];
    return rows.map(rowToBlock);
  }

  private extractItemsFromState(state: unknown): MeetingActionItem[] {
    if (Array.isArray(state)) return state as MeetingActionItem[];
    if (!isRecord(state)) return [];
    for (const key of ITEM_ARRAY_KEYS) {
      if (Array.isArray(state[key])) return state[key] as MeetingActionItem[];
    }
    if (isRecord(state.notes) && Array.isArray(state.notes.actionItems)) return state.notes.actionItems as MeetingActionItem[];
    return [];
  }

  commitMeetingActionItems(input: CommitMeetingActionItemsInput): CommitMeetingActionItemsResult {
    const owners = new Set(
      (input.ownerFilter === undefined ? ["me", "waiting"] : Array.isArray(input.ownerFilter) ? input.ownerFilter : [input.ownerFilter])
        .map((owner) => owner.trim().toLowerCase()),
    );
    const itemsProvided = input.items !== undefined;

    return this.runInTransaction(() => {
      let sourceItems: MeetingActionItem[];
      if (input.items !== undefined) {
        sourceItems = input.items;
      } else {
        const block = this.getBlock(input.blockId);
        sourceItems = block ? this.extractItemsFromState(block.state) : [];
      }

      const now = Date.now();
      const ids: string[] = [];
      const upsertStmt = this.db.prepare(
        `INSERT INTO iui_commitments (id, block_id, kind, owner, status, text, due_date, checked, revision, created_at, updated_at)
         VALUES (?, ?, ?, ?, ?, ?, ?, 1, 1, ?, ?)
         ON CONFLICT(id) DO UPDATE SET
           block_id = excluded.block_id,
           kind = excluded.kind,
           owner = excluded.owner,
           status = excluded.status,
           text = excluded.text,
           due_date = excluded.due_date,
           checked = excluded.checked,
           revision = iui_commitments.revision + 1,
           updated_at = excluded.updated_at`,
      );

      for (const item of sourceItems) {
        if (!isRecord(item)) continue;
        const id = typeof item.id === "string" ? item.id.trim() : "";
        const textRaw = item.text ?? item.title ?? item.label;
        const text = typeof textRaw === "string" ? textRaw.trim() : "";
        if (!id || !text) continue;
        const owner = String(item.owner ?? item.assignee ?? "").trim().toLowerCase();
        if (!owner || !owners.has(owner)) continue;
        const checked = item.checked ?? item.done ?? itemsProvided;
        if (!checked) continue;

        const kind = owner === "me" ? "todo" : "followup";
        const status = owner === "me" ? "open" : "waiting";
        const dueRaw = item.dueDate ?? item.due;
        const dueDate = typeof dueRaw === "string" && dueRaw.trim() ? dueRaw : null;

        upsertStmt.run(id, input.blockId, kind, owner, status, text, dueDate, now, now);
        if (!ids.includes(id)) ids.push(id);
      }

      const records = ids.map((id) => this.getCommitment(id)!).filter(Boolean);
      return { ok: true, count: records.length, ids, records };
    });
  }

  getCommitment(id: string): CommitmentRecord | null {
    const row = this.db.prepare("SELECT * FROM iui_commitments WHERE id = ?").get(id) as unknown as CommitmentRow | undefined;
    return row ? rowToCommitment(row) : null;
  }

  listCommitments(filter: { blockId?: string; kind?: "todo" | "followup" } = {}): CommitmentRecord[] {
    const clauses: string[] = [];
    const params: string[] = [];
    if (filter.blockId !== undefined) {
      clauses.push("block_id = ?");
      params.push(filter.blockId);
    }
    if (filter.kind !== undefined) {
      clauses.push("kind = ?");
      params.push(filter.kind);
    }
    const where = clauses.length ? ` WHERE ${clauses.join(" AND ")}` : "";
    const rows = this.db.prepare(`SELECT * FROM iui_commitments${where} ORDER BY created_at ASC, id ASC`).all(...params) as unknown as CommitmentRow[];
    return rows.map(rowToCommitment);
  }

  close(): void {
    this.db.close();
  }
}

export { IuiPersistence as IuiStore, IuiPersistence as IuiPersistenceStore };

export function createIuiPersistence(path?: string): IuiPersistence {
  return new IuiPersistence(path ?? ":memory:");
}
