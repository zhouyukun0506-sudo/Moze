import type { PromptPart } from "../system-prompt.ts";
import type { ToolCallContext, ToolCallResult } from "./agents-call.ts";
import type { Json } from "./agents-client.ts";

const actions = {
  moze_board_list: "list",
  moze_board_create: "create",
  moze_board_put: "put",
} as const;
export const MOZE_BOARD_TOOL_NAMES: ReadonlySet<string> = new Set(Object.keys(actions));

export async function callMozeBoardTool(name: string, args: Json, context: ToolCallContext): Promise<ToolCallResult> {
  const action = actions[name as keyof typeof actions];
  const reply = await context.client.apiResponse(`/api/internal/moze-board/${action}`, {
    method: "POST", body: JSON.stringify(args),
  });
  return reply.ok ? { text: JSON.stringify(reply.body) }
    : { text: String(reply.body.error ?? "Could not update the Moze board."), isError: true };
}

/** How a turn uses the Moze board tools: sent on every turn that lists them, so it names only what the tool
 * descriptions cannot say about when to reach for a board and how to keep one item on one card. */
export const MOZE_BOARDS_PROMPT = [
  "Moze boards — the person's own result boards:",
  "- Put/update on a board (\"放到画板\"): call moze_board_list first to reuse a board, or moze_board_create if none fits. Confirm only after success.",
  "- Short answers stay in chat; growing lists, tables, charts, progress, usage, status, kv and files go on a board.",
  "- Keep one stable block_id via moze_board_put (never duplicate cards or boards).",
  "- Markdown: {\"board_id\":\"<board>\",\"block_id\":\"steps\",\"block\":{\"type\":\"markdown\",\"title\":\"Steps\",\"content\":{\"markdown\":\"1. First\\n2. Next\"}}}",
  "- Table: {\"board_id\":\"<board>\",\"block_id\":\"compare\",\"block\":{\"type\":\"table\",\"title\":\"Compare\",\"content\":{\"columns\":[\"Plan\",\"Price\"],\"rows\":[[\"Basic\",\"10\"],[\"Pro\",\"20\"]]}}}",
  "- Attachment (attach_file first): {\"board_id\":\"<board>\",\"block_id\":\"report\",\"block\":{\"type\":\"attachment\",\"title\":\"Report\",\"content\":{\"attachments\":[{\"path\":\"<boardAttachmentPath>\",\"name\":\"report.pdf\"}]}}}",
  "- OpenCode Go live usage: {\"board_id\":\"<board>\",\"block_id\":\"usage\",\"block\":{\"type\":\"opencode-go\",\"title\":\"OpenCode Go\",\"content\":{}}}",
  "- Any other subscription usage/quota card (ChatGPT, Claude, Kimi Code — native bars refreshed directly from provider APIs by Moze, never markdown/html and never model-prompt refresh): {\"board_id\":\"<board>\",\"block_id\":\"chatgpt\",\"block\":{\"type\":\"usage\",\"title\":\"ChatGPT\",\"content\":{\"service\":\"ChatGPT\",\"badge\":\"Plus\",\"meters\":[{\"label\":\"5h\",\"percent\":1,\"resetsAt\":\"...\"}]}}}",
  "- Other native types: status {summary?,items:[{label,state,value?,detail?}]}, kv {items:[{label,value,copyable?,badge?}]}, progress {percent?,summary?,steps:[{label,state}]}, metric {value,unit?,detail?,delta?,trend?}.",
  "- Only write boards from moze_board_list, leave user blocks alone, and never put credentials.",
].join("\n");

/** The prompt part for a server with Moze boards, or an empty one where there are none: a turn is never told about
 * boards it cannot use. */
export function mozeBoardsPromptPart(available: boolean): PromptPart {
  return { id: "moze-boards", label: "Moze boards", text: available ? MOZE_BOARDS_PROMPT : "" };
}

const id = { type: "string", pattern: "^[A-Za-z0-9_-]{1,100}$" };
const title = { type: "string", maxLength: 160 };
export const MOZE_BOARD_TOOL_DEFINITIONS = [
  {
    name: "moze_board_list",
    description: "List the private Moze boards that this conversation or its scheduled task can update, with their stable block IDs.",
    inputSchema: { type: "object", properties: {}, additionalProperties: false },
  },
  {
    name: "moze_board_create",
    description: "Open a private Moze result board for this conversation. Use when the person asks to keep results on a board. A repeated title opens the existing board.",
    inputSchema: { type: "object", properties: { title }, required: ["title"], additionalProperties: false },
  },
  {
    name: "moze_board_put",
    description: "Add or replace a result block on a Moze board using the same block_id for updates. Use only boards from moze_board_list/create. Leave user blocks to the user. Use opencode-go for OpenCode Go usage, and usage for any subscription quota card (ChatGPT, Claude, Kimi Code; native bars refreshed directly by Moze from provider APIs — omit refreshPrompt on usage cards). For file blocks attach_file in this chat first, then use its returned saved path. Never include credentials.",
    inputSchema: {
      type: "object", additionalProperties: false, required: ["board_id", "block_id", "block"],
      properties: {
        board_id: id, block_id: id,
        block: {
          type: "object", required: ["type", "title", "content"], additionalProperties: false,
          properties: {
            type: { type: "string", enum: ["note", "markdown", "checklist", "attachment", "link", "metric", "table", "chart", "function", "calculator", "interactive", "opencode-go", "usage", "status", "kv", "progress"] },
            title, section: { type: "string", maxLength: 100 }, pinned: { type: "boolean" },
            content: { type: "object", additionalProperties: true, description: "note/markdown: {markdown}. checklist: {items:[{id,text,done}]}. attachment: {attachments:[{path,name,mime?}]}. link: {url,label?}. metric: {value,unit?,detail?,delta?,trend?}. table: {columns:[text],rows:[[cell]]}. chart/function/calculator/interactive: {spec:{kind,...}} using Moze's intelligence-ui format. opencode-go: {}. usage: {service,badge?,status?,meters:[{label,percent?,usedText?,resetsAt?,detail?,tone?}],note?,updatedAt?,refreshPrompt?}. status: {summary?,items:[{label,state,value?,detail?}],updatedAt?,refreshPrompt?}. kv: {items:[{label,value,copyable?,badge?}],note?}. progress: {percent?,summary?,steps:[{label,state,detail?}],refreshPrompt?}." },
          },
        },
      },
    },
  },
];
