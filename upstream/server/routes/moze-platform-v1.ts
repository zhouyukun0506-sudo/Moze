import { join } from "node:path";
import { z } from "zod";

import { ownerOrAdmin, resolveRequestAuth, type RequestAuth, type ResolveOptions } from "../request-auth.ts";
import type { SessionRegistry } from "../sessions.ts";
import { routeSmartTier, type ClassifyWithModelFn } from "../smart-tier-router.ts";
import { HybridRagStore } from "../hybrid-rag.ts";
import { IuiPersistence, type MeetingActionItem } from "../iui-persistence.ts";
import { TurnUsageLedger, type TurnApprovalPausePayload, type TurnCostBreakerLimits } from "../cost-circuit-breaker.ts";
import { CredentialProxyError, type CredentialProxyManager } from "../vault/credential-proxy.ts";
import {
  exportSkillBurgerPackage,
  importSkillBurgerPackage,
  serializeSkillBurgerPackage,
  SKILL_BURGER_PACKAGE_FORMAT,
} from "../skill-burger/package.ts";
import {
  defaultEngineCatalog,
  downloadAndInstallEngine,
  installedInventory,
  loadTrustedCatalog,
  removeEngine,
  type EngineCatalogEntry,
} from "../engine-catalog-store.ts";
import type { E2eeSyncStore } from "../e2ee-sync-store.ts";
import {
  compactSnapshot,
  decryptOpEnvelope,
  materializeSyncState,
  mergeOpLogs,
  type EncryptedOpEnvelope,
  type SyncOperation,
} from "../e2ee-oplog-sync.ts";
import { PASS, type RouteContext, type RouteHandler } from "./table.ts";

export const MOZE_PLATFORM_V1_BASE = "/api/moze/v1";

export const MOZE_PLATFORM_V1_CAPABILITIES = {
  worktreeSandbox: true,
  hybridRag: true,
  skillBurgerPackage: true,
  iuiPersistence: true,
  smartTierRouter: true,
  costCircuitBreaker: true,
  e2eeSync: true,
  engineCatalog: true,
} as const;

const MOZE_PLATFORM_RELEASES = {
  "0.9.0": ["worktreeSandbox", "hybridRag", "smartTierRouter"],
  "0.9.5": ["skillBurgerPackage", "iuiPersistence", "costCircuitBreaker"],
  "1.0.0": ["e2eeSync", "engineCatalog"],
} as const;

export interface MozePlatformV1Deps {
  dataDir: string;
  serverVersion?: string;
  appVersion?: string;
  sessions?: SessionRegistry;
  sessionCookie?: string;
  loopbackTrust?: "owner" | "service";
  resolveOptions?: Partial<ResolveOptions>;
  resolveAuth?: typeof resolveRequestAuth;
  isOwner?: (auth: RequestAuth) => boolean;
  classifyWithModel?: ClassifyWithModelFn;
  beforeRagSearch?: () => void;
  isThreadExcluded?: (threadId: string) => boolean;
  runtimeWiring?: {
    worktreeSandbox?: boolean;
    ragAutoIndex?: boolean;
    costCircuitBreaker?: boolean;
    macosSeatbelt?: boolean;
    credentialProxy?: boolean;
    e2eeSync?: boolean;
    trustedEngineCatalog?: boolean;
    workbenchCoordinate?: boolean;
  };
  turnBreakerControl?: {
    getState(threadId?: string): Record<string, unknown>;
    recordEvent(threadId: string, botId: string | undefined, delta: { inputTokens?: number; outputTokens?: number; usd?: number; toolSteps?: number }): { tripped: boolean; payload?: TurnApprovalPausePayload; spentUsd: number; remainingUsd: number };
    approve(threadId: string, extraLimits?: Partial<TurnCostBreakerLimits>): { ok: boolean; unblocked: boolean; usage?: Record<string, unknown> };
    reject(threadId: string): { ok: boolean; rejected: boolean };
    setLimits(limits: Partial<TurnCostBreakerLimits>): TurnCostBreakerLimits;
  };
  credentialProxy?: CredentialProxyManager;
  signingKeyHex?: string;
  verifyKeyHex?: string;
  syncKeyHex?: string;
  syncStore?: E2eeSyncStore;
  engineCatalogRoot?: string;
  trustedCatalogFile?: string;
  stores?: {
    rag?: HybridRagStore;
    iui?: IuiPersistence;
    ledger?: TurnUsageLedger;
  };
}

export interface MozePlatformV1Handler extends RouteHandler {
  close(): void;
}

const classifyBodySchema = z.object({
  prompt: z.string().min(1).max(200_000),
  incognitoLocalOnly: z.boolean().optional(),
  requiresTools: z.boolean().optional(),
  toolNames: z.array(z.string().max(200)).max(200).optional(),
  hasCodeOrDiff: z.boolean().optional(),
  multiStepHint: z.boolean().optional(),
  highRisk: z.boolean().optional(),
  riskSignals: z.array(z.string().max(200)).max(100).optional(),
  contextTokens: z.number().nonnegative().optional(),
});

const ragSearchBodySchema = z.object({
  query: z.string().max(20_000),
  queryVector: z.array(z.number()).max(16_384).optional(),
  topK: z.number().int().min(0).max(200).optional(),
  excludedThreadIds: z.array(z.string().max(200)).max(2_000).optional(),
  excludedRoots: z.array(z.string().max(4_096)).max(500).optional(),
  filterKind: z.string().max(100).optional(),
});

const iuiBlockBodySchema = z.object({
  blockId: z.string().trim().min(1).max(200),
  kind: z.string().trim().min(1).max(64).optional(),
  title: z.string().max(500).optional(),
  state: z.unknown().optional(),
  data: z.unknown().optional(),
  expectedRevision: z.number().int().nonnegative().optional(),
});

const meetingCommitBodySchema = z.object({
  ownerFilter: z.union([z.string().max(200), z.array(z.string().max(200)).max(100)]).optional(),
  items: z.array(z.custom<MeetingActionItem>(
    (value) => Boolean(value) && typeof value === "object" && !Array.isArray(value),
  )).max(5_000).optional(),
});

const skillExportBodySchema = z.object({
  workflow: z.unknown(),
  author: z.string().trim().min(1).max(200),
  signingKeyHex: z.string().optional(),
});

const syncOpSchema = z.object({
  opId: z.string().min(1),
  deviceId: z.string().min(1),
  lamportClock: z.number().finite(),
  entityKind: z.enum(["thread", "memory", "todo", "skill_burger", "folder"]),
  entityId: z.string().min(1),
  action: z.enum(["upsert", "delete"]),
  payload: z.unknown(),
  updatedAtMs: z.number().finite(),
});

const syncMergeBodySchema = z.object({
  localOps: z.array(syncOpSchema).max(100_000).optional(),
  remoteOps: z.array(syncOpSchema).max(100_000).optional(),
  localEnvelopes: z.array(z.custom<EncryptedOpEnvelope>((value) => Boolean(value) && typeof value === "object")).max(100_000).optional(),
  remoteEnvelopes: z.array(z.custom<EncryptedOpEnvelope>((value) => Boolean(value) && typeof value === "object")).max(100_000).optional(),
  encryptedLocalOps: z.array(z.custom<EncryptedOpEnvelope>((value) => Boolean(value) && typeof value === "object")).max(100_000).optional(),
  encryptedRemoteOps: z.array(z.custom<EncryptedOpEnvelope>((value) => Boolean(value) && typeof value === "object")).max(100_000).optional(),
  keyHex: z.string().optional(),
});

function defaultOwnerCheck(auth: RequestAuth): boolean {
  if (auth.kind === "loopback") return auth.trust !== "service";
  const session = auth.session as typeof auth.session & { role?: unknown };
  if (typeof session.role === "string") return session.role === "owner";
  if (session.teamRole !== undefined) return session.teamRole === "owner";
  return ownerOrAdmin(auth);
}

function errorMessage(error: unknown): string {
  if (error instanceof z.ZodError) return error.issues[0]?.message ?? "invalid request body";
  return error instanceof Error ? error.message : String(error);
}

async function readObjectBody(
  ctx: RouteContext,
): Promise<{ ok: true; body: Record<string, unknown> } | { ok: false }> {
  let raw: unknown;
  try {
    raw = await ctx.readBody(ctx.req, 8_000_000);
  } catch (error) {
    const status = typeof (error as { status?: unknown })?.status === "number"
      ? (error as { status: number }).status
      : 400;
    ctx.json(ctx.res, status, { ok: false, error: errorMessage(error) });
    return { ok: false };
  }
  if (!raw || typeof raw !== "object" || Array.isArray(raw)) {
    ctx.json(ctx.res, 400, { ok: false, error: "expected a JSON object body" });
    return { ok: false };
  }
  return { ok: true, body: raw as Record<string, unknown> };
}

export function createMozePlatformV1Routes(deps: MozePlatformV1Deps): MozePlatformV1Handler {
  let ragStore: HybridRagStore | undefined;
  let iuiStore: IuiPersistence | undefined;
  let usageLedger: TurnUsageLedger | undefined;

  const getRag = (): HybridRagStore => {
    if (!ragStore) ragStore = deps.stores?.rag ?? new HybridRagStore(deps.dataDir);
    return ragStore;
  };
  const getIui = (): IuiPersistence => {
    if (!iuiStore) iuiStore = deps.stores?.iui ?? new IuiPersistence(join(deps.dataDir, "iui-state.db"));
    return iuiStore;
  };
  const getLedger = (): TurnUsageLedger => {
    if (!usageLedger) usageLedger = deps.stores?.ledger ?? new TurnUsageLedger({ path: join(deps.dataDir, "usage-ledger.db") });
    return usageLedger;
  };
  const engineRoot = (): string => deps.engineCatalogRoot ?? join(deps.dataDir, "engines");

  const handler: MozePlatformV1Handler = Object.assign(async (ctx: RouteContext) => {
    const { res, path, method, url, json } = ctx;
    if (path !== MOZE_PLATFORM_V1_BASE && !path.startsWith(`${MOZE_PLATFORM_V1_BASE}/`)) return PASS;

    let auth: RequestAuth | null = ctx.auth ?? null;
    const resolveOptions: ResolveOptions | undefined = deps.sessions
      ? {
        ...deps.resolveOptions,
        sessions: deps.sessions,
        cookieName: deps.resolveOptions?.cookieName ?? deps.sessionCookie ?? "omb_session",
        streamPath: deps.resolveOptions?.streamPath ?? "/api/events",
        loopbackTrust: deps.resolveOptions?.loopbackTrust ?? deps.loopbackTrust,
        url,
      }
      : deps.resolveOptions && deps.resolveOptions.sessions
        ? {
          ...deps.resolveOptions,
          sessions: deps.resolveOptions.sessions,
          cookieName: deps.resolveOptions.cookieName ?? "omb_session",
          streamPath: deps.resolveOptions.streamPath ?? "/api/events",
          url,
        }
        : undefined;
    if (resolveOptions && (!auth || deps.resolveAuth)) {
      const resolved = (deps.resolveAuth ?? resolveRequestAuth)(ctx.req, resolveOptions);
      if (!resolved.auth) return json(res, resolved.status, { ok: false, error: resolved.error });
      auth = resolved.auth;
    }
    if (!auth) return json(res, 401, { ok: false, error: "unauthorized: authentication required" });

    const isOwner = deps.isOwner ? deps.isOwner(auth) : defaultOwnerCheck(auth);
    if (!isOwner) return json(res, 403, { ok: false, error: "forbidden: workspace owner required" });

    res.setHeader("Cache-Control", "private, no-store");

    try {
      if (method === "GET" && path === `${MOZE_PLATFORM_V1_BASE}/capabilities`) {
        const w = deps.runtimeWiring ?? {};
        const ragWired = Boolean(w.ragAutoIndex);
        const routerModelWired = Boolean(deps.classifyWithModel);
        const worktreeWired = Boolean(w.worktreeSandbox);
        const breakerWired = Boolean(w.costCircuitBreaker);
        const seatbeltWired = Boolean(w.macosSeatbelt);
        const proxyWired = Boolean(w.credentialProxy);
        const syncWired = Boolean(w.e2eeSync);
        const catalogTrusted = Boolean(w.trustedEngineCatalog);
        const coordWired = Boolean(w.workbenchCoordinate);
        const capabilities = {
          worktreeSandbox: worktreeWired,
          hybridRag: ragWired,
          skillBurgerPackage: true,
          iuiPersistence: true,
          smartTierRouter: routerModelWired,
          costCircuitBreaker: breakerWired,
          macosSeatbelt: seatbeltWired,
          credentialProxy: proxyWired,
          e2eeSync: syncWired,
          engineCatalog: catalogTrusted,
          workbenchCoordinate: coordWired,
        };
        const capabilityDetails = {
          worktreeSandbox: { status: worktreeWired ? "wired" : "module_only", note: worktreeWired ? "active in turn execution" : "sandbox module tested; not yet wired into live Bot turns" },
          hybridRag: { status: ragWired ? "wired" : "api_only", note: ragWired ? "incremental indexing and privacy purge active" : "search API only" },
          skillBurgerPackage: { status: "api_only", note: "export/import API active on v1" },
          iuiPersistence: { status: "api_only", note: "CAS SQLite storage API active on v1" },
          smartTierRouter: { status: routerModelWired ? "wired" : "api_only", note: routerModelWired ? "model classifier injected" : "heuristic classifier only; classifyWithModel not injected" },
          costCircuitBreaker: { status: breakerWired ? "wired" : "module_only", note: breakerWired ? "live streaming breaker active with approval/reject gates" : "ledger API available; not yet enforcing live streaming turns" },
          macosSeatbelt: { status: seatbeltWired ? "wired" : "module_only", note: seatbeltWired ? "seatbelt-spawn wired into mcp-gate and mcp-bridge on darwin" : "inactive on current platform" },
          credentialProxy: { status: proxyWired ? "wired" : "module_only", note: proxyWired ? "least-privilege handle proxy active on v1" : "credential proxy not mounted" },
          e2eeSync: { status: syncWired ? "wired" : "api_only", note: syncWired ? "bidirectional client sync active" : "merge endpoint available; automatic client queue/sync not wired" },
          engineCatalog: { status: catalogTrusted ? "wired" : "placeholder", note: catalogTrusted ? "signed artifact catalog configured" : "default catalog uses placeholder metadata" },
          workbenchCoordinate: { status: coordWired ? "wired" : "module_only", note: coordWired ? "/api/moze/workbench coordinate/coordinateStatus/coordinateCancel lifecycle active with lock release" : "workbench coordinate unavailable" },
        };
        const appVersion = deps.appVersion ?? "1.0.0";
        const serverVer = deps.serverVersion ?? "0.1.184";
        return json(res, 200, {
          ok: true,
          version: appVersion,
          appVersion,
          serverVersion: serverVer,
          protocolVersion: "1.0.0",
          enabled: true,
          capabilities,
          capabilityDetails,
          releases: MOZE_PLATFORM_RELEASES,
        });
      }

      if (method === "POST" && path === `${MOZE_PLATFORM_V1_BASE}/router/classify`) {
        const input = await readObjectBody(ctx);
        if (!input.ok) return;
        const parsed = classifyBodySchema.safeParse(input.body);
        if (!parsed.success) return json(res, 400, { ok: false, error: errorMessage(parsed.error) });
        const decision = await routeSmartTier({
          ...parsed.data,
          ...(deps.classifyWithModel ? { classifyWithModel: deps.classifyWithModel } : {}),
        });
        return json(res, 200, { ok: true, decision });
      }

      if (method === "GET" && path === `${MOZE_PLATFORM_V1_BASE}/usage/summary`) {
        const rawSince = url.searchParams.get("sinceMs");
        const sinceMs = rawSince !== null && rawSince.trim() !== "" ? Number(rawSince) : undefined;
        if (sinceMs !== undefined && !Number.isFinite(sinceMs)) {
          return json(res, 400, { ok: false, error: "sinceMs must be a finite number" });
        }
        const summary = getLedger().summary(sinceMs !== undefined ? { sinceMs } : {});
        return json(res, 200, { ok: true, ...summary, summary });
      }

      if (path.startsWith(`${MOZE_PLATFORM_V1_BASE}/breaker/`)) {
        const ctl = deps.turnBreakerControl;
        if (!ctl) return json(res, 501, { ok: false, error: "turn circuit breaker control unavailable" });
        if (method === "GET" && path === `${MOZE_PLATFORM_V1_BASE}/breaker/status`) {
          const tid = url.searchParams.get("threadId")?.trim() || undefined;
          return json(res, 200, { ok: true, ...ctl.getState(tid) });
        }
        if (method === "POST" && path === `${MOZE_PLATFORM_V1_BASE}/breaker/limits`) {
          const input = await readObjectBody(ctx);
          if (!input.ok) return;
          const schema = z.object({
            maxUsdPerTurn: z.number().finite().nonnegative().optional(),
            maxOutputTokensPerTurn: z.number().int().nonnegative().optional(),
            maxToolStepsPerTurn: z.number().int().nonnegative().optional(),
          }).strict();
          const parsed = schema.safeParse(input.body);
          if (!parsed.success) return json(res, 400, { ok: false, error: errorMessage(parsed.error) });
          return json(res, 200, { ok: true, limits: ctl.setLimits(parsed.data) });
        }
        if (method === "POST" && path === `${MOZE_PLATFORM_V1_BASE}/breaker/event`) {
          const input = await readObjectBody(ctx);
          if (!input.ok) return;
          const schema = z.object({
            threadId: z.string().trim().min(1).max(200),
            botId: z.string().trim().min(1).max(200).optional(),
            inputTokens: z.number().int().nonnegative().optional(),
            outputTokens: z.number().int().nonnegative().optional(),
            usd: z.number().finite().nonnegative().optional(),
            toolSteps: z.number().int().nonnegative().optional(),
          }).strict();
          const parsed = schema.safeParse(input.body);
          if (!parsed.success) return json(res, 400, { ok: false, error: errorMessage(parsed.error) });
          const { threadId, botId, ...delta } = parsed.data;
          return json(res, 200, { ok: true, ...ctl.recordEvent(threadId, botId, delta) });
        }
        if (method === "POST" && path === `${MOZE_PLATFORM_V1_BASE}/breaker/approve`) {
          const input = await readObjectBody(ctx);
          if (!input.ok) return;
          const schema = z.object({
            threadId: z.string().trim().min(1).max(200),
            extraLimits: z.object({
              maxUsdPerTurn: z.number().finite().nonnegative().optional(),
              maxOutputTokensPerTurn: z.number().int().nonnegative().optional(),
              maxToolStepsPerTurn: z.number().int().nonnegative().optional(),
            }).strict().optional(),
          }).strict();
          const parsed = schema.safeParse(input.body);
          if (!parsed.success) return json(res, 400, { ok: false, error: errorMessage(parsed.error) });
          return json(res, 200, ctl.approve(parsed.data.threadId, parsed.data.extraLimits));
        }
        if (method === "POST" && path === `${MOZE_PLATFORM_V1_BASE}/breaker/reject`) {
          const input = await readObjectBody(ctx);
          if (!input.ok) return;
          const schema = z.object({ threadId: z.string().trim().min(1).max(200) }).strict();
          const parsed = schema.safeParse(input.body);
          if (!parsed.success) return json(res, 400, { ok: false, error: errorMessage(parsed.error) });
          return json(res, 200, ctl.reject(parsed.data.threadId));
        }
      }

      if (path.startsWith(`${MOZE_PLATFORM_V1_BASE}/vault-proxy/`)) {
        const proxy = deps.credentialProxy;
        if (!proxy) return json(res, 501, { ok: false, error: "credential proxy unavailable" });
        try {
          if (method === "GET" && path === `${MOZE_PLATFORM_V1_BASE}/vault-proxy/audit`) {
            return json(res, 200, { ok: true, audit: proxy.auditLog() });
          }
          if (method === "POST" && path === `${MOZE_PLATFORM_V1_BASE}/vault-proxy/issue`) {
            const input = await readObjectBody(ctx);
            if (!input.ok) return;
            const schema = z.object({
              secretId: z.string().trim().min(1).max(160),
              botId: z.string().trim().min(1).max(160),
              toolName: z.string().trim().min(1).max(160),
              allowedHosts: z.array(z.string().trim().min(1).max(255)).min(1).max(20),
              ttlMs: z.number().int().positive().optional(),
              maxUses: z.number().int().positive().optional(),
              headerName: z.string().trim().min(1).max(80).optional(),
              headerPrefix: z.string().max(40).optional(),
            }).strict();
            const parsed = schema.safeParse(input.body);
            if (!parsed.success) return json(res, 400, { ok: false, error: errorMessage(parsed.error) });
            const grant = proxy.issue(parsed.data);
            return json(res, 201, { ok: true, grant });
          }
          if (method === "POST" && path === `${MOZE_PLATFORM_V1_BASE}/vault-proxy/execute`) {
            const input = await readObjectBody(ctx);
            if (!input.ok) return;
            const schema = z.object({
              handle: z.string().trim().min(1).max(200),
              botId: z.string().trim().min(1).max(160),
              toolName: z.string().trim().min(1).max(160),
              url: z.string().trim().min(1).max(2048),
              method: z.string().trim().min(1).max(16).optional(),
              headers: z.record(z.string(), z.string()).optional(),
              body: z.string().optional(),
            }).strict();
            const parsed = schema.safeParse(input.body);
            if (!parsed.success) return json(res, 400, { ok: false, error: errorMessage(parsed.error) });
            const response = await proxy.execute(parsed.data);
            return json(res, 200, { ok: true, response });
          }
          if (method === "POST" && path === `${MOZE_PLATFORM_V1_BASE}/vault-proxy/revoke`) {
            const input = await readObjectBody(ctx);
            if (!input.ok) return;
            const schema = z.object({ handle: z.string().trim().min(1).max(200) }).strict();
            const parsed = schema.safeParse(input.body);
            if (!parsed.success) return json(res, 400, { ok: false, error: errorMessage(parsed.error) });
            return json(res, 200, { ok: true, revoked: proxy.revoke(parsed.data.handle) });
          }
        } catch (error) {
          if (error instanceof CredentialProxyError) {
            return json(res, error.status, { ok: false, code: error.code, error: error.message });
          }
          throw error;
        }
      }

      if (method === "POST" && path === `${MOZE_PLATFORM_V1_BASE}/rag/search`) {
        const input = await readObjectBody(ctx);
        if (!input.ok) return;
        const parsed = ragSearchBodySchema.safeParse(input.body);
        if (!parsed.success) return json(res, 400, { ok: false, error: errorMessage(parsed.error) });
        deps.beforeRagSearch?.();
        const rawHits = getRag().search(parsed.data);
        const hits = deps.isThreadExcluded
          ? rawHits.filter((hit) => !hit.threadId || !deps.isThreadExcluded!(hit.threadId))
          : rawHits;
        return json(res, 200, { ok: true, hits, count: hits.length });
      }

      if (method === "POST" && path === `${MOZE_PLATFORM_V1_BASE}/iui/blocks`) {
        const input = await readObjectBody(ctx);
        if (!input.ok) return;
        const parsed = iuiBlockBodySchema.safeParse(input.body);
        if (!parsed.success) return json(res, 400, { ok: false, error: errorMessage(parsed.error) });
        const saved = getIui().saveBlock(parsed.data);
        if (!saved.ok) {
          if (saved.conflict) {
            return json(res, 409, {
              ok: false,
              conflict: true,
              error: "iui block revision conflict",
              currentRevision: saved.currentRevision ?? 0,
            });
          }
          return json(res, 400, { ok: false, error: saved.error ?? "could not save block" });
        }
        return json(res, 200, { ok: true, block: saved.block, revision: saved.revision });
      }

      const blockMatch = /^\/api\/moze\/v1\/iui\/blocks\/([^/]+)$/u.exec(path);
      if (method === "GET" && blockMatch) {
        const blockId = decodeURIComponent(blockMatch[1]!);
        const block = getIui().getBlock(blockId);
        if (!block) return json(res, 404, { ok: false, error: "iui block not found" });
        return json(res, 200, { ok: true, block });
      }

      const commitMatch = /^\/api\/moze\/v1\/iui\/meetings\/([^/]+)\/commit$/u.exec(path);
      if (method === "POST" && commitMatch) {
        const input = await readObjectBody(ctx);
        if (!input.ok) return;
        const parsed = meetingCommitBodySchema.safeParse(input.body);
        if (!parsed.success) return json(res, 400, { ok: false, error: errorMessage(parsed.error) });
        const blockId = decodeURIComponent(commitMatch[1]!);
        const committed = getIui().commitMeetingActionItems({
          blockId,
          ...(parsed.data.ownerFilter !== undefined ? { ownerFilter: parsed.data.ownerFilter } : {}),
          ...(parsed.data.items !== undefined ? { items: parsed.data.items } : {}),
        });
        return json(res, 200, { ...committed });
      }

      if (method === "POST" && path === `${MOZE_PLATFORM_V1_BASE}/skill-burger/export`) {
        const input = await readObjectBody(ctx);
        if (!input.ok) return;
        const parsed = skillExportBodySchema.safeParse(input.body);
        if (!parsed.success) return json(res, 400, { ok: false, error: errorMessage(parsed.error) });
        try {
          const pkg = exportSkillBurgerPackage({
            workflow: parsed.data.workflow,
            author: parsed.data.author,
            ...(parsed.data.signingKeyHex !== undefined
              ? { signingKeyHex: parsed.data.signingKeyHex }
              : deps.signingKeyHex !== undefined ? { signingKeyHex: deps.signingKeyHex } : {}),
          });
          return json(res, 200, { ok: true, package: pkg, serialized: serializeSkillBurgerPackage(pkg) });
        } catch (error) {
          return json(res, 400, { ok: false, error: errorMessage(error) });
        }
      }

      if (method === "POST" && path === `${MOZE_PLATFORM_V1_BASE}/skill-burger/import`) {
        const input = await readObjectBody(ctx);
        if (!input.ok) return;
        const rawPackage = input.body.package
          ?? (typeof input.body.raw === "string" ? input.body.raw : undefined)
          ?? (input.body.format === SKILL_BURGER_PACKAGE_FORMAT ? input.body : undefined);
        if (rawPackage === undefined) return json(res, 400, { ok: false, error: "package is required" });
        const verifyKeyHex = typeof input.body.verifyKeyHex === "string"
          ? input.body.verifyKeyHex
          : deps.verifyKeyHex;
        const imported = importSkillBurgerPackage(
          rawPackage,
          verifyKeyHex !== undefined ? { verifyKeyHex } : {},
        );
        if (!imported.ok) return json(res, 400, { ok: false, error: imported.error });
        return json(res, 200, {
          ok: true,
          workflow: imported.workflow,
          inputs: imported.inputs,
          formSchema: imported.formSchema,
          sha256: imported.sha256,
        });
      }

      if (method === "GET" && path === `${MOZE_PLATFORM_V1_BASE}/engines/catalog`) {
        const root = engineRoot();
        const catalogFile = deps.trustedCatalogFile ?? process.env.OMB_ENGINE_CATALOG_FILE?.trim();
        let catalog: EngineCatalogEntry[];
        let trusted = false;
        if (catalogFile) {
          try {
            catalog = loadTrustedCatalog(catalogFile, process.env.OMB_ALLOW_LOOPBACK_CATALOG === "1");
            trusted = true;
          } catch (error) {
            return json(res, 500, { ok: false, error: errorMessage(error) });
          }
        } else {
          catalog = defaultEngineCatalog();
        }
        return json(res, 200, {
          ok: true,
          trusted,
          catalog,
          installedInventory: installedInventory(root),
        });
      }

      if (method === "POST" && path === `${MOZE_PLATFORM_V1_BASE}/engines/install`) {
        const input = await readObjectBody(ctx);
        if (!input.ok) return;
        const entrySchema = z.object({
          id: z.string().trim().min(1).max(120),
          version: z.string().trim().min(1).max(64),
          platform: z.string().trim().min(1).max(32),
          arch: z.string().trim().min(1).max(32),
          sizeBytes: z.number().int().positive(),
          sha256: z.string().regex(/^[0-9a-f]{64}$/iu),
          url: z.string().trim().min(1).max(2048),
          optional: z.literal(true).default(true),
        }).strict();
        const parsed = entrySchema.safeParse(input.body.entry ?? input.body);
        if (!parsed.success) return json(res, 400, { ok: false, error: errorMessage(parsed.error) });
        try {
          const installed = await downloadAndInstallEngine({
            catalogRoot: engineRoot(),
            entry: parsed.data,
            allowLoopbackHttp: process.env.OMB_ALLOW_LOOPBACK_CATALOG === "1",
          });
          return json(res, 200, { ok: true, installed });
        } catch (error) {
          return json(res, 400, { ok: false, error: errorMessage(error) });
        }
      }

      if (method === "DELETE" && path.startsWith(`${MOZE_PLATFORM_V1_BASE}/engines/`)) {
        const id = decodeURIComponent(path.slice(`${MOZE_PLATFORM_V1_BASE}/engines/`.length));
        if (!id || id === "catalog" || id === "install") {
          return json(res, 400, { ok: false, error: "Invalid engine id" });
        }
        try {
          const removed = removeEngine(engineRoot(), id);
          return json(res, 200, { ok: true, removed, id });
        } catch (error) {
          return json(res, 400, { ok: false, error: errorMessage(error) });
        }
      }

      if (path.startsWith(`${MOZE_PLATFORM_V1_BASE}/sync/`) && path !== `${MOZE_PLATFORM_V1_BASE}/sync/merge`) {
        const sync = deps.syncStore;
        if (!sync) return json(res, 501, { ok: false, error: "persistent E2EE sync store unavailable" });
        if (method === "GET" && path === `${MOZE_PLATFORM_V1_BASE}/sync/status`) {
          return json(res, 200, {
            ok: true,
            deviceId: sync.deviceId(),
            lamportClock: sync.lamportClock(),
            envelopeCount: sync.envelopeCount(),
            incognitoExcluded: true,
          });
        }
        if (method === "POST" && path === `${MOZE_PLATFORM_V1_BASE}/sync/enqueue`) {
          const input = await readObjectBody(ctx);
          if (!input.ok) return;
          const schema = z.object({
            entityKind: z.enum(["thread", "memory", "todo", "skill_burger", "folder"]),
            entityId: z.string().trim().min(1).max(200),
            action: z.enum(["upsert", "delete"]),
            payload: z.unknown().optional(),
            keyHex: z.string().min(1).optional(),
          }).strict();
          const parsed = schema.safeParse(input.body);
          if (!parsed.success) return json(res, 400, { ok: false, error: errorMessage(parsed.error) });
          const resRec = sync.recordLocalChange({
            entityKind: parsed.data.entityKind,
            entityId: parsed.data.entityId,
            action: parsed.data.action,
            payload: parsed.data.payload,
            ...(parsed.data.keyHex ? { keyHex: parsed.data.keyHex } : {}),
            ...(deps.isThreadExcluded && parsed.data.entityKind === "thread" ? { isIncognito: deps.isThreadExcluded(parsed.data.entityId) } : {}),
          });
          if (!resRec) return json(res, 200, { ok: true, skipped: true, reason: "excluded_or_incognito" });
          return json(res, 201, { ok: true, ...resRec });
        }
        if (method === "GET" && path === `${MOZE_PLATFORM_V1_BASE}/sync/pull`) {
          const sinceClock = Number(url.searchParams.get("sinceClock") ?? "0");
          const limit = Number(url.searchParams.get("limit") ?? "500");
          if (!Number.isFinite(sinceClock) || sinceClock < 0 || !Number.isFinite(limit) || limit <= 0) {
            return json(res, 400, { ok: false, error: "Invalid sinceClock or limit" });
          }
          return json(res, 200, { ok: true, ...sync.pullEnvelopes(sinceClock, limit) });
        }
        if (method === "POST" && path === `${MOZE_PLATFORM_V1_BASE}/sync/push`) {
          const input = await readObjectBody(ctx);
          if (!input.ok) return;
          const schema = z.object({
            envelopes: z.array(z.custom<EncryptedOpEnvelope>((value) => Boolean(value) && typeof value === "object")).max(2000),
            keyHex: z.string().min(1).optional(),
          }).strict();
          const parsed = schema.safeParse(input.body);
          if (!parsed.success) return json(res, 400, { ok: false, error: errorMessage(parsed.error) });
          try {
            return json(res, 200, { ok: true, ...sync.pushEnvelopes(parsed.data.envelopes, parsed.data.keyHex ?? deps.syncKeyHex) });
          } catch (error) {
            return json(res, 400, { ok: false, error: errorMessage(error) });
          }
        }
        if (method === "GET" && path === `${MOZE_PLATFORM_V1_BASE}/sync/state`) {
          const keyHex = url.searchParams.get("keyHex")?.trim() || deps.syncKeyHex;
          try {
            const state = sync.materializedState(keyHex);
            return json(res, 200, { ok: true, ...state, lamportClock: sync.lamportClock() });
          } catch (error) {
            return json(res, 400, { ok: false, error: errorMessage(error) });
          }
        }
      }

      if (method === "POST" && path === `${MOZE_PLATFORM_V1_BASE}/sync/merge`) {
        const input = await readObjectBody(ctx);
        if (!input.ok) return;
        const parsed = syncMergeBodySchema.safeParse(input.body);
        if (!parsed.success) return json(res, 400, { ok: false, error: errorMessage(parsed.error) });
        const localEnvelopes = parsed.data.localEnvelopes ?? parsed.data.encryptedLocalOps ?? [];
        const remoteEnvelopes = parsed.data.remoteEnvelopes ?? parsed.data.encryptedRemoteOps ?? [];
        const keyHex = parsed.data.keyHex ?? deps.syncKeyHex;
        if ((localEnvelopes.length > 0 || remoteEnvelopes.length > 0) && !keyHex) {
          return json(res, 400, { ok: false, error: "keyHex is required to decrypt encrypted sync ops" });
        }
        try {
          const localOps: SyncOperation[] = [
            ...(parsed.data.localOps ?? []) as unknown as SyncOperation[],
            ...localEnvelopes.map((env) => decryptOpEnvelope(env, keyHex!)),
          ];
          const remoteOps: SyncOperation[] = [
            ...(parsed.data.remoteOps ?? []) as unknown as SyncOperation[],
            ...remoteEnvelopes.map((env) => decryptOpEnvelope(env, keyHex!)),
          ];
          const merged = mergeOpLogs(localOps, remoteOps);
          const state = materializeSyncState(merged);
          return json(res, 200, {
            ok: true,
            ops: merged,
            merged,
            compacted: compactSnapshot(merged),
            state,
            entities: state.entities,
            tombstones: state.tombstones,
          });
        } catch (error) {
          return json(res, 400, { ok: false, error: errorMessage(error) });
        }
      }

      return PASS;
    } catch (error) {
      return json(res, 500, { ok: false, error: errorMessage(error) });
    }
  }, {
    close() {
      ragStore?.close();
      iuiStore?.close();
      usageLedger?.close();
      ragStore = undefined;
      iuiStore = undefined;
      usageLedger = undefined;
    },
  });

  return handler;
}
