// Narrow a prefix of *already member-filtered* /api/bots data. Never reorder,
// skip or authorize a row here: the Android projection still owns eligibility,
// the 100 visible-row cap, and the final grant/epoch check.
const fields = [
  "id", "name", "threadId", "title", "hidden", "sidebarHidden", "archived", "archivedAt",
  "private", "movedTo", "outside", "shared", "botApi", "sharedChat", "closedBy", "busy",
  "activity", "unread", "updatedAt", "turnStartedAt", "heldUnread",
] as const;

function metadata(row: object): Record<string, unknown> {
  const view: Record<string, unknown> = {};
  const input = row as Record<string, unknown>;
  for (const key of fields) {
    const value = input[key];
    if (value === undefined || value === null) continue;
    // Presence is significant for non-scalar visibility flags. Preserve it
    // without serializing nested collaboration, credential or history data.
    view[key] = typeof value === "object" ? true : value;
  }
  return view;
}

export function phoneIndexPrefix<T>(
  bots: readonly T[], shown: (bot: T) => object & { tasks?: readonly object[] | null },
) {
  const result: Record<string, unknown>[] = [];
  let left = 128;
  for (const bot of bots) {
    if (left === 0) return { bots: result, phoneIndexMore: true };
    const visible = shown(bot);
    const tasks = visible.tasks ?? [];
    left--;
    const prefix = tasks.slice(0, left);
    result.push({ ...metadata(visible), tasks: prefix.map(metadata) });
    if (prefix.length < tasks.length) return { bots: result, phoneIndexMore: true };
    left -= prefix.length;
  }
  return { bots: result, phoneIndexMore: false };
}
