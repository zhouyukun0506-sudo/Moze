/**
 * Moze Intelligence UI 2.0 — Server-Side Response Compiler.
 *
 * Parses streaming assistant output into safe, typed segments, auto-closes
 * completed block boundaries without leaking raw JSON/HTML prefixes, validates
 * schemas & expression dependency graphs, negotiates client capabilities, and
 * emits compact wire payloads + structured diagnostics.
 */

export const IUI_PROTOCOL_VERSION = 2;
export const IUI_MAX_BLOCKS = 64;
export const IUI_MAX_EXPR_LENGTH = 512;
export const IUI_MAX_NESTING = 12;

export type IuiSeverity = "info" | "warning" | "error";

export interface IuiDiagnostic {
  severity: IuiSeverity;
  code: string;
  path: string;
  message: string;
}

export interface IuiClientCapabilities {
  protocolVersion?: number;
  supportsHtmlSandbox?: boolean;
  supports3dCanvas?: boolean;
  supportsAnimation?: boolean;
  supportsTimers?: boolean;
  maxBlocks?: number;
}

export type IuiSegment =
  | { type: "markdown"; text: string }
  | { type: "ui"; slot: number; spec: Record<string, unknown>; streamingPartial: boolean; diagnostics: IuiDiagnostic[] }
  | { type: "streaming" }
  | { type: "broken"; raw: string; error: IuiDiagnostic };

export interface IuiCompiledResponse {
  protocolVersion: number;
  segments: IuiSegment[];
  diagnostics: IuiDiagnostic[];
  stats: {
    totalBlocks: number;
    uiBlocks: number;
    bytesIn: number;
    bytesCompact: number;
    approxTokensSaved: number;
  };
}

const KNOWN_KINDS = new Set([
  "answer", "text", "heading", "inline-var", "glossary", "callout", "toc", "bilingual",
  "revision", "editable-snippet", "ask-followup",
  "chart", "radar", "heatmap", "box-plot", "waterfall", "treemap", "sankey", "gantt",
  "calendar-heatmap", "table", "diagram",
  "function", "parametric", "surface-3d", "visual", "schematic", "canvas", "animator",
  "agenda", "week-plan", "tasks", "habit-tracker", "weather", "weather-compare",
  "itinerary", "map", "booking", "budget", "recipe", "shopping", "restaurant",
  "decision", "goal-review", "finance", "sports",
  "writing", "email-draft", "file-preview", "doc-review", "spreadsheet",
  "meeting-notes", "source-matrix", "report", "batch-preview", "sources",
  "follow-up", "cards", "comparison", "gallery", "accordion", "link",
  "study-steps", "formula", "math-explorer", "quiz", "flashcards", "mind-map",
  "language-study", "history-timeline",
  "code", "code-tabs", "file-tree", "file-diff", "task-log", "error-card",
  "device-status", "handoff", "permission-confirm", "status", "kv", "progress",
  "metric", "dashboard", "usage",
  "calculator", "unit-converter", "date-calc", "timezone", "dynamic-form",
  "wizard", "timer", "actions", "form", "html",
]);

const KIND_ALIASES: Record<string, string> = {
  "flow": "answer",
  "markdown": "text",
  "note": "text",
  "schedule": "agenda",
  "day-plan": "agenda",
  "trip": "itinerary",
  "route": "itinerary",
  "options": "decision",
  "pros-cons": "decision",
  "expense": "budget",
  "step-by-step": "study-steps",
  "solution": "study-steps",
  "walkthrough": "study-steps",
  "figure": "visual",
  "geometry": "visual",
  "vector": "visual",
  "forces": "visual",
  "number-line": "visual",
  "diff": "file-diff",
  "patch": "file-diff",
  "followup": "follow-up",
  "citations": "sources",
  "refs": "sources",
  "graph": "chart",
  "plot": "chart",
  "plot-3d": "surface-3d",
  "3d-surface": "surface-3d",
  "polar": "parametric",
  "circuit": "schematic",
  "optics": "schematic",
  "mechanics": "schematic",
  "sheet": "spreadsheet",
  "calc-table": "spreadsheet",
  "minutes": "meeting-notes",
  "mail-draft": "email-draft",
  "mindmap": "mind-map",
  "concept-graph": "mind-map",
  "world-clock": "timezone",
  "pomodoro": "timer",
  "countdown": "timer",
  "units": "unit-converter",
  "convert": "unit-converter",
};

const CAPABILITY_FALLBACK: Record<string, { cap: keyof IuiClientCapabilities; fallback: string }> = {
  "surface-3d": { cap: "supports3dCanvas", fallback: "function" },
  "animator": { cap: "supportsAnimation", fallback: "function" },
  "timer": { cap: "supportsTimers", fallback: "kv" },
  "html": { cap: "supportsHtmlSandbox", fallback: "text" },
};

const DANGEROUS_EXPR_RE = /\b(?:eval|Function|window|document|globalThis|process|require|import|fetch|XMLHttpRequest|localStorage|__proto__|constructor|prototype)\b/;
const IDENT_RE = /\$?[a-zA-Z_][a-zA-Z0-9_]*/g;
const KEYWORDS = new Set(["true", "false", "pi", "tau", "e", "sin", "cos", "tan", "asin", "acos", "atan", "sinh", "cosh", "tanh", "sqrt", "abs", "ln", "log", "log10", "lg", "exp", "round", "floor", "ceil", "sign", "min", "max", "pow", "clamp", "sum", "avg", "len", "if"]);

export function resolveKind(raw: string): string {
  const key = raw.trim().toLowerCase();
  return KIND_ALIASES[key] ?? key;
}

/** Validates an expression string and returns referenced identifier names. */
export function analyzeExpression(expr: string): { valid: boolean; deps: string[]; error?: string } {
  const trimmed = expr.trim();
  if (!trimmed) return { valid: false, deps: [], error: "Empty expression" };
  if (trimmed.length > IUI_MAX_EXPR_LENGTH) {
    return { valid: false, deps: [], error: `Expression exceeds ${IUI_MAX_EXPR_LENGTH} chars` };
  }
  if (DANGEROUS_EXPR_RE.test(trimmed)) {
    return { valid: false, deps: [], error: "Forbidden host/prototype identifier in expression" };
  }
  let parens = 0;
  for (const ch of trimmed) {
    if (ch === "(") parens++;
    if (ch === ")") parens--;
    if (parens < 0 || parens > IUI_MAX_NESTING) {
      return { valid: false, deps: [], error: "Unbalanced or excessively nested parentheses" };
    }
  }
  if (parens !== 0) return { valid: false, deps: [], error: "Unbalanced parentheses" };
  const deps = new Set<string>();
  const withoutStrings = trimmed.replace(/"[^"]*"|'[^']*'/g, "");
  for (const match of withoutStrings.matchAll(IDENT_RE)) {
    const id = match[0];
    if (!KEYWORDS.has(id.toLowerCase())) deps.add(id);
  }
  return { valid: true, deps: [...deps] };
}

/** Detects circular dependencies among `derived` variable declarations. */
export function detectDerivedCycles(derived: Record<string, unknown>, diagnostics: IuiDiagnostic[]): string[] {
  const deps = new Map<string, string[]>();
  for (const [key, val] of Object.entries(derived)) {
    const expr = typeof val === "string" ? val : (val && typeof val === "object" && "expr" in val ? String((val as Record<string, unknown>).expr ?? "") : "");
    const analysis = analyzeExpression(expr);
    if (!analysis.valid) {
      diagnostics.push({ severity: "error", code: "invalid_expr", path: `derived.${key}`, message: analysis.error ?? "Invalid expression" });
      continue;
    }
    deps.set(key, analysis.deps);
  }
  const state = new Map<string, number>();
  const order: string[] = [];
  const visit = (id: string) => {
    const s = state.get(id) ?? 0;
    if (s === 2) return;
    if (s === 1) {
      diagnostics.push({ severity: "error", code: "cyclic_derived", path: `derived.${id}`, message: `Cyclic dependency at "${id}"` });
      return;
    }
    state.set(id, 1);
    for (const d of deps.get(id) ?? []) {
      if (deps.has(d)) visit(d);
    }
    state.set(id, 2);
    order.push(id);
  };
  for (const key of deps.keys()) visit(key);
  return order;
}

/**
 * Streaming auto-close compiler: extracts only fully completed block objects
 * inside an open `{"kind":"answer","blocks":[ ...` JSON prefix so the client
 * can render interactive controls immediately without leaking raw JSON tokens.
 */
export function compileStreamingAnswerPrefix(partial: string): Record<string, unknown> | null {
  if (partial.length > 65536 || !/^\s*\{\s*(?:"schemaVersion"\s*:\s*\d+\s*,\s*)?"kind"\s*:\s*"answer"\s*,/.test(partial)) {
    return null;
  }
  let depth = 0;
  let lastBlockEnd = 0;
  let quoted = false;
  let escaped = false;
  for (let i = 0; i < partial.length; i++) {
    const c = partial.charCodeAt(i);
    if (escaped) {
      escaped = false;
      continue;
    }
    if (quoted && c === 92) {
      escaped = true;
      continue;
    }
    if (c === 34) quoted = !quoted;
    if (quoted) continue;
    if (c === 123 || c === 91) depth++;
    if (c === 125 || c === 93) depth--;
    if (depth < 0 || depth > IUI_MAX_NESTING + 4) return null;
    if (depth === 2 && c === 125) lastBlockEnd = i + 1;
  }
  if (lastBlockEnd === 0) return null;
  try {
    const parsed = JSON.parse(`${partial.slice(0, lastBlockEnd)}]}`);
    if (parsed && typeof parsed === "object" && Array.isArray((parsed as Record<string, unknown>).blocks)) {
      return parsed as Record<string, unknown>;
    }
  } catch {
    return null;
  }
  return null;
}

/** Normalizes, validates, and negotiates capabilities for one decoded UI spec. */
export function validateAndNegotiateSpec(
  raw: Record<string, unknown>,
  caps: IuiClientCapabilities = {},
): { spec: Record<string, unknown>; diagnostics: IuiDiagnostic[] } {
  const diagnostics: IuiDiagnostic[] = [];
  const spec: Record<string, unknown> = { ...raw };
  const rawKind = String(spec.kind ?? spec.type ?? "");
  let kind = resolveKind(rawKind);
  spec.kind = kind;

  if (!kind) {
    diagnostics.push({ severity: "error", code: "missing_kind", path: "kind", message: "Missing component kind" });
    return { spec, diagnostics };
  }
  if (!KNOWN_KINDS.has(kind)) {
    diagnostics.push({ severity: "warning", code: "unknown_kind", path: "kind", message: `Unrecognized kind "${kind}"` });
  }

  const rule = CAPABILITY_FALLBACK[kind];
  if (rule && caps[rule.cap] === false) {
    diagnostics.push({
      severity: "warning",
      code: "capability_downgrade",
      path: "kind",
      message: `Downgraded "${kind}" -> "${rule.fallback}" because client lacks ${rule.cap}`,
    });
    if (rule.fallback === "text") {
      kind = "text";
      spec.kind = "text";
      spec.text = String(spec.fallback ?? spec.summary ?? spec.title ?? "Interactive preview unavailable on this device.");
    } else {
      spec._requestedKind = kind;
      kind = rule.fallback;
      spec.kind = kind;
    }
  }

  if (spec.derived && typeof spec.derived === "object" && !Array.isArray(spec.derived)) {
    detectDerivedCycles(spec.derived as Record<string, unknown>, diagnostics);
  }

  const maxBlocks = Math.min(caps.maxBlocks ?? IUI_MAX_BLOCKS, IUI_MAX_BLOCKS);
  if (kind === "answer" && Array.isArray(spec.blocks)) {
    const blocks = spec.blocks as unknown[];
    if (blocks.length > maxBlocks) {
      diagnostics.push({ severity: "warning", code: "block_limit", path: "blocks", message: `Truncated blocks to ${maxBlocks}` });
      spec.blocks = blocks.slice(0, maxBlocks);
    }
    const seenIds = new Set<string>();
    (spec.blocks as unknown[]).forEach((b, idx) => {
      if (!b || typeof b !== "object") {
        diagnostics.push({ severity: "error", code: "invalid_block", path: `blocks[${idx}]`, message: "Block must be an object" });
        return;
      }
      const bm = b as Record<string, unknown>;
      if (typeof bm.id === "string" && bm.id.trim()) {
        const id = bm.id.trim();
        if (seenIds.has(id)) {
          diagnostics.push({ severity: "error", code: "duplicate_id", path: `blocks[${idx}].id`, message: `Duplicate id "${id}"` });
        } else {
          seenIds.add(id);
        }
      }
      if (typeof bm.when === "string") {
        const res = analyzeExpression(bm.when);
        if (!res.valid) {
          diagnostics.push({ severity: "error", code: "invalid_when", path: `blocks[${idx}].when`, message: res.error ?? "Invalid condition" });
        }
      }
      if (typeof bm.expr === "string") {
        const res = analyzeExpression(bm.expr);
        if (!res.valid) {
          diagnostics.push({ severity: "error", code: "invalid_expr", path: `blocks[${idx}].expr`, message: res.error ?? "Invalid expression" });
        }
      }
    });
  }

  return { spec, diagnostics };
}

const FENCE_RE = /^ {0,3}(`{3,}|~{3,})([^\r\n]*)\r?$/gm;
const IUI_LANG_RE = /^intelligence-ui\b/i;

const _utf8 = new TextEncoder();
const utf8Bytes = (s: string): number => _utf8.encode(s).length;

/**
 * Full server-side response compiler converting raw model output into safe,
 * token-compact segments with streaming auto-close and diagnostic recovery.
 */
export function compileIuiResponse(
  text: string,
  opts: { isStreaming?: boolean; capabilities?: IuiClientCapabilities } = {},
): IuiCompiledResponse {
  const isStreaming = opts.isStreaming ?? false;
  const caps = opts.capabilities ?? {};
  const segments: IuiSegment[] = [];
  const allDiagnostics: IuiDiagnostic[] = [];
  let cursor = 0;
  let slot = 0;
  let bytesCompact = 0;
  let outerFence: string | null = null;
  let activeFence: string | null = null;
  let payloadStart: number | null = null;

  const pushProse = (raw: string) => {
    const trimmed = raw.trim();
    if (!trimmed) return;
    segments.push({ type: "markdown", text: trimmed });
    bytesCompact += utf8Bytes(trimmed);
  };

  const pushUiPayload = (raw: string, streamingPartial = false) => {
    try {
      const decoded = JSON.parse(raw);
      if (!decoded || typeof decoded !== "object" || Array.isArray(decoded)) {
        throw new Error("Root JSON value must be an object");
      }
      const { spec, diagnostics } = validateAndNegotiateSpec(decoded as Record<string, unknown>, caps);
      allDiagnostics.push(...diagnostics);
      const compact = JSON.stringify(spec);
      bytesCompact += utf8Bytes(compact);
      segments.push({ type: "ui", slot: slot++, spec, streamingPartial, diagnostics });
    } catch (err) {
      const diag: IuiDiagnostic = {
        severity: "error",
        code: "json_syntax",
        path: `slot[${slot}]`,
        message: err instanceof Error ? err.message : "Invalid JSON",
      };
      allDiagnostics.push(diag);
      segments.push({ type: "broken", raw, error: diag });
    }
  };

  FENCE_RE.lastIndex = 0;
  let match: RegExpExecArray | null;
  while ((match = FENCE_RE.exec(text)) !== null) {
    const run = match[1]!;
    const info = match[2]!.trim();
    if (outerFence === null && activeFence === null) {
      if (!IUI_LANG_RE.test(info)) {
        outerFence = run;
        continue;
      }
      pushProse(text.slice(cursor, match.index));
      const rest = info.replace(IUI_LANG_RE, "").trim();
      if (rest.startsWith("{") && rest.endsWith(run) && rest.length > run.length) {
        pushUiPayload(rest.slice(0, rest.length - run.length).trim());
        cursor = match.index + match[0].length;
        continue;
      }
      activeFence = run;
      payloadStart = rest.startsWith("{")
        ? match.index + match[0].indexOf("{")
        : match.index + match[0].length;
      continue;
    }

    const expected = outerFence ?? activeFence!;
    if (run[0] === expected[0] && run.length >= expected.length && info === "") {
      if (outerFence !== null) {
        outerFence = null;
        continue;
      }
      if (payloadStart !== null) {
        pushUiPayload(text.slice(payloadStart, match.index).trim());
        cursor = match.index + match[0].length;
        activeFence = null;
        payloadStart = null;
      }
    }
  }

  if (activeFence !== null && payloadStart !== null) {
    const trailing = text.slice(payloadStart).trim();
    if (isStreaming) {
      const partial = compileStreamingAnswerPrefix(trailing);
      if (partial) {
        const { spec, diagnostics } = validateAndNegotiateSpec(partial, caps);
        allDiagnostics.push(...diagnostics);
        segments.push({ type: "ui", slot, spec, streamingPartial: true, diagnostics });
      }
      segments.push({ type: "streaming" });
    } else if (trailing) {
      pushUiPayload(trailing);
    }
  } else {
    pushProse(text.slice(cursor));
  }

  const bytesIn = utf8Bytes(text);
  const saved = Math.max(0, bytesIn - bytesCompact);
  return {
    protocolVersion: IUI_PROTOCOL_VERSION,
    segments,
    diagnostics: allDiagnostics,
    stats: {
      totalBlocks: segments.length,
      uiBlocks: segments.filter((s) => s.type === "ui").length,
      bytesIn,
      bytesCompact,
      approxTokensSaved: Math.round(saved / 4),
    },
  };
}
