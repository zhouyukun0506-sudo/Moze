Moze Community 本地开发主线 1.0.0（1000）社区版 BYO 源码；远端公开源码和已发布安装包以远端历史与发布页为准。

Moze Community 1.0.0（1000）社区版 BYO 源码。运行 make check 可先做离线检查（含文档版本检查）。构建正式安装包需要单独核验运行时及签名；旧版升级验证通过环境变量 MOZE_ANDROID_SIGNER_SHA256 和 MOZE_MAC_TEAM 指定预期签名身份。

当前 profile 固定为 community-byo：不内置推理引擎、模型权重或可选 CLI；用户可以自带兼容模型服务与凭据，缺少可选 CLI 仍可使用已有聊天、文件、任务与本地工作区。已验证范围限于源码/后端/Flutter 检查、隔离 Android 35 arm64 模拟器及 macOS 隔离编译；未签名本地候选不等于已发布安装包。

## 固定工具和公开输入

- Flutter stable 提交 ae9b586f34a8443573f82ef57c3bf914a908cbf7；从官方安装并核对版本。模块与 Mac 宿主分别使用各自 pubspec.lock。
- Android Java 21、Gradle 8.13。Android 目录提供 Gradle 8.13 官方 wrapper 与启动脚本；distributionSha256Sum 锁定下载内容，未采用项目里 SHA 不同的旧 wrapper。
- OpenMausBot 0.1.184 的 pnpm 锁为 10.33.0，Node 声明 ≥24；本轮用 Node 26 干净 HOME 实测。不要提交 SDK、全局缓存、npmrc 或私有 registry。
- 先在这份源码根运行 python3 -B tools/bootstrap-public-inputs.py。公开且固定 SHA-256 的字体、OFL 声明、Gradle wrapper 与脚本可用 --fetch 修复缺失。错误时脚本不会替换已存在但哈希不符的文件。

## 不依赖本机私有构建缓存的验证

请在干净的工作目录中执行下列步骤，测试时使用模拟数据。

1. upstream/：pnpm install --frozen-lockfile --ignore-scripts，然后 pnpm run build:server 与 pnpm run build:companion。明确列出需要人工审核的安装钩子；生产部署前另做依赖范围、第三方文件、嵌套包和 NOTICE 校验。
2. android/flutter_module/：flutter pub get --enforce-lockfile，然后 flutter analyze --no-pub 和 flutter test --no-pub。flutter pub get 为此版本生成 Android Flutter host；不能复制另一个人本机的 .android/。
3. Android 公开配置只独立构建并验证核心 Node、npm/npx、PTY/JNI、设备 MCP、现有 Web 回退和服务资源。Codex、DSH、OpenCode 和其他可选 CLI 不属于 APK 或出包门槛。核心不齐或意外出现可选 CLI 时，门禁拒绝。
4. Mac 宿主独立获取锁定依赖与 Flutter 配置。Xcode Release 验证关闭签名（CODE_SIGNING_ALLOWED=NO），并使用隔离的 DerivedData 目录。打包前对应的 Node、Companion、服务和本机框架资源仍须逐件核准。
5. 任何成功的前置构建都不代表两端已验签或运行时可公开。发布版要重复在两个独立目录构建，比较输出及解包内容，扫描本机路径、许可证和意外私有代码。功能回归覆盖原生连接应用、协同/撤销、后台恢复、通知与终端。

社区源码刻意排除商业 Enterprise 目录。公开服务器中的适配器兼容入口仍存在，但没有后台加载第三方商业适配器的能力；不改 Moze 面向用户的模式、工作区与连接应用。上游内部适配器状态枚举仍叫 oss，和用户看到的 Moze Community 版本不是同一概念。

## 用源码构建 Android 的网页回退

独立 checkout 安装冻结 pnpm 依赖后，从项目根运行：

    bash scripts/build-community-web.sh

这生成 upstream/dist（主入口和 rail 入口）。原生应用仍使用现有 Flutter 界面；仅已有 Web 回退使用这些资源。这里的 Moze 标记与 Flutter 源码一致，排除的仅是公开权限未核准的上游推广录像、第三方提供商图标和钢面贴图；入口、公告文字及动作、第三方连接与原有头像渲染保留。脚本拒绝在包含这些待核准素材的树中构建。发布前还要审核构建后的 JS、图标、PWA 安装、noVNC 对应源码及依赖声明。原日用包不由这一步更新。

## Android 命令执行边界

Android 终端可由用户手动安装和管理兼容工具；这不授权后台代理执行。公开 APK 不分发自动执行引擎、不自动下载安装它们，也不允许已有工作区隔离失效时降级运行。详见 docs/OPTIONAL-ANDROID-CLI.md。

实测所用 arm64 Android 35 Google APIs 模拟器的非 root shell 上，Landlock ABI 查询返回 ENOSYS。这个样本只证明这一测试环境不存在该实现；它不能替代应用进程中的权限验证，也不能推广到所有 Android 或真机。

运行时镜像与最终归档拒绝 macOS 生成的 .DS_Store、AppleDouble 和 __MACOSX 元数据，即使它藏在内嵌 ZIP 中。源目录中若有 Finder 元数据，独立导出不会纳入；勿拿原始工作区或带资源分支的默认 Finder 压缩包直接发布。用全新隔离目录重新导出，不清空日用工作区。

可独立记录单一平台经过验证的核心运行时回执。回执的范围固定为 unsigned-local-candidate，用于无签名的本机构建，不允许作为分发许可、发布授权或签名证明。

## 社区版运行时

Android、macOS 与资源构建脚本默认选择 `community-byo`。在独立构建并审核运行时之前，仓库不提供 `android/release/community-runtime-lock.json`。执行 `python3 -B android/scripts/release-runtime.py both` 时缺少该文件会阻止打包。请勿用其他版本的锁文件绕过检查。源码检查和 Flutter 测试不依赖该文件。

当前 macOS 图标目录只包含资源清单，制作应用时需要提供有权分发的各尺寸图标。
