(() => {
  const html = document.documentElement;
  const langBtn = document.getElementById('lang');
  const themeBtn = document.getElementById('theme');
  const copyBtn = document.getElementById('copy');
  const status = document.getElementById('copy-status');

  const read = (k) => { try { return localStorage.getItem('moze-' + k); } catch { return null; } };
  const write = (k, v) => { try { localStorage.setItem('moze-' + k, v); } catch {} };

  let lang = read('lang') || (navigator.language.toLowerCase().startsWith('zh') ? 'zh' : 'en');
  let theme = read('theme') || (matchMedia('(prefers-color-scheme: dark)').matches ? 'dark' : 'light');

  const shots = [
    {
      src: 'assets/screenshots/chat-code.webp',
      alt: 'Moze Code Reviewer chat with Dart code block on Android',
      titleZh: '代码审查与富文本对话 — Code Reviewer · qwen3.5-coder:14b',
      titleEn: 'Code review & rich chat — Code Reviewer · qwen3.5-coder:14b'
    },
    {
      src: 'assets/screenshots/assistants-home.webp',
      alt: 'Moze home screen with multiple assistants and recent conversations',
      titleZh: '多助手首页与继续工作',
      titleEn: 'Multi-assistant home & resume'
    },
    {
      src: 'assets/screenshots/models-local.webp',
      alt: 'Moze Models and AI page with local Ollama provider models',
      titleZh: '模型与本地提供商管理',
      titleEn: 'Models & local providers'
    },
    {
      src: 'assets/screenshots/activity-tasks.webp',
      alt: 'Moze AI task center showing completed tasks filtered by Done',
      titleZh: 'AI 任务中心与状态筛选',
      titleEn: 'AI task center & filters'
    },
    {
      src: 'assets/screenshots/devices-tools.webp',
      alt: 'Moze Devices page with Mac pairing and workspace tools',
      titleZh: '设备配对与工作台工具',
      titleEn: 'Devices, pairing & tools'
    }
  ];

  let activeShot = 0;
  const tourImg = document.getElementById('tour-img');
  const counter = document.getElementById('shot-counter');
  const items = Array.from(document.querySelectorAll('.tour-item'));
  const dots = Array.from(document.querySelectorAll('.dot-btn'));

  function setShot(index) {
    activeShot = (index + shots.length) % shots.length;
    const s = shots[activeShot];
    tourImg.src = s.src;
    tourImg.alt = s.alt;
    counter.textContent = `${activeShot + 1} / ${shots.length}`;
    items.forEach((el, i) => {
      el.classList.toggle('active', i === activeShot);
      el.setAttribute('aria-pressed', String(i === activeShot));
    });
    dots.forEach((el, i) => el.classList.toggle('active', i === activeShot));
  }

  items.forEach((el) => el.addEventListener('click', () => setShot(Number(el.dataset.index))));
  dots.forEach((el) => el.addEventListener('click', () => setShot(Number(el.dataset.shot))));

  const lightbox = document.getElementById('lightbox');
  const lightboxImg = document.getElementById('lightbox-img');
  const lightboxTitle = document.getElementById('lightbox-title');
  document.getElementById('zoom-btn').addEventListener('click', () => {
    const s = shots[activeShot];
    lightboxImg.src = s.src;
    lightboxImg.alt = s.alt;
    lightboxTitle.textContent = lang === 'zh' ? s.titleZh : s.titleEn;
    if (typeof lightbox.showModal === 'function') lightbox.showModal();
  });
  document.getElementById('lightbox-close').addEventListener('click', () => lightbox.close());
  lightbox.addEventListener('click', (e) => { if (e.target === lightbox) lightbox.close(); });

  function applyLang() {
    html.lang = lang === 'zh' ? 'zh-CN' : 'en';
    for (const item of document.querySelectorAll('[data-zh][data-en]')) {
      item.textContent = item.dataset[lang];
    }
    langBtn.textContent = lang === 'zh' ? 'EN' : '中文';
    langBtn.setAttribute('aria-label', lang === 'zh' ? 'Switch to English' : '切换至中文');
    document.title = lang === 'zh' ? 'Moze — 你的 AI，你的工作空间。' : 'Moze — Your AI. Your workspace.';
  }

  function applyTheme() {
    html.dataset.theme = theme;
    themeBtn.setAttribute('aria-pressed', String(theme === 'dark'));
    const meta = document.querySelector('meta[name="theme-color"]');
    if (meta) meta.content = theme === 'dark' ? '#0e1520' : '#f6f8fb';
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
      status.textContent = copyBtn.textContent;
      setTimeout(() => { copyBtn.textContent = copyBtn.dataset[lang]; }, 1800);
    } catch {
      const range = document.createRange();
      range.selectNodeContents(document.getElementById('commands'));
      getSelection().removeAllRanges();
      getSelection().addRange(range);
      status.textContent = lang === 'zh' ? '已选中命令，请手动复制' : 'Commands selected; copy manually';
    }
  });

  applyLang();
  applyTheme();
})();
