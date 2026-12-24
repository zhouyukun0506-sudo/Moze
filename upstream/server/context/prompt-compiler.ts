import type { PromptPart } from "../system-prompt.ts";

export type PromptMode = "standard" | "balanced" | "freehand";

export interface TurnIntentMask {
  needsBrowser: boolean;
  needsCoordination: boolean;
  needsData: boolean;
  needsEmail: boolean;
  needsSkillsAuthoring: boolean;
  /** No capability keyword was found, so every capability stays available as a compact index. */
  uncertain: boolean;
  /** Why each capability was kept: useful for the settings/debug surface and tests. */
  signals: string[];
}

export interface TurnIntentContext {
  isRoom?: boolean;
  hasMentions?: boolean;
  browserMounted?: boolean;
  virtualBrowserActive?: boolean;
  hasAttachments?: boolean;
  /** Recent transcript text, consulted only for short/deictic follow-ups. */
  historyText?: string;
}

const BROWSER_RE = /\b(browser|browse|web|webpage|website|url|http|https|click|page|screenshot|dom|scrape|site|online|link|tab|download|upload|scroll|fill_login|登录|网页|网站|浏览器|截图|打开|页面|链接|下载|上传)\b/i;
const COORD_RE = /\b(team|teammate|coordinate|room|delegate|bot|成员|协作|群聊|团队|分工)\b/i;
const DATA_RE = /\b(sql|duckdb|sqlite|csv|parquet|table|query|database|数据|数据库|查询|表格|文件|附件)\b/i;
const EMAIL_RE = /\b(email|mail|inbox|smtp|imap|邮件|收件箱)\b/i;
const SKILL_RE = /\b(skill|playbook|learn|技能)\b/i;
const SHORT_FOLLOW_UP_RE = /^(?:继续|接着|然后|这个|那个|它|上面|刚才|再来|修一下|弄一下|看看|看下|搞一下|处理一下|continue|go on|next|this|that|it|these|those|and then|fix it|do it|try again)\b/i;
const PRONOUN_RE = /\b(?:it|this|that|these|those|they|them|上面|这个|那个|它|这些|那些)\b/i;

export const CAPABILITY_INDEX_PROMPT = [
  "Capability index — these are available, not unavailable; this turn's wording never removes permission to use them:",
  "- Browser: open pages, inspect the DOM, click, screenshot, download.",
  "- Data: query SQL/CSV/Parquet and inspect attached files.",
  "- Email: search, read, draft and send when the account is connected.",
  "- Skills: read and author reusable playbooks.",
  "- Teammates: delegate, ask, coordinate in rooms and child threads.",
  "- Connected apps, MCP servers and the computer: use when the task needs them.",
  "When a short follow-up or pronoun is ambiguous, check thread history and the mounted surfaces, then use the capability; do not answer that tools are unavailable.",
].join("\n");

export const MOZE_MOBILE_UI_GUIDE = [
  "Moze Intelligence UI 2.0 (phone & desktop native expression system):",
  "Choose the quietest format that fits the user's real goal:",
  "- Plain prose: ordinary Q&A, short facts, nuance, or storytelling. Do NOT attach UI blocks just to showcase widgets.",
  "- Mixed interactive `intelligence-ui` (`schemaVersion:2`, `kind:\"answer\"`): weave concise prose, formulas, charts, and controls in ONE fenced `intelligence-ui` JSON object (put `kind` first, `blocks` last). Keep reasoning readable with zero taps. Never wrap every paragraph in a card, repeat headings, box conclusions, or emit raw HTML for native UI.",
  "- Dedicated mini-tools & visuals: emit a visual/chart/function/parametric/surface-3d/schematic/animator/recipe/timezone/unit-converter/timer/spreadsheet/doc-review/file-diff/email-draft/batch-preview ONLY when direct manipulation, spatial intuition, or structured comparison genuinely outperforms text.",
  "- Composition & v2 primitives: up to 64 blocks. Use `vars` + `derived` (topologically ordered, cycle-free) and `each` (`items` + `template`, max 64) to avoid repetition. Expressions support `+ - * / % ^ == != < <= > >= && || ! ?:`, `sin/cos/tan/sqrt/abs/ln/log/exp/round/min/max/clamp/sum/avg/len`. Use `{{expr}}`, `{{time:expr}}`, `{{money:expr}}`, `{{label:id}}`. Place minimal variable declarations (`range`/`choice`/`inline-var`) immediately before controls so streaming renders usable widgets mid-stream while preserving user edits.",
  "- Layout blocks: `row`/`split` (side-by-side on desktop, stacked on phone), `heading`, `text` (Markdown + LaTeX), `detail`, `glossary`, `callout`, `toc`, `bilingual`, `revision`, `editable-snippet`, `ask-followup`, `guide`, `trend`, `sketch`, `check`, `bar`, `result`, `time`.",
  "- Data & Science: `chart` (`bar`/`line`/`area`/`pie`/`donut`/`scatter`), `radar`, `heatmap`, `box-plot`, `waterfall`, `treemap`, `sankey`, `gantt`, `calendar-heatmap`, `table`, `diagram`, `function`, `parametric` (cartesian or `mode:\"polar\"`), `surface-3d`, `visual` (`function`/`geometry`/`vector`/`number-line`), `schematic` (`circuit`/`optics`/`mechanics`), `canvas`, `animator`.",
  "- Life, Office, Study, DevOps & Tools: `agenda`, `week-plan`, `itinerary`, `map`, `booking`, `weather`, `weather-compare`, `budget`, `recipe`, `decision`, `habit-tracker`, `goal-review`, `email-draft`, `file-preview`, `doc-review`, `spreadsheet`, `meeting-notes`, `source-matrix`, `report`, `batch-preview`, `study-steps`, `quiz`, `flashcards`, `mind-map`, `language-study`, `history-timeline`, `code-tabs`, `file-tree`, `file-diff`, `task-log`, `error-card`, `device-status`, `handoff`, `permission-confirm`, `unit-converter`, `date-calc`, `timezone`, `dynamic-form`, `wizard`, `timer`.",
  "- Honesty, safety & fallback: always set `provenance` (`\"real\"` | `\"estimated\"` | `\"simulated\"`) and a plain-text `fallback` on complex blocks. Never fabricate live data or claim real-world actions succeeded without tool evidence. Mutating actions (`send`, `delete`, `apply`, `pay`) require explicit user confirmation. Keep answers strictly offline-safe (no external CDNs or network calls inside generated UI). Reserve `html` / `show_html` strictly for custom 3D/audio/game experiences that native blocks cannot express.",
  "Example (compact v2): {\"schemaVersion\":2,\"kind\":\"answer\",\"provenance\":\"estimated\",\"blocks\":[{\"kind\":\"text\",\"text\":\"Arrive by 14:50. Adjust commute to see leave time:\"},{\"kind\":\"range\",\"id\":\"trip\",\"label\":\"Commute\",\"min\":10,\"max\":60,\"value\":35,\"unit\":\"min\"},{\"kind\":\"time\",\"label\":\"Leave by\",\"expr\":\"890-trip\"},{\"kind\":\"check\",\"label\":\"Bring updated quote\"}]}",
].join("\n");

/** Ultra-compact guide for small models or tight token budgets. */
export const MOZE_COMPACT_UI_GUIDE = [
  "Moze IUI v2 (compact): default to prose. Emit one fenced `intelligence-ui` JSON only when visuals/controls help. Put `kind` first, `blocks` last, `provenance` (\"real\"|\"estimated\"|\"simulated\"), and `fallback` text. Safe kinds: `answer` (blocks: `text`,`heading`,`range`,`choice`,`check`,`time`,`result`,`bar`,`trend`,`revision`,`detail`,`guide`,`sketch`,`chart`,`function`,`visual`,`table`), `chart`, `function`, `agenda`, `decision`, `budget`, `recipe`, `study-steps`, `file-diff`, `code-tabs`, `unit-converter`, `timezone`, `timer`. No raw HTML for native UI, no fabricated live data, no external URLs.",
].join("\n");

const CAPABILITY_INDEX_LINES: Record<string, string> = {
  browser: "Browser capability is available. Use browser tools when the task or thread context needs a page, DOM, screenshot, click or download. Sign-in policy still applies: never ask for or type a password or one-time code in chat, and use fill_login when a saved login exists.",
  data: "Data capability is available. Use SQL/CSV/Parquet and attached-file tools when the task needs analysis.",
  email: "Email capability is available when an account is connected. Use it for search, reading, drafting and sending.",
  learn: "Skill authoring is available. Read or create skills when the task asks to learn, save or reuse a procedure.",
  coordination: "Team coordination is available. Use teammates, rooms and child threads when the task benefits from them.",
  outstanding: "Outstanding teammate work is available to check when coordinating.",
  "teammate-questions": "Teammates' questions are available to check when coordinating.",
  meetings: "Meetings are not available in this build; never claim a meeting bot ran.",
  "to-connect": "Connections are available on demand from Settings -> Connections; offer the specific one only when the task needs it.",
};

const BALANCED_PRUNABLE_ALWAYS = new Set(["meetings", "to-connect"]);
const GATED_PARTS = new Set(["browser", "data", "email", "learn", "coordination", "outstanding", "teammate-questions"]);

function isShortOrDeictic(text: string): boolean {
  const trimmed = text.trim();
  if (!trimmed) return true;
  const words = trimmed.split(/\s+/).filter(Boolean);
  return trimmed.length <= 24 || words.length <= 3 || SHORT_FOLLOW_UP_RE.test(trimmed) || PRONOUN_RE.test(trimmed);
}

/**
 * Zero-LLM heuristic intent classifier. It never decides that a capability is
 * unavailable: it only decides which heavy section can be replaced by a compact
 * availability index.
 */
export function classifyTurnIntent(userText: string, opts: TurnIntentContext = {}): TurnIntentMask {
  const text = userText ?? "";
  const followUp = isShortOrDeictic(text);
  const history = followUp ? opts.historyText ?? "" : "";
  const corpus = `${text}\n${history}`;
  const signals: string[] = [];
  const add = (value: boolean, signal: string) => {
    if (value) signals.push(signal);
    return value;
  };
  const needsBrowser = add(Boolean(
    (opts.virtualBrowserActive === true) ||
    BROWSER_RE.test(corpus) ||
    (followUp && opts.browserMounted === true && BROWSER_RE.test(history)),
  ), "browser");
  const needsCoordination = add(Boolean(
    opts.isRoom || opts.hasMentions || COORD_RE.test(corpus),
  ), "coordination");
  const needsData = add(Boolean(
    DATA_RE.test(corpus) || opts.hasAttachments === true,
  ), "data");
  const needsEmail = add(EMAIL_RE.test(corpus), "email");
  const needsSkillsAuthoring = add(SKILL_RE.test(corpus), "skills");
  const uncertain = !needsBrowser && !needsCoordination && !needsData && !needsEmail && !needsSkillsAuthoring;
  if (opts.virtualBrowserActive === true) signals.push("virtual-browser-active");
  if (opts.hasAttachments === true) signals.push("attachments");
  if (followUp) signals.push("short-or-deictic");
  if (uncertain) signals.push("capability-index-fallback");
  return {
    needsBrowser,
    needsCoordination,
    needsData,
    needsEmail,
    needsSkillsAuthoring,
    uncertain,
    signals: [...new Set(signals)],
  };
}

export function compilePromptParts(params: {
  parts: PromptPart[];
  mode: PromptMode;
  intent: TurnIntentMask;
  intentGating: boolean;
}): { parts: PromptPart[]; savedBytes: number } {
  if (params.mode === "standard") {
    return { parts: params.parts, savedBytes: 0 };
  }
  let savedBytes = 0;
  const kept: PromptPart[] = [];
  for (const part of params.parts) {
    if (!part.text) continue;
    let replace = false;
    if (BALANCED_PRUNABLE_ALWAYS.has(part.id)) replace = true;
    if (params.intentGating && GATED_PARTS.has(part.id)) {
      const needed =
        part.id === "browser" ? params.intent.needsBrowser :
        part.id === "data" ? params.intent.needsData :
        part.id === "email" ? params.intent.needsEmail :
        part.id === "learn" ? params.intent.needsSkillsAuthoring :
        params.intent.needsCoordination;
      if (!needed) replace = true;
    }
    if (!replace) {
      kept.push(part);
      continue;
    }
    const index = CAPABILITY_INDEX_LINES[part.id];
    if (!index) continue;
    savedBytes += Math.max(0, Buffer.byteLength(part.text, "utf8") - Buffer.byteLength(index, "utf8"));
    kept.push({ ...part, text: index });
  }
  if (params.intentGating) {
    kept.push({ id: "capability-index", label: "Capability index", text: CAPABILITY_INDEX_PROMPT });
  }
  return { parts: kept, savedBytes };
}
