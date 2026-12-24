import { describe, expect, it } from "vitest";
import type { RuntimeEvent } from "../contracts.ts";
import { newId } from "../contracts.ts";
import { TextItems } from "./text-items.ts";
import { publicReplyEvent } from "./public-reply.ts";

const base = { threadId: "th-801", turnId: "turn-801", createdAt: new Date().toISOString(), provider: "test" };

function msgItemId(e: RuntimeEvent): string | undefined {
  return e.type === "item.completed" || e.type === "content.delta" ? e.itemId : undefined;
}

describe("801 delivery marker and itemId continuity through bus stamping and public reply", () => {
  it("keeps delivery=delta and gives explicit ACP textItemId one scoped id across delta, item.completed and saved row", () => {
    const items = new TextItems();
    const rawItemId = newId();
    const emitted: RuntimeEvent[] = [
      { ...base, type: "content.delta", streamKind: "assistant_text", delta: "第一段 ", delivery: "delta", itemId: rawItemId } as RuntimeEvent,
      { ...base, type: "content.delta", streamKind: "assistant_text", delta: "第一段收尾", delivery: "delta", itemId: rawItemId } as RuntimeEvent,
      { ...base, type: "item.completed", itemType: "assistant_text", text: "第一段 第一段收尾", itemId: rawItemId } as RuntimeEvent,
    ];
    const stamped = emitted.map((e) => items.stamp(e)).filter((e): e is RuntimeEvent => e !== null);
    const ids = stamped.map(msgItemId);
    expect(ids[0]).toBeTruthy();
    expect(ids[1]).toBe(ids[0]);
    expect(ids[2]).toBe(ids[0]);

    const pub = stamped.map((e) => publicReplyEvent(e));
    expect(pub[0]).toMatchObject({ delivery: "delta", itemId: ids[0] });
    expect(pub[2]).toMatchObject({ type: "item.completed", itemId: ids[0] });
    // Simulated persisted message row (index.ts pushAssistantText): copies completed event.itemId.
    const savedRow = { id: "m-saved-1", turnId: "turn-801", text: "第一段 第一段收尾", itemId: (stamped[2] as { itemId?: string }).itemId };
    expect(savedRow.itemId).toBe((pub[0] as { itemId?: string }).itemId);
  });

  it("keeps delivery=final on whole-packet fallback and binds its completed item to the same id", () => {
    const items = new TextItems();
    const delta = items.stamp({ ...base, type: "content.delta", streamKind: "assistant_text", delta: "整包回答一次到达。", delivery: "final" } as RuntimeEvent)!;
    const done = items.stamp({ ...base, type: "item.completed", itemType: "assistant_text", text: "整包回答一次到达。" } as RuntimeEvent)!;
    const pubDelta = publicReplyEvent(delta) as Extract<RuntimeEvent, { type: "content.delta" }>;
    expect(pubDelta.delivery).toBe("final");
    expect(pubDelta.itemId).toBeTruthy();
    expect(msgItemId(done)).toBe(pubDelta.itemId);
  });

  it("mints distinct ids for separate segments in the same turn and never deduplicates repeated text", () => {
    const items = new TextItems();
    const a1 = items.stamp({ ...base, type: "content.delta", streamKind: "assistant_text", delta: "哈哈", delivery: "delta" } as RuntimeEvent)!;
    const a2 = items.stamp({ ...base, type: "content.delta", streamKind: "assistant_text", delta: "哈哈", delivery: "delta" } as RuntimeEvent)!;
    expect(a2).not.toBeNull(); // Repeated text is never deduplicated by text.
    expect(msgItemId(a1)).toBe(msgItemId(a2));
    items.stamp({ ...base, type: "item.started", itemType: "tool", itemId: "tool-1", title: "ls" } as RuntimeEvent);
    const b1 = items.stamp({ ...base, type: "content.delta", streamKind: "assistant_text", delta: "工具后继续", delivery: "delta" } as RuntimeEvent)!;
    expect(msgItemId(b1)).not.toBe(msgItemId(a1));
  });
});
