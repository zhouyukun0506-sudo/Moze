// Offline development entry point. Do not register this in the product router.
import 'package:fl_clash/ui/segmented_control.dart';
import 'package:fl_clash/ui/typography.dart';
import 'package:material_ui/material_ui.dart';
import 'package:openmausbot_flutter/app_icon.dart';
import 'package:openmausbot_flutter/widgets/moze_anchored_menu.dart';
import 'package:openmausbot_flutter/widgets/moze_primitives.dart';
import 'package:openmausbot_flutter/widgets/moze_product_components.dart';
import 'package:openmausbot_flutter/widgets/moze_product_motion.dart';
import 'package:openmausbot_flutter/widgets/moze_settings_layout.dart';
import 'package:openmausbot_flutter/widgets/moze_skeleton.dart';
import 'package:openmausbot_flutter/widgets/moze_theme.dart';

void main() => runApp(const MozeDesignGallery());

enum GalleryPalette { light, dark, black }

class MozeDesignGallery extends StatefulWidget {
  const MozeDesignGallery({
    super.key,
    this.initialPalette = GalleryPalette.light,
    this.large = false,
    this.reduced = false,
    this.platform = TargetPlatform.android,
  });
  final GalleryPalette initialPalette;
  final bool large;
  final bool reduced;
  final TargetPlatform platform;

  @override
  State<MozeDesignGallery> createState() => _GalleryState();
}

class _GalleryState extends State<MozeDesignGallery> {
  late GalleryPalette _mode = widget.initialPalette;
  late bool _large = widget.large;
  late bool _reduced = widget.reduced;
  late bool _desktop = widget.platform == TargetPlatform.macOS;
  final _query = TextEditingController();
  bool _expanded = false;
  bool _local = true;
  bool _notify = true;
  int _selection = 0;
  int _pageIndex = 0;
  double _scale = .5;

  @override
  void dispose() {
    _query.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final dark = _mode != GalleryPalette.light;
    return MaterialApp(
      debugShowCheckedModeBanner: false,
      theme: buildMozeTheme(dark ? Brightness.dark : Brightness.light,
          amoled: _mode == GalleryPalette.black,
          platform: _desktop ? TargetPlatform.macOS : TargetPlatform.android),
      themeAnimationDuration: _reduced ? Duration.zero : MozeMotion.enter,
      builder: (context, child) {
        final media = MediaQuery.of(context);
        return MediaQuery(
          data: media.copyWith(
            textScaler: _large ? const TextScaler.linear(2) : media.textScaler,
            disableAnimations: _reduced || media.disableAnimations,
          ),
          child: child!,
        );
      },
      home: Builder(builder: _page),
    );
  }

  Widget _page(BuildContext context) {
    final query = _query.text.trim().toLowerCase();
    bool matches(String label) => label.toLowerCase().contains(query);
    final phone = matches('本机 Android');
    final mac = matches('工作室 Mac');
    final offline = matches('离线设备');
    return Scaffold(
      appBar: AppBar(
        title: const Text('Moze'),
        actions: [
          IconButton(
            tooltip: '模拟窗口 / Platform',
            onPressed: () => setState(() => _desktop = !_desktop),
            icon: AppIcon(_desktop ? Icons.computer : Icons.smartphone),
          ),
          IconButton(
            tooltip: '字号 / Text size',
            onPressed: () => setState(() => _large = !_large),
            isSelected: _large,
            selectedIcon: AppIcon(Icons.text_fields,
                color: Theme.of(context).colorScheme.primary),
            icon: const AppIcon(Icons.text_fields),
          ),
          IconButton(
            tooltip: '减少动效 / Reduce motion',
            isSelected: _reduced,
            selectedIcon: AppIcon(Icons.animation,
                color: Theme.of(context).colorScheme.primary),
            onPressed: () => setState(() => _reduced = !_reduced),
            icon: const AppIcon(Icons.animation),
          ),
        ],
      ),
      body: SafeArea(
        child: Align(
          alignment: Alignment.topCenter,
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 720),
            child: SingleChildScrollView(
              padding: const EdgeInsets.fromLTRB(16, 8, 16, 32),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  SegmentedControl<GalleryPalette>(
                    segments: const [
                      (GalleryPalette.light, '浅色'),
                      (GalleryPalette.dark, '深色'),
                      (GalleryPalette.black, '纯黑'),
                    ],
                    value: _mode,
                    onChanged: (mode) => setState(() => _mode = mode),
                  ),
                  const SizedBox(height: MozeStyle.inset),
                  MozeSearchField(
                    controller: _query,
                    hint: '搜索设备',
                    onChanged: (_) => setState(() {}),
                  ),
                  const MozeSectionHeader('设备与连接'),
                  if (!(phone || mac || offline))
                    MozeFeedback(
                      title: '未找到设备',
                      actionLabel: '清空搜索',
                      onAction: () => setState(_query.clear),
                    )
                  else
                    SettingsGroup(
                      child: Column(children: [
                        if (phone)
                          MozeSettingRow(
                            title: '本机',
                            subtitle: 'Android · 运行中',
                            icon: Icons.smartphone,
                            selected: _local,
                            onTap: () => setState(() => _local = true),
                          ),
                        if (phone && mac)
                          MozeStyle.divider(context,
                              indent: MozeStyle.rowTextStart),
                        if (mac)
                          MozeSettingRow(
                            title: '工作室 Mac',
                            subtitle: 'LAN · 12 ms',
                            icon: Icons.computer,
                            selected: !_local,
                            onTap: () => setState(() => _local = false),
                          ),
                        if (offline && (mac || phone))
                          MozeStyle.divider(context,
                              indent: MozeStyle.rowTextStart),
                        if (offline)
                          const MozeSettingRow(
                            title: '离线设备',
                            icon: Icons.cloud_off_outlined,
                            enabled: false,
                          ),
                      ]),
                    ),
                  const MozeSectionHeader('任务'),
                  Wrap(
                    spacing: MozeStyle.gap,
                    runSpacing: MozeStyle.gap,
                    children: [
                      for (final (i, label)
                          in ['全部', '进行中', '完成', '锁定'].indexed)
                        ChoiceChip(
                          selected: _selection == i,
                          label: Text(label),
                          onSelected: i == 3
                              ? null
                              : (_) => setState(() => _selection = i),
                        ),
                    ],
                  ),
                  const SizedBox(height: MozeStyle.gap),
                  const MozeStatusLabel('正在同步',
                      icon: Icons.file_upload_outlined,
                      detail: '42 / 100 · 年度报告.pdf',
                      tone: MozeTone.active),
                  const SizedBox(height: MozeStyle.gap),
                  const LinearProgressIndicator(value: .42),
                  const SizedBox(height: MozeStyle.inset),
                  SettingsGroup(
                    child: Column(children: [
                      MozeSettingRow(
                        title: '完成通知',
                        icon: Icons.notifications_outlined,
                        trailing: Switch(
                          value: _notify,
                          onChanged: (v) => setState(() => _notify = v),
                        ),
                      ),
                      MozeStyle.divider(context,
                          indent: MozeStyle.rowTextStart),
                      MozeDisclosureRow(
                        title: '更多选项',
                        icon: Icons.tune,
                        expanded: _expanded,
                        onChanged: (v) => setState(() => _expanded = v),
                        child: Slider(
                          label: '示例值',
                          value: _scale,
                          onChanged: (v) => setState(() => _scale = v),
                        ),
                      ),
                    ]),
                  ),
                  const MozeSectionHeader('操作'),
                  MozeActionRow(children: [
                    Builder(
                        builder: (anchor) => ElasticPress(
                              child: FilledButton(
                                onPressed: () => showMozeAnchoredMenu<int>(
                                  context: anchor,
                                  items: const [
                                    PopupMenuItem(
                                        value: 1, child: Text('查看详情')),
                                    PopupMenuItem(
                                        value: 2,
                                        enabled: false,
                                        child: Text('暂停')),
                                  ],
                                ),
                                child: const Text('菜单'),
                              ),
                            )),
                    TextButton(
                      onPressed: () => showDialog<void>(
                        context: context,
                        animationStyle: MozeMotion.style(context),
                        builder: (c) => AlertDialog(
                          title: const Text('确认操作'),
                          content: const Text('仅演示，不写入数据。'),
                          actions: [
                            TextButton(
                                onPressed: () => Navigator.pop(c),
                                child: const Text('关闭')),
                          ],
                        ),
                      ),
                      child: const Text('对话框'),
                    ),
                    OutlinedButton(
                      onPressed: () => showModalBottomSheet<void>(
                        context: context,
                        sheetAnimationStyle: MozeMotion.style(context),
                        builder: (c) => SafeArea(
                          child: MozeSettingRow(
                            title: '返回组件库',
                            icon: Icons.close,
                            onTap: () => Navigator.pop(c),
                          ),
                        ),
                      ),
                      child: const Text('面板'),
                    ),
                    const TextButton(onPressed: null, child: Text('已禁用')),
                  ]),
                  const MozeSectionHeader('加载与反馈'),
                  const MozeBotListSkeleton(count: 1),
                  MozeFeedback(
                    title: '同步失败',
                    error: true,
                    message: '设备离线',
                    actionLabel: '重试',
                    onAction: () => ScaffoldMessenger.of(context).showSnackBar(
                      const SnackBar(content: Text('已触发本地示例')),
                    ),
                  ),
                  const MozeSectionHeader('导航'),
                  FloatingDock(
                    selectedIndex: _pageIndex,
                    labels: const ['会话', '工作台', '设备'],
                    icons: const [
                      (Icons.chat_bubble_outline, Icons.chat_bubble),
                      (Icons.workspaces_outlined, Icons.workspaces),
                      (Icons.devices_outlined, Icons.devices),
                    ],
                    onSelected: (index) => setState(() => _pageIndex = index),
                  ),
                  const MozeSectionHeader('字阶 · Type'),
                  for (final style in AppTextStyle.values)
                    Text('中 Aa 08', style: style.of(context)),
                  Text('09:42 · 123,456', style: MozeStyle.time(context)),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}
