(() => {
  const html = document.documentElement;
  const langBtn = document.getElementById('lang');
  const themeBtn = document.getElementById('theme');
  const copyBtn = document.getElementById('copy');
  const statusEl = document.getElementById('copy-status');

  const read = (k) => { try { return localStorage.getItem('moze-' + k); } catch { return null; } };
  const write = (k, v) => { try { localStorage.setItem('moze-' + k, v); } catch {} };

  let lang = read('lang') || (navigator.language.toLowerCase().startsWith('zh') ? 'zh' : 'en');
  let theme = html.dataset.theme || 'dark';

  const shots = [
    {
      src: 'assets/screenshots/chat-code.webp',
      alt: 'Moze Code Reviewer chat with Dart code block on Android',
      model: 'Code Reviewer · qwen3.5-coder:14b',
      kicker: { zh: 'SCENE 01 · CODE REVIEW', en: 'SCENE 01 · CODE REVIEW' },
      title: { zh: '代码审查与富文本对话', en: 'Code review & rich chat' },
      desc: {
        zh: '为不同助手绑定专属模型。对话支持 Markdown 有序列表、行内代码与带语言标识的代码块，长回复结构清晰。',
        en: 'Bind a dedicated model to each assistant. Replies render ordered lists, inline code and labelled code blocks cleanly.'
      },
      points: {
        zh: ['助手独立绑定 qwen3.5-coder:14b 模型', 'Markdown 列表与行内代码高亮', 'Dart 代码块自带复制按钮'],
        en: ['Assistant bound to qwen3.5-coder:14b', 'Markdown lists and inline code styling', 'Dart code block with one-tap copy']
      }
    },
    {
      src: 'assets/screenshots/chat-table.webp',
      alt: 'Moze Release Copilot reply with a Markdown table and inline code',
      model: 'Release Copilot · qwen3.5-coder:14b',
      kicker: { zh: 'SCENE 02 · STRUCTURED OUTPUT', en: 'SCENE 02 · STRUCTURED OUTPUT' },
      title: { zh: 'Markdown 表格与检查清单', en: 'Markdown tables & checklists' },
      desc: {
        zh: '结构化信息直接以表格呈现，行内命令与路径清晰标注，回复下方可一键复制、追问或展开更多操作。',
        en: 'Structured answers render as clean tables with highlighted inline commands and quick copy, reply and more actions.'
      },
      points: {
        zh: ['原生渲染多列表格与状态列', '命令与文件路径行内代码样式', '消息级复制、回复与更多操作'],
        en: ['Native multi-column table rendering', 'Inline code for commands and file paths', 'Per-message copy, reply and more actions']
      }
    },
    {
      src: 'assets/screenshots/assistants-home.webp',
      alt: 'Moze home screen with multiple assistants and recent conversations',
      model: '3 assistants · 3 recent threads',
      kicker: { zh: 'SCENE 03 · MULTI-ASSISTANT HOME', en: 'SCENE 03 · MULTI-ASSISTANT HOME' },
      title: { zh: '多助手首页与一键续聊', en: 'Multi-assistant home & resume' },
      desc: {
        zh: '不同职责的助手并排管理，顶部 Continue 卡片和最近会话列表让你随时回到上次的工作现场。',
        en: 'Manage assistants side by side and jump back into your latest thread from the Continue card or recents list.'
      },
      points: {
        zh: ['任务中心、项目与助手入口集中', '按 Bots 或 Recent 快速筛选', '最近会话显示对应助手与摘要'],
        en: ['Task center, Projects and Assistant shortcuts', 'Filter by Bots or Recent', 'Recent threads show their assistant and summary']
      }
    },
    {
      src: 'assets/screenshots/models-local.webp',
      alt: 'Moze Models and AI page with local Ollama provider models',
      model: 'Local Lab (Ollama) · 3 local models',
      kicker: { zh: 'SCENE 04 · LOCAL PROVIDERS', en: 'SCENE 04 · LOCAL PROVIDERS' },
      title: { zh: '模型与本地提供商管理', en: 'Models & local providers' },
      desc: {
        zh: '集中管理工作区默认模型、可用模型与收藏夹。可连接本地 Ollama 兼容服务，也支持已登录模型源或手动安装的 CLI。',
        en: 'Set a workspace default model, browse available or favorite models, connect Ollama-compatible endpoints, signed-in services or CLIs.'
      },
      points: {
        zh: ['工作区默认模型一键切换', 'Available / Favorites / Recent / CLI 筛选', '本地 Ollama 模型列表直接读取'],
        en: ['One-tap workspace default model', 'Filter by Available, Favorites, Recent or CLI', 'Local Ollama model catalog']
      }
    },
    {
      src: 'assets/screenshots/activity-tasks.webp',
      alt: 'Moze AI task center showing completed tasks filtered by Done',
      model: 'Activity · AI tasks',
      kicker: { zh: 'SCENE 05 · TASK TRACKING', en: 'SCENE 05 · TASK TRACKING' },
      title: { zh: 'AI 任务中心与状态追踪', en: 'AI task center & run tracking' },
      desc: {
        zh: '所有助手的执行记录汇总在任务中心，按状态筛选并标明执行助手与所用模型，完成结果可追溯。',
        en: 'Track every run across assistants in one place, filter by state, and see which assistant and model handled it.'
      },
      points: {
        zh: ['Needs you / Running / Review / Done 分类', '每条任务显示执行助手与模型', '支持按关键词与历史记录检索'],
        en: ['Needs you, Running, Review and Done tabs', 'Assistant and model shown on each row', 'Keyword search and run history']
      }
    },
    {
      src: 'assets/screenshots/devices-tools.webp',
      alt: 'Moze Devices page with Mac pairing and workspace tools',
      model: 'Devices · Engines · Tools',
      kicker: { zh: 'SCENE 06 · DEVICES & TOOLS', en: 'SCENE 06 · DEVICES & TOOLS' },
      title: { zh: '设备配对与工作台工具', en: 'Devices, pairing & tools' },
      desc: {
        zh: '扫码或 Wi-Fi 查找 Mac 并通过 TLS 配对，同时管理本机运行引擎与 Boards、Files、Tasks 等工作台工具入口。',
        en: 'Pair your Mac over QR or Wi-Fi discovery with TLS, manage local engines, and open workspace tools in one place.'
      },
      points: {
        zh: ['二维码或局域网发现配对 Mac', '本机引擎运行状态实时显示', '内置工作台工具统一入口'],
        en: ['Pair Mac via QR code or Wi-Fi discovery', 'Live local engine status', 'Unified entry to workspace tools']
      }
    }
  ];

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

  function renderDetail() {
    const s = shots[activeShot];
    titleEl.textContent = s.title[lang];
    descEl.textContent = s.desc[lang];
    kickerEl.textContent = s.kicker[lang];
    pointsEl.innerHTML = '';
    for (const p of s.points[lang]) {
      const li = document.createElement('li');
      li.textContent = p;
      pointsEl.appendChild(li);
    }
  }

  function setShot(index) {
    activeShot = (index + shots.length) % shots.length;
    const s = shots[activeShot];
    tourImg.src = s.src;
    tourImg.alt = s.alt;
    modelEl.textContent = s.model;
    counter.textContent = `${activeShot + 1} / ${shots.length}`;
    items.forEach((el, i) => {
      el.classList.toggle('active', i === activeShot);
      el.setAttribute('aria-pressed', String(i === activeShot));
    });
    films.forEach((el, i) => el.classList.toggle('active', i === activeShot));
    renderDetail();
    if (lightbox.open) fillLightbox();
  }

  function fillLightbox() {
    const s = shots[activeShot];
    lightboxImg.src = s.src;
    lightboxImg.alt = s.alt;
    lightboxTitle.textContent = `${s.title[lang]} — ${s.model}`;
  }

  const lightbox = document.getElementById('lightbox');
  const lightboxImg = document.getElementById('lightbox-img');
  const lightboxTitle = document.getElementById('lightbox-title');

  function openLightbox() {
    fillLightbox();
    if (typeof lightbox.showModal === 'function') lightbox.showModal();
  }

  items.forEach((el) => el.addEventListener('click', () => setShot(Number(el.dataset.index))));
  films.forEach((el) => el.addEventListener('click', () => setShot(Number(el.dataset.film))));
  document.getElementById('prev-shot').addEventListener('click', () => setShot(activeShot - 1));
  document.getElementById('next-shot').addEventListener('click', () => setShot(activeShot + 1));

  document.querySelectorAll('[data-goto-shot]').forEach((btn) => {
    btn.addEventListener('click', () => {
      setShot(Number(btn.dataset.gotoShot));
      document.getElementById('tour').scrollIntoView({ behavior: 'smooth' });
    });
  });
  document.querySelectorAll('[data-open-lightbox]').forEach((btn) => {
    btn.addEventListener('click', () => {
      setShot(Number(btn.dataset.openLightbox));
      openLightbox();
    });
  });

  document.getElementById('zoom-btn').addEventListener('click', openLightbox);
  document.getElementById('lightbox-close').addEventListener('click', () => lightbox.close());
  document.getElementById('lb-prev').addEventListener('click', () => setShot(activeShot - 1));
  document.getElementById('lb-next').addEventListener('click', () => setShot(activeShot + 1));
  lightbox.addEventListener('click', (e) => { if (e.target === lightbox) lightbox.close(); });
  lightbox.addEventListener('keydown', (e) => {
    if (e.key === 'ArrowLeft') { e.preventDefault(); setShot(activeShot - 1); }
    if (e.key === 'ArrowRight') { e.preventDefault(); setShot(activeShot + 1); }
  });

  function applyLang() {
    html.lang = lang === 'zh' ? 'zh-CN' : 'en';
    for (const item of document.querySelectorAll('[data-zh][data-en]')) {
      item.textContent = item.dataset[lang];
    }
    langBtn.textContent = lang === 'zh' ? 'EN' : '中文';
    langBtn.setAttribute('aria-label', lang === 'zh' ? 'Switch to English' : '切换至中文');
    document.title = lang === 'zh' ? 'Moze — 你的 AI，你的工作空间。' : 'Moze — Your AI. Your workspace.';
    renderDetail();
    if (lightbox.open) fillLightbox();
  }

  function applyTheme() {
    html.dataset.theme = theme;
    themeBtn.setAttribute('aria-pressed', String(theme === 'dark'));
    const meta = document.querySelector('meta[name="theme-color"]');
    if (meta) meta.content = theme === 'dark' ? '#070c14' : '#f4f7fc';
  }

  langBtn.addEventListener('click', () => {
    lang = lang === 'zh' ? 'en' : 'zh';
    write('lang', lang);
    applyLang();
  });

  themeBtn.addEventListener('click', () => {
    theme = theme === 'dark' ? 'light' : 'dark';
    write('theme', theme);
    applyTheme();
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

  applyLang();
  applyTheme();
  setShot(0);
})();
