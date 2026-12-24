import { mkdtempSync, rmSync } from "node:fs";
import { tmpdir } from "node:os";
import { join } from "node:path";
import { afterEach, describe, expect, it, vi } from "vitest";
import { parseForkRequest } from "./routes/fork-request.ts";

let home: string;

async function freshStore() {
  home = mkdtempSync(join(tmpdir(), "omb-forks-600-"));
  vi.resetModules();
  vi.stubEnv("HOME", home);
  vi.stubEnv("USERPROFILE", home);
  const { Store } = await import("./store.ts");
  return new Store(() => ({ instanceId: "claude", model: "m" }));
}

afterEach(async () => {
  if (home) {
    const { closeMessageDb } = await import("./message-db.ts");
    closeMessageDb();
    vi.unstubAllEnvs();
    rmSync(home, { recursive: true, force: true });
  }
});

describe("600 F1 forks from any message", () => {
  it("parses messageId + branchLeafId + title + clientRequestId", () => {
    expect(parseForkRequest({
      messageId: "msg-21",
      branchLeafId: "leaf-9",
      title: "  Three-minute pitch  ",
      clientRequestId: "fork_req_12345678",
    }, true)).toEqual({
      messageId: "msg-21",
      branchLeafId: "leaf-9",
      title: "Three-minute pitch",
      clientRequestId: "fork_req_12345678",
    });
    expect(parseForkRequest({ messageId: "msg-21", latest: true }, true)).toBeNull();
    expect(parseForkRequest({ messageId: "msg-21", clientRequestId: "bad" }, true)).toBeNull();
  });

  it("forks twice from message 21, sub-forks, deduplicates retries, and preserves original 40 messages", async () => {
    const store = await freshStore();
    const bot = store.createBot();
    const { threadId: mainThreadId } = store.createTask(bot.id, "Main 40")!;
    const msgs = [];
    for (let i = 1; i <= 40; i++) {
      msgs.push(store.appendMessage(mainThreadId, {
        role: i % 2 === 1 ? "user" : "bot",
        kind: "text",
        text: `Synthetic message ${i}`,
      }));
    }
    const msg21 = msgs[20]!;
    let dedup = false;
    const forkA = store.forkTask(bot.id, mainThreadId, msg21.id, undefined, {
      title: "Short 3-min branch",
      clientRequestId: "req_double_click_1",
      onDeduplicated: () => { dedup = true; },
    });
    expect(forkA).toBeTruthy();
    expect(forkA!.title).toBe("Short 3-min branch");
    expect(dedup).toBe(false);
    expect(store.activePath(forkA!.threadId).map((m) => m.id)).toEqual(msgs.slice(0, 21).map((m) => m.id));

    // Idempotent retry (double-click or timeout re-check) must return the exact same thread.
    const forkARetry = store.forkTask(bot.id, mainThreadId, msg21.id, undefined, {
      title: "Short 3-min branch",
      clientRequestId: "req_double_click_1",
      onDeduplicated: () => { dedup = true; },
    });
    expect(dedup).toBe(true);
    expect(forkARetry?.threadId).toBe(forkA!.threadId);

    // Second independent branch from message 21.
    const forkB = store.forkTask(bot.id, mainThreadId, msg21.id, undefined, {
      title: "Alternate branch B",
      clientRequestId: "req_branch_b_2",
    });
    expect(forkB).toBeTruthy();
    expect(forkB!.threadId).not.toBe(forkA!.threadId);

    // Sub-fork from forkA, then delete sub-fork without harming main or forkA.
    const subMsg = store.appendMessage(forkA!.threadId, { role: "user", kind: "text", text: "Sub-branch follow-up" });
    const subFork = store.forkTask(bot.id, forkA!.threadId, subMsg.id, undefined, { title: "Sub branch" });
    expect(subFork).toBeTruthy();
    store.deleteTask(bot.id, subFork!.threadId);
    expect(store.taskByThread(bot.id, mainThreadId)).toBeTruthy();
    expect(store.activePath(mainThreadId)).toHaveLength(40);
    expect(store.taskByThread(bot.id, forkA!.threadId)).toBeTruthy();
  });

  it("refuses unsettled messages and cross-bot/cross-thread message ids without falling back to latest", async () => {
    const store = await freshStore();
    const botA = store.createBot();
    const botB = store.createBot();
    const settled = store.appendMessage(botA.threadId, { role: "user", kind: "text", text: "Settled" });
    const unsettled = store.appendMessage(botA.threadId, {
      role: "bot",
      kind: "text",
      text: "Streaming...",
      turnId: "turn-1",
      turnTerminal: false,
      requestPending: true,
    });
    const otherMsg = store.appendMessage(botB.threadId, { role: "user", kind: "text", text: "Other workspace" });

    let unsettledFlag = false;
    expect(store.forkTask(botA.id, botA.threadId, unsettled.id, undefined, {
      onUnsettled: () => { unsettledFlag = true; },
    })).toBeNull();
    expect(unsettledFlag).toBe(true);

    // Cross-thread messageId on botA must be rejected, never coerced to settled!
    expect(store.forkTask(botA.id, botA.threadId, otherMsg.id)).toBeNull();
    expect(settled.id).toBeTruthy();
  });
});
