(() => {
  const html = document.documentElement;
  const header = document.getElementById('site-header');
  const langBtn = document.getElementById('lang');
  const themeBtn = document.getElementById('theme');
  const navToggle = document.getElementById('nav-toggle');
  const mobileNav = document.getElementById('mobile-nav');
  const backTopBtn = document.getElementById('back-top');
  const copyBtn = document.getElementById('copy');
  const statusEl = document.getElementById('copy-status');
  const themeColorMeta = document.querySelector('meta[name="theme-color"]');
  const colorSchemeMeta = document.querySelector('meta[name="color-scheme"]');
  const sysDarkQuery = window.matchMedia ? window.matchMedia('(prefers-color-scheme: dark)') : { matches: true, addEventListener() {} };

  const read = (k) => { try { return localStorage.getItem('moze-' + k); } catch { return null; } };
  const write = (k, v) => { try { localStorage.setItem('moze-' + k, v); } catch {} };
  const removeKey = (k) => { try { localStorage.removeItem('moze-' + k); } catch {} };

  const getSystemTheme = () => (sysDarkQuery.matches ? 'dark' : 'light');
  const getStoredTheme = () => {
    const t = read('theme');
    return (t === 'light' || t === 'dark') ? t : null;
  };

  const urlLang = (() => {
    try {
      const q = new URLSearchParams(location.search).get('lang');
      return (q === 'en' || q === 'zh') ? q : null;
    } catch { return null; }
  })();
  let lang = urlLang || read('lang') || (navigator.language.toLowerCase().startsWith('zh') ? 'zh' : 'en');
  if (urlLang) write('lang', urlLang);
  let themeOverride = getStoredTheme();

  const kindLabel = (c) => (typeof c.kind === 'string' ? c.kind : c.kind[lang]);
  const cardSrc = (c) => (lang === 'en' ? c.src.replace('assets/screenshots/', 'assets/screenshots/en/') : c.src);
  const shotSrc = (s) => (lang === 'en' && s.srcEn ? s.srcEn : s.src);

  const shots = [
    {
      src: 'assets/screenshots/iui-tour-radar.webp',
      srcEn: 'assets/screenshots/en/iui-tour-radar.webp',
      alt: 'Moze Intelligence UI radar chart comparing two products across five dimensions',
      tag: { zh: 'Intelligence UI · 多维比选', en: 'Intelligence UI · Compare' },
      kicker: { zh: 'SCENE 01 · INTELLIGENCE UI RADAR', en: 'SCENE 01 · INTELLIGENCE UI RADAR' },
      title: { zh: '五维参数不用逐行比，雷达图直接看轮廓', en: 'Five dimensions on one radar, not a wall of specs' },
      desc: {
        zh: 'Intelligence UI 把参数对比渲染成原生雷达图。截图取自应用内置「智能卡片示例预览」，将降噪、音质、舒适、续航、通话五项指标叠在同一张图里，两款候选产品的强弱项一眼分清。',
        en: 'Intelligence UI renders comparisons as native radar charts. Shown here is the built-in example preview overlaying noise cancelling, sound, comfort, battery and call quality for two candidates.'
      },
      points: {
        zh: ['内置 19 个分组、158 个示例可直接预览试用', '图例区分轻量款 A 与旗舰款 B 两条数据轮廓', '预览界面明确标注「不会保存状态或发送消息」'],
        en: ['158 built-in examples across 19 groups to try directly', 'Legend separates series A and series B', 'Preview explicitly states it saves no state and sends no messages']
      }
    },
    {
      src: 'assets/screenshots/iui-tour-recipe.webp',
      srcEn: 'assets/screenshots/en/iui-tour-recipe.webp',
      alt: 'Moze Intelligence UI adjustable recipe card with servings slider and checklist',
      tag: { zh: 'Intelligence UI · 交互换算', en: 'Intelligence UI · Live scaling' },
      kicker: { zh: 'SCENE 02 · INTELLIGENCE UI RECIPE', en: 'SCENE 02 · INTELLIGENCE UI RECIPE' },
      title: { zh: '改个数字，整张卡的结果跟着重算', en: 'Change one number, recalculate the whole card' },
      desc: {
        zh: '人数滑块一变，食材克数按比例联动更新，采购清单直接在卡片里勾选。这类可交互控件是 Intelligence UI 的核心：回答不是读完就结束的文本，而是当场能用的工具。',
        en: 'Move the servings slider and ingredient amounts scale proportionally while the checklist stays tappable. Interactive controls turn an answer into a tool you can use on the spot.'
      },
      points: {
        zh: ['滑块与公式结果实时联动，不必反复追问', '食材克数与清单勾选状态同卡呈现', '画面来自内置示例预览的合成配方数据'],
        en: ['Slider and formula readouts stay in sync', 'Ingredient weights and checklist in one card', 'Rendered from synthetic data in the built-in preview']
      }
    },
    {
      src: 'assets/screenshots/iui-tour-office.webp',
      srcEn: 'assets/screenshots/en/iui-tour-office.webp',
      alt: 'Moze Intelligence UI document paragraph review with accept and keep-original controls',
      tag: { zh: 'Intelligence UI · 段落改稿', en: 'Intelligence UI · Review' },
      kicker: { zh: 'SCENE 03 · INTELLIGENCE UI REVIEW', en: 'SCENE 03 · INTELLIGENCE UI REVIEW' },
      title: { zh: '改稿逐段看差异，采纳哪段你说了算', en: 'Review edits paragraph by paragraph, accept on your terms' },
      desc: {
        zh: '文档修改以删除线与新增下划线对照显示，每段支持切换原文、改动、修改稿，并单独选择「采纳」或「保留原文」。全部截图均在隔离模拟器内置预览中拍摄。',
        en: 'Edits appear with strikethrough and highlighted insertions. Switch between Original, Diff and Revised per paragraph and choose Accept or Keep original for each.'
      },
      points: {
        zh: ['段落级「原文 / 改动 / 修改稿」三种视图切换', '顶部计数器实时显示已采纳段落数', '本地预览环境运行，不触碰真实文档'],
        en: ['Original, Diff and Revised views per paragraph', 'Live counter of accepted paragraphs at the top', 'Captured in local preview without touching real documents']
      }
    },
    {
      src: 'assets/screenshots/chat-code.webp',
      alt: 'Moze assistant chat with structured reply and code block on Android',
      tag: { zh: '对话 · 方案与代码', en: 'Chat · Code' },
      kicker: { zh: 'SCENE 04 · CONVERSATION', en: 'SCENE 04 · CONVERSATION' },
      title: { zh: '问方案、改东西、写代码，都在一段对话里', en: 'Plans, edits and code in one thread' },
      desc: {
        zh: '日常问题与具体任务都可以直接用自然语言交代给助手。截图展示技术问答场景：步骤列表清晰，代码块带语言标识与一键复制，长回复阅读流畅。',
        en: 'Hand everyday questions or concrete tasks to your assistant in plain language. Shown here in a technical Q&A with clear step lists and labelled code blocks with one-tap copy.'
      },
      points: {
        zh: ['自然语言交代任务，不必先选工具', '步骤、参数与命令分段清晰呈现', '代码块支持一键复制'],
        en: ['Delegate tasks in plain language', 'Steps, parameters and commands clearly laid out', 'One-tap code copy']
      }
    },
    {
      src: 'assets/screenshots/assistants-home.webp',
      alt: 'Moze home screen with multiple assistants and recent conversations',
      tag: { zh: '多助手 · 随叫随到', en: 'Assistants' },
      kicker: { zh: 'SCENE 05 · MULTI-ASSISTANT HOME', en: 'SCENE 05 · MULTI-ASSISTANT HOME' },
      title: { zh: '不同的事交给不同的助手，上下文不串', en: 'Separate assistants, uncluttered context' },
      desc: {
        zh: '生活安排、学习辅导、资料调研或项目推进，可以交给各自专注的助手。首页的任务与最近会话让你随时回到上次的进度。',
        en: 'Give daily plans, study, research or projects their own focused assistants. Jump back into context from tasks or recent threads on home.'
      },
      points: {
        zh: ['任务、项目与助手入口集中', '按助手或最近会话快速筛选', '会话列表标明助手归属与内容摘要'],
        en: ['Tasks, projects and assistants grouped on home', 'Filter by assistant or recent threads', 'Threads show owning assistant and summary']
      }
    },
    {
      src: 'assets/screenshots/models-local.webp',
      alt: 'Moze Models and AI page with local Ollama provider models',
      tag: { zh: '模型 · 云端与本地', en: 'Models' },
      kicker: { zh: 'SCENE 06 · MODEL CHOICE', en: 'SCENE 06 · MODEL CHOICE' },
      title: { zh: '云端服务或本地模型，按任务自由挑', en: 'Cloud or local models, your pick' },
      desc: {
        zh: '连接云端模型服务、本地 Ollama 等兼容接口或已登录的模型来源，并按助手挑选合适的模型。Intelligence UI 的显示频率也在「模型与 AI」菜单里统一设置。',
        en: 'Connect cloud model providers, local endpoints like Ollama, or signed-in model sources and pick models per assistant. Intelligence UI display frequency lives in this page’s menu.'
      },
      points: {
        zh: ['工作区默认模型一键切换', '按可用、收藏、最近使用或来源筛选', '右上角菜单可设置智能卡片频率与示例预览'],
        en: ['Switch workspace default model anytime', 'Filter by available, favorites, recent or provider', 'Top-right menu for Intelligence UI frequency and examples']
      }
    },
    {
      src: 'assets/screenshots/activity-tasks.webp',
      alt: 'Moze AI task center showing tasks filtered by status',
      tag: { zh: '任务 · 进度可查', en: 'Tasks' },
      kicker: { zh: 'SCENE 07 · TASKS & FOLLOW-UP', en: 'SCENE 07 · TASKS & FOLLOW-UP' },
      title: { zh: '交代出去的事，知道办到哪一步了', en: 'Know where every task stands' },
      desc: {
        zh: '助手的执行记录收在任务中心：哪些在等你拍板、哪些正在跑、哪些已完成一眼看清，并配合定时任务与跟进提醒持续推进。',
        en: 'Assistant runs land in one task center: see what needs your input, what is running and what is done, with scheduled routines and follow-up reminders.'
      },
      points: {
        zh: ['按待确认、运行中、待检查、已完成分类查看', '记录标明负责助手与所用模型', '支持定时任务与跟进提醒'],
        en: ['Tabs for needs-you, running, review and done states', 'Owning assistant and model shown per row', 'Scheduled routines and proactive follow-ups']
      }
    },
    {
      src: 'assets/screenshots/devices-tools.webp',
      alt: 'Moze Devices page with Mac pairing and workspace tools',
      tag: { zh: '协同 · 手机与 Mac', en: 'Devices' },
      kicker: { zh: 'SCENE 08 · PHONE × MAC', en: 'SCENE 08 · PHONE × MAC' },
      title: { zh: '连上你的 Mac，把重活交给电脑干', en: 'Pair your Mac, hand off heavy work' },
      desc: {
        zh: '通过二维码或局域网发现 Mac 并建立 TLS 加密连接后，可在手机端跨设备委托任务、访问电脑文件和查看远程桌面。手机端同时保留终端与工作台入口。',
        en: 'Pair your Mac over QR or local discovery with TLS encryption to delegate tasks, browse files and view its remote desktop from your phone, with local terminal tools on the phone.'
      },
      points: {
        zh: ['跨设备委托：手机发起，Mac 执行', '设备配对与电脑操作权限分开授权', '内置终端与工作台工具入口'],
        en: ['Cross-device delegation from phone to Mac', 'Pairing and computer-control grants are separate', 'Built-in terminal and workspace shortcuts']
      }
    }
  ];

  const GROUPS = [{"key": "assistant", "zh": "助理规划", "en": "Assistant"}, {"key": "charts-basic", "zh": "图表表达", "en": "Charts"}, {"key": "facts", "zh": "事实卡片", "en": "Facts"}, {"key": "study", "zh": "解题讲解", "en": "Study"}, {"key": "travel", "zh": "行程与跟进", "en": "Travel"}, {"key": "writing", "zh": "写作与文件", "en": "Documents"}, {"key": "practice", "zh": "计算与练习", "en": "Practice"}, {"key": "inputs", "zh": "选择与填写", "en": "Inputs"}, {"key": "devices", "zh": "设备与进度", "en": "Devices"}, {"key": "reading-basic", "zh": "阅读与比较", "en": "Reading"}, {"key": "editorial", "zh": "内容与阅读", "en": "Editorial"}, {"key": "pro-charts", "zh": "高级图表", "en": "Pro Charts"}, {"key": "science", "zh": "科学模拟", "en": "Science"}, {"key": "life", "zh": "生活与日程", "en": "Life & Plan"}, {"key": "office", "zh": "办公协作", "en": "Office"}, {"key": "learning", "zh": "知识学习", "en": "Learning"}, {"key": "dev", "zh": "代码与设备", "en": "Dev & Device"}, {"key": "micro", "zh": "实用微工具", "en": "Micro Tools"}, {"key": "composite", "zh": "复合回答", "en": "Composite"}];
  const TABS = [{"key": "charts", "zh": "图表与数据", "en": "Charts"}, {"key": "life", "zh": "生活与行程", "en": "Life & Travel"}, {"key": "office", "zh": "办公与改稿", "en": "Office & Edits"}, {"key": "science", "zh": "科学模拟", "en": "Science"}, {"key": "study", "zh": "学习与解题", "en": "Study"}, {"key": "dev", "zh": "代码与交接", "en": "Code"}, {"key": "tools", "zh": "实用微工具", "en": "Micro Tools"}, {"key": "reading", "zh": "阅读与填写", "en": "Read & Fill"}, {"key": "plan", "zh": "综合与规划", "en": "Planning"}];
  const ALL_IUI_CARDS = [
  {
    "slug": "radar",
    "src": "assets/screenshots/iui-cards/radar.webp",
    "tab": "charts",
    "group": "pro-charts",
    "kind": {
      "zh": "radar · 雷达图",
      "en": "radar · Radar chart"
    },
    "title": {
      "zh": "两款耳机多维评分",
      "en": "Multi-dimensional product radar"
    },
    "desc": {
      "zh": "把降噪、音质、舒适、续航、通话五个维度的两款候选产品画在同一张雷达图里，轮廓差异一眼可见，不用逐行比参数表。",
      "en": "Plot five dimensions of two candidates — noise cancelling, sound, comfort, battery and calls — on one radar chart so trade-offs stand out immediately."
    },
    "controls": {
      "zh": [
        "双系列叠加",
        "五维轮廓",
        "图例对照"
      ],
      "en": [
        "2 series overlay",
        "5-axis profile",
        "Legend"
      ]
    },
    "prompt": {
      "zh": "这两款耳机参数表太长了，帮我按降噪、音质、舒适、续航、通话做个直观对比。",
      "en": "Compare these two headphones across noise cancelling, sound, comfort, battery and calls visually."
    },
    "points": {
      "zh": [
        "多个评价维度同图叠加，强弱项位置一目了然",
        "适合选品、方案比选与竞品对照",
        "轻量款 A 与旗舰款 B 的边界色清晰区分"
      ],
      "en": [
        "Overlay candidates on shared axes",
        "Works for product picks and option reviews",
        "Distinct colors separate series A and B"
      ]
    }
  },
  {
    "slug": "heatmap",
    "src": "assets/screenshots/iui-cards/heatmap.webp",
    "tab": "charts",
    "group": "pro-charts",
    "kind": {
      "zh": "heatmap · 热力图",
      "en": "heatmap · Heatmap"
    },
    "title": {
      "zh": "一周专注时段热力图",
      "en": "Weekly focus heatmap"
    },
    "desc": {
      "zh": "用颜色深浅呈现周一至周五在上午、下午、晚间三个时段的专注强度（图中最高 110），底部色阶对应 15 m–110 m，高效时段一眼可见。",
      "en": "Show focus intensity Monday to Friday across morning, afternoon and evening blocks, with the bottom scale running from 15 m to 110 m so peak slots stand out."
    },
    "controls": {
      "zh": [
        "5 天 × 3 时段矩阵",
        "15 m–110 m 色阶",
        "峰值时段高亮"
      ],
      "en": [
        "5-day × 3-slot matrix",
        "15 m–110 m scale",
        "Highlighted peak cells"
      ]
    },
    "prompt": {
      "zh": "帮我看看这周什么时候最容易进入深度工作，找规律排专注块。",
      "en": "Find my peak focus hours this week from the log and help me schedule deep-work blocks."
    },
    "points": {
      "zh": [
        "周一至周五与上午、下午、晚间组成 15 个格子",
        "数值越大底色越深，周四上午 110 最突出",
        "底部连续色阶标明刻度范围"
      ],
      "en": [
        "15 cells across weekdays and three daily blocks",
        "Higher values use deeper color, peaking at 110 on Thursday morning",
        "Continuous legend shows the 15 m to 110 m range"
      ]
    }
  },
  {
    "slug": "bridge",
    "src": "assets/screenshots/iui-cards/bridge.webp",
    "tab": "charts",
    "group": "pro-charts",
    "kind": {
      "zh": "waterfall · 瀑布桥图",
      "en": "waterfall · Waterfall chart"
    },
    "title": {
      "zh": "月度预算结余桥图",
      "en": "Monthly cashflow bridge"
    },
    "desc": {
      "zh": "从月初预算出发，把房租水电、餐饮日用、交通、补贴等增减项逐段加减，推到月底结余，钱花在哪一步清清楚楚。",
      "en": "Walk from starting budget through housing, food, transport and refunds to final balance with a signed step-by-step waterfall."
    },
    "controls": {
      "zh": [
        "正负增减项",
        "起止总计柱",
        "¥ 金额标注"
      ],
      "en": [
        "Signed steps",
        "Total columns",
        "Currency labels"
      ]
    },
    "prompt": {
      "zh": "这个月预算 12000，房租 4200、吃饭 2450、交通 680，还有 450 退税，最后能剩多少？帮我画出来。",
      "en": "Start at 12,000 budget, subtract 4,200 rent, 2,450 dining and 680 transit, add 450 refund, and show the bridge."
    },
    "points": {
      "zh": [
        "增量项与合计项分开呈现",
        "增减方向用颜色或正负位置区分",
        "适合预算拆解、费用复盘与现金流说明"
      ],
      "en": [
        "Separate deltas from totals",
        "Direction encoded by sign and color",
        "Built for budget and cashflow breakdowns"
      ]
    }
  },
  {
    "slug": "bar-expenses",
    "src": "assets/screenshots/iui-cards/bar-expenses.webp",
    "tab": "charts",
    "group": "charts-basic",
    "kind": {
      "zh": "chart · 柱状图",
      "en": "chart · Bar chart"
    },
    "title": {
      "zh": "各项开销",
      "en": "Expense bar chart"
    },
    "desc": {
      "zh": "基础图表组里的开销柱状图，并排对比城际列车、住宿、餐饮、巴士四类金额（图中住宿 CNY 320 最高），底部还可展开「数值列表」核对精确数字。",
      "en": "A core Charts bar chart comparing rail, hotel, dining and bus costs side by side (hotel leads at CNY 320), with an expandable value list below for exact figures."
    },
    "controls": {
      "zh": [
        "分类金额柱",
        "选中类别读数",
        "可展开数值列表"
      ],
      "en": [
        "Category bars",
        "Active category value",
        "Expandable value list"
      ]
    },
    "prompt": {
      "zh": "这次出差城际列车、住宿、餐饮、巴士分别花了 120、320、165、30，给我画个柱状图比一下。",
      "en": "Chart this trip’s 120 rail, 320 hotel, 165 dining and 30 bus expenses as bars."
    },
    "points": {
      "zh": [
        "四个类别标签与柱高一一对应",
        "最高项住宿在底部读数区高亮 CNY: 320",
        "「数值列表」适合核对柱高之外的精确金额"
      ],
      "en": [
        "Category labels align directly with bar heights",
        "Largest category highlighted with an exact CNY: 320 readout",
        "Value list makes precise amounts easy to verify"
      ]
    }
  },
  {
    "slug": "recipe",
    "src": "assets/screenshots/iui-cards/recipe.webp",
    "tab": "life",
    "group": "life",
    "kind": {
      "zh": "recipe · 滑块换算",
      "en": "recipe · Live scaler"
    },
    "title": {
      "zh": "番茄炖牛腩（按人数换算）",
      "en": "Scalable braised beef recipe"
    },
    "desc": {
      "zh": "拖动人数滑块，牛肉、番茄等食材克数与清单同步按比例重算，勾选状态也能直接在卡片里操作，做饭时不用自己心算换算。",
      "en": "Drag the servings slider and ingredient weights recompute proportionally while checklist items stay tappable right inside the card."
    },
    "controls": {
      "zh": [
        "人数滑块",
        "食材克数联动",
        "勾选清单"
      ],
      "en": [
        "Servings slider",
        "Live gram scaling",
        "Checklist"
      ]
    },
    "prompt": {
      "zh": "周末炖番茄牛腩，配方是 2 人份的，帮我换算成 5 人份并列个采购勾选清单。",
      "en": "Scale this 2-serving beef stew recipe to 5 servings and give me a shopping checklist."
    },
    "points": {
      "zh": [
        "一个滑块联动多项食材结果",
        "食材克数与单位实时刷新",
        "清单可直接点选，适合边做边核对"
      ],
      "en": [
        "One slider updates all dependent amounts",
        "Grams and units refresh live",
        "Tap checklist items as you cook"
      ]
    }
  },
  {
    "slug": "transit",
    "src": "assets/screenshots/iui-cards/transit.webp",
    "tab": "life",
    "group": "life",
    "kind": {
      "zh": "booking · 交通比选",
      "en": "booking · Transit compare"
    },
    "title": {
      "zh": "往返航班与高铁对比",
      "en": "Flight vs rail comparison"
    },
    "desc": {
      "zh": "上海到北京的方案把高铁班次与直飞航班放在一起，支持「按价格 / 按时长」切换排序，出发时刻、历时和票价并排呈现。",
      "en": "Compare Shanghai–Beijing rail and direct flights with a Price / Duration sort toggle, departure times, journey length and fares side by side."
    },
    "controls": {
      "zh": [
        "按价格 / 按时长",
        "班次与航班混排",
        "历时标注"
      ],
      "en": [
        "Price / Duration sort",
        "Mixed rail & air",
        "Duration labels"
      ]
    },
    "prompt": {
      "zh": "帮我比较下周一上海回北京的航班和高铁，按价格和耗时分别排一下哪个划算。",
      "en": "Compare next Monday’s Shanghai–Beijing flights and trains sorted by price and travel time."
    },
    "points": {
      "zh": [
        "不同交通方式统一口径对比",
        "排序维度一键切换",
        "总价、耗时、是否直达同时可见"
      ],
      "en": [
        "Compare transport modes on shared criteria",
        "Switch sort dimension in one tap",
        "Fare, travel time and direct status together"
      ]
    }
  },
  {
    "slug": "schedule",
    "src": "assets/screenshots/iui-cards/schedule.webp",
    "tab": "life",
    "group": "life",
    "kind": {
      "zh": "week-plan · 周视图",
      "en": "week-plan · Week view"
    },
    "title": {
      "zh": "本周日程与冲突标记",
      "en": "Weekly plan with conflicts"
    },
    "desc": {
      "zh": "按周一到周日列出日程块，时间重叠的事项会打上冲突标记与重叠说明（如客户评审与设计对齐撞车），并给出提前出发等备注。",
      "en": "Lay out the week’s events by day and flag overlapping slots with explicit conflict notes and reminders such as leaving 25 minutes early."
    },
    "controls": {
      "zh": [
        "日程时间线",
        "冲突标记",
        "出行提醒备注"
      ],
      "en": [
        "Weekly timeline",
        "Conflict flags",
        "Travel notes"
      ]
    },
    "prompt": {
      "zh": "把我这周的会议、复诊和夜跑排进日程表，看看有没有时间撞车的地方。",
      "en": "Put this week’s meetings, dental visit and runs on a schedule and flag any overlaps."
    },
    "points": {
      "zh": [
        "时间冲突直接显式标出而非藏在列表里",
        "每条日程附带时间与补充备注",
        "适合周计划、会议排期与行程整理"
      ],
      "en": [
        "Overlaps are surfaced explicitly",
        "Times and notes stay attached to each event",
        "Ideal for weekly planning and scheduling"
      ]
    }
  },
  {
    "slug": "itinerary",
    "src": "assets/screenshots/iui-cards/itinerary.webp",
    "tab": "life",
    "group": "travel",
    "kind": {
      "zh": "itinerary · 分段行程",
      "en": "itinerary · Day itinerary"
    },
    "title": {
      "zh": "周末半日游",
      "en": "Weekend half-day itinerary"
    },
    "desc": {
      "zh": "把「北站 → 江边书店」拆成顺次交通段：先乘巴士 25 分钟（北站 → 美术馆），再步行 15 分钟（美术馆 → 江边书店），每段交通方式与耗时独立成块。",
      "en": "Break North Station to Riverside Bookshop into sequential legs: 25 min by bus to the art museum, then 15 min on foot, each leg showing its own mode and duration."
    },
    "controls": {
      "zh": [
        "分段路线",
        "交通方式与耗时",
        "起终点串联"
      ],
      "en": [
        "Route legs",
        "Mode & duration",
        "Origin to destination"
      ]
    },
    "prompt": {
      "zh": "帮我排一个从北站到江边书店、中途去趟美术馆的路线，写清每段坐什么、花多久。",
      "en": "Plan a route from North Station to the riverside bookshop via the art museum with mode and duration per leg."
    },
    "points": {
      "zh": [
        "起点、经停点与终点按行进顺序纵向展开",
        "每段交通方式、图标与分钟数独立成块",
        "短途接驳路线扫一眼就能按顺序走"
      ],
      "en": [
        "Origin, stop and destination unfold in travel order",
        "Each leg has its own icon, mode and minutes",
        "Easy to follow step by step on short local trips"
      ]
    }
  },
  {
    "slug": "doc-review",
    "src": "assets/screenshots/iui-cards/doc-review.webp",
    "tab": "office",
    "group": "office",
    "kind": {
      "zh": "doc-review · 段落审阅",
      "en": "doc-review · Paragraph diff"
    },
    "title": {
      "zh": "文档段落修改与逐项采纳",
      "en": "Paragraph-level revision review"
    },
    "desc": {
      "zh": "按「开篇摘要」「风险条款」逐段展示删改前后对照（红色删除线、蓝色新增下划线），每段独立切换原文 / 改动 / 修改稿，并单独决定采纳还是保留原文。",
      "en": "Show strikethrough deletions and highlighted insertions per paragraph with Original / Diff / Revised views and independent Accept or Keep original controls."
    },
    "controls": {
      "zh": [
        "原文 / 改动 / 修改稿",
        "采纳计数 0/2",
        "采纳 / 保留原文"
      ],
      "en": [
        "Original / Diff / Revised",
        "Accept counter 0/2",
        "Accept or Keep"
      ]
    },
    "prompt": {
      "zh": "把这份方案改得更具体一点，但每段改动我要单独看，不满意的段落保留原文。",
      "en": "Tighten this proposal’s wording, let me review each paragraph’s diff, and keep original where I prefer it."
    },
    "points": {
      "zh": [
        "改动以删改对照呈现，不靠文字口述",
        "支持逐段「采纳」或「保留原文」",
        "顶部实时显示已采纳数量（试算预览）"
      ],
      "en": [
        "Inline deletions and insertions, not prose summaries",
        "Per-paragraph accept or keep-original decisions",
        "Live adopted counter at the top"
      ]
    }
  },
  {
    "slug": "fact-check",
    "src": "assets/screenshots/iui-cards/fact-check.webp",
    "tab": "reading",
    "group": "reading-basic",
    "kind": {
      "zh": "source-matrix · 核对矩阵",
      "en": "source-matrix · Fact matrix"
    },
    "title": {
      "zh": "多来源事实交叉核对",
      "en": "Cross-source fact check"
    },
    "desc": {
      "zh": "把每条论点放在左侧，横向对照 Doc A、Doc B、Quote C 的结论状态：verified、agree、conflict、partial 用不同颜色徽标区分，冲突点立刻暴露。",
      "en": "Put claims on rows and sources on columns with color-coded status badges — verified, agree, conflict, partial — so contradictions surface at once."
    },
    "controls": {
      "zh": [
        "论点 × 来源矩阵",
        "状态彩色徽标",
        "冲突高亮"
      ],
      "en": [
        "Claim × source grid",
        "Status badges",
        "Conflict highlight"
      ]
    },
    "prompt": {
      "zh": "这三份资料对「支持离线渲染」「含加急运费」「默认云同步」的说法一致吗？帮我逐条核对。",
      "en": "Check whether these three documents agree on offline rendering, express shipping fees and default cloud sync."
    },
    "points": {
      "zh": [
        "把多个来源的说法并排核对",
        "一致、部分一致与冲突分色显示",
        "避免只信单一来源的片面结论"
      ],
      "en": [
        "Place multiple sources side by side",
        "Distinct states for agree, partial and conflict",
        "Avoid relying on a single source blindly"
      ]
    }
  },
  {
    "slug": "formula-sheet",
    "src": "assets/screenshots/iui-cards/formula-sheet.webp",
    "tab": "office",
    "group": "office",
    "kind": {
      "zh": "spreadsheet · 公式表",
      "en": "spreadsheet · Formula sheet"
    },
    "title": {
      "zh": "季度费用可编辑公式表",
      "en": "Live formula spreadsheet"
    },
    "desc": {
      "zh": "小计与合计由公式实时算出（单价×数量，底部合计 985）。点单元格进入「待写入变更预览」，可确认写入或放弃；上方还能开关列显隐、筛选行、清洗所选列或展开图表预览。",
      "en": "Subtotals and the 985 total are computed from cell formulas. Tapping a cell opens a pending-change preview to confirm or discard. Toggle columns, filter rows, clean selected columns or preview a chart above."
    },
    "controls": {
      "zh": [
        "单元格公式（=B1*C1 / SUM）",
        "待写入变更预览",
        "列开关、筛选行与图表预览"
      ],
      "en": [
        "Cell formulas (=B1*C1 / SUM)",
        "Pending-change preview",
        "Column, row filter & chart tools"
      ]
    },
    "prompt": {
      "zh": "帮我列个季度软件开销表，域名 85×3、存储 120×2、备份盘 490×1，自动算每行小计和合计。",
      "en": "Make a quarterly software cost table with domains 85×3, storage 120×2, backup 490×1, with subtotals and grand total."
    },
    "points": {
      "zh": [
        "点单元格后先预览变更，确认写入或放弃，不会静默改表",
        "「显示 4/4 行 · 已选 4/4 列」状态与列开关同步更新",
        "公式、表格操作和图表预览收在同一张卡片内"
      ],
      "en": [
        "Cell edits preview as pending changes before commit or discard",
        "Live row/column counts stay in sync with column toggles",
        "Formulas, table tools and chart preview in one card"
      ]
    }
  },
  {
    "slug": "file-diff",
    "src": "assets/screenshots/iui-cards/file-diff.webp",
    "tab": "office",
    "group": "office",
    "kind": {
      "zh": "file-diff · 差异审阅",
      "en": "file-diff · File diff"
    },
    "title": {
      "zh": "多文件代码差异审阅",
      "en": "Multi-file diff review"
    },
    "desc": {
      "zh": "用文件标签收纳 `tokens.dart`、`chart.dart` 等多个改动文件，支持「全部 / 仅变更」筛选与「前后对照」开关，按 `@@` hunk 展示增删行，底部一键「复制差异」。",
      "en": "Group changed files like tokens.dart and chart.dart in tabs, with All / Changed-only filters, a side-by-side diff toggle, @@ hunks and one-tap Copy diff."
    },
    "controls": {
      "zh": [
        "多文件标签",
        "仅变更筛选 / 前后对照",
        "复制差异"
      ],
      "en": [
        "File tabs",
        "Changed filter & side-by-side diff",
        "Copy diff"
      ]
    },
    "prompt": {
      "zh": "看看刚才这次改主题色涉及了哪几个文件、具体改了哪几行代码。",
      "en": "Show which files and exact lines changed for the theme color update."
    },
    "points": {
      "zh": [
        "多个文件通过顶部 tab 切换，不挤在一屏里",
        "「全部 / 仅变更」与「前后对照」控制查看方式",
        "「复制差异」方便带走补丁；卡片不会自动改动文件"
      ],
      "en": [
        "Switch files with compact top tabs",
        "Filter to changes or compare side by side",
        "Copy diff exports the patch; the card never edits files automatically"
      ]
    }
  },
  {
    "slug": "reply-draft",
    "src": "assets/screenshots/iui-cards/reply-draft.webp",
    "tab": "office",
    "group": "writing",
    "kind": {
      "zh": "writing · 文稿起草",
      "en": "writing · Draft composer"
    },
    "title": {
      "zh": "给供应商的回信",
      "en": "Supplier reply draft"
    },
    "desc": {
      "zh": "助手起草好的商务回信直接以成稿区块呈现，措辞、换行与重点信息（最晚发货时间、加急费用单列）排版干净，方便直接核对与复制。",
      "en": "Present a drafted business reply as a clean, readable block with clear line breaks and key asks — latest dispatch date and itemized express fee."
    },
    "controls": {
      "zh": [
        "成稿正文",
        "结构化段落",
        "可直接核对复制"
      ],
      "en": [
        "Draft body",
        "Structured copy",
        "Review & copy"
      ]
    },
    "prompt": {
      "zh": "帮我回一封邮件给供应商，催他确认最晚发货时间，并要求把加急运费单独列出来。",
      "en": "Draft an email to our supplier asking for the latest dispatch date and a separate express-fee line item."
    },
    "points": {
      "zh": [
        "写作与文件组的成稿卡片",
        "正文重点明确，便于快速通读",
        "也可配合修改前后对照卡片一起使用"
      ],
      "en": [
        "Core Documents group draft card",
        "Clear body copy for quick review",
        "Pairs with before/after revision cards"
      ]
    }
  },
  {
    "slug": "surface-3d",
    "src": "assets/screenshots/iui-cards/surface-3d.webp",
    "tab": "science",
    "group": "science",
    "kind": {
      "zh": "surface-3d · 三维曲面",
      "en": "surface-3d · 3D surface"
    },
    "title": {
      "zh": "三维波纹曲面（可拖动旋转）",
      "en": "Interactive 3D wave surface"
    },
    "desc": {
      "zh": "把 `sin(sqrt(x^2+y^2))` 这样的二元函数直接渲染成三维曲面，支持在屏幕上拖动旋转视角，从俯视或侧面观察波峰与波谷。",
      "en": "Render `sin(sqrt(x^2+y^2))` as a real 3D surface you can rotate by dragging to inspect peaks and troughs from different angles."
    },
    "controls": {
      "zh": [
        "三维曲面渲染",
        "拖动旋转视角",
        "一键重置视角"
      ],
      "en": [
        "3D surface",
        "Drag to rotate",
        "Reset view"
      ]
    },
    "prompt": {
      "zh": "把 z = sin(√(x²+y²)) 画成能转着看的三维图，我想看看它旋转对称的样子。",
      "en": "Plot z = sin(sqrt(x²+y²)) as a rotatable 3D surface so I can see its radial symmetry."
    },
    "points": {
      "zh": [
        "曲面由数学表达式实时生成",
        "手指拖动即可从俯视、侧面观察波峰波谷",
        "点「重置视角」回到初始观察角度"
      ],
      "en": [
        "Surface generated live from a math expression",
        "Drag to inspect peaks and troughs from any angle",
        "Reset view restores the default camera angle"
      ]
    }
  },
  {
    "slug": "circuit",
    "src": "assets/screenshots/iui-cards/circuit.webp",
    "tab": "science",
    "group": "science",
    "kind": {
      "zh": "schematic · 电路原理图",
      "en": "schematic · Circuit lab"
    },
    "title": {
      "zh": "欧姆定律可调电路",
      "en": "Interactive Ohm’s law circuit"
    },
    "desc": {
      "zh": "画出电源 12V、电阻 6Ω 的电路原理图，下方电压、电阻滑块可独立拖动，底部「开关：闭合」可切换通断，电流 `I = 2 A` 与功率 `P = 24 W` 同步重算。",
      "en": "Draw a 12V source and 6Ω resistor circuit with voltage and resistance sliders, a Switch: Closed toggle, and live current (I = 2 A) and power (P = 24 W) readouts."
    },
    "controls": {
      "zh": [
        "电压 / 电阻滑块",
        "开关闭合切换",
        "电流与功率读数"
      ],
      "en": [
        "V & R sliders",
        "Open / close switch",
        "Current & power readouts"
      ]
    },
    "prompt": {
      "zh": "给我画个欧姆定律电路图，电压 12V、电阻 6Ω，改电阻大小看看电流怎么变。",
      "en": "Draw an Ohm’s law circuit at 12V and 6Ω and show how current changes when I vary resistance."
    },
    "points": {
      "zh": [
        "原理图与下方滑块、开关放在同一卡片内",
        "改变电压或电阻后电流与功率同步刷新",
        "开关断开状态与闭合状态直观可辨"
      ],
      "en": [
        "Schematic, sliders and switch live in one card",
        "Current and power update when voltage or resistance changes",
        "Switch state is shown clearly beside the readouts"
      ]
    }
  },
  {
    "slug": "projectile",
    "src": "assets/screenshots/iui-cards/projectile.webp",
    "tab": "science",
    "group": "science",
    "kind": {
      "zh": "schematic · 力学轨迹",
      "en": "schematic · Projectile sim"
    },
    "title": {
      "zh": "斜抛运动轨迹模拟",
      "en": "Projectile trajectory simulation"
    },
    "desc": {
      "zh": "把初速度 `26 m/s`、抛射角 `42°` 的斜抛运动画成完整抛物线轨迹，底部同步给出射程 `68.53 m`、最高点 `15.43 m` 和飞行时间 `3.55 s` 读数。",
      "en": "Plot a projectile launched at 26 m/s and 42° as a clean parabola with live readouts for range (68.53 m), max height (15.43 m) and flight time (3.55 s)."
    },
    "controls": {
      "zh": [
        "抛物线轨迹",
        "初速度与抛射角滑块",
        "射程 / 最高点 / 时间"
      ],
      "en": [
        "Trajectory arc",
        "Speed & angle sliders",
        "Range / apex / time"
      ]
    },
    "prompt": {
      "zh": "用初速度 26 m/s、抛射角 42° 演示一下斜抛轨迹，并算出射程、最高点和飞行时间。",
      "en": "Demonstrate a projectile launched at 26 m/s and 42° and show its range, peak height and flight time."
    },
    "points": {
      "zh": [
        "初速度与角度滑块直接拖动调节",
        "射程、最高点与飞行时间同屏显示",
        "把运动学公式转成可观察的抛物线"
      ],
      "en": [
        "Drag speed and angle sliders directly",
        "Range, apex and flight time shown together",
        "Turns kinematic equations into a visible arc"
      ]
    }
  },
  {
    "slug": "quadratic",
    "src": "assets/screenshots/iui-cards/quadratic.webp",
    "tab": "study",
    "group": "study",
    "kind": {
      "zh": "function · 函数探索",
      "en": "function · Function plot"
    },
    "title": {
      "zh": "二次函数参数探索",
      "en": "Quadratic parameter explorer"
    },
    "desc": {
      "zh": "顶部给出 `y = ax² + bx + c` 公式和 `a`、`b`、`c` 三个独立滑块，下方实时绘制抛物线与坐标网格，拖动滑块就能看到开口方向、宽窄与顶点位移。",
      "en": "Put `y = ax² + bx + c` and three independent a, b, c sliders above a live parabola grid to see opening direction, width and vertex shift as you drag."
    },
    "controls": {
      "zh": [
        "a / b / c 三滑块",
        "实时抛物线",
        "公式同步展示"
      ],
      "en": [
        "a / b / c sliders",
        "Live parabola",
        "Formula display"
      ]
    },
    "prompt": {
      "zh": "二次函数里 a、b、c 分别控制什么？给我三个滑块让我自己拉着看图像怎么变。",
      "en": "Show me what a, b and c control in a quadratic with three sliders and a live graph."
    },
    "points": {
      "zh": [
        "参数变化立即反映到曲线形状",
        "公式、图像、滑块集中在一卡",
        "适合数学概念直觉培养"
      ],
      "en": [
        "Parameter changes redraw the curve immediately",
        "Formula, graph and sliders in one card",
        "Builds intuition for function behavior"
      ]
    }
  },
  {
    "slug": "flashcards",
    "src": "assets/screenshots/iui-cards/flashcards.webp",
    "tab": "study",
    "group": "learning",
    "kind": {
      "zh": "flashcards · 闪卡",
      "en": "flashcards · Flashcards"
    },
    "title": {
      "zh": "专业术语闪卡（干净版式）",
      "en": "Focused term flashcard"
    },
    "desc": {
      "zh": "正面聚焦一个术语（图中为 Idempotency），提示轻点下方查看释义。点「查看答案」揭晓释义、再点收起答案；对话中还可点「让助手讲解」继续追问。",
      "en": "Focus on one term at a time (Idempotency shown). Tap Show answer to reveal or Hide answer to collapse it, or Ask assistant to explain for a follow-up in a live chat."
    },
    "controls": {
      "zh": [
        "查看答案 / 收起答案",
        "让助手讲解",
        "单卡聚焦"
      ],
      "en": [
        "Show / Hide answer",
        "Ask assistant to explain",
        "Focused card"
      ]
    },
    "prompt": {
      "zh": "把这次遇到的几个后端术语做成闪卡，正面写英文术语，背面写人话解释和例子。",
      "en": "Turn these backend terms into flashcards with the English term on front and plain-language explanation on back."
    },
    "points": {
      "zh": [
        "先自测回忆，再主动揭晓或收起答案",
        "「让助手讲解」把该术语带进对话继续讲解",
        "示例预览仅演示交互，不保存状态或发送消息"
      ],
      "en": [
        "Recall first, then reveal or hide on demand",
        "Ask to explain carries the term into a live conversation",
        "Preview mode saves no state and sends no messages"
      ]
    }
  },
  {
    "slug": "mindmap",
    "src": "assets/screenshots/iui-cards/mindmap.webp",
    "tab": "study",
    "group": "learning",
    "kind": {
      "zh": "mind-map · 思维导图",
      "en": "mind-map · Mind map"
    },
    "title": {
      "zh": "微积分知识结构导图",
      "en": "Calculus concept map"
    },
    "desc": {
      "zh": "以「一元微积分」为中心展开「极限与连续」「导数」「积分」三大分支，下挂夹逼准则、洛必达法则、链式法则等定理与方法，右侧箭头可展开或收起分支。",
      "en": "Expand Single-variable calculus into limits, derivatives and integrals with theorems like the Squeeze theorem and L’Hôpital’s rule, with collapsible branch arrows on the right."
    },
    "controls": {
      "zh": [
        "三级分支树",
        "分支展开 / 收起",
        "定理层级梳理"
      ],
      "en": [
        "3-level branch tree",
        "Expand / collapse",
        "Theorem hierarchy"
      ]
    },
    "prompt": {
      "zh": "帮我整理一元微积分的知识框架，极限、导数、积分下面各有哪些核心定理和方法？",
      "en": "Map the structure of single-variable calculus with the core theorems under limits, derivatives and integrals."
    },
    "points": {
      "zh": [
        "中心主题、分支与具体定理分层展开",
        "用右侧箭头按需收起细节，复习时先看骨架",
        "层级缩进与连接线让从属关系一目了然"
      ],
      "en": [
        "Root topic, branches and theorem leaves in clear levels",
        "Collapse details with branch arrows to review the outline first",
        "Indentation and connectors make hierarchy explicit"
      ]
    }
  },
  {
    "slug": "code-tabs",
    "src": "assets/screenshots/iui-cards/code-tabs.webp",
    "tab": "dev",
    "group": "dev",
    "kind": {
      "zh": "code-tabs · 多文件代码",
      "en": "code-tabs · Multi-file code"
    },
    "title": {
      "zh": "多文件代码查看与语法高亮",
      "en": "Multi-file syntax viewer"
    },
    "desc": {
      "zh": "把 `iui_runtime.dart`、`compiler.ts` 等多个文件收进标签页切换，代码带语法高亮、路径与「换行」开关，文件下方附设计说明，读多文件方案不用来回翻。",
      "en": "Group files like iui_runtime.dart and compiler.ts into syntax-highlighted tabs with file paths, a line-wrap toggle and design notes underneath."
    },
    "controls": {
      "zh": [
        "文件标签切换",
        "语法高亮与换行开关",
        "路径与思路注释"
      ],
      "en": [
        "File tabs",
        "Syntax highlight & wrap toggle",
        "Path & design notes"
      ]
    },
    "prompt": {
      "zh": "前后端两边的代码都贴出来，按文件分标签让我看，顺便说下各自为什么这么写。",
      "en": "Show both frontend and backend files in tabs with syntax highlighting and a short rationale for each."
    },
    "points": {
      "zh": [
        "多文件按 tab 归类不刷屏",
        "「换行」开关适配窄屏长行代码",
        "路径与实现说明放在代码下方"
      ],
      "en": [
        "Multiple files organized cleanly in tabs",
        "Wrap toggle handles long lines on narrow screens",
        "Path and rationale notes sit below the code"
      ]
    }
  },
  {
    "slug": "handoff",
    "src": "assets/screenshots/iui-cards/handoff.webp",
    "tab": "dev",
    "group": "dev",
    "kind": {
      "zh": "handoff · 跨设备交接",
      "en": "handoff · Device handoff"
    },
    "title": {
      "zh": "手机与 Mac 文件交接队列",
      "en": "Phone to Mac file handoff queue"
    },
    "desc": {
      "zh": "展示从 Android 到 Mac 的文件交接队列：每个文件标注大小与状态（done 已完成 / queued 排队中），交接方向与模式明确，多文件传输进度透明。",
      "en": "Show a phone-to-Mac transfer queue with file sizes and per-file states (done / queued) so direction, mode and progress of multiple files are transparent."
    },
    "controls": {
      "zh": [
        "Android → Mac",
        "文件大小与队列状态",
        "预览模式标识"
      ],
      "en": [
        "Android → Mac",
        "File size & queue state",
        "Preview mode tag"
      ]
    },
    "prompt": {
      "zh": "把票据 PDF 和会议录音传给 Mac，让我看看哪些传完了、哪些还在排队。",
      "en": "Send these receipt PDFs and the meeting recording to my Mac and show which are done or still queued."
    },
    "points": {
      "zh": [
        "每个文件独立标记完成或排队状态",
        "源设备与目标设备方向明确",
        "与手机—Mac 跨端协同能力相呼应"
      ],
      "en": [
        "Per-file completion and queue status",
        "Explicit source and target direction",
        "Mirrors phone–Mac handoff concepts"
      ]
    }
  },
  {
    "slug": "coffee",
    "src": "assets/screenshots/iui-cards/coffee.webp",
    "tab": "tools",
    "group": "micro",
    "kind": {
      "zh": "timer · 分段计时",
      "en": "timer · Step timer"
    },
    "title": {
      "zh": "手冲咖啡分段计时",
      "en": "Pour-over coffee timer"
    },
    "desc": {
      "zh": "手冲咖啡按阶段计时，大字显示当前 00:45 读数与「闷蒸阶段」，下方提供开始、重置和 1m / 2m / 3m 快捷档位，手上有水也能直接点按。",
      "en": "Stage-based pour-over timer showing a large 00:45 bloom readout with Start, Reset and quick 1m / 2m / 3m buttons for easy one-tap switching."
    },
    "controls": {
      "zh": [
        "闷蒸阶段读数",
        "1m / 2m / 3m 快捷档位",
        "开始与重置"
      ],
      "en": [
        "Bloom phase label",
        "1m / 2m / 3m presets",
        "Start & Reset"
      ]
    },
    "prompt": {
      "zh": "帮我做个手冲咖啡计时器，默认显示闷蒸阶段，再放 1 分钟、2 分钟、3 分钟三个快捷档位。",
      "en": "Make a pour-over timer showing the bloom phase by default with quick 1m, 2m and 3m preset buttons."
    },
    "points": {
      "zh": [
        "预设时长一键切换不输入数字",
        "当前阶段名称直接显示",
        "计时控件专注单一用途"
      ],
      "en": [
        "Switch presets without typing numbers",
        "Current phase name always visible",
        "Single-purpose timer widget"
      ]
    }
  },
  {
    "slug": "mortgage",
    "src": "assets/screenshots/iui-cards/mortgage.webp",
    "tab": "tools",
    "group": "micro",
    "kind": {
      "zh": "calculator · 试算器",
      "en": "calculator · Estimator"
    },
    "title": {
      "zh": "房贷月供试算（本地估算）",
      "en": "Local mortgage payment estimator"
    },
    "desc": {
      "zh": "贷款本金（如 80 万）与年利率（如 3.5%）各用一个滑块调节，下方直接显示按公式算出的 30 年月供估算金额，改数即得结果，无需打开表格软件。",
      "en": "Adjust principal (e.g. 800k) and APR (e.g. 3.5%) with sliders and see the estimated 30-year monthly payment update immediately from the amortization formula."
    },
    "controls": {
      "zh": [
        "本金与利率滑块",
        "月供实时公式计算",
        "本地估算标注"
      ],
      "en": [
        "Principal & APR sliders",
        "Live payment formula",
        "Local estimate"
      ]
    },
    "prompt": {
      "zh": "贷款 80 万、利率 3.5% 的话 30 年等额本息每月大概还多少？利率调到 4% 再看一下。",
      "en": "For an 800k loan at 3.5% APR over 30 years, what’s the monthly payment? Now check at 4%."
    },
    "points": {
      "zh": [
        "金额与利率连续可调",
        "月供结果由表达式实时算出",
        "标注本地估算，结果透明可核对"
      ],
      "en": [
        "Continuous adjustment of principal and rate",
        "Monthly figure computed from a live expression",
        "Explicitly labeled local estimate"
      ]
    }
  },
  {
    "slug": "timezones",
    "src": "assets/screenshots/iui-cards/timezones.webp",
    "tab": "tools",
    "group": "micro",
    "kind": {
      "zh": "timezone · 时区对照",
      "en": "timezone · World clocks"
    },
    "title": {
      "zh": "跨国会议多时区对照",
      "en": "Global timezone overlap"
    },
    "desc": {
      "zh": "把旧金山、纽约、伦敦、上海、东京五个城市放在同一张 UTC 对照表里，拖动 UTC 滑块（图中 13:00）各地时刻同步刷新，处于工作时段的城市亮出「工作时段」标签（如图中伦敦）。",
      "en": "Compare five cities against a draggable UTC slider (13:00 shown); local times update together and cities inside working hours, like London here, get a Working hours badge."
    },
    "controls": {
      "zh": [
        "五城市时刻对照",
        "UTC 时间滑块",
        "工作时段标签"
      ],
      "en": [
        "5-city clock table",
        "UTC slider",
        "Working-hours badge"
      ]
    },
    "prompt": {
      "zh": "我要约一个上海、伦敦和旧金山都能参加的会，大家方便的时间重叠在哪几个小时？",
      "en": "Find a meeting window that works for Shanghai, London and San Francisco at the same time."
    },
    "points": {
      "zh": [
        "五城市相对 UTC 偏移同时列出",
        "拖动滑块即可对比各地小时变化",
        "「工作时段」徽标直接标出当前适合开会的时间带"
      ],
      "en": [
        "UTC offsets listed beside all five cities",
        "Scrub the slider to compare local hours together",
        "Working-hours badges highlight suitable meeting times"
      ]
    }
  },
  {
    "slug": "split-bill",
    "src": "assets/screenshots/iui-cards/split-bill.webp",
    "tab": "tools",
    "group": "practice",
    "kind": {
      "zh": "calculator · 分摊计算",
      "en": "calculator · Bill split"
    },
    "title": {
      "zh": "聚餐分摊",
      "en": "Split the bill calculator"
    },
    "desc": {
      "zh": "聚餐总额固定为 360，拖动「人数」滑块（1–10 人），「每人」金额按 `360/n` 实时重算并标注 CNY，AA 制聚餐现场算账不用掏计算器。",
      "en": "Keep the 360 bill fixed and drag the People slider from 1 to 10 to recompute Per person via `360/n` in CNY — instant bill splitting at the table."
    },
    "controls": {
      "zh": [
        "人数 1–10 滑块",
        "360/n 公式读数",
        "CNY 单位标注"
      ],
      "en": [
        "People 1–10 slider",
        "360/n formula readout",
        "CNY unit label"
      ]
    },
    "prompt": {
      "zh": "这顿聚餐一共 360 块，我们几个人 AA 的话每人出多少？人数变了再帮我重算。",
      "en": "Dinner came to 360 total. Split it evenly per person and update as headcount changes."
    },
    "points": {
      "zh": [
        "滑块调人数比打字更快",
        "公式与计算结果同屏可见",
        "适合聚餐、合住开销等日常算账"
      ],
      "en": [
        "Slider adjusts headcount faster than typing",
        "Formula and live result on screen together",
        "Great for dinners and shared expenses"
      ]
    }
  },
  {
    "slug": "bagel",
    "src": "assets/screenshots/iui-cards/bagel.webp",
    "tab": "reading",
    "group": "editorial",
    "kind": {
      "zh": "answer · 行内变量",
      "en": "answer · Inline variable"
    },
    "title": {
      "zh": "行内可调数值（贝果配方）",
      "en": "Inline bagel scaler"
    },
    "desc": {
      "zh": "烘烤数量直接嵌在句子行内，用旁边的「− / +」按钮增减（图中为 7 个贝果）。数量一改，下方高筋面粉 525 g、温水 315 g、海盐 14 g、酵母 4.2 g 同步重算。",
      "en": "Adjust the bake count inline with the − and + steppers (7 bagels shown). Bread flour (525 g), water (315 g), salt (14 g) and yeast (4.2 g) recalculate together."
    },
    "controls": {
      "zh": [
        "行内 − / + 加减按钮",
        "四项食材克数联动",
        "精确到 0.1 g"
      ],
      "en": [
        "Inline − / + steppers",
        "Four linked ingredient amounts",
        "0.1 g precision"
      ]
    },
    "prompt": {
      "zh": "贝果配方是 3 个的量，我想做 7 个，面粉、水、盐和酵母各要多少克？数量我再改改。",
      "en": "A bagel recipe makes 3. I want 7 — how much flour, water, salt and yeast? Let me tweak the count."
    },
    "points": {
      "zh": [
        "变量控件就在配方句子里，阅读上下文不中断",
        "面粉、水、盐、酵母四项结果同时更新",
        "小份量食材保留一位小数，称量更直观"
      ],
      "en": [
        "The control sits right inside the recipe sentence",
        "Four ingredient outputs update from one shared count",
        "Small amounts keep one decimal place for easy measuring"
      ]
    }
  },
  {
    "slug": "weather",
    "src": "assets/screenshots/iui-cards/weather.webp",
    "tab": "reading",
    "group": "facts",
    "kind": {
      "zh": "weather · 天气卡",
      "en": "weather · Weather card"
    },
    "title": {
      "zh": "今日天气参考",
      "en": "Weather snapshot card"
    },
    "desc": {
      "zh": "把当前温度 `18°C`、体感 `17°C`、湿度 `62%`、逐时预报以及今天 `14–23°C`、明天 `12–18°C` 的区间收在一张卡内，顶部注明「示例气象数据 · 08:00」出处与时间。",
      "en": "Combine 18°C current temp, 17°C feels-like, 62% humidity, hourly slots and today’s 14–23°C / tomorrow’s 12–18°C ranges with explicit source and 08:00 timestamp."
    },
    "controls": {
      "zh": [
        "当前温度与体感湿度",
        "逐时 + 今明预报",
        "来源与更新时间"
      ],
      "en": [
        "Temp, feels-like & humidity",
        "Hourly + 2-day ranges",
        "Source & timestamp"
      ]
    },
    "prompt": {
      "zh": "今天杭州天气怎么样？顺便给我接下来几个小时以及今天和明天的预报。",
      "en": "What’s the weather like in Hangzhou today? Include the next few hours and tomorrow’s outlook."
    },
    "points": {
      "zh": [
        "核心数字突出，次级指标整齐排列",
        "明确标注数据来源与时间戳",
        "信息卡片结构统一，扫读效率高"
      ],
      "en": [
        "Primary numbers emphasized, secondary stats aligned",
        "Source and timestamp explicitly shown",
        "Consistent fact-card layout for fast scanning"
      ]
    }
  },
  {
    "slug": "device-status",
    "src": "assets/screenshots/iui-cards/device-status.webp",
    "tab": "tools",
    "group": "devices",
    "kind": {
      "zh": "status · 设备状态",
      "en": "status · Device status"
    },
    "title": {
      "zh": "设备连接",
      "en": "Device connection status"
    },
    "desc": {
      "zh": "设备与进度组的状态卡用简洁的状态行呈现连接概况：图中 Mac 显示「已连接」（就绪态），Android 显示「等待配对」（待处理态），哪台可用、哪台待配对一眼看清。",
      "en": "A clean status list shows Mac as Connected (ready) and Android as Waiting (pending), so you can immediately tell which device is ready and which still needs pairing."
    },
    "controls": {
      "zh": [
        "设备状态行",
        "已连接 / 等待配对",
        "彩色状态区分"
      ],
      "en": [
        "Device status rows",
        "Connected / Waiting states",
        "Color-coded states"
      ]
    },
    "prompt": {
      "zh": "帮我看看 Mac 和 Android 现在连上没有，哪台还在等配对。",
      "en": "Show whether Mac and Android are connected right now and which one is still waiting to pair."
    },
    "points": {
      "zh": [
        "就绪与待配对状态用不同颜色圆点和文字区分",
        "设备名称与状态值左右对齐，扫读清楚",
        "预览仅展示合成设备状态，不读取真实设备信息"
      ],
      "en": [
        "Distinct colors for ready vs pending states",
        "Aligned device names and status labels",
        "Synthetic states in preview; no real device data is read"
      ]
    }
  },
  {
    "slug": "meeting-form",
    "src": "assets/screenshots/iui-cards/meeting-form.webp",
    "tab": "reading",
    "group": "inputs",
    "kind": {
      "zh": "form · 表单填写",
      "en": "form · Action form"
    },
    "title": {
      "zh": "会议准备",
      "en": "Meeting preparation form"
    },
    "desc": {
      "zh": "选择与填写组直接在卡片里渲染可交互表单：会议「主题」单行输入、「备注」多行输入，底部带「生成草稿」按钮，填完即可把结构化内容交回给助手处理。",
      "en": "Render an interactive form inside the reply with a single-line Subject field, multi-line Notes field and a Draft submit button that hands structured input back to the assistant."
    },
    "controls": {
      "zh": [
        "单行 / 多行输入框",
        "生成草稿按钮",
        "结构化提交"
      ],
      "en": [
        "Text & multiline inputs",
        "Draft submit button",
        "Structured handoff"
      ]
    },
    "prompt": {
      "zh": "帮我建个会前准备草稿，我把主题和注意事项填在表里，你整理成会议议程。",
      "en": "Draft a meeting agenda from the subject and notes I fill into this form."
    },
    "points": {
      "zh": [
        "用户不用回到输入框重新打字描述格式",
        "字段标签清晰，输入类型匹配内容长度",
        "是「回答里直接办事」的典型入口"
      ],
      "en": [
        "Fill structured fields without re-typing prompts",
        "Clear labels and fitting input types",
        "A direct action surface inside the answer"
      ]
    }
  },
  {
    "slug": "trip-composite",
    "src": "assets/screenshots/iui-cards/trip-composite.webp",
    "tab": "plan",
    "group": "composite",
    "kind": {
      "zh": "answer · 复合组合",
      "en": "answer · Composite card"
    },
    "title": {
      "zh": "旅行规划综合回答",
      "en": "Composite trip plan answer"
    },
    "desc": {
      "zh": "复合回答把文字建议、两地天气对比与地图点位示意组合在同一个回答块里：上午先逛美术馆避开人流，出发前一眼看到出发地与目的地温差和景点相对位置。",
      "en": "Compose prose advice, a two-city weather comparison and a schematic map with markers in one answer — morning museum plan, origin vs destination temperatures and stops together."
    },
    "controls": {
      "zh": [
        "文图混排组合",
        "双城天气对比",
        "地图点位标记"
      ],
      "en": [
        "Mixed text & visuals",
        "Two-city weather compare",
        "Map markers"
      ]
    },
    "prompt": {
      "zh": "帮我安排一天从北站出发逛美术馆再去江边书店的行程，把两地天气和路线位置放在同一张卡里。",
      "en": "Plan a day from North Station to the art museum and riverside bookshop with weather comparison and a location sketch."
    },
    "points": {
      "zh": [
        "文字、对比组件与示意图按需拼装",
        "不是单一模板，而是多组件组合渲染",
        "手机端自动纵向排列，长内容顺序阅读"
      ],
      "en": [
        "Mix text, compare widgets and diagrams",
        "Composed from building blocks, not a fixed template",
        "Stacks vertically for phone reading"
      ]
    }
  },
  {
    "slug": "budget",
    "src": "assets/screenshots/iui-cards/budget.webp",
    "tab": "plan",
    "group": "assistant",
    "kind": {
      "zh": "budget · 预算规划",
      "en": "budget · Budget tracker"
    },
    "title": {
      "zh": "本月差旅预算示例",
      "en": "Trip budget planner"
    },
    "desc": {
      "zh": "先给出预算余量 ¥850 与「已用 ¥2,150 / ¥3,000」总进度条，再把交通高铁、住宿、餐饮杂项各自的剩余与已花额度拆开，支持按「全部 / 接近或超支 / 仍有余量」筛选。",
      "en": "Lead with ¥850 remaining and an overall Used ¥2,150 / ¥3,000 bar, then break down rail, hotel and meals with All, Near/over budget and Room left filters."
    },
    "controls": {
      "zh": [
        "预算余量总进度条",
        "三种状态筛选",
        "分类剩余额度"
      ],
      "en": [
        "Overall remaining bar",
        "Three status filters",
        "Category balances"
      ]
    },
    "prompt": {
      "zh": "我这次差旅预算 3000，高铁预算 1200 已花 980、住宿预算 1200 已花 920、吃饭 600 已花 250，帮我看看超没超。",
      "en": "Track a 3,000 trip budget: rail 980/1200, hotel 920/1200, meals 250/600 — am I over budget?"
    },
    "points": {
      "zh": [
        "顶部先给剩余总额与整体已用进度",
        "「全部 / 接近或超支 / 仍有余量」一键过滤分类",
        "每个分类同时列出剩余与已花金额"
      ],
      "en": [
        "Overall remaining amount and progress up top",
        "One-tap filtering by budget status",
        "Remaining and spent amounts shown per category"
      ]
    }
  },
  {
    "slug": "wizard",
    "src": "assets/screenshots/iui-cards/wizard.webp",
    "tab": "plan",
    "group": "micro",
    "kind": {
      "zh": "dynamic-form · 条件表单",
      "en": "dynamic-form · Conditional form"
    },
    "title": {
      "zh": "条件联动差旅申请表",
      "en": "Conditional travel form"
    },
    "desc": {
      "zh": "表单字段会根据前面的选择动态显隐：出行方式选「高铁」或「航班」，只有选「航班」时才出现「需要托运行李」开关，备注偏好输入框始终保留，申请流程更贴合实际。",
      "en": "Fields appear conditionally: choose Rail or Flight, and the Checked baggage switch only shows for Flight while the notes field stays available — forms adapt to your answers."
    },
    "controls": {
      "zh": [
        "下拉选择出行方式",
        "条件显隐开关",
        "备注输入"
      ],
      "en": [
        "Transport select",
        "Conditional switch",
        "Preference input"
      ]
    },
    "prompt": {
      "zh": "帮我做个差旅申请表，坐飞机才显示托运行李选项，坐高铁就别问了。",
      "en": "Build a travel request form that only asks about checked baggage when I choose flight."
    },
    "points": {
      "zh": [
        "条件表达式 `when` 控制字段显示",
        "避免无关问题干扰填写者",
        "适合审批、问卷与多分支信息采集"
      ],
      "en": [
        "`when` expressions control field visibility",
        "Hide irrelevant questions automatically",
        "Ideal for approvals, surveys and branching intake"
      ]
    }
  }
];

  // Tour state & elements
  let activeShot = 0;
  const tourImg = document.getElementById('tour-img');
  const counter = document.getElementById('shot-counter');
  const modelEl = document.getElementById('tour-model');
  const kickerEl = document.getElementById('tour-kicker');
  const titleEl = document.getElementById('tour-title');
  const descEl = document.getElementById('tour-desc');
  const pointsEl = document.getElementById('tour-points');
  const items = Array.from(document.querySelectorAll('.tour-item'));
  const films = Array.from(document.querySelectorAll('.film-card'));

  const lightbox = document.getElementById('lightbox');
  const lightboxCard = document.getElementById('lightbox-card');
  const lightboxImg = document.getElementById('lightbox-img');
  const lightboxTitle = document.getElementById('lightbox-title');
  const lbCounter = document.getElementById('lb-counter');
  let lightboxMode = 'tour';

  function renderPoints(el, list) {
    el.innerHTML = '';
    for (const p of list) {
      const li = document.createElement('li');
      li.textContent = p;
      el.appendChild(li);
    }
  }

  function fillLightbox() {
    if (lightboxMode === 'iui') {
      const list = getVisibleIuiCards();
      const c = list[iuiCardIndex] || list[0];
      if (!c) return;
      lightboxCard.classList.add('wide');
      lightboxImg.src = cardSrc(c);
      lightboxImg.alt = c.title[lang];
      lightboxTitle.textContent = `${c.title[lang]} · ${groupLabel(c.group)}`;
      if (lbCounter) lbCounter.textContent = `${iuiCardIndex + 1} / ${list.length}`;
    } else {
      const s = shots[activeShot];
      lightboxCard.classList.remove('wide');
      lightboxImg.src = shotSrc(s);
      lightboxImg.alt = s.alt;
      lightboxTitle.textContent = s.title[lang];
      if (lbCounter) lbCounter.textContent = `${activeShot + 1} / ${shots.length}`;
    }
  }

  function openLightbox(mode) {
    lightboxMode = mode;
    fillLightbox();
    if (!lightbox.open && typeof lightbox.showModal === 'function') lightbox.showModal();
  }

  function setShot(index) {
    activeShot = (index + shots.length) % shots.length;
    const s = shots[activeShot];
    tourImg.src = shotSrc(s);
    tourImg.alt = s.alt;
    modelEl.textContent = s.tag[lang];
    counter.textContent = `${activeShot + 1} / ${shots.length}`;
    items.forEach((el, i) => {
      el.classList.toggle('active', i === activeShot);
      el.setAttribute('aria-pressed', String(i === activeShot));
    });
    films.forEach((el, i) => el.classList.toggle('active', i === activeShot));
    titleEl.textContent = s.title[lang];
    descEl.textContent = s.desc[lang];
    kickerEl.textContent = s.kicker[lang];
    renderPoints(pointsEl, s.points[lang]);
    if (lightbox.open && lightboxMode === 'tour') fillLightbox();
  }

  items.forEach((el) => el.addEventListener('click', () => setShot(Number(el.dataset.index))));
  films.forEach((el) => el.addEventListener('click', () => setShot(Number(el.dataset.film))));
  document.getElementById('prev-shot').addEventListener('click', () => setShot(activeShot - 1));
  document.getElementById('next-shot').addEventListener('click', () => setShot(activeShot + 1));
  document.getElementById('zoom-btn').addEventListener('click', () => openLightbox('tour'));

  document.querySelectorAll('[data-goto-shot]').forEach((btn) => {
    btn.addEventListener('click', () => {
      setShot(Number(btn.dataset.gotoShot));
      document.getElementById('tour').scrollIntoView({ behavior: 'smooth' });
    });
  });
  document.querySelectorAll('[data-open-lightbox]').forEach((btn) => {
    btn.addEventListener('click', () => {
      setShot(Number(btn.dataset.openLightbox));
      openLightbox('tour');
    });
  });

  // Intelligence UI gallery
  const groupMap = Object.fromEntries(GROUPS.map(g => [g.key, g]));
  const iuiGroupBadge = document.getElementById('iui-group-badge');
  const iuiCounter = document.getElementById('iui-counter');
  const iuiMainImg = document.getElementById('iui-main-img');
  const iuiKind = document.getElementById('iui-kind');
  const iuiKicker = document.getElementById('iui-kicker');
  const iuiTitle = document.getElementById('iui-title');
  const iuiDesc = document.getElementById('iui-desc');
  const iuiControls = document.getElementById('iui-controls');
  const iuiPromptText = document.getElementById('iui-prompt-text');
  const iuiPoints = document.getElementById('iui-points');
  const iuiTabsEl = document.getElementById('iui-tabs');
  const iuiSublist = document.getElementById('iui-sublist');
  const iuiLabelText = document.getElementById('iui-sublist-label-text');
  const iuiClearFilter = document.getElementById('iui-clear-filter');
  const iuiChips = document.getElementById('iui-group-chips');
  const iuiSearch = document.getElementById('iui-search');
  const iuiSearchClear = document.getElementById('iui-search-clear');
  const iuiEmpty = document.getElementById('iui-empty');
  const iuiEmptyReset = document.getElementById('iui-empty-reset');
  const iuiCopyPromptBtn = document.getElementById('iui-copy-prompt');
  const iuiStage = document.querySelector('.iui-stage');

  let iuiTabIndex = Math.max(0, TABS.findIndex(t => t.key === 'life'));
  let iuiGroupFilter = null;
  let iuiSearchQuery = '';
  let iuiCardIndex = 0;
  let sublistSignature = '';

  function groupLabel(key) {
    const g = groupMap[key];
    return g ? g[lang] : key;
  }

  function matchesIuiQuery(c, q) {
    const g = groupMap[c.group];
    const kindZh = typeof c.kind === 'string' ? c.kind : c.kind.zh;
    const kindEn = typeof c.kind === 'string' ? c.kind : c.kind.en;
    const hay = [
      c.slug, kindZh, kindEn,
      c.title.zh, c.title.en,
      c.desc.zh, c.desc.en,
      c.prompt.zh, c.prompt.en,
      ...(c.controls.zh || []), ...(c.controls.en || []),
      g ? g.zh : '', g ? g.en : ''
    ].join(' ').toLowerCase();
    return hay.includes(q);
  }

  function getVisibleIuiCards() {
    const q = iuiSearchQuery.trim().toLowerCase();
    if (q) return ALL_IUI_CARDS.filter(c => matchesIuiQuery(c, q));
    if (iuiGroupFilter) return ALL_IUI_CARDS.filter(c => c.group === iuiGroupFilter);
    const tk = TABS[iuiTabIndex].key;
    return ALL_IUI_CARDS.filter(c => c.tab === tk);
  }

  function renderIuiTabs() {
    const hasSearch = Boolean(iuiSearchQuery.trim());
    iuiTabsEl.innerHTML = '';
    TABS.forEach((t, i) => {
      const b = document.createElement('button');
      b.type = 'button';
      const isActive = i === iuiTabIndex && !iuiGroupFilter && !hasSearch;
      b.className = 'iui-tab' + (isActive ? ' active' : '');
      b.setAttribute('role', 'tab');
      b.setAttribute('aria-selected', String(isActive));
      b.tabIndex = isActive ? 0 : (i === 0 && (iuiGroupFilter || hasSearch) ? 0 : -1);
      b.textContent = t[lang];
      b.addEventListener('click', () => {
        iuiTabIndex = i;
        iuiGroupFilter = null;
        iuiSearchQuery = '';
        if (iuiSearch) iuiSearch.value = '';
        if (iuiSearchClear) iuiSearchClear.hidden = true;
        iuiCardIndex = 0;
        sublistSignature = '';
        renderIui(true);
      });
      b.addEventListener('keydown', (e) => {
        if (e.key !== 'ArrowLeft' && e.key !== 'ArrowRight') return;
        e.preventDefault();
        const next = (i + (e.key === 'ArrowRight' ? 1 : -1) + TABS.length) % TABS.length;
        iuiTabIndex = next;
        iuiGroupFilter = null;
        iuiSearchQuery = '';
        if (iuiSearch) iuiSearch.value = '';
        if (iuiSearchClear) iuiSearchClear.hidden = true;
        iuiCardIndex = 0;
        sublistSignature = '';
        renderIui(true);
        const btn = iuiTabsEl.children[next];
        if (btn) btn.focus();
      });
      iuiTabsEl.appendChild(b);
    });
  }

  function renderIuiChips() {
    iuiChips.innerHTML = '';
    GROUPS.forEach((g) => {
      const count = ALL_IUI_CARDS.filter(c => c.group === g.key).length;
      const b = document.createElement('button');
      b.type = 'button';
      b.className = 'iui-group-chip' + (iuiGroupFilter === g.key ? ' active' : '');
      if (count === 0) {
        b.disabled = true;
        b.title = lang === 'zh'
          ? '可在 App「设置 → 模型与 AI → ⋮ → 智能卡片 → 查看示例」中体验该组卡片'
          : 'Try this group inside the app: Settings → Models & AI → ⋮ → Intelligence UI → Preview';
      }
      b.setAttribute('aria-pressed', String(iuiGroupFilter === g.key));
      const main = document.createElement('span');
      main.className = 'iui-gc-main';
      const primary = document.createElement('span');
      primary.className = 'iui-gc-zh';
      primary.textContent = lang === 'zh' ? g.zh : g.en;
      const secondary = document.createElement('span');
      secondary.className = 'iui-gc-en';
      secondary.textContent = lang === 'zh' ? g.en : g.key;
      main.append(primary, secondary);
      const badge = document.createElement('span');
      badge.className = 'iui-gc-count';
      badge.textContent = count > 0
        ? `${count} ${lang === 'zh' ? '实拍' : 'shots'}`
        : (lang === 'zh' ? 'App 内置示例' : 'In-app preview');
      b.append(main, badge);
      b.addEventListener('click', () => {
        if (iuiGroupFilter === g.key) {
          iuiGroupFilter = null;
        } else if (count > 0) {
          iuiGroupFilter = g.key;
          iuiSearchQuery = '';
          if (iuiSearch) iuiSearch.value = '';
          if (iuiSearchClear) iuiSearchClear.hidden = true;
          const first = ALL_IUI_CARDS.find(c => c.group === g.key);
          const ti = TABS.findIndex(t => t.key === first.tab);
          if (ti >= 0) iuiTabIndex = ti;
        }
        iuiCardIndex = 0;
        sublistSignature = '';
        renderIui(true);
        if (iuiGroupFilter) {
          const studioTop = document.querySelector('.iui-studio').getBoundingClientRect().top + window.scrollY - 110;
          if (Math.abs(window.scrollY - studioTop) > 500) window.scrollTo({ top: studioTop, behavior: 'smooth' });
        }
      });
      iuiChips.appendChild(b);
    });
  }

  function ensureSublist(list, forceRebuild) {
    const qKey = iuiSearchQuery.trim().toLowerCase();
    const sig = `${lang}|${qKey}|${iuiGroupFilter || TABS[iuiTabIndex].key}|${list.map(c => c.slug).join(',')}`;
    if (!forceRebuild && sig === sublistSignature) {
      Array.from(iuiSublist.children).forEach((el, i) => {
        el.classList.toggle('active', i === iuiCardIndex);
      });
      return;
    }
    sublistSignature = sig;
    iuiSublist.innerHTML = '';
    list.forEach((c, i) => {
      const b = document.createElement('button');
      b.type = 'button';
      b.className = 'iui-sublist-item' + (i === iuiCardIndex ? ' active' : '');
      const th = document.createElement('span');
      th.className = 'iui-sub-thumb';
      const im = document.createElement('img');
      im.src = cardSrc(c);
      im.alt = '';
      im.loading = 'lazy';
      im.decoding = 'async';
      th.appendChild(im);
      const meta = document.createElement('span');
      meta.className = 'iui-sub-meta';
      const st = document.createElement('span');
      st.className = 'iui-sub-title';
      st.textContent = c.title[lang];
      const sk = document.createElement('span');
      sk.className = 'iui-sub-kind';
      sk.textContent = `${groupLabel(c.group)} · ${kindLabel(c)}`;
      meta.append(st, sk);
      b.append(th, meta);
      b.addEventListener('click', () => {
        iuiCardIndex = i;
        ensureSublist(list, false);
        updateIuiDetail(list);
      });
      iuiSublist.appendChild(b);
    });
  }

  function updateIuiDetail(list) {
    const c = list[iuiCardIndex] || list[0];
    if (!c) return;
    iuiGroupBadge.textContent = groupLabel(c.group);
    iuiCounter.textContent = `${iuiCardIndex + 1} / ${list.length}`;
    iuiMainImg.src = cardSrc(c);
    iuiMainImg.alt = c.title[lang];
    iuiKind.textContent = kindLabel(c);
    iuiKicker.textContent = `${groupMap[c.group].en.toUpperCase()} · ${c.slug.toUpperCase()}`;
    iuiTitle.textContent = c.title[lang];
    iuiDesc.textContent = c.desc[lang];
    iuiControls.innerHTML = '';
    for (const tag of c.controls[lang]) {
      const s = document.createElement('span');
      s.textContent = tag;
      iuiControls.appendChild(s);
    }
    iuiPromptText.textContent = c.prompt[lang];
    renderPoints(iuiPoints, c.points[lang]);
  }

  function renderIui(forceRebuild = false) {
    const q = iuiSearchQuery.trim();
    const list = getVisibleIuiCards();
    if (iuiCardIndex >= list.length) iuiCardIndex = 0;
    renderIuiTabs();
    renderIuiChips();

    iuiClearFilter.hidden = !iuiGroupFilter && !q;
    if (q) {
      const zhTxt = `搜索「${q}」：${list.length} 张实拍`;
      const enTxt = `Search "${q}": ${list.length} captures`;
      iuiLabelText.dataset.zh = zhTxt;
      iuiLabelText.dataset.en = enTxt;
      iuiLabelText.textContent = lang === 'zh' ? zhTxt : enTxt;
    } else if (iuiGroupFilter) {
      const g = groupMap[iuiGroupFilter];
      const zhTxt = `分组：${g.zh}（${list.length} 张实拍）`;
      const enTxt = `Group: ${g.en} (${list.length} captures)`;
      iuiLabelText.dataset.zh = zhTxt;
      iuiLabelText.dataset.en = enTxt;
      iuiLabelText.textContent = lang === 'zh' ? zhTxt : enTxt;
    } else {
      const t = TABS[iuiTabIndex];
      const zhTxt = `${t.zh} · ${list.length} 张代表实拍`;
      const enTxt = `${t.en} · ${list.length} captures`;
      iuiLabelText.dataset.zh = zhTxt;
      iuiLabelText.dataset.en = enTxt;
      iuiLabelText.textContent = lang === 'zh' ? zhTxt : enTxt;
    }
    ensureSublist(list, forceRebuild);
    if (iuiEmpty) iuiEmpty.hidden = list.length > 0;
    iuiSublist.hidden = list.length === 0;
    if (list.length > 0) updateIuiDetail(list);
    if (lightbox.open && lightboxMode === 'iui') fillLightbox();
  }

  function stepIui(delta) {
    const list = getVisibleIuiCards();
    if (!list.length) return;
    iuiCardIndex = (iuiCardIndex + delta + list.length) % list.length;
    ensureSublist(list, false);
    updateIuiDetail(list);
    const activeEl = iuiSublist.children[iuiCardIndex];
    if (activeEl) {
      const er = activeEl.getBoundingClientRect();
      const cr = iuiSublist.getBoundingClientRect();
      if (er.top < cr.top || er.bottom > cr.bottom) {
        iuiSublist.scrollTop += (er.top - cr.top) - (cr.height - er.height) / 2;
      }
    }
    if (lightbox.open && lightboxMode === 'iui') fillLightbox();
  }

  document.getElementById('iui-prev').addEventListener('click', () => stepIui(-1));
  document.getElementById('iui-next').addEventListener('click', () => stepIui(1));
  document.getElementById('iui-zoom').addEventListener('click', () => openLightbox('iui'));
  document.getElementById('iui-img-btn').addEventListener('click', () => openLightbox('iui'));
  const resetIuiFilters = () => {
    iuiGroupFilter = null;
    iuiSearchQuery = '';
    if (iuiSearch) iuiSearch.value = '';
    if (iuiSearchClear) iuiSearchClear.hidden = true;
    iuiCardIndex = 0;
    sublistSignature = '';
    renderIui(true);
  };
  iuiClearFilter.addEventListener('click', resetIuiFilters);
  if (iuiEmptyReset) iuiEmptyReset.addEventListener('click', resetIuiFilters);
  if (iuiSearch) {
    iuiSearch.addEventListener('input', () => {
      iuiSearchQuery = iuiSearch.value;
      if (iuiSearchClear) iuiSearchClear.hidden = !iuiSearchQuery.trim();
      iuiCardIndex = 0;
      sublistSignature = '';
      renderIui(true);
    });
  }
  if (iuiSearchClear) {
    iuiSearchClear.addEventListener('click', () => {
      iuiSearchQuery = '';
      if (iuiSearch) { iuiSearch.value = ''; iuiSearch.focus(); }
      iuiSearchClear.hidden = true;
      iuiCardIndex = 0;
      sublistSignature = '';
      renderIui(true);
    });
  }
  if (iuiCopyPromptBtn) {
    iuiCopyPromptBtn.addEventListener('click', async () => {
      const txt = iuiPromptText.textContent.trim();
      if (!txt) return;
      try {
        await navigator.clipboard.writeText(txt);
        iuiCopyPromptBtn.textContent = lang === 'zh' ? '已复制' : 'Copied';
        setTimeout(() => { iuiCopyPromptBtn.textContent = iuiCopyPromptBtn.dataset[lang]; }, 1600);
      } catch {
        const range = document.createRange();
        range.selectNodeContents(iuiPromptText);
        getSelection().removeAllRanges();
        getSelection().addRange(range);
      }
    });
  }
  if (iuiStage) {
    iuiStage.addEventListener('keydown', (e) => {
      if (e.key === 'ArrowLeft') { e.preventDefault(); stepIui(-1); }
      if (e.key === 'ArrowRight') { e.preventDefault(); stepIui(1); }
    });
  }
  const showcaseStage = document.querySelector('.showcase-stage');
  if (showcaseStage) {
    showcaseStage.addEventListener('keydown', (e) => {
      if (e.key === 'ArrowLeft') { e.preventDefault(); setShot(activeShot - 1); }
      if (e.key === 'ArrowRight') { e.preventDefault(); setShot(activeShot + 1); }
    });
  }

  document.querySelectorAll('[data-goto-iui]').forEach((btn) => {
    btn.addEventListener('click', () => {
      const slug = btn.dataset.gotoIui;
      const idxInAll = ALL_IUI_CARDS.findIndex(c => c.slug === slug);
      if (idxInAll >= 0) {
        const target = ALL_IUI_CARDS[idxInAll];
        iuiGroupFilter = null;
        iuiSearchQuery = '';
        if (iuiSearch) iuiSearch.value = '';
        if (iuiSearchClear) iuiSearchClear.hidden = true;
        const ti = TABS.findIndex(t => t.key === target.tab);
        if (ti >= 0) iuiTabIndex = ti;
        const vis = getVisibleIuiCards();
        iuiCardIndex = Math.max(0, vis.findIndex(c => c.slug === slug));
        sublistSignature = '';
        renderIui(true);
      }
      document.getElementById('iui').scrollIntoView({ behavior: 'smooth' });
    });
  });


  // Full verified capture wall (32 real captures across all 19 app groups)
  const wallGrid = document.getElementById('iui-wall-grid');
  const wallSearch = document.getElementById('iui-wall-search');
  const wallGroupSelect = document.getElementById('iui-wall-group');
  const wallCount = document.getElementById('iui-wall-count');
  let wallQuery = '';
  let wallGroup = '';

  function locateWallCardInGallery(c) {
    iuiGroupFilter = c.group;
    iuiSearchQuery = '';
    if (iuiSearch) iuiSearch.value = '';
    if (iuiSearchClear) iuiSearchClear.hidden = true;
    const ti = TABS.findIndex(t => t.key === c.tab);
    if (ti >= 0) iuiTabIndex = ti;
    const list = getVisibleIuiCards();
    iuiCardIndex = Math.max(0, list.findIndex(x => x.slug === c.slug));
    sublistSignature = '';
    renderIui(true);
  }

  function scrollToStudio() {
    const studio = document.querySelector('.iui-studio');
    if (studio) studio.scrollIntoView({ behavior: 'smooth', block: 'start' });
  }

  function renderWall() {
    if (!wallGrid) return;
    wallSearch.placeholder = lang === 'zh' ? '搜索标题、功能或控件，例如 SUM、咖啡、核对…' : 'Search title, feature or control, e.g. SUM, coffee, diff…';
    wallSearch.setAttribute('aria-label', lang === 'zh' ? '搜索 Intelligence UI 实拍卡片' : 'Search Intelligence UI captures');
    wallGroupSelect.setAttribute('aria-label', lang === 'zh' ? '按分组筛选实拍卡片' : 'Filter captures by group');

    const prevGroup = wallGroup;
    wallGroupSelect.innerHTML = '';
    const allOpt = document.createElement('option');
    allOpt.value = '';
    allOpt.textContent = lang === 'zh' ? `全部分组（${GROUPS.length}）` : `All groups (${GROUPS.length})`;
    wallGroupSelect.appendChild(allOpt);
    GROUPS.forEach((g) => {
      const count = ALL_IUI_CARDS.filter(c => c.group === g.key).length;
      const opt = document.createElement('option');
      opt.value = g.key;
      opt.textContent = `${groupLabel(g.key)} (${count})`;
      wallGroupSelect.appendChild(opt);
    });
    wallGroupSelect.value = prevGroup;

    const q = wallQuery.trim().toLowerCase();
    const filtered = ALL_IUI_CARDS.filter((c) => {
      if (wallGroup && c.group !== wallGroup) return false;
      if (!q) return true;
      const kZh = typeof c.kind === 'string' ? c.kind : c.kind.zh;
      const kEn = typeof c.kind === 'string' ? c.kind : c.kind.en;
      const hay = [c.title.zh, c.title.en, kZh, kEn, c.desc.zh, c.desc.en, groupLabel(c.group), groupMap[c.group].zh, groupMap[c.group].en, ...c.controls.zh, ...c.controls.en].join(' ').toLowerCase();
      return hay.includes(q);
    });

    const covered = new Set(filtered.map(c => c.group)).size;
    wallCount.textContent = lang === 'zh'
      ? `共 ${filtered.length} 张实拍 · 覆盖 ${covered}/19 个分组`
      : `${filtered.length} real captures · covering ${covered}/19 groups`;

    wallGrid.innerHTML = '';
    if (!filtered.length) {
      const empty = document.createElement('div');
      empty.className = 'iui-wall-empty';
      const p = document.createElement('p');
      p.textContent = lang === 'zh' ? '没有找到匹配的实拍卡片，换个关键词试试。' : 'No matching captures. Try another keyword.';
      const reset = document.createElement('button');
      reset.type = 'button';
      reset.className = 'iui-wall-btn iui-wall-btn-primary';
      reset.textContent = lang === 'zh' ? '清除筛选条件' : 'Reset filters';
      reset.addEventListener('click', () => {
        wallQuery = '';
        wallGroup = '';
        wallSearch.value = '';
        renderWall();
      });
      empty.append(p, reset);
      wallGrid.appendChild(empty);
      return;
    }

    filtered.forEach((c) => {
      const card = document.createElement('article');
      card.className = 'iui-wall-card';
      card.dataset.slug = c.slug;

      const media = document.createElement('button');
      media.type = 'button';
      media.className = 'iui-wall-media';
      media.setAttribute('aria-label', (lang === 'zh' ? '放大 ' : 'Enlarge ') + c.title[lang]);
      const img = document.createElement('img');
      img.src = cardSrc(c);
      img.alt = c.title[lang];
      img.loading = 'lazy';
      img.decoding = 'async';
      media.appendChild(img);
      media.addEventListener('click', () => {
        locateWallCardInGallery(c);
        openLightbox('iui');
      });

      const body = document.createElement('div');
      body.className = 'iui-wall-body';
      const badges = document.createElement('div');
      badges.className = 'iui-wall-badges';
      const gb = document.createElement('span');
      gb.className = 'iui-wall-group-badge';
      gb.textContent = groupLabel(c.group);
      const kb = document.createElement('span');
      kb.className = 'iui-wall-kind';
      kb.textContent = kindLabel(c);
      badges.append(gb, kb);

      const h4 = document.createElement('h4');
      h4.textContent = c.title[lang];
      const desc = document.createElement('p');
      desc.className = 'iui-wall-desc';
      desc.textContent = c.desc[lang];

      const tags = document.createElement('div');
      tags.className = 'iui-wall-tags';
      c.controls[lang].slice(0, 3).forEach((t) => {
        const s = document.createElement('span');
        s.textContent = t;
        tags.appendChild(s);
      });

      const actions = document.createElement('div');
      actions.className = 'iui-wall-actions';
      const openGallery = document.createElement('button');
      openGallery.type = 'button';
      openGallery.className = 'iui-wall-btn iui-wall-btn-primary iui-wall-view';
      openGallery.textContent = lang === 'zh' ? '在画廊中查看 →' : 'View in gallery →';
      openGallery.addEventListener('click', () => {
        locateWallCardInGallery(c);
        scrollToStudio();
      });

      const zoom = document.createElement('button');
      zoom.type = 'button';
      zoom.className = 'iui-wall-btn iui-wall-btn-ghost iui-wall-zoom';
      zoom.textContent = lang === 'zh' ? '放大' : 'Enlarge';
      zoom.addEventListener('click', () => {
        locateWallCardInGallery(c);
        openLightbox('iui');
      });

      actions.append(openGallery, zoom);
      body.append(badges, h4, desc, tags, actions);
      card.append(media, body);
      wallGrid.appendChild(card);
    });
  }

  wallSearch.addEventListener('input', () => {
    wallQuery = wallSearch.value;
    renderWall();
  });
  wallGroupSelect.addEventListener('change', () => {
    wallGroup = wallGroupSelect.value;
    renderWall();
  });


  // Swipe helper for stages and lightbox
  function bindSwipe(el, onStep) {
    if (!el) return;
    let startX = 0;
    let startY = 0;
    let tracking = false;
    el.addEventListener('touchstart', (e) => {
      if (e.touches.length !== 1) return;
      startX = e.touches[0].clientX;
      startY = e.touches[0].clientY;
      tracking = true;
    }, { passive: true });
    el.addEventListener('touchend', (e) => {
      if (!tracking || e.changedTouches.length !== 1) return;
      tracking = false;
      const dx = e.changedTouches[0].clientX - startX;
      const dy = e.changedTouches[0].clientY - startY;
      if (Math.abs(dx) >= 48 && Math.abs(dx) > Math.abs(dy) * 1.3) {
        onStep(dx < 0 ? 1 : -1);
      }
    }, { passive: true });
  }

  // Lightbox shared handlers
  function lbStep(delta) {
    if (lightboxMode === 'iui') stepIui(delta);
    else setShot(activeShot + delta);
  }
  document.getElementById('lightbox-close').addEventListener('click', () => lightbox.close());
  document.getElementById('lb-prev').addEventListener('click', () => lbStep(-1));
  document.getElementById('lb-next').addEventListener('click', () => lbStep(1));
  lightbox.addEventListener('close', () => { lightbox.returnValue = ''; });
  // Fallback for browsers without <dialog closedby="any">
  if (!('closedBy' in HTMLDialogElement.prototype)) {
    const outside = (e) => {
      const r = lightbox.getBoundingClientRect();
      return e.clientX < r.left || e.clientX > r.right || e.clientY < r.top || e.clientY > r.bottom;
    };
    let pressedOutside = false;
    lightbox.addEventListener('pointerdown', (e) => { pressedOutside = outside(e); });
    lightbox.addEventListener('pointerup', (e) => { if (pressedOutside && outside(e)) lightbox.close(); });
  }
  lightbox.addEventListener('keydown', (e) => {
    if (e.key === 'ArrowLeft') { e.preventDefault(); lbStep(-1); }
    if (e.key === 'ArrowRight') { e.preventDefault(); lbStep(1); }
  });
  bindSwipe(lightboxCard, lbStep);
  bindSwipe(document.getElementById('iui-img-btn'), stepIui);
  bindSwipe(document.getElementById('zoom-btn'), (d) => setShot(activeShot + d));

  // Capability Matrix search & area filter
  const capGroups = Array.from(document.querySelectorAll('.cap-group'));
  const capItemsAll = capGroups.map((g, idx) => ({
    el: g,
    idx,
    heading: g.querySelector('h4'),
    items: Array.from(g.querySelectorAll('li')).map((li) => {
      const strong = li.querySelector('strong');
      const desc = li.querySelector('span');
      const text = [
        strong ? strong.dataset.zh || strong.textContent : '',
        strong ? strong.dataset.en || '' : '',
        desc ? desc.dataset.zh || desc.textContent : '',
        desc ? desc.dataset.en || '' : '',
        g.querySelector('h4')?.dataset.zh || '',
        g.querySelector('h4')?.dataset.en || '',
      ].join(' ').toLowerCase();
      return { li, text };
    })
  }));
  const capTotal = capItemsAll.reduce((sum, g) => sum + g.items.length, 0);
  const capPillsEl = document.getElementById('cap-pills');
  const capSearch = document.getElementById('cap-search');
  const capSearchClear = document.getElementById('cap-search-clear');
  const capMatchCount = document.getElementById('cap-match-count');
  const capEmpty = document.getElementById('cap-empty');
  const capEmptyReset = document.getElementById('cap-empty-reset');
  const capAreaNames = [
    { zh: '回答与 UI', en: 'Answers & UI' },
    { zh: '对话组织', en: 'Conversation' },
    { zh: '主动与任务', en: 'Proactive' },
    { zh: '办公与生活', en: 'Office & life' },
    { zh: '手机 × Mac', en: 'Phone × Mac' },
    { zh: '模型与本地', en: 'Models' },
    { zh: '终端与自动化', en: 'Terminal' },
    { zh: '学习与科学', en: 'Learning' },
    { zh: '隐私与外观', en: 'Privacy & look' },
  ];
  let activeCapArea = -1;
  let capQuery = '';

  function renderCapPills() {
    if (!capPillsEl) return;
    capPillsEl.innerHTML = '';
    const allBtn = document.createElement('button');
    allBtn.type = 'button';
    allBtn.className = 'cap-pill' + (activeCapArea === -1 ? ' active' : '');
    allBtn.setAttribute('aria-pressed', String(activeCapArea === -1));
    allBtn.textContent = lang === 'zh' ? `全部 (${capTotal})` : `All (${capTotal})`;
    allBtn.addEventListener('click', () => { activeCapArea = -1; applyCapFilter(); });
    capPillsEl.appendChild(allBtn);

    capItemsAll.forEach((g, i) => {
      const b = document.createElement('button');
      b.type = 'button';
      b.className = 'cap-pill' + (activeCapArea === i ? ' active' : '');
      b.setAttribute('aria-pressed', String(activeCapArea === i));
      const label = capAreaNames[i] ? capAreaNames[i][lang] : (g.heading?.dataset[lang] || '');
      b.textContent = `${label} (${g.items.length})`;
      b.addEventListener('click', () => {
        activeCapArea = activeCapArea === i ? -1 : i;
        applyCapFilter();
      });
      capPillsEl.appendChild(b);
    });
  }

  function applyCapFilter() {
    const q = capQuery.trim().toLowerCase();
    let matched = 0;
    capItemsAll.forEach((g) => {
      const areaOk = activeCapArea === -1 || activeCapArea === g.idx;
      let groupHits = 0;
      g.items.forEach(({ li, text }) => {
        const hit = areaOk && (!q || text.includes(q));
        li.hidden = !hit;
        if (hit) groupHits++;
      });
      g.el.hidden = groupHits === 0;
      matched += groupHits;
    });
    if (capMatchCount) capMatchCount.textContent = `${matched} / ${capTotal}`;
    if (capEmpty) capEmpty.hidden = matched > 0;
    if (capSearchClear) capSearchClear.hidden = !q;
    renderCapPills();
  }

  if (capSearch) {
    capSearch.addEventListener('input', () => {
      capQuery = capSearch.value;
      applyCapFilter();
    });
  }
  const resetCapFilter = () => {
    activeCapArea = -1;
    capQuery = '';
    if (capSearch) capSearch.value = '';
    applyCapFilter();
  };
  if (capSearchClear) capSearchClear.addEventListener('click', () => { capQuery = ''; if (capSearch) { capSearch.value = ''; capSearch.focus(); } applyCapFilter(); });
  if (capEmptyReset) capEmptyReset.addEventListener('click', resetCapFilter);

  // Mobile navigation drawer
  function setMobileNav(open) {
    if (!navToggle || !mobileNav) return;
    navToggle.setAttribute('aria-expanded', String(open));
    navToggle.setAttribute('aria-label', open
      ? (lang === 'zh' ? '关闭导航菜单' : 'Close navigation menu')
      : (lang === 'zh' ? '打开导航菜单' : 'Open navigation menu'));
    mobileNav.hidden = !open;
  }
  if (navToggle && mobileNav) {
    navToggle.addEventListener('click', () => setMobileNav(mobileNav.hidden));
    mobileNav.querySelectorAll('a').forEach((a) => a.addEventListener('click', () => setMobileNav(false)));
    document.addEventListener('keydown', (e) => { if (e.key === 'Escape' && !mobileNav.hidden) { setMobileNav(false); navToggle.focus(); } });
    document.addEventListener('click', (e) => { if (!mobileNav.hidden && header && !header.contains(e.target)) setMobileNav(false); });
    const desktopMQ = window.matchMedia('(min-width: 981px)');
    desktopMQ.addEventListener?.('change', (e) => { if (e.matches) setMobileNav(false); });
  }

  // Header elevation, back-to-top, and scroll-spy via IntersectionObserver
  const topSentinel = document.getElementById('top-sentinel');
  if (topSentinel && header && 'IntersectionObserver' in window) {
    new IntersectionObserver(([entry]) => {
      header.classList.toggle('scrolled', !entry.isIntersecting);
    }, { threshold: 0 }).observe(topSentinel);
  }
  const heroSection = document.querySelector('.hero');
  if (heroSection && backTopBtn && 'IntersectionObserver' in window) {
    new IntersectionObserver(([entry]) => {
      backTopBtn.hidden = entry.isIntersecting;
    }, { threshold: 0.08 }).observe(heroSection);
    backTopBtn.addEventListener('click', () => window.scrollTo({ top: 0, behavior: 'smooth' }));
  }
  const navLinksAll = Array.from(document.querySelectorAll('.desktop-nav a[href^="#"], .mobile-nav a[href^="#"]'));
  const sections = ['iui', 'tour', 'features', 'start', 'open'].map((id) => document.getElementById(id)).filter(Boolean);
  if (sections.length && 'IntersectionObserver' in window) {
    const visibleMap = new Map();
    const spy = new IntersectionObserver((entries) => {
      for (const e of entries) visibleMap.set(e.target.id, e.isIntersecting ? e.boundingClientRect.top : Number.POSITIVE_INFINITY);
      let bestId = '';
      let bestDist = Number.POSITIVE_INFINITY;
      for (const [id, top] of visibleMap.entries()) {
        if (top === Number.POSITIVE_INFINITY) continue;
        const dist = Math.abs(top - 120);
        if (dist < bestDist) { bestDist = dist; bestId = id; }
      }
      navLinksAll.forEach((a) => {
        if (bestId && a.getAttribute('href') === `#${bestId}`) a.setAttribute('aria-current', 'location');
        else a.removeAttribute('aria-current');
      });
    }, { rootMargin: '-18% 0px -55% 0px', threshold: [0, 0.25] });
    sections.forEach((s) => spy.observe(s));
  }

  function applyLang() {
    html.lang = lang === 'zh' ? 'zh-CN' : 'en';
    for (const item of document.querySelectorAll('[data-zh][data-en]')) {
      item.textContent = item.dataset[lang];
    }
    for (const inp of document.querySelectorAll('[data-zh-placeholder][data-en-placeholder]')) {
      inp.placeholder = lang === 'zh' ? inp.dataset.zhPlaceholder : inp.dataset.enPlaceholder;
    }
    for (const el of document.querySelectorAll('[data-zh-src][data-en-src]')) {
      el.setAttribute('src', lang === 'zh' ? el.dataset.zhSrc : el.dataset.enSrc);
    }
    for (const el of document.querySelectorAll('[data-zh-alt][data-en-alt]')) {
      el.setAttribute('alt', lang === 'zh' ? el.dataset.zhAlt : el.dataset.enAlt);
    }
    for (const el of document.querySelectorAll('[data-zh-aria][data-en-aria]')) {
      el.setAttribute('aria-label', lang === 'zh' ? el.dataset.zhAria : el.dataset.enAria);
    }
    langBtn.textContent = lang === 'zh' ? 'EN' : '中文';
    langBtn.setAttribute('aria-label', lang === 'zh' ? 'Switch to English' : '切换至中文');
    if (backTopBtn) backTopBtn.setAttribute('aria-label', lang === 'zh' ? '返回顶部' : 'Back to top');
    if (navToggle && mobileNav) {
      setMobileNav(!mobileNav.hidden);
    }
    const pageTitle = lang === 'zh' ? 'Moze — 你的个人全能助理。' : 'Moze — Your personal all-in-one AI.';
    document.title = pageTitle;
    const ogTitle = document.querySelector('meta[property="og:title"]');
    if (ogTitle) ogTitle.content = pageTitle;
    const metaDesc = document.querySelector('meta[name="description"]');
    if (metaDesc) metaDesc.content = lang === 'zh'
      ? 'Moze Community — 面向 Android 与 macOS 的开源个人全能助理。Intelligence UI 智能回答、多助手与任务自动化、手机与 Mac 跨端协同，模型由你自选。'
      : 'Moze Community — Open-source personal all-in-one AI assistant for Android and macOS. Intelligence UI, multi-assistant tasks, phone-to-Mac handoff, and models you choose.';
    const ogDesc = document.querySelector('meta[property="og:description"]');
    if (ogDesc) ogDesc.content = lang === 'zh'
      ? '面向 Android 与 macOS 的开源个人全能助理。Intelligence UI 智能回答、跨端协同，模型由你自选。'
      : 'Open-source personal AI assistant for Android and macOS. Intelligence UI, multi-device collaboration, and models you choose.';
    sublistSignature = '';
    applyTheme();
    setShot(activeShot);
    renderIui(true);
    renderWall();
    applyCapFilter();
    if (lightbox.open) fillLightbox();
  }

  function getResolvedTheme() {
    return themeOverride || getSystemTheme();
  }

  function applyTheme() {
    const resolved = getResolvedTheme();
    html.dataset.theme = resolved;
    if (colorSchemeMeta) colorSchemeMeta.content = themeOverride || 'light dark';
    themeBtn.setAttribute('aria-pressed', String(resolved === 'dark'));
    themeBtn.setAttribute('aria-label', resolved === 'dark'
      ? (lang === 'zh' ? '切换到浅色模式' : 'Switch to light theme')
      : (lang === 'zh' ? '切换到深色模式' : 'Switch to dark theme'));
    if (themeColorMeta) themeColorMeta.content = resolved === 'dark' ? '#070c14' : '#f4f7fc';
  }

  langBtn.addEventListener('click', () => {
    lang = lang === 'zh' ? 'en' : 'zh';
    write('lang', lang);
    applyLang();
  });

  // Two-state system-aware toggle: revert to system (remove override) when target matches OS
  themeBtn.addEventListener('click', () => {
    const target = getResolvedTheme() === 'dark' ? 'light' : 'dark';
    if (target === getSystemTheme()) {
      themeOverride = null;
      removeKey('theme');
    } else {
      themeOverride = target;
      write('theme', target);
    }
    applyTheme();
  });

  sysDarkQuery.addEventListener?.('change', () => {
    if (!themeOverride) applyTheme();
  });

  window.addEventListener('storage', (e) => {
    if (e.key === 'moze-theme') {
      themeOverride = (e.newValue === 'light' || e.newValue === 'dark') ? e.newValue : null;
      applyTheme();
    } else if (e.key === 'moze-lang' && (e.newValue === 'zh' || e.newValue === 'en')) {
      lang = e.newValue;
      applyLang();
    }
  });

  const commandLines = 'git clone https://github.com/zhouyukun0506-sudo/Moze.git\ncd Moze\npython3 -B tools/bootstrap-public-inputs.py\nmake check';
  copyBtn.addEventListener('click', async () => {
    try {
      await navigator.clipboard.writeText(commandLines);
      copyBtn.textContent = lang === 'zh' ? '已复制' : 'Copied';
      statusEl.textContent = copyBtn.textContent;
      setTimeout(() => { copyBtn.textContent = copyBtn.dataset[lang]; }, 1800);
    } catch {
      const range = document.createRange();
      range.selectNodeContents(document.getElementById('commands'));
      getSelection().removeAllRanges();
      getSelection().addRange(range);
      statusEl.textContent = lang === 'zh' ? '已选中命令，请手动复制' : 'Commands selected; copy manually';
    }
  });

  applyTheme();
  applyLang();
})();
