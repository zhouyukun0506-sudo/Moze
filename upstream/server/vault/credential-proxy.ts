// Least-privilege, host- and tool-scoped credential proxy.
// Bots/tools receive only an opaque handle (`moze_cred_...`); the raw secret is
// read JIT from VaultStore, injected only into requests matching exact bot, tool,
// host, TTL and usage count limits, and scrubbed from every returned body and audit row.
import { randomBytes } from "node:crypto";
import { redactSecretsInText } from "../../shared/redact.ts";
import { type VaultStore } from "../vault-store.ts";

const DEFAULT_TTL_MS = 5 * 60_000;
const MAX_TTL_MS = 30 * 60_000;
const DEFAULT_MAX_USES = 20;
const MAX_AUDIT_ENTRIES = 500;
const HOST_RE = /^[a-z0-9](?:[a-z0-9.-]*[a-z0-9])?$/i;

export class CredentialProxyError extends Error {
  readonly code: string;
  readonly status: number;

  constructor(code: string, message: string, status = 403) {
    super(message);
    this.name = "CredentialProxyError";
    this.code = code;
    this.status = status;
  }
}

export interface CredentialProxyGrant {
  handle: string;
  secretId: string;
  botId: string;
  toolName: string;
  allowedHosts: string[];
  headerName: string;
  headerPrefix: string;
  expiresAtMs: number;
  maxUses: number;
  uses: number;
  revoked: boolean;
  createdAtMs: number;
}

export interface CredentialProxyHandle {
  handle: string;
  secretId: string;
  botId: string;
  toolName: string;
  allowedHosts: string[];
  expiresAtMs: number;
  maxUses: number;
}

export interface CredentialProxyAuditEntry {
  atMs: number;
  handlePrefix: string;
  secretId: string;
  botId: string;
  toolName: string;
  host?: string;
  method?: string;
  decision: "issued" | "allowed" | "denied" | "revoked";
  status?: number;
  reason?: string;
}

export interface IssueProxyGrantInput {
  secretId: string;
  botId: string;
  toolName: string;
  allowedHosts: string[];
  ttlMs?: number;
  maxUses?: number;
  headerName?: string;
  headerPrefix?: string;
}

export interface ExecuteProxyInput {
  handle: string;
  botId: string;
  toolName: string;
  url: string;
  method?: string;
  headers?: Record<string, string>;
  body?: string;
}

function normalizeHost(raw: string): string {
  const host = raw.trim().toLowerCase().replace(/^\[|\]$/g, "");
  if (!host || host.includes("*") || host.includes("/") || host.includes("@") || host.includes(":")) {
    throw new CredentialProxyError("invalid_host", `Invalid allowed host: ${raw}`, 400);
  }
  if (!HOST_RE.test(host)) {
    throw new CredentialProxyError("invalid_host", `Invalid allowed host: ${raw}`, 400);
  }
  return host;
}

function scrubValue(text: string, secretValue: string): string {
  let out = redactSecretsInText(text);
  if (secretValue && secretValue.length >= 4 && out.includes(secretValue)) {
    out = out.split(secretValue).join("[REDACTED]");
  }
  return out;
}

export class CredentialProxyManager {
  private readonly vault: Pick<VaultStore, "secret" | "listSecrets">;
  private readonly now: () => number;
  private readonly fetchImpl: typeof fetch;
  private readonly grants = new Map<string, CredentialProxyGrant>();
  private readonly audits: CredentialProxyAuditEntry[] = [];

  constructor(options: {
    vault: Pick<VaultStore, "secret" | "listSecrets">;
    now?: () => number;
    fetchImpl?: typeof fetch;
  }) {
    this.vault = options.vault;
    this.now = options.now ?? Date.now;
    this.fetchImpl = options.fetchImpl ?? fetch;
  }

  private pushAudit(entry: CredentialProxyAuditEntry): void {
    this.audits.push(entry);
    if (this.audits.length > MAX_AUDIT_ENTRIES) {
      this.audits.splice(0, this.audits.length - MAX_AUDIT_ENTRIES);
    }
  }

  issue(input: IssueProxyGrantInput): CredentialProxyHandle {
    const secretId = input.secretId.trim();
    const botId = input.botId.trim();
    const toolName = input.toolName.trim();
    if (!secretId || !botId || !toolName) {
      throw new CredentialProxyError("invalid_grant", "secretId, botId, and toolName are required", 400);
    }
    if (!Array.isArray(input.allowedHosts) || input.allowedHosts.length === 0) {
      throw new CredentialProxyError("invalid_host", "At least one allowed host is required", 400);
    }
    const allowedHosts = Array.from(new Set(input.allowedHosts.map(normalizeHost)));
    const stored = this.vault.secret(secretId);
    if (!stored) {
      throw new CredentialProxyError("secret_not_found", "Secret not found or not accessible", 404);
    }
    const ttlMs = Math.min(Math.max(Math.floor(input.ttlMs ?? DEFAULT_TTL_MS), 1_000), MAX_TTL_MS);
    const maxUses = Math.min(Math.max(Math.floor(input.maxUses ?? DEFAULT_MAX_USES), 1), 1_000);
    const headerName = (input.headerName?.trim() || "authorization").toLowerCase();
    if (!/^[a-z0-9-]+$/i.test(headerName)) {
      throw new CredentialProxyError("invalid_header", "Invalid headerName", 400);
    }
    const headerPrefix = input.headerPrefix !== undefined ? input.headerPrefix : (headerName === "authorization" ? "Bearer " : "");
    const now = this.now();
    const handle = `moze_cred_${randomBytes(24).toString("hex")}`;
    const grant: CredentialProxyGrant = {
      handle,
      secretId,
      botId,
      toolName,
      allowedHosts,
      headerName,
      headerPrefix,
      expiresAtMs: now + ttlMs,
      maxUses,
      uses: 0,
      revoked: false,
      createdAtMs: now,
    };
    this.grants.set(handle, grant);
    this.pushAudit({
      atMs: now,
      handlePrefix: handle.slice(0, 16),
      secretId,
      botId,
      toolName,
      decision: "issued",
    });
    return {
      handle,
      secretId,
      botId,
      toolName,
      allowedHosts: [...allowedHosts],
      expiresAtMs: grant.expiresAtMs,
      maxUses,
    };
  }

  async execute(input: ExecuteProxyInput): Promise<{ ok: boolean; status: number; headers: Record<string, string>; body: string }> {
    const now = this.now();
    const grant = this.grants.get(input.handle);
    if (!grant) {
      this.pushAudit({
        atMs: now,
        handlePrefix: String(input.handle).slice(0, 16),
        secretId: "",
        botId: input.botId,
        toolName: input.toolName,
        decision: "denied",
        reason: "unknown_handle",
      });
      throw new CredentialProxyError("unknown_handle", "Credential proxy handle is invalid", 403);
    }
    const deny = (code: string, reason: string, host?: string, method?: string): never => {
      this.pushAudit({
        atMs: now,
        handlePrefix: grant.handle.slice(0, 16),
        secretId: grant.secretId,
        botId: input.botId,
        toolName: input.toolName,
        ...(host ? { host } : {}),
        ...(method ? { method } : {}),
        decision: "denied",
        reason,
      });
      throw new CredentialProxyError(code, reason, 403);
    };
    if (grant.revoked) deny("handle_revoked", "Credential proxy handle has been revoked");
    if (grant.expiresAtMs <= now) deny("handle_expired", "Credential proxy handle has expired");
    if (grant.botId !== input.botId) deny("bot_mismatch", "Credential proxy handle is not granted to this bot");
    if (grant.toolName !== input.toolName) deny("tool_mismatch", "Credential proxy handle is not granted to this tool");
    if (grant.uses >= grant.maxUses) deny("handle_exhausted", "Credential proxy handle usage limit reached");

    let parsedUrl: URL;
    try {
      parsedUrl = new URL(input.url);
    } catch {
      deny("invalid_url", "Invalid target URL");
      throw new Error("unreachable");
    }
    if (parsedUrl.protocol !== "http:" && parsedUrl.protocol !== "https:") {
      deny("invalid_protocol", "Only http and https URLs are permitted", parsedUrl.hostname);
    }
    const targetHost = parsedUrl.hostname.toLowerCase().replace(/^\[|\]$/g, "");
    const method = (input.method?.trim() || "GET").toUpperCase();
    if (!grant.allowedHosts.includes(targetHost)) {
      deny("host_not_allowed", `Host ${targetHost} is not allowed by this credential handle`, targetHost, method);
    }

    const stored = this.vault.secret(grant.secretId);
    if (!stored) {
      deny("secret_unavailable", "Referenced secret is no longer available", targetHost, method);
    }

    const outHeaders = new Headers();
    for (const [k, v] of Object.entries(input.headers ?? {})) {
      if (k.toLowerCase() === grant.headerName) continue;
      outHeaders.set(k, v);
    }
    outHeaders.set(grant.headerName, `${grant.headerPrefix}${stored!.value}`);
    grant.uses += 1;

    const response = await this.fetchImpl(parsedUrl.toString(), {
      method,
      headers: outHeaders,
      ...(input.body !== undefined && method !== "GET" && method !== "HEAD" ? { body: input.body } : {}),
      signal: AbortSignal.timeout(30_000),
    });
    const rawBody = await response.text();
    const safeBody = scrubValue(rawBody, stored!.value);
    const respHeaders: Record<string, string> = {};
    response.headers.forEach((v, k) => {
      if (k.toLowerCase() === "set-cookie") return;
      respHeaders[k] = scrubValue(v, stored!.value);
    });
    this.pushAudit({
      atMs: this.now(),
      handlePrefix: grant.handle.slice(0, 16),
      secretId: grant.secretId,
      botId: grant.botId,
      toolName: grant.toolName,
      host: targetHost,
      method,
      decision: "allowed",
      status: response.status,
    });
    return { ok: response.ok, status: response.status, headers: respHeaders, body: safeBody };
  }

  revoke(handle: string): boolean {
    const grant = this.grants.get(handle);
    if (!grant) return false;
    grant.revoked = true;
    this.pushAudit({
      atMs: this.now(),
      handlePrefix: grant.handle.slice(0, 16),
      secretId: grant.secretId,
      botId: grant.botId,
      toolName: grant.toolName,
      decision: "revoked",
    });
    return true;
  }

  revokeBySecret(secretId: string): number {
    let count = 0;
    for (const grant of this.grants.values()) {
      if (grant.secretId === secretId && !grant.revoked) {
        grant.revoked = true;
        count += 1;
      }
    }
    return count;
  }

  auditLog(): CredentialProxyAuditEntry[] {
    return this.audits.map((e) => ({ ...e }));
  }
}
