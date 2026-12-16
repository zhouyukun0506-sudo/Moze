import { expect, it } from "vitest";
import { selectReplay, type ReplayEntry } from "../context-rebuild.ts";
import { fusionMeter, fusionReplay, updateFusion } from "./fusion.ts";

const note = { revision: 1, note: "first branch", enabled: true };
const history: ReplayEntry[] = [
  { id: "pin", role: "user", text: "preserve constraints" },
  { id: "a", role: "assistant", text: "some text" },
  { id: "b", role: "user", text: "continue" },
];

it("validates thread edits without accepting arbitrary history or overwriting another device", () => {
  expect(updateFusion(note, note, true, true).status).toBe(409);
  expect(updateFusion(note, undefined, false, true).status).toBe(409);
  expect(updateFusion(note, note, false, false).status).toBe(400);
  expect(updateFusion({ ...note, role: "user" }, note, false, true).status).toBe(400);
  expect(updateFusion({ ...note, note: "a".repeat(2001) }, note, false, true).status).toBe(400);
  expect(updateFusion({ ...note, note: "updated" }, note, false, true, "b")).toMatchObject({
    status: 200, fusion: { revision: 2, pending: true, anchor: "b" },
  });
});
it("leaves the original untouched, retains pins and suppresses summaries from abandoned branches", () => {
  const selected = selectReplay(history, { maxMessages: 1 });
  const withNote = fusionReplay(selected, history, { ...note, anchor: "b" }, "pin");
  expect(withNote.inline.slice(2)).toEqual(selected.inline);
  expect(withNote.inline[1]).toEqual(history[0]);
  expect(withNote.inline[0]?.role).toBe("assistant");
  expect(withNote.inline[0]?.text).toContain("first branch");
  expect(fusionReplay(selected, history, { ...note, anchor: "other" }).inline).toEqual(selected.inline);
  expect(selected.inline.some(m => m.id === "pin")).toBe(false);
});
it("meters only reported usage", () => {
  expect(fusionMeter(undefined)).toBe("");
  expect(fusionMeter({ input: 1, output: 1, turns: 2, context: { tokens: 100 }, costUsd: null })).toBe("\n\n[freehand-meter] turn=2 | ctx=100");
});
