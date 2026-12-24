# Moze official website / 官网

Static bilingual landing page for the published Moze Community source, deployed with GitHub Pages from the `gh-pages` branch. The `main` branch holds the application source.

## UI imagery

All application screenshots in `assets/screenshots/*.webp` (6 screens: code review chat, Markdown table checklist, multi-assistant home, local Ollama models, task center, devices & workspace tools) are real captures of Moze Community `0.8.5 (805)` (`app.moze.android`) taken inside an isolated Android 35 arm64 emulator. Demo assistants, conversations, model names and task titles use synthetic demo data and a local mock OpenAI-compatible endpoint. They contain no personal accounts, file paths, network addresses, keys or user chats. App logo (`assets/moze.svg`) comes from the public source at `android/flutter_module/assets/brand/moze_logo.svg`.

## Privacy & self-hosted assets

Pure static HTML/CSS/JS. No third-party scripts, analytics or cookies. Latin fonts (Inter, Space Grotesk, JetBrains Mono — SIL Open Font License 1.1) are self-hosted in `assets/fonts/` with license texts in `assets/fonts/OFL-LICENSES.txt`, so browsers make zero third-party font or script requests.

Moze original code and site code are GPL-3.0-only, derived from OpenMausBot. Third-party licensing remains as stated in the main repository `NOTICE.md`: https://github.com/zhouyukun0506-sudo/Moze/blob/main/NOTICE.md
