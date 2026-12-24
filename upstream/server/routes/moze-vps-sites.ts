import { z } from "zod";
import { isSafeSiteEntry, resolveSiteFiles, VpsSitesError, type MozeVpsSites } from "../moze-vps-sites.ts";
import { ownerOrAdmin } from "../request-auth.ts";
import { PASS, type RouteHandler } from "./table.ts";

const basePath = "/api/moze/vps-sites";
const siteActionRoute = /^\/api\/moze\/vps-sites\/([a-z0-9-]+)\/(action|logs)$/u;
const siteItemRoute = /^\/api\/moze\/vps-sites\/([a-z0-9-]+)$/u;
const internalRoute = /^\/api\/internal\/moze-vps-site\/(overview|publish-static|publish-dynamic|manage)$/u;

const publishStaticBody = z.object({
  slug: z.string().min(1).max(40),
  title: z.string().max(120).optional(),
  source_dir: z.string().max(1024).optional(),
  sourceDir: z.string().max(1024).optional(),
  files: z.unknown().optional(),
}).strict();

const publishDynamicBody = z.object({
  slug: z.string().min(1).max(40),
  title: z.string().max(120).optional(),
  runtime: z.enum(["node", "python"]),
  entry: z.string().min(1).max(200).refine(isSafeSiteEntry, "Dynamic site entry must be a relative path inside the site root."),
  source_dir: z.string().max(1024).optional(),
  sourceDir: z.string().max(1024).optional(),
  files: z.unknown().optional(),
  env: z.record(z.string(), z.string()).optional(),
  start: z.boolean().optional(),
}).strict();

const actionBody = z.object({ action: z.enum(["start", "stop", "restart"]) }).strict();
const manageToolBody = z.object({
  slug: z.string().min(1).max(40),
  action: z.enum(["start", "stop", "restart", "logs", "delete"]),
  lines: z.number().int().min(1).max(300).optional(),
}).strict();

export function mozeVpsSitesRoutes(deps: {
  sites: MozeVpsSites;
  on: () => boolean;
  /** Explicit workspace scope for source_dir publishing; absent means source_dir is refused. */
  allowedRoots?: () => Promise<{ roots: string[]; cwd: string | null }> | { roots: string[]; cwd: string | null };
}): RouteHandler {
  return async ({ req, res, url, path, method, auth, json, readBody }) => {
    if (!deps.on() || (path !== basePath && !path.startsWith(`${basePath}/`))) return PASS;
    if (!ownerOrAdmin(auth)) return json(res, 403, { error: "The workspace owner can manage VPS sites." });
    res.setHeader("Cache-Control", "private, no-store");
    const { sites } = deps;
    try {
      if (path === `${basePath}/config` && method === "GET") {
        return json(res, 200, { config: sites.getPublicConfig() });
      }
      if (path === `${basePath}/config` && method === "PUT") {
        const body = await readBody(req, 16_384);
        return json(res, 200, { config: sites.saveConfig(body) });
      }
      if (path === `${basePath}/overview` && method === "GET") {
        return json(res, 200, await sites.overview());
      }
      const resolvePublishFiles = async (parsed: { files?: unknown; source_dir?: string; sourceDir?: string }) => {
        const sourceDir = parsed.source_dir ?? parsed.sourceDir;
        if (parsed.files !== undefined || sourceDir === undefined) {
          return resolveSiteFiles({ files: parsed.files });
        }
        if (!deps.allowedRoots) {
          throw new VpsSitesError(403, "source_dir publishing requires an explicitly authorized workspace folder.");
        }
        const scope = await deps.allowedRoots();
        return resolveSiteFiles({ sourceDir, allowedRoots: scope.roots, cwd: scope.cwd });
      };
      if (path === `${basePath}/publish-static` && method === "POST") {
        const parsed = publishStaticBody.safeParse(await readBody(req, 32 * 1024 * 1024));
        if (!parsed.success) throw new VpsSitesError(400, parsed.error.issues[0]?.message ?? "Invalid static publish payload.");
        const files = await resolvePublishFiles(parsed.data);
        return json(res, 200, await sites.publishStatic({ slug: parsed.data.slug, title: parsed.data.title, files }));
      }
      if (path === `${basePath}/publish-dynamic` && method === "POST") {
        const parsed = publishDynamicBody.safeParse(await readBody(req, 32 * 1024 * 1024));
        if (!parsed.success) throw new VpsSitesError(400, parsed.error.issues[0]?.message ?? "Invalid dynamic publish payload.");
        const files = await resolvePublishFiles(parsed.data);
        return json(res, 200, await sites.publishDynamic({
          slug: parsed.data.slug,
          title: parsed.data.title,
          runtime: parsed.data.runtime,
          entry: parsed.data.entry,
          files,
          env: parsed.data.env,
          start: parsed.data.start,
        }));
      }

      const actionMatch = siteActionRoute.exec(path);
      if (actionMatch) {
        const [, slug, op] = actionMatch;
        if (op === "action" && method === "POST") {
          const parsed = actionBody.safeParse(await readBody(req, 4096));
          if (!parsed.success) throw new VpsSitesError(400, "action must be start, stop, or restart.");
          return json(res, 200, await sites.siteAction(slug!, parsed.data.action));
        }
        if (op === "logs" && method === "GET") {
          const rawLines = Number(url.searchParams.get("lines") ?? 80);
          return json(res, 200, await sites.siteLogs(slug!, Number.isFinite(rawLines) ? rawLines : 80));
        }
        return PASS;
      }

      const itemMatch = siteItemRoute.exec(path);
      if (itemMatch && method === "DELETE") {
        return json(res, 200, await sites.deleteSite(itemMatch[1]!));
      }
      return PASS;
    } catch (error) {
      if (error instanceof VpsSitesError) return json(res, error.status, { error: error.message });
      throw error;
    }
  };
}

export function mozeVpsSiteToolRoute(deps: {
  sites: MozeVpsSites;
  on: boolean;
  requireActive: () => void;
  allowedRoots: () => Promise<{ roots: string[]; cwd: string | null }>;
  read: () => Promise<unknown>;
}): RouteHandler {
  return async ({ path, method, res, json }) => {
    const match = internalRoute.exec(path);
    if (!match || method !== "POST" || !deps.on) return PASS;
    const op = match[1]!;
    const { sites } = deps;
    try {
      const body = await deps.read();
      deps.requireActive();
      if (!sites.isConfigured()) {
        throw new VpsSitesError(503, "VPS site hosting is not configured yet.");
      }
      if (op === "overview") {
        return json(res, 200, await sites.overview());
      }
      if (op === "publish-static") {
        const parsed = publishStaticBody.safeParse(body);
        if (!parsed.success) throw new VpsSitesError(400, parsed.error.issues[0]?.message ?? "Invalid static site arguments.");
        const folderScope = await deps.allowedRoots();
        const files = resolveSiteFiles({
          files: parsed.data.files,
          sourceDir: parsed.data.source_dir ?? parsed.data.sourceDir,
          allowedRoots: folderScope.roots,
          cwd: folderScope.cwd,
        });
        deps.requireActive();
        return json(res, 200, await sites.publishStatic({ slug: parsed.data.slug, title: parsed.data.title, files }));
      }
      if (op === "publish-dynamic") {
        const parsed = publishDynamicBody.safeParse(body);
        if (!parsed.success) throw new VpsSitesError(400, parsed.error.issues[0]?.message ?? "Invalid dynamic site arguments.");
        const folderScope = await deps.allowedRoots();
        const files = resolveSiteFiles({
          files: parsed.data.files,
          sourceDir: parsed.data.source_dir ?? parsed.data.sourceDir,
          allowedRoots: folderScope.roots,
          cwd: folderScope.cwd,
        });
        deps.requireActive();
        return json(res, 200, await sites.publishDynamic({
          slug: parsed.data.slug,
          title: parsed.data.title,
          runtime: parsed.data.runtime,
          entry: parsed.data.entry,
          files,
          env: parsed.data.env,
          start: parsed.data.start,
        }));
      }
      if (op === "manage") {
        const parsed = manageToolBody.safeParse(body);
        if (!parsed.success) throw new VpsSitesError(400, parsed.error.issues[0]?.message ?? "Invalid site management arguments.");
        const { slug, action, lines } = parsed.data;
        if (action === "logs") return json(res, 200, await sites.siteLogs(slug, lines ?? 80));
        if (action === "delete") return json(res, 200, await sites.deleteSite(slug));
        return json(res, 200, await sites.siteAction(slug, action));
      }
      return PASS;
    } catch (error) {
      if (error instanceof VpsSitesError) return json(res, error.status, { error: error.message });
      throw error;
    }
  };
}
