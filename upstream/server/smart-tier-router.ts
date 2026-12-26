import { z } from "zod";

export const smartTierSchema = z.enum(["local_free", "cloud_value", "flagship_council"]);
export type SmartTier = z.infer<typeof smartTierSchema>;

export const CLASSIFY_MODEL_JSON_SCHEMA = {
  name: "moze_smart_tier",
  strict: true,
  schema: {
    type: "object",
    additionalProperties: false,
    required: ["tier", "reason"],
    properties: {
      tier: { type: "string", enum: [...smartTierSchema.options] },
      reason: { type: "string", minLength: 1, maxLength: 300 },
    },
  },
} as const;

export const TIER_COST_WEIGHT: Record<SmartTier, number> = {
  local_free: 0,
  cloud_value: 1,
  flagship_council: 10,
};

export const TIER_ALLOWED_MODELS_HINT: Record<SmartTier, string[]> = {
  local_free: ["local/human-friend-q35-4b", "local/qwen3.5-4b"],
  cloud_value: ["deepseek/deepseek-chat", "qwen/qwen-plus", "gemini/gemini-2.5-flash"],
  flagship_council: ["anthropic/claude-sonnet-4", "openai/gpt-5", "google/gemini-2.5-pro"],
};

export type ClassifyWithModelFn = (prompt: string) => Promise<{ tier: SmartTier; reason: string }>;

export interface SmartRouteInput {
  prompt: string;
  incognitoLocalOnly?: boolean;
  requiresTools?: boolean;
  toolNames?: readonly string[];
  hasCodeOrDiff?: boolean;
  multiStepHint?: boolean;
  highRisk?: boolean;
  riskSignals?: readonly string[];
  contextTokens?: number;
  classifyWithModel?: ClassifyWithModelFn;
  classifierTimeoutMs?: number;
}

export interface SmartRouteDecision {
  tier: SmartTier;
  reason: string;
  estimatedCostWeight: number;
  allowedModelsHint: string[];
}

interface HeuristicResult {
  decision: SmartRouteDecision;
  riskTriggered: boolean;
  score: number;
}

const CJK_CHAR_RE = /[\u3000-\u9fff\uf900-\ufaff]/;
const LATIN_WORD_RE = /[A-Za-z0-9_]+/g;

export function estimatePromptTokens(text: string): number {
  if (!text) return 0;
  let tokens = 0;
  for (const ch of text) if (CJK_CHAR_RE.test(ch)) tokens += 1;
  const withoutCjk = text.replace(/[\u3000-\u9fff\uf900-\ufaff]/g, " ");
  const words = withoutCjk.match(LATIN_WORD_RE)?.length ?? 0;
  tokens += Math.ceil(words * 1.3);
  return tokens;
}

const RISK_PATTERNS: RegExp[] = [
  /\b(?:production|prod)\b[^.\n!?]{0,40}\b(?:deploy|migration|database|db|delete|drop|restart|incident)\b/iu,
  /\b(?:drop\s+table|truncate\s+table|delete\s+from|rm\s+-rf|destructive)\b/iu,
  /\b(?:payment|trading|wire\s+transfer|fund\s+transfer|charge\s+card|live\s+money)\b[^.\n!?]{0,40}\b(?:execute|run|send|process|automate)\b/iu,
  /\b(?:security\s+audit|exploit|vulnerability\s+exploit|private\s+key|seed\s+phrase)\b/iu,
  /(?:生产环境|正式环境|线上(?:环境|数据库|服务|部署)|删库|清表|删除数据|资金划转|自动交易|实盘交易|安全审计|私钥)/u,
];

const MULTI_STEP_PATTERNS: RegExp[] = [
  /\b(?:step\s*1|phase\s*1|first\b[^.\n]{1,80}\bthen\b|firstly\b|multi[- ]step|end[- ]to[- ]end)\b/iu,
  /(?:然后[^。\n]{1,60}(?:接着|最后|再)|第一步[^。\n]{1,60}第二步|分步骤|全流程自动化|多步骤)/u,
];

const HIGH_COMPLEXITY_CODE_PATTERNS: RegExp[] = [
  /\b(?:multi[- ]file|across\s+files|refactor|architecture|distributed|microservice|concurrency|race\s+condition|deadlock|database\s+migration|memory\s+leak)\b/iu,
  /(?:多文件|跨文件|重构|架构设计|分布式|微服务|并发|竞态|死锁|数据库迁移|内存泄漏|底层原理)/u,
];

const MODERATE_CODE_PATTERNS: RegExp[] = [
  /```[\s\S]{0,2000}```/,
  /\b(?:write|implement|debug|fix|code|script|function|sql|query|python|typescript|javascript|regex|unit\s+test)\b[^.\n!?]{0,50}\b(?:script|function|code|bug|error|test|sql|python|typescript|javascript|regex|program)\b/iu,
  /\b(?:write\s+(?:a|an|some)\s+(?:python|sql|javascript|typescript|bash|shell)|regex\s+for)\b/iu,
  /(?:写(?:一)?(?:个|段)?(?:代码|脚本|函数|程序|正则)|帮我(?:写|改)(?:代码|脚本)|代码报错|单元测试|查一下这段代码)/u,
];

const TOOL_INTENT_PATTERNS: RegExp[] = [
  /\b(?:run\s+(?:a\s+)?command|execute\s+(?:a\s+)?command|terminal|shell\s+command|browse\s+the\s+web|scrape|ssh\s+into|edit\s+(?:files?|the\s+repo)|open\s+(?:the\s+)?browser)\b/iu,
  /(?:运行命令|执行命令|终端|命令行|打开浏览器|操作浏览器|改文件|修改本地文件|读取本地文件|部署到服务器)/u,
];

const CASUAL_CHAT_RE =
  /^(?:\s*(?:hi|hello|hey|yo|good\s+(?:morning|night|evening)|thanks|thank\s+you|lol|haha)|\s*(?:你好|您好|嗨|哈喽|在吗|早|早安|晚安|晚上好|早上好|谢谢|哈哈哈|哈哈|嗯嗯|哦哦|好累|有点累|今天有点累|陪我聊聊|聊会儿天|想你))/iu;

function buildDecision(tier: SmartTier, reason: string): SmartRouteDecision {
  return {
    tier,
    reason,
    estimatedCostWeight: TIER_COST_WEIGHT[tier],
    allowedModelsHint: [...TIER_ALLOWED_MODELS_HINT[tier]],
  };
}

export function routeSmartTierHeuristic(input: SmartRouteInput): HeuristicResult {
  const prompt = typeof input.prompt === "string" ? input.prompt : "";
  const trimmed = prompt.trim();

  if (input.incognitoLocalOnly) {
    return {
      decision: buildDecision("local_free", "incognito_local_only: privacy mode forces on-device local tier"),
      riskTriggered: false,
      score: 0,
    };
  }

  const explicitRiskList = Array.isArray(input.riskSignals) ? input.riskSignals.filter(Boolean) : [];
  const riskTriggered =
    input.highRisk === true ||
    explicitRiskList.length > 0 ||
    RISK_PATTERNS.some((re) => re.test(prompt));
  if (riskTriggered) {
    return {
      decision: buildDecision("flagship_council", "explicit_risk_signal: high-stakes or destructive operation needs flagship review"),
      riskTriggered: true,
      score: 12,
    };
  }

  const signals: string[] = [];
  let score = 0;

  const diffMatch = /(?:diff --git|@@\s+-\d+(?:,\d+)?\s+\+\d+(?:,\d+)?\s+@@)/u.test(prompt);
  if (input.hasCodeOrDiff || diffMatch) {
    score += 5;
    signals.push("code_diff");
  }

  let complexCodeHits = 0;
  for (const re of HIGH_COMPLEXITY_CODE_PATTERNS) if (re.test(prompt)) complexCodeHits += 1;
  if (complexCodeHits > 0) {
    const add = Math.min(6, complexCodeHits * 3 + (input.hasCodeOrDiff || diffMatch ? 2 : 0));
    score += add;
    signals.push(`complex_code(${complexCodeHits})`);
  }

  const toolRequested =
    input.requiresTools === true ||
    (Array.isArray(input.toolNames) && input.toolNames.length > 0) ||
    TOOL_INTENT_PATTERNS.some((re) => re.test(prompt));
  if (toolRequested) {
    score += 4;
    signals.push("tools");
  }

  const multiStep = input.multiStepHint === true || MULTI_STEP_PATTERNS.some((re) => re.test(prompt));
  if (multiStep) {
    score += 3;
    signals.push("multi_step");
  }

  const moderateCode = MODERATE_CODE_PATTERNS.some((re) => re.test(prompt));
  if (moderateCode) {
    score += 3;
    signals.push("code_task");
  }

  const promptTokens = estimatePromptTokens(trimmed);
  const contextTokens = typeof input.contextTokens === "number" && Number.isFinite(input.contextTokens) && input.contextTokens > 0
    ? input.contextTokens
    : 0;
  if (promptTokens >= 8000) {
    score += 6;
    signals.push(`long_context(${promptTokens})`);
  } else if (promptTokens >= 2000) {
    score += 3;
    signals.push(`long_prompt(${promptTokens})`);
  } else if (promptTokens >= 500) {
    score += 1;
  }
  if (contextTokens >= 16000) {
    score += 3;
    signals.push(`large_history(${contextTokens})`);
  }

  let tier: SmartTier;
  if (score >= 7) tier = "flagship_council";
  else if (score >= 3) tier = "cloud_value";
  else tier = "local_free";

  if (tier === "local_free" && (CASUAL_CHAT_RE.test(trimmed) || (promptTokens <= 30 && score === 0))) {
    return {
      decision: buildDecision("local_free", `casual_low_complexity: tokens=${promptTokens}, score=${score}`),
      riskTriggered: false,
      score,
    };
  }

  const reason =
    tier === "local_free"
      ? `local_simple: score=${score} below cloud threshold (${signals.join(",") || "no_complex_signals"})`
      : `${tier === "cloud_value" ? "value_cloud" : "flagship_complex"}: score=${score} [${signals.join(",")}]`;
  return { decision: buildDecision(tier, reason), riskTriggered: false, score };
}

const classifierOutputSchema = z
  .object({
    tier: smartTierSchema,
    reason: z.string().min(1).max(1000),
  })
  .strict();

async function withTimeout<T>(promise: Promise<T>, ms: number): Promise<T> {
  let timer: ReturnType<typeof setTimeout> | undefined;
  try {
    return await Promise.race([
      promise,
      new Promise<never>((_, reject) => {
        timer = setTimeout(() => reject(new Error(`classifier_timeout_after_${ms}ms`)), ms);
      }),
    ]);
  } finally {
    if (timer !== undefined) clearTimeout(timer);
  }
}

export async function routeSmartTier(input: SmartRouteInput): Promise<SmartRouteDecision> {
  const heuristic = routeSmartTierHeuristic(input);

  if (input.incognitoLocalOnly) {
    return heuristic.decision;
  }

  if (typeof input.classifyWithModel === "function") {
    const timeoutMs =
      typeof input.classifierTimeoutMs === "number" && input.classifierTimeoutMs > 0
        ? input.classifierTimeoutMs
        : 3000;
    try {
      const raw = await withTimeout(Promise.resolve(input.classifyWithModel(input.prompt)), timeoutMs);
      const parsed = classifierOutputSchema.safeParse(raw);
      if (parsed.success) {
        const modelTier = parsed.data.tier;
        if (heuristic.riskTriggered && modelTier !== "flagship_council") {
          return buildDecision(
            "flagship_council",
            `risk_floor_overrides_model: model suggested ${modelTier}, explicit risk keeps flagship_council`,
          );
        }
        return buildDecision(modelTier, `model_classifier: ${parsed.data.reason}`);
      }
      return buildDecision(
        heuristic.decision.tier,
        `model_classifier_fallback(invalid_output): ${heuristic.decision.reason}`,
      );
    } catch (error) {
      const message = error instanceof Error ? error.message : String(error);
      return buildDecision(
        heuristic.decision.tier,
        `model_classifier_fallback(${message.slice(0, 120)}): ${heuristic.decision.reason}`,
      );
    }
  }

  return heuristic.decision;
}
