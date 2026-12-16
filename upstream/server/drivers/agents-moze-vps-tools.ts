import type { PromptPart } from "../system-prompt.ts";
import type { ToolCallContext, ToolCallResult } from "./agents-call.ts";
import type { Json } from "./agents-client.ts";

const actions = {
  vps_site_overview: "overview",
  vps_site_publish_static: "publish-static",
  vps_site_publish_dynamic: "publish-dynamic",
  vps_site_manage: "manage",
} as const;

export const MOZE_VPS_SITE_TOOL_NAMES: ReadonlySet<string> = new Set(Object.keys(actions));

export async function callMozeVpsSiteTool(name: string, args: Json, context: ToolCallContext): Promise<ToolCallResult> {
  const action = actions[name as keyof typeof actions];
  const reply = await context.client.apiResponse(`/api/internal/moze-vps-site/${action}`, {
    method: "POST",
    body: JSON.stringify(args ?? {}),
  });
  return reply.ok
    ? { text: JSON.stringify(reply.body) }
    : { text: String(reply.body.error ?? "VPS site request failed."), isError: true };
}

export const MOZE_VPS_SITES_PROMPT = [
  "VPS web hosting (hard-isolated VPS):",
  "- Use vps_site_overview first before deploying to check free RAM, running dynamic count (max 2), and existing slugs.",
  "- Prefer vps_site_publish_static whenever no server code is needed (uses 0 RAM; entry is index.html; served at https://.../s/<slug>/).",
  "- For dynamic apps, use vps_site_publish_dynamic with lightweight stdlib Node (--max-old-space-size=80) or Python 3 (128 MB RAM cap, max 2 running at once): listen on process.env.HOST (127.0.0.1) and Number(process.env.PORT), store writable data under process.env.MOZE_SITE_DATA, and never rely on heavy dev servers or npm install.",
  "- Use relative URLs in HTML/JS (e.g. fetch('./api/...') instead of fetch('/api/...')) so apps work cleanly under /app/<slug>/ or /s/<slug>/.",
  "- Use vps_site_manage to start, stop, restart, inspect logs, or delete sites when free RAM is needed. Share the returned live HTTPS URL with the user.",
].join("\n");

export function mozeVpsSitesPromptPart(available: boolean): PromptPart {
  return { id: "moze-vps-sites", label: "VPS web hosting", text: available ? MOZE_VPS_SITES_PROMPT : "" };
}

const slug = { type: "string", pattern: "^[a-z0-9](?:[a-z0-9-]{0,36}[a-z0-9])?$", description: "Lowercase URL slug, e.g. my-app." };

export const MOZE_VPS_SITE_TOOL_DEFINITIONS = [
  {
    name: "vps_site_overview",
    description: "Inspect the configured VPS live memory/swap/disk health, quota limits, and all deployed static & dynamic sites.",
    inputSchema: { type: "object", properties: {}, additionalProperties: false },
  },
  {
    name: "vps_site_publish_static",
    description: "Publish or update a static site on the VPS (zero extra RAM, atomic deploy). Pass source_dir (a folder with index.html in your workspace) OR files ({ 'index.html': '...' }).",
    inputSchema: {
      type: "object",
      additionalProperties: false,
      required: ["slug"],
      properties: {
        slug,
        title: { type: "string", maxLength: 120 },
        source_dir: { type: "string", maxLength: 1024, description: "Relative or workspace directory containing index.html and static assets." },
        files: {
          description: "Inline map { 'index.html': '<!doctype html>...' } or array [{ path, content }].",
        },
      },
    },
  },
  {
    name: "vps_site_publish_dynamic",
    description: "Publish or update a sandboxed Node or Python web service on the VPS (128 MB RAM cap, max 2 running). App must listen on HOST (127.0.0.1) and PORT env vars, use MOZE_SITE_DATA for writes, and pass a TCP readiness check.",
    inputSchema: {
      type: "object",
      additionalProperties: false,
      required: ["slug", "runtime", "entry"],
      properties: {
        slug,
        title: { type: "string", maxLength: 120 },
        runtime: { type: "string", enum: ["node", "python"] },
        entry: { type: "string", maxLength: 200, description: "Entry script path relative to app root, e.g. server.mjs or app.py." },
        source_dir: { type: "string", maxLength: 1024 },
        files: { description: "Inline map { 'server.mjs': '...' } or array [{ path, content }]." },
        env: { type: "object", additionalProperties: { type: "string" } },
        start: { type: "boolean", description: "Default true. Set false to stage stopped." },
      },
    },
  },
  {
    name: "vps_site_manage",
    description: "Start, stop, restart, read journald logs, or delete a hosted site on the VPS.",
    inputSchema: {
      type: "object",
      additionalProperties: false,
      required: ["slug", "action"],
      properties: {
        slug,
        action: { type: "string", enum: ["start", "stop", "restart", "logs", "delete"] },
        lines: { type: "integer", minimum: 1, maximum: 300 },
      },
    },
  },
];
