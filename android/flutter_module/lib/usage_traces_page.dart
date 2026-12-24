import 'package:fl_clash/ui/shape.dart';
export 'widgets/moze_usage_summary.dart';
import 'package:fl_clash/ui/surface.dart';
import 'package:fl_clash/ui/segmented_control.dart';
import 'package:fl_clash/ui/typography.dart';
import 'widgets/moze_product_components.dart';
import 'widgets/moze_product_motion.dart';
import 'widgets/workbench_compact_header.dart';
import 'widgets/moze_settings_layout.dart';
import 'dart:async';

import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

import 'app_icon.dart';

const _frontend = MethodChannel('com.openmausbot.android/frontend');

String _tr(BuildContext context, String english, String chinese) =>
    Localizations.localeOf(context).languageCode.toLowerCase().startsWith('zh')
        ? chinese
        : english;

String _duration(int ms) {
  if (ms <= 0) return '—';
  if (ms < 1000) return '${ms}ms';
  if (ms < 60000) return '${(ms / 1000).toStringAsFixed(1)}s';
  final minutes = ms ~/ 60000;
  final seconds = (ms % 60000) / 1000;
  return '${minutes}m ${seconds.toStringAsFixed(0)}s';
}

String _count(int value) {
  if (value >= 1000000) return '${(value / 1000000).toStringAsFixed(1)}M';
  if (value >= 1000) return '${(value / 1000).toStringAsFixed(1)}K';
  return '$value';
}

String _money(num? value) =>
    value == null ? '—' : '\$${value.toStringAsFixed(value < 0.01 ? 4 : 2)}';

String _day(int at) {
  final date = DateTime.fromMillisecondsSinceEpoch(at);
  String two(int value) => value.toString().padLeft(2, '0');
  return '${two(date.month)}-${two(date.day)} ${two(date.hour)}:${two(date.minute)}';
}

String _sourceLabel(BuildContext context, String source) => switch (source) {
      'person' => _tr(context, 'You', '你'),
      'owner' => _tr(context, 'Owner', '所有者'),
      'routine' => _tr(context, 'Routine', '例程'),
      'bot' => _tr(context, 'Bot', '机器人'),
      'helper' => _tr(context, 'Helper', '助手'),
      _ => source.isEmpty ? _tr(context, 'Run', '运行') : source,
    };

/// Settings -> Usage -> Run traces: the period's runs, one run's detail and
/// the CSV export. Every read goes through the native bridge so the page keeps
/// the app session; nothing here calls a web page.
class UsageTracesPage extends StatefulWidget {
  const UsageTracesPage({super.key});

  @override
  State<UsageTracesPage> createState() => _UsageTracesPageState();
}

class _UsageTracesPageState extends State<UsageTracesPage> {
  int _days = 30;
  bool _loading = true;
  bool _exporting = false;
  String? _error;
  List<Map<String, Object?>> _roots = const [];
  Map<String, Object?> _totals = const {};
  Map<String, Object?> _insights = const {};
  String? _fromDay;
  String? _toDay;
  int? _next;
  bool _loadingMore = false;

  @override
  void initState() {
    super.initState();
    unawaited(_load());
  }

  Future<void> _load() async {
    setState(() {
      _loading = true;
      _error = null;
    });
    try {
      final payload = await _frontend
          .invokeMapMethod<String, Object?>('getUsageTraces', {'days': _days});
      if (!mounted) return;
      setState(() {
        _roots = _maps(payload?['roots']);
        _totals = _map(payload?['totals']);
        _insights = _map(payload?['insights']);
        _fromDay = payload?['fromDay'] as String?;
        _toDay = payload?['toDay'] as String?;
        _next = (payload?['next'] as num?)?.toInt();
        _error = payload?['error'] as String?;
        _loading = false;
      });
    } on PlatformException catch (error) {
      if (!mounted) return;
      setState(() {
        _error = error.message ??
            _tr(context, 'Run traces could not be loaded.', '无法加载运行记录。');
        _loading = false;
      });
    }
  }

  Future<void> _loadMore() async {
    final offset = _next;
    if (offset == null || _loadingMore) return;
    setState(() => _loadingMore = true);
    try {
      final payload = await _frontend.invokeMapMethod<String, Object?>(
          'getUsageTraces', {'days': _days, 'offset': offset});
      if (!mounted) return;
      setState(() {
        _roots = [..._roots, ..._maps(payload?['roots'])];
        _next = (payload?['next'] as num?)?.toInt();
        _loadingMore = false;
      });
    } on PlatformException catch (error) {
      if (!mounted) return;
      setState(() => _loadingMore = false);
      _notice(error.message ??
          _tr(context, 'More runs could not be loaded.', '无法加载更多运行记录。'));
    }
  }

  Future<void> _export() async {
    if (_exporting) return;
    setState(() => _exporting = true);
    try {
      final payload =
          await _frontend.invokeMapMethod<String, Object?>('exportUsageCsv');
      if (!mounted) return;
      final name = '${payload?['name'] ?? 'usage.csv'}';
      final shared = payload?['shared'] == true;
      _notice(shared
          ? _tr(context, 'Sharing $name', '正在分享 $name')
          : _tr(context, 'Exported $name', '已导出 $name'));
    } on PlatformException catch (error) {
      if (!mounted) return;
      _notice(error.message ??
          _tr(context, 'The CSV could not be exported.', '无法导出 CSV。'));
    } finally {
      if (mounted) setState(() => _exporting = false);
    }
  }

  void _notice(String text) {
    if (!mounted) return;
    showMozeNotice(context, text);
  }

  Future<void> _openRun(Map<String, Object?> root) async {
    final id = '${root['id'] ?? ''}';
    if (id.isEmpty) return;
    final at = (root['startedAt'] as num?)?.toInt() ?? 0;
    await showModalBottomSheet<void>(
      sheetAnimationStyle: MozeMotion.sheetStyle(context),
      context: context,
      isScrollControlled: true,
      showDragHandle: true,
      builder: (sheetContext) => _TraceDetailSheet(
        id: id,
        at: at,
        fallbackTitle: '${root['title'] ?? ''}',
      ),
    );
  }

  static Map<String, Object?> _map(Object? value) =>
      value is Map ? Map<String, Object?>.from(value) : const {};

  static List<Map<String, Object?>> _maps(Object? value) => value is List
      ? value
          .whereType<Map>()
          .map((item) => Map<String, Object?>.from(item))
          .toList(growable: false)
      : const [];

  void _selectWindow(int days) {
    if (_days == days) return;
    // Never keep a previous date range under a new label on error.
    setState(() {
      _days = days;
      _fromDay = _toDay = null;
      _next = null;
      _roots = const [];
      _totals = _insights = const {};
    });
    unawaited(_load());
  }

  Widget _rangePicker(BuildContext context) {
    final ranges = [
      (7, _tr(context, 'Last 7 days', '近 7 天')),
      (30, _tr(context, 'Last 30 days', '近 30 天')),
    ];
    return LayoutBuilder(builder: (context, bounds) {
      // At 320dp/200% the selected right-hand segment scrolled "Last 7"
      // entirely outside the viewport. Keep both actions visible and labelled.
      final scaler = MediaQuery.textScalerOf(context);
      final requiredWidth = scaler.scale(AppTextStyle.subheadline.size) * 12 +
          MozeStyle.touchTarget;
      if (bounds.maxWidth >= requiredWidth) {
        return SegmentedControl<int>(
          segments: ranges,
          value: _days,
          onChanged: _selectWindow,
        );
      }
      return SettingsGroup(
        child: Column(children: [
          for (final (index, (days, label)) in ranges.indexed) ...[
            if (index != 0) MozeStyle.divider(context, indent: MozeStyle.inset),
            MozeSettingRow(
              title: label,
              selected: days == _days,
              showChevron: false,
              onTap: () => _selectWindow(days),
            ),
          ],
        ]),
      );
    });
  }

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return Scaffold(
      appBar: AppBar(
        leading: const BackButton(),
        title: Text(_tr(context, 'Run traces and cost', '运行记录与成本明细')),
        actions: [
          IconButton(
            tooltip: _tr(context, 'Refresh', '刷新'),
            onPressed: _loading ? null : _load,
            icon: const AppIcon(Icons.refresh),
          ),
          IconButton(
            tooltip: _tr(context, 'Export CSV', '导出 CSV'),
            onPressed: _exporting ? null : _export,
            icon: _exporting
                ? const SizedBox(
                    width: 18,
                    height: 18,
                    child: CircularProgressIndicator(strokeWidth: 2))
                : const AppIcon(Icons.ios_share),
          ),
        ],
      ),
      body: RefreshIndicator(
        onRefresh: _load,
        child: ListView(
          padding: const EdgeInsets.fromLTRB(16, 8, 16, 28),
          children: [
            MozeSectionHeader(_tr(context, 'Window', '时间窗口')),
            _rangePicker(context),
            if (_fromDay != null && _toDay != null)
              Padding(
                padding: const EdgeInsets.only(top: 2, bottom: 8),
                child: Text('$_fromDay → $_toDay',
                    style: Theme.of(context)
                        .textTheme
                        .labelSmall
                        ?.copyWith(color: scheme.onSurfaceVariant)),
              ),
            if (_loading && _roots.isEmpty)
              MozeFeedback(
                kind: MozeFeedbackKind.loading,
                title: _tr(context, 'Loading run traces…', '正在加载运行记录…'),
              )
            else if (_loading)
              LinearProgressIndicator(
                minHeight: 2,
                semanticsLabel: _tr(context, 'Refreshing', '刷新中'),
              ),
            if (_error != null)
              MozeFeedback(
                kind: _roots.isEmpty
                    ? MozeFeedbackKind.error
                    : MozeFeedbackKind.partial,
                title: _error!,
                message: _roots.isEmpty ? null : _tr(context,
                    'Some records may be missing.', '部分记录可能缺失。'),
                actionLabel: _tr(context, 'Try again', '重试'),
                onAction: _load,
              ),
            // A new window explicitly clears the current rows. Refreshing
            // that same window preserves the user's position and context.
            if (_roots.isNotEmpty) ...[
              _totalsCard(context),
              const SizedBox(height: 8),
              Padding(
                padding: const EdgeInsets.fromLTRB(8, 8, 8, 6),
                child: Text(_tr(context, 'Runs', '运行'),
                    style: Theme.of(context).textTheme.titleMedium),
              ),
              for (final (index, root) in _roots.indexed)
                WorkbenchGroupRow(
                  index: index,
                  count: _roots.length,
                  indent: 42,
                  child: _runTile(context, root),
                ),
              if (_next != null)
                Center(
                  child: Padding(
                    padding: const EdgeInsets.only(top: 8),
                    child: OutlinedButton.icon(
                      onPressed: _loading || _loadingMore ? null : _loadMore,
                      icon: _loadingMore
                          ? const SizedBox(
                              width: 16,
                              height: 16,
                              child: CircularProgressIndicator(strokeWidth: 2))
                          : const AppIcon(Icons.expand_more, size: 18),
                      label: Text(_loadingMore
                          ? _tr(context, 'Loading…', '加载中…')
                          : _tr(context, 'Load more', '加载更多')),
                    ),
                  ),
                ),
            ],
            if (!_loading && _error == null && _roots.isEmpty)
              MozeFeedback(
                icon: Icons.receipt_long_outlined,
                title: _tr(context, 'No runs in this window', '这个时间窗口内没有运行记录'),
              ),
          ],
        ),
      ),
    );
  }

  Widget _totalsCard(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final tokens = (_totals['tokens'] as num?)?.toInt() ?? 0;
    final cost = _totals['costUsd'] as num?;
    final duration = (_totals['durationMs'] as num?)?.toInt() ?? 0;
    final errors = (_totals['errors'] as num?)?.toInt() ?? 0;
    final activeDays = (_insights['activeDays'] as num?)?.toInt();
    return Card(
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Text(_tr(context, 'This window', '本窗口合计'),
              style: Theme.of(context).textTheme.titleMedium),
          const SizedBox(height: 12),
          Wrap(spacing: 26, runSpacing: 12, children: [
            _metric(context, _tr(context, 'Runs', '运行数'), '${_roots.length}'),
            _metric(context, _tr(context, 'Tokens', 'Token'), _count(tokens)),
            _metric(context, _tr(context, 'Cost', '费用'), _money(cost)),
            _metric(context, _tr(context, 'Active time', '运行时长'),
                _duration(duration)),
            if (errors > 0)
              _metric(context, _tr(context, 'Errors', '错误'), '$errors',
                  tone: scheme.error),
            if (activeDays != null)
              _metric(
                  context, _tr(context, 'Active days', '活跃天数'), '$activeDays'),
          ]),
        ]),
      ),
    );
  }

  Widget _metric(BuildContext context, String label, String value,
      {Color? tone}) {
    return Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
      Text(label, style: MozeStyle.metadata(context)),
      const SizedBox(height: 2),
      Text(value,
          style: AppTextStyle.title3.of(context, emphasized: true).copyWith(
            color: tone,
            fontFeatures: const [FontFeature.tabularFigures()],
          )),
    ]);
  }

  Widget _runTile(BuildContext context, Map<String, Object?> root) {
    final scheme = Theme.of(context).colorScheme;
    final running = root['running'] == true;
    final failed = root['errors'] is num && (root['errors'] as num) > 0;
    final cost = root['costUsd'] as num?;
    final tokens = (root['tokens'] as num?)?.toInt() ?? 0;
    final title = '${root['title'] ?? ''}'.trim();
    final bots =
        (root['botNames'] as List?)?.map((value) => '$value').toList() ??
            const <String>[];
    final large = MediaQuery.textScalerOf(context).scale(14)>19;
    return InkWell(
      onTap: () => unawaited(_openRun(root)),
      child: Padding(
        padding: const EdgeInsets.fromLTRB(14, 12, 10, 12),
        child: Row(children: [
          SizedBox(
            width: 28,
            child: running
                ? const SizedBox(
                    width: 16,
                    height: 16,
                    child: CircularProgressIndicator(strokeWidth: 2))
                : AppIcon(
                    failed ? Icons.error_outline : Icons.receipt_long_outlined,
                    size: 20,
                    color: failed ? scheme.error : scheme.primary),
          ),
          Expanded(
            child:
                Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
              Text(title.isEmpty ? _tr(context, 'Run', '运行') : title,
                  maxLines: large ? null : 2,
                  overflow: large ? TextOverflow.visible : TextOverflow.ellipsis,
                  style: Theme.of(context).textTheme.titleSmall),
              const SizedBox(height: 2),
              Text(
                  [
                    _day((root['startedAt'] as num?)?.toInt() ?? 0),
                    _sourceLabel(context, '${root['source'] ?? ''}'),
                    if (bots.isNotEmpty) bots.join(', '),
                  ].join(' · '),
                  maxLines: large ? null : 1,
                  overflow: large ? TextOverflow.visible : TextOverflow.ellipsis,
                  style: MozeStyle.metadata(context)),
              const SizedBox(height: 4),
              Wrap(spacing: 10, runSpacing: 2, children: [
                Text(_duration((root['durationMs'] as num?)?.toInt() ?? 0),
                    style: MozeStyle.time(context)),
                Text('${_count(tokens)} tok', style: MozeStyle.time(context)),
                Text(_money(cost), style: MozeStyle.time(context)),
              ]),
            ]),
          ),
          const AppIcon(Icons.chevron_right, size: MozeStyle.iconSize),
        ]),
      ),
    );
  }
}

class _TraceDetailSheet extends StatefulWidget {
  const _TraceDetailSheet({
    required this.id,
    required this.at,
    required this.fallbackTitle,
  });

  final String id;
  final int at;
  final String fallbackTitle;

  @override
  State<_TraceDetailSheet> createState() => _TraceDetailSheetState();
}

class _TraceDetailSheetState extends State<_TraceDetailSheet> {
  bool _loading = true;
  String? _error;
  Map<String, Object?> _root = const {};
  List<Map<String, Object?>> _turns = const [];

  @override
  void initState() {
    super.initState();
    unawaited(_load());
  }

  Future<void> _load() async {
    try {
      final payload = await _frontend.invokeMapMethod<String, Object?>(
          'getUsageTraceDetail', {'id': widget.id, 'at': widget.at});
      if (!mounted) return;
      setState(() {
        _root = payload?['root'] is Map
            ? Map<String, Object?>.from(payload!['root'] as Map)
            : const {};
        _turns = payload?['turns'] is List
            ? (payload!['turns'] as List)
                .whereType<Map>()
                .map((item) => Map<String, Object?>.from(item))
                .toList()
            : const [];
        _loading = false;
      });
    } on PlatformException catch (error) {
      if (!mounted) return;
      setState(() {
        _error = error.message ??
            _tr(context, 'This run could not be loaded.', '无法加载这次运行。');
        _loading = false;
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final title = '${_root['title'] ?? widget.fallbackTitle}';
    return DraggableScrollableSheet(
      expand: false,
      initialChildSize: .8,
      minChildSize: .45,
      maxChildSize: .96,
      builder: (context, controller) => ListView(
        key: const ValueKey('usage-trace-detail'),
        controller: controller,
        padding: const EdgeInsets.fromLTRB(18, 0, 18, 24),
        children: [
          Row(children: [
            AppIcon(Icons.receipt_long_outlined, color: scheme.primary),
            const SizedBox(width: 10),
            Expanded(
              child: Text(title,
                  maxLines: 2,
                  overflow: TextOverflow.ellipsis,
                  style: Theme.of(context).textTheme.titleMedium),
            ),
          ]),
          const SizedBox(height: 8),
          if (_loading) const LinearProgressIndicator(minHeight: 2),
          if (_error != null)
            Padding(
              padding: const EdgeInsets.symmetric(vertical: 12),
              child: Text(_error!, style: TextStyle(color: scheme.error)),
            ),
          if (_root.isNotEmpty)
            Wrap(spacing: 8, runSpacing: 6, children: [
              _chip(context,
                  _duration((_root['durationMs'] as num?)?.toInt() ?? 0)),
              _chip(context,
                  '${_count((_root['tokens'] as num?)?.toInt() ?? 0)} tok'),
              _chip(context, _money(_root['costUsd'] as num?)),
              _chip(context, _sourceLabel(context, '${_root['source'] ?? ''}')),
            ]),
          const SizedBox(height: 14),
          for (final turn in _turns) _turnCard(context, turn),
          if (!_loading && _turns.isEmpty && _error == null)
            Padding(
              padding: const EdgeInsets.symmetric(vertical: 24),
              child: Text(_tr(
                  context, 'No turns recorded for this run.', '这次运行没有保存轮次记录。')),
            ),
        ],
      ),
    );
  }

  Widget _chip(BuildContext context, String label) => Container(
        padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
        decoration: ShapeDecoration(
            color: SurfaceLevel.floatingOf(Theme.of(context).colorScheme)
                .next
                .colorOf(Theme.of(context).colorScheme),
            shape: AppShape.full),
        child: Text(label, style: MozeStyle.time(context)),
      );

  Widget _turnCard(BuildContext context, Map<String, Object?> turn) {
    final scheme = Theme.of(context).colorScheme;
    final status = '${turn['status'] ?? ''}';
    final failed = status == 'error' || status == 'interrupted';
    final steps = (turn['steps'] as List?) ?? const [];
    return Card(
      margin: const EdgeInsets.only(bottom: 8),
      color: SurfaceLevel.floatingOf(scheme).next.colorOf(scheme),
      elevation: 0,
      child: Padding(
        padding: const EdgeInsets.all(14),
        child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Row(children: [
            AppIcon(failed ? Icons.error_outline : Icons.smart_toy_outlined,
                size: 18, color: failed ? scheme.error : scheme.primary),
            const SizedBox(width: 8),
            Expanded(
                child: Text('${turn['botName'] ?? ''}',
                    style: Theme.of(context).textTheme.titleSmall)),
            Text(_duration((turn['durationMs'] as num?)?.toInt() ?? 0),
                style: MozeStyle.time(context)),
          ]),
          const SizedBox(height: 2),
          Text('${turn['model'] ?? ''} · ${turn['driverKind'] ?? ''}',
              style: MozeStyle.metadata(context)),
          const SizedBox(height: 6),
          Wrap(spacing: 10, children: [
            Text('in ${_count((turn['input'] as num?)?.toInt() ?? 0)}',
                style: MozeStyle.time(context)),
            Text('out ${_count((turn['output'] as num?)?.toInt() ?? 0)}',
                style: MozeStyle.time(context)),
            if (turn['cachedInput'] != null)
              Text(
                  'cached ${_count((turn['cachedInput'] as num?)?.toInt() ?? 0)}',
                  style: MozeStyle.time(context)),
            Text(_money(turn['costUsd'] as num?),
                style: MozeStyle.time(context)),
            if (steps.isNotEmpty)
              Text('${steps.length} ${_tr(context, 'steps', '步')}',
                  style: MozeStyle.time(context)),
          ]),
        ]),
      ),
    );
  }
}
