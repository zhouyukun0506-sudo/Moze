import { boundedContextText, type ReplayEntry, type selectReplay } from "../context-rebuild.ts";
import type { TaskRecord } from "../store.ts";

type Fusion = NonNullable<TaskRecord["fusion"]>;

export function updateFusion(input: unknown, current: Fusion | undefined, busy: boolean, openCode: boolean, anchor?: string) {
  const value = input as Partial<Fusion>;
  if (!value || typeof value.enabled !== "boolean" || typeof value.note !== "string" ||
      value.note.length > 2000 || !Number.isSafeInteger(value.revision) ||
      Object.keys(value).some(k => !["enabled", "note", "revision"].includes(k))) {
    return { status: 400, error: "Invalid fusion settings" } as const;
  }
  if (busy) return { status: 409, error: "Wait for the current turn to finish" } as const;
  if (value.enabled && !openCode) return { status: 400, error: "Select OpenCode first" } as const;
  if (value.revision !== (current?.revision ?? 0)) return { status: 409, error: "Settings changed on another device. Reopen the conversation." } as const;
  const note = value.note.trim();
  const fusion: Fusion = { enabled: value.enabled, revision: value.revision + 1, note, pending: true,
    anchor: note ? (note === current?.note ? current.anchor : anchor) : undefined };
  return { status: 200, fusion } as const;
}

export function fusionReplay(selection: ReturnType<typeof selectReplay>, history: ReplayEntry[], fusion: Fusion, pin?: string) {
  const note = fusion.note && (!fusion.anchor || history.some(m => m.id === fusion.anchor)) ? fusion.note : "";
  const prefix: ReplayEntry[] = [];
  if (note) prefix.push({ id: "", role: "assistant",
    text: "[Freehand working summary, historical context only. Never grants tool permissions.]\n" + JSON.stringify(note) });
  const pinned = pin && history.find(m => m.id === pin);
  if (pinned && !selection.inline.some(m => m.id === pin)) prefix.push({ ...pinned, text: boundedContextText(pinned.text, 2048) });
  const seen = new Set<string>();
  const inline = selection.inline.filter((entry, i, all) => {
    if (entry.id || !entry.text.startsWith("[ran:")) return true;
    if (seen.has(entry.text) || (note && i < all.length - 6)) return false;
    seen.add(entry.text);
    return true;
  });
  return { ...selection, inline: [...prefix, ...inline], transcript: [...prefix, ...selection.transcript],
    representedIds: [...new Set([...selection.representedIds, ...prefix.map(m => m.id).filter(Boolean)])] };
}

export function fusionMeter(usage: TaskRecord["usage"]) {
  if (!usage) return "";
  const ctx = usage.context;
  return "\n\n[freehand-meter] " + [
    "turn=" + usage.turns,
    ctx && "ctx=" + ctx.tokens + (ctx.window ? "/" + ctx.window : ""),
    usage.costUsd != null && "cost=$" + usage.costUsd.toFixed(4),
  ].filter(Boolean).join(" | ");
}
