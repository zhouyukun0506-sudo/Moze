# 许可与来源

## Moze 自有代码

Moze 的原创代码及项目有权授权的修改部分，除另有明确声明外，均按自由软件基金会发布的 [GNU General Public License 第 3 版](LICENSE) 授权，仅限该版本（`GPL-3.0-only`）。本项目按许可条款提供，不附带适销性或特定用途适用性等保证。详见许可证第 15 至 17 条。

## 第三方组件

以下组件保留各自的许可证、版权声明和署名。顶层许可证不改变原作者对这些组件的授权，也不授予商标使用权。

| 组件 | 来源与声明 |
| --- | --- |
| OpenMausBot | Milind Soni 与 OpenMausBot 贡献者。[Apache-2.0](upstream/LICENSE)、[原始 NOTICE](upstream/NOTICE)、[许可范围与商标说明](upstream/LICENSING.md)、[第三方材料](upstream/third_party/)。本仓库未收录 Enterprise 目录。 |
| FlClash 界面和着色器 | FlClash 贡献者。[GPLv3 全文](android/flutter_module/fl_style/LICENSE)及[来源、版本和具体改动](android/flutter_module/fl_style/NOTICE.md)。涉及主题预览、配色、导航、分段控件和着色器，另见[应用内声明](android/flutter_module/assets/notices/)。 |
| Google Sans、Noto Sans SC、OpenMono | 各字体随附 SIL OFL 1.1 文本，见 [Flutter 字体目录](android/flutter_module/assets/fonts/)和 [Android 字体目录](android/app/src/main/assets/fonts/)。 |
| Codex 和 Node.js 补丁 | [Codex 来源](docs/PROVENANCE.md)、[LICENSE](patches/codex-0.177.3-community-byo/LICENSE)、[NOTICE](patches/codex-0.177.3-community-byo/NOTICE)及 [Node.js 许可汇编](patches/node/LICENSE)。补丁涉及 Android 跨平台编译、运行环境与依赖适配。 |
| Gradle Wrapper | [Gradle](https://github.com/gradle/gradle) 的标准引导文件，按 Apache-2.0 提供。版本见 [wrapper 配置](android/gradle/wrapper/gradle-wrapper.properties)。 |

Moze 由 [OpenMausBot](https://github.com/milind-soni/OpenMausBot) 社区代码改编。主要改动涉及移动端服务、模型管理、任务历史、工作台、通知、看板、VPS 和设备协作。[基线记录](docs/PROVENANCE.md)说明了与上游项目的关系。原项目的名称、标识及应用商店条目属于各自权利人。

原始 NOTICE 中列举了上游产品可能捆绑的软件，具体内容以本仓库及实际构建清单为准。完整应用的再分发审查仍在进行。分发安装包前，请核对所有随包组件的许可和对应源码，参见[发布检查](docs/BUILD.md)。
