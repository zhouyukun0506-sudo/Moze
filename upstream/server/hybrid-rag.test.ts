import { existsSync, mkdtempSync, rmSync } from "node:fs";
import { tmpdir } from "node:os";
import { join } from "node:path";
import { afterEach, describe, expect, it, vi } from "vitest";

import {
  HybridRagStore,
  chunkDocument,
  cosineSimilarity,
  createLocalEmbeddingClient,
} from "./hybrid-rag.ts";

const cleanupDirs: string[] = [];
const cleanupStores: HybridRagStore[] = [];

function memoryStore(): HybridRagStore {
  const store = new HybridRagStore(":memory:");
  cleanupStores.push(store);
  return store;
}

afterEach(() => {
  for (const store of cleanupStores.splice(0)) store.close();
  for (const dir of cleanupDirs.splice(0)) rmSync(dir, { recursive: true, force: true });
});

describe("chunkDocument", () => {
  it("chunks paragraphs with 1-based inclusive line numbers and bounded overlap", () => {
    const lines = Array.from({ length: 16 }, (_, i) => `line ${i + 1}: ${"alpha beta gamma delta".repeat(2)}`);
    const text = lines.join("\n");
    const chunks = chunkDocument({ text, maxChars: 140, overlapChars: 45 });

    expect(chunks.length).toBeGreaterThan(2);
    for (const chunk of chunks) {
      expect(chunk.lineStart).toBeGreaterThanOrEqual(1);
      expect(chunk.lineEnd).toBeGreaterThanOrEqual(chunk.lineStart);
      expect(chunk.lineEnd).toBeLessThanOrEqual(lines.length);
      expect(lines.slice(chunk.lineStart - 1, chunk.lineEnd).join("\n")).toBe(chunk.content);
      expect(chunk.content.length).toBeLessThanOrEqual(140);
    }
    expect(chunks[0]!.lineStart).toBe(1);
    expect(chunks[chunks.length - 1]!.lineEnd).toBe(lines.length);
    for (let i = 1; i < chunks.length; i++) {
      expect(chunks[i]!.lineStart).toBeGreaterThan(chunks[i - 1]!.lineStart);
      expect(chunks[i]!.lineStart).toBeLessThanOrEqual(chunks[i - 1]!.lineEnd);
    }
  });

  it("splits an oversized single line without dropping text", () => {
    const longLine = "abcdefghij".repeat(50);
    const chunks = chunkDocument({ text: longLine, maxChars: 120, overlapChars: 20 });
    expect(chunks.length).toBeGreaterThan(1);
    for (const chunk of chunks) {
      expect(chunk.lineStart).toBe(1);
      expect(chunk.lineEnd).toBe(1);
      expect(chunk.content.length).toBeLessThanOrEqual(120);
    }
    expect(chunks[0]!.content).toBe(longLine.slice(0, 120));
    expect(chunks[chunks.length - 1]!.content.endsWith("j")).toBe(true);
  });

  it("returns no chunks for blank text and uses standalone export matching store method", () => {
    expect(chunkDocument({ text: "   \n\n  " })).toEqual([]);
    const store = memoryStore();
    expect(store.chunkDocument({ text: "hello world" })).toEqual(
      chunkDocument({ text: "hello world" }),
    );
  });
});

describe("cosineSimilarity and reciprocalRankFusion", () => {
  it("computes cosine similarity for arrays and Float32Array", () => {
    expect(cosineSimilarity([1, 0], [1, 0])).toBeCloseTo(1, 6);
    expect(cosineSimilarity([1, 0], new Float32Array([0, 1]))).toBeCloseTo(0, 6);
    expect(cosineSimilarity([1, 0], [-1, 0])).toBeCloseTo(-1, 6);
    expect(cosineSimilarity([0, 0], [1, 0])).toBe(0);
  });

  it("combines ranks deterministically with the RRF formula and metadata", async () => {
    const store = memoryStore();
    await store.upsertChunks([
      { chunkId: "a", content: "alpha document", sourceKind: "file", path: "/a.md", title: "A", lineStart: 1, lineEnd: 2 },
      { chunkId: "b", content: "beta document", sourceKind: "file", path: "/b.md" },
      { chunkId: "c", content: "gamma document", sourceKind: "note", sourceId: "n-c", lineStart: 5, lineEnd: 8 },
    ]);

    const first = store.reciprocalRankFusion(["a", "b", "c"], ["c", "a"], { k: 60 });
    const second = store.reciprocalRankFusion(["a", "b", "c"], ["c", "a"], { k: 60 });
    expect(first).toEqual(second);

    expect(first.map((hit) => hit.chunkId)).toEqual(["a", "c", "b"]);
    expect(first[0]).toMatchObject({
      chunkId: "a",
      bm25Rank: 1,
      vectorRank: 2,
      sourceKind: "file",
      path: "/a.md",
      title: "A",
      lineStart: 1,
      lineEnd: 2,
    });
    expect(first[0]!.score).toBeCloseTo(1 / 61 + 1 / 62, 10);
    expect(first[1]!.score).toBeCloseTo(1 / 63 + 1 / 61, 10);
    expect(first[1]).toMatchObject({ bm25Rank: 3, vectorRank: 1, sourceId: "n-c", lineStart: 5, lineEnd: 8 });
    expect(first[2]).toMatchObject({ chunkId: "b", bm25Rank: 2, vectorRank: null });
    expect(first[2]!.score).toBeCloseTo(1 / 62, 10);
    expect(first[0]!.snippet).toContain("alpha document");
  });
});

describe("HybridRagStore hybrid search", () => {
  it("uses FTS5 + BM25 alone without vectors and fuses vector cosine ranking to boost semantic matches", async () => {
    const store = memoryStore();
    const chunks = [
      { chunkId: "noise-1", content: `${"zephyr ".repeat(15)}unrelated filler`, vector: [0, 1, 0], path: "/docs/noise.md" },
      { chunkId: "noise-2", content: `${"zephyr ".repeat(13)}unrelated filler`, vector: [0, 1, 0], path: "/docs/noise.md" },
      { chunkId: "noise-3", content: `${"zephyr ".repeat(11)}unrelated filler`, vector: [0, 1, 0], path: "/docs/noise.md" },
      {
        chunkId: "semantic",
        content: "A gentle zephyr is a mild west wind flowing across warm valleys.",
        vector: [1, 0, 0],
        sourceKind: "note",
        title: "Wind notes",
        path: "/docs/wind.md",
      },
      { chunkId: "other", content: "Recipe for sourdough bread with flour and water.", vector: [0, 0, 1], path: "/docs/cook.md" },
    ];
    const stored = await store.upsertChunks(chunks, async (texts) =>
      texts.map((text) => chunks.find((chunk) => chunk.content === text)?.vector ?? null),
    );
    expect(stored).toHaveLength(5);
    expect(store.stats()).toEqual({ totalChunks: 5, embeddedChunks: 5, sourcesCount: 3 });

    const bm25Only = store.search({ query: "zephyr", topK: 5 });
    expect(bm25Only[0]!.chunkId).toBe("noise-1");
    expect(bm25Only.some((hit) => hit.chunkId === "semantic")).toBe(true);

    const hybrid = store.search({ query: "zephyr", queryVector: [1, 0, 0], topK: 5 });
    expect(hybrid[0]!.chunkId).toBe("semantic");
    expect(hybrid[0]!.vectorRank).toBe(1);
    expect(hybrid[0]!.bm25Rank).not.toBeNull();
    expect(hybrid[0]!.title).toBe("Wind notes");

    const pureVector = store.search({ query: "", queryVector: [1, 0, 0], topK: 2 });
    expect(pureVector[0]!.chunkId).toBe("semantic");

    expect(store.search({ query: "sourdough bread" })[0]!.chunkId).toBe("other");
  });

  it("creates a rag-index.db file inside dataDir and reopens persisted rows", async () => {
    const dir = mkdtempSync(join(tmpdir(), "moze-hybrid-rag-"));
    cleanupDirs.push(dir);
    const first = new HybridRagStore(dir);
    await first.upsertChunks([{ chunkId: "persisted-1", content: "persistent quartz note", threadId: "t-file" }]);
    first.close();
    expect(existsSync(join(dir, "rag-index.db"))).toBe(true);

    const second = new HybridRagStore(dir);
    cleanupStores.push(second);
    expect(second.stats().totalChunks).toBe(1);
    expect(second.search({ query: "quartz" })[0]?.chunkId).toBe("persisted-1");
  });
});

describe("graceful embedding fallback", () => {
  it("stores null vectors and falls back to BM25 when embedFn returns null or throws", async () => {
    const store = memoryStore();
    await expect(
      store.upsertChunks(
        [{ chunkId: "null-vec", content: "obsidian cascade backup", sourceKind: "file", path: "/backup.md" }],
        async () => null,
      ),
    ).resolves.toEqual(["null-vec"]);

    await expect(
      store.upsertChunks(
        [{ chunkId: "throw-vec", content: "amber lantern protocol", sourceKind: "file", path: "/lantern.md" }],
        async () => {
          throw new Error("connect ECONNREFUSED 127.0.0.1:8891");
        },
      ),
    ).resolves.toEqual(["throw-vec"]);

    expect(store.stats()).toEqual({ totalChunks: 2, embeddedChunks: 0, sourcesCount: 2 });
    expect(store.search({ query: "obsidian cascade" })[0]?.chunkId).toBe("null-vec");
    expect(store.search({ query: "obsidian", queryVector: [1, 2, 3] })[0]?.chunkId).toBe("null-vec");
  });

  it("createLocalEmbeddingClient returns null on offline errors, timeouts and bad payloads, and embeds on success", async () => {
    const offline = createLocalEmbeddingClient({ endpoint: "http://127.0.0.1:1/v1", timeoutMs: 500 });
    await expect(offline(["hello"])).resolves.toBeNull();

    const store = memoryStore();
    await expect(
      store.upsertChunks([{ chunkId: "offline-chunk", content: "offline resilient search" }], offline),
    ).resolves.toEqual(["offline-chunk"]);
    expect(store.stats().embeddedChunks).toBe(0);
    expect(store.search({ query: "offline resilient" })[0]?.chunkId).toBe("offline-chunk");

    const hangingFetch = vi.fn<typeof fetch>((_url, init) =>
      new Promise((_resolve, reject) => {
        init?.signal?.addEventListener("abort", () => reject(new Error("aborted")));
      }),
    );
    const timedOut = createLocalEmbeddingClient({ timeoutMs: 30, fetchImpl: hangingFetch });
    await expect(timedOut(["hello"])).resolves.toBeNull();

    const badStatus = createLocalEmbeddingClient({
      fetchImpl: (async () => new Response("boom", { status: 500 })) as typeof fetch,
    });
    await expect(badStatus(["hello"])).resolves.toBeNull();

    const badBody = createLocalEmbeddingClient({
      fetchImpl: (async () =>
        new Response(JSON.stringify({ data: [{ wrong: [1, 2] }] }), {
          status: 200,
          headers: { "Content-Type": "application/json" },
        })) as typeof fetch,
    });
    await expect(badBody(["hello"])).resolves.toBeNull();

    const okFetch = vi.fn<typeof fetch>(async () =>
      new Response(JSON.stringify({ data: [{ embedding: [0.25, 0.75] }] }), {
        status: 200,
        headers: { "Content-Type": "application/json" },
      }),
    );
    const okClient = createLocalEmbeddingClient({ endpoint: "http://localhost:9999/v1/", model: "custom-model", fetchImpl: okFetch });
    await expect(okClient(["ping"])).resolves.toEqual([[0.25, 0.75]]);
    expect(okFetch).toHaveBeenCalledTimes(1);
    const [calledUrl, calledInit] = okFetch.mock.calls[0]!;
    expect(calledUrl).toBe("http://localhost:9999/v1/embeddings");
    expect(JSON.parse(String(calledInit?.body))).toEqual({ model: "custom-model", input: ["ping"] });
  });
});

describe("exclusions and deletion cleanup", () => {
  it("never indexes incognito or revoked documents/chunks", async () => {
    const store = memoryStore();
    const before = store.stats();
    expect(
      await store.indexDocument({ text: "incognito secret code", threadId: "t-inc", chunkIdPrefix: "inc", incognito: true }),
    ).toEqual([]);
    expect(
      await store.indexDocument(
        { text: "revoked secret code", threadId: "t-rev", chunkIdPrefix: "rev" },
        { revoked: true },
      ),
    ).toEqual([]);
    expect(
      await store.upsertChunks([{ chunkId: "opt-inc", content: "opt secret code" }], undefined, { incognito: true }),
    ).toEqual([]);
    await store.upsertChunks([
      { chunkId: "flag-inc", content: "flag secret code", incognito: true },
      { chunkId: "flag-rev", content: "flag revoked code", revoked: true },
    ]);
    expect(store.stats()).toEqual(before);
    expect(store.search({ query: "secret code" })).toEqual([]);
  });

  it("deleteByThread and deleteByPath remove rows and their FTS5 index entries", async () => {
    const store = memoryStore();
    await store.indexDocument({
      text: "kumquat orchard harvest details",
      chunkIdPrefix: "doc-a",
      threadId: "t-1",
      path: "/notes/a.md",
    });
    await store.indexDocument({
      text: "papaya smoothie recipe",
      chunkIdPrefix: "doc-b",
      threadId: "t-2",
      path: "/notes/b.md",
    });
    expect(store.stats().totalChunks).toBe(2);
    expect(store.search({ query: "kumquat" }).length).toBeGreaterThan(0);

    expect(store.deleteByThread("t-1")).toBe(1);
    expect(store.stats().totalChunks).toBe(1);
    expect(store.search({ query: "kumquat" })).toEqual([]);

    expect(store.deleteByPath("/notes/b.md")).toBe(1);
    expect(store.stats()).toEqual({ totalChunks: 0, embeddedChunks: 0, sourcesCount: 0 });
    expect(store.search({ query: "papaya" })).toEqual([]);
  });

  it("filters excludedThreadIds and excludedRoots (including revoked roots) before ranking and returning hits", async () => {
    const store = memoryStore();
    await store.upsertChunks([
      {
        chunkId: "secret-1",
        content: "obsidian ledger obsidian ledger obsidian ledger obsidian ledger",
        path: "/revoked/secret.md",
        threadId: "t-secret",
        sourceKind: "file",
        vector: [1, 0],
      },
      {
        chunkId: "secret-2",
        content: "obsidian ledger obsidian ledger obsidian ledger",
        path: "/revoked/sub/nested.md",
        threadId: "t-other",
        sourceKind: "file",
        vector: [0.99, 0.01],
      },
      {
        chunkId: "thread-only",
        content: "obsidian ledger obsidian ledger",
        path: "/allowed/thread.md",
        threadId: "t-secret",
        sourceKind: "file",
        vector: [0.98, 0.02],
      },
      {
        chunkId: "sibling-ok",
        content: "obsidian ledger field guide",
        path: "/revoked-sibling/guide.md",
        threadId: "t-ok",
        sourceKind: "note",
        vector: [0.5, 0.5],
      },
      {
        chunkId: "allowed-ok",
        content: "obsidian ledger notes",
        path: "/allowed/ok.md",
        threadId: "t-ok",
        sourceKind: "file",
        vector: [0.4, 0.6],
      },
    ]);

    const hits = store.search({
      query: "obsidian ledger",
      queryVector: [1, 0],
      topK: 10,
      excludedThreadIds: ["t-secret"],
      excludedRoots: ["/revoked/"],
    });
    const ids = hits.map((hit) => hit.chunkId);
    expect(ids).not.toContain("secret-1");
    expect(ids).not.toContain("secret-2");
    expect(ids).not.toContain("thread-only");
    for (const hit of hits) {
      expect(hit.threadId).not.toBe("t-secret");
      expect(hit.path?.startsWith("/revoked/")).toBe(false);
    }
    expect(ids).toContain("sibling-ok");
    expect(ids).toContain("allowed-ok");

    const kindFiltered = store.search({ query: "obsidian", filterKind: "note" });
    expect(kindFiltered.map((hit) => hit.chunkId)).toEqual(["sibling-ok"]);
  });
});
