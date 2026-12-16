import 'dart:async';

import 'package:fl_clash/ui/segmented_control.dart';
import 'package:fl_clash/ui/shape.dart';
import 'package:fl_clash/ui/surface.dart';
import 'package:fl_clash/ui/typography.dart';
import 'package:flutter/gestures.dart' show DragStartBehavior;
import 'package:material_ui/material_ui.dart';

import '../app_icon.dart';
import 'moze_anchored_menu.dart';
import 'moze_product_components.dart';
import 'moze_product_motion.dart';
import 'moze_skeleton.dart';

typedef MozeInboxText = String Function(String en, String zh);
typedef MozeInboxEntry = Map<String, Object?>;
typedef MozeInboxRowBuilder = Widget Function(Map<String, Object?>);

/// The caller owns search results, sorting, caps, workspace and all mutations.
/// Keep a single scrollable. Bot rows (including an expanded list) and thread
/// rows are built lazily instead of clipping one large card around a Column.
class MozeInboxList extends StatelessWidget {
  const MozeInboxList({
    super.key,
    required this.text,
    required this.onRefresh,
    required this.header,
    required this.search,
    required this.query,
    required this.onQuery,
    required this.filter,
    required this.onFilter,
    required this.botsCount,
    required this.bots,
    required this.botHeader,
    required this.botBuilder,
    required this.threads,
    required this.threadBuilder,
    required this.loading,
    this.botState,
    this.botFooter,
    this.footer,
  });

  final MozeInboxText text;
  final RefreshCallback onRefresh;
  final List<Widget> header;
  final TextEditingController search;
  final String query;
  final ValueChanged<String> onQuery;
  final String filter;
  final ValueChanged<String> onFilter;
  final int botsCount;
  final bool loading;
  final List<MozeInboxEntry> bots, threads;
  final Widget botHeader;
  final Widget? botState, botFooter, footer;
  final MozeInboxRowBuilder botBuilder, threadBuilder;

  void _clear() {
    search.clear();
    onQuery('');
  }

  @override
  Widget build(BuildContext context) {
    final t = text;
    final searching = query.trim().isNotEmpty;
    final showBots = searching ? bots.isNotEmpty : filter != 'recent';
    final showThreads = searching ? threads.isNotEmpty : filter != 'bots';
    final noMatch = searching && !showBots && !showThreads;
    final color = Theme.of(context).colorScheme;
    final searchBorder = AppShape.input.copyWith(
      borderSide: BorderSide.none,
      borderRadius: AppRadius.full,
    );
    Widget section(Widget child) => SliverToBoxAdapter(child: child);
    Widget rows(List<MozeInboxEntry> entries, MozeInboxRowBuilder builder) {
      Widget row(int i) => DecoratedBox(
            decoration: ShapeDecoration(
              color: SurfaceLevel.card.colorOf(color),
              shape: AppShape.vertical(
                top: i == 0 ? AppCorner.md : 0,
                bottom: i == entries.length - 1 ? AppCorner.md : 0,
              ),
            ),
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: 10),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  builder(entries[i]),
                  if (i + 1 < entries.length)
                    MozeStyle.divider(context, indent: 52),
                ],
              ),
            ),
          );
      return SliverList.builder(
        itemCount: entries.length,
        itemBuilder: (_, i) => row(i),
      );
    }

    final filters = {
      'all': t('All', '全部'),
      'bots': t('Bots ($botsCount)', '助手 ($botsCount)'),
      'recent': t('Recent', '最近'),
    };
    final insets = MediaQuery.paddingOf(context);
    return RefreshIndicator(
      edgeOffset: insets.top,
      onRefresh: onRefresh,
      child: CustomScrollView(
        physics: const AlwaysScrollableScrollPhysics(),
        keyboardDismissBehavior: ScrollViewKeyboardDismissBehavior.onDrag,
        slivers: [
          section(SizedBox(height: insets.top + 8)),
          for (final sliver in <Widget>[
            section(Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: header,
            )),
            // Separate anchored child so that hiding Continue / Away does
            // not dispose EditableText or reset an active IME composition.
            section(TextField(
              key: const ValueKey('mobile-chats-search'),
              controller: search,
              style: AppTextStyle.body.of(context),
              textInputAction: TextInputAction.search,
              onChanged: onQuery,
              decoration: InputDecoration(
                filled: true,
                isDense: true,
                hoverColor: Colors.transparent,
                fillColor: context.raisedSurfaceLevel.colorOf(color),
                prefixIconColor: WidgetStateColor.resolveWith((states) =>
                    states.contains(WidgetState.focused)
                        ? color.primary
                        : color.onSurfaceVariant),
                hintText: t('Find bot or conversation…', '搜索助手或对话'),
                hintMaxLines: 1,
                contentPadding:
                    const EdgeInsets.symmetric(vertical: MozeStyle.gap),
                prefixIcon: const Center(
                  child: SizedBox.square(
                    dimension: MozeStyle.iconSize,
                    child: AppIcon(Icons.search, size: MozeStyle.iconSize),
                  ),
                ),
                prefixIconConstraints:
                    const BoxConstraints.tightFor(width: 48, height: 48),
                suffixIcon: search.text.isEmpty
                    ? null
                    : IconButton(
                        tooltip: t('Clear', '清除'),
                        onPressed: _clear,
                        icon: const AppIcon(Icons.close, size: 18),
                      ),
                border: searchBorder,
                enabledBorder: searchBorder,
                focusedBorder: searchBorder.copyWith(
                    borderSide: BorderSide(color: color.primary, width: 2)),
              ),
            )),
            if (!searching)
              section(Padding(
                padding: const EdgeInsets.only(top: 10, bottom: 4),
                child: SegmentedControl<String>(
                  segments: [for (final e in filters.entries) (e.key, e.value)],
                  value: filter,
                  onChanged: onFilter,
                  keyFor: (id) => ValueKey('mobile-filter-$id'),
                ),
              )),
            if (noMatch)
              section(loading && botsCount == 0
                  ? _ColdRows(label: t('Loading conversations', '加载会话'))
                  : botState ??
                      MozeFeedback(
                        icon: Icons.search,
                        title: t('No matching bots or conversations.',
                            '没有匹配的助手或会话。'),
                        actionLabel: t('Clear filter', '清除筛选'),
                        onAction: _clear,
                      )),
            if (showBots) ...[
              section(botHeader),
              if (loading && botsCount == 0)
                section(_ColdRows(label: t('Loading bots', '加载助手')))
              else if (bots.isEmpty && botState != null)
                section(botState!)
              else
                rows(bots, botBuilder),
              if (botFooter != null) section(botFooter!),
            ],
            if (showThreads) ...[
              section(MozeSectionHeader(t('Recent conversations', '最近会话'))),
              if (threads.isNotEmpty)
                rows(threads, threadBuilder)
              else if (!showBots && loading)
                section(_ColdRows(label: t('Loading conversations', '加载会话')))
              else if (!showBots && botsCount == 0 && botState != null)
                section(botState!)
              else if (!loading && botsCount > 0)
                section(MozeFeedback(
                  icon: Icons.chat_bubble_outline,
                  title: t('No recent conversations', '还没有最近会话'),
                  actionLabel: t('Choose a bot', '选择助手'),
                  onAction: () => onFilter('bots'),
                )),
            ],
            if (footer != null) section(footer!),
          ])
            SliverPadding(
              padding: const EdgeInsets.symmetric(horizontal: 16),
              sliver: sliver,
            ),
          section(SizedBox(height: insets.bottom + 28)),
        ],
      ),
    );
  }
}

class _ColdRows extends StatelessWidget {
  const _ColdRows({required this.label});
  final String label;
  @override
  Widget build(BuildContext context) {
    return Semantics(
      label: label,
      liveRegion: true,
      child: const MozeBotListSkeleton(count: 3),
    );
  }
}

/// updatedAt / lastActivityAt are millisecond timestamps in Moze's bridge.
/// Missing, zero, and malformed values stay absent. Use calendar days, not
/// elapsed 24-hour windows, so a DST change doesn't alter the label.
String mozeInboxTime(Object? raw, DateTime now, MozeInboxText text) {
  if (raw is! num || !raw.isFinite || raw <= 0 || raw > 8640000000000000) {
    return '';
  }
  final date = DateTime.fromMillisecondsSinceEpoch(raw.toInt());
  String two(int n) => '$n'.padLeft(2, '0');
  final age = DateTime.utc(now.year, now.month, now.day)
      .difference(DateTime.utc(date.year, date.month, date.day))
      .inDays;
  if (age == 0) return '${two(date.hour)}:${two(date.minute)}';
  if (age == 1) return text('Yesterday', '昨天');
  return date.year == now.year
      ? '${date.month}/${date.day}'
      : '${date.year}/${date.month}/${date.day}';
}

enum MozeInboxAction {
  open,
  edit,
  avatar,
  deleteBot,
  pin,
  unpin,
  archive,
  restore
}

/// No conversation action is applied as part of a gesture. A swipe, long
/// press, secondary click or keyboard-accessible button opens the same menu.
class MozeInboxRow extends StatefulWidget {
  const MozeInboxRow({
    super.key,
    required this.text,
    required this.data,
    required this.title,
    required this.subtitle,
    required this.identity,
    required this.onOpen,
    this.onAction,
    this.isBot = false,
    this.activeLabel,
    this.selected = false,
    this.scope,
    this.allowArchive = false,
    this.compact = false,
  });

  final MozeInboxText text;
  final MozeInboxEntry data;
  final String title, subtitle;
  final Widget identity;
  final Future<void> Function() onOpen;
  final Future<void> Function(MozeInboxAction)? onAction;
  final bool isBot, selected, allowArchive, compact;
  final String? activeLabel, scope;

  String get id => (data[isBot ? 'id' : 'threadId'] ?? '').toString();
  Object get token => (scope, isBot, id, data['groupId'], data['botId']);
  @override
  State<MozeInboxRow> createState() => _MozeInboxRowState();
}

class _MozeInboxRowState extends State<MozeInboxRow>
    with SingleTickerProviderStateMixin {
  late final _swipe = AnimationController(
      vsync: this,
      duration: MozeMotion.release,
      reverseDuration: MozeMotion.release);
  bool _engaged = false;
  bool _swiping = false;
  bool get _busy => widget.activeLabel?.isNotEmpty == true;
  bool get _canAct => widget.onAction != null && widget.id.isNotEmpty;

  @override
  void didUpdateWidget(MozeInboxRow oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.token != widget.token) {
      _engaged = false;
      _swiping = false;
      _swipe.reset();
    }
  }

  @override
  void dispose() {
    _swipe.dispose();
    super.dispose();
  }

  Future<void> _open() async {
    if (_engaged || ModalRoute.of(context)?.isCurrent == false) return;
    final target = widget.token;
    _engaged = true;
    try {
      await widget.onOpen();
    } finally {
      if (mounted && widget.token == target) _engaged = false;
    }
  }

  List<MozeInboxAction> get _actions {
    if (widget.isBot) {
      return [
        MozeInboxAction.edit,
        MozeInboxAction.avatar,
        MozeInboxAction.deleteBot
      ];
    }
    final pinned = widget.data['pinned'];
    // The current home snapshot can omit the pinned flag. Do not infer a
    // toggle from missing data; expose idempotent, explicitly named commands.
    return [
      MozeInboxAction.open,
      if (pinned != true) MozeInboxAction.pin,
      if (pinned != false) MozeInboxAction.unpin,
      if (widget.allowArchive && !_busy)
        widget.data['archived'] == true
            ? MozeInboxAction.restore
            : MozeInboxAction.archive,
    ];
  }

  PopupMenuItem<MozeInboxAction> _item(MozeInboxAction action) {
    final t = widget.text;
    final (glyph, label) = switch (action) {
      MozeInboxAction.open => (
          Icons.chat_bubble_outline,
          t('Open conversation', '打开对话')
        ),
      MozeInboxAction.edit => (Icons.edit_outlined, t('Edit bot', '编辑机器人')),
      MozeInboxAction.avatar => (
          Icons.tune_rounded,
          t('Avatar settings', '头像设置')
        ),
      MozeInboxAction.deleteBot => (
          Icons.delete_outline,
          t('Delete bot', '删除机器人')
        ),
      MozeInboxAction.pin => (Icons.push_pin, t('Pin', '置顶')),
      MozeInboxAction.unpin => (Icons.push_pin_outlined, t('Unpin', '取消置顶')),
      MozeInboxAction.archive => (
          Icons.archive_outlined,
          t('Archive conversation', '归档会话')
        ),
      MozeInboxAction.restore => (
          Icons.unarchive_outlined,
          t('Restore conversation', '恢复会话')
        ),
    };
    final tint = action == MozeInboxAction.deleteBot
        ? Theme.of(context).colorScheme.error
        : null;
    return PopupMenuItem(
      value: action,
      child: Row(children: [
        AppIcon(glyph, size: 19, color: tint),
        const SizedBox(width: MozeStyle.inset),
        Flexible(
            child: Text(label,
                style: AppTextStyle.subheadline
                    .of(context)
                    .copyWith(color: tint))),
      ]),
    );
  }

  Future<void> _menu([Offset? point]) async {
    if (!_canAct || _engaged || ModalRoute.of(context)?.isCurrent == false) {
      return;
    }
    final row = context.findRenderObject();
    if (row is! RenderBox || !row.attached || !row.hasSize) return;
    final trigger = point ??
        row.localToGlobal(Offset(
          Directionality.of(context) == TextDirection.rtl
              ? 24
              : row.size.width - 24,
          row.size.height / 2,
        ));
    final target = widget.token;
    _engaged = true;
    try {
      final action = await showMozeAnchoredMenu<MozeInboxAction>(
        context: context,
        globalPosition: trigger,
        requestFocus: true,
        items: _actions.map(_item).toList(),
      );
      if (!mounted ||
          widget.token != target ||
          action == null ||
          !_canAct ||
          !_actions.contains(action)) {
        return;
      }
      if (action == MozeInboxAction.open) {
        await widget.onOpen();
      } else {
        await widget.onAction!(action);
      }
    } finally {
      if (mounted && widget.token == target) _engaged = false;
    }
  }

  void _endDrag({bool cancel = false}) {
    if (!_swiping) return;
    _swiping = false;
    final open = !cancel && _swipe.value >= .72;
    if (MediaQuery.disableAnimationsOf(context)) {
      _swipe.reset();
    } else {
      _swipe.reverse();
    }
    if (open) unawaited(_menu());
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final color = theme.colorScheme;
    final t = widget.text;
    final data = widget.data;
    final desktop = theme.platform == TargetPlatform.macOS;
    final reduced = MediaQuery.disableAnimationsOf(context);
    final direction =
        Directionality.of(context) == TextDirection.rtl ? -1.0 : 1.0;
    final time = mozeInboxTime(
      widget.isBot
          ? data['lastActivityAt']
          : data['updatedAt'] ?? data['updated'],
      DateTime.now(),
      t,
    );
    final raw = data['unreadCount'] ?? data['unread'];
    final count = raw is int && raw > 0 ? raw : 0;
    final unread = raw == true || count > 0;
    final isBot = widget.isBot;
    final item = isBot ? 'bot' : 'thread';
    final pinned = !isBot && data['pinned'] == true;
    final id = widget.id;
    final tapSize = MozeStyle.controlTarget(theme.platform);
    final surface = context.surfaceLevel.colorOf(color);
    final presenceBackground = widget.selected
        ? Color.alphaBlend(color.primary.withValues(alpha: .12), surface)
        : surface;
    final hasActions = _canAct;
    final enableSwipe = hasActions && !isBot && !desktop;
    final row = Semantics(
      selected: widget.selected,
      child: Material(
        color: widget.selected
            ? color.primary.withValues(alpha: .12)
            : Colors.transparent,
        shape: widget.selected ? AppShape.md : null,
        child: InkWell(
          key: ValueKey('$item-tile-$id'),
          customBorder: AppShape.md,
          onTap: _open,
          onLongPress: hasActions ? _menu : null,
          onSecondaryTapUp: hasActions ? (d) => _menu(d.globalPosition) : null,
          child: Padding(
            padding: EdgeInsets.symmetric(vertical: widget.compact ? 4 : 6),
            child: Row(children: [
              SizedBox.square(
                dimension: widget.compact ? 30 : 40,
                child: Stack(
                  clipBehavior: Clip.none,
                  alignment: Alignment.center,
                  children: [
                    widget.identity,
                    if (_busy || (isBot && data['online'] == true))
                      PositionedDirectional(
                        bottom: 0,
                        end: 0,
                        child: IgnorePointer(
                          child: MozePresenceMark(
                            key: ValueKey((widget.token, _busy)),
                            running: _busy,
                            label: t('Online', '在线'),
                            compact: widget.compact,
                            background: presenceBackground,
                          ),
                        ),
                      ),
                  ],
                ),
              ),
              SizedBox(width: widget.compact ? 8 : 12),
              Expanded(child: LayoutBuilder(builder: (context, box) {
                final scale = MediaQuery.textScalerOf(context).scale(14) / 14;
                final narrow = box.maxWidth < 178 * scale;
                final stamp = Text(time,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: MozeStyle.time(context));
                final title = Text(widget.title,
                    maxLines: narrow ? 2 : 1,
                    overflow: TextOverflow.ellipsis,
                    style: (widget.compact
                            ? AppTextStyle.subheadline
                            : AppTextStyle.body)
                        .of(context, emphasized: unread || widget.selected)
                        .copyWith(color: color.onSurface));
                return Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Row(children: [
                      Expanded(child: title),
                      if (pinned)
                        Padding(
                          padding: const EdgeInsetsDirectional.only(start: 4),
                          child: AppIcon(Icons.push_pin,
                              size: 14,
                              semanticLabel: t('Pinned', '已置顶'),
                              color: color.primary),
                        ),
                      if (!narrow && time.isNotEmpty) ...[
                        const SizedBox(width: 8),
                        stamp,
                      ],
                    ]),
                    if (_busy || widget.subtitle.isNotEmpty || unread)
                      Padding(
                        padding: const EdgeInsets.only(top: 2),
                        child: Row(children: [
                          Expanded(
                              child: _busy
                                  ? MozeStatusLabel(widget.activeLabel!,
                                      tone: MozeTone.active,
                                      detail: widget.subtitle,
                                      maxLines: narrow ? 2 : 1)
                                  : Text(widget.subtitle,
                                      maxLines: narrow ? 2 : 1,
                                      overflow: TextOverflow.ellipsis,
                                      style: MozeStyle.metadata(context))),
                          if (unread)
                            Padding(
                              padding:
                                  const EdgeInsetsDirectional.only(start: 6),
                              child: Semantics(
                                label: count > 0
                                    ? t('$count unread', '$count 条未读')
                                    : t('Unread', '未读'),
                                excludeSemantics: true,
                                child: DecoratedBox(
                                  decoration: ShapeDecoration(
                                      color: color.error, shape: AppShape.full),
                                  child: count == 0
                                      ? const SizedBox.square(dimension: 8)
                                      : Padding(
                                          padding: const EdgeInsets.symmetric(
                                              horizontal: 6, vertical: 1),
                                          child: Text(
                                              count > 99 ? '99+' : '$count',
                                              style: AppTextStyle.caption1
                                                  .of(context, emphasized: true)
                                                  .copyWith(
                                                      fontFeatures:
                                                          MozeStyle.figures,
                                                      color: color.onError)),
                                        ),
                                ),
                              ),
                            ),
                        ]),
                      ),
                    if (narrow && time.isNotEmpty) stamp,
                  ],
                );
              })),
              if (hasActions)
                IconButton(
                  key: ValueKey('$item-menu-$id'),
                  tooltip: isBot
                      ? t('Bot settings', '机器人设置')
                      : t('Conversation options', '会话选项'),
                  onPressed: _menu,
                  padding: EdgeInsets.zero,
                  constraints:
                      BoxConstraints.tightFor(width: tapSize, height: tapSize),
                  icon: AppIcon(Icons.more_horiz,
                      size: 19, color: color.onSurfaceVariant),
                ),
            ]),
          ),
        ),
      ),
    );
    if (!enableSwipe) return row;
    return GestureDetector(
      dragStartBehavior: DragStartBehavior.down,
      excludeFromSemantics: true,
      onHorizontalDragStart: (d) {
        if (_engaged) return;
        _swiping = true;
        _swipe.stop();
      },
      onHorizontalDragUpdate: (d) {
        if (_swiping) _swipe.value -= direction * d.delta.dx / 64;
      },
      onHorizontalDragEnd: (_) => _endDrag(),
      onHorizontalDragCancel: () => _endDrag(cancel: true),
      child: AnimatedBuilder(
        animation: _swipe,
        child: row,
        builder: (context, child) {
          return Transform.translate(
            offset: reduced
                ? Offset.zero
                : Offset(-direction * _swipe.value * 24, 0),
            transformHitTests: false,
            child: child,
          );
        },
      ),
    );
  }
}
