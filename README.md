# Moze Community

Moze 是一个面向 Android 和 macOS 的个人助手工作台：共享 Flutter 界面，配套手机与 Mac 工作区、会话与任务、原生连接应用、模型管理与终端。跨端协同沿用设备配对与授权。

当前本地开发主线是 **1.0.0（1000）社区版 BYO 源码**。远端公开源码以 GitHub 历史为准，已发布安装包以发布页为准；未推送的本地提交和未签名本地候选不属于已发布版本。Android 终端提供 PTY、Node、npm 和 npx 的构建支持，[其他 CLI 由用户自行安装](docs/OPTIONAL-ANDROID-CLI.md)。本地模型可连接[你自己配置的兼容服务](docs/COMMUNITY-LOCAL-MODEL.md)，仓库不包含推理引擎或模型权重。

本次只发布源码。Android 完整打包和 macOS 签名分发尚未验证，构建所需的运行时资源需要另行准备。

## 首次使用

首次打开时可选「设置模型」，登录服务商或填写自己的 API 密钥，再选默认模型。返回首页打开或创建助手即可开始对话。也可以选择配对另一台设备，或跳过引导，稍后从「设置 → 模型与 AI」继续。


## 版本、最低输入与 BYO 限制

- **本地开发版**：1.0.0（1000），运行时 profile 固定为 community-byo；应用 ID 保持 app.moze.community.android / app.moze.community.macos。
- **远端公开源码与安装包**：远端公开的源码提交和已发布安装包以 GitHub 仓库历史、标签与发布页为准；本地未推送提交、未签名候选包和本机模拟器测试包均不等于公开源码或发行包。
- **最低输入**：基础检查使用 Git、Make、Bash、Python 3.9+；完整 Flutter/后端/APK/macOS 构建还需要 Flutter 3.50.1、pnpm 10.33.0、JDK 21、Android SDK 36 或 Xcode 27，以及独立核验的社区运行时输入（Node、Companion、服务端、CA、Android 资源/JNI 与 macOS 运行时）。
- **BYO 限制**：不随包分发模型推理引擎、模型权重或可选 CLI。用户自带兼容模型服务与凭据；可选 CLI 由用户自行安装，缺少隔离或可用工作区时会明确失败，不影响普通聊天、文件、任务或本地工作区。
- **已验证平台**：共享后端与双端界面在 macOS 开发机、隔离 Android 35 arm64 模拟器和 macOS 隔离构建链上测试；本地未签名候选的完整启动结果见发布检查记录，正式签名分发与真机安装不在本仓库承诺范围内。

## 开始开发

使用 Git 克隆本仓库，在根目录运行 `make check`。这一步只需要 Git、Python 3.9+、Bash 和 Make，检查源码、许可、固定依赖及跨平台接口。完整构建环境和各端命令见[构建指南](docs/BUILD.md)。

| 目录 | 内容 |
| --- | --- |
| android/flutter_module | 双端 Flutter 页面、设计系统与测试 |
| android/app | Android 原生宿主、后台服务与通知 |
| android/macos_host | macOS 宿主、窗口与跨端桥接 |
| android/cloud、scripts | 移动端服务和构建工具 |
| upstream | OpenMausBot 派生服务器、Companion 与共享代码 |
| docs | 构建说明、许可来源和运行时边界 |

[构建状态](docs/BUILD.md) · [第三方来源](docs/PROVENANCE.md) · [贡献说明](CONTRIBUTING.md)

[安全与隐私](SECURITY.md) · [许可声明](NOTICE.md)

## 开源许可

Moze 自有代码采用 [GNU 通用公共许可证第 3 版](LICENSE)（`GPL-3.0-only`）。你可以使用、修改和分发这些代码，也可以商用。分发受 GPL 约束的修改版时，请保留许可和版权声明，标明改动及日期，并按 GPLv3 授权。分发可执行文件时，请按许可证第 6 条向接收者提供相应源码。

第三方代码、字体和其他素材各自保留原许可。详见[许可与来源](docs/PROVENANCE.md)。
