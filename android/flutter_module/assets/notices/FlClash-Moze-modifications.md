# 来源及改动

本地 UI 验证用，2026-12-13。FlClash 及其贡献者，原仓库 https://github.com/chen08209/FlClash 。采用本机 fork 的 981e07e30f34bd08e1adff4c6dc3a97608462d36，按 GNU GPL v3 保留 LICENSE。核对正式产品许可和发布条件后再决定如何集成。

lib/ui 取自相同相对路径。context.dart 只提供颜色和动效开关。navigation_dock.dart 调整横屏底部安全区和窄屏大字标签。segmented_control.dart 加入原页面测试键、字号适应和减少动效。着色器位于外层 shaders。主题、形状、字阶、图标绘制和基础动效保留上游实现。未引入代理内核、网络配置或其业务页面。

2026-12-13 Moze UI A / 407 本机候选：底栏按 Moze 原目的地与图标身份匹配，不用位置硬编码；弹簧反向继承当前速度，减少动效只取消动画、不取消同一套手势。分段保留触区和字体可读性，窄屏可滚动，选中含文字的填充色在同色相下加深至 AA。未移植代理业务、网络配置或流量仪表盘。此目录仍包含上游 GPL-3.0 源码与许可，不更改 Moze 其他代码的既有许可声明；本机候选不是对外发行许可结论。

### Moze 本机主题适配 · 2026-12-14

版本：[FlClash v0.9.6-pre.4](https://github.com/concord-net/FlClash/tree/8cd5c451af22fc4293e435b0b262262211f93486)，原作者 FlClash 及其贡献者。GPLv3 全文见本目录 LICENSE，与该版上游 LICENSE 的 Git blob f288702d2fa16d3cdf0035b15a9fcbc552cd88e7 一致。

- lib/ui/theme_preview.dart 来自上游 lib/views/theme_preview.dart，保留缩略图、裁切、绘制和配色预览；改用本机状态和 Moze 对话草图，并适配小窗、反向切换与减少动效。
- lib/ui/theme_palette.dart 来自上游 lib/widgets/palette.dart，保留 HCT 色格、HSL 光谱、HSV、拖动手势与颜色标记；接入本项目现有的 Material 组件、分段控件和无障碍设置。
- ../lib/widgets/moze_appearance_editor.dart 对照上游 lib/views/theme.dart、theme_color.dart、font_family.dart、theme_text_scale.dart；相关配置对照 lib/providers/state/theme.dart 与 lib/manager/theme_manager.dart。使用本机原生偏好、字体目录和系统强调色，保留原来的蓝色初始色及 AMOLED 入口；未引入 Riverpod、Rust 桥或代理功能。
- 未改变旧版许可声明。本地候选不代表已经获准对外分发，公开版本需按适用许可提供对应源码及修改标记。
