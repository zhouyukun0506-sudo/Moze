import { closeSync, mkdirSync, openSync, chmodSync } from "node:fs";
import { join } from "node:path";
import { DatabaseSync } from "node:sqlite";

export type EmbeddingVector = number[] | Float32Array;
export type EmbedFn = (
  texts: string[],
) =>
  | Promise<EmbeddingVector | Array<EmbeddingVector | null> | null | undefined>
  | EmbeddingVector
  | Array<EmbeddingVector | null>
  | null
  | undefined;

export interface ChunkTextOptions {
  text: string;
  maxChars?: number;
  overlapChars?: number;
}

export interface TextChunk {
  content: string;
  lineStart: number;
  lineEnd: number;
}

export interface RagChunkInput {
  chunkId: string;
  content?: string;
  text?: string;
  sourceKind?: string | null;
  sourceId?: string | null;
  threadId?: string | null;
  path?: string | null;
  page?: number | null;
  lineStart?: number | null;
  lineEnd?: number | null;
  title?: string | null;
  vector?: EmbeddingVector | null;
  incognito?: boolean;
  revoked?: boolean;
}

export interface RagDocumentInput extends RagChunkInput {
  text: string;
  chunkIdPrefix?: string;
}

export interface RagIndexOptions {
  maxChars?: number;
  overlapChars?: number;
  incognito?: boolean;
  revoked?: boolean;
}

export interface RagHit {
  chunkId: string;
  score: number;
  bm25Rank: number | null;
  vectorRank: number | null;
  snippet: string;
  sourceKind: string | null;
  sourceId: string | null;
  threadId: string | null;
  path: string | null;
  page: number | null;
  lineStart: number | null;
  lineEnd: number | null;
  title: string | null;
}

export interface RankedChunkRef {
  chunkId: string;
  snippet?: string;
  sourceKind?: string | null;
  sourceId?: string | null;
  threadId?: string | null;
  path?: string | null;
  page?: number | null;
  lineStart?: number | null;
  lineEnd?: number | null;
  title?: string | null;
}

export interface RrfOptions {
  k?: number;
  topK?: number;
}

export interface RagSearchOptions {
  query: string;
  queryVector?: EmbeddingVector | null;
  topK?: number;
  excludedThreadIds?: readonly string[];
  excludedRoots?: readonly string[];
  filterKind?: string;
}

export interface RagStats {
  totalChunks: number;
  embeddedChunks: number;
  sourcesCount: number;
}

interface RagRow {
  rowid: number;
  chunk_id: string;
  source_kind: string | null;
  source_id: string | null;
  thread_id: string | null;
  path: string | null;
  page: number | null;
  line_start: number | null;
  line_end: number | null;
  title: string | null;
  content: string;
  vector_json: string | null;
}

const RAG_SCHEMA = `
  CREATE TABLE IF NOT EXISTS rag_chunks (
    chunk_id TEXT PRIMARY KEY,
    source_kind TEXT,
    source_id TEXT,
    thread_id TEXT,
    path TEXT,
    page INTEGER,
    line_start INTEGER,
    line_end INTEGER,
    title TEXT,
    content TEXT,
    vector_json TEXT,
    updated_at INTEGER
  );
  CREATE INDEX IF NOT EXISTS rag_chunks_thread ON rag_chunks(thread_id);
  CREATE INDEX IF NOT EXISTS rag_chunks_path ON rag_chunks(path);
  CREATE INDEX IF NOT EXISTS rag_chunks_kind ON rag_chunks(source_kind);
  CREATE VIRTUAL TABLE IF NOT EXISTS rag_chunks_fts USING fts5(content, title, path, tokenize = 'unicode61');
`;

export function cosineSimilarity(a: ArrayLike<number>, b: ArrayLike<number>): number {
  if (a.length !== b.length || a.length === 0) return 0;
  let dot = 0;
  let normA = 0;
  let normB = 0;
  for (let i = 0; i < a.length; i++) {
    const x = Number(a[i]);
    const y = Number(b[i]);
    dot += x * y;
    normA += x * x;
    normB += y * y;
  }
  if (normA === 0 || normB === 0) return 0;
  return dot / (Math.sqrt(normA) * Math.sqrt(normB));
}

/** Line/paragraph-aware chunker with 1-based inclusive line numbers and bounded character overlap. */
export function chunkDocument({ text, maxChars = 600, overlapChars = 80 }: ChunkTextOptions): TextChunk[] {
  const max = Math.max(1, Math.floor(maxChars));
  const overlap = Math.max(0, Math.min(Math.floor(overlapChars), max - 1));
  const lines = (text ?? "").replace(/\r\n?/g, "\n").split("\n");
  const chunks: TextChunk[] = [];
  let start = 0;

  while (start < lines.length) {
    while (start < lines.length && lines[start]!.trim() === "") start++;
    if (start >= lines.length) break;

    let end = start;
    let lastIncluded = start - 1;
    let size = 0;
    while (end < lines.length) {
      const line = lines[end]!;
      const cost = line.length + (end > start ? 1 : 0);
      if (end > start && size + cost > max) break;
      size += cost;
      lastIncluded = end;
      end++;
    }
    if (lastIncluded < start) {
      lastIncluded = start;
      end = start + 1;
    }

    const raw = lines.slice(start, lastIncluded + 1).join("\n");
    if (raw.length <= max) {
      if (raw.trim()) chunks.push({ content: raw, lineStart: start + 1, lineEnd: lastIncluded + 1 });
    } else {
      const step = Math.max(1, max - overlap);
      for (let off = 0; off < raw.length; off += step) {
        const part = raw.slice(off, off + max);
        if (part.trim()) chunks.push({ content: part, lineStart: start + 1, lineEnd: lastIncluded + 1 });
        if (off + max >= raw.length) break;
      }
    }

    if (lastIncluded >= lines.length - 1) break;
    if (overlap === 0) {
      start = lastIncluded + 1;
      continue;
    }
    let next = lastIncluded;
    let overlapSize = 0;
    while (next > start + 1 && overlapSize < overlap) {
      overlapSize += lines[next]!.length + 1;
      next--;
    }
    let candidate = Math.max(start + 1, Math.min(next, lastIncluded));
    while (candidate <= lastIncluded && lines[candidate]!.trim() === "") candidate++;
    start = candidate > lastIncluded ? lastIncluded + 1 : candidate;
  }
  return chunks;
}

function normalizeVector(vector: EmbeddingVector | null | undefined): string | null {
  if (!vector || (vector.length !== undefined && vector.length === 0)) return null;
  const arr = Array.from(vector);
  if (!arr.length || !arr.every((n) => typeof n === "number" && Number.isFinite(n))) return null;
  return JSON.stringify(arr);
}

function normalizeEmbeddings(
  result: EmbeddingVector | Array<EmbeddingVector | null> | null | undefined,
  count: number,
): Array<EmbeddingVector | null> {
  const none = Array<EmbeddingVector | null>(count).fill(null);
  if (!result || !Array.isArray(result)) return none;
  if (result.length === 0) return none;
  const first = result[0];
  if (typeof first === "number") {
    return count === 1 ? [result as number[]] : none;
  }
  return Array.from({ length: count }, (_, i) => {
    const item = result[i];
    if (item && (Array.isArray(item) || item instanceof Float32Array)) return item;
    return null;
  });
}

function buildFtsMatch(query: string): string | null {
  const tokens = Array.from(new Set(query.match(/[\p{L}\p{N}_]+/gu) ?? [])).slice(0, 32);
  if (!tokens.length) return null;
  return tokens.map((token) => `"${token.replace(/"/g, '""')}"`).join(" OR ");
}

function escapeLike(value: string): string {
  return value.replace(/[\\%_]/g, "\\$&");
}

function normalizeRoot(root: string): string {
  return root.replace(/\/+$/, "") || "/";
}

function pathUnderRoot(path: string, root: string): boolean {
  const r = normalizeRoot(root);
  if (r === "/") return path.startsWith("/");
  return path === r || path.startsWith(`${r}/`);
}

function makeSnippet(content: string, query?: string, maxLen = 240): string {
  const folded = content.replace(/\s+/g, " ").trim();
  if (folded.length <= maxLen) return folded;
  let center = 0;
  const q = (query ?? "").trim().toLowerCase();
  if (q) {
    const terms = q.match(/[\p{L}\p{N}_]+/gu) ?? [q];
    for (const term of terms) {
      const idx = folded.toLowerCase().indexOf(term.toLowerCase());
      if (idx >= 0) {
        center = idx;
        break;
      }
    }
  }
  const start = Math.max(0, center - 60);
  const end = Math.min(folded.length, start + maxLen);
  return `${start > 0 ? "…" : ""}${folded.slice(start, end).trim()}${end < folded.length ? "…" : ""}`;
}

export class HybridRagStore {
  private readonly db: DatabaseSync;
  private readonly isMemory: boolean;

  constructor(dataDir: string) {
    this.isMemory = dataDir === ":memory:" || dataDir === "";
    const file = this.isMemory ? ":memory:" : join(dataDir, "rag-index.db");
    if (!this.isMemory) {
      mkdirSync(dataDir, { recursive: true, mode: 0o700 });
      closeSync(openSync(file, "a", 0o600));
      try {
        chmodSync(file, 0o600);
      } catch {}
    }
    this.db = new DatabaseSync(file);
    if (!this.isMemory) {
      this.db.exec("PRAGMA journal_mode = WAL");
      this.db.exec("PRAGMA synchronous = NORMAL");
    }
    this.db.exec(RAG_SCHEMA);
  }

  chunkDocument(options: ChunkTextOptions): TextChunk[] {
    return chunkDocument(options);
  }

  close(): void {
    try {
      this.db.close();
    } catch {}
  }

  async indexDocument(
    input: Partial<Omit<RagDocumentInput, "text">> & { text: string },
    optsOrEmbed?: RagIndexOptions | EmbedFn,
    embedFn?: EmbedFn,
  ): Promise<string[]> {
    const opts: RagIndexOptions | undefined = typeof optsOrEmbed === "function" ? undefined : optsOrEmbed;
    const embedder = typeof optsOrEmbed === "function" ? optsOrEmbed : embedFn;
    if (input.incognito || input.revoked || opts?.incognito || opts?.revoked) return [];
    const chunks = chunkDocument({
      text: input.text,
      maxChars: opts?.maxChars ?? 600,
      overlapChars: opts?.overlapChars ?? 80,
    });
    const prefix = input.chunkIdPrefix
      ?? input.sourceId
      ?? input.path
      ?? input.threadId
      ?? input.sourceKind
      ?? "chunk";
    const items: RagChunkInput[] = chunks.map((chunk, i) => ({
      chunkId: `${prefix}#${i + 1}`,
      content: chunk.content,
      lineStart: chunk.lineStart,
      lineEnd: chunk.lineEnd,
      sourceKind: input.sourceKind ?? "document",
      sourceId: input.sourceId ?? null,
      threadId: input.threadId ?? null,
      path: input.path ?? null,
      page: input.page ?? null,
      title: input.title ?? null,
    }));
    return this.upsertChunks(items, embedder, { incognito: opts?.incognito, revoked: opts?.revoked });
  }

  async upsertChunks(
    chunks: readonly RagChunkInput[],
    embedFn?: EmbedFn,
    opts?: { incognito?: boolean; revoked?: boolean },
  ): Promise<string[]> {
    if (opts?.incognito || opts?.revoked) return [];
    const eligible = chunks.filter((chunk) => !chunk.incognito && !chunk.revoked && chunk.chunkId && (chunk.content ?? chunk.text ?? "").trim());
    if (!eligible.length) return [];

    const texts = eligible.map((chunk) => chunk.content ?? chunk.text ?? "");
    let embeddings: Array<EmbeddingVector | null> = eligible.map((chunk) => chunk.vector ?? null);
    if (embedFn) {
      try {
        const result = await embedFn(texts);
        const normalized = normalizeEmbeddings(result, texts.length);
        embeddings = embeddings.map((existing, i) => existing ?? normalized[i] ?? null);
      } catch {
        // Offline or failing embedder: keep any precomputed vectors and fall back to BM25-only.
      }
    }

    const upsertSql = `
      INSERT INTO rag_chunks (
        chunk_id, source_kind, source_id, thread_id, path, page, line_start, line_end, title, content, vector_json, updated_at
      ) VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?)
      ON CONFLICT(chunk_id) DO UPDATE SET
        source_kind = excluded.source_kind,
        source_id = excluded.source_id,
        thread_id = excluded.thread_id,
        path = excluded.path,
        page = excluded.page,
        line_start = excluded.line_start,
        line_end = excluded.line_end,
        title = excluded.title,
        content = excluded.content,
        vector_json = excluded.vector_json,
        updated_at = excluded.updated_at
    `;
    const selectRowid = this.db.prepare("SELECT rowid FROM rag_chunks WHERE chunk_id = ?");
    const deleteFts = this.db.prepare("DELETE FROM rag_chunks_fts WHERE rowid = ?");
    const insertFts = this.db.prepare("INSERT INTO rag_chunks_fts (rowid, content, title, path) VALUES (?, ?, ?, ?)");
    const upsert = this.db.prepare(upsertSql);
    const now = Date.now();
    const stored: string[] = [];

    this.db.exec("BEGIN IMMEDIATE");
    try {
      for (let i = 0; i < eligible.length; i++) {
        const chunk = eligible[i]!;
        const content = texts[i]!;
        const title = chunk.title ?? "";
        const path = chunk.path ?? null;
        const vectorJson = normalizeVector(embeddings[i] ?? chunk.vector ?? null);
        upsert.run(
          chunk.chunkId,
          chunk.sourceKind ?? null,
          chunk.sourceId ?? null,
          chunk.threadId ?? null,
          path,
          chunk.page ?? null,
          chunk.lineStart ?? null,
          chunk.lineEnd ?? null,
          chunk.title ?? null,
          content,
          vectorJson,
          now,
        );
        const row = selectRowid.get(chunk.chunkId) as { rowid: number } | undefined;
        if (!row) continue;
        deleteFts.run(row.rowid);
        insertFts.run(row.rowid, content, title, path ?? "");
        stored.push(chunk.chunkId);
      }
      this.db.exec("COMMIT");
    } catch (error) {
      this.db.exec("ROLLBACK");
      throw error;
    }
    return stored;
  }

  deleteByThread(threadId: string): number {
    return this.deleteWhere("thread_id = ?", [threadId]);
  }

  purgeThread(threadId: string): number {
    return this.deleteByThread(threadId);
  }

  deleteByPath(path: string): number {
    return this.deleteWhere("path = ?", [path]);
  }

  private deleteWhere(where: string, params: string[]): number {
    this.db.exec("BEGIN IMMEDIATE");
    try {
      this.db
        .prepare(`DELETE FROM rag_chunks_fts WHERE rowid IN (SELECT rowid FROM rag_chunks WHERE ${where})`)
        .run(...params);
      const info = this.db.prepare(`DELETE FROM rag_chunks WHERE ${where}`).run(...params);
      this.db.exec("COMMIT");
      return Number(info.changes);
    } catch (error) {
      this.db.exec("ROLLBACK");
      throw error;
    }
  }

  reciprocalRankFusion(
    bm25Ranked: ReadonlyArray<string | RankedChunkRef>,
    vectorRanked: ReadonlyArray<string | RankedChunkRef>,
    opts: RrfOptions = {},
  ): RagHit[] {
    const k = opts.k ?? 60;
    const idOf = (entry: string | RankedChunkRef): string => (typeof entry === "string" ? entry : entry.chunkId);
    const bm25Positions = new Map<string, { rank: number; ref?: RankedChunkRef }>();
    const vectorPositions = new Map<string, { rank: number; ref?: RankedChunkRef }>();
    bm25Ranked.forEach((entry, index) => {
      const id = idOf(entry);
      if (!bm25Positions.has(id)) bm25Positions.set(id, { rank: index + 1, ...(typeof entry === "object" ? { ref: entry } : {}) });
    });
    vectorRanked.forEach((entry, index) => {
      const id = idOf(entry);
      if (!vectorPositions.has(id)) vectorPositions.set(id, { rank: index + 1, ...(typeof entry === "object" ? { ref: entry } : {}) });
    });

    const allIds = Array.from(new Set([...bm25Positions.keys(), ...vectorPositions.keys()]));
    const hits: RagHit[] = [];
    for (const chunkId of allIds) {
      const row = this.db
        .prepare("SELECT rowid, * FROM rag_chunks WHERE chunk_id = ?")
        .get(chunkId) as RagRow | undefined;
      const bm = bm25Positions.get(chunkId);
      const vec = vectorPositions.get(chunkId);
      const ref = bm?.ref ?? vec?.ref;
      if (!row && !ref) continue;
      const bm25Rank = bm?.rank ?? null;
      const vectorRank = vec?.rank ?? null;
      let score = 0;
      if (bm25Rank !== null) score += 1 / (k + bm25Rank);
      if (vectorRank !== null) score += 1 / (k + vectorRank);
      const contentSnippet = row ? row.content : (ref?.title ?? "");
      hits.push({
        chunkId,
        score,
        bm25Rank,
        vectorRank,
        snippet: ref?.snippet ?? makeSnippet(contentSnippet),
        sourceKind: row ? row.source_kind : (ref?.sourceKind ?? null),
        sourceId: row ? row.source_id : (ref?.sourceId ?? null),
        threadId: row ? row.thread_id : (ref?.threadId ?? null),
        path: row ? row.path : (ref?.path ?? null),
        page: row ? row.page : (ref?.page ?? null),
        lineStart: row ? row.line_start : (ref?.lineStart ?? null),
        lineEnd: row ? row.line_end : (ref?.lineEnd ?? null),
        title: row ? row.title : (ref?.title ?? null),
      });
    }
    hits.sort((a, b) =>
      b.score - a.score
      || (a.bm25Rank ?? Number.POSITIVE_INFINITY) - (b.bm25Rank ?? Number.POSITIVE_INFINITY)
      || (a.vectorRank ?? Number.POSITIVE_INFINITY) - (b.vectorRank ?? Number.POSITIVE_INFINITY)
      || (a.chunkId < b.chunkId ? -1 : a.chunkId > b.chunkId ? 1 : 0),
    );
    return opts.topK !== undefined ? hits.slice(0, Math.max(0, opts.topK)) : hits;
  }

  search(options: RagSearchOptions): RagHit[] {
    const query = options.query ?? "";
    const topK = Math.max(0, options.topK ?? 10);
    const queryVector = options.queryVector && options.queryVector.length > 0 ? options.queryVector : null;
    if (!query.trim() && !queryVector) return [];
    if (topK === 0) return [];

    const excludedThreads = Array.from(new Set((options.excludedThreadIds ?? []).filter(Boolean)));
    const excludedRoots = Array.from(new Set((options.excludedRoots ?? []).filter(Boolean))).map(normalizeRoot);
    const filterKind = options.filterKind;

    const whereParts: string[] = [];
    const params: Array<string | number> = [];
    if (filterKind) {
      whereParts.push("c.source_kind = ?");
      params.push(filterKind);
    }
    if (excludedThreads.length) {
      whereParts.push(`COALESCE(c.thread_id, '') NOT IN (${excludedThreads.map(() => "?").join(", ")})`);
      params.push(...excludedThreads);
    }
    for (const root of excludedRoots) {
      if (root === "/") {
        whereParts.push("COALESCE(c.path, '') NOT LIKE '/%'");
      } else {
        whereParts.push(`(COALESCE(c.path, '') <> ? AND COALESCE(c.path, '') NOT LIKE ? ESCAPE '\\')`);
        params.push(root, `${escapeLike(root)}/%`);
      }
    }
    const whereSql = whereParts.length ? `AND ${whereParts.join(" AND ")}` : "";
    const isExcluded = (row: { thread_id: string | null; path: string | null; source_kind: string | null }): boolean => {
      if (filterKind && row.source_kind !== filterKind) return true;
      if (row.thread_id !== null && excludedThreads.includes(row.thread_id)) return true;
      if (row.path !== null && excludedRoots.some((root) => pathUnderRoot(row.path!, root))) return true;
      return false;
    };

    const candidateLimit = Math.max(topK * 5, 50);
    const bm25Ids: string[] = [];
    const ftsMatch = buildFtsMatch(query);
    if (query.trim() && ftsMatch) {
      const rows = this.db
        .prepare(
          `SELECT c.rowid, c.*, bm25(rag_chunks_fts) AS bm_rank
           FROM rag_chunks_fts
           JOIN rag_chunks c ON c.rowid = rag_chunks_fts.rowid
           WHERE rag_chunks_fts MATCH ? ${whereSql}
           ORDER BY bm_rank ASC
           LIMIT ?`,
        )
        .all(ftsMatch, ...params, candidateLimit) as unknown as Array<RagRow & { bm_rank: number }>;
      for (const row of rows) {
        if (!isExcluded(row)) bm25Ids.push(row.chunk_id);
      }
    }

    const vectorIds: string[] = [];
    if (queryVector) {
      const rows = this.db
        .prepare(`SELECT rowid, * FROM rag_chunks c WHERE c.vector_json IS NOT NULL ${whereSql}`)
        .all(...params) as unknown as RagRow[];
      const scored: Array<{ chunkId: string; similarity: number }> = [];
      for (const row of rows) {
        if (isExcluded(row) || !row.vector_json) continue;
        let vector: number[];
        try {
          const parsed: unknown = JSON.parse(row.vector_json);
          if (!Array.isArray(parsed)) continue;
          vector = parsed as number[];
        } catch {
          continue;
        }
        const similarity = cosineSimilarity(queryVector, vector);
        if (similarity > 0) scored.push({ chunkId: row.chunk_id, similarity });
      }
      scored.sort((a, b) => b.similarity - a.similarity || (a.chunkId < b.chunkId ? -1 : a.chunkId > b.chunkId ? 1 : 0));
      for (const item of scored.slice(0, candidateLimit)) vectorIds.push(item.chunkId);
    }

    const merged = this.reciprocalRankFusion(bm25Ids, vectorIds, { k: 60 });
    const withQuerySnippet = merged.map((hit) => ({
      ...hit,
      snippet: makeSnippet(this.contentFor(hit.chunkId) ?? hit.snippet, query),
    }));
    return withQuerySnippet.slice(0, topK);
  }

  private contentFor(chunkId: string): string | null {
    const row = this.db.prepare("SELECT content FROM rag_chunks WHERE chunk_id = ?").get(chunkId) as { content: string } | undefined;
    return row?.content ?? null;
  }

  stats(): RagStats {
    const row = this.db
      .prepare(
        `SELECT
          COUNT(*) AS total_chunks,
          SUM(CASE WHEN vector_json IS NOT NULL THEN 1 ELSE 0 END) AS embedded_chunks,
          COUNT(DISTINCT COALESCE(path, source_id, thread_id)) AS sources_count
         FROM rag_chunks`,
      )
      .get() as { total_chunks: number; embedded_chunks: number | null; sources_count: number };
    return {
      totalChunks: Number(row.total_chunks),
      embeddedChunks: Number(row.embedded_chunks ?? 0),
      sourcesCount: Number(row.sources_count),
    };
  }
}

export function createDeterministicLocalEmbedder(dims = 64): EmbedFn {
  const hashToken = (token: string, seed: number): number => {
    let h = seed >>> 0;
    for (let i = 0; i < token.length; i++) {
      h = Math.imul(h ^ token.charCodeAt(i), 16777619) >>> 0;
    }
    return h;
  };
  return async (texts: string[]): Promise<number[][]> => {
    return texts.map((text) => {
      const vec = new Array<number>(dims).fill(0);
      const folded = text.toLowerCase();
      const words = folded.match(/[\p{L}\p{N}_]+/gu) ?? [];
      for (const word of words) {
        const idx = hashToken(word, 2166136261) % dims;
        const sign = (hashToken(word, 0x9e3779b9) & 1) === 0 ? 1 : -1;
        vec[idx] = (vec[idx] ?? 0) + sign;
        if (word.length >= 2) {
          for (let i = 0; i + 2 <= word.length; i++) {
            const bg = word.slice(i, i + 2);
            const bIdx = hashToken(bg, 374761393) % dims;
            vec[bIdx] = (vec[bIdx] ?? 0) + 0.5;
          }
        }
      }
      const norm = Math.sqrt(vec.reduce((acc, v) => acc + v * v, 0));
      if (norm > 0) {
        for (let i = 0; i < dims; i++) vec[i] = (vec[i] ?? 0) / norm;
      }
      return vec;
    });
  };
}

export interface LocalEmbeddingClientOptions {
  endpoint?: string;
  model?: string;
  timeoutMs?: number;
  fetchImpl?: typeof fetch;
}

export function createLocalEmbeddingClient(options: LocalEmbeddingClientOptions = {}) {
  const endpoint = (options.endpoint ?? "http://127.0.0.1:8891/v1").replace(/\/+$/, "");
  const model = options.model ?? "nomic-embed-text";
  const timeoutMs = options.timeoutMs ?? 5000;
  const fetcher = options.fetchImpl ?? fetch;

  async function embedBatch(texts: string[]): Promise<number[][] | null> {
    if (!texts.length) return [];
    const controller = new AbortController();
    const timer = setTimeout(() => controller.abort(), timeoutMs);
    try {
      const response = await fetcher(`${endpoint}/embeddings`, {
        method: "POST",
        headers: { "Content-Type": "application/json" },
        body: JSON.stringify({ model, input: texts }),
        signal: controller.signal,
      });
      if (!response.ok) return null;
      const payload = (await response.json()) as { data?: Array<{ embedding?: unknown }> } | null;
      if (!payload || !Array.isArray(payload.data) || payload.data.length !== texts.length) return null;
      const vectors: number[][] = [];
      for (const entry of payload.data) {
        const vec = entry?.embedding;
        if (!Array.isArray(vec) || vec.length === 0 || !vec.every((n) => typeof n === "number" && Number.isFinite(n))) {
          return null;
        }
        vectors.push(vec as number[]);
      }
      return vectors;
    } catch {
      return null;
    } finally {
      clearTimeout(timer);
    }
  }

  return embedBatch;
}
