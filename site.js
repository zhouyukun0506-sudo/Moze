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
      alt: 'Moze assistant chat with structured reply and code block on Android',
      tag: { zh: '对话 · 方案与代码', en: 'Chat · Code' },
      kicker: { zh: 'SCENE 01 · CONVERSATION', en: 'SCENE 01 · CONVERSATION' },
      title: { zh: '问方案、改东西、写代码，都在一段对话里', en: 'Plans, edits and code in one thread' },
      desc: {
        zh: '从日常问题到具体任务都可以直接交代给助手。截图展示技术问答场景：步骤列表清晰，代码块带语言标识与一键复制，长回复读起来不费劲。',
        en: 'Hand everyday questions or concrete tasks to your assistant. Shown here in a technical Q&A: clear step lists, labelled code blocks with one-tap copy, and readable long replies.'
      },
      points: {
        zh: ['自然语言交代任务，不必先选工具', '步骤、参数与命令分段清晰呈现', '代码块支持一键复制（截图助手名为演示数据）'],
        en: ['Delegate tasks in plain language', 'Steps, parameters and commands clearly laid out', 'One-tap code copy (assistant name in screenshot is demo data)']
      }
    },
    {
      src: 'assets/screenshots/chat-table.webp',
      alt: 'Moze assistant reply with a structured comparison table',
      tag: { zh: '比选 · 清单与核对', en: 'Compare · Lists' },
      kicker: { zh: 'SCENE 02 · INTELLIGENCE UI', en: 'SCENE 02 · INTELLIGENCE UI' },
      title: { zh: '复杂信息直接整理成能看懂的表', en: 'Complex info, structured for you' },
      desc: {
        zh: '方案对比、核对清单不用再从大段文字里扒。除截图展示的表格外，Intelligence UI 还支持行程、预算、比选卡片、改稿对照与解题步骤等结构化呈现。',
        en: 'Compare options and review checklists without digging through walls of text. Beyond the table shown here, Intelligence UI renders itineraries, budgets, comparison cards, revision diffs and step-by-step solutions.'
      },
      points: {
        zh: ['截图展示多列对比表与状态标注', 'Intelligence UI 覆盖行程、预算、清单、比选等卡片', '连续阅读优先，减少来回点按'],
        en: ['Screenshot shows a multi-column comparison table', 'Intelligence UI cards for trips, budgets, lists and comparisons', 'Built for continuous reading with fewer taps']
      }
    },
    {
      src: 'assets/screenshots/assistants-home.webp',
      alt: 'Moze home screen with multiple assistants and recent conversations',
      tag: { zh: '多助手 · 随叫随到', en: 'Assistants' },
      kicker: { zh: 'SCENE 03 · MULTI-ASSISTANT HOME', en: 'SCENE 03 · MULTI-ASSISTANT HOME' },
      title: { zh: '不同的事交给不同的助手，上下文不串', en: 'Separate assistants, uncluttered context' },
      desc: {
        zh: '生活安排、学习辅导、资料调研或项目推进，可以交给各自专注的助手。首页的 Continue 与最近会话让你回到上次的进度。',
        en: 'Give daily plans, study, research or projects their own focused assistants. Jump back into recent context from the Continue card or recents list.'
      },
      points: {
        zh: ['任务中心、项目与助手入口集中', '按助手或最近会话快速筛选', '会话列表标明助手归属与内容摘要'],
        en: ['Tasks, Projects and Assistants grouped on home', 'Filter by Bots or Recent', 'Threads show owning assistant and summary']
      }
    },
    {
      src: 'assets/screenshots/models-local.webp',
      alt: 'Moze Models and AI page with local Ollama provider models',
      tag: { zh: '模型 · 云端与本地', en: 'Models' },
      kicker: { zh: 'SCENE 04 · MODEL CHOICE', en: 'SCENE 04 · MODEL CHOICE' },
      title: { zh: '云端服务或本地模型，按任务自由挑', en: 'Cloud or local models, your pick' },
      desc: {
        zh: '你可以连接云端模型服务、本地 Ollama 等兼容接口或已登录的模型来源，并按助手挑选合适的模型。截图中的本地模型名为演示数据。',
        en: 'Connect cloud providers, local Ollama-compatible endpoints or services you sign into, and choose suitable models per assistant. Model names shown are demo data.'
      },
      points: {
        zh: ['工作区默认模型一键切换', '按可用、收藏、最近使用或来源筛选', '本地兼容服务模型列表直接读取'],
        en: ['One-tap workspace default model', 'Filter by Available, Favorites, Recent or source', 'Reads model catalogs from local endpoints']
      }
    },
    {
      src: 'assets/screenshots/activity-tasks.webp',
      alt: 'Moze AI task center showing completed tasks filtered by Done',
      tag: { zh: '任务 · 进度可查', en: 'Tasks' },
      kicker: { zh: 'SCENE 05 · TASKS & FOLLOW-UP', en: 'SCENE 05 · TASKS & FOLLOW-UP' },
      title: { zh: '交代出去的事，知道办到哪一步了', en: 'Know where every task stands' },
      desc: {
        zh: '助手的执行记录统一收在任务中心，哪些在等你确认、哪些还在跑、哪些已完成一眼看清，也能配合定时任务与跟进提醒持续推进。',
        en: 'Every assistant run lands in one task center: see what needs your input, what is running and what is done, with routines and follow-up reminders to keep work moving.'
      },
      points: {
        zh: ['Needs you / Running / Review / Done 四种状态', '每条记录标注负责助手与所用模型', '支持定时任务与主动跟进提醒'],
        en: ['Needs you, Running, Review and Done tabs', 'Owning assistant and model on each row', 'Scheduled routines and proactive follow-ups']
      }
    },
    {
      src: 'assets/screenshots/devices-tools.webp',
      alt: 'Moze Devices page with Mac pairing and workspace tools',
      tag: { zh: '协同 · 手机与 Mac', en: 'Devices' },
      kicker: { zh: 'SCENE 06 · PHONE × MAC', en: 'SCENE 06 · PHONE × MAC' },
      title: { zh: '连上你的 Mac，把重活交给电脑干', en: 'Pair your Mac, hand off heavy work' },
      desc: {
        zh: '通过二维码或局域网发现 Mac 并建立 TLS 加密连接后，可在手机端跨设备委托任务、访问电脑文件和查看远程桌面。手机端也保留内置终端与工作台入口。',
        en: 'Discover and pair your Mac over QR or Wi-Fi with TLS, then delegate tasks across devices, browse computer files and view its remote desktop. Local terminal and workspace tools remain on the phone.'
      },
      points: {
        zh: ['跨设备委托：手机发起，Mac 执行', '设备配对与电脑操作权限分开授权', '内置 PTY、Node 与工作台工具入口'],
        en: ['Cross-device delegation from phone to Mac', 'Pairing and computer-control grants are separate', 'Built-in PTY, Node and workspace shortcuts']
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
    modelEl.textContent = s.tag[lang];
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
    lightboxTitle.textContent = s.title[lang];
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
    document.title = lang === 'zh' ? 'Moze — 你的个人全能助理。' : 'Moze — Your personal all-in-one AI.';
    const metaDesc = document.querySelector('meta[name="description"]');
    if (metaDesc) metaDesc.content = lang === 'zh'
      ? 'Moze Community — 面向 Android 与 macOS 的开源个人全能助理。Intelligence UI 智能回答、多助手与任务自动化、手机与 Mac 跨端协同，模型由你自选。'
      : 'Moze Community — Open-source personal all-in-one AI assistant for Android and macOS. Intelligence UI, multi-assistant tasks, phone-to-Mac handoff, and models you choose.';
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
