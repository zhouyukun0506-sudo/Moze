import { userError } from "../user-errors.ts";
import { markNotificationLogRead, recentNotificationLog } from "../message-db.ts";
import type { NotificationLogEntry } from "../../shared/notification.ts";
import { ownerOrAdmin, type RequestAuth } from "../request-auth.ts";
import { PASS, type RouteHandler } from "./table.ts";

/** Whether an entry is in one request's list; `reader` is the person whose own read marks it reads and writes (a Team
 * Cloud: `read_by` on the feed's row, never sent; a mark made before stays read), absent where an entry has one mark. */
export type NotificationListing = ((entry: NotificationLogEntry) => boolean) & { reader?: string };

/** Opening a conversation reads the notifications its opener's list shows, so every open app of theirs drops them too:
 * on a Team Cloud only the opener's. */
export function readThreadNotifications(threadId: string, broadcast: (payload: Record<string, unknown>, options?: { person?: string }) => void,
  listed: NotificationListing): void {
  const { reader } = listed;
  const ids = recentNotificationLog(undefined, reader).filter((entry) => entry.threadId === threadId && !entry.read && listed(entry)).map((entry) => entry.id);
  if (!ids.length) return;
  const payload = { kind: "notifications.read", threadId, ids };
  if (reader === undefined) {
    markNotificationLogRead(ids);
    broadcast(payload);
  } else {
    markNotificationLogRead(ids, reader);
    broadcast(payload, { person: reader });
  }
}

/** Whether a notification is in a request's own list. `shown`: on a Team Cloud another person's private chat's
 * notifications are theirs alone, an admin's list included. `reaches`: an ask only its person. `reader`: on a Team Cloud
 * the person signed in, whose read marks are their own. */
export function notificationListedFor(shown: (auth: RequestAuth) => (threadId: string) => boolean = () => () => true,
  reaches: (auth: RequestAuth, entry: NotificationLogEntry) => boolean = () => true,
  reader: (auth: RequestAuth) => string | null = () => null) {
  return (auth: RequestAuth): NotificationListing => {
    const seen = shown(auth);
    const admin = ownerOrAdmin(auth);
    const person = reader(auth);
    const listed = (entry: NotificationLogEntry) => (entry.kind !== "spend" || admin) && (!entry.threadId || seen(entry.threadId)) && reaches(auth, entry);
    return person === null ? listed : Object.assign(listed, { reader: person });
  };
}

export type NotificationListed = ReturnType<typeof notificationListedFor>;

// Opaque (time, id) cursor: strictly ordered even when several entries share a millisecond.
type NotificationCursor = [number, string];
function encodeCursor(entry: NotificationLogEntry): string {
  return Buffer.from(JSON.stringify([entry.at, entry.id])).toString("base64url");
}
function decodeCursor(raw: string): NotificationCursor | undefined {
  if (/^\d{1,16}$/.test(raw)) {
    const at = Number(raw);
    return Number.isSafeInteger(at) ? [at, ""] : undefined;
  }
  const plain = raw.indexOf(":");
  if (plain > 0) {
    const at = Number(raw.slice(0, plain));
    if (Number.isSafeInteger(at) && raw.slice(plain + 1)) return [at, raw.slice(plain + 1)];
  }
  try {
    const value = JSON.parse(Buffer.from(raw, "base64url").toString("utf8"));
    if (!Array.isArray(value) || value.length !== 2) return;
    const [at, id] = value;
    if (typeof at !== "number" || !Number.isFinite(at) || typeof id !== "string" || !id) return;
    return [at, id];
  } catch {
    return;
  }
}
function compareCursor(a: NotificationCursor, b: NotificationCursor): number {
  return a[0] - b[0] || (a[1] < b[1] ? -1 : a[1] > b[1] ? 1 : 0);
}

export function createNotificationRoutes(deps: { recent(reader?: string): NotificationLogEntry[]; markRead(ids: readonly string[], reader?: string): void } = {
  recent: (reader) => recentNotificationLog(undefined, reader),
  markRead: markNotificationLogRead,
}, listed: NotificationListed = notificationListedFor()): RouteHandler {
  const visible = (listing: NotificationListing) => deps.recent(listing.reader).filter(listing);
  const markRead = (ids: string[], reader: string | undefined) => (reader === undefined ? deps.markRead(ids) : deps.markRead(ids, reader));
  return async ({ res, url, path, method, auth, json }) => {
    if (method === "GET" && path === "/api/notifications") {
      const notifications = visible(listed(auth));
      const afterRaw = url?.searchParams?.get("after") ?? null;
      if (!afterRaw) {
        let newest = notifications[0];
        for (const entry of notifications) {
          if (newest && compareCursor([entry.at, entry.id], [newest.at, newest.id]) > 0) newest = entry;
        }
        const cursor = newest ? encodeCursor(newest) : undefined;
        return json(res, 200, { notifications, ...(cursor ? { cursor } : {}) });
      }
      const anchor = notifications.find((entry) => entry.id === afterRaw);
      const after = decodeCursor(afterRaw) ?? (anchor ? [anchor.at, anchor.id] as NotificationCursor : undefined);
      if (!after) return json(res, 400, { error: "Invalid notification cursor" });
      const newer = notifications
        .filter((entry) => after[1] === ""
          ? entry.at > after[0]
          : compareCursor([entry.at, entry.id], after) > 0)
        .sort((a, b) => compareCursor([b.at, b.id], [a.at, a.id]));
      const newest = newer[0];
      return json(res, 200, { notifications: newer, cursor: newest ? encodeCursor(newest) : afterRaw });
    }
    if (method !== "POST") return PASS;
    const listing = listed(auth);
    if (path === "/api/notifications/read-all") {
      const unread = visible(listing).filter((entry) => !entry.read).map((entry) => entry.id);
      if (unread.length) markRead(unread, listing.reader);
      return json(res, 200, { ok: true });
    }
    const m = path.match(/^\/api\/notifications\/([\w-]+)\/read$/);
    if (!m) return PASS;
    if (!visible(listing).some((entry) => entry.id === m[1])) return json(res, 404, userError("serverError.notification.missing"));
    markRead([m[1]!], listing.reader);
    return json(res, 200, { ok: true });
  };
}
