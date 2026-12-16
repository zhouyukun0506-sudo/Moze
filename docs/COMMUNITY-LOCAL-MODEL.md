# Moze Community：连接自己的本地模型

公开构建保留「本地模型 · 说人话助手」入口，但不附带 GGUF、模型权重、llama-server 或其他本地推理引擎。原本地模型文件不会被 Community 的入口移动、导入或清除，也不会把任意用户上传的本地二进制变成可执行程序。

1. 在你选定的设备上准备一个兼容 OpenAI 接口的本地服务，并在这个服务中加载有权使用的模型。Moze 不自动下载、启动或停止该外部服务。
2. 到「设置 → 本地模型」，填服务地址与准确的模型 ID。使用 loopback 或你信任的局域网地址。回环地址指当前工作区后台所在设备，而不是打开界面的另一端。地址格式如 http://127.0.0.1:8891/v1。模型 ID 以服务 GET /v1/models 返回的名称为准。
3. 「保存并检查」只询问可用状态和模型清单，未就绪时明确显示原因。确认可用后按需开启聊天、润色或双形态；仅保存地址与模型不会自动打开模式。已有外部模型设置不会自动成为公开版里的授权。
4. 已有端侧服务不会因关闭 Moze 开关而被强制停止。若打开原有公网 HTTPS 选项，仍须主动填入公网地址，数据可能离开设备。不要在地址里嵌入凭据。当前这个专用入口面向不需私有 API Key 的本地兼容服务；需要单独密钥的第三方服务请用模型中心原有提供商配置。

## 开发与打包

- 本仓库的 Android、macOS 和构建脚本默认使用 `community-byo`。请勿复用其他版本的运行时锁或签名。
- Android 公开候选显式用 Gradle 参数 -PmozeReleaseProfile=community-byo，关闭默认调试证书签名。Android 运行时同步仅在全新的隔离镜像下使用 MOZE_RUNTIME_PROFILE=community-byo。
- Mac 的 Xcode Release 公开候选显式设置 MOZE_RUNTIME_PROFILE=community-byo，验收时设置 CODE_SIGNING_ALLOWED=NO。按公开 Profile 仅接受单独的官方 Node Mach-O 及其声明和新建后端/Companion 资源，不复用日用 Homebrew 动态库树。
- 单平台独立构建和比对通过后，只生成不授权分发的本机候选运行时回执。APK 和 Mac 归档另查 Enterprise、模型权重、推理引擎和意外打包的可选 CLI。旧日用锁或运行时不能代替公开核心输入。
- Node、npm/npx、PTY 与 Companion 等核心能力保留并独立验收；Codex、DSH、OpenCode 不随公开 APK，用户使用现有终端自选。

终端手动安装不会把可选 CLI 授权成代理后台工具。此前对 DSH 和 Codex 的隔离要求不放宽。
