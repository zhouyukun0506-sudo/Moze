import 'package:material_ui/material_ui.dart';

import '../v070/action_schedule_700.dart';
import '../v081/delta_models_801.dart';

/// 方案只采纳变化项（802 K3.2 第三批 ③）：
/// 只把选中的日期、地点、时间或预算写进本地安排草案；出发时间等由
/// [mozeActionTimeline] 重算联动，独立跟进提醒与未选中字段保持不动。
/// 确认前零外写；确认后仅持久化到宿主本地 widget state（绝不调用外发/日程接口），
/// 源文件或目标草案已变化时拒绝盲写并要求重新核对；每次局部更改可逐层撤回并看到真实恢复结果。

String mozePlanDraftFingerprint(MozePlanArrangeSnapshot snap) {
  final d = snap.draft;
  return <Object?>[
    d.startAtMs,
    d.endAtMs,
    d.location,
    d.followUpAtMs,
    d.travelMinutes,
    d.earlyArrivalMinutes,
    d.deadlineAtMs,
    d.title,
    snap.customFields.entries.map((e) => '${e.key}=${e.value}').toList()
      ..sort(),
  ].join('|');
}

String mozeCompareSourceFingerprint(String left, String right) =>
    'L${left.length}:${left.hashCode}:R${right.length}:${right.hashCode}';

class MozePlanArrangeSnapshot {
  const MozePlanArrangeSnapshot({
    required this.draft,
    this.customFields = const {},
  });

  final MozeActionDraft draft;
  final Map<String, String> customFields;

  Map<String, Object?> toJson() => {
        'draft': draft.toJson(),
        'customFields': customFields,
      };

  static MozePlanArrangeSnapshot? fromJson(Object? raw) {
    if (raw is! Map) return null;
    final d = MozeActionDraft.fromJson(raw['draft']);
    if (d == null) return null;
    final cf = <String, String>{};
    if (raw['customFields'] is Map) {
      (raw['customFields'] as Map).forEach((k, v) {
        if (v != null) cf['$k'] = '$v';
      });
    }
    return MozePlanArrangeSnapshot(draft: d, customFields: cf);
  }
}

class MozePlanPartialPreview {
  const MozePlanPartialPreview({
    required this.fieldKey,
    required this.chosenLabel,
    required this.chosenValue,
    required this.changed,
    required this.linked,
    required this.kept,
    required this.keptNotes,
    required this.nextSnapshot,
  });

  final String fieldKey;
  final String chosenLabel;
  final String chosenValue;
  final List<MozeActionEditChange> changed;
  final List<MozeActionEditChange> linked;
  final List<MozeActionEditChange> kept;
  final List<String> keptNotes;
  final MozePlanArrangeSnapshot nextSnapshot;
}

bool _fieldUpdatesMainStart(String key, String value) {
  final hasClock = RegExp(r'\d{1,2}\s*[:：点时]\s*\d{0,2}').hasMatch(value);
  if (!hasClock) return false;
  if (key.contains('预算') || key.contains('费用') || key.contains('价格')) {
    return false;
  }
  if (key == '出发' || key.contains('出发时间')) return false;
  return true;
}

int? _resolveFieldClockMs(String value, int baseMs, int nowMs, int tz) {
  final clock = RegExp(r'(\d{1,2})\s*[:：点时]\s*(\d{1,2})?').firstMatch(value);
  if (clock == null) return null;
  final hour = int.tryParse(clock.group(1)!) ?? 0;
  final minute = int.tryParse(clock.group(2) ?? '0') ?? 0;
  if (hour < 0 || hour > 23 || minute < 0 || minute > 59) return null;
  final hasExplicitDate =
      RegExp(r'(明天|后天|周|星期|\d{1,2}\s*月|\d{1,2}\s*[日号])').hasMatch(value);
  if (!hasExplicitDate) {
    final base = DateTime.fromMillisecondsSinceEpoch(baseMs);
    return DateTime(base.year, base.month, base.day, hour, minute)
        .millisecondsSinceEpoch;
  }
  final parsed = mozeParseActionDraftSegment(
    '开会 $value',
    workspace: 'tmp',
    receivedAtMs: nowMs,
    tzOffsetMinutes: tz,
  );
  return parsed?.startAtMs;
}

/// 纯函数：仅应用选中的一项，返回三组说明（改了什么 / 联动什么 / 保持什么）与新快照。
MozePlanPartialPreview mozeBuildPartialFieldPreview({
  required MozePlanArrangeSnapshot base,
  required String fieldKey,
  required String fieldValue,
  required String chosenLabel,
  required int nowMs,
  required int tzOffsetMinutes,
  Map<String, String> otherUnselectedFields = const {},
}) {
  var afterDraft = base.draft.copyWith(forbidAutoSend: true);
  final nextCustom = Map<String, String>.from(base.customFields);
  final changed = <MozeActionEditChange>[];
  final keptNotes = <String>[];

  final cleanVal = fieldValue.trim();
  final cleanKey = fieldKey.trim();

  if (cleanKey == '出发' || cleanKey.contains('出发时间')) {
    final targetDepart = _resolveFieldClockMs(
      cleanVal,
      base.draft.startAtMs ?? nowMs,
      nowMs,
      tzOffsetMinutes,
    );
    if (targetDepart != null) {
      final leadMs = ((base.draft.travelMinutes ?? 0) +
              (base.draft.earlyArrivalMinutes ?? 0)) *
          60000;
      afterDraft = afterDraft.copyWith(startAtMs: targetDepart + leadMs);
      nextCustom['出发'] = mozeFormatLocalTime(targetDepart, tzOffsetMinutes);
      final beforeTl = mozeActionTimeline(base.draft);
      if (beforeTl != null) {
        changed.add(MozeActionEditChange(
            '出发',
            mozeFormatLocalTime(beforeTl.departAtMs, tzOffsetMinutes),
            mozeFormatLocalTime(targetDepart, tzOffsetMinutes)));
      } else {
        changed.add(MozeActionEditChange('出发', '未设置', cleanVal));
      }
    } else {
      nextCustom[cleanKey] = cleanVal;
      changed.add(MozeActionEditChange(
          cleanKey, base.customFields[cleanKey] ?? '未设置', cleanVal));
    }
  } else if (cleanKey.contains('费用') ||
      cleanKey.contains('预算') ||
      cleanKey.contains('价格') ||
      cleanKey.toLowerCase().contains('budget')) {
    final old = nextCustom['预算'] ?? '未设置';
    nextCustom['预算'] = cleanVal;
    nextCustom['费用'] = cleanVal;
    changed.add(MozeActionEditChange('预算', old, cleanVal));
  } else if (cleanKey.contains('地点') ||
      cleanKey.contains('住宿') ||
      cleanKey.toLowerCase() == 'location') {
    final oldLoc = base.draft.location ?? '未设置';
    afterDraft = afterDraft.copyWith(location: cleanVal);
    nextCustom['地点'] = cleanVal;
    changed.add(MozeActionEditChange('地点', oldLoc, cleanVal));
  } else if (_fieldUpdatesMainStart(cleanKey, cleanVal)) {
    final baseStart = base.draft.startAtMs ?? nowMs;
    final nextStart =
        _resolveFieldClockMs(cleanVal, baseStart, nowMs, tzOffsetMinutes);
    if (nextStart != null) {
      final beforeLabel = base.draft.startAtMs != null
          ? mozeFormatLocalTime(base.draft.startAtMs!, tzOffsetMinutes)
          : '未设置';
      afterDraft = afterDraft.copyWith(startAtMs: nextStart);
      changed.add(MozeActionEditChange('开始时间', beforeLabel,
          mozeFormatLocalTime(nextStart, tzOffsetMinutes)));
    } else {
      nextCustom[cleanKey] = cleanVal;
      changed.add(MozeActionEditChange(
          cleanKey, base.customFields[cleanKey] ?? '未设置', cleanVal));
    }
  } else {
    final old = nextCustom[cleanKey] ?? '未设置';
    nextCustom[cleanKey] = cleanVal;
    changed.add(MozeActionEditChange(cleanKey, old, cleanVal));
  }

  // 复用现有模型计算全部自动派生差异：开会/出发/独立跟进。
  final derived =
      mozeDescribeActionEdit(base.draft, afterDraft, tzOffsetMinutes);
  final linked = <MozeActionEditChange>[];
  final kept = <MozeActionEditChange>[];
  for (final e in derived) {
    if (e.unchanged || e.before == e.after) {
      kept.add(
          MozeActionEditChange(e.label, e.before, e.after, unchanged: true));
    } else if (e.label == '出发' && !changed.any((c) => c.label == '出发')) {
      linked.add(e);
    } else if (e.label == '开会' && cleanKey != '出发') {
      // 主时间的「开会」标签已按字段名展示在 changed 中，不重复堆一条，仅保留出发联动。
      continue;
    } else if (e.label == '出发') {
      linked.add(e);
    }
  }
  // 若地点或预算变更导致 startAtMs 未变，上面循环不会误加时间联动；显式标注未选中项保持。
  if (base.draft.location != null &&
      afterDraft.location == base.draft.location) {
    keptNotes.add('地点保持 ${base.draft.location}');
  }
  for (final entry in otherUnselectedFields.entries) {
    keptNotes.add('未选中的「${entry.key}」：${entry.value}');
  }
  if (base.draft.followUpAtMs == null) {
    keptNotes.add('未设置独立跟进提醒（不自动新增或改动提醒）');
  }
  keptNotes.add('forbidAutoSend=true，不会自动对外发送');

  return MozePlanPartialPreview(
    fieldKey: cleanKey,
    chosenLabel: chosenLabel,
    chosenValue: cleanVal,
    changed: changed,
    linked: linked,
    kept: kept,
    keptNotes: keptNotes,
    nextSnapshot:
        MozePlanArrangeSnapshot(draft: afterDraft, customFields: nextCustom),
  );
}

/// 第三批 ③「方案只采纳变化项」的计算结果：不含未选改动的新方案文本 + 差异摘要。
class MozePartialPlanAdoptResult {
  const MozePartialPlanAdoptResult({
    required this.newPlanText,
    required this.diffSummary,
    required this.diffLines,
    required this.selectedCount,
    required this.totalChanged,
    required this.unselectedCount,
  });

  final String newPlanText;
  final String diffSummary;
  final List<String> diffLines;
  final int selectedCount;
  final int totalChanged;
  final int unselectedCount;
}

int _valueColonIndex(String line) {
  final full = line.indexOf('：');
  if (full >= 0) return full;
  for (var j = 0; j < line.length; j++) {
    if (line.codeUnitAt(j) != 58) continue;
    final prevDigit = j > 0 && RegExp(r'\d').hasMatch(line[j - 1]);
    final nextDigit =
        j + 1 < line.length && RegExp(r'\d').hasMatch(line[j + 1]);
    if (prevDigit && nextDigit) continue;
    return j;
  }
  return -1;
}

/// 以方案 A（left）为底，仅把 [selectedKeys] 勾选的变化字段替换为方案 B（right）的值，
/// 其余行与未勾选字段 100% 保持方案 A 原文，绝不混入未选改动。
MozePartialPlanAdoptResult mozeBuildPartialPlanAdopt({
  required String left,
  required String right,
  required Set<String> selectedKeys,
  bool zh = true,
}) {
  final analysis = analyzePlanCompare(left, right, zh: zh);
  final changed = analysis.changedFields;
  final chosen = <String, PlanCompareField>{
    for (final f in changed)
      if (selectedKeys.contains(f.key)) f.key: f,
  };
  final replaced = <String>{};
  final outLines = <String>[];

  for (final rawLine in left.split('\n')) {
    final trimmed = rawLine.trim();
    if (trimmed.startsWith('|') &&
        trimmed.endsWith('|') &&
        trimmed.length > 2) {
      final cells =
          trimmed.substring(1, trimmed.length - 1).split('|').toList();
      if (cells.length >= 2 && cells[1].trim().isNotEmpty) {
        final rawKey = cells[0].replaceAll(RegExp(r'^[-*#\s]+'), '').trim();
        final canon = canonicalPlanCompareLineKey(rawKey, analysis.kind);
        final f = chosen[canon];
        if (f != null &&
            !replaced.contains(canon) &&
            rawKey != '项目' &&
            rawKey != '字段') {
          cells[1] = ' ${f.rightValue} ';
          outLines.add('|${cells.join('|')}|');
          replaced.add(canon);
          continue;
        }
      }
      outLines.add(rawLine);
      continue;
    }
    final stripped = trimmed.replaceFirst(
        RegExp(r'^(?:[-*+•]\s+|\d+[.)]\s+|#{1,6}\s+)'), '');
    final prefixLen = rawLine.length -
        rawLine.trimLeft().length +
        (trimmed.length - stripped.length);
    final colonInStripped = _valueColonIndex(stripped);
    if (colonInStripped > 0) {
      final colonIdx = prefixLen + colonInStripped;
      final rawKey = stripped.substring(0, colonInStripped);
      final canon = canonicalPlanCompareLineKey(rawKey, analysis.kind);
      final f = chosen[canon];
      if (f != null && !replaced.contains(canon)) {
        final sep = rawLine[colonIdx] == '：' ? '：' : ': ';
        final head = rawLine.substring(0, colonIdx);
        outLines.add('$head$sep${f.rightValue}');
        replaced.add(canon);
        continue;
      }
    }
    outLines.add(rawLine);
  }

  for (final entry in chosen.entries) {
    final key = entry.key;
    final f = entry.value;
    if (!replaced.contains(key)) {
      outLines.add('${f.key}：${f.rightValue}');
      replaced.add(key);
    }
  }

  final diffLines = <String>[
    for (final f in changed)
      if (chosen.containsKey(f.key))
        '${f.key}：${f.leftValue} → ${f.rightValue}',
  ];
  final total = changed.length;
  final sel = chosen.length;
  final uns = total - sel;
  final diffSummary = StringBuffer()
    ..writeln('差异摘要（只采纳 $sel/$total 项变化）：')
    ..write(diffLines.join('\n'));
  if (uns > 0) {
    diffSummary.write('\n未采纳 $uns 项变化，保留方案 A 原字段值。');
  }

  return MozePartialPlanAdoptResult(
    newPlanText: outLines.join('\n').trim(),
    diffSummary: diffSummary.toString().trim(),
    diffLines: diffLines,
    selectedCount: sel,
    totalChanged: total,
    unselectedCount: uns,
  );
}

/// 「把这项带到安排」确认对话框。所有预览只在内存计算；
/// 仅当用户点击「确认只更新这一项」时才调用 [onPersist]（宿主只写本地 widget state）。
class MozePlanBringFieldDialog extends StatefulWidget {
  const MozePlanBringFieldDialog({
    super.key,
    required this.workspaceScope,
    required this.field,
    required this.leftLabel,
    required this.rightLabel,
    required this.leftText,
    required this.rightText,
    required this.initialSnapshot,
    required this.allFieldSummaries,
    required this.nowMs,
    required this.tzOffsetMinutes,
    required this.onPersist,
  });

  final String workspaceScope;
  final PlanCompareField field;
  final String leftLabel;
  final String rightLabel;
  final String leftText;
  final String rightText;
  final MozePlanArrangeSnapshot initialSnapshot;
  final Map<String, String> allFieldSummaries;
  final int nowMs;
  final int tzOffsetMinutes;
  final Future<void> Function(MozePlanArrangeSnapshot snapshot) onPersist;

  @override
  State<MozePlanBringFieldDialog> createState() =>
      _MozePlanBringFieldDialogState();
}

class _MozePlanBringFieldDialogState extends State<MozePlanBringFieldDialog> {
  late MozePlanArrangeSnapshot _current;
  final List<MozePlanArrangeSnapshot> _undoStack = [];
  late String _initialSourceHash;
  bool _chooseB = true;
  bool _busy = false;
  String? _statusMessage;
  String? _lastUndoReport;
  // 目标草案参数（默认从 initialSnapshot 继承，可就地编辑用于核对联动与保持项）。
  late TextEditingController _startCtrl;
  late TextEditingController _followCtrl;

  @override
  void initState() {
    super.initState();
    _current = widget.initialSnapshot;
    _initialSourceHash =
        mozeCompareSourceFingerprint(widget.leftText, widget.rightText);
    _startCtrl = TextEditingController(text: _fmt(_current.draft.startAtMs));
    _followCtrl =
        TextEditingController(text: _fmt(_current.draft.followUpAtMs));
  }

  @override
  void dispose() {
    _startCtrl.dispose();
    _followCtrl.dispose();
    super.dispose();
  }

  String _fmt(int? ms) {
    if (ms == null) return '待定';
    final dt = DateTime.fromMillisecondsSinceEpoch(ms);
    final hh = dt.hour.toString().padLeft(2, '0');
    final mm = dt.minute.toString().padLeft(2, '0');
    return '$hh:$mm';
  }

  int? _parseClockToSameDay(String text, int baseMs) {
    final t = text.trim();
    if (t.isEmpty || t == '待定') return null;
    final m = RegExp(r'(\d{1,2})\s*[:：点时]\s*(\d{1,2})?').firstMatch(t);
    if (m == null) return null;
    final h = int.tryParse(m.group(1)!) ?? -1;
    final mi = int.tryParse(m.group(2) ?? '0') ?? 0;
    if (h < 0 || h > 23 || mi < 0 || mi > 59) return null;
    final base = DateTime.fromMillisecondsSinceEpoch(baseMs);
    return DateTime(base.year, base.month, base.day, h, mi)
        .millisecondsSinceEpoch;
  }

  MozePlanArrangeSnapshot get _baseWithEditedTarget {
    final s = _current.draft.startAtMs ?? widget.nowMs;
    final startMs = _parseClockToSameDay(_startCtrl.text, s);
    final followMs = _parseClockToSameDay(_followCtrl.text, s);
    return MozePlanArrangeSnapshot(
      draft: _current.draft.copyWith(
        startAtMs: startMs ?? _current.draft.startAtMs,
        followUpAtMs: followMs ?? _current.draft.followUpAtMs,
        forbidAutoSend: true,
      ),
      customFields: _current.customFields,
    );
  }

  Map<String, String> get _unselectedMap {
    final m = Map<String, String>.from(widget.allFieldSummaries);
    m.remove(widget.field.key);
    return m;
  }

  @override
  Widget build(BuildContext context) {
    final base = _baseWithEditedTarget;
    final chosenVal =
        _chooseB ? widget.field.rightValue : widget.field.leftValue;
    final chosenLabel = _chooseB ? widget.rightLabel : widget.leftLabel;
    final preview = mozeBuildPartialFieldPreview(
      base: base,
      fieldKey: widget.field.key,
      fieldValue: chosenVal,
      chosenLabel: chosenLabel,
      nowMs: widget.nowMs,
      tzOffsetMinutes: widget.tzOffsetMinutes,
      otherUnselectedFields: _unselectedMap,
    );

    Widget changeRow(MozeActionEditChange c, Color color) => Padding(
          padding: const EdgeInsets.symmetric(vertical: 2),
          child: Text('• ${c.label}：${c.before} → ${c.after}',
              style: TextStyle(fontSize: 13, color: color)),
        );

    final scheme = Theme.of(context).colorScheme;
    return AlertDialog(
      title: const Text('把这项带到安排'),
      content: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 560, maxHeight: 560),
        child: SingleChildScrollView(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            mainAxisSize: MainAxisSize.min,
            children: [
              Text('字段：${widget.field.key}',
                  style: TextStyle(
                      fontWeight: FontWeight.w700, color: scheme.onSurface)),
              const SizedBox(height: 8),
              Wrap(spacing: 8, children: [
                ChoiceChip(
                  key: const ValueKey('plan-bring-choose-a'),
                  label: Text('采用 A：${widget.field.leftValue}'),
                  selected: !_chooseB,
                  onSelected: (_) => setState(() => _chooseB = false),
                ),
                ChoiceChip(
                  key: const ValueKey('plan-bring-choose-b'),
                  label: Text('采用 B：${widget.field.rightValue}'),
                  selected: _chooseB,
                  onSelected: (_) => setState(() => _chooseB = true),
                ),
              ]),
              const SizedBox(height: 8),
              Text('目标本地安排草案（可核对基准时间；未设置项不会编造）：',
                  style:
                      TextStyle(fontSize: 12, color: scheme.onSurfaceVariant)),
              const SizedBox(height: 4),
              Row(children: [
                Expanded(
                  child: TextField(
                    key: const ValueKey('plan-bring-target-start'),
                    controller: _startCtrl,
                    decoration: const InputDecoration(
                        labelText: '目标开始时间', isDense: true),
                    onChanged: (_) => setState(() {}),
                  ),
                ),
                const SizedBox(width: 10),
                Expanded(
                  child: TextField(
                    key: const ValueKey('plan-bring-target-followup'),
                    controller: _followCtrl,
                    decoration: const InputDecoration(
                        labelText: '独立跟进提醒', isDense: true),
                    onChanged: (_) => setState(() {}),
                  ),
                ),
              ]),
              const SizedBox(height: 10),
              Text('改了什么',
                  style: TextStyle(
                      fontWeight: FontWeight.w700, color: scheme.primary)),
              for (final c in preview.changed) changeRow(c, scheme.onSurface),
              const SizedBox(height: 6),
              Text('联动什么',
                  style: TextStyle(
                      fontWeight: FontWeight.w700, color: scheme.tertiary)),
              if (preview.linked.isEmpty)
                const Padding(
                  padding: EdgeInsets.symmetric(vertical: 2),
                  child: Text('• 无联动时间重算', style: TextStyle(fontSize: 13)),
                )
              else
                for (final c in preview.linked) changeRow(c, scheme.onSurface),
              const SizedBox(height: 6),
              Text('保持什么',
                  style: TextStyle(
                      fontWeight: FontWeight.w700,
                      color: scheme.onSurfaceVariant)),
              for (final c in preview.kept)
                Padding(
                  padding: const EdgeInsets.symmetric(vertical: 2),
                  child: Text('• ${c.label}：保持 ${c.after}（不变）',
                      style: TextStyle(
                          fontSize: 13, color: scheme.onSurfaceVariant)),
                ),
              for (final note in preview.keptNotes)
                Padding(
                  padding: const EdgeInsets.symmetric(vertical: 2),
                  child: Text('• $note',
                      style: TextStyle(
                          fontSize: 12.5, color: scheme.onSurfaceVariant)),
                ),
              if (_statusMessage != null) ...[
                const SizedBox(height: 10),
                Container(
                  key: const ValueKey('plan-bring-status'),
                  padding: const EdgeInsets.all(8),
                  color: scheme.secondaryContainer.withValues(alpha: 0.5),
                  child: Text(_statusMessage!,
                      style: const TextStyle(fontSize: 12.5)),
                ),
              ],
              if (_lastUndoReport != null) ...[
                const SizedBox(height: 6),
                Text(_lastUndoReport!,
                    key: const ValueKey('plan-bring-last-undo'),
                    style: TextStyle(fontSize: 12, color: scheme.primary)),
              ],
            ],
          ),
        ),
      ),
      actions: [
        TextButton(
          key: const ValueKey('plan-bring-undo'),
          onPressed: _busy || _undoStack.isEmpty ? null : () => _undoLocal(),
          child: const Text('撤回上次局部更改'),
        ),
        TextButton(
          onPressed: _busy ? null : () => Navigator.of(context).pop(false),
          child: const Text('取消'),
        ),
        FilledButton(
          key: const ValueKey('plan-bring-confirm'),
          onPressed: _busy ? null : () => _confirmLocal(preview),
          child: Text(_busy ? '写入本地…' : '确认只更新这一项'),
        ),
      ],
    );
  }

  Future<void> _confirmLocal(MozePlanPartialPreview preview) async {
    setState(() => _busy = true);
    // 源核对：A/B 来源文本若已变化，拒绝盲写旧来源值并要求重新核对。
    final nowSourceHash =
        mozeCompareSourceFingerprint(widget.leftText, widget.rightText);
    if (nowSourceHash != _initialSourceHash) {
      setState(() {
        _busy = false;
        _statusMessage = '来源文本已变化，已拒绝写入旧值，请关闭后基于最新对照重新核对。';
      });
      return;
    }
    final before = _baseWithEditedTarget;
    await widget.onPersist(preview.nextSnapshot);
    if (!mounted) return;
    setState(() {
      _undoStack.add(before);
      _current = preview.nextSnapshot;
      _startCtrl.text = _fmt(_current.draft.startAtMs);
      _followCtrl.text = _fmt(_current.draft.followUpAtMs);
      _busy = false;
      _statusMessage = '已仅将「${preview.fieldKey}」写入本地安排草案（未对外发送任何消息）。';
    });
  }

  Future<void> _undoLocal() async {
    if (_undoStack.isEmpty || _busy) return;
    setState(() => _busy = true);
    final prev = _undoStack.removeLast();
    final beforeDraft = _current.draft;
    await widget.onPersist(prev);
    if (!mounted) return;
    final diff =
        mozeDescribeActionEdit(beforeDraft, prev.draft, widget.tzOffsetMinutes);
    final changedText = diff
        .where((e) => !e.unchanged && e.before != e.after)
        .map((e) => '${e.label} ${e.before} → ${e.after}')
        .join('，');
    final keptText = diff
        .where((e) => e.unchanged || e.before == e.after)
        .map((e) => '${e.label}保持 ${e.after}')
        .join('，');
    setState(() {
      _current = prev;
      _startCtrl.text = _fmt(prev.draft.startAtMs);
      _followCtrl.text = _fmt(prev.draft.followUpAtMs);
      _busy = false;
      _lastUndoReport =
          '已真实撤回：${changedText.isEmpty ? '字段值恢复' : changedText}${keptText.isEmpty ? '' : '；$keptText'}。';
      _statusMessage = '已撤回上一次局部选择并写回本地安排草案。';
    });
  }
}
