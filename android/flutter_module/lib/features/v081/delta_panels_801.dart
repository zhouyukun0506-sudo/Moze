import 'dart:async';

import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

import '../../core/moze_bridge.dart';
import '../../widgets/moze_product_motion.dart';
import '../iui/iui_revision.dart';
import '../iui/iui_tokens.dart';
import 'carry_ask_bar_801.dart' show v081IsZh;
import 'delta_models_801.dart';
import '../v082/plan_partial_adopt_802.dart';
import '../v070/action_schedule_700.dart';
import '../../core/moze_diagnostics_log.dart';

/// 时间片暂停进度本地持久化 revision 通知：Now 岛监听它同步刷新「继续上次」。
final ValueNotifier<int> mozeTimeFitProgressRevision = ValueNotifier<int>(0);

Future<List<TimeFitPauseRecord>> mozeReadTimeFitPaused(
    String workspaceScope) async {
  try {
    final raw = await mozeFrontendChannel
        .invokeMapMethod<String, Object?>('getWidgetState', {
      'key': 'moze_timefit_v1_$workspaceScope',
    });
    final p = raw?['progress'];
    if (p == null) return const [];
    final ledger = TimeFitProgressLedger()..loadFromJson(p);
    return ledger.pausedRecords;
  } catch (_) {
    return const [];
  }
}

Future<void> mozeRemoveTimeFitPaused(
    String workspaceScope, String itemId) async {
  try {
    final key = 'moze_timefit_v1_$workspaceScope';
    final raw = await mozeFrontendChannel
        .invokeMapMethod<String, Object?>('getWidgetState', {'key': key});
    final progress = raw?['progress'];
    final ledger = TimeFitProgressLedger();
    if (progress != null) ledger.loadFromJson(progress);
    ledger.clearPaused(itemId);
    await mozeFrontendChannel.invokeMethod<void>('saveWidgetState', {
      'key': key,
      'state': {
        'estimates': raw?['estimates'] ?? const <String, int>{},
        'progress': ledger.toJson()
      },
    });
    mozeTimeFitProgressRevision.value++;
  } catch (e, st) {
          mozeLog.warn('delta_panels_801', 'caught exception in delta_panels_801.toJson', e, st);
        }
}

/// 802：供执行步骤面复用同一份 801 暂存账本（不另建任务库、保留已填估算）。
Future<void> mozeSaveTimeFitPausedRecord(
    String workspaceScope, TimeFitPauseRecord record) async {
  try {
    final key = 'moze_timefit_v1_$workspaceScope';
    final raw = await mozeFrontendChannel
        .invokeMapMethod<String, Object?>('getWidgetState', {'key': key});
    final progress = raw?['progress'];
    final ledger = TimeFitProgressLedger();
    if (progress != null) ledger.loadFromJson(progress);
    ledger.pauseItem(
      itemId: record.itemId,
      title: record.title,
      note: record.note,
      nowMs: record.pausedAtMs,
      currentStep: record.currentStep,
      sourceAnchor: record.sourceAnchor,
      remainingMinutes: record.remainingMinutes,
    );
    await mozeFrontendChannel.invokeMethod<void>('saveWidgetState', {
      'key': key,
      'state': {
        'estimates': raw?['estimates'] ?? const <String, int>{},
        'progress': ledger.toJson(),
      },
    });
    mozeTimeFitProgressRevision.value++;
  } catch (e, st) {
          mozeLog.warn('delta_panels_801', 'caught exception in delta_panels_801.toJson', e, st);
        }
}

/// 暂停放置超过 72 小时视为“放置较久”，恢复前给用户核对/保留/结束选择。
bool mozeTimeFitPauseIsStale(TimeFitPauseRecord record, int nowMs) {
  if (record.pausedAtMs <= 0) return false;
  return nowMs - record.pausedAtMs > const Duration(hours: 72).inMilliseconds;
}

// ============================================================================
// ② 阅读岔路：就地短追问面板（Mac 也可放在右侧详情栏宽度容器中）
// 不复制整段历史、不自动发送第二次、复用真实分支身份、回主线保留原段与草稿。
// ============================================================================

class BranchFollowupPanel extends StatefulWidget {
  const BranchFollowupPanel({
    super.key,
    required this.originThreadId,
    required this.originMessageId,
    required this.excerpt,
    required this.originPresent,
    required this.findExistingBranch,
    required this.onFork,
    required this.onSendQuestion,
    required this.onLoadBranchBotMessages,
    required this.onAdoptToMainDraft,
    required this.onCloseAndReturnToOrigin,
    required this.onCloseOnly,
    this.onOpenFullBranch,
    this.onOpenBranchTree,
  });

  final String originThreadId;
  final String originMessageId;
  final String excerpt;
  final bool Function() originPresent;
  final String? Function() findExistingBranch;
  final Future<String?> Function(String clientRequestId) onFork;
  final Future<void> Function(String branchThreadId, String question)
      onSendQuestion;
  final Future<List<Map<String, Object?>>> Function(String branchThreadId)
      onLoadBranchBotMessages;

  /// 仅采纳选中答案为主线草稿引用。返回 true 表示用户已明确目标草稿并成功写入。
  final Future<bool> Function(
          String answerText, String branchThreadId, String branchMessageId)
      onAdoptToMainDraft;
  final VoidCallback onCloseAndReturnToOrigin;
  final VoidCallback onCloseOnly;
  final void Function(String branchThreadId)? onOpenFullBranch;
  final VoidCallback? onOpenBranchTree;

  @override
  State<BranchFollowupPanel> createState() => _BranchFollowupPanelState();
}

class _BranchFollowupPanelState extends State<BranchFollowupPanel> {
  final TextEditingController _qCtrl = TextEditingController();
  String? _branchId;
  String? _forkClientKey;
  bool _sending = false;
  String? _error;
  bool _originGone = false;
  List<Map<String, Object?>> _rows = const [];
  final Set<String> _knownIds = <String>{};
  bool _seededKnownIds = false;
  String? _adoptedMessageId;
  bool _polling = false;
  Timer? _pollTimer;
  Timer? _pollStopTimer;

  @override
  void initState() {
    super.initState();
    _branchId = widget.findExistingBranch();
    _originGone = !widget.originPresent();
    if (_branchId != null) unawaited(_refreshBranchRows(mergeOnly: false));
  }

  @override
  void dispose() {
    _pollTimer?.cancel();
    _pollTimer = null;
    _pollStopTimer?.cancel();
    _pollStopTimer = null;
    _qCtrl.dispose();
    super.dispose();
  }

  Future<void> _refreshBranchRows({required bool mergeOnly}) async {
    final bid = _branchId;
    if (bid == null) return;
    try {
      final list = await widget.onLoadBranchBotMessages(bid);
      if (!mounted || _branchId != bid) return;
      setState(() {
        _rows = list;
        if (!_seededKnownIds || !mergeOnly) {
          if (!_seededKnownIds) {
            for (final m in list) {
              _knownIds.add('${m['id'] ?? ''}');
            }
            _seededKnownIds = true;
          }
        }
      });
    } catch (e, st) {
          // 轮询读取失败不覆盖已有内容，下一次定时重试。
          mozeLog.warn('delta_panels_801', 'caught exception in delta_panels_801.add', e, st);
        }
  }

  void _startPollingNewReplies() {
    _pollTimer?.cancel();
    _pollTimer = Timer.periodic(const Duration(milliseconds: 1200), (timer) {
      if (!mounted) {
        timer.cancel();
        return;
      }
      unawaited(_refreshBranchRows(mergeOnly: true));
    });
    // 10 秒后自动停止轮询（用户可点「刷新支线回复」或「打开完整支线」继续看流式）。
    _pollStopTimer?.cancel();
    _pollStopTimer = Timer(const Duration(seconds: 10), () {
      _pollTimer?.cancel();
      _pollTimer = null;
      if (mounted) {
        setState(() => _polling = false);
      } else {
        _polling = false;
      }
    });
  }

  Future<void> _ask() async {
    if (_sending) return;
    final q = _qCtrl.text.trim();
    if (q.isEmpty) return;
    if (!widget.originPresent()) {
      setState(() => _originGone = true);
      return;
    }
    setState(() {
      _sending = true;
      _error = null;
    });
    try {
      var bid = _branchId ?? widget.findExistingBranch();
      if (bid == null || bid.isEmpty) {
        // 只对「创建支线」这一意图生成一个幂等 clientRequestId；同一面板重试不重复创建。
        _forkClientKey ??=
            'qa801-${widget.originThreadId}-${widget.originMessageId}';
        final created = await widget.onFork(_forkClientKey!);
        if (created == null || created.isEmpty) {
          throw StateError('fork_empty_thread');
        }
        bid = created;
      }
      _branchId = bid;
      if (!_seededKnownIds) {
        try {
          final before = await widget.onLoadBranchBotMessages(bid);
          _knownIds.addAll(before.map((m) => '${m['id'] ?? ''}'));
        } catch (e, st) {
          mozeLog.warn('delta_panels_801', 'caught exception in delta_panels_801.map', e, st);
        }
        _seededKnownIds = true;
      }
      // 只发送这一次；绝不自动二次发送。
      await widget.onSendQuestion(bid, q);
      if (!mounted) return;
      _qCtrl.clear();
      setState(() {
        _sending = false;
        _polling = true;
        _error = null;
      });
      await _refreshBranchRows(mergeOnly: true);
      _startPollingNewReplies();
    } on PlatformException catch (e) {
      if (!mounted) return;
      final availability = classifyBranchOrigin(
        originPresentInSource: widget.originPresent(),
        nativeErrorCode: e.code,
      );
      setState(() {
        _sending = false;
        if (availability == BranchOriginAvailability.missingInOrigin) {
          _originGone = true;
        } else if (availability == BranchOriginAvailability.unsettled) {
          _error = mozeT(
              context,
              'The passage or its tool run is still in progress. Ask after it settles.',
              '原段或其工具调用仍在运行，请等结果稳定后再追问。');
        } else if (availability == BranchOriginAvailability.unsupported) {
          _error = mozeT(
              context,
              'This host cannot fork at a specific message.',
              '当前宿主不支持按指定段落分叉。');
        } else {
          _error = e.message ?? e.code;
        }
      });
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _sending = false;
        _error = e.toString().replaceFirst('Bad state: ', '');
      });
    }
  }

  Future<void> _adopt(Map<String, Object?> row) async {
    final bid = _branchId;
    final id = '${row['id'] ?? ''}';
    final text = '${row['text'] ?? ''}'.trim();
    if (bid == null || text.isEmpty) return;
    final ok = await widget.onAdoptToMainDraft(text, bid, id);
    if (!mounted || !ok) return;
    setState(() => _adoptedMessageId = id);
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final zh = v081IsZh(context);
    final newAnswers = _rows
        .where((m) =>
            !_knownIds.contains('${m['id'] ?? ''}') ||
            !_seededKnownIds ||
            _polling)
        .toList();
    // 展示所有支线里的回答（包括复用分支之前的回答），最新的排前面方便采纳。
    final displayRows = [..._rows.reversed];

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      mainAxisSize: MainAxisSize.min,
      children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(16, 8, 12, 4),
          child: Row(
            children: [
              Expanded(
                child: Text(
                  mozeT(context, 'Ask about this passage', '追问这段'),
                  style: theme.textTheme.titleMedium?.copyWith(
                    fontWeight: FontWeight.w700,
                  ),
                ),
              ),
              IconButton(
                tooltip: mozeT(context, 'Close', '关闭'),
                onPressed: widget.onCloseOnly,
                icon: const Icon(Icons.close, size: 20),
              ),
            ],
          ),
        ),
        Flexible(
          child: SingleChildScrollView(
            padding: const EdgeInsets.fromLTRB(16, 4, 16, 12),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Text(
                  widget.excerpt,
                  maxLines: 5,
                  overflow: TextOverflow.ellipsis,
                  key: const ValueKey('branch-origin-excerpt'),
                  style: TextStyle(
                    fontSize: 14,
                    height: 1.55,
                    color: scheme.onSurfaceVariant,
                  ),
                ),
                const SizedBox(height: 8),
                Text(
                  _branchId == null
                      ? (zh
                          ? '尚未建立支线：只在你主动点下方提问后创建真实支线并发送一次。'
                          : 'Branch is created only when you send your first question.')
                      : (zh ? '已复用真实支线身份（不会重复复制历史）' : 'Reusing branch thread'),
                  style: IuiTokens.metaStyle(context),
                ),
                if (_originGone) ...[
                  const SizedBox(height: 12),
                  Container(
                    key: const ValueKey('branch-origin-missing-notice'),
                    padding: const EdgeInsets.all(12),
                    color: scheme.errorContainer.withValues(alpha: 0.45),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          zh
                              ? '原段已不在当前会话中（可能已被删除或属于其它分支）。你的支线内容仍可查看。'
                              : 'The origin passage is no longer in this branch (possibly deleted). Branch content remains available.',
                          style: TextStyle(
                              color: scheme.onErrorContainer, height: 1.5),
                        ),
                        const SizedBox(height: 8),
                        Wrap(
                          spacing: 8,
                          children: [
                            if (widget.onOpenBranchTree != null)
                              OutlinedButton(
                                key: const ValueKey('branch-missing-tree'),
                                onPressed: widget.onOpenBranchTree,
                                child:
                                    Text(zh ? '查看分支树与支线' : 'Open branch tree'),
                              ),
                            TextButton(
                              key: const ValueKey('branch-missing-close'),
                              onPressed: widget.onCloseOnly,
                              child: Text(
                                  zh ? '回到当前阅读位置' : 'Back to current position'),
                            ),
                          ],
                        ),
                      ],
                    ),
                  ),
                ],
                if (_error != null) ...[
                  const SizedBox(height: 10),
                  Text(_error!,
                      key: const ValueKey('branch-followup-error'),
                      style: TextStyle(color: scheme.error, fontSize: 13)),
                ],
                if (_adoptedMessageId != null) ...[
                  const SizedBox(height: 10),
                  Row(
                    key: const ValueKey('branch-adopted-banner'),
                    children: [
                      Icon(Icons.check_circle_outline,
                          size: 16, color: scheme.primary),
                      const SizedBox(width: 6),
                      Expanded(
                        child: Text(
                          zh
                              ? '已加入主线会话草稿引用（未发送），原文与滚动位置保持不变。'
                              : 'Added to main draft quotes (not sent).',
                          style:
                              TextStyle(color: scheme.primary, fontSize: 12.5),
                        ),
                      ),
                    ],
                  ),
                ],
                if (displayRows.isNotEmpty) ...[
                  const SizedBox(height: 12),
                  Text(zh ? '支线回答（仅采纳选中答案，不整段并入主线）' : 'Branch answers',
                      style: IuiTokens.metaStyle(context)),
                  const SizedBox(height: 6),
                  for (final row in displayRows)
                    Padding(
                      key: ValueKey('branch-answer-${row['id']}'),
                      padding: const EdgeInsets.symmetric(vertical: 8),
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.stretch,
                        children: [
                          SelectableText(
                            '${row['text'] ?? ''}',
                            style: TextStyle(
                              fontSize: 14.5,
                              height: 1.55,
                              color: scheme.onSurface,
                            ),
                          ),
                          const SizedBox(height: 4),
                          Align(
                            alignment: Alignment.centerLeft,
                            child: OutlinedButton.icon(
                              key: ValueKey('branch-adopt-${row['id']}'),
                              onPressed: () => _adopt(row),
                              style: OutlinedButton.styleFrom(
                                visualDensity: VisualDensity.compact,
                              ),
                              icon: const Icon(Icons.format_quote, size: 15),
                              label: Text(zh
                                  ? '仅采纳到主线新草案'
                                  : 'Adopt only to main draft'),
                            ),
                          ),
                        ],
                      ),
                    ),
                ],
                if (_polling && newAnswers.isEmpty)
                  Padding(
                    padding: const EdgeInsets.only(top: 8),
                    child: Text(
                        zh ? '支线正在生成中，也可打开完整支线查看实时流…' : 'Branch is generating…',
                        style: IuiTokens.metaStyle(context)),
                  ),
              ],
            ),
          ),
        ),
        Padding(
          padding: const EdgeInsets.fromLTRB(16, 4, 16, 14),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              TextField(
                key: const ValueKey('branch-followup-input'),
                controller: _qCtrl,
                minLines: 1,
                maxLines: 3,
                decoration: InputDecoration(
                  hintText: zh ? '针对这一段问一个问题…' : 'Ask about this excerpt…',
                  isDense: true,
                  border: const OutlineInputBorder(),
                ),
              ),
              const SizedBox(height: 8),
              Wrap(
                spacing: 8,
                runSpacing: 6,
                crossAxisAlignment: WrapCrossAlignment.center,
                children: [
                  FilledButton.tonalIcon(
                    key: const ValueKey('branch-send-question'),
                    onPressed: (_sending || _originGone) ? null : _ask,
                    icon: const Icon(Icons.send_outlined, size: 16),
                    label: Text(_sending
                        ? (zh ? '发送中…' : 'Sending…')
                        : (zh ? '在支线提问' : 'Ask in branch')),
                  ),
                  OutlinedButton(
                    key: const ValueKey('branch-return-origin'),
                    onPressed: widget.onCloseAndReturnToOrigin,
                    child: Text(zh ? '返回原段' : 'Back to passage'),
                  ),
                  if (_branchId != null && widget.onOpenFullBranch != null)
                    TextButton(
                      key: const ValueKey('branch-open-full'),
                      onPressed: () => widget.onOpenFullBranch!(_branchId!),
                      child: Text(zh ? '打开完整支线' : 'Open full branch'),
                    ),
                  if (_branchId != null)
                    TextButton(
                      key: const ValueKey('branch-refresh-answers'),
                      onPressed: () => _refreshBranchRows(mergeOnly: true),
                      child: Text(zh ? '刷新支线回复' : 'Refresh'),
                    ),
                ],
              ),
            ],
          ),
        ),
      ],
    );
  }
}

// ============================================================================
// ③ 方案对照增强视图：字段上下对照（窄屏/手机）或等宽双栏（宽屏/Mac），
// 单位/时区先标，缺失显「未知」，相同折叠，写作段落变化，无结构手动对读。
// 只提供「采纳到新草案」，不改原安排、不自动发送。
// ============================================================================

class PlanCompareDetailView extends StatefulWidget {
  const PlanCompareDetailView({
    super.key,
    required this.left,
    required this.right,
    this.leftLabel,
    this.rightLabel,
    this.onAdoptToDraft,
    this.onAdoptPartial,
    this.workspaceScope = 'local',
  });

  final String workspaceScope;

  final String left;
  final String right;
  final String? leftLabel;
  final String? rightLabel;

  /// 仅采纳某方案到新草案（回调负责写入草稿输入框、切回会话，绝不自动发送）。
  final void Function(String text, String which)? onAdoptToDraft;

  /// 只采纳所选变化项：生成不含未选改动的新方案与差异摘要，经 compare-adopt 通道写草稿。
  /// 返回 true 表示确认写入成功；false 表示用户在写入环节取消（草稿未改）。
  final Future<bool> Function(String newPlanText, String diffSummary)?
      onAdoptPartial;

  @override
  State<PlanCompareDetailView> createState() => _PlanCompareDetailViewState();
}

class _PlanCompareDetailViewState extends State<PlanCompareDetailView> {
  bool _showEqual = false;
  int _revMode = 2;
  late final TextEditingController _manualLeft;
  late final TextEditingController _manualRight;
  late Set<String> _selectedChangedKeys;
  bool _partialBusy = false;
  bool _partialReceiptOk = false;
  String? _partialReceipt;
  MozePlanArrangeSnapshot? _savedArrange;

  @override
  void initState() {
    super.initState();
    _manualLeft = TextEditingController(text: widget.left);
    _manualRight = TextEditingController(text: widget.right);
    _selectedChangedKeys = analyzePlanCompare(widget.left, widget.right)
        .changedFields
        .map((f) => f.key)
        .toSet();
    unawaited(_loadSavedArrange());
  }

  Future<void> _loadSavedArrange() async {
    try {
      final saved = await mozeFrontendChannel
          .invokeMapMethod<String, Object?>('getWidgetState', {
        'key': 'moze_plan_arrange_v1_${widget.workspaceScope}',
      });
      if (!mounted) return;
      setState(() {
        _savedArrange =
            saved == null ? null : MozePlanArrangeSnapshot.fromJson(saved);
      });
    } catch (e, st) {
          mozeLog.warn('delta_panels_801', 'caught exception in delta_panels_801.fromJson', e, st);
        }
  }

  @override
  void didUpdateWidget(covariant PlanCompareDetailView oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.left != widget.left || oldWidget.right != widget.right) {
      _manualLeft.text = widget.left;
      _manualRight.text = widget.right;
      final oldKeys = analyzePlanCompare(oldWidget.left, oldWidget.right)
          .changedFields
          .map((f) => f.key)
          .toSet();
      final nextKeys = analyzePlanCompare(widget.left, widget.right)
          .changedFields
          .map((f) => f.key)
          .toSet();
      final merged = <String>{
        for (final k in nextKeys)
          if (_selectedChangedKeys.contains(k) || !oldKeys.contains(k)) k,
      };
      _selectedChangedKeys = merged;
      _partialReceipt = null;
    }
  }

  @override
  void dispose() {
    _manualLeft.dispose();
    _manualRight.dispose();
    super.dispose();
  }

  Widget _valueBlock(BuildContext context, String label, PlanCompareField f,
      bool isLeft, bool wide) {
    final scheme = Theme.of(context).colorScheme;
    final missing = isLeft ? f.missingLeft : f.missingRight;
    final value = isLeft ? f.leftValue : f.rightValue;
    final body = Row(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Expanded(
          child: Text(
            value,
            style: TextStyle(
              fontSize: wide ? 15 : 15.5,
              height: 1.55,
              color: missing ? scheme.outline : scheme.onSurface,
              fontStyle: missing ? FontStyle.italic : FontStyle.normal,
              fontWeight:
                  f.changed && !missing ? FontWeight.w600 : FontWeight.normal,
            ),
          ),
        ),
        if (missing)
          Container(
            margin: const EdgeInsets.only(left: 4),
            padding: const EdgeInsets.symmetric(horizontal: 5, vertical: 1),
            decoration: BoxDecoration(
              borderRadius: BorderRadius.circular(4),
              color: scheme.surfaceContainerHighest,
            ),
            child: Text(mozeT(context, 'Missing', '缺失'),
                style: TextStyle(fontSize: 10, color: scheme.outline)),
          ),
      ],
    );

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(label,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: IuiTokens.metaStyle(context)),
        const SizedBox(height: 3),
        body,
        if (!wide) const SizedBox(height: 6),
      ],
    );
  }

  Future<void> _bringFieldToArrange(BuildContext context,
      PlanCompareAnalysis analysis, PlanCompareField field) async {
    final ws = widget.workspaceScope;
    final nowMs = DateTime.now().millisecondsSinceEpoch;
    final tz = DateTime.now().timeZoneOffset.inMinutes;
    MozePlanArrangeSnapshot? baseSnap;
    try {
      final saved = await mozeFrontendChannel
          .invokeMapMethod<String, Object?>('getWidgetState', {
        'key': 'moze_plan_arrange_v1_$ws',
      });
      if (saved != null) baseSnap = MozePlanArrangeSnapshot.fromJson(saved);
    } catch (e, st) {
          mozeLog.warn('delta_panels_801', 'caught exception in delta_panels_801.fromJson', e, st);
        }
    if (!context.mounted) return;
    if (baseSnap == null) {
      // 绝不编造“路上 30 分钟 / 提前 15 分钟”或当前时刻：时间、地点、费用只填真实存在的值，未知留空。
      String? cleanOrNull(PlanCompareField? f) {
        if (f == null || f.missingRight || f.rightValue.trim().isEmpty)
          return null;
        return f.rightValue.trim();
      }

      PlanCompareField? firstMatch(bool Function(PlanCompareField) test) {
        for (final f in analysis.fields) {
          if (test(f)) return f;
        }
        return null;
      }

      final timeField = firstMatch(
          (f) => f.key.contains('开始') || f.key.contains('出发') || f.key == '时间');
      final locStr = cleanOrNull(firstMatch((f) =>
          f.key.contains('地点') || f.key.contains('住宿') || f.key == '位置'));
      final costStr = cleanOrNull(
          firstMatch((f) => f.key.contains('费用') || f.key.contains('预算')));

      int? initStartMs;
      String? initTimeText;
      if (timeField != null && !timeField.missingRight) {
        final val = timeField.rightValue.trim();
        final clock =
            RegExp(r'(\d{1,2})\s*[:：点时]\s*(\d{1,2})?').firstMatch(val);
        if (clock != null) {
          final h = int.tryParse(clock.group(1)!) ?? -1;
          final mi = int.tryParse(clock.group(2) ?? '0') ?? 0;
          if (h >= 0 && h <= 23 && mi >= 0 && mi <= 59) {
            final d = DateTime.fromMillisecondsSinceEpoch(nowMs);
            initStartMs =
                DateTime(d.year, d.month, d.day, h, mi).millisecondsSinceEpoch;
            initTimeText = val;
          }
        }
      }

      final customInit = <String, String>{};
      if (costStr != null) {
        customInit['费用'] = costStr;
        customInit['预算'] = costStr;
      }
      if (locStr != null) customInit['地点'] = locStr;
      if (initTimeText != null) customInit['开始'] = initTimeText;

      final draft = MozeActionDraft(
        id: 'plan_local_$nowMs',
        workspace: ws,
        rawText: field.rightValue,
        receivedAtMs: nowMs,
        tzOffsetMinutes: tz,
        title: field.rightValue.isNotEmpty ? field.rightValue : field.key,
        startAtMs: initStartMs,
        location: locStr,
        forbidAutoSend: true,
      );
      baseSnap =
          MozePlanArrangeSnapshot(draft: draft, customFields: customInit);
    }
    final summaries = <String, String>{};
    for (final f in analysis.fields) {
      if (f.key == field.key) continue;
      summaries[f.key] = baseSnap.customFields[f.key] ??
          (f.key.contains('地点') || f.key.contains('住宿')
              ? (baseSnap.draft.location ?? '')
              : '');
    }
    await showDialog<bool>(
      context: context,
      builder: (dctx) => MozePlanBringFieldDialog(
        workspaceScope: ws,
        field: field,
        leftLabel: widget.leftLabel ?? '方案 A',
        rightLabel: widget.rightLabel ?? '方案 B',
        leftText: widget.left,
        rightText: widget.right,
        initialSnapshot: baseSnap!,
        allFieldSummaries: summaries,
        nowMs: nowMs,
        tzOffsetMinutes: tz,
        onPersist: (snap) async {
          await mozeFrontendChannel.invokeMethod<void>('saveWidgetState', {
            'key': 'moze_plan_arrange_v1_$ws',
            'state': snap.toJson(),
          });
        },
      ),
    );
    await _loadSavedArrange();
  }

  @override
  Widget build(BuildContext context) {
    final zh = v081IsZh(context);
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final analysis = analyzePlanCompare(widget.left, widget.right, zh: zh);
    final lLabel = widget.leftLabel ?? (zh ? '方案 A' : 'Option A');
    final rLabel = widget.rightLabel ?? (zh ? '方案 B' : 'Option B');

    return LayoutBuilder(builder: (context, constraints) {
      final wide = constraints.maxWidth >= 680 &&
          MediaQuery.sizeOf(context).width >= 680;
      final kindLabel = switch (analysis.kind) {
        PlanCompareKind.itinerary => zh ? '行程对照' : 'Itinerary compare',
        PlanCompareKind.study => zh ? '学习方法对照' : 'Study method compare',
        PlanCompareKind.writing => zh ? '写作段落变化' : 'Writing revision',
        PlanCompareKind.general => zh ? '字段对照' : 'Field compare',
        PlanCompareKind.unstructured => zh ? '手动选段对读' : 'Manual compare',
      };

      return Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Padding(
            padding: const EdgeInsets.only(top: 4, bottom: 6),
            child: Text(kindLabel,
                key: const ValueKey('plan-compare-kind-label'),
                style: theme.textTheme.titleSmall
                    ?.copyWith(fontWeight: FontWeight.w700)),
          ),
          if (analysis.unitTimezoneNotes.isNotEmpty)
            Padding(
              padding: const EdgeInsets.only(bottom: 10),
              child: Container(
                key: const ValueKey('plan-compare-unit-notes'),
                padding: const EdgeInsets.all(10),
                color: scheme.tertiaryContainer.withValues(alpha: 0.38),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    for (final note in analysis.unitTimezoneNotes)
                      Padding(
                        padding: const EdgeInsets.symmetric(vertical: 2),
                        child: Text(note,
                            style: TextStyle(
                                fontSize: 12.5,
                                height: 1.5,
                                color: scheme.onSurface)),
                      ),
                  ],
                ),
              ),
            ),
          if (analysis.mode == PlanCompareMode.fields) ...[
            if (analysis.changedFields.isEmpty)
              Padding(
                padding: const EdgeInsets.symmetric(vertical: 6),
                child: Text(zh ? '已识别的字段值一致。' : 'Parsed fields match.',
                    style: IuiTokens.metaStyle(context)),
              )
            else ...[
              Row(
                children: [
                  Expanded(
                    child: Text(zh ? '不同之处' : 'Differences',
                        style: IuiTokens.metaStyle(context)
                            .copyWith(fontWeight: FontWeight.w700)),
                  ),
                ],
              ),
              const SizedBox(height: 6),
              _buildPartialAdoptBar(context, analysis, zh, scheme),
              for (final f in analysis.changedFields)
                Padding(
                  key: ValueKey('compare-field-changed-${f.key}'),
                  padding: const EdgeInsets.symmetric(vertical: 8),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Row(children: [
                        Checkbox(
                          key: ValueKey('plan-partial-check-${f.key}'),
                          value: _selectedChangedKeys.contains(f.key),
                          onChanged: (v) => setState(() {
                            if (v == true) {
                              _selectedChangedKeys.add(f.key);
                            } else {
                              _selectedChangedKeys.remove(f.key);
                            }
                            _partialReceipt = null;
                          }),
                          visualDensity: VisualDensity.compact,
                        ),
                        Expanded(
                          child: Text(f.key,
                              style: TextStyle(
                                  fontWeight: FontWeight.w700,
                                  fontSize: 14,
                                  color: scheme.onSurface)),
                        ),
                        TextButton.icon(
                          key: ValueKey('plan-bring-${f.key}'),
                          onPressed: () =>
                              _bringFieldToArrange(context, analysis, f),
                          icon: const Icon(Icons.playlist_add_check_rounded,
                              size: 16),
                          label: Text(zh ? '把这项带到安排' : 'Bring to plan'),
                          style: TextButton.styleFrom(
                              visualDensity: VisualDensity.compact),
                        ),
                      ]),
                      const SizedBox(height: 4),
                      if (wide)
                        Row(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Expanded(
                                child: _valueBlock(
                                    context, lLabel, f, true, true)),
                            const SizedBox(width: 20),
                            Expanded(
                                child: _valueBlock(
                                    context, rLabel, f, false, true)),
                          ],
                        )
                      else ...[
                        _valueBlock(context, lLabel, f, true, false),
                        _valueBlock(context, rLabel, f, false, false),
                      ],
                    ],
                  ),
                ),
            ],
            if (analysis.equalFields.isNotEmpty) ...[
              Divider(height: 20, color: scheme.outlineVariant),
              InkWell(
                key: const ValueKey('compare-equal-fold'),
                onTap: () => setState(() => _showEqual = !_showEqual),
                child: Padding(
                  padding: const EdgeInsets.symmetric(vertical: 6),
                  child: Row(
                    children: [
                      Expanded(
                        child: Text(
                          zh
                              ? '相同 ${analysis.equalFields.length} 项（${_showEqual ? '点击收起' : '点击展开'}）'
                              : '${analysis.equalFields.length} identical item(s)',
                          style: IuiTokens.metaStyle(context),
                        ),
                      ),
                      Icon(_showEqual ? Icons.expand_less : Icons.expand_more,
                          size: 18, color: scheme.onSurfaceVariant),
                    ],
                  ),
                ),
              ),
              if (_showEqual)
                for (final f in analysis.equalFields)
                  Padding(
                    key: ValueKey('compare-field-equal-${f.key}'),
                    padding: const EdgeInsets.symmetric(vertical: 4),
                    child: Text('${f.key}：${f.leftValue}',
                        style: TextStyle(
                            fontSize: 13, color: scheme.onSurfaceVariant)),
                  ),
            ],
          ] else if (analysis.mode == PlanCompareMode.writing) ...[
            IuiRevision(
              before: widget.left,
              after: widget.right,
              mode: _revMode,
              select: (m) => setState(() => _revMode = m),
            ),
          ] else ...[
            // 无结构文本：不猜任何字段差异，只让用户手动选两段对读。
            Text(
              zh
                  ? '未识别到可对照的结构字段，已跳过自动字段差异猜测。请手动选定两段原文对读（下方只展示你选定的原文，不替你判断差异）：'
                  : 'No structured fields found. Select two passages manually to compare side-by-side without guessed field diffs:',
              key: const ValueKey('plan-compare-manual-hint'),
              style: TextStyle(
                  fontSize: 13, height: 1.5, color: scheme.onSurfaceVariant),
            ),
            const SizedBox(height: 8),
            TextField(
              key: const ValueKey('compare-manual-left'),
              controller: _manualLeft,
              maxLines: 3,
              onChanged: (_) => setState(() {}),
              decoration: InputDecoration(
                labelText: lLabel,
                isDense: true,
                border: const OutlineInputBorder(),
              ),
            ),
            const SizedBox(height: 6),
            TextField(
              key: const ValueKey('compare-manual-right'),
              controller: _manualRight,
              maxLines: 3,
              onChanged: (_) => setState(() {}),
              decoration: InputDecoration(
                labelText: rLabel,
                isDense: true,
                border: const OutlineInputBorder(),
              ),
            ),
            const SizedBox(height: 10),
            if (wide)
              Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Expanded(
                      child: SelectableText(_manualLeft.text,
                          key: const ValueKey('compare-manual-left-view'))),
                  const SizedBox(width: 20),
                  Expanded(
                      child: SelectableText(_manualRight.text,
                          key: const ValueKey('compare-manual-right-view'))),
                ],
              )
            else ...[
              SelectableText(_manualLeft.text,
                  key: const ValueKey('compare-manual-left-view')),
              const SizedBox(height: 8),
              SelectableText(_manualRight.text,
                  key: const ValueKey('compare-manual-right-view')),
            ],
          ],
          _buildArrangeCard(context, analysis, zh, scheme),
          if (widget.onAdoptToDraft != null) ...[
            const SizedBox(height: 14),
            Divider(height: 1, color: scheme.outlineVariant),
            const SizedBox(height: 8),
            Wrap(
              spacing: 8,
              runSpacing: 6,
              children: [
                OutlinedButton.icon(
                  key: const ValueKey('compare-adopt-left'),
                  onPressed: () => widget.onAdoptToDraft!(widget.left, 'left'),
                  icon: const Icon(Icons.edit_note, size: 17),
                  label: Text(zh ? '仅采纳 A 到新草案' : 'Use A in new draft'),
                ),
                OutlinedButton.icon(
                  key: const ValueKey('compare-adopt-right'),
                  onPressed: () =>
                      widget.onAdoptToDraft!(widget.right, 'right'),
                  icon: const Icon(Icons.edit_note, size: 17),
                  label: Text(zh ? '仅采纳 B 到新草案' : 'Use B in new draft'),
                ),
              ],
            ),
            const SizedBox(height: 4),
            Text(
              zh
                  ? '采纳只会写入输入框新草案，不会自动发送，也不会改动原安排。'
                  : 'Adoption only writes to draft.',
              style: IuiTokens.metaStyle(context),
            ),
          ],
        ],
      );
    });
  }

  Widget _buildPartialAdoptBar(BuildContext context,
      PlanCompareAnalysis analysis, bool zh, ColorScheme scheme) {
    if (analysis.changedFields.isEmpty) return const SizedBox.shrink();
    final total = analysis.changedFields.length;
    final validSelected = _selectedChangedKeys
        .where((k) => analysis.changedFields.any((f) => f.key == k))
        .length;
    return Padding(
      padding: const EdgeInsets.only(bottom: 8),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Wrap(
            spacing: 6,
            runSpacing: 6,
            crossAxisAlignment: WrapCrossAlignment.center,
            children: [
              Text(
                  zh
                      ? '已勾选 $validSelected/$total 项变化'
                      : '$validSelected/$total selected',
                  key: const ValueKey('plan-partial-selection-count'),
                  style: TextStyle(
                      fontSize: 12.5,
                      fontWeight: FontWeight.w600,
                      color: scheme.onSurface)),
              TextButton(
                key: const ValueKey('plan-partial-select-all'),
                onPressed: () => setState(() {
                  _selectedChangedKeys =
                      analysis.changedFields.map((f) => f.key).toSet();
                  _partialReceipt = null;
                }),
                child: Text(zh ? '全选变化' : 'Select all'),
              ),
              TextButton(
                key: const ValueKey('plan-partial-select-none'),
                onPressed: () => setState(() {
                  _selectedChangedKeys.clear();
                  _partialReceipt = null;
                }),
                child: Text(zh ? '清空勾选' : 'Clear'),
              ),
            ],
          ),
          const SizedBox(height: 4),
          FilledButton.icon(
            key: const ValueKey('plan-partial-adopt-open'),
            onPressed: validSelected == 0 || _partialBusy
                ? null
                : () => _openPartialAdoptConfirm(context, analysis, zh),
            icon: const Icon(Icons.rule_rounded, size: 16),
            label: Text(zh
                ? '只采纳 $validSelected/$total 项'
                : 'Adopt $validSelected/$total'),
          ),
          if (_partialReceipt != null) ...[
            const SizedBox(height: 8),
            Container(
              key: ValueKey(_partialReceiptOk
                  ? 'plan-partial-adopt-receipt'
                  : 'plan-partial-adopt-cancelled'),
              width: double.infinity,
              padding: const EdgeInsets.all(10),
              decoration: BoxDecoration(
                color: _partialReceiptOk
                    ? scheme.primaryContainer.withValues(alpha: 0.55)
                    : scheme.surfaceContainerHighest.withValues(alpha: 0.6),
                borderRadius: BorderRadius.circular(8),
              ),
              child: SelectableText(
                _partialReceipt!,
                style: TextStyle(
                    fontSize: 12.5, height: 1.5, color: scheme.onSurface),
              ),
            ),
          ],
        ],
      ),
    );
  }

  Future<void> _openPartialAdoptConfirm(
      BuildContext context, PlanCompareAnalysis analysis, bool zh) async {
    if (_partialBusy) return;
    final res = mozeBuildPartialPlanAdopt(
      left: widget.left,
      right: widget.right,
      selectedKeys: _selectedChangedKeys,
      zh: zh,
    );
    if (res.selectedCount == 0) return;
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (dctx) => AlertDialog(
        key: const ValueKey('plan-partial-confirm-dialog'),
        title: Text(zh
            ? '只采纳 ${res.selectedCount}/${res.totalChanged} 项'
            : 'Adopt ${res.selectedCount}/${res.totalChanged}'),
        content: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 560, maxHeight: 520),
          child: SingleChildScrollView(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              mainAxisSize: MainAxisSize.min,
              children: [
                Text(zh
                    ? '仅以下勾选改动会替换进方案 A（未勾选改动保持 A 原文，绝不写入新方案）：'
                    : 'Only the selected changes are applied onto Option A:'),
                const SizedBox(height: 8),
                for (final line in res.diffLines)
                  Padding(
                    padding: const EdgeInsets.symmetric(vertical: 2),
                    child:
                        Text('• $line', style: const TextStyle(fontSize: 13)),
                  ),
                const SizedBox(height: 8),
                Text(zh
                    ? '未采纳 ${res.unselectedCount} 项变化。确认前取消不会改动草稿、原方案或任何数据。'
                    : 'Cancel leaves draft and original plans unchanged.'),
                const Divider(height: 20),
                Text(zh ? '生成的新方案预览（不含未选改动）：' : 'Preview:',
                    style: const TextStyle(
                        fontWeight: FontWeight.w600, fontSize: 12.5)),
                const SizedBox(height: 4),
                Container(
                  padding: const EdgeInsets.all(8),
                  color: Theme.of(dctx)
                      .colorScheme
                      .surfaceContainerHighest
                      .withValues(alpha: 0.45),
                  child: SelectableText(
                    res.newPlanText,
                    key: const ValueKey('plan-partial-preview-text'),
                    style: const TextStyle(fontSize: 12.5, height: 1.45),
                  ),
                ),
                const SizedBox(height: 8),
                Text(res.diffSummary, style: const TextStyle(fontSize: 12)),
              ],
            ),
          ),
        ),
        actions: [
          TextButton(
            key: const ValueKey('plan-partial-adopt-cancel'),
            onPressed: () => Navigator.pop(dctx, false),
            child: Text(zh ? '取消' : 'Cancel'),
          ),
          FilledButton(
            key: const ValueKey('plan-partial-adopt-confirm'),
            onPressed: () => Navigator.pop(dctx, true),
            child: Text(zh
                ? '确认只采纳 ${res.selectedCount}/${res.totalChanged} 项'
                : 'Confirm ${res.selectedCount}/${res.totalChanged}'),
          ),
        ],
      ),
    );
    if (!mounted || confirmed != true) return;
    setState(() {
      _partialBusy = true;
      _partialReceipt = null;
    });
    var ok = false;
    try {
      if (widget.onAdoptPartial != null) {
        ok = await widget.onAdoptPartial!(res.newPlanText, res.diffSummary);
      } else if (widget.onAdoptToDraft != null) {
        widget.onAdoptToDraft!(res.newPlanText, 'partial');
        ok = true;
      }
    } catch (_) {
      ok = false;
    }
    if (!mounted) return;
    setState(() {
      _partialBusy = false;
      _partialReceiptOk = ok;
      _partialReceipt = ok
          ? (zh
              ? '已确认只采纳 ${res.selectedCount}/${res.totalChanged} 项：新方案（不含未选改动）与差异摘要已写入 compare-adopt 通道（写入草稿、未自动发送）。\n${res.diffSummary}'
              : 'Adopted ${res.selectedCount}/${res.totalChanged} into compare-adopt draft (not sent).\n${res.diffSummary}')
          : (zh
              ? '已取消写入：草稿、原方案和数据保持不变，未写入任何未选改动。'
              : 'Cancelled: draft unchanged.');
    });
  }

  PlanCompareField _defaultBringField(PlanCompareAnalysis analysis) {
    if (analysis.changedFields.isNotEmpty) return analysis.changedFields.first;
    if (analysis.fields.isNotEmpty) return analysis.fields.first;
    return const PlanCompareField(
      key: '开始',
      leftValue: '',
      rightValue: '',
      missingLeft: true,
      missingRight: true,
      isStandardSlot: false,
    );
  }

  Widget _buildArrangeCard(BuildContext context, PlanCompareAnalysis analysis,
      bool zh, ColorScheme scheme) {
    final snap = _savedArrange;
    if (snap == null) return const SizedBox.shrink();
    final startMs = snap.draft.startAtMs;
    String timeStr = '';
    if (startMs != null) {
      final dt = DateTime.fromMillisecondsSinceEpoch(startMs);
      final mo = dt.month.toString().padLeft(2, '0');
      final d = dt.day.toString().padLeft(2, '0');
      final hh = dt.hour.toString().padLeft(2, '0');
      final mm = dt.minute.toString().padLeft(2, '0');
      timeStr = '$mo-$d $hh:$mm';
    }
    final locStr = (snap.draft.location ?? '').trim();
    final costStr =
        (snap.customFields['费用'] ?? snap.customFields['预算'] ?? '').trim();

    Widget col(String label, String val, String valueKey) => Expanded(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(label, style: IuiTokens.metaStyle(context)),
              const SizedBox(height: 3),
              // 未知留空：不编“待定/未知”占位值
              Text(val,
                  key: ValueKey(valueKey),
                  style: TextStyle(fontSize: 13.5, color: scheme.onSurface)),
            ],
          ),
        );

    return Container(
      key: const ValueKey('plan-arrange-saved-card'),
      margin: const EdgeInsets.only(top: 10),
      padding: const EdgeInsets.all(10),
      decoration: BoxDecoration(
        border: Border.all(color: scheme.outlineVariant),
        borderRadius: BorderRadius.circular(8),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Expanded(
                child: Text(
                    zh ? '已确认安排卡（本地草案，未自动发送）' : 'Saved plan card (local draft)',
                    style: TextStyle(
                        fontSize: 13,
                        fontWeight: FontWeight.w700,
                        color: scheme.onSurface)),
              ),
              TextButton(
                key: const ValueKey('plan-arrange-card-bring'),
                onPressed: () => _bringFieldToArrange(
                    context, analysis, _defaultBringField(analysis)),
                child: Text(zh ? '把这项带到安排' : 'Bring to plan',
                    style: const TextStyle(fontSize: 12)),
              ),
            ],
          ),
          const SizedBox(height: 6),
          Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              col(zh ? '时间' : 'Time', timeStr, 'plan-arrange-time-value'),
              const SizedBox(width: 8),
              col(zh ? '地点' : 'Place', locStr, 'plan-arrange-location-value'),
              const SizedBox(width: 8),
              col(zh ? '费用' : 'Cost', costStr, 'plan-arrange-cost-value'),
            ],
          ),
        ],
      ),
    );
  }
}

// ============================================================================
// ④ 离开后有何变化：轻量内联条（零变化返回空组件，绝不进首页仪表盘）
// ============================================================================

class AwayChangesBanner extends StatefulWidget {
  const AwayChangesBanner({
    super.key,
    required this.summary,
    required this.onLocate,
    required this.onReadUpTo,
    required this.onReadAll,
    required this.onBackToAnchor,
  });

  final AwayChangeSummary summary;
  final ValueChanged<AwayChangeEntry> onLocate;
  final Future<void> Function(int cursor) onReadUpTo;
  final Future<void> Function() onReadAll;
  final VoidCallback onBackToAnchor;

  @override
  State<AwayChangesBanner> createState() => _AwayChangesBannerState();
}

class _AwayChangesBannerState extends State<AwayChangesBanner> {
  bool _expanded = false;

  String _kindText(BuildContext context, AwayChangeKind kind) => switch (kind) {
        AwayChangeKind.completed => mozeT(context, 'Done', '完成'),
        AwayChangeKind.failed => mozeT(context, 'Failed/Stopped', '失败/停止'),
        AwayChangeKind.needsDecision => mozeT(context, 'Needs decision', '需决定'),
      };

  @override
  Widget build(BuildContext context) {
    final s = widget.summary;
    if (s.isEmpty) return const SizedBox.shrink();
    final scheme = Theme.of(context).colorScheme;
    final reduce = MediaQuery.disableAnimationsOf(context);
    final parts = <String>[
      if (s.completedCount > 0)
        '${s.completedCount} ${mozeT(context, 'completed', '项完成')}',
      if (s.failedCount > 0)
        '${s.failedCount} ${mozeT(context, 'failed/stopped', '项失败/停止')}',
      if (s.decisionCount > 0)
        '${s.decisionCount} ${mozeT(context, 'need decision', '项需决定')}',
    ];

    return Container(
      key: const ValueKey('away-changes-banner'),
      margin: const EdgeInsets.fromLTRB(12, 4, 12, 4),
      decoration: BoxDecoration(
        borderRadius: BorderRadius.circular(10),
        color: scheme.secondaryContainer.withValues(alpha: 0.32),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        mainAxisSize: MainAxisSize.min,
        children: [
          InkWell(
            key: const ValueKey('away-expand-toggle'),
            borderRadius: BorderRadius.circular(10),
            onTap: () => setState(() => _expanded = !_expanded),
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 7),
              child: Row(
                children: [
                  Icon(Icons.schedule_send_outlined,
                      size: 15, color: scheme.primary),
                  const SizedBox(width: 6),
                  Expanded(
                    child: Text(
                      '${mozeT(context, 'Since you left', '离开后')}：${parts.join(' · ')}',
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: const TextStyle(
                          fontSize: 12.5, fontWeight: FontWeight.w600),
                    ),
                  ),
                  Text(
                      _expanded
                          ? mozeT(context, 'Less', '收起')
                          : mozeT(context, 'View', '查看'),
                      style: TextStyle(fontSize: 12, color: scheme.primary)),
                  const SizedBox(width: 2),
                  Icon(_expanded ? Icons.expand_less : Icons.expand_more,
                      size: 16, color: scheme.primary),
                ],
              ),
            ),
          ),
          AnimatedSize(
            duration: reduce ? Duration.zero : MozeMotion.enter,
            curve: Curves.easeOutCubic,
            child: !_expanded
                ? const SizedBox.shrink()
                : Padding(
                    padding: const EdgeInsets.fromLTRB(10, 0, 8, 8),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: [
                        for (final e in s.entries)
                          Padding(
                            key: ValueKey('away-entry-${e.messageId}'),
                            padding: const EdgeInsets.symmetric(vertical: 4),
                            child: Row(
                              children: [
                                Expanded(
                                  child: Text(
                                    '【${_kindText(context, e.kind)}】${e.label}',
                                    maxLines: 1,
                                    overflow: TextOverflow.ellipsis,
                                    style: const TextStyle(fontSize: 12.5),
                                  ),
                                ),
                                TextButton(
                                  key: ValueKey('away-locate-${e.messageId}'),
                                  onPressed: () => widget.onLocate(e),
                                  style: TextButton.styleFrom(
                                      visualDensity: VisualDensity.compact),
                                  child: Text(mozeT(context, 'Locate', '定位')),
                                ),
                                TextButton(
                                  key: ValueKey(
                                      'away-read-up-to-${e.messageId}'),
                                  onPressed: () => widget.onReadUpTo(e.cursor),
                                  style: TextButton.styleFrom(
                                      visualDensity: VisualDensity.compact),
                                  child:
                                      Text(mozeT(context, 'Read here', '读到这里')),
                                ),
                              ],
                            ),
                          ),
                        Row(
                          children: [
                            TextButton.icon(
                              key: const ValueKey('away-back-anchor'),
                              onPressed: widget.onBackToAnchor,
                              icon: const Icon(Icons.my_location, size: 14),
                              label: Text(mozeT(
                                  context, 'Back to where I was', '回到原位')),
                              style: TextButton.styleFrom(
                                  visualDensity: VisualDensity.compact),
                            ),
                            const Spacer(),
                            TextButton(
                              key: const ValueKey('away-read-all'),
                              onPressed: () => widget.onReadAll(),
                              style: TextButton.styleFrom(
                                  visualDensity: VisualDensity.compact),
                              child:
                                  Text(mozeT(context, 'Mark all read', '全部读完')),
                            ),
                          ],
                        ),
                      ],
                    ),
                  ),
          ),
        ],
      ),
    );
  }
}

// ============================================================================
// ⑤ 我有 15 分钟：5/15/30/自定义分钟、未知耗时本人补充、暂停存进度与完成分开
// ============================================================================

class FifteenMinutesPanel extends StatefulWidget {
  const FifteenMinutesPanel({
    super.key,
    required this.workspaceScope,
    required this.nowMs,
    required this.candidatesLoader,
    required this.busyLoader,
    required this.onOpenCandidate,
    required this.onCompleteCandidate,
    required this.canComplete,
    this.deviceOnline = true,
  });

  final String workspaceScope;
  final int Function() nowMs;
  final List<TimeFitCandidate> Function() candidatesLoader;
  final List<TimeFitBusyWindow> Function() busyLoader;
  final Future<void> Function(TimeFitCandidate candidate) onOpenCandidate;
  final Future<bool> Function(TimeFitCandidate candidate) onCompleteCandidate;
  final bool Function(TimeFitCandidate candidate) canComplete;
  final bool deviceOnline;

  @override
  State<FifteenMinutesPanel> createState() => _FifteenMinutesPanelState();
}

class _FifteenMinutesPanelState extends State<FifteenMinutesPanel> {
  int _budget = 15;
  final Map<String, int> _manualEstimates = <String, int>{};
  final TimeFitProgressLedger _progress = TimeFitProgressLedger();
  bool _showAlternatives = false;
  bool _busyAction = false;
  String _storageKey = '';

  @override
  void initState() {
    super.initState();
    _storageKey = 'moze_timefit_v1_${widget.workspaceScope}';
    unawaited(_loadSaved());
  }

  Future<void> _loadSaved() async {
    try {
      final raw = await mozeFrontendChannel.invokeMapMethod<String, Object?>(
          'getWidgetState', {'key': _storageKey});
      if (!mounted || raw == null) return;
      final est = raw['estimates'];
      final p = raw['progress'];
      setState(() {
        if (est is Map) {
          est.forEach((k, v) {
            if (v is num && v > 0) _manualEstimates['$k'] = v.toInt();
          });
        }
        if (p != null) _progress.loadFromJson(p);
      });
    } catch (e, st) {
          mozeLog.warn('delta_panels_801', 'caught exception in delta_panels_801.loadFromJson', e, st);
        }
  }

  Future<void> _saveLocal() async {
    try {
      await mozeFrontendChannel.invokeMethod<void>('saveWidgetState', {
        'key': _storageKey,
        'state': {
          'estimates': _manualEstimates,
          'progress': _progress.toJson(),
        },
      });
      mozeTimeFitProgressRevision.value++;
    } catch (e, st) {
          mozeLog.warn('delta_panels_801', 'caught exception in delta_panels_801.toJson', e, st);
        }
  }

  Future<int?> _askMinutes(String title, String initial) async {
    final ctrl = TextEditingController(text: initial);
    try {
      return await showDialog<int>(
        context: context,
        builder: (dctx) => AlertDialog(
          title: Text(title),
          content: TextField(
            key: const ValueKey('timefit-minutes-input'),
            controller: ctrl,
            autofocus: true,
            keyboardType: TextInputType.number,
            decoration: InputDecoration(
                suffixText: v081IsZh(dctx) ? '分钟' : 'min',
                border: const OutlineInputBorder()),
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.of(dctx).pop(),
              child: Text(mozeT(dctx, 'Cancel', '取消')),
            ),
            FilledButton(
              key: const ValueKey('timefit-minutes-confirm'),
              onPressed: () {
                final n = int.tryParse(ctrl.text.trim());
                if (n != null && n > 0 && n <= 240) {
                  Navigator.of(dctx).pop(n);
                }
              },
              child: Text(mozeT(dctx, 'OK', '确定')),
            ),
          ],
        ),
      );
    } finally {
      // 等弹窗动画结束再 dispose controller，避免焦点文本框仍在使用的警告。
      Future.delayed(const Duration(milliseconds: 250), ctrl.dispose);
    }
  }

  Future<void> _pauseOption(TimeFitOption option) async {
    final zh = v081IsZh(context);
    final noteCtrl = TextEditingController();
    final stepCtrl = TextEditingController();
    final remainCtrl =
        TextEditingController(text: '${option.effectiveMinutes}');
    String? note;
    String stepText = '';
    int? remainingMin;
    try {
      note = await showDialog<String>(
        context: context,
        builder: (dctx) => StatefulBuilder(
          builder: (ctx, setDlg) => AlertDialog(
            title: Text(zh ? '暂停并保存进度' : 'Pause & save progress'),
            content: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                TextField(
                  key: const ValueKey('timefit-pause-step-input'),
                  controller: stepCtrl,
                  decoration: InputDecoration(
                    labelText: zh ? '当前步骤（下次从这里接着做）' : 'Current step',
                    border: const OutlineInputBorder(),
                    isDense: true,
                  ),
                  onChanged: (_) => stepText = stepCtrl.text.trim(),
                ),
                const SizedBox(height: 8),
                TextField(
                  key: const ValueKey('timefit-pause-remain-input'),
                  controller: remainCtrl,
                  keyboardType: TextInputType.number,
                  decoration: InputDecoration(
                    labelText: zh ? '剩余估时（分钟）' : 'Remaining minutes',
                    border: const OutlineInputBorder(),
                    isDense: true,
                  ),
                  onChanged: (_) =>
                      remainingMin = int.tryParse(remainCtrl.text.trim()),
                ),
                const SizedBox(height: 8),
                TextField(
                  key: const ValueKey('timefit-pause-note-input'),
                  controller: noteCtrl,
                  decoration: InputDecoration(
                    hintText: zh ? '记一下做到哪了（可选）' : 'Where did you pause?',
                    border: const OutlineInputBorder(),
                  ),
                ),
              ],
            ),
            actions: [
              TextButton(
                  onPressed: () => Navigator.of(dctx).pop(),
                  child: Text(mozeT(dctx, 'Cancel', '取消'))),
              FilledButton(
                key: const ValueKey('timefit-pause-save'),
                onPressed: () => Navigator.of(dctx).pop(
                    noteCtrl.text.trim().isNotEmpty
                        ? noteCtrl.text.trim()
                        : (stepCtrl.text.trim().isNotEmpty
                            ? stepCtrl.text.trim()
                            : (zh ? '已保存当前进度' : 'Progress saved'))),
                child: Text(mozeT(dctx, 'Save pause', '保存进度')),
              ),
            ],
          ),
        ),
      );
    } finally {
      Future.delayed(const Duration(milliseconds: 250), () {
        noteCtrl.dispose();
        stepCtrl.dispose();
        remainCtrl.dispose();
      });
    }
    if (note == null || !mounted) return;
    final c = option.candidate;
    _progress.pauseItem(
      itemId: c.id,
      title: c.title,
      note:
          note.isEmpty ? (zh ? '时间片内暂停，尚未标记完成' : 'Paused in time slice') : note,
      nowMs: widget.nowMs(),
      currentStep:
          stepText.isNotEmpty ? stepText : (note.isNotEmpty ? note : ''),
      sourceAnchor: c.sourceRef ?? c.id,
      remainingMinutes: remainingMin ?? option.effectiveMinutes,
    );
    await _saveLocal();
    if (!mounted) return;
    setState(() {});
    ScaffoldMessenger.maybeOf(context)?.showSnackBar(SnackBar(
      content: Text(zh
          ? '已保存暂停进度，任务仍为进行中（未标完成）。'
          : 'Progress saved; task remains in progress.'),
    ));
  }

  Future<void> _resumePaused(TimeFitPauseRecord r) async {
    final zh = v081IsZh(context);
    final candidates = widget.candidatesLoader();
    TimeFitCandidate? match;
    for (final c in candidates) {
      if (c.id == r.itemId) {
        match = c;
        break;
      }
    }
    if (match != null && match.available) {
      final stale = mozeTimeFitPauseIsStale(r, widget.nowMs());
      if (!stale) {
        // 直接续做直达对应来源/步骤面；不标完成，保留暂停记录直到真正完成或手动结束。
        widget.onOpenCandidate(match);
        return;
      }
      if (!mounted) return;
      final choice = await showDialog<String>(
        context: context,
        builder: (dctx) => AlertDialog(
          title: Text(zh ? '继续上次 · 暂停已超过 72 小时' : 'Paused over 72 hours ago'),
          content: Text(
              '${r.title}\n\n${zh ? '上次保存已放置较久，请确认剩余估时和步骤仍准确，再选择是否接着做。' : 'Confirm time and step before continuing.'}'),
          actions: [
            TextButton(
              onPressed: () => Navigator.of(dctx).pop('keep'),
              child: Text(zh ? '保留进度稍后继续' : 'Keep for later'),
            ),
            TextButton(
              key: const ValueKey('timefit-resume-drop'),
              onPressed: () => Navigator.of(dctx).pop('drop'),
              child: Text(zh ? '结束这条暂停记录' : 'End pause record'),
            ),
            FilledButton.tonal(
              key: const ValueKey('timefit-resume-force-open'),
              onPressed: () => Navigator.of(dctx).pop('open'),
              child: Text(zh ? '核对后接着做' : 'Review & continue'),
            ),
          ],
        ),
      );
      if (!mounted || choice == null) return;
      if (choice == 'open') {
        widget.onOpenCandidate(match);
      } else if (choice == 'drop') {
        setState(() => _progress.clearPaused(r.itemId));
        await _saveLocal();
      }
      return;
    }
    if (!mounted) return;
    final reason = match == null
        ? (zh
            ? '来源事项已删除，或已切换到其他工作区（跨工作区不直接展示来源内容）。'
            : 'Source deleted or belongs to another workspace.')
        : (zh
            ? '当前暂时不可用：${match.unavailableReason ?? '离线或缺少访问权限'}'
            : 'Currently unavailable.');
    final choice = await showDialog<String>(
      context: context,
      builder: (dctx) => AlertDialog(
        title: Text(zh ? '暂时无法直接续做' : 'Cannot resume directly'),
        content: Text('${r.title}\n\n$reason'),
        actions: [
          if (match != null)
            TextButton(
              key: const ValueKey('timefit-resume-force-open'),
              onPressed: () => Navigator.of(dctx).pop('open'),
              child: Text(zh ? '仍尝试打开来源' : 'Try opening anyway'),
            ),
          TextButton(
            onPressed: () => Navigator.of(dctx).pop('keep'),
            child: Text(zh ? '保留进度稍后继续' : 'Keep for later'),
          ),
          TextButton(
            key: const ValueKey('timefit-resume-drop'),
            onPressed: () => Navigator.of(dctx).pop('drop'),
            child: Text(zh ? '结束这条暂停记录' : 'End pause record'),
          ),
        ],
      ),
    );
    if (!mounted || choice == null) return;
    if (choice == 'open' && match != null) {
      widget.onOpenCandidate(match);
    } else if (choice == 'drop') {
      setState(() => _progress.clearPaused(r.itemId));
      await _saveLocal();
    }
  }

  Future<void> _completeOption(TimeFitOption option) async {
    if (_busyAction) return;
    final zh = v081IsZh(context);
    final c = option.candidate;
    final ok = await showDialog<bool>(
      context: context,
      builder: (dctx) => AlertDialog(
        title: Text(zh ? '确认已完成这件事？' : 'Mark complete?'),
        content: Text(
            '${c.title}\n${zh ? '只会更新这件事的真实完成状态，不影响其它安排。' : 'Updates completion state only.'}'),
        actions: [
          TextButton(
              onPressed: () => Navigator.of(dctx).pop(false),
              child: Text(mozeT(dctx, 'Cancel', '取消'))),
          FilledButton(
            key: const ValueKey('timefit-complete-confirm'),
            onPressed: () => Navigator.of(dctx).pop(true),
            child: Text(zh ? '确认完成' : 'Complete'),
          ),
        ],
      ),
    );
    if (ok != true || !mounted) return;
    setState(() => _busyAction = true);
    try {
      final done = await widget.onCompleteCandidate(c);
      if (!mounted) return;
      if (done) {
        _progress.clearPaused(c.id);
        await _saveLocal();
      }
      if (!mounted) return;
      setState(() => _busyAction = false);
      if (!done) {
        ScaffoldMessenger.maybeOf(context)?.showSnackBar(SnackBar(
          content: Text(zh ? '未能确认完成，状态保持原样。' : 'Could not mark complete.'),
        ));
      }
    } catch (e) {
      if (!mounted) return;
      setState(() => _busyAction = false);
      ScaffoldMessenger.maybeOf(context)?.showSnackBar(SnackBar(
        content: Text('${zh ? '完成失败' : 'Failed'}: $e'),
      ));
    }
  }

  @override
  Widget build(BuildContext context) {
    final zh = v081IsZh(context);
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final result = computeTimeFit(
      budgetMinutes: _budget,
      nowMs: widget.nowMs(),
      candidates: widget.candidatesLoader(),
      busyWindows: widget.busyLoader(),
      manualEstimates: _manualEstimates,
      deviceOnline: widget.deviceOnline,
      zh: zh,
    );

    return Padding(
      key: const ValueKey('fifteen-minutes-panel'),
      padding: const EdgeInsets.fromLTRB(0, 4, 0, 4),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        mainAxisSize: MainAxisSize.min,
        children: [
          Row(
            key: const ValueKey('timefit-budget-row'),
            crossAxisAlignment: CrossAxisAlignment.center,
            children: [
              Text(zh ? '可用时间' : 'Time', style: IuiTokens.metaStyle(context)),
              const SizedBox(width: 8),
              Expanded(
                child: Wrap(
                  spacing: 6,
                  runSpacing: 4,
                  children: [
                    for (final m in const [5, 15, 30])
                      IuiQuietChip(
                        dense: true,
                        label: zh ? '$m 分钟' : '$m min',
                        selected: _budget == m,
                        onTap: () => setState(() => _budget = m),
                      ),
                    IuiQuietChip(
                      key: const ValueKey('timefit-custom-chip'),
                      dense: true,
                      label: zh && ![5, 15, 30].contains(_budget)
                          ? '$_budget 分钟'
                          : (zh ? '自定' : 'Custom'),
                      selected: ![5, 15, 30].contains(_budget),
                      onTap: () async {
                        final n = await _askMinutes(
                            zh ? '自定义可用分钟（1–240）' : 'Custom minutes',
                            '$_budget');
                        if (n != null && mounted) setState(() => _budget = n);
                      },
                    ),
                  ],
                ),
              ),
            ],
          ),
          const SizedBox(height: 8),
          if (result.fits.isNotEmpty) ...[
            _buildOption(context, result.fits.first, best: true),
            if (result.fits.length > 1) ...[
              TextButton(
                key: const ValueKey('timefit-toggle-alternatives'),
                onPressed: () =>
                    setState(() => _showAlternatives = !_showAlternatives),
                style: TextButton.styleFrom(
                    visualDensity: VisualDensity.compact,
                    alignment: Alignment.centerLeft,
                    padding: EdgeInsets.zero),
                child: Text(_showAlternatives
                    ? (zh ? '收起其它合适事项' : 'Hide alternatives')
                    : (zh
                        ? '还有 ${result.fits.length - 1} 件也放得下'
                        : 'More options')),
              ),
              if (_showAlternatives)
                for (final alt in result.fits.skip(1))
                  Padding(
                    padding: const EdgeInsets.only(top: 4),
                    child: _buildOption(context, alt, best: false),
                  ),
            ],
          ] else
            Padding(
              padding: const EdgeInsets.symmetric(vertical: 4),
              child: Text(result.emptyReason ?? '',
                  key: const ValueKey('timefit-empty-reason'),
                  style: TextStyle(
                      fontSize: 12.5,
                      height: 1.5,
                      color: scheme.onSurfaceVariant)),
            ),
          if (result.unknownDuration.isNotEmpty) ...[
            const SizedBox(height: 8),
            Text(zh ? '耗时未知 · 你补充分钟数后再匹配（不替你猜）' : 'Unknown duration',
                style: IuiTokens.metaStyle(context)),
            for (final c in result.unknownDuration)
              Padding(
                key: ValueKey('timefit-unknown-${c.id}'),
                padding: const EdgeInsets.symmetric(vertical: 2),
                child: Row(
                  children: [
                    Expanded(
                      child: Text(c.title,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: const TextStyle(fontSize: 12.5)),
                    ),
                    TextButton(
                      onPressed: () async {
                        final n = await _askMinutes(
                            zh
                                ? '「${c.title}」预计需要多少分钟？'
                                : 'Minutes for ${c.title}',
                            '');
                        if (n != null && mounted) {
                          setState(() => _manualEstimates[c.id] = n);
                          await _saveLocal();
                        }
                      },
                      style: TextButton.styleFrom(
                          visualDensity: VisualDensity.compact),
                      child: Text(zh ? '补充分钟' : 'Set min'),
                    ),
                  ],
                ),
              ),
          ],
          if (_progress.pausedRecords.isNotEmpty) ...[
            const SizedBox(height: 8),
            Text(zh ? '暂停中的进度（未完成）' : 'Paused (not completed)',
                style: IuiTokens.metaStyle(context)),
            for (final r in _progress.pausedRecords.take(2))
              Padding(
                key: ValueKey('timefit-paused-${r.itemId}'),
                padding: const EdgeInsets.only(top: 2),
                child: Row(
                  children: [
                    Expanded(
                      child: Text(
                        '${r.title}${r.currentStep.isNotEmpty ? ' · ${r.currentStep}' : (r.note.isNotEmpty ? '：${r.note}' : '')}${r.remainingMinutes != null ? '（余约 ${r.remainingMinutes} 分钟）' : ''}',
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(
                            fontSize: 12, color: scheme.onSurfaceVariant),
                      ),
                    ),
                    TextButton(
                      key: ValueKey('timefit-resume-${r.itemId}'),
                      onPressed: () => _resumePaused(r),
                      style: TextButton.styleFrom(
                          visualDensity: VisualDensity.compact,
                          padding: const EdgeInsets.symmetric(horizontal: 8)),
                      child: Text(zh ? '继续' : 'Resume'),
                    ),
                  ],
                ),
              ),
          ],
        ],
      ),
    );
  }

  Widget _buildOption(BuildContext context, TimeFitOption option,
      {required bool best}) {
    final zh = v081IsZh(context);
    final c = option.candidate;
    final scheme = Theme.of(context).colorScheme;
    return Container(
      key: best
          ? ValueKey('timefit-best-${c.id}')
          : ValueKey('timefit-alt-${c.id}'),
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
      color: best
          ? scheme.primaryContainer.withValues(alpha: 0.25)
          : scheme.surfaceContainerHighest.withValues(alpha: 0.25),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(c.title,
              style: TextStyle(
                  fontSize: 13.5,
                  fontWeight: FontWeight.w600,
                  color: scheme.onSurface)),
          const SizedBox(height: 3),
          Text(
            '预计 ${option.effectiveMinutes} 分钟${option.filledByUser ? '（本人补充）' : ''} · ${option.dueText}\n${option.materialsText}',
            style: TextStyle(
                fontSize: 12, height: 1.5, color: scheme.onSurfaceVariant),
          ),
          const SizedBox(height: 4),
          Wrap(
            spacing: 6,
            runSpacing: 2,
            children: [
              FilledButton.tonal(
                key: ValueKey('timefit-open-${c.id}'),
                onPressed: _busyAction ? null : () => widget.onOpenCandidate(c),
                style: FilledButton.styleFrom(
                    visualDensity: VisualDensity.compact),
                child: Text(zh ? '开始' : 'Start'),
              ),
              OutlinedButton(
                key: ValueKey('timefit-pause-${c.id}'),
                onPressed: _busyAction ? null : () => _pauseOption(option),
                style: OutlinedButton.styleFrom(
                    visualDensity: VisualDensity.compact),
                child: Text(zh ? '暂停存进度' : 'Pause'),
              ),
              if (widget.canComplete(c))
                TextButton(
                  key: ValueKey('timefit-complete-${c.id}'),
                  onPressed: _busyAction ? null : () => _completeOption(option),
                  style: TextButton.styleFrom(
                      visualDensity: VisualDensity.compact),
                  child: Text(zh ? '完成' : 'Done'),
                ),
            ],
          ),
        ],
      ),
    );
  }
}
