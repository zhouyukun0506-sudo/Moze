// POST /api/moze/follow-up/mail
// Bounded, read-only evidence check for one explicitly bound mail account and
// thread. It never sends, labels, archives or mutates mail. An unavailable
// source is reported as unavailable, never as "the other side did not reply".
import { z } from "zod";

import type { AppConfig } from "../config.ts";
import type * as Composio from "../composio.ts";
import {
  createConnectedReads,
  SourceError,
  type MailApp,
  type ReadApp,
} from "../connected-reads.ts";
import { PASS, type RouteHandler } from "./table.ts";

export interface MozeFollowUpMailDeps {
  cfg(): AppConfig;
  composio: Pick<typeof Composio, "configured" | "connectedServices" | "relayMcp">;
  now?: () => number;
}

const requestBody = z.object({
  service: z.enum(["gmail", "outlook"]),
  account: z.string().trim().regex(/^[A-Za-z0-9_.@:+-]{1,200}$/),
  threadId: z.string().trim().regex(/^[A-Za-z0-9_.:=+@/-]{1,512}$/),
  sinceMs: z.number().finite().nonnegative(),
}).strict();

const MAX_LOOKBACK_MS = 90 * 24 * 60 * 60 * 1000;
const MAX_TEXT = 2000;

function record(value: unknown): Record<string, unknown> | undefined {
  return value && typeof value === "object" && !Array.isArray(value)
    ? value as Record<string, unknown>
    : undefined;
}

function clip(value: string, max: number): string {
  const compact = value.replace(/[ \t]+/g, " ").replace(/\n{3,}/g, "\n\n").trim();
  return Array.from(compact).slice(0, max).join("");
}

function senderAddress(from: string): string {
  const candidate = (/<([^<>\s]+@[^<>\s]+)>/.exec(from)?.[1] ?? from).trim().toLowerCase();
  return /^[\w.+][\w.+-]*@[\w-]+(?:\.[\w-]+)+$/.test(candidate) ? candidate : "";
}

function accountEmail(row: Record<string, unknown> | undefined): string {
  if (!row) return "";
  for (const key of ["alias", "email", "address"] as const) {
    const value = row[key];
    if (typeof value === "string" && /^[\w.+][\w.+-]*@[\w-]+(?:\.[\w-]+)+$/.test(value.trim())) {
      return value.trim().toLowerCase();
    }
  }
  return "";
}

export function createMozeFollowUpRoutes(deps: MozeFollowUpMailDeps): RouteHandler {
  const now = deps.now ?? Date.now;
  return async ({ req, res, path, method, auth, json, readBody }) => {
    if (path !== "/api/moze/follow-up/mail") return PASS;
    res.setHeader("Cache-Control", "no-store");
    if (method !== "POST") return json(res, 405, { ok: false, code: "method_not_allowed" });
    if (!auth.scopes.includes("admin")) return json(res, 403, { ok: false, code: "denied" });
    if (!String(req.headers["content-type"] ?? "").toLowerCase().startsWith("application/json")) {
      return json(res, 415, { ok: false, code: "content_type" });
    }
    const parsed = requestBody.safeParse(await readBody(req, 16_384));
    if (!parsed.success) {
      return json(res, 400, { ok: false, code: "invalid", messages: [] });
    }
    const { service, account, threadId } = parsed.data;
    const current = now();
    const sinceMs = Math.max(parsed.data.sinceMs, current - MAX_LOOKBACK_MS);
    const config = deps.cfg();
    if (!deps.composio.configured(config)) {
      return json(res, 200, {
        ok: false,
        code: "not_configured",
        service,
        accountId: account,
        threadId,
        messages: [],
      });
    }

    let services: Awaited<ReturnType<typeof deps.composio.connectedServices>>;
    try {
      services = await deps.composio.connectedServices(config);
    } catch {
      return json(res, 200, {
        ok: false,
        code: "source_unavailable",
        service,
        accountId: account,
        threadId,
        messages: [],
      });
    }
    const appService = services[service] as
      | { connected?: boolean; accounts?: unknown[] }
      | undefined;
    const rows = (appService?.accounts ?? []).flatMap((raw) => {
      const row = record(raw);
      return row ? [row] : [];
    });
    const selected = rows.find((row) => row.id === account);
    if (!selected) {
      return json(res, 200, {
        ok: false,
        code: "account_not_found",
        service,
        accountId: account,
        threadId,
        messages: [],
      });
    }
    const active = /^active$/i.test(String(selected.status ?? ""));
    if (!active) {
      return json(res, 200, {
        ok: false,
        code: "source_revoked",
        service,
        accountId: account,
        threadId,
        messages: [],
      });
    }

    const app = service as MailApp;
    const reads = createConnectedReads({
      connected: async () => ({ [app]: true }) as Partial<Record<ReadApp, boolean>>,
      accounts: async () => ({ [app]: account }) as Partial<Record<ReadApp, string>>,
      relay: (payload, session, signal) =>
        deps.composio.relayMcp(config, payload as never, session, undefined, signal),
    });
    const session = reads.session();
    if (!session.threadMessages) {
      return json(res, 200, {
        ok: false,
        code: "source_unavailable",
        service,
        accountId: account,
        threadId,
        messages: [],
      });
    }

    try {
      const headers = await session.threadMessages(app, threadId);
      const relevant = headers
        .filter((header) => header.at >= sinceMs)
        .sort((a, b) => b.at - a.at)
        .slice(0, 20);
      let bodyFetches = 0;
      const messages: Array<Record<string, unknown>> = [];
      for (const header of relevant) {
        let text = header.preview;
        if (!text && bodyFetches < 5) {
          bodyFetches++;
          try {
            const body = app === "gmail"
              ? await session.messageBody(header.id)
              : await session.outlookBody(header.id);
            if (body) text = body;
          } catch {
            // Preview remains empty; the client ignores empty text rather than guessing.
          }
        }
        messages.push({
          id: header.id,
          threadId: header.threadId || threadId,
          at: header.at,
          from: header.from,
          senderAddress: senderAddress(header.from),
          to: header.to ?? "",
          cc: header.cc ?? "",
          subject: header.subject,
          preview: clip(header.preview, 300),
          text: clip(text, MAX_TEXT),
          app,
          ...(header.link ? { link: header.link } : {}),
        } satisfies Record<string, unknown>);
      }
      let mailboxAddress = accountEmail(selected);
      if (app === "gmail") {
        try {
          mailboxAddress = await session.address();
        } catch {
          // Keep the inventory alias when present.
        }
      }
      return json(res, 200, {
        ok: true,
        service,
        accountId: account,
        threadId,
        mailboxAddress: mailboxAddress || null,
        checkedAtMs: now(),
        readSinceMs: sinceMs,
        messages,
      });
    } catch (error) {
      const signedOut = error instanceof SourceError && error.signedOut;
      return json(res, 200, {
        ok: false,
        code: signedOut ? "source_revoked" : "source_unavailable",
        service,
        accountId: account,
        threadId,
        messages: [],
      });
    }
  };
}
