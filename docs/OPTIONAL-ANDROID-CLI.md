# Moze Community 的 Android 命令行工具

APK 内置终端、PTY、Node.js、npm/npx 和 Moze 的 Android 设备 MCP 桥。它不内置 Codex、DSH、OpenCode 或其他可选 CLI 框架，启动不下载安装它们。要增加工具，请在终端安装、查询安装清单、主动运行或移除。终端的包清单从安装清单读取名字与版本，显示的兼容性提示不等于成功运行。后台代理并不自动获得使用这些用户代码的权限。

| 工具 | 已查实的边界 |
| --- | --- |
| 纯 JavaScript CLI | 如果只依赖受支持的 Node API、没有原生插件或额外系统程序，才适合用内置终端安装运行；还要逐一检查版本和依赖。npm 成功结束只表示包已安装。 |
| Codex 0.177.3 | [官方 npm 清单](https://registry.npmjs.org/@openai%2fcodex/0.177.3)列 Linux、Windows、macOS 的预编译子包，没有 Android 项。这里的终端不把来自可写目录的 ELF 变成可执行文件，普通 Linux ARM64 包也不等于 Android Bionic。此轮没有验证 stock Android 可自装运行；用受支持的桌面或配对电脑。 |
| DeepSeek DSH 0.2.2-rc.5 | [官方 npm 清单](https://registry.npmjs.org/@deepseek-ai%2fdsh/0.2.2-rc.5)确认 JS 入口与 Node ≥24.9；能安装依赖不等于能运行 agent 的 Shell 工具。在一次干净 arm64 Android 35 模拟器检查中 Landlock ABI 返回 ENOSYS，未证明 stock Android 有可用的工作区隔离。用受支持平台；不回退到无隔离。 |
| OpenCode | [官方 npm 清单 1.19.6](https://registry.npmjs.org/opencode-ai/1.19.6)只列 Linux、Windows、macOS 预编译变体。此前来自固定 Git 提交的 2.4.1 Node 适配构建只在宿主 Node 验过帮助输出，不是已验证的手机自装渠道。推荐配对电脑或受支持的 Android 构建。 |

这些结论不包含对所有历史或未来的 Android 版本的承诺。应用不申请 root、改写 SELinux 或降低 Android 的执行限制。只有隔离环境中与目标设备一致的实际安装和运行验证，才能把某一包版本标记为已验证可用。
