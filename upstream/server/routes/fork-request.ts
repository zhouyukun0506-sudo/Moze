import { userError } from "../user-errors.ts";

export interface ForkRequest {
  messageId?: string;
  branchLeafId?: string;
  title?: string;
  clientRequestId?: string;
}

const CLIENT_REQ_ID_RE = /^[A-Za-z0-9_.:-]{8,128}$/;

function parseForkTitle(raw: unknown): string | undefined | null {
  if (raw === undefined) return undefined;
  if (typeof raw !== "string") return null;
  // eslint-disable-next-line no-control-regex
  const cleaned = raw.replace(/[\u0000-\u001f\u007f]/g, " ").trim().slice(0, 80);
  return cleaned.length > 0 ? cleaned : null;
}

function parseClientRequestId(raw: unknown): string | undefined | null {
  if (raw === undefined) return undefined;
  if (typeof raw !== "string" || !CLIENT_REQ_ID_RE.test(raw)) return null;
  return raw;
}

export function parseForkRequest(body: unknown, allowBranch = false): ForkRequest | null {
  if (!body || typeof body !== "object" || Array.isArray(body)) return null;
  const record = body as Record<string, unknown>;
  const allowedKeys = allowBranch
    ? new Set(["messageId", "latest", "branchLeafId", "title", "clientRequestId"])
    : new Set(["messageId", "latest", "title", "clientRequestId"]);
  for (const key of Object.keys(record)) {
    if (!allowedKeys.has(key)) return null;
  }
  const hasMessageId = "messageId" in record && record.messageId !== undefined;
  const hasLatest = "latest" in record && record.latest !== undefined;
  if (hasMessageId === hasLatest) return null;

  const title = parseForkTitle(record.title);
  if (title === null) return null;
  const clientRequestId = parseClientRequestId(record.clientRequestId);
  if (clientRequestId === null) return null;

  let branchLeafId: string | undefined;
  if (allowBranch && "branchLeafId" in record && record.branchLeafId !== undefined) {
    if (typeof record.branchLeafId !== "string" || !record.branchLeafId) return null;
    branchLeafId = record.branchLeafId;
  }

  if (hasMessageId) {
    if (typeof record.messageId !== "string" || !record.messageId) return null;
    return {
      messageId: record.messageId,
      ...(branchLeafId !== undefined ? { branchLeafId } : {}),
      ...(title !== undefined ? { title } : {}),
      ...(clientRequestId !== undefined ? { clientRequestId } : {}),
    };
  }
  if (record.latest !== true) return null;
  return {
    ...(branchLeafId !== undefined ? { branchLeafId } : {}),
    ...(title !== undefined ? { title } : {}),
    ...(clientRequestId !== undefined ? { clientRequestId } : {}),
  };
}

export const FORK_BUSY = userError("serverError.forkBusy");
export const FORK_NO_TEXT = userError("serverError.forkNoText");
export const FORK_NOT_SETTLED = "This message is still running or not settled yet. Wait for it to finish before branching.";
