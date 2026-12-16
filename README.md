# Moze Community

Moze 是一个面向 Android 和 macOS 的个人助手工作台：共享 Flutter 界面，配套手机与 Mac 工作区、会话与任务、原生连接应用、模型管理与终端。跨端协同沿用设备配对与授权。

当前公开的是 **0.5.4（504）社区版源码**。Android 终端提供 PTY、Node、npm 和 npx 的构建支持，[其他 CLI 由用户自行安装](docs/OPTIONAL-ANDROID-CLI.md)。本地模型可连接[你自己配置的兼容服务](docs/COMMUNITY-LOCAL-MODEL.md)，仓库不包含推理引擎或模型权重。

本次只发布源码。Android 完整打包和 macOS 签名分发尚未验证，构建所需的运行时资源需要另行准备。

## 首次使用

首次打开时可选「设置模型」，登录服务商或填写自己的 API 密钥，再选默认模型。返回首页打开或创建助手即可开始对话。也可以选择配对另一台设备，或跳过引导，稍后从「设置 → 模型与 AI」继续。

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
