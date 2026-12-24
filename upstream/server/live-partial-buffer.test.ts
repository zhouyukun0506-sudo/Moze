import { describe, expect, it } from "vitest";
import { LiveAssistantPartialBuffer } from "./live-partial-buffer.ts";

describe("LiveAssistantPartialBuffer", () => {
  it("keeps only deltas after the last item.completed and drains once", () => {
    const buf = new LiveAssistantPartialBuffer();
    buf.recordDelta("t1", "前半段");
    buf.recordDelta("t1", "完整。");
    buf.markCompleted("t1");
    expect(buf.takeUnflushed("t1")).toBe("");
    buf.recordDelta("t1", "第二段已输出");
    buf.recordDelta("t1", "但被打断的半截");
    expect(buf.takeUnflushed("t1")).toBe("第二段已输出但被打断的半截");
    expect(buf.takeUnflushed("t1")).toBe("");
  });

  it("trims whitespace-only tails and isolates threads", () => {
    const buf = new LiveAssistantPartialBuffer();
    buf.recordDelta("a", "A 的正文");
    buf.recordDelta("b", "   \n  ");
    expect(buf.takeUnflushed("b")).toBe("");
    expect(buf.takeUnflushed("a")).toBe("A 的正文");
  });

  it("bounds memory on very long streams without corrupting offsets", () => {
    const buf = new LiveAssistantPartialBuffer(100);
    for (let i = 0; i < 30; i++) buf.recordDelta("t", "0123456789");
    buf.markCompleted("t");
    buf.recordDelta("t", "TAIL-20-CHARS");
    expect(buf.takeUnflushed("t")).toBe("TAIL-20-CHARS");
  });
});
