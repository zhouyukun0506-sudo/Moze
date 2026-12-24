import 'package:fl_clash/ui/shape.dart';
import 'package:fl_clash/ui/surface.dart';
import 'package:fl_clash/ui/typography.dart';
import 'package:material_ui/material_ui.dart';

import '../app_icon.dart';
import 'moze_product_components.dart';
import 'moze_product_motion.dart';

typedef WorkbenchFilter = ({String id, String label, int count});
typedef _Choice = ({String id, String label, IconData? icon});

/// Scrolls with the task list. The caller owns search/edit state, the normal
/// tab strip and all task operations. No local copy of the active filters.
class WorkbenchCompactHeader extends StatefulWidget {
  const WorkbenchCompactHeader({
    super.key,
    required this.search,
    required this.projects,
    required this.onScope,
    required this.filterBar,
    required this.filters,
    required this.selected,
    required this.onFilter,
    required this.onRefresh,
    required this.onBrief,
    required this.onSchedules,
    required this.onInbox,
    this.onMySchedule,
    this.onFollowUps,
    this.onDelegations,
    this.onPreferences,
    this.onAssistant,
  });

  final Widget search, filterBar;
  final bool projects;
  final ValueChanged<bool> onScope;
  final List<WorkbenchFilter> filters;
  final String selected;
  final ValueChanged<String> onFilter;
  final VoidCallback onRefresh, onSchedules, onInbox;
  final VoidCallback? onBrief;
  final VoidCallback? onMySchedule;
  final VoidCallback? onFollowUps;
  final VoidCallback? onDelegations;
  final VoidCallback? onPreferences;
  final VoidCallback? onAssistant;

  @override
  State<WorkbenchCompactHeader> createState() => _CompactState();
}

enum _Menu { scope, actions, status }

class _CompactState extends State<WorkbenchCompactHeader> {
  bool _presenting = false;

  String t(String en, String zh) =>
      Localizations.localeOf(context).languageCode == 'zh' ? zh : en;

  String _label(WorkbenchFilter e) => '${e.label}  ${e.count}';

  Future<void> _show(_Menu menu, {bool includeScope = false}) async {
    if (_presenting || ModalRoute.isCurrentOf(context) == false) return;
    final scope = widget.projects ? 'projects' : 'tasks';
    final selected = menu == _Menu.status ? widget.selected : scope;
    final choices = <_Choice>[
      if (menu == _Menu.scope || includeScope) ...[
        (id: 'tasks', label: t('AI tasks', 'AI 任务'), icon: Icons.task_alt),
        (
          id: 'projects',
          label: t('Projects', '项目'),
          icon: Icons.folder_outlined
        ),
      ],
      if (menu == _Menu.status)
        for (final e in widget.filters)
          (id: e.id, label: _label(e), icon: null),
      if (menu == _Menu.actions) ...[
        (
          id: 'templates',
          label: t('Briefs', '主动助手'),
          icon: Icons.auto_awesome_outlined
        ),
        if (widget.onMySchedule != null)
          (
            id: 'mySchedule',
            label: t('My schedule', '个人安排'),
            icon: Icons.event_available_outlined
          ),
        if (widget.onFollowUps != null)
          (
            id: 'followUps',
            label: t('Follow-ups', '跟进'),
            icon: Icons.fact_check_outlined
          ),
        if (widget.onDelegations != null)
          (
            id: 'delegations',
            label: t('Delegate to Mac', '跨设备委托'),
            icon: Icons.devices_other_outlined
          ),
        if (widget.onPreferences != null)
          (
            id: 'preferences',
            label: t('Personal preferences', '个人偏好'),
            icon: Icons.tune_rounded
          ),
        if (widget.onAssistant != null)
          (
            id: 'assistant',
            label: t('Proactive rules', '主动规则'),
            icon: Icons.rule_folder_outlined
          ),
        (
          id: 'schedules',
          label: t('Schedules', '定时任务'),
          icon: Icons.schedule_outlined
        ),
        (id: 'inbox', label: t('Inbox', '收件箱'), icon: Icons.inbox_outlined),
        (id: 'refresh', label: t('Refresh', '刷新'), icon: Icons.refresh),
      ],
    ];
    final briefEnabled = widget.onBrief != null;
    final nav = Navigator.of(context);
    final route = ModalBottomSheetRoute<String>(
      isScrollControlled: true,
      showDragHandle: true,
      useSafeArea: true,
      capturedThemes: InheritedTheme.capture(from: context, to: nav.context),
      barrierLabel: MaterialLocalizations.of(context).modalBarrierDismissLabel,
      sheetAnimationStyle: MozeMotion.sheetStyle(context),
      builder: (sheet) => SafeArea(
        top: false,
        child: SingleChildScrollView(
          padding: const EdgeInsets.fromLTRB(12, 0, 12, MozeStyle.inset),
          child: Column(mainAxisSize: MainAxisSize.min, children: [
            for (final item in choices) ...[
              if (includeScope && item.id == 'templates') const Divider(),
              Semantics(
                selected: item.id == selected,
                child: ListTile(
                  key: ValueKey('work-${item.id}'),
                  minTileHeight: 52,
                  shape: AppShape.md,
                  selectedTileColor: Theme.of(sheet)
                      .colorScheme
                      .primary
                      .withValues(alpha: .09),
                  titleTextStyle: AppTextStyle.callout
                      .of(sheet, emphasized: item.id == selected),
                  leading: item.icon == null ? null : AppIcon(item.icon!),
                  title: Text(item.label),
                  selected: item.id == selected,
                  trailing:
                      item.id == selected ? const Icon(Icons.check) : null,
                  enabled: item.id != 'templates' || briefEnabled,
                  onTap: () {
                    if (ModalRoute.of(sheet)?.isCurrent == true) {
                      Navigator.pop(sheet, item.id);
                    }
                  },
                ),
              ),
            ],
          ]),
        ),
      ),
    );
    _presenting = true;
    try {
      FocusScope.of(context).focusedChild?.unfocus();
      final id = await nav.push(route);
      // The selected action can immediately open another sheet. Wait for the
      // old route to release its focus scope and predictive-back registration.
      await route.completed;
      if (!mounted || id == null || ModalRoute.isCurrentOf(context) == false) {
        return;
      }
      if (menu == _Menu.status) {
        if (id != widget.selected && widget.filters.any((f) => f.id == id)) {
          widget.onFilter(id);
        }
        return;
      }
      switch (id) {
        case 'tasks':
        case 'projects':
          if ((id == 'projects') != widget.projects) {
            widget.onScope(id == 'projects');
          }
        case 'templates':
          widget.onBrief?.call();
        case 'mySchedule':
          widget.onMySchedule?.call();
        case 'followUps':
          widget.onFollowUps?.call();
        case 'delegations':
          widget.onDelegations?.call();
        case 'preferences':
          widget.onPreferences?.call();
        case 'assistant':
          widget.onAssistant?.call();
        case 'schedules':
          widget.onSchedules();
        case 'inbox':
          widget.onInbox();
        case 'refresh':
          widget.onRefresh();
      }
    } finally {
      _presenting = false;
    }
  }

  @override
  Widget build(BuildContext context) {
    final current = widget.filters.firstWhere((e) => e.id == widget.selected);
    final scaled = MediaQuery.textScalerOf(context).scale(14);
    return LayoutBuilder(builder: (context, box) {
      final desktop = Theme.of(context).platform == TargetPlatform.macOS;
      final wide = !desktop &&
          box.maxWidth >= (scaled > 20 ? 680 : 548) &&
          MediaQuery.sizeOf(context).height < 520;
      final large = !desktop && scaled > 17;
      final inlineScope = wide || (!large && box.maxWidth >= 342);
      final scope = _Selector(
        key: const ValueKey('work-scope'),
        label: widget.projects ? t('Projects', '项目') : t('AI tasks', 'AI 任务'),
        onPressed: () => _show(_Menu.scope),
      );
      final status = _Selector(
        key: const ValueKey('work-filter-picker'),
        label: _label(current),
        onPressed: () => _show(_Menu.status),
      );
      return Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
        Row(children: [
          if (inlineScope) ...[
            ConstrainedBox(
              constraints: BoxConstraints(maxWidth: box.maxWidth * .27),
              child: scope,
            ),
            const SizedBox(width: 6),
          ],
          // One path through every breakpoint, including rotation with the IME up.
          Expanded(
              key: const ValueKey('work-search-slot'), child: widget.search),
          if (wide) ...[
            const SizedBox(width: 6),
            ConstrainedBox(
              constraints: BoxConstraints(maxWidth: box.maxWidth * .27),
              child: status,
            ),
          ],
          if (desktop)
            IconButton(
              key: const ValueKey('work-list-refresh'),
              tooltip: t('Refresh', '刷新'),
              icon: const AppIcon(Icons.refresh),
              onPressed: widget.onRefresh,
            ),
          IconButton(
            key: const ValueKey('work-more'),
            tooltip: t('Task options', '任务选项'),
            constraints: const BoxConstraints.tightFor(
                width: MozeStyle.touchTarget, height: MozeStyle.touchTarget),
            visualDensity: VisualDensity.standard,
            icon: const AppIcon(Icons.more_horiz),
            onPressed: () =>
                _show(_Menu.actions, includeScope: !inlineScope && !large),
          ),
        ]),
        if (!wide) ...[
          const SizedBox(height: 4),
          if (large)
            MozeActionRow(children: [scope, status])
          else
            widget.filterBar,
        ],
      ]);
    });
  }
}

class _Selector extends StatelessWidget {
  const _Selector({super.key, required this.label, required this.onPressed});
  final String label;
  final VoidCallback onPressed;

  @override
  Widget build(BuildContext context) => TextButton(
        onPressed: onPressed,
        style: TextButton.styleFrom(
          visualDensity: VisualDensity.standard,
          foregroundColor: Theme.of(context).colorScheme.onSurface,
          minimumSize: const Size.square(MozeStyle.touchTarget),
          padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 6),
          textStyle: AppTextStyle.subheadline.of(context, emphasized: true),
          shape: AppShape.full,
        ),
        child: Row(mainAxisSize: MainAxisSize.min, children: [
          Flexible(child: Text(label)),
          const SizedBox(width: 2),
          const AppIcon(Icons.keyboard_arrow_down, size: MozeStyle.iconSize),
        ]),
      );
}

/// A single painted group inside a lazily built list. Only its end rows
/// clip ink; interior rows have no shadow, saveLayer, or rounded clip.
class WorkbenchGroupRow extends StatelessWidget {
  const WorkbenchGroupRow({
    super.key,
    required this.index,
    required this.count,
    required this.child,
    this.indent = 56,
    this.selected = false,
  });
  final int index, count;
  final double indent;
  final bool selected;
  final Widget child;

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    final first = index == 0, last = index + 1 == count;
    final base = context.raisedSurfaceLevel.colorOf(colors);
    return SurfaceScope(
      level: context.raisedSurfaceLevel,
      child: Material(
        animationDuration: MediaQuery.disableAnimationsOf(context)
            ? Duration.zero
            : MozeMotion.release,
        color: selected
            ? Color.alphaBlend(colors.primary.withValues(alpha: .11), base)
            : base,
        shape: first || last
            ? AppShape.vertical(
                top: first ? AppCorner.lg : 0, bottom: last ? AppCorner.lg : 0)
            : null,
        clipBehavior: first || last ? Clip.antiAlias : Clip.none,
        child: Column(mainAxisSize: MainAxisSize.min, children: [
          child,
          if (!last) MozeStyle.divider(context, indent: indent),
        ]),
      ),
    );
  }
}
