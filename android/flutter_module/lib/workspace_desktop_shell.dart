export 'core/workspace_viewport.dart';
import 'dart:async';
import 'widgets/paired_phone_workspace.dart' show MozeInlinePhoneController;
import 'widgets/moze_desk_section.dart';
import 'dart:math' as math;
import 'dart:ui' show lerpDouble;

import 'package:fl_clash/ui/shape.dart';
import 'package:fl_clash/ui/typography.dart';
import 'package:fl_clash/ui/surface.dart';
import 'package:flutter/foundation.dart'
    show TargetPlatform, defaultTargetPlatform;
import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

import 'app_icon.dart';
import 'widgets/moze_display_title.dart';
import 'widgets/moze_appearance.dart';
import 'widgets/paired_phone_workspace.dart' show MozeInlinePhoneController;
import 'widgets/moze_desk_section.dart';
import 'widgets/moze_anchored_menu.dart';
import 'widgets/moze_desktop_chat_split.dart';

export 'widgets/moze_desktop_chat_split.dart';
export 'widgets/moze_desktop_chat_drop.dart';

String _t(BuildContext context, String english, String chinese) =>
    Localizations.localeOf(context).languageCode.toLowerCase().startsWith('zh')
        ? chinese
        : english;

/// Android returns the thread ID directly. The Mac bridge may return the
/// task-creation envelope from the local server; a task ID is not a thread ID.
String? mozeCreatedThreadId(Object? reply) {
  final raw = switch (reply) {
    String id => id,
    {'task': {'threadId': String id}} => id,
    {'threadId': String id} => id,
    _ => '',
  };
  return raw.trim().isEmpty ? null : raw.trim();
}

/// Persistent left navigation & conversation sidebar for desktop windows.
/// Keeps bots, recent conversations, workspace surfaces, and companion status
/// visible at all times so selecting a thread updates the center pane inline.
class MozeDesktopSidebar extends StatelessWidget {
  const MozeDesktopSidebar({
    required this.navIds,
    required this.labelsById,
    required this.iconsById,
    required this.selectedNavId,
    required this.activeChatBotId,
    required this.activeChatThreadId,
    required this.activeChatGroupId,
    required this.bots,
    required this.threads,
    required this.running,
    required this.engineCount,
    required this.unreadCount,
    required this.busyNewBot,
    required this.pairedComputers,
    required this.activeComputerId,
    required this.showWorkspaceSwitcher,
    required this.logoBuilder,
    required this.botAvatarBuilder,
    required this.onSelectNav,
    required this.onSelectBot,
    required this.onSelectThread,
    required this.onNewBot,
    required this.onNewChat,
    this.compact = false,
    this.canExpand = true,
    required this.onOpenWorkspaceSwitcher,
    required this.onOpenCommandPalette,
    required this.onToggleSidebar,
    required this.onOpenRoute,
    required this.onEditLayout,
    this.phoneController,
    this.phoneSection,
    this.phoneRailSection,
    this.workspaceSwitcherAnchorKey,
    super.key,
  });

  final List<String> navIds;
  final Map<String, String> labelsById;
  final Map<String, (IconData, IconData)> iconsById;
  final String selectedNavId;
  final String? activeChatBotId;
  final String? activeChatThreadId;
  final String? activeChatGroupId;
  final List<Map<String, Object?>> bots;
  final List<Map<String, Object?>> threads;
  final bool running;
  final int engineCount;
  final int unreadCount;
  final bool busyNewBot;
  final List<Map<String, Object?>> pairedComputers;
  final String? activeComputerId;
  final bool showWorkspaceSwitcher;
  final Widget Function(double size) logoBuilder;
  final Widget Function(Map<String, Object?> bot, double size) botAvatarBuilder;
  final ValueChanged<String> onSelectNav;
  final ValueChanged<Map<String, Object?>> onSelectBot;
  final ValueChanged<Map<String, Object?>> onSelectThread;
  final VoidCallback onNewBot;
  final VoidCallback? onNewChat;
  final bool compact;
  final bool canExpand;
  final VoidCallback onOpenWorkspaceSwitcher;
  final VoidCallback onOpenCommandPalette;
  final VoidCallback onToggleSidebar;
  final ValueChanged<String> onOpenRoute;
  final VoidCallback onEditLayout;
  final MozeInlinePhoneController? phoneController;
  final Widget? phoneSection;
  final Widget? phoneRailSection;
  final Key? workspaceSwitcherAnchorKey;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final controller = phoneController;
    final inPhone = controller?.viewingPhone == true;
    final inChat = activeComputerId == null &&
        !inPhone &&
        ((activeChatBotId?.isNotEmpty ?? false) ||
            (activeChatGroupId?.isNotEmpty ?? false));
    final remote = activeComputerId != null;
    final activeMac = remote
        ? pairedComputers.where((c) => c['id'] == activeComputerId).firstOrNull
        : null;
    final label = '${activeMac?['label'] ?? ''}'.trim();
    final workspace = !remote
        ? _t(context, 'This device', '本机工作区')
        : activeMac == null
            ? _t(context, 'Mac unavailable', 'Mac 不可用')
            : label.isNotEmpty
                ? label
                : 'Mac';
    final navigation =
        navIds.where((id) => id != 'more').toList(growable: false);
    final workspaceIcon = remote || defaultTargetPlatform == TargetPlatform.macOS ? Icons.laptop_mac : Icons.smartphone_outlined;
    if (compact) {
      return Container(
        key: const ValueKey('desktop-compact-rail'),
        width: 60,
        decoration: BoxDecoration(
          color: MozeAppearanceScope.blurSidebar(context)
              ? SurfaceLevel.page.colorOf(scheme).withValues(alpha: .78)
              : SurfaceLevel.page.colorOf(scheme),
          border: Border(
            right: BorderSide(
              color: scheme.outlineVariant.withValues(alpha: .38),
            ),
          ),
        ),
        child: SafeArea(
          child: ListView(
            key: PageStorageKey(('desktop-rail', activeComputerId)),
            primary: false,
            padding: const EdgeInsets.symmetric(vertical: 8, horizontal: 7),
            children: [
              if (showWorkspaceSwitcher)
                KeyedSubtree(
                  key: workspaceSwitcherAnchorKey,
                  child: IconButton(
                    key: const ValueKey('desktop-workspace-switcher'),
                    tooltip: _t(context, 'Switch workspace: $workspace',
                        '切换工作区：$workspace'),
                    onPressed: onOpenWorkspaceSwitcher,
                    icon: AppIcon(workspaceIcon, size: 19),
                  ),
                ),
              if (canExpand)
                IconButton(
                  key: const ValueKey('desktop-sidebar-expand'),
                  tooltip: _t(context, 'Show sidebar (⌘\\)', '展开侧栏 (⌘\\)'),
                  onPressed: onToggleSidebar,
                  icon: const AppIcon(Icons.vertical_split_outlined, size: 19),
                ),
              IconButton(
                key: const ValueKey('desktop-command-palette-btn'),
                tooltip: _t(context, 'Quick search (⌘K)', '快速命令 (⌘K)'),
                onPressed: onOpenCommandPalette,
                icon: const AppIcon(Icons.search, size: 20),
              ),
              if (phoneRailSection != null) phoneRailSection!,
              IconButton.filledTonal(
                key: const ValueKey('desktop-new-chat'),
                tooltip: _t(context, 'New chat (⌘N)', '新建对话 (⌘N)'),
                onPressed: onNewChat,
                icon: const AppIcon(Icons.add_comment_outlined, size: 19),
              ),
              IconButton(
                key: const ValueKey('desktop-new-assistant'),
                tooltip: _t(context, 'New assistant (⇧⌘N)', '新建助手 (⇧⌘N)'),
                onPressed: busyNewBot ? null : onNewBot,
                icon: const AppIcon(Icons.person_add_alt_1_outlined, size: 19),
              ),
              const Divider(height: 20),
              for (final id in navigation)
                IconButton(
                  key: ValueKey('desktop-rail-$id'),
                  tooltip: labelsById[id] ?? id,
                  isSelected: !inChat &&
                      !inPhone &&
                      activeComputerId == null &&
                      selectedNavId == id,
                  style: ButtonStyle(
                    shape: WidgetStatePropertyAll(_sidebarShape),
                    overlayColor: _sidebarOverlay(scheme),
                    backgroundColor: WidgetStateProperty.resolveWith((states) =>
                        states.contains(WidgetState.selected)
                            ? scheme.onSurface.withValues(alpha: .08)
                            : null),
                  ),
                  icon: AppIcon(iconsById[id]?.$1 ?? Icons.circle_outlined,
                      size: 19),
                  selectedIcon:
                      AppIcon(iconsById[id]?.$2 ?? Icons.circle, size: 19),
                  onPressed: () => onSelectNav(id),
                ),
              const Divider(height: 20),
              IconButton(
                key: const ValueKey('desktop-rail-files'),
                tooltip: _t(context, 'Files', '文件'),
                onPressed: () => onOpenRoute('files'),
                icon: const AppIcon(Icons.folder_outlined, size: 19),
              ),
              IconButton(
                key: const ValueKey('desktop-rail-local-llm'),
                tooltip: _t(context, 'Local Model', '本地说人话模型'),
                onPressed: () => onOpenRoute('local-llm'),
                icon: const AppIcon(Icons.auto_awesome_outlined, size: 19),
              ),
              IconButton(
                tooltip: _t(context, 'Settings', '设置'),
                onPressed: () => onOpenRoute('settings'),
                icon: const AppIcon(Icons.settings_outlined, size: 19),
              ),
            ],
          ),
        ),
      );
    }
    final conversations = threads
        .where((t) => '${t['routineRunId'] ?? ''}'.isEmpty)
        .take(10)
        .toList(growable: false);

    bool isActive(Map<String, Object?> thread) {
      if (!inChat ||
          activeChatThreadId == null ||
          activeChatThreadId!.isEmpty ||
          thread['threadId'] != activeChatThreadId) {
        return false;
      }
      final group = '${thread['groupId'] ?? ''}';
      if (group.isNotEmpty || (activeChatGroupId?.isNotEmpty ?? false)) {
        return group == activeChatGroupId;
      }
      final bot = '${thread['botId'] ?? ''}';
      return bot.isEmpty || bot == activeChatBotId;
    }

    final localRows = <Widget>[
      if (conversations.isNotEmpty) ...[
        _SidebarHeading(_t(context, 'Recent chats', '最近对话')),
        for (final thread in conversations)
          _ThreadRow(
            thread: thread,
            key: ValueKey((
              activeComputerId,
              thread['groupId'],
              thread['botId'],
              thread['threadId']
            )),
            selected: isActive(thread),
            onTap: () => onSelectThread(thread),
          ),
      ],
      if (bots.isNotEmpty) ...[
        _SidebarHeading(_t(context, 'Assistants', '助手')),
        for (final bot in bots.take(8))
          _BotRow(
            bot: bot,
            avatar: botAvatarBuilder(bot, 22),
            selected: activeComputerId == null &&
                inChat &&
                !conversations.any(isActive) &&
                '${bot['id'] ?? ''}' == activeChatBotId &&
                (activeChatThreadId == null ||
                    activeChatThreadId == bot['threadId']),
            onTap: () => onSelectBot(bot),
          ),
      ],
    ];
    final localGroup =
        !remote && localRows.isNotEmpty ? controller?.deviceId : null;
    return Container(
      decoration: BoxDecoration(
        color: MozeAppearanceScope.blurSidebar(context)
            ? SurfaceLevel.page.colorOf(scheme).withValues(alpha: .78)
            : SurfaceLevel.page.colorOf(scheme),
        border: Border(
          right: BorderSide(
            color: scheme.outlineVariant.withValues(alpha: .38),
            width: 1,
          ),
        ),
      ),
      child: SafeArea(
        right: false,
        child: Column(
          children: [
            // Header row: Brand + Cmd+K + Collapse
            Padding(
              padding: const EdgeInsets.fromLTRB(14, 10, 8, 6),
              child: Row(
                children: [
                  logoBuilder(24),
                  const SizedBox(width: 9),
                  Expanded(
                    child: Text(
                      'Moze',
                      style: Theme.of(context).textTheme.titleMedium?.copyWith(
                            fontWeight: FontWeight.w700,
                            letterSpacing: -0.2,
                          ),
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                    ),
                  ),
                  IconButton(
                    key: const ValueKey('desktop-command-palette-btn'),
                    tooltip: _t(context, 'Quick search (⌘K)', '快速命令 (⌘K)'),
                    visualDensity: VisualDensity.compact,
                    constraints:
                        const BoxConstraints(minWidth: 44, minHeight: 44),
                    padding: EdgeInsets.zero,
                    onPressed: onOpenCommandPalette,
                    icon: const AppIcon(Icons.search, size: 18),
                  ),
                  IconButton(
                    key: const ValueKey('desktop-sidebar-toggle'),
                    tooltip:
                        _t(context, 'Collapse sidebar (⌘\\)', '收起侧栏 (⌘\\)'),
                    visualDensity: VisualDensity.compact,
                    constraints:
                        const BoxConstraints(minWidth: 34, minHeight: 34),
                    padding: EdgeInsets.zero,
                    onPressed: onToggleSidebar,
                    icon:
                        const AppIcon(Icons.vertical_split_outlined, size: 18),
                  ),
                ],
              ),
            ),

            if (showWorkspaceSwitcher)
              Padding(
                key: workspaceSwitcherAnchorKey,
                padding: const EdgeInsets.fromLTRB(12, 0, 12, 8),
                child: FocusRing(
                    shape: _sidebarShape,
                    child: Material(
                        color: SurfaceLevel.card.colorOf(scheme),
                        shape: _sidebarShape,
                        child: InkWell(
                          key: const ValueKey('desktop-workspace-switcher'),
                          customBorder: _sidebarShape,
                          overlayColor: _sidebarOverlay(scheme),
                          splashFactory: NoSplash.splashFactory,
                          onTap: onOpenWorkspaceSwitcher,
                          child: Padding(
                            padding: const EdgeInsets.symmetric(
                                horizontal: 10, vertical: 12),
                            child: Row(
                              children: [
                                AppIcon(
                                  workspaceIcon,
                                  size: 16,
                                  color: scheme.primary,
                                ),
                                const SizedBox(width: 8),
                                Expanded(
                                  child: Text(
                                    workspace,
                                    maxLines: 1,
                                    overflow: TextOverflow.ellipsis,
                                    style:
                                        Theme.of(context).textTheme.labelLarge,
                                  ),
                                ),
                                AppIcon(Icons.unfold_more,
                                    size: 16, color: scheme.onSurfaceVariant),
                              ],
                            ),
                          ),
                        ))),
              ),

            // Keep creation controls distinct without a second full-width row.
            Padding(
              padding: const EdgeInsets.fromLTRB(12, 2, 8, 8),
              child: Row(children: [
                Expanded(
                  child: FilledButton.tonalIcon(
                    key: const ValueKey('desktop-new-chat'),
                    onPressed: onNewChat,
                    style: FilledButton.styleFrom(
                      backgroundColor: scheme.primary.withValues(alpha: .10),
                      foregroundColor: Color.lerp(scheme.primary, scheme.onSurface, .32),
                      alignment: AlignmentDirectional.centerStart,
                      padding:
                          const EdgeInsetsDirectional.fromSTEB(11, 9, 8, 9),
                      shape: AppShape.full,
                    ),
                    icon: const AppIcon(Icons.add_comment_outlined, size: 18),
                    label: Text(_t(context, 'New chat', '新建对话'),
                        maxLines: 1, overflow: TextOverflow.ellipsis),
                  ),
                ),
                const SizedBox(width: 5),
                IconButton(
                  key: const ValueKey('desktop-new-assistant'),
                  tooltip: _t(context, 'New assistant (⇧⌘N)', '新建助手 (⇧⌘N)'),
                  onPressed: busyNewBot ? null : onNewBot,
                  icon:
                      const AppIcon(Icons.person_add_alt_1_outlined, size: 18),
                ),
              ]),
            ),

            // Scrollable navigation + bots + recent conversations
            Expanded(
              child: ListView(
                key: PageStorageKey(('desktop-sidebar-list', activeComputerId)),
                primary: false,
                padding: const EdgeInsets.fromLTRB(8, 0, 8, 12),
                children: [
                  if (navigation.isNotEmpty)
                    _MainDestinations(
                        selected:
                            activeComputerId == null && !inChat && !inPhone
                                ? navigation.indexOf(selectedNavId)
                                : -1,
                        rows: [
                          for (final id in navigation)
                            _NavRow(
                              icon: iconsById[id]?.$1 ?? Icons.circle_outlined,
                              selectedIcon: iconsById[id]?.$2 ?? Icons.circle,
                              label: labelsById[id] ?? id,
                              badge: id == 'inbox' && unreadCount > 0
                                  ? '$unreadCount'
                                  : null,
                              selected: activeComputerId == null &&
                                  !inChat &&
                                  !inPhone &&
                                  selectedNavId == id,
                              onTap: () => onSelectNav(id),
                            )
                        ]),
                  if (phoneSection != null) phoneSection!,
                  if (localGroup != null)
                    MozeDeskSection(
                        key: const ValueKey('desk-local-section'),
                        name: 'local',
                        title: _t(context, 'Local workspace', '本机工作区'),
                        icon: Icons.laptop_mac,
                        active: !inPhone,
                        child: Column(
                            mainAxisSize: MainAxisSize.min,
                            crossAxisAlignment: CrossAxisAlignment.stretch,
                            children: localRows))
                  else ...[
                    if (localRows.isNotEmpty)
                      Divider(
                          height: 13,
                          thickness: 0,
                          indent: 10,
                          endIndent: 10,
                          color: scheme.onSurface.withValues(alpha: .10)),
                    ...localRows,
                  ],
                  Divider(
                      height: 13,
                      thickness: 0,
                      indent: 10,
                      endIndent: 10,
                      color: scheme.onSurface.withValues(alpha: .10)),
                  _SidebarHeading(_t(context, 'Tools', '工具')),
                  _NavRow(
                    icon: Icons.folder_outlined,
                    selectedIcon: Icons.folder,
                    label: _t(context, 'Files', '文件'),
                    selected: false,
                    onTap: () => onOpenRoute('files'),
                  ),
                  _NavRow(
                    icon: Icons.public_outlined,
                    selectedIcon: Icons.public,
                    label: _t(context, 'VPS Hosting', 'VPS 网站托管'),
                    selected: false,
                    onTap: () => onOpenRoute('vps-sites'),
                  ),
                  _NavRow(
                    icon: Icons.auto_awesome_outlined,
                    selectedIcon: Icons.auto_awesome_outlined,
                    label: _t(context, 'Local Model', '本地说人话模型'),
                    selected: false,
                    onTap: () => onOpenRoute('local-llm'),
                  ),
                  _NavRow(
                    icon: Icons.devices_outlined,
                    selectedIcon: Icons.devices,
                    label: _t(context, 'Devices & Pairing', '设备与配对'),
                    selected: false,
                    onTap: () => onOpenRoute('devices-add'),
                  ),
                ],
              ),
            ),

            // Footer status & quick tools
            Container(
              padding: const EdgeInsets.fromLTRB(12, 8, 8, 10),
              decoration: BoxDecoration(
                border: Border(
                  top: BorderSide(
                    color: scheme.outlineVariant.withValues(alpha: 0.45),
                  ),
                ),
              ),
              child: Row(
                children: [
                  Expanded(
                    child: InkWell(
                      customBorder: _sidebarShape,
                      overlayColor: _sidebarOverlay(scheme),
                      onTap: () => onOpenRoute('devices'),
                      child: Padding(
                        padding: const EdgeInsets.symmetric(
                            horizontal: 4, vertical: 6),
                        child: Row(
                          children: [
                            Container(
                              width: 8,
                              height: 8,
                              decoration: BoxDecoration(
                                shape: BoxShape.circle,
                                color: running ? scheme.primary : scheme.error,
                              ),
                            ),
                            const SizedBox(width: 8),
                            Expanded(
                              child: Text(
                                running
                                    ? _t(context, '$engineCount engines',
                                        '$engineCount 个引擎就绪')
                                    : _t(context, 'Offline', '服务离线'),
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: Theme.of(context)
                                    .textTheme
                                    .labelMedium
                                    ?.copyWith(color: scheme.onSurfaceVariant),
                              ),
                            ),
                          ],
                        ),
                      ),
                    ),
                  ),
                  IconButton(
                    key: const ValueKey('home-edit-layout'),
                    tooltip: _t(context, 'Customize layout', '自定义布局'),
                    visualDensity: VisualDensity.compact,
                    constraints:
                        const BoxConstraints(minWidth: 32, minHeight: 32),
                    padding: EdgeInsets.zero,
                    onPressed: onEditLayout,
                    icon: const AppIcon(Icons.tune, size: 17),
                  ),
                  IconButton(
                    tooltip: _t(context, 'Settings', '设置'),
                    visualDensity: VisualDensity.compact,
                    constraints:
                        const BoxConstraints(minWidth: 32, minHeight: 32),
                    padding: EdgeInsets.zero,
                    onPressed: () => onOpenRoute('settings'),
                    icon: const AppIcon(Icons.settings_outlined, size: 17),
                  ),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class _SidebarHeading extends StatelessWidget {
  const _SidebarHeading(this.title);

  final String title;

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.fromLTRB(10, 10, 8, 4),
      child: Text(
        title,
        style: AppTextStyle.caption1.of(context, emphasized: true).copyWith(
              color: Theme.of(context).colorScheme.onSurfaceVariant,
            ),
      ),
    );
  }
}

// Presentation adapted from FlClash lib/ui/sidebar.dart. Moze keeps its
// independent width preference, workspace data and compact navigation controls.
final _sidebarShape = AppShape.all(10);
WidgetStateProperty<Color> _sidebarOverlay(ColorScheme colors) =>
    WidgetStateProperty.fromMap({
      WidgetState.pressed: colors.onSurface.withValues(alpha: .06),
      WidgetState.focused: colors.onSurface.withValues(alpha: .10),
      WidgetState.hovered: colors.onSurface.withValues(alpha: .04),
      WidgetState.any: Colors.transparent,
    });

/// The indicator moves within the small navigation group only. Chats and bots
/// below it retain lazy layout and their original workspace/owner keys.
class _MainDestinations extends StatefulWidget {
  const _MainDestinations({required this.selected, required this.rows});
  final int selected;
  final List<Widget> rows;
  @override
  State<_MainDestinations> createState() => _MainDestinationsState();
}

class _MainDestinationsState extends State<_MainDestinations>
    with SingleTickerProviderStateMixin {
  late final _motion = AnimationController(
      vsync: this, value: 1, duration: const Duration(milliseconds: 320));
  late double _startTop = widget.selected.toDouble();
  late double _startBottom = _startTop;

  // Keep both leading and trailing edges at their current coordinates on a
  // second click, instead of restarting at the previous destination.
  (double, double) _edges(int index) {
    final target = index.toDouble();
    final t = _motion.value;
    final lead = Curves.easeOutCubic.transform(math.min(1, t / .6));
    final trail = Curves.easeInOutCubic.transform(math.max(0, (t - .35) / .65));
    final down = target >= (_startTop + _startBottom) / 2;
    return (
      lerpDouble(_startTop, target, down ? trail : lead)!,
      lerpDouble(_startBottom, target, down ? lead : trail)!,
    );
  }

  @override
  void didUpdateWidget(_MainDestinations oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.selected == widget.selected &&
        oldWidget.rows.length == widget.rows.length) {
      return;
    }
    if (oldWidget.selected < 0 ||
        widget.selected < 0 ||
        oldWidget.rows.length != widget.rows.length ||
        MediaQuery.disableAnimationsOf(context)) {
      _motion.value = 1;
    } else {
      final edges = _edges(oldWidget.selected);
      _startTop = edges.$1;
      _startBottom = edges.$2;
      _motion.forward(from: 0);
    }
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (MediaQuery.disableAnimationsOf(context) && _motion.isAnimating) {
      _motion.value = 1;
    }
  }

  @override
  void dispose() {
    _motion.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final scale = MediaQuery.textScalerOf(context);
    final stride = math.max(40.0, 20 + scale.scale(20)) + 4;
    return Stack(children: [
      Column(children: [
        for (final row in widget.rows) SizedBox(height: stride, child: row)
      ]),
      if (widget.selected >= 0)
        AnimatedBuilder(
          animation: _motion,
          builder: (_, child) {
            final (top, bottom) = _edges(widget.selected);
            return PositionedDirectional(
                start: 0,
                top: (stride - 16) / 2 + stride * top,
                width: 3,
                height: 16 + stride * (bottom - top).abs(),
                child: child!);
          },
          child: IgnorePointer(
              child: DecoratedBox(
            key: const ValueKey('desktop-active-marker'),
            decoration: ShapeDecoration(
                shape: AppShape.full,
                color: Theme.of(context).colorScheme.primary),
          )),
        ),
    ]);
  }
}

class _SidebarInk extends StatelessWidget {
  const _SidebarInk(
      {required this.selected,
      required this.onTap,
      required this.child,
      required this.label,
      this.inkKey,
      this.onSecondaryTapUp,
      this.onLongPress});
  final bool selected;
  final String label;
  final Key? inkKey;
  final VoidCallback onTap;
  final GestureTapUpCallback? onSecondaryTapUp;
  final VoidCallback? onLongPress;
  final Widget child;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 2),
      child: Semantics(
        button: true,
        selected: selected,
        onLongPress: onLongPress,
        child: FocusRing(
          shape: _sidebarShape,
          child: Material(
            color: selected
                ? scheme.brightness == Brightness.dark
                    ? scheme.surfaceContainerHigh
                    : scheme.surfaceContainerLowest
                : Colors.transparent,
            shape: _sidebarShape,
            animationDuration: MediaQuery.disableAnimationsOf(context)
                ? Duration.zero
                : const Duration(milliseconds: 150),
            child: InkWell(
              key: inkKey,
              customBorder: _sidebarShape,
              overlayColor: _sidebarOverlay(scheme),
              splashFactory: NoSplash.splashFactory,
              onTap: onTap,
              onLongPress: onLongPress,
              onSecondaryTapUp: onSecondaryTapUp,
              child: Tooltip(
                  message: label,
                  excludeFromSemantics: true,
                  triggerMode: TooltipTriggerMode.manual,
                  child: ConstrainedBox(
                      constraints: const BoxConstraints(minHeight: 44),
                      child: Padding(
                          padding: const EdgeInsets.symmetric(
                              horizontal: 10, vertical: 5),
                          child: child))),
            ),
          ),
        ),
      ),
    );
  }
}

class _NavRow extends StatelessWidget {
  const _NavRow({
    required this.icon,
    required this.selectedIcon,
    required this.label,
    required this.selected,
    required this.onTap,
    this.badge,
  });

  final IconData icon;
  final IconData selectedIcon;
  final String label;
  final bool selected;
  final String? badge;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return _SidebarInk(
      selected: selected,
      onTap: onTap,
      label: label,
      child: Row(children: [
        AppIcon(selected ? selectedIcon : icon,
            size: 20, color: selected ? scheme.primary : scheme.onSurfaceVariant),
        const SizedBox(width: 12),
        Expanded(
            child: Text(label,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: AppTextStyle.subheadline
                    .of(context)
                    .copyWith(color: scheme.onSurface))),
        if (badge != null)
          ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 80),
            child: DecoratedBox(
              decoration:
                  ShapeDecoration(color: scheme.primary, shape: AppShape.full),
              child: Padding(
                  padding:
                      const EdgeInsets.symmetric(horizontal: 6, vertical: 1),
                  child: Text(badge!,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: AppTextStyle.caption2
                          .of(context, emphasized: true)
                          .copyWith(color: scheme.onPrimary))),
            ),
          ),
      ]),
    );
  }
}

class _BotRow extends StatelessWidget {
  const _BotRow(
      {required this.bot,
      required this.avatar,
      required this.selected,
      required this.onTap});
  final Map<String, Object?> bot;
  final Widget avatar;
  final bool selected;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final working = bot['working'] == true || bot['busy'] == true;
    final name = '${bot['name'] ?? 'Assistant'}';
    return _SidebarInk(
      selected: selected,
      onTap: onTap,
      label: name,
      inkKey: ValueKey('sidebar-bot-${bot['id'] ?? ''}'),
      child: Row(children: [
        SizedBox(width: 24, child: Center(child: avatar)),
        const SizedBox(width: 12),
        Expanded(
            child: Text(name,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: AppTextStyle.subheadline
                    .of(context, emphasized: selected)
                    .copyWith(color: scheme.onSurface))),
        if (working)
          Container(
              width: 6,
              height: 6,
              decoration:
                  BoxDecoration(shape: BoxShape.circle, color: scheme.primary)),
      ]),
    );
  }
}

enum _SidebarAction { open, copy }

class _ThreadRow extends StatelessWidget {
  const _ThreadRow(
      {required this.thread,
      required this.selected,
      required this.onTap,
      super.key});

  final Map<String, Object?> thread;
  final bool selected;
  final VoidCallback onTap;

  Future<void> _menu(BuildContext context, String label,
      [Offset? pointer]) async {
    if (ModalRoute.isCurrentOf(context) != true) return;
    final choice = await showMozeAnchoredMenu<_SidebarAction>(
      context: context,
      globalPosition: pointer,
      requestFocus: true,
      items: [
        PopupMenuItem(
          value: _SidebarAction.open,
          child: Text(_t(context, 'Open conversation', '打开对话')),
        ),
        PopupMenuItem(
          value: _SidebarAction.copy,
          child: Text(_t(context, 'Copy title', '复制标题')),
        ),
      ],
    );
    // The row is keyed by workspace, owner and thread, never by its index.
    // A removed row cannot operate on a replacement at the same location.
    if (!context.mounted || ModalRoute.isCurrentOf(context) != true) return;
    if (choice == _SidebarAction.open) {
      onTap();
    } else if (choice == _SidebarAction.copy) {
      await Clipboard.setData(ClipboardData(text: label));
    }
  }

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final title = mozeDisplayTitle(thread['title'], chinese: Localizations.localeOf(context).languageCode == 'zh');
    final botName = '${thread['botName'] ?? ''}'.trim();
    final label = title.isNotEmpty
        ? title
        : (botName.isNotEmpty ? botName : _t(context, 'Chat', '对话'));
    final count = thread['unreadCount'] ?? thread['unread'];
    final unread = count == true || (count is num && count > 0);
    final busy = thread['busy'] == true;
    final pinned = thread['pinned'] == true;
    return CallbackShortcuts(
      bindings: {
        const SingleActivator(LogicalKeyboardKey.f10,
            shift: true, includeRepeats: false): () => _menu(context, label),
        const SingleActivator(LogicalKeyboardKey.contextMenu,
            includeRepeats: false): () => _menu(context, label),
      },
      child: _SidebarInk(
        selected: selected,
        label: label,
        inkKey: ValueKey('sidebar-thread-${thread['threadId'] ?? ''}'),
        onTap: onTap,
        onSecondaryTapUp: (details) =>
            _menu(context, label, details.globalPosition),
        onLongPress: () => _menu(context, label),
        child: Row(children: [
          SizedBox(
              width: 24,
              child: Center(
                  child: AppIcon(
                      pinned
                          ? Icons.push_pin_outlined
                          : Icons.chat_bubble_outline,
                      size: 18,
                      color: scheme.onSurfaceVariant))),
          const SizedBox(width: 12),
          Expanded(
            child: Text(
              label,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: AppTextStyle.subheadline
                  .of(context, emphasized: selected || unread)
                  .copyWith(color: scheme.onSurface),
            ),
          ),
          if (busy)
            AppIcon(Icons.schedule, size: 14, color: scheme.primary),
          if (unread)
            Padding(
              padding: const EdgeInsetsDirectional.only(start: 6),
              child: Semantics(
                label: _t(context, 'Unread', '未读'),
                child: Container(
                    width: 7,
                    height: 7,
                    decoration: BoxDecoration(
                        shape: BoxShape.circle, color: scheme.primary)),
              ),
            ),
        ]),
      ),
    );
  }
}

/// Observe route visibility on a leaf-sized proxy, not the whole workspace.
/// The proxy returns the identical child on route notifications. A real shell
/// update can still replace its child, and a detached workspace fails closed.
final class MozeWorkspaceRouteGuard {
  final _anchor = GlobalKey(debugLabel: 'workspace-route');

  Widget bind(Widget child) => KeyedSubtree(key: _anchor, child: child);

  bool get isCurrent {
    final anchor = _anchor.currentContext;
    return anchor != null &&
        anchor.mounted &&
        ModalRoute.isCurrentOf(anchor) == true;
  }
}

/// Command palette entry executed by [MozeCommandPaletteDialog].
class MozeCommandEntry {
  const MozeCommandEntry({
    required this.title,
    required this.subtitle,
    required this.icon,
    required this.onSelect,
    this.fromPhone = false,
    this.expiresAt,
  });

  final String title;
  final String subtitle;
  final IconData icon;
  final VoidCallback onSelect;
  final bool fromPhone;
  final DateTime? expiresAt;
}

/// Centered `Cmd+K` / `Ctrl+K` quick launcher for bots, chats, and surfaces.
class MozeCommandPaletteDialog extends StatefulWidget {
  const MozeCommandPaletteDialog(
      {required this.entries, this.verifyTemporaryEntries, super.key});

  final List<MozeCommandEntry> entries;
  final Future<bool> Function()? verifyTemporaryEntries;

  @override
  State<MozeCommandPaletteDialog> createState() =>
      _MozeCommandPaletteDialogState();
}

class _MozeCommandPaletteDialogState extends State<MozeCommandPaletteDialog>
    with WidgetsBindingObserver {
  final TextEditingController _query = TextEditingController();
  final _searchFocus = FocusNode(debugLabel: 'Moze command query');
  final _scroll = ScrollController();
  int _selected = 0;
  bool _closed = false;
  final _sample = GlobalKey();
  Timer? _expiryTimer;
  Timer? _scopeTimer;
  bool _showTemporary = true;
  bool _checkingScope = false;
  List<MozeCommandEntry>? _keyboardRows;
  int _scopeGeneration = 0;

  // A delayed Enter should never target the next command after a phone
  // snapshot is revoked. Invalidate synchronously, before the next frame.
  void _resetRows() {
    _scopeGeneration++;
    _keyboardRows = null;
    _selected = 0;
  }

  void _withdrawTemporary() {
    if (!mounted || !_showTemporary || !_hasTemporary) return;
    _scopeTimer?.cancel();
    _expiryTimer?.cancel();
    setState(() {
      _showTemporary = false;
      _resetRows();
    });
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state != AppLifecycleState.resumed) _withdrawTemporary();
  }

  Future<void> _checkScope() async {
    final verify = widget.verifyTemporaryEntries;
    if (!_active || verify == null || _checkingScope || !_showTemporary) {
      return;
    }
    final source = widget.entries;
    _checkingScope = true;
    try {
      if (!await verify() && mounted && identical(source, widget.entries)) {
        _withdrawTemporary();
      }
    } catch (_) {
      if (mounted && identical(source, widget.entries)) _withdrawTemporary();
    } finally {
      _checkingScope = false;
    }
  }

  @override
  void initState() {
    super.initState();
    _observeScope();
  }

  @override
  void didUpdateWidget(MozeCommandPaletteDialog oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (identical(oldWidget.entries, widget.entries)) return;
    _disposeScope();
    _resetRows();
    if (_showTemporary) _observeScope();
  }

  bool _hasTemporary = false;
  DateTime? _expiredThrough;

  DateTime get _scopeTime {
    final now = DateTime.now();
    final cutoff = _expiredThrough;
    return cutoff != null && cutoff.isAfter(now) ? cutoff : now;
  }

  void _observeScope() {
    _hasTemporary = widget.entries.any((entry) => entry.expiresAt != null);
    if (!_hasTemporary) return;
    WidgetsBinding.instance.addObserver(this);
    if (widget.verifyTemporaryEntries != null) {
      _scopeTimer = Timer.periodic(
        const Duration(seconds: 5),
        (_) => unawaited(_checkScope()),
      );
    }
    _scheduleExpiry();
  }

  // File indexes, task indexes and conversations can expire independently.
  // Keep one timer for the next deadline, even with hundreds of results.
  void _scheduleExpiry() {
    final now = _scopeTime;
    DateTime? earliest;
    for (final entry in widget.entries) {
      final deadline = entry.expiresAt;
      if (deadline != null &&
          deadline.isAfter(now) &&
          (earliest == null || deadline.isBefore(earliest))) {
        earliest = deadline;
      }
    }
    final deadline = earliest;
    if (deadline == null) {
      _scopeTimer?.cancel();
      return;
    }
    _expiryTimer = Timer(deadline.difference(now), () {
      if (!mounted || !_showTemporary) return;
      _expiredThrough = deadline;
      setState(_resetRows);
      _scheduleExpiry();
    });
  }

  void _disposeScope() {
    if (_hasTemporary) WidgetsBinding.instance.removeObserver(this);
    _hasTemporary = false;
    _expiryTimer?.cancel();
    _scopeTimer?.cancel();
    _expiryTimer = _scopeTimer = null;
  }

  @override
  void dispose() {
    _scroll.dispose();
    _searchFocus.dispose();
    _disposeScope();
    _query.dispose();
    super.dispose();
  }

  List<MozeCommandEntry> get _filtered {
    final q = _query.text.trim().toLowerCase();
    // Most opens are local. No expiry or query means no scan or list copy.
    if (q.isEmpty && !_hasTemporary && _showTemporary) return widget.entries;
    final now = _scopeTime;
    return widget.entries
        .where((e) =>
            (e.expiresAt == null ||
                (_showTemporary && e.expiresAt!.isAfter(now))) &&
            (q.isEmpty ||
                e.title.toLowerCase().contains(q) ||
                e.subtitle.toLowerCase().contains(q)))
        .toList(growable: false);
  }

  bool get _active =>
      mounted && !_closed && ModalRoute.isCurrentOf(context) == true;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    // A row at the end of the old viewport may fall outside a shorter window.
    // Wait for the new layout (including text scale) before measuring its extent.
    if (_selected > 0) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (_active) _revealSelection();
      });
    }
  }

  bool get _composing =>
      _query.value.isComposingRangeValid && !_query.value.composing.isCollapsed;

  void _run(int index, {MozeCommandEntry? expected}) {
    // A platform submit can arrive while the dismissed route is animating out.
    if (!_active) return;
    final rows = _keyboardRows;
    if (rows == null || index < 0 || index >= rows.length) return;
    final items = _filtered;
    if (index >= items.length ||
        !identical(expected ?? rows[index], items[index])) {
      return;
    }
    _closed = true;
    Navigator.of(context).pop();
    items[index].onSelect();
  }

  void _move(int direction, {required bool page}) {
    final count = _keyboardRows?.length ?? 0;
    if (count == 0) return;
    final pos = _scroll.hasClients ? _scroll.position : null;
    final height = _sample.currentContext?.size?.height;
    final rows =
        pos != null && pos.hasContentDimensions && height != null && height > 0
            ? (pos.viewportDimension / height).floor().clamp(1, count).toInt()
            : 1;
    setState(() {
      _selected = page
          ? (_selected + direction * rows).clamp(0, count - 1).toInt()
          : (_selected + direction) % count;
    });
    _revealSelection();
  }

  void _revealSelection() {
    if (!_scroll.hasClients || !_scroll.position.hasContentDimensions) return;
    final pos = _scroll.position;
    final height = _sample.currentContext?.size?.height;
    if (height == null) return;
    final top = 6 + _selected * height;
    final bottom = top + height;
    if (top < pos.pixels || bottom > pos.pixels + pos.viewportDimension) {
      final target = top < pos.pixels || height >= pos.viewportDimension
          ? top
          : bottom - pos.viewportDimension;
      _scroll.jumpTo(target.clamp(0.0, pos.maxScrollExtent).toDouble());
    }
  }

  KeyEventResult _key(FocusNode node, KeyEvent event) {
    if (event is KeyUpEvent || !_active) return KeyEventResult.ignored;
    final key = event.logicalKey;
    final keyboard = HardwareKeyboard.instance;
    final command = keyboard.isMetaPressed || keyboard.isControlPressed;
    final search = command &&
        !keyboard.isShiftPressed &&
        !keyboard.isAltPressed &&
        (key == LogicalKeyboardKey.keyF || key == LogicalKeyboardKey.keyK);
    final escape = key == LogicalKeyboardKey.escape;
    final tab = key == LogicalKeyboardKey.tab;
    final submit = key == LogicalKeyboardKey.enter ||
        key == LogicalKeyboardKey.numpadEnter;
    final up =
        key == LogicalKeyboardKey.arrowUp || key == LogicalKeyboardKey.pageUp;
    final down = key == LogicalKeyboardKey.arrowDown ||
        key == LogicalKeyboardKey.pageDown;
    if (_searchFocus.hasFocus &&
        _composing &&
        (search || escape || submit || up || down || tab)) {
      // Preserve the OS candidate window; ignoring Escape would dismiss our dialog.
      return KeyEventResult.skipRemainingHandlers;
    }
    if (search) {
      if (event is KeyDownEvent) {
        _searchFocus.requestFocus();
        _query.selection =
            TextSelection(baseOffset: 0, extentOffset: _query.text.length);
      }
    } else if (escape) {
      if (event is KeyDownEvent) {
        _closed = true;
        Navigator.of(context).pop();
      }
    } else if (!_searchFocus.hasFocus ||
        command ||
        keyboard.isShiftPressed ||
        keyboard.isAltPressed) {
      // Tabbed-to rows own Enter. Leave modified arrows to native text selection.
      return KeyEventResult.ignored;
    } else if (tab && _query.text.isNotEmpty) {
      // The old first row is still mounted immediately after filtering.
      // Traverse only once the replacement rows have received their keys.
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (_active && _searchFocus.hasFocus) _searchFocus.nextFocus();
      });
      WidgetsBinding.instance.ensureVisualUpdate();
    } else if (submit) {
      if (event is KeyDownEvent) _run(_selected);
    } else if (up || down) {
      _move(up ? -1 : 1,
          page: key == LogicalKeyboardKey.pageUp ||
              key == LogicalKeyboardKey.pageDown);
    } else {
      return KeyEventResult.ignored;
    }
    return KeyEventResult.handled;
  }

  @override
  Widget build(BuildContext context) => Focus(
        canRequestFocus: false,
        onKeyEvent: _key,
        child: Actions(
          actions: {
            // macOS can send cancelOperation: after the hardware Escape.
            DismissIntent: CallbackAction<DismissIntent>(onInvoke: (_) {
              if (_active && !(_searchFocus.hasFocus && _composing)) {
                _closed = true;
                Navigator.of(context).pop();
              }
              return null;
            }),
          },
          child: _dialog(context),
        ),
      );

  Widget _dialog(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final items = _filtered;
    final generation = _scopeGeneration;
    _keyboardRows = items;
    final compact = MediaQuery.sizeOf(context).height < 480;
    final reduced = MediaQuery.disableAnimationsOf(context);
    final compactBadge = MediaQuery.sizeOf(context).width < 460 ||
        MediaQuery.textScalerOf(context).scale(14) > 21;
    return Dialog(
      insetPadding: compact
          ? const EdgeInsets.all(16)
          : const EdgeInsets.symmetric(horizontal: 24, vertical: 48),
      shape: AppShape.xl,
      backgroundColor: SurfaceLevel.floatingOf(scheme).colorOf(scheme),
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 540, maxHeight: 460),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Padding(
              padding: const EdgeInsets.fromLTRB(14, 12, 14, 8),
              child: TextField(
                key: const ValueKey('command-palette-input'),
                focusNode: _searchFocus,
                controller: _query,
                autofocus: true,
                onChanged: (_) {
                  if (_scroll.hasClients) _scroll.jumpTo(0);
                  // Fast typists can press Down + Enter before the next frame.
                  setState(() {
                    _selected = 0;
                    _keyboardRows = _filtered;
                  });
                },
                onSubmitted: (_) {
                  if (mounted &&
                      generation == _scopeGeneration &&
                      !_composing) {
                    _run(_selected);
                  }
                },
                decoration: InputDecoration(
                  prefixIcon: const Center(
                      widthFactor: 1,
                      heightFactor: 1,
                      child: AppIcon(Icons.search, size: 19)),
                  hintText: _t(context, 'Jump to chat, bot, board or setting…',
                      '跳转到对话、机器人、画板或设置…'),
                  filled: true,
                  fillColor:
                      SurfaceLevel.floatingOf(scheme).next.colorOf(scheme),
                  border: AppShape.input.copyWith(borderSide: BorderSide.none),
                  focusedBorder: AppShape.input
                      .copyWith(borderSide: focusRingSide(scheme)),
                  isDense: true,
                ),
              ),
            ),
            const Divider(height: 1),
            Flexible(
              child: items.isEmpty
                  ? Padding(
                      padding: const EdgeInsets.all(24),
                      child: Text(
                        _t(context, 'No matching command.', '没有匹配的条目。'),
                        style: Theme.of(context).textTheme.bodySmall,
                      ),
                    )
                  : ListView.builder(
                      controller: _scroll,
                      // The prototype is laid out offstage at the current text scale.
                      // ListTile determines its own height; key navigation uses it too.
                      prototypeItem: ExcludeSemantics(
                          child: ListTile(
                        key: _sample,
                        dense: true,
                        minTileHeight: 56,
                        leading: const SizedBox.square(dimension: 19),
                        title: Text('Ag 汉',
                            maxLines: 1,
                            style: AppTextStyle.subheadline
                                .of(context, emphasized: true)),
                        subtitle: Text('Ag 汉',
                            maxLines: 1,
                            style: AppTextStyle.caption1.of(context)),
                      )),
                      shrinkWrap: true,
                      padding: const EdgeInsets.symmetric(
                          horizontal: 8, vertical: 6),
                      itemCount: items.length,
                      itemBuilder: (context, index) {
                        final item = items[index];
                        final selected = index == _selected;
                        final fromPhone =
                            item.fromPhone || item.expiresAt != null;
                        final startsGroup = index > 0 &&
                            fromPhone !=
                                (items[index - 1].fromPhone ||
                                    items[index - 1].expiresAt != null);
                        // Reference sidebar separates the selection fill, text
                        // and accent. Saturated primary on dark is not a label.
                        final tone = selected
                            ? Color.lerp(scheme.primary, scheme.onSurface, .42)!
                            : scheme.onSurfaceVariant;
                        final source =
                            fromPhone ? _t(context, 'Mobile', '手机端') : 'Mac';
                        final sourceIcon = fromPhone
                            ? Icons.smartphone_outlined
                            : Icons.laptop_mac;
                        return Semantics(
                            // Cancel a held pointer if filtering replaces this row.
                            key: ValueKey((index, item)),
                            selected: selected,
                            liveRegion: selected,
                            child: AnimatedContainer(
                                duration: reduced
                                    ? Duration.zero
                                    : const Duration(milliseconds: 110),
                                curve: Easing.standard,
                                decoration: ShapeDecoration(
                                    color: selected
                                        ? scheme.onSurface
                                            .withValues(alpha: .08)
                                        : Colors.transparent,
                                    shape: AppShape.all(10)),
                                child: DecoratedBox(
                                  decoration: BoxDecoration(
                                      border: startsGroup && !selected
                                          ? Border(
                                              top: BorderSide(
                                                  width: 0,
                                                  color: scheme.onSurface
                                                      .withValues(alpha: .10)))
                                          : null),
                                  child: Material(
                                      type: MaterialType.transparency,
                                      child: ListTile(
                                        key: ValueKey('command-result-$index'),
                                        selected: selected,
                                        selectedTileColor: Colors.transparent,
                                        selectedColor: scheme.onSurface,
                                        dense: true,
                                        minTileHeight: 56,
                                        shape: AppShape.all(10),
                                        minLeadingWidth: 24,
                                        horizontalTitleGap: 10,
                                        contentPadding:
                                            const EdgeInsets.symmetric(
                                                horizontal: 12),
                                        leading: SizedBox(
                                            width: 24,
                                            child: Center(
                                                widthFactor: 1,
                                                heightFactor: 1,
                                                child: AppIcon(item.icon,
                                                    size: 19, color: tone))),
                                        title: Text(item.title,
                                            style: AppTextStyle.subheadline.of(
                                                context,
                                                emphasized: selected),
                                            maxLines: 1,
                                            overflow: TextOverflow.ellipsis),
                                        subtitle: item.subtitle.isNotEmpty
                                            ? Text(item.subtitle,
                                                style: AppTextStyle.caption1
                                                    .of(context)
                                                    .copyWith(
                                                        color: scheme
                                                            .onSurfaceVariant),
                                                maxLines: 1,
                                                overflow: TextOverflow.ellipsis)
                                            : null,
                                        trailing: Tooltip(
                                            message: source,
                                            child: Container(
                                                key: ValueKey((
                                                  'desk-source',
                                                  index,
                                                  fromPhone
                                                )),
                                                width: compactBadge ? 26 : 76,
                                                height:
                                                    compactBadge ? 26 : null,
                                                padding:
                                                    const EdgeInsets.symmetric(
                                                        horizontal: 4,
                                                        vertical: 3),
                                                decoration: ShapeDecoration(
                                                    shape: AppShape.full,
                                                    color: tone.withValues(
                                                        alpha: .07)),
                                                child: Row(
                                                    mainAxisAlignment:
                                                        MainAxisAlignment
                                                            .center,
                                                    children: [
                                                      AppIcon(sourceIcon,
                                                          size: 14,
                                                          color: tone),
                                                      if (!compactBadge) ...[
                                                        const SizedBox(
                                                            width: 4),
                                                        Flexible(
                                                            child: Text.rich(
                                                                TextSpan(
                                                                    text:
                                                                        source),
                                                                maxLines: 1,
                                                                overflow:
                                                                    TextOverflow
                                                                        .ellipsis,
                                                                style: AppTextStyle
                                                                    .caption2
                                                                    .of(context)
                                                                    .copyWith(
                                                                        color:
                                                                            tone))),
                                                      ],
                                                    ]))),
                                        onTap: () =>
                                            _run(index, expected: item),
                                      )),
                                )));
                      },
                    ),
            ),
          ],
        ),
      ),
    );
  }
}
