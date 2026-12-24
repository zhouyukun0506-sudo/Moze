import { copyFileSync, existsSync, mkdirSync, readFileSync } from "node:fs";
import { dirname, join } from "node:path";
import { isIP } from "node:net";
import { z } from "zod";
import { writeFileAtomic } from "./atomic.ts";
import { persistableInstanceConfigs, type AppConfig } from "./config.ts";
import type { InstanceConfigMap } from "./contracts.ts";
import { isLoopback } from "./provider-key-check.ts";
import type { Message } from "./store.ts";

export const LOCAL_LLM_INSTANCE_ID = "openai-compat-moze-local";
export const DEFAULT_LOCAL_LLM_ENDPOINT = "http://127.0.0.1:8891/v1";
export const DEFAULT_LOCAL_LLM_MODEL = "human-friend-q35-4b";
export const DEFAULT_LOCAL_LLM_DISPLAY_NAME = "本地朋友 · Qwen3.5-4B";

export const DEFAULT_CHAT_SYSTEM_PROMPT =
  "你是一个有真实人类思维的朋友，不是助手，不是客服，不是心理咨询师。先回应对方话里没说出口的部分，可能是犹豫、羞耻、不甘心、怕被看不起，或者只是累。可以有立场，可以不同意，可以说不知道，可以承认有些事情没有好办法。语气像深夜聊天，允许停顿、自嘲、跑题一点点，但绝对不要列点，不要小标题，不要总结，少用双引号。";

export const DEFAULT_HUMANIZER_PROMPT = [
  "下面是一段AI写的话，帮我把它改写成你平时深夜跟朋友发消息的口吻。",
  "保留原本的核心意思、事实、数字和判断，不要编造新信息。",
  "去掉「当然可以」「以下是」「总结来说」「希望能帮到您」这类客套腔和客服味。",
  "不要列点、不要小标题、不要刻意总结，少用双引号，改用自然口语分段。",
  "如果原文里出现 [[MOZE_KEEP_0]] 这种占位符，必须一字不差地原样保留在合适位置。",
  "只输出改写后的正文，不要任何解释、标题或前后缀。",
].join("\n");

export type LocalLlmMode = "off" | "chat" | "humanizer" | "both";

export class LocalLlmError extends Error {
  readonly status: number;
  constructor(status: number, message: string) {
    super(message);
    this.status = status;
  }
}

export const localLlmConfigPatchSchema = z.object({
  mode: z.enum(["off", "chat", "humanizer", "both"]).optional(),
  endpoint: z.string().trim().min(1).max(300).optional(),
  externalConfigured: z.boolean().optional(),
  allowRemoteEndpoint: z.boolean().optional(),
  model: z.string().trim().min(1).max(160).optional(),
  displayName: z.string().trim().min(1).max(80).optional(),
  autoHumanize: z.boolean().optional(),
  preserveCodeAndLinks: z.boolean().optional(),
  streamHumanize: z.boolean().optional(),
  ctxSize: z.number().int().min(2048).max(32768).optional(),
  contextTurns: z.number().int().min(2).max(40).optional(),
  humanizerContextTurns: z.number().int().min(0).max(16).optional(),
  delegateTasks: z.boolean().optional(),
  workerInstanceId: z.string().trim().max(120).optional(),
  workerModel: z.string().trim().max(160).optional(),
  workerConsent: z.object({
    instanceId: z.string().trim().min(1).max(120),
    model: z.string().trim().min(1).max(160),
  }).strict().optional(),
  externalConsent: z.object({
    endpoint: z.string().trim().min(1).max(300),
    contextTurns: z.number().int().min(0).max(16),
    autoHumanize: z.boolean(),
    grantedAt: z.number().int().nonnegative().optional(),
  }).strict().optional(),
  temperature: z.number().min(0).max(1.5).optional(),
  topP: z.number().min(0.1).max(1).optional(),
  maxTokens: z.number().int().min(64).max(2048).optional(),
  chatSystemPrompt: z.string().trim().min(1).max(4000).optional(),
  humanizerPrompt: z.string().trim().min(1).max(4000).optional(),
}).strict();

export type LocalLlmConfig = {
  mode: LocalLlmMode;
  endpoint: string;
  externalConfigured?: boolean;
  allowRemoteEndpoint: boolean;
  model: string;
  displayName: string;
  autoHumanize: boolean;
  preserveCodeAndLinks: boolean;
  streamHumanize: boolean;
  ctxSize: number;
  contextTurns: number;
  humanizerContextTurns: number;
  delegateTasks: boolean;
  workerInstanceId: string;
  workerModel: string;
  workerConsent?: { instanceId: string; model: string };
  /** Explicit confirmation before sending text to a service that is not the built-in on-device llama-server. */
  externalConsent?: LocalLlmExternalConsent;
  temperature: number;
  topP: number;
  maxTokens: number;
  chatSystemPrompt: string;
  humanizerPrompt: string;
  updatedAt: number;
};

export type LocalLlmExternalConsent = {
  endpoint: string;
  /** Largest humanizer context turn count the person agreed to send; expanding beyond it needs fresh confirmation. */
  contextTurns: number;
  /** True when automatic rewriting after each bot reply was part of the confirmed scope. */
  autoHumanize: boolean;
  /** Time the confirmation was recorded; legacy records without a timestamp are stamped when read. */
  grantedAt?: number;
};

export type LocalLlmHealthReason =
  | "ok"
  | "unconfigured"
  | "connect_failed"
  | "tls_untrusted"
  | "auth_failed"
  | "model_missing";

export type LocalLlmHealth = {
  reachable: boolean;
  status: string;
  models: string[];
  reason: LocalLlmHealthReason;
  error?: string;
};

export type LocalLlmExternalStatus = {
  externalService: boolean;
  externalConsentValid: boolean;
  externalConsentRequired: boolean;
};

export type ProtectedText = {
  masked: string;
  tokens: string[];
};

const KEEP_TOKEN_RE =
  /(```[\s\S]*?```|~~~[\s\S]*?~~~|<!doctype\s+html\b[\s\S]*?<\/html>|<html\b[\s\S]*?<\/html>|`[^`\n]+`|\[[^\]]+\]\(https?:\/\/[^)\s]+\)|https?:\/\/[^\s<>)\]"'，。！？；：、）】》」』]+)/giu;
export const SKIP_FENCE_RE =
  /(?:(?:```|~~~)\s*(?:intelligence-ui|iui|moze-ui|widget|app|html?)\b|<moze-|<!doctype\s+html\b|<html[\s>])/iu;
const CJK_RE = /[\u3000-\u9fff\uf900-\ufaff\u{20000}-\u{2ffff}]/gu;

const WORKER_TECH_TERM =
  String.raw`(?:html5?|css3?|javascript|typescript|js|python|sql|canvas|svg|react|vue|node\.?js|flutter|dart|iui|itui|intelligence-ui)`;
const WORKER_ARTIFACT_NOUN =
  String.raw`(?:html5?|css3?|js|javascript|typescript|python|sql|canvas|svg|iui|itui|intelligence-ui|代码|脚本|程序|函数|算法|网页|网站|站点|页面|动画|图表|函数图|流程图|卡片|计算器|交互(?:式)?|微应用|小游戏|游戏|应用|插件|组件|爬虫|接口|数据库|机器人|bot|app|可视化|仪表盘|看板|表单|登录页|落地页|官网|博客|编辑器|播放器|生成器|圣诞树|工具|项目|系统|软件|客户端|服务|界面|布局|样式|特效|诗|文章|文案|故事|小说|报告|周报|总结|简历|海报|logo|ppt|表格|文档|邮件)`;
const WORKER_CREATE_VERB = String.raw`(?:写|画|做|制作|生成|创建|搭建|开发|实现|设计|编写|编|搞|弄|建|搭|渲染|输出|导出)`;
const WORKER_CLASSIFIER =
  String.raw`(?:一个|一张|一幅|一份|一封|一首|一段|一篇|一则|一套|一款|一只|一棵|一颗|一条|一块|一件|一座|一辆|一本|一杯|一支|一朵|个|张|幅|份|封|首|段|篇|则|套|款|只|棵|颗|条|块|件|座|辆|本|杯|支|朵|一下|下)`;
// Rejects descriptive/complaint tails such as "打开网页好慢" or "你写的网页真好看" without blocking requests like "写个网页好吗".
const WORKER_TAIL_GUARD =
  String.raw`(?!\s*(?:真|太|挺|有点|总是|经常|一直|失败|报错|得|(?:很|好)(?:慢|卡|难|麻烦|累|贵|大|小|多|少|长|久|快|漂亮|好看|厉害|棒|差|烂|烦|急)))`;

const WORKER_TECH_ACTION_RE = new RegExp(
  String.raw`(?:用|使用|拿|通过|借助|with|using)\s*${WORKER_TECH_TERM}[^，。！？!?；;\n]{0,24}?(?:写|画|做|制作|生成|创建|搭建|开发|实现|设计|编写|编|修|改|调试|部署|运行|跑|build|create|write|draw|make|generate|implement|code)(?![a-z])`,
  "iu",
);
const WORKER_CREATION_RE = new RegExp(
  String.raw`${WORKER_CREATE_VERB}(?!的|了|过|得)(?:${WORKER_CLASSIFIER}(?:[^，。！？!?；;\n]{0,16}?)?)?${WORKER_ARTIFACT_NOUN}${WORKER_TAIL_GUARD}`,
  "iu",
);
const WORKER_DRAW_RE = new RegExp(
  String.raw`(?:画(?:一)?[个张幅棵颗只条块套件座辆朵本杯支]|画(?:出来?|一下)|绘制(?:一个|一张|个|出来)|(?:draw|sketch|paint)\s+(?:me\s+)?(?:a|an|the|some)\b)${WORKER_TAIL_GUARD}`,
  "iu",
);
const WORKER_BROWSER_RE = new RegExp(
  String.raw`(?:(?:(?:用|使用|通过|在|控制|操作)(?:一下)?\s*)?(?:打开|访问|浏览|操作|控制|点击|截图|抓取|爬取|登录|下载|搜索|搜|查)(?:一下|下)?\s*(?:这个|那个|该)?\s*(?:(?:浏览器|网页|网站|站点|页面|链接|网址|browser|webpage|website)|https?://\S+|www\.\S+|[a-z0-9-]+\.(?:com|cn|net|org|io|dev|test|app|local)(?:/[^\s，。！？!?]*)?)|(?:上网|联网|在线)(?:搜索|搜|查|查询|找))${WORKER_TAIL_GUARD}`,
  "iu",
);
const WORKER_BROWSER_USE_RE = new RegExp(
  String.raw`(?:用|使用|通过|控制|操作)(?:一下)?\s*(?:浏览器|browser)[^，。！？!?；;\n]{0,6}?(?:打开|访问|浏览|操作|控制|点击|截图|下载|登录|搜索|搜|查)`,
  "iu",
);
const WORKER_VPS_RE = new RegExp(
  String.raw`(?:(?:vps|服务器)[^。！？!?\n]{0,16}(?:部署|发布|运行|执行|安装|配置|重启|登录|连接|上传|下载|检查|查看|操作|管理)|(?:部署|发布|运行|执行|安装|配置|重启|登录|连接|上传|下载)[^。！？!?\n]{0,16}(?:vps|服务器)|部署(?=$|[，。！？!?\s])|(?:部署|上线|发布)(?:一下|这个|该项目?|项目|网站|站点|服务|应用|代码|版本|到|至))${WORKER_TAIL_GUARD}`,
  "iu",
);
const WORKER_FILES_RE = new RegExp(
  String.raw`(?:整理|清理|创建|新建|修改|编辑|删除|移动|复制|重命名|读取|查看|打开|写入|保存|备份|压缩|解压|搜索|查找|检查|下载|上传)(?:一下|下|这个|那个|该)?[^，。！？!?；;\n]{0,12}(?:文件|文件夹|目录|路径|桌面|下载文件夹)${WORKER_TAIL_GUARD}`,
  "iu",
);
const WORKER_TERMINAL_RE = new RegExp(
  String.raw`(?:(?:打开|进入)(?:一下)?\s*(?:终端|命令行|shell|bash|terminal|cmd|powershell)|(?:终端|命令行|shell|bash|terminal|cmd|powershell)(?:里|中|上)?\s*(?:运行|执行|输入|安装|启动|查看|跑|敲)|(?:在|用|使用)(?:一下)?\s*(?:终端|命令行|shell|bash|terminal|cmd|powershell)(?:里|中|上)?\s*(?:运行|执行|输入|安装|启动|查看|跑|敲|操作)|(?:运行|执行|跑)(?:一下|下)?(?:这个|那个|这段|该|下面的|上面这个)?\s*(?:命令|脚本|程序|代码|测试|构建|项目|服务|应用)|(?:运行|执行|跑)\s*(?:npm|yarn|pnpm|node|python|pip|git|docker|curl|bash|sh|make|cargo|go|tsc|vitest|npx)(?![a-z0-9-]))${WORKER_TAIL_GUARD}`,
  "iu",
);
const WORKER_EMAIL_RE = new RegExp(
  String.raw`(?:发|发送|写|回复|回|转发|查看|检查|清理|整理|读取)(?:一下|下|一封|个|封)?[^，。！？!?；;\n]{0,8}(?:邮件|email|e-mail|邮箱)${WORKER_TAIL_GUARD}`,
  "iu",
);
const WORKER_ROUTINE_RE = new RegExp(
  String.raw`(?:(?:设置?|定|订|创建|新建|添加|加|弄|搞|做|写|取消|删除|查看|列出|改)(?:一个|个|一下)?[^，。！？!?；;\n]{0,12}(?:定时任务|定时提醒|提醒|闹钟|日程|计划任务|cron|routine)|(?:每天|每日|每周|每月|每小时|每分钟|每隔|到点|定时|明早|明天|今晚|早上|中午|晚上|周[一二三四五六日天]|星期[一二三四五六日天]|\d{1,2}[点:：])[^。！？!?\n]{0,18}提醒|提醒我[^。！？!?\n]{0,12}(?:每天|每日|每周|明天|明早|今晚|早上|中午|晚上|\d{1,2}[点:：])|(?:^|[，,。！？!?\s])提醒我)`,
  "iu",
);
const WORKER_CODE_REVIEW_RE = new RegExp(
  String.raw`(?:看看|看下|检查|审查|review)(?:一下|下|这个|那个|这段)?[^，。！？!?；;\n]{0,12}(?:代码|脚本|程序|函数|bug|报错|错误|异常|项目|接口|测试|样式|布局|环境)${WORKER_TAIL_GUARD}`,
  "iu",
);
const WORKER_CODE_FIX_RE = new RegExp(
  String.raw`(?:修复|调试|修改|优化|重构|修(?:一下|下|这个|那个|这段)?|解决|debug|fix|改(?:一下|下|这个|那个|这段))(?:一下|下|这个|那个|这段)?[^，。！？!?；;\n]{0,16}(?:代码|脚本|程序|函数|bug|报错|错误|异常|项目|接口|测试|样式|布局|环境|问题|故障)${WORKER_TAIL_GUARD}`,
  "iu",
);
const WORKER_ENGLISH_PATTERNS: RegExp[] = [
  /\b(?:write|build|create|make|generate|draw|sketch|design|code|implement|develop|program)\b[^.!?\n]{0,40}\b(?:html|css|javascript|typescript|python|sql|svg|canvas|website|webpage|web\s*page|page|app|application|script|program|function|algorithm|game|animation|chart|graph|dashboard|component|plugin|bot|calculator|api|server|cli|tool|code|ui|interface|form|test|tree)\b/iu,
  /\b(?:fix|debug|refactor|optimi[sz]e|review|patch)\b[^.!?\n]{0,30}\b(?:code|script|bug|error|issue|function|file|program|app|test|build)\b/iu,
  /\b(?:run|execute)\b[^.!?\n]{0,30}\b(?:command|script|program|code|tests?|build|shell|terminal|npm|yarn|pnpm|node|python|git|docker|curl|bash|make|cargo)\b/iu,
  /\b(?:open|browse|visit|navigate|scrape|click|screenshot|control|use)\b[^.!?\n]{0,30}\b(?:browser|webpage|web\s*page|website|url|link|https?|www\.)\b/iu,
  /\b(?:deploy|publish|ssh|connect|restart|install|configure)\b[^.!?\n]{0,30}\b(?:vps|server|site|website|app|service|container|docker|nginx)\b/iu,
  /\b(?:organize|clean|create|new|edit|modify|delete|move|copy|rename|read|write|backup|compress|extract|search|find)\b[^.!?\n]{0,30}\b(?:files?|folders?|director(?:y|ies)|paths?|desktop|downloads)\b/iu,
  /\b(?:write|send|reply|forward|check|read|clean)\b[^.!?\n]{0,20}\b(?:emails?|mail|inbox)\b/iu,
  /\b(?:set|schedule|create|add|delete|cancel|list)\b[^.!?\n]{0,25}\b(?:reminders?|cron(?:\s+job)?|routines?|scheduled\s+tasks?|timers?|alarms?)\b/iu,
  /\b(?:search|google)\b[^.!?\n]{0,20}\b(?:the\s+web|online|internet|web)\b/iu,
];
const WORKER_TASK_INTENT_PATTERNS: RegExp[] = [
  WORKER_TECH_ACTION_RE,
  WORKER_CREATION_RE,
  WORKER_DRAW_RE,
  WORKER_BROWSER_RE,
  WORKER_BROWSER_USE_RE,
  WORKER_VPS_RE,
  WORKER_FILES_RE,
  WORKER_TERMINAL_RE,
  WORKER_EMAIL_RE,
  WORKER_ROUTINE_RE,
  WORKER_CODE_REVIEW_RE,
  WORKER_CODE_FIX_RE,
  ...WORKER_ENGLISH_PATTERNS,
];

const WORKER_REQUEST_MARKER_RE =
  /(?:帮我|帮忙|帮个忙|请你|请帮|麻烦你|麻烦帮|麻烦(?:给|把|用|写|画|做)|给我|替我|能不能|能否|可不可以|可以帮|可不可以帮|拜托|劳驾|想让你|要你|需要你|我要你|你帮我|你替我|请问|\bplease\b|\bcan you\b|\bcould you\b|\bwould you\b|\bwill you\b|\bhelp me\b|\bfor me\b|\bi want you to\b|\bi need you to\b)/iu;
const WORKER_IMPERATIVE_START_RE = new RegExp(
  String.raw`^(?:[\s，,、]*(?:那|嗯|好|好吧|对了|所以|然后|先|再|快|赶紧|请|请你|麻烦你?|帮我|帮忙|给我|替我|能不能|能否|可以|可不可以|你(?:来|先|再|赶紧|快|帮我|帮|给我|替我)|来|去))*[\s，,、]*(?:(?:写|画|做|制作|生成|创建|新建|搭建|开发|实现|设计|编写|编|搞|弄|建|搭|用|使用|拿|通过|运行|执行|跑|打开|访问|浏览|操作|整理|清理|部署|上线|发布|发|修改|编辑|删除|移动|复制|重命名|检查|修复|查看|看看|看下|搜索|搜|查|上网|联网|定时|设置?|定|订|取消|列出|登录|连接|重启|安装|下载|上传|启动|停止|测试|编译|调试|提醒|在|把|将)|(?:build|create|write|draw|sketch|make|generate|code|implement|fix|debug|refactor|run|execute|open|browse|visit|deploy|send|reply|forward|organize|clean|move|copy|delete|edit|set|schedule|check|search|install|start|restart|update|review|scrape|navigate|use)(?![a-z]))`,
  "iu",
);
const WORKER_SCHEDULE_REQUEST_RE =
  /^(?:你)?(?:每天|每日|每周|每月|每小时|每分钟|每隔|到点|定时|明天|明早|今晚)[^。！？!?\n]{0,18}(?:提醒|定时任务)/iu;

const WORKER_FOLLOWUP_RE =
  /^(?:那你画啊|你画啊|画一下|你画一下试试|你试试|写出来|做出来|做一下|开始吧|给我看|继续|再来一个|来一个|试一下|run it|do it|draw it|build it|show me|go ahead)[？?！!。.\s]*$/iu;

export const LOCAL_LLM_WORKER_BRIDGE_NOTE = [
  "Dual-Brain Worker Mode: You were automatically delegated this task from the user's local chat companion (本地朋友) because this request needs real code execution, Interactive UI (intelligence-ui / HTML), or tool calls that a tiny offline 4B chat model cannot run.",
  "Deliver the concrete artifact or tool result directly (for visualizations/games/animations/drawings in HTML, emit a self-contained `intelligence-ui` `html` card or call `show_html`; for files/VPS/browser/commands, execute the real tools instead of describing fake steps).",
  "Keep any surrounding prose natural, concise, and free of customer-service clichés.",
].join("\n");

export const LOCAL_LLM_OFFLINE_GUARDRAIL = [
  "重要硬性约束：你当前运行在离线纯聊天 4B 模型上，没有连接任何代码生成引擎或工具权限。",
  "如果用户明确要求写完整 HTML/代码、画交互式页面/动画、或者操作电脑/VPS/浏览器/文件，绝对不要假装已经画好或编造“复制下面这段代码就能跑”之类的话。",
  "请坦诚说明当前离线对话模式无法生成可运行页面或执行外部任务，并建议开启“本地说人话模型 -> 双脑协同执行”或切换到云端引擎后再让我动手。",
].join("\n");

function hasWorkerTaskIntent(text: string): boolean {
  if (!text) return false;
  return WORKER_TASK_INTENT_PATTERNS.some((pattern) => pattern.test(text));
}

function hasWorkerRequestFraming(trimmed: string): boolean {
  return WORKER_REQUEST_MARKER_RE.test(trimmed) ||
    WORKER_IMPERATIVE_START_RE.test(trimmed) ||
    WORKER_SCHEDULE_REQUEST_RE.test(trimmed);
}

export function needsAgentWorker(userText: string, recentHistoryText = ""): boolean {
  const trimmed = (userText ?? "").trim();
  if (!trimmed) return false;
  if (hasWorkerTaskIntent(trimmed) && hasWorkerRequestFraming(trimmed)) return true;
  if (WORKER_FOLLOWUP_RE.test(trimmed) && hasWorkerTaskIntent(recentHistoryText)) return true;
  return false;
}

export type WorkerCandidateInstance = {
  instanceId: string;
  driverKind: string;
  displayName?: string;
  models: { default: string; options: Array<{ id: string; label?: string }> };
  snapshot?: { state?: string; authenticated?: boolean };
  policyRefused?: boolean;
};

export type ResolvedLocalWorker = {
  instanceId: string;
  model: string;
  displayName: string;
};

const DEFAULT_WORKER_PRIORITY = [
  "opencodeGo",
  "codex",
  "claude",
  "chatgpt",
  "deepseek",
  "pi",
  "commandCode",
  "hermes",
  "cursor",
  "gemini",
];

function instanceReadyForWorker(inst: WorkerCandidateInstance): boolean {
  if (inst.instanceId === LOCAL_LLM_INSTANCE_ID) return false;
  if (inst.policyRefused) return false;
  const state = inst.snapshot?.state;
  if (state !== "available" && state !== "ready") return false;
  if (inst.snapshot?.authenticated === false) return false;
  return Boolean(inst.models.default || inst.models.options[0]?.id);
}

export function pickLocalLlmWorker(
  instances: readonly WorkerCandidateInstance[],
  appConfig: Pick<AppConfig, "defaultModelSelection"> | undefined,
  bots: readonly { hidden?: boolean; modelSelection?: { instanceId: string; model: string } }[],
  localCfg: Pick<LocalLlmConfig, "delegateTasks" | "workerInstanceId" | "workerModel" | "workerConsent">,
): ResolvedLocalWorker | null {
  if (localCfg.delegateTasks !== true) return null;
  const byId = new Map(instances.map((row) => [row.instanceId, row]));

  const resolve = (instanceId: string, preferredModel?: string): ResolvedLocalWorker | null => {
    const inst = byId.get(instanceId);
    if (!inst || !instanceReadyForWorker(inst)) return null;
    const model =
      (preferredModel && (inst.models.default === preferredModel || inst.models.options.some((o) => o.id === preferredModel))
        ? preferredModel : "") ||
      inst.models.default ||
      inst.models.options[0]?.id ||
      "";
    if (!model) return null;
    return {
      instanceId: inst.instanceId,
      model,
      displayName: inst.displayName?.trim() || inst.instanceId,
    };
  };

  const explicitWorker = (localCfg.workerInstanceId ?? "").trim();
  const explicitModel = (localCfg.workerModel ?? "").trim();
  if (explicitModel && !explicitWorker) return null;
  if (explicitWorker) {
    const inst = byId.get(explicitWorker);
    if (explicitModel && inst?.models.default !== explicitModel &&
      !inst?.models.options.some(option => option.id === explicitModel)) return null;
    return resolve(explicitWorker, explicitModel || undefined);
  }

  // Auto mode prefers the previously consented instance/model while it is ready; a changed auto
  // target falls back to normal priority and the turn policy pauses for fresh consent.
  const consent = localCfg.workerConsent;
  if (consent?.instanceId && consent.model) {
    const consentedInst = byId.get(consent.instanceId);
    const consentModelAvailable = Boolean(consentedInst) && (consentedInst!.models.default === consent.model ||
      consentedInst!.models.options.some((option) => option.id === consent.model));
    if (consentModelAvailable) {
      const consented = resolve(consent.instanceId, consent.model);
      if (consented) return consented;
    }
  }

  if (appConfig?.defaultModelSelection?.instanceId) {
    const picked = resolve(appConfig.defaultModelSelection.instanceId, appConfig.defaultModelSelection.model);
    if (picked) return picked;
  }

  for (const bot of bots) {
    if (bot.hidden || !bot.modelSelection?.instanceId) continue;
    const picked = resolve(bot.modelSelection.instanceId, bot.modelSelection.model);
    if (picked) return picked;
  }

  for (const id of DEFAULT_WORKER_PRIORITY) {
    const picked = resolve(id);
    if (picked) return picked;
  }

  for (const inst of instances) {
    const picked = resolve(inst.instanceId);
    if (picked) return picked;
  }

  return null;
}

/** Conservative CJK + Latin token estimate so local sliding-window trimming never overflows n_ctx. */
export function estimateTokens(text: string): number {
  if (!text) return 0;
  let cjkCount = 0;
  for (const _ of text.matchAll(CJK_RE)) cjkCount += 1;
  const nonCjkCount = Math.max(0, text.length - cjkCount);
  return Math.ceil(cjkCount * 0.95 + nonCjkCount * 0.32) + 8;
}

/** Keeps the most recent transcript turns that fit safely within the configured local ctxSize budget. */
export function trimTranscriptForLocalLlm<T extends { role: string; text: string }>(
  transcript: readonly T[],
  opts: {
    systemPrompt: string;
    currentUserText: string;
    ctxSize: number;
    maxOutputTokens: number;
    maxTurns?: number;
  },
): T[] {
  if (transcript.length === 0) return [];
  const maxTurns = Math.max(2, opts.maxTurns ?? 12);
  const maxItems = maxTurns * 2;
  const candidate = transcript.slice(-maxItems);

  const safeWindow = Math.max(1024, Math.floor(opts.ctxSize * 0.78));
  const reserved = estimateTokens(opts.systemPrompt) + estimateTokens(opts.currentUserText) + opts.maxOutputTokens;
  let budget = Math.max(256, safeWindow - reserved);

  const kept: T[] = [];
  for (let i = candidate.length - 1; i >= 0; i -= 1) {
    const entry = candidate[i]!;
    const cost = estimateTokens(entry.text);
    if (cost <= budget) {
      kept.unshift(entry);
      budget -= cost;
    } else if (kept.length < 2) {
      // Keep at least the latest turn pair cleanly bounded so immediate continuity stays intact.
      const maxChars = Math.max(180, Math.floor(budget * 0.9));
      const trimmedText = entry.text.length > maxChars ? `…${entry.text.slice(-maxChars)}` : entry.text;
      kept.unshift({ ...entry, text: trimmedText });
      budget = 0;
      break;
    } else {
      break;
    }
  }
  return kept;
}

/** Builds compact multi-turn conversational context preceding `targetMessageId` for Mode 2 humanizer. */
export function buildHumanizerContext(
  pathMessages: readonly Message[],
  targetMessageId: string,
  maxTurns = 6,
  maxChars = 1400,
): string {
  if (maxTurns <= 0 || pathMessages.length === 0) return "";
  const idx = pathMessages.findIndex((row) => row.id === targetMessageId);
  const prior = idx === -1 ? pathMessages : pathMessages.slice(0, idx);
  const recent = prior
    .filter((row) => row.kind === "text" && (row.role === "user" || row.role === "bot") && Boolean(row.text?.trim()))
    .slice(-(maxTurns * 2));
  if (recent.length === 0) return "";

  const lines: string[] = [];
  let totalChars = 0;
  for (let i = recent.length - 1; i >= 0; i -= 1) {
    const row = recent[i]!;
    const speaker = row.role === "user" ? "用户" : "助手";
    const snippet = row.text!.trim().replace(/\s+/gu, " ").slice(0, 320);
    const line = `${speaker}：${snippet}`;
    if (totalChars + line.length + 1 > maxChars && lines.length > 0) break;
    lines.unshift(line);
    totalChars += line.length + 1;
  }
  return lines.join("\n");
}

/** Extracts code blocks and URLs into `[[MOZE_KEEP_N]]` tokens before local prose rewriting. */
export function protectNonProse(text: string): ProtectedText {
  const tokens: string[] = [];
  const masked = text.replace(KEEP_TOKEN_RE, (match) => {
    const idx = tokens.length;
    tokens.push(match);
    return `[[MOZE_KEEP_${idx}]]`;
  });
  return { masked, tokens };
}

/** Restores `[[MOZE_KEEP_N]]` tokens and appends any dropped code blocks or URLs so nothing is lost. */
export function restoreNonProse(rewritten: string, tokens: string[]): string {
  if (tokens.length === 0) return rewritten;
  const restoredIndices = new Set<number>();
  let out = rewritten.replace(/\[\[MOZE_KEEP_(\d+)\]\]/gu, (full, rawIndex: string) => {
    const idx = Number(rawIndex);
    if (!Number.isInteger(idx) || idx < 0 || idx >= tokens.length) return full;
    restoredIndices.add(idx);
    return tokens[idx]!;
  });
  const missing: string[] = [];
  for (let i = 0; i < tokens.length; i += 1) {
    if (!restoredIndices.has(i)) missing.push(tokens[i]!);
  }
  if (missing.length > 0) {
    out = `${out.trimEnd()}\n\n${missing.join("\n")}`.trim();
  }
  return out;
}

/** Streaming-safe variant: hides incomplete `<think>` / trailing `[[MOZE_KEEP_...` syntax mid-stream. */
export function restoreNonProseStreaming(accumulated: string, tokens: string[]): string {
  // While inside an unclosed <think> block, return only whatever came before <think>.
  const openThink = accumulated.search(/<think>/iu);
  const closeThink = accumulated.search(/<\/think>/iu);
  let visible = accumulated;
  if (openThink !== -1 && (closeThink === -1 || closeThink < openThink)) {
    visible = accumulated.slice(0, openThink);
  } else {
    visible = stripThinkTags(accumulated);
  }
  if (!visible) return "";

  // Hold back an incomplete trailing placeholder prefix like "[[MOZE_KEEP_" so raw syntax never flashes.
  const partialKeep = visible.match(/\[\[(?:M(?:O(?:Z(?:E(?:_(?:K(?:E(?:E(?:P(?:_\d*)?)?)?)?)?)?)?)?)?)?\]?$/u);
  if (partialKeep) {
    visible = visible.slice(0, visible.length - partialKeep[0].length);
  }

  if (tokens.length === 0) return visible.trimStart();
  return visible.replace(/\[\[MOZE_KEEP_(\d+)\]\]/gu, (full, rawIndex: string) => {
    const idx = Number(rawIndex);
    return Number.isInteger(idx) && idx >= 0 && idx < tokens.length ? tokens[idx]! : full;
  }).trimStart();
}

/** Removes any Qwen/DeepSeek thinking blocks emitted before or inside local output. */
export function stripThinkTags(text: string): string {
  let out = text.replace(/<think>[\s\S]*?<\/think>/giu, "");
  if (out.includes("</think>")) {
    out = out.split("</think>").pop() ?? out;
  }
  out = out.replace(/<\/?think>/giu, "");
  return out.trim();
}

/** Decides whether an incoming bot message should be auto-humanized in the background. */
export function shouldAutoHumanize(
  text: string,
  cfg: Pick<LocalLlmConfig, "mode" | "autoHumanize">,
  opts?: { sourceInstanceId?: string },
): boolean {
  if (cfg.mode !== "humanizer" && cfg.mode !== "both") return false;
  if (!cfg.autoHumanize) return false;
  if (opts?.sourceInstanceId === LOCAL_LLM_INSTANCE_ID) return false;
  const trimmed = text.trim();
  if (trimmed.length < 20 || trimmed.length > 3500) return false;
  if (SKIP_FENCE_RE.test(trimmed)) return false;
  let codeBytes = 0;
  for (const m of trimmed.matchAll(/```[\s\S]*?```/gu)) {
    codeBytes += m[0].length;
  }
  if (codeBytes > trimmed.length * 0.6) return false;
  return true;
}

export function isLoopbackOrLanHost(hostname: string): boolean {
  const host = hostname.replace(/^\[|\]$/gu, "").toLowerCase();
  return isLoopback(host) ||
    host === "localhost" ||
    host.endsWith(".local") ||
    (isIP(host) === 4 && /^(10\.|192\.168\.|172\.(1[6-9]|2\d|3[01])\.)/.test(host));
}

/** Validates loopback or private-LAN OpenAI-compatible URLs for local llama-server inference. Public https endpoints require explicit consent. */
export function normalizeLocalEndpoint(raw: string, allowRemoteEndpoint = false): string {
  let url: URL;
  try {
    url = new URL(raw);
  } catch {
    throw new LocalLlmError(400, "Local model endpoint must be a valid http or https URL.");
  }
  if (url.protocol !== "http:" && url.protocol !== "https:") {
    throw new LocalLlmError(400, "Local model endpoint must use http:// or https://.");
  }
  if (url.username || url.password || url.search || url.hash) {
    throw new LocalLlmError(400, "Local model endpoint must not include credentials or query params.");
  }
  const host = url.hostname.replace(/^\[|\]$/gu, "");
  const isLan = isLoopbackOrLanHost(host);
  if (url.protocol === "http:" && !isLan) {
    throw new LocalLlmError(400, "Remote local-model endpoints outside LAN must use https://.");
  }
  if (!isLan && !allowRemoteEndpoint) {
    throw new LocalLlmError(400, "Remote local-model endpoints outside LAN require allowRemoteEndpoint to be enabled.");
  }
  const cleanPath = url.pathname.replace(/\/+$/u, "");
  return `${url.origin}${cleanPath || "/v1"}`;
}

/** True unless requests stay inside the built-in on-device llama-server at the default endpoint. */
export function isExternalLocalLlmService(
  cfg: Pick<LocalLlmConfig, "endpoint">,
  byoOnly: boolean,
): boolean {
  return byoOnly || cfg.endpoint !== DEFAULT_LOCAL_LLM_ENDPOINT;
}

/** Server-side gate: external humanizing requires consent bound to the endpoint, context scope and auto mode. */
export function externalConsentSatisfied(
  cfg: Pick<LocalLlmConfig, "endpoint" | "externalConsent" | "humanizerContextTurns" | "autoHumanize">,
  byoOnly: boolean,
): boolean {
  if (!isExternalLocalLlmService(cfg, byoOnly)) return true;
  const consent = cfg.externalConsent;
  if (!consent) return false;
  if (consent.endpoint !== cfg.endpoint) return false;
  if (consent.contextTurns < cfg.humanizerContextTurns) return false;
  if (cfg.autoHumanize && consent.autoHumanize !== true) return false;
  return true;
}

const TLS_ERROR_CODE_RE =
  /^(?:DEPTH_ZERO_SELF_SIGNED_CERT|SELF_SIGNED_CERT_IN_CHAIN|UNABLE_TO_VERIFY_LEAF_SIGNATURE|UNABLE_TO_GET_ISSUER_CERT(?:_LOCALLY)?|CERT_(?:HAS_EXPIRED|UNTRUSTED|SIGNATURE_FAILURE|REVOKED|NOT_YET_VALID)|ERR_TLS_CERT_ALTNAME_INVALID|ERR_SSL_[A-Z0-9_]+|ERR_TLS_[A-Z0-9_]+)$/;
const TLS_ERROR_TEXT_RE =
  /self[- ]signed certificate|unable to verify (?:the )?(?:first )?certificate|certificate (?:is )?(?:not trusted|expired|has expired|untrusted)|cert_has_expired|depth_zero_self_signed_cert|err_tls_cert_altname_invalid|tls handshake|certificate verify failed/i;

/** Classifies a transport failure without including request headers or body in the diagnosis. */
export function classifyLocalLlmTransportError(error: unknown): "tls_untrusted" | "connect_failed" {
  const seen = new Set<unknown>();
  let cursor: unknown = error;
  for (let depth = 0; depth < 6 && cursor && typeof cursor === "object" && !seen.has(cursor); depth += 1) {
    seen.add(cursor);
    const record = cursor as { code?: unknown; message?: unknown; cause?: unknown };
    const code = typeof record.code === "string" ? record.code : "";
    const message = typeof record.message === "string" ? record.message : "";
    if (TLS_ERROR_CODE_RE.test(code) || TLS_ERROR_TEXT_RE.test(message)) return "tls_untrusted";
    cursor = record.cause;
  }
  return "connect_failed";
}

function describeTransportError(error: unknown): string {
  const seen = new Set<unknown>();
  let cursor: unknown = error;
  let message = "";
  for (let depth = 0; depth < 6 && cursor && typeof cursor === "object" && !seen.has(cursor); depth += 1) {
    seen.add(cursor);
    const record = cursor as { message?: unknown; cause?: unknown };
    if (!message && typeof record.message === "string" && record.message.trim()) {
      message = record.message.trim().slice(0, 240);
    }
    cursor = record.cause;
  }
  return message || "Local model server unavailable";
}

function sanitizeStoredConsent(
  raw: { endpoint: string; contextTurns: number; autoHumanize: boolean; grantedAt?: number } | undefined,
  endpoint: string,
  allowRemoteEndpoint: boolean,
  next: Pick<LocalLlmConfig, "humanizerContextTurns" | "autoHumanize">,
): LocalLlmExternalConsent | undefined {
  if (!raw) return undefined;
  let consentEndpoint: string;
  try {
    consentEndpoint = normalizeLocalEndpoint(raw.endpoint, allowRemoteEndpoint);
  } catch {
    return undefined;
  }
  if (consentEndpoint !== endpoint) return undefined;
  if (raw.contextTurns < next.humanizerContextTurns) return undefined;
  if (next.autoHumanize && raw.autoHumanize !== true) return undefined;
  const grantedAt = Number.isFinite(raw.grantedAt) && (raw.grantedAt ?? 0) > 0 ? raw.grantedAt! : Date.now();
  return {
    endpoint: consentEndpoint,
    contextTurns: raw.contextTurns,
    autoHumanize: raw.autoHumanize,
    grantedAt,
  };
}

function defaultConfig(): LocalLlmConfig {
  return {
    mode: "both",
    endpoint: DEFAULT_LOCAL_LLM_ENDPOINT,
    allowRemoteEndpoint: false,
    model: DEFAULT_LOCAL_LLM_MODEL,
    displayName: DEFAULT_LOCAL_LLM_DISPLAY_NAME,
    autoHumanize: true,
    preserveCodeAndLinks: true,
    streamHumanize: true,
    ctxSize: 8192,
    contextTurns: 12,
    humanizerContextTurns: 6,
    delegateTasks: false,
    workerInstanceId: "",
    workerModel: "",
    temperature: 0.6,
    topP: 0.9,
    maxTokens: 700,
    chatSystemPrompt: DEFAULT_CHAT_SYSTEM_PROMPT,
    humanizerPrompt: DEFAULT_HUMANIZER_PROMPT,
    updatedAt: 0,
  };
}

/** Synchronizes the built-in `openai-compat-moze-local` instance with the active Dual-Mode setting. */
export async function syncLocalLlmInstance(deps: {
  appConfig: AppConfig;
  localConfig: LocalLlmConfig;
  persistProviderInstance: (instanceId: string, instances: InstanceConfigMap) => Promise<void>;
  refreshModels?: () => void;
}): Promise<void> {
  const { appConfig, localConfig, persistProviderInstance, refreshModels } = deps;
  const instances = persistableInstanceConfigs(appConfig);
  const existing = Object.hasOwn(instances, LOCAL_LLM_INSTANCE_ID)
    ? instances[LOCAL_LLM_INSTANCE_ID]
    : undefined;
  const byoOnly = process.env.MOZE_RUNTIME_PROFILE === "community-byo";
  const byoApproved = byoOnly && localConfig.externalConfigured === true;
  const chatEnabled = (!byoOnly || byoApproved) && (localConfig.mode === "chat" || localConfig.mode === "both");

  if (!chatEnabled) {
    if (!existing) return;
    const hasByoApproval = (existing.config as Record<string, unknown> | undefined)?.localLlmByoApproved === true;
    if (existing.hidden === true && (!byoOnly || !hasByoApproval)) return;
    instances[LOCAL_LLM_INSTANCE_ID] = { ...existing, hidden: true,
      ...(byoOnly ? { config: { ...(existing.config as Record<string, unknown> | undefined), localLlmByoApproved: false } } : {}) };
    await persistProviderInstance(LOCAL_LLM_INSTANCE_ID, instances);
    return;
  }

  const nextConfig = {
    key: "moze-local-gguf",
    url: localConfig.endpoint,
    model: localConfig.model,
    tools: false,
    localLlm: true,
    ...(byoApproved ? { localLlmByoApproved: true, managedModels: [localConfig.model] } : {}),
    ctxSize: localConfig.ctxSize,
    temperature: localConfig.temperature,
    topP: localConfig.topP,
    maxTokens: localConfig.maxTokens,
  };
  const existingCfg = existing?.config as Record<string, unknown> | undefined;
  const same =
    existing &&
    existing.driver === "openai-compat" &&
    existing.displayName === localConfig.displayName &&
    existing.hidden === false &&
    existingCfg?.url === nextConfig.url &&
    existingCfg?.model === nextConfig.model &&
    existingCfg?.tools === false &&
    existingCfg?.localLlm === true &&
    (existingCfg?.localLlmByoApproved === true) === byoApproved &&
    existingCfg?.ctxSize === nextConfig.ctxSize &&
    existingCfg?.temperature === nextConfig.temperature &&
    existingCfg?.topP === nextConfig.topP &&
    existingCfg?.maxTokens === nextConfig.maxTokens;
  if (same) return;

  instances[LOCAL_LLM_INSTANCE_ID] = {
    driver: "openai-compat",
    displayName: localConfig.displayName,
    access: "api",
    config: nextConfig,
    hidden: false,
  };
  await persistProviderInstance(LOCAL_LLM_INSTANCE_ID, instances);
  refreshModels?.();
}

function stripUndefined<T extends Record<string, unknown>>(obj: T): Partial<T> {
  const out: Partial<T> = {};
  for (const [k, v] of Object.entries(obj)) {
    if (v !== undefined) (out as Record<string, unknown>)[k] = v;
  }
  return out;
}

const humanizeDelta = z.object({
  role: z.string().optional(),
  content: z.string().nullish(),
  reasoning_content: z.string().nullish(),
});
const humanizeChunk = z.object({
  error: z.null().optional(),
  model: z.string().optional(),
  choices: z.array(z.object({
    index: z.literal(0).optional(),
    finish_reason: z.literal("stop").nullish(),
    delta: humanizeDelta.optional(),
    message: z.object({ content: z.string() }).optional(),
  })).max(1).optional(),
  timings: z.object({ predicted_per_second: z.number().optional() }).nullish(),
  usage: z.object({ completion_tokens: z.number().optional() }).nullish(),
});

export function createMozeLocalLlm(dataDir: string, options: {byoOnly?: boolean} = {}) {
  const byoOnly = options.byoOnly ?? (process.env.MOZE_RUNTIME_PROFILE === "community-byo");
  const initialConfig = () => byoOnly ? {...defaultConfig(), mode: "off" as const} : defaultConfig();
  const missingEndpoint = () => new LocalLlmError(409, "Configure your own OpenAI-compatible endpoint and model before using a local model.");
  const file = join(dataDir, "moze-local-llm.json");
  const pending = new Map<string, () => void>();
  const messageKey = (threadId: string, messageId: string) => JSON.stringify([threadId, messageId]);
  function cancelHumanize(threadId: string, messageId: string) {
    pending.get(messageKey(threadId, messageId))?.();
  }
  let cached: LocalLlmConfig | null = null;
  let corruptFilePendingBackup = false;

  function readConfig(): LocalLlmConfig {
    if (cached) return { ...cached };
    const fallback = initialConfig();
    if (!existsSync(file)) {
      cached = fallback;
      return { ...fallback };
    }
    try {
      const parsedUnknown: unknown = JSON.parse(readFileSync(file, "utf8"));
      if (!parsedUnknown || typeof parsedUnknown !== "object" || Array.isArray(parsedUnknown)) {
        corruptFilePendingBackup = true;
        cached = fallback;
        return { ...fallback };
      }
      const parsed = parsedUnknown as Record<string, unknown>;
      const patch = localLlmConfigPatchSchema.safeParse({
        mode: parsed.mode,
        endpoint: parsed.endpoint,
        externalConfigured: parsed.externalConfigured,
        allowRemoteEndpoint: parsed.allowRemoteEndpoint,
        model: parsed.model,
        displayName: parsed.displayName,
        autoHumanize: parsed.autoHumanize,
        preserveCodeAndLinks: parsed.preserveCodeAndLinks,
        streamHumanize: parsed.streamHumanize,
        ctxSize: parsed.ctxSize,
        contextTurns: parsed.contextTurns,
        humanizerContextTurns: parsed.humanizerContextTurns,
        delegateTasks: parsed.delegateTasks,
        workerInstanceId: parsed.workerInstanceId,
        workerModel: parsed.workerModel,
        workerConsent: parsed.workerConsent,
        externalConsent: parsed.externalConsent,
        temperature: parsed.temperature,
        topP: parsed.topP,
        maxTokens: parsed.maxTokens,
        chatSystemPrompt: parsed.chatSystemPrompt,
        humanizerPrompt: parsed.humanizerPrompt,
      });
      if (!patch.success) {
        corruptFilePendingBackup = true;
        const merged: LocalLlmConfig = {
          ...fallback,
          updatedAt: typeof parsed.updatedAt === "number" ? parsed.updatedAt : 0,
        };
        cached = merged;
        return { ...merged };
      }
      const allowRemoteEndpoint = patch.data.allowRemoteEndpoint ?? fallback.allowRemoteEndpoint;
      let endpoint = fallback.endpoint;
      let endpointRejected = false;
      if (patch.data.endpoint) {
        try {
          endpoint = normalizeLocalEndpoint(patch.data.endpoint, allowRemoteEndpoint);
        } catch {
          endpointRejected = true;
        }
      }
      if (endpointRejected) corruptFilePendingBackup = true;
      const canUseExternal = !endpointRejected && patch.data.externalConfigured === true && Boolean(patch.data.endpoint && patch.data.model);
      const merged: LocalLlmConfig = {
        ...fallback,
        ...stripUndefined(patch.data),
        allowRemoteEndpoint,
        endpoint,
        updatedAt: typeof parsed.updatedAt === "number" ? parsed.updatedAt : 0,
      };
      delete merged.externalConsent;
      if (byoOnly && !canUseExternal) {
        merged.mode = "off";
        merged.externalConfigured = false;
      }
      if (isExternalLocalLlmService(merged, byoOnly)) {
        const consent = sanitizeStoredConsent(patch.data.externalConsent, endpoint, allowRemoteEndpoint, merged);
        if (consent) merged.externalConsent = consent;
      }
      cached = merged;
      return { ...merged };
    } catch {
      corruptFilePendingBackup = true;
      cached = fallback;
      return { ...fallback };
    }
  }

  function saveConfig(rawPatch: unknown): LocalLlmConfig {
    const parsed = localLlmConfigPatchSchema.safeParse(rawPatch);
    if (!parsed.success) {
      throw new LocalLlmError(400, parsed.error.issues[0]?.message ?? "Invalid local LLM config.");
    }
    const current = readConfig();
    if (byoOnly && (parsed.data.externalConfigured === true || parsed.data.endpoint || parsed.data.model) &&
        (parsed.data.externalConfigured !== true || !parsed.data.endpoint || !parsed.data.model)) {
      throw missingEndpoint();
    }
    if (byoOnly && !current.externalConfigured && parsed.data.externalConfigured !== true &&
        parsed.data.mode !== undefined && parsed.data.mode !== "off") {
      throw missingEndpoint();
    }
    const allowRemoteEndpoint = parsed.data.allowRemoteEndpoint ?? current.allowRemoteEndpoint;
    const endpoint = normalizeLocalEndpoint(parsed.data.endpoint ?? current.endpoint, allowRemoteEndpoint);
    const { externalConsent: requestedConsent, ...patchFields } = parsed.data;
    const next: LocalLlmConfig = {
      ...current,
      ...stripUndefined(patchFields),
      allowRemoteEndpoint,
      endpoint,
      updatedAt: Date.now(),
    };
    delete next.externalConsent;
    if (byoOnly && !next.externalConfigured) next.mode = "off";
    const chatEnabled = next.mode === "both" || next.mode === "chat";
    const explicitInstance = (next.workerInstanceId ?? "").trim();
    const explicitModel = (next.workerModel ?? "").trim();
    const consent = next.workerConsent;
    const consentConsistent = Boolean(consent) &&
      next.delegateTasks === true &&
      chatEnabled &&
      (!explicitInstance || consent!.instanceId === explicitInstance) &&
      (!explicitModel || consent!.model === explicitModel);
    if (!consentConsistent) delete next.workerConsent;
    if (isExternalLocalLlmService(next, byoOnly)) {
      if (requestedConsent) {
        let consentEndpoint: string;
        try {
          consentEndpoint = normalizeLocalEndpoint(requestedConsent.endpoint, allowRemoteEndpoint);
        } catch {
          throw new LocalLlmError(400, "External confirmation must use a valid service address.");
        }
        if (consentEndpoint !== endpoint ||
            requestedConsent.contextTurns < next.humanizerContextTurns ||
            (next.autoHumanize && requestedConsent.autoHumanize !== true)) {
          throw new LocalLlmError(
            400,
            "External confirmation does not match the service address and data scope being saved.",
          );
        }
        next.externalConsent = {
          endpoint,
          contextTurns: requestedConsent.contextTurns,
          autoHumanize: requestedConsent.autoHumanize,
          grantedAt: Date.now(),
        };
      } else {
        const carried = sanitizeStoredConsent(current.externalConsent, endpoint, allowRemoteEndpoint, next);
        if (carried) next.externalConsent = carried;
      }
    }
    return persistConfig(next);
  }

  function persistConfig(next: LocalLlmConfig): LocalLlmConfig {
    mkdirSync(dirname(file), { recursive: true, mode: 0o700 });
    if (corruptFilePendingBackup && existsSync(file)) {
      const stamp = Date.now();
      let backup = `${file}.corrupt-${stamp}`;
      let suffix = 1;
      while (existsSync(backup)) backup = `${file}.corrupt-${stamp}-${suffix++}`;
      copyFileSync(file, backup);
    }
    writeFileAtomic(file, `${JSON.stringify(next, null, 2)}\n`, { mode: 0o600, durable: true });
    corruptFilePendingBackup = false;
    cached = next;
    return { ...next };
  }

  /** Restores a complete previously-read config snapshot (used to roll back a failed instance sync). */
  function restoreConfig(snapshot: LocalLlmConfig): LocalLlmConfig {
    const { updatedAt, ...patch } = snapshot;
    const parsed = localLlmConfigPatchSchema.safeParse(patch);
    if (!parsed.success) {
      throw new LocalLlmError(400, parsed.error.issues[0]?.message ?? "Invalid local LLM config.");
    }
    const fallback = initialConfig();
    const allowRemoteEndpoint = parsed.data.allowRemoteEndpoint ?? fallback.allowRemoteEndpoint;
    const endpoint = normalizeLocalEndpoint(parsed.data.endpoint ?? fallback.endpoint, allowRemoteEndpoint);
    const next: LocalLlmConfig = {
      ...fallback,
      ...stripUndefined(parsed.data),
      allowRemoteEndpoint,
      endpoint,
      updatedAt: typeof updatedAt === "number" ? updatedAt : Date.now(),
    };
    delete next.externalConsent;
    if (!next.workerConsent) delete next.workerConsent;
    if (isExternalLocalLlmService(next, byoOnly)) {
      const consent = sanitizeStoredConsent(parsed.data.externalConsent, endpoint, allowRemoteEndpoint, next);
      if (consent) next.externalConsent = consent;
    }
    return persistConfig(next);
  }

  // Self-check only reads service status and the model catalog. It never sends chat content.
  async function health(overrideEndpoint?: string): Promise<LocalLlmHealth> {
    const cfg = readConfig();
    if (byoOnly && !cfg.externalConfigured) {
      return {
        reachable: false,
        status: "needs_configuration",
        models: [],
        reason: "unconfigured",
        error: missingEndpoint().message,
      };
    }
    const endpoint = !byoOnly && overrideEndpoint
      ? normalizeLocalEndpoint(overrideEndpoint, cfg.allowRemoteEndpoint)
      : cfg.endpoint;
    const baseOrigin = endpoint.replace(/\/v1$/u, "");
    let status = "unknown";
    try {
      const healthRes = await fetch(`${baseOrigin}/health`, {
        signal: AbortSignal.timeout(2_000),
        redirect: "error",
      });
      if (healthRes.ok) {
        const json = (await healthRes.json().catch(() => ({}))) as { status?: string };
        status = typeof json.status === "string" ? json.status : "ok";
      } else {
        status = `http_${healthRes.status}`;
      }
    } catch {
      // Fallback to /models check directly when a server does not expose /health.
    }
    let modelsRes: Response;
    try {
      modelsRes = await fetch(`${endpoint}/models`, {
        signal: AbortSignal.timeout(2_500),
        redirect: "error",
      });
    } catch (error) {
      const reason = classifyLocalLlmTransportError(error);
      return {
        reachable: false,
        status: "offline",
        models: [],
        reason,
        error: reason === "tls_untrusted"
          ? "The service certificate is not trusted."
          : `Local model server unavailable: ${describeTransportError(error)}`,
      };
    }
    if (!modelsRes.ok) {
      if (modelsRes.status === 401 || modelsRes.status === 403) {
        return {
          reachable: false,
          status: `http_${modelsRes.status}`,
          models: [],
          reason: "auth_failed",
          error: `The service rejected authorization (HTTP ${modelsRes.status}).`,
        };
      }
      return {
        reachable: false,
        status: status === "unknown" ? `http_${modelsRes.status}` : status,
        models: [],
        reason: "connect_failed",
        error: `Local server returned HTTP ${modelsRes.status}`,
      };
    }
    let body: { data?: Array<{ id?: unknown }> };
    try {
      body = (await modelsRes.json().catch(() => ({}))) as { data?: Array<{ id?: unknown }> };
    } catch {
      return {
        reachable: false,
        status: status === "unknown" ? "invalid_catalog" : status,
        models: [],
        reason: "connect_failed",
        error: "The service returned an unreadable model catalog.",
      };
    }
    const rawModels = Array.isArray(body.data) ? body.data : [];
    const models = rawModels
      .map((row) => (typeof row?.id === "string" ? row.id : ""))
      .filter(Boolean);
    const expectedModels = new Set(byoOnly ? [cfg.model] : [cfg.model, DEFAULT_LOCAL_LLM_MODEL]);
    if ((byoOnly || rawModels.length > 0) && !models.some((id) => expectedModels.has(id))) {
      return {
        reachable: false,
        status: status === "unknown" ? "ok" : status,
        models,
        reason: "model_missing",
        error: byoOnly ? `The configured service is not serving model "${cfg.model}".` :
          `Endpoint is not serving model "${cfg.model}" (or alias "${DEFAULT_LOCAL_LLM_MODEL}"); found: ${models.length > 0 ? models.join(", ") : "no named models"}`,
      };
    }
    return {
      reachable: true,
      status: status === "unknown" ? "ok" : status,
      models,
      reason: "ok",
    };
  }

  async function humanizeText(input: {
    text: string;
    context?: string;
    systemPrompt?: string;
    timeoutMs?: number;
    stream?: boolean;
    signal?: AbortSignal;
    onProgress?: (partialVisibleText: string) => void;
  }): Promise<{ text: string; originalText: string; model: string; elapsedMs: number; tokensPerSecond?: number }> {
    const cfg = readConfig();
    if (byoOnly && !cfg.externalConfigured) throw missingEndpoint();
    if (!externalConsentSatisfied(cfg, byoOnly)) {
      throw new LocalLlmError(
        409,
        "This service is external to the on-device engine. Confirm what will be sent in Local Model settings before humanizing.",
      );
    }
    const originalText = input.text.trim();
    if (!originalText) {
      throw new LocalLlmError(400, "Text to humanize cannot be empty.");
    }
    const startedAt = Date.now();
    const protectedText = cfg.preserveCodeAndLinks
      ? protectNonProse(originalText)
      : { masked: originalText, tokens: [] };

    const prompt = input.systemPrompt?.trim() || cfg.humanizerPrompt;
    const contextHint = input.context?.trim()
      ? `最近对话上下文（仅作语气参考，不要直接回答里面未说完的问题）：\n${input.context.trim().slice(-1400)}\n\n`
      : "";
    const userMessage = `${contextHint}原文如下：\n${protectedText.masked}`;
    const useStream = input.stream ?? cfg.streamHumanize;

    let response: Response;
    const timeout = AbortSignal.timeout(input.timeoutMs ?? 45_000);
    const signal = input.signal ? AbortSignal.any([input.signal, timeout]) : timeout;
    try {
      response = await fetch(`${cfg.endpoint}/chat/completions`, {
        method: "POST",
        headers: {
          "content-type": "application/json",
          authorization: "Bearer moze-local-gguf",
        },
        body: JSON.stringify({
          model: cfg.model,
          messages: [
            { role: "system", content: prompt },
            { role: "user", content: userMessage },
          ],
          temperature: cfg.temperature,
          top_p: cfg.topP,
          max_tokens: cfg.maxTokens,
          stream: useStream,
          ...(useStream ? { stream_options: { include_usage: true } } : {}),
          ...(!byoOnly ? { cache_prompt: true, chat_template_kwargs: { enable_thinking: false } } : {}),
        }),
        signal,
        redirect: "error",
      });
    } catch (error) {
      throw new LocalLlmError(
        503,
        `本地模型服务未启动或无响应：${error instanceof Error ? error.message : String(error)}`,
      );
    }

    const contentType = response.headers.get("content-type")?.toLowerCase() ?? "";
    if (!response.ok) {
      const errBody = (await response.json().catch(() => null)) as { error?: { message?: string } } | null;
      throw new LocalLlmError(
        response.status >= 400 ? response.status : 502,
        errBody?.error?.message || `Local LLM returned HTTP ${response.status}`,
      );
    }

    const incomplete = () => new LocalLlmError(502, "改写未完成，已保留原文，请重试。");
    let rawContent = "";
    let resolvedModel = cfg.model;
    let completionTokens = 0;
    let predictedPerSec: number | undefined;

    if (useStream && contentType.includes("text/event-stream") && response.body) {
      const reader = response.body.getReader();
      const decoder = new TextDecoder("utf-8", { fatal: true });
      let buffer = "";
      let lastNotified = "";
      let stopped = false;
      let doneMarker = false;

      const processLine = (line: string) => {
        const trimmed = line.trim();
        if (!trimmed || trimmed.startsWith(":") || /^(?:id|retry):|^event:\s*message$/u.test(trimmed)) return;
        if (doneMarker || !trimmed.startsWith("data:")) throw incomplete();
        const dataStr = trimmed.slice(5).trim();
        if (dataStr === "[DONE]") {
          doneMarker = true;
          return;
        }
        const chunk = humanizeChunk.parse(JSON.parse(dataStr));
        const choice = chunk.choices?.[0];
        if (!choice) {
          if (!chunk.usage && !chunk.timings) throw incomplete();
        } else {
          if (stopped || (choice.delta && choice.message)) throw incomplete();
          const delta = choice.delta;
          if (!choice.finish_reason && !choice.message && delta?.content == null && !delta?.role
            && delta?.reasoning_content == null) throw incomplete();
          stopped = choice.finish_reason === "stop";
        }
        if (chunk.model) resolvedModel = chunk.model;
        const speed = chunk.timings?.predicted_per_second;
        if (speed && speed > 0) predictedPerSec = speed;
        const tokens = chunk.usage?.completion_tokens;
        if (tokens && tokens > 0) completionTokens = tokens;
        const deltaText = choice?.delta?.content ?? choice?.message?.content;
        if (typeof deltaText === "string" && deltaText.length > 0) {
          rawContent += deltaText;
          if (input.onProgress) {
            const visible = cfg.preserveCodeAndLinks
              ? restoreNonProseStreaming(rawContent, protectedText.tokens)
              : restoreNonProseStreaming(rawContent, []);
            if (visible && visible !== lastNotified) {
              lastNotified = visible;
              input.onProgress(visible);
            }
          }
        }
      };

      try {
        while (true) {
          const { done, value } = await reader.read();
          if (done) break;
          buffer += decoder.decode(value, { stream: true });
          let nlIdx = buffer.indexOf("\n");
          while (nlIdx !== -1) {
            const line = buffer.slice(0, nlIdx);
            buffer = buffer.slice(nlIdx + 1);
            processLine(line);
            nlIdx = buffer.indexOf("\n");
          }
        }
        buffer += decoder.decode();
        if (buffer.trim()) {
          for (const rem of buffer.split("\n")) processLine(rem);
        }
        if (!stopped && !doneMarker) throw incomplete();
      } catch {
        void reader.cancel().catch(() => {});
        throw incomplete();
      } finally {
        reader.releaseLock();
      }
    } else {
      const payload = (await response.json().catch(() => null)) as {
        choices?: Array<{ message?: { content?: string }; text?: string; finish_reason?: string }>;
        error?: { message?: string };
        model?: string;
        usage?: { completion_tokens?: number };
        timings?: { predicted_per_second?: number };
      } | null;
      const reason = payload?.choices?.[0]?.finish_reason;
      if (payload?.error || !Array.isArray(payload?.choices) || payload.choices.length !== 1
        || (reason != null && reason !== "stop")) throw incomplete();
      if (payload?.model) resolvedModel = payload.model;
      if (typeof payload?.usage?.completion_tokens === "number") {
        completionTokens = payload.usage.completion_tokens;
      }
      if (typeof payload?.timings?.predicted_per_second === "number") {
        predictedPerSec = payload.timings.predicted_per_second;
      }
      rawContent =
        payload?.choices?.[0]?.message?.content ??
        payload?.choices?.[0]?.text ??
        "";
      if (typeof rawContent !== "string") throw incomplete();
      if (input.onProgress && rawContent) {
        const cleanedNow = stripThinkTags(rawContent);
        if (cleanedNow) {
          input.onProgress(
            cfg.preserveCodeAndLinks
              ? restoreNonProse(cleanedNow, protectedText.tokens)
              : cleanedNow,
          );
        }
      }
    }

    const lower = rawContent.toLowerCase();
    if (signal.aborted || lower.lastIndexOf("<think>") > lower.lastIndexOf("</think>")) throw incomplete();
    const cleaned = stripThinkTags(rawContent);
    if (!cleaned) {
      throw new LocalLlmError(502, "Local model returned empty text.");
    }
    const finalText = cfg.preserveCodeAndLinks
      ? restoreNonProse(cleaned, protectedText.tokens)
      : cleaned;
    const elapsedMs = Date.now() - startedAt;
    const tps = predictedPerSec
      ?? (completionTokens > 0 && elapsedMs > 0
        ? Math.round((completionTokens / (elapsedMs / 1000)) * 10) / 10
        : undefined);

    return {
      text: finalText,
      originalText,
      model: resolvedModel,
      elapsedMs,
      ...(tps !== undefined ? { tokensPerSecond: Math.round(tps * 10) / 10 } : {}),
    };
  }

  async function streamHumanizeMessage(deps: {
    store: {
      activePath: (threadId: string) => Message[];
      messagesFor: (threadId: string) => Message[];
      previewMessage?: (threadId: string, message: Message) => void;
      patchMessage: (threadId: string, messageId: string, patch: Partial<Message>) => Message | null;
    };
    threadId: string;
    messageId: string;
    mode: "auto" | "manual";
    timeoutMs?: number;
    signal?: AbortSignal;
  }): Promise<{ message: Message | null; elapsedMs: number; tokensPerSecond?: number }> {
    const cfg = readConfig();
    const row = deps.store.messagesFor(deps.threadId).find((m) => m.id === deps.messageId);
    if (!row) throw new LocalLlmError(404, "Message not found.");
    const original = row.humanized?.originalText ?? row.text ?? "";
    const sourceText = original.trim();
    if (!sourceText) throw new LocalLlmError(400, "Message has no text to humanize.");

    const pathMessages = deps.store.activePath(deps.threadId);
    const context = buildHumanizerContext(pathMessages, deps.messageId, cfg.humanizerContextTurns);
    const startedAt = Date.now();
    let lastEmitAt = 0;
    const key = messageKey(deps.threadId, deps.messageId);
    const current = () => deps.store.messagesFor(deps.threadId).find(m => m.id === deps.messageId);
    const controller = new AbortController();
    const obsolete = () => new LocalLlmError(409, "消息已更新，本次改写已取消。");
    const owns = () => pending.get(key) === cancel;
    const unchanged = () => {
      const latest = current();
      return latest === row && (latest.humanized?.originalText ?? latest.text) === original ? latest : null;
    };
    function cancel() {
      if (!owns()) return;
      pending.delete(key);
      controller.abort();
      const latest = current();
      if (latest) deps.store.previewMessage?.(deps.threadId, latest);
    }
    if (deps.signal?.aborted) throw obsolete();
    cancelHumanize(deps.threadId, deps.messageId);
    pending.set(key, cancel);
    deps.signal?.addEventListener("abort", cancel, { once: true });
    try {
      const result = await humanizeText({
        text: sourceText,
        context,
        timeoutMs: deps.timeoutMs ?? 45_000,
        stream: cfg.streamHumanize,
        signal: controller.signal,
        onProgress: (partialVisible) => {
          if (partialVisible.length < 4) return;
          const now = Date.now();
          if (now - lastEmitAt < 140) return;
          lastEmitAt = now;
          if (!owns()) return;
          const latest = unchanged();
          if (!latest) return;
          deps.store.previewMessage?.(deps.threadId, {
            ...latest,
            text: partialVisible,
            humanized: {
              originalText: original,
              model: cfg.model,
              at: startedAt,
              mode: deps.mode,
              streaming: true,
            },
          });
        },
      });
      if (!owns() || !unchanged()) throw obsolete();
      const updated = deps.store.patchMessage(deps.threadId, deps.messageId, {
        text: result.text,
        humanized: {
          originalText: original,
          model: result.model,
          at: Date.now(),
          mode: deps.mode,
          streaming: false,
        },
      });
      if (!updated) throw obsolete();
      if (owns()) pending.delete(key);
      return {
        message: updated,
        elapsedMs: result.elapsedMs,
        ...(result.tokensPerSecond !== undefined ? { tokensPerSecond: result.tokensPerSecond } : {}),
      };
    } catch (error) {
      if (!owns()) throw obsolete();
      cancel();
      throw error;
    } finally {
      deps.signal?.removeEventListener("abort", cancel);
    }
  }

  async function autoHumanizeMessage(deps: {
    store: {
      activePath: (threadId: string) => Message[];
      messagesFor: (threadId: string) => Message[];
      previewMessage?: (threadId: string, message: Message) => void;
      patchMessage: (threadId: string, messageId: string, patch: Partial<Message>) => Message | null;
    };
    threadId: string;
    messageId: string;
    text: string;
    sourceInstanceId?: string;
  }): Promise<boolean> {
    const cfg = readConfig();
    if (!shouldAutoHumanize(deps.text, cfg, { sourceInstanceId: deps.sourceInstanceId })) {
      return false;
    }
    const row = deps.store.messagesFor(deps.threadId).find((m) => m.id === deps.messageId);
    if (!row || row.humanized || row.widget || row.app || row.card) return false;
    try {
      await streamHumanizeMessage({
        store: deps.store,
        threadId: deps.threadId,
        messageId: deps.messageId,
        mode: "auto",
        timeoutMs: 35_000,
      });
      return true;
    } catch {
      // Never block or corrupt a completed bot turn when local llama-server is offline or times out.
      return false;
    }
  }

  function externalStatus(): LocalLlmExternalStatus {
    const cfg = readConfig();
    const externalService = isExternalLocalLlmService(cfg, byoOnly);
    const externalConsentValid = externalConsentSatisfied(cfg, byoOnly);
    return {
      externalService,
      externalConsentValid,
      externalConsentRequired: externalService && !externalConsentValid,
    };
  }

  return {
    getConfig: readConfig,
    saveConfig,
    restoreConfig,
    health,
    humanizeText,
    streamHumanizeMessage,
    cancelHumanize,
    autoHumanizeMessage,
    externalStatus,
  };
}

export type MozeLocalLlm = ReturnType<typeof createMozeLocalLlm>;
