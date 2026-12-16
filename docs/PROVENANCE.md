# 来源与许可边界

Moze 自有代码及有权授权的修改部分采用 [GNU GPL 第 3 版](../LICENSE)（`GPL-3.0-only`）。第三方组件保留各自的许可和署名。

- OpenMausBot 公开基座： [f750ddc7ab2a3938c017389197335c23b8d82b6c](https://github.com/milind-soni/OpenMausBot/commit/f750ddc7ab2a3938c017389197335c23b8d82b6c)。对应许可与声明保存在 upstream/LICENSE、upstream/NOTICE、upstream/LICENSING.md，仅代表上游声明。本仓库不含上游 Enterprise 目录；仍需验证所有可执行构建仅使用审准的输入。
- Flutter UI 衍生组件： android/flutter_module/fl_style/ 下保留 GPLv3 全文和改动来源。历史记录涉及本机 fork 提交 981e07e30f34bd08e1adff4c6dc3a97608462d36 与公开主题版本 [FlClash 8cd5c451af22fc4293e435b0b262262211f93486](https://github.com/concord-net/FlClash/tree/8cd5c451af22fc4293e435b0b262262211f93486)。见[来源及改动](../android/flutter_module/fl_style/NOTICE.md)和[界面源码](../android/flutter_module/fl_style/)。
- Google Sans / Noto Sans SC 的随版本 OFL 文本放在 Flutter assets/fonts/。字体来源和校验值见 [public-inputs.lock.json](../tools/public-inputs.lock.json)。安装包中的原生依赖、图标与运行时仍需单独核验。

## 已补的独立证据

- 首次核对上游公开 Git 树 SHA-1 27c5d3f852d88060ea86b55078fbbba0a24d9af4，同时与 GitHub API 对应固定提交的树完全相同。它用于确定公开基座，不覆盖 Moze 后续改动。
- 五份字体文件及对应许可原文已从固定上游下载，与 504 旧版文件逐字节匹配。Gradle wrapper 及脚本来自官方 v8.13.0，配套官方 wrapper、发行包哈希与 Apache-2.0 原文。准确源地址及校验值见 tools/public-inputs.lock.json。
- 暂不收入应用运行时二进制、用户数据、签名、旧 Git 历史及真实日志。各组件自带许可不等于已经核准这个组合包，尤其需完成 FlClash 衍生部分源码闭包与完整构建输入核对。

## Community 本地模型不随包分发时的运行时来源

| 输入 | 来源与验证条件 |
| --- | --- |
| Mac Node | [Node.js v26.4.0 darwin-arm64](https://nodejs.org/dist/v26.4.0/)，官方校验表匹配下载归档；成品要携带原许可文本。 |
| Android Node | [Node.js v24.22.3](https://nodejs.org/dist/v24.22.3/) 官方源码与校验表；patches/node/ 四个 Android 移植补丁，需 Android NDK arm64 API 26 与 16 KiB 对齐校验。 |
| 可选 Android Codex 配方（不随包） | [OpenAI Codex 0.177.3](https://github.com/openai/codex/commit/58a34cdec07973026e933ce8ee6d436df11d22b9)，patches/codex-0.177.3-community-byo/ 从原有移植衍生但保留必须沙箱时拒绝无沙箱运行。正式使用还需要设备有效隔离与独立负例证据。 |
| 可选 DSH 配方（不随包） | [DeepSeek Harness](https://github.com/deepseek-ai/deepseek-harness) 的 npm @deepseek-ai/dsh@0.2.2-rc.5，该版本包内 MIT 原文，tools/runtime-locks/dsh/package-lock.json 固定 npm 包及完整性。Android 的 Community 入口缺可用工作区隔离时明确失败。 |
| 可选 OpenCode 配方（不随包） | [anomalyco/opencode](https://github.com/anomalyco/opencode/commit/c02e6ecc1a56bc5cf32736e6712d8f9021358b68) 固定提交及该源码的冻结 Bun 依赖锁；归档前核对实际打包的库和资产，不借用旧私有包。 |
| Android CA | [curl 的 Mozilla CA 历史包](https://curl.se/docs/caextract.html)，固定 2026-12-03 的官方摘要、113 张证书及 MPL-2.0 文本；来源清单 tools/runtime-locks/android-ca.json 会随发行包附送。 |
| Android 网页回退 | 两个 HTML 入口与 noVNC 原 NOTICE 可追溯到上述 OpenMausBot 公开基座；HTML 修改了可见 Moze 标记。Moze SVG 与 Flutter 中现有标记字节相同。上游推广录像及未核准供应商图标并未纳入公开候选。 |
| 本地模型推理与权重 | 均不分发。用户自行准备自己的服务与有权使用的模型，Moze 仅通过明确配置的接口连接。 |

这张表记录的是输入来源，不是最终二进制 SBOM。含在 apk/zip 的 npm、Flutter、Rust crates、AAR、Node 配套依赖和图标仍需逐件盘点。任何模糊归属都不以“代码能构建”为由进入公开发布。

从固定 OpenMausBot 提交补回原 NOTICE 所指的第三方许可、版权声明和保留的 HTML 法律说明；docs/upstream-notice-provenance.json 按文件记录 Git blob 与 SHA-256。未复制第三方可执行物或为第三方素材代签授权。未被安装包使用的上游声明仍是上游保留文档，不表示组件已打包。
