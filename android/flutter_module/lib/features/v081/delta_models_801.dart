import 'package:flutter/foundation.dart';

import '../../core/moze_bridge.dart';
import '../../core/moze_diagnostics_log.dart';
import 'carry_ask_801.dart' show carryFingerprint;

// ============================================================================
// ② 阅读岔路：复用真实分支身份、不复制历史、父消息删除给出口
// ============================================================================

@immutable
class BranchOriginCandidate {
  const BranchOriginCandidate({
    required this.threadId,
    this.originThreadId,
    this.originMessageId,
  });

  final String threadId;
  final String? originThreadId;
  final String? originMessageId;
}

/// 若该段落已分叉过支线，直接复用已有支线 threadId（不重复 fork、不复制整段历史）。
String? findExistingBranchThreadId(
  List<BranchOriginCandidate> candidates,
  String originMessageId, {
  String? excludeThreadId,
}) {
  for (final c in candidates) {
    if (c.originMessageId == originMessageId &&
        c.threadId.isNotEmpty &&
        c.threadId != excludeThreadId) {
      return c.threadId;
    }
  }
  return null;
}

enum BranchOriginAvailability {
  ready,
  missingInOrigin, // 父消息已删除或不在当前分支中：给出打开支线/关闭回最近位置的出口
  unsettled, // 原段或工具仍在运行
  unsupported, // 宿主不支持按消息分叉
}

BranchOriginAvailability classifyBranchOrigin({
  required bool originPresentInSource,
  String? nativeErrorCode,
}) {
  switch (nativeErrorCode) {
    case 'message_not_found_in_branch':
    case 'fork_message_missing':
      return BranchOriginAvailability.missingInOrigin;
    case 'message_not_settled':
      return BranchOriginAvailability.unsettled;
    case 'fork_message_unsupported':
      return BranchOriginAvailability.unsupported;
  }
  return originPresentInSource
      ? BranchOriginAvailability.ready
      : BranchOriginAvailability.missingInOrigin;
}

// ============================================================================
// ③ 方案对照：行程/学习方法/写作段落，单位与时区先标，缺失显「未知」，无结构手动对读
// ============================================================================

enum PlanCompareKind { itinerary, study, writing, general, unstructured }

enum PlanCompareMode { fields, writing, unstructured }

@immutable
class PlanCompareField {
  const PlanCompareField({
    required this.key,
    required this.leftValue,
    required this.rightValue,
    required this.missingLeft,
    required this.missingRight,
    required this.isStandardSlot,
  });

  final String key;
  final String leftValue;
  final String rightValue;
  final bool missingLeft;
  final bool missingRight;
  final bool isStandardSlot;

  bool get changed => leftValue.trim() != rightValue.trim();
}

@immutable
class PlanCompareAnalysis {
  const PlanCompareAnalysis({
    required this.kind,
    required this.mode,
    required this.fields,
    required this.unitTimezoneNotes,
    required this.leftParagraphs,
    required this.rightParagraphs,
  });

  final PlanCompareKind kind;
  final PlanCompareMode mode;
  final List<PlanCompareField> fields;
  final List<String> unitTimezoneNotes;
  final List<String> leftParagraphs;
  final List<String> rightParagraphs;

  List<PlanCompareField> get changedFields =>
      fields.where((f) => f.changed).toList(growable: false);
  List<PlanCompareField> get equalFields =>
      fields.where((f) => !f.changed).toList(growable: false);
  bool get anyMissingValue =>
      fields.any((f) => f.missingLeft || f.missingRight);
}

class _SlotSpec {
  const _SlotSpec(this.label, this.aliases);
  final String label;
  final List<String> aliases;
}

const List<_SlotSpec> _itinerarySlots = [
  _SlotSpec('出发', ['出发时间', '出发时刻', '出发', 'departure', 'depart', 'start']),
  _SlotSpec('到达', ['到达时间', '到达时刻', '到达', 'arrival', 'arrive', 'end']),
  _SlotSpec('费用', ['费用', '预算', '价格', '票价', '总费用', 'cost', 'price', 'budget']),
  _SlotSpec('交通', ['交通', '交通方式', '方式', '车次', '航班', 'transport', 'flight']),
  _SlotSpec('住宿', ['住宿', '酒店', 'hotel', 'stay']),
  _SlotSpec('冲突', ['冲突', '风险', '风险点', '注意事项', 'conflict', 'risk']),
];

const List<_SlotSpec> _studySlots = [
  _SlotSpec('目标', ['目标', '学习目标', 'goal', 'target']),
  _SlotSpec('假设', ['假设', '前提', '假设条件', 'assumption', 'premise']),
  _SlotSpec('方法', ['方法', '策略', '安排', '学习方式', 'method', 'plan', 'strategy']),
  _SlotSpec('时长', ['时长', '时间投入', '每日时长', 'duration', 'time']),
  _SlotSpec('检验', ['检验', '验证', '测验', '检验方式', 'check', 'test']),
  _SlotSpec('风险', ['风险', '边界', '注意', 'risk', 'caveat']),
];

String _normKey(String s) =>
    s.trim().toLowerCase().replaceAll(RegExp(r'\s+'), '');

String? _matchSlot(String rawKey, List<_SlotSpec> slots) {
  final k = _normKey(rawKey);
  if (k.isEmpty) return null;
  for (final slot in slots) {
    for (final alias in slot.aliases) {
      final a = _normKey(alias);
      if (k == a) return slot.label;
    }
  }
  // 前缀包含匹配要足够保守，避免把「费用包含」误并为「费用」。
  for (final slot in slots) {
    for (final alias in slot.aliases) {
      final a = _normKey(alias);
      if (a.length >= 2 && k.startsWith(a) && k.length <= a.length + 4) {
        return slot.label;
      }
    }
  }
  return null;
}

/// 公开给局部采纳生成新方案文本用：把一行标签（可带列表/标题前缀）归一到字段对照的标准 key。
String canonicalPlanCompareLineKey(String rawLabel, PlanCompareKind kind) {
  final clean = rawLabel
      .trim()
      .replaceFirst(RegExp(r'^(?:[-*+•]\s+|\d+[.)]\s+|#{1,6}\s+)'), '')
      .replaceAll(RegExp(r'^[\s#*-]+'), '')
      .trim();
  final slots = kind == PlanCompareKind.itinerary
      ? _itinerarySlots
      : kind == PlanCompareKind.study
          ? _studySlots
          : const <_SlotSpec>[];
  return _matchSlot(clean, slots) ?? clean;
}

Map<String, String> _parseKeyValues(String text) {
  final map = <String, String>{};
  final lines = text.split('\n');
  for (var i = 0; i < lines.length; i++) {
    var line = lines[i].trim();
    if (line.isEmpty) continue;
    // Markdown 表格：| 项目 | 内容 | 或 | 项目 | 方案A | 方案B |
    if (line.startsWith('|') && line.endsWith('|') && line.length > 2) {
      final cells = line
          .substring(1, line.length - 1)
          .split('|')
          .map((c) => c.trim())
          .toList();
      if (cells.every((c) => RegExp(r'^:?-{3,}:?$').hasMatch(c))) continue;
      if (cells.length >= 2) {
        final keyCell = cells.first.replaceAll(RegExp(r'^[-*#\s]+'), '');
        if (keyCell == '项目' ||
            keyCell.toLowerCase() == 'item' ||
            keyCell == '字段' ||
            keyCell == '维度') {
          continue;
        }
        if (keyCell.isNotEmpty && cells[1].isNotEmpty) {
          map.putIfAbsent(keyCell, () => cells.sublist(1).join(' / '));
        }
      }
      continue;
    }
    // 去掉列表或标题前缀，但必须保留真正的「键: 值」结构。
    line = line
        .replaceFirst(RegExp(r'^(?:[-*+•]\s+|\d+[.)]\s+|#{1,6}\s+)'), '')
        .trim();
    var colon = line.indexOf('：');
    if (colon <= 0) {
      colon = -1;
      for (var j = 0; j < line.length; j++) {
        if (line.codeUnitAt(j) != 58) continue;
        final prevDigit = j > 0 && RegExp(r'\d').hasMatch(line[j - 1]);
        final nextDigit =
            j + 1 < line.length && RegExp(r'\d').hasMatch(line[j + 1]);
        if (prevDigit && nextDigit) continue; // 跳过 18:30 这类时间冒号
        colon = j;
        break;
      }
    }
    if (colon <= 0) continue;
    final key = line.substring(0, colon).trim();
    if (RegExp(r'^第[一二三四五六七八九十\d]+[段部分]$').hasMatch(key) ||
        RegExp(r'^[Pp]art\s*\d+$').hasMatch(key)) {
      continue; // 段落序数标题归入写作段落，不当作字段键
    }
    final value = line.substring(colon + 1).trim();
    if (key.isEmpty || key.length > 22 || value.isEmpty) continue;
    // 过滤时间值里的冒号误判（例如「15:00 集合」整行没有「键：值」关系）。
    if (RegExp(r'^\d{1,2}$').hasMatch(key)) continue;
    map.putIfAbsent(key, () => value);
  }
  return map;
}

PlanCompareKind _detectKind(
  String left,
  String right,
  Map<String, String> lMap,
  Map<String, String> rMap,
) {
  final allKeys = <String>{...lMap.keys, ...rMap.keys};
  final labels = <String>{};
  for (final k in allKeys) {
    final s = _matchSlot(k, _itinerarySlots);
    if (s != null) labels.add('itinerary:$s');
    final st = _matchSlot(k, _studySlots);
    if (st != null) labels.add('study:$st');
  }
  final itHits = labels.where((e) => e.startsWith('itinerary:')).length;
  final stHits = labels.where((e) => e.startsWith('study:')).length;
  if (itHits >= 2 || (itHits >= 1 && allKeys.length >= 2)) {
    return PlanCompareKind.itinerary;
  }
  if (stHits >= 2 || (stHits >= 1 && allKeys.length >= 2)) {
    return PlanCompareKind.study;
  }
  if (lMap.isNotEmpty || rMap.isNotEmpty) return PlanCompareKind.general;

  final lp = left
      .split(RegExp(r'\n\s*\n'))
      .map((e) => e.trim())
      .where((e) => e.isNotEmpty)
      .length;
  final rp = right
      .split(RegExp(r'\n\s*\n'))
      .map((e) => e.trim())
      .where((e) => e.isNotEmpty)
      .length;
  if (lp >= 2 || rp >= 2 || (left.length >= 120 && right.length >= 120)) {
    return PlanCompareKind.writing;
  }
  return PlanCompareKind.unstructured;
}

/// 扫描两侧时区、温度/距离单位、币种标注差异；只提示不擅自换算。
List<String> detectUnitTimezoneNotes(String left, String right,
    {bool zh = true}) {
  final notes = <String>[];
  Set<String> extractAll(RegExp re, String s) =>
      re.allMatches(s).map((m) => m.group(0)!).toSet();

  final tzRe = RegExp(
    r'UTC\s*[+-]\s*\d{1,2}(?::\d{2})?|GMT\s*[+-]\s*\d{1,2}(?::\d{2})?|\b(?:JST|KST|CST|PST|Pacific Time|EST|EDT|BST|CET|CEST)\b|北京时间|中国标准时间|东京时间|日本时间',
    caseSensitive: false,
  );
  final ltz = extractAll(tzRe, left), rtz = extractAll(tzRe, right);
  if ((ltz.isNotEmpty || rtz.isNotEmpty) && !setEquals(ltz, rtz)) {
    notes.add(zh
        ? '时区标注不一致：方案 A 为 ${ltz.isEmpty ? '未标注时区' : ltz.join('、')}，方案 B 为 ${rtz.isEmpty ? '未标注时区' : rtz.join('、')}，请先统一时区再比较时间。'
        : 'Timezone labels differ: A = ${ltz.join(', ')}, B = ${rtz.join(', ')}. Align timezones before comparing times.');
  }

  // 币种：避免裸符号误判，优先明确代码/文字，¥ 同时需要结合上下文只归为 CNY 倾向，提示双方原样核对。
  String? currencyOf(String s) {
    if (RegExp(r'\b(?:JPY)\b|日元|日圆|円').hasMatch(s)) return 'JPY/日元';
    if (RegExp(r'\b(?:USD)\b|美元|美金|US\$').hasMatch(s)) return 'USD/美元';
    if (RegExp(r'\b(?:CNY|RMB)\b|人民币|￥').hasMatch(s)) return 'CNY/人民币';
    if (s.contains('€') || RegExp(r'\bEUR\b|欧元').hasMatch(s)) return 'EUR/欧元';
    if (s.contains(r'$')) return r'$（币种符号未指明地区）';
    return null;
  }

  final lc = currencyOf(left), rc = currencyOf(right);
  if (lc != null && rc != null && lc != rc) {
    notes.add(zh
        ? '币种单位不一致：方案 A 使用 $lc，方案 B 使用 $rc；此处保留原值展示，未做汇率换算。'
        : 'Currency differs: A uses $lc, B uses $rc. Raw values shown without FX conversion.');
  }

  final tempRe = RegExp(r'°\s*[CF]|℃|℉');
  final lTemp = extractAll(tempRe, left), rTemp = extractAll(tempRe, right);
  bool hasF(Set<String> s) =>
      s.any((e) => e.toUpperCase().contains('F') || e.contains('℉'));
  bool hasC(Set<String> s) =>
      s.any((e) => e.toUpperCase().contains('C') || e.contains('℃'));
  if ((hasC(lTemp) && hasF(rTemp)) || (hasF(lTemp) && hasC(rTemp))) {
    notes.add(zh
        ? '温度单位不一致（°C / °F），请先确认单位再比较数值。'
        : 'Temperature units differ (°C vs °F).');
  }

  final kmA = RegExp(r'\bkm\b|公里|千米', caseSensitive: false).hasMatch(left);
  final miA =
      RegExp(r'\bmi\b|\bmiles?\b|英里', caseSensitive: false).hasMatch(left);
  final kmB = RegExp(r'\bkm\b|公里|千米', caseSensitive: false).hasMatch(right);
  final miB =
      RegExp(r'\bmi\b|\bmiles?\b|英里', caseSensitive: false).hasMatch(right);
  if ((kmA && miB) || (miA && kmB)) {
    notes.add(zh
        ? '距离单位不一致（公里 km / 英里 mi），未自动换算，请核对原值。'
        : 'Distance units differ (km vs miles), shown as-is.');
  }
  return notes;
}

PlanCompareAnalysis analyzePlanCompare(String left, String right,
    {bool zh = true}) {
  final lMap = _parseKeyValues(left), rMap = _parseKeyValues(right);
  final kind = _detectKind(left, right, lMap, rMap);
  final notes = detectUnitTimezoneNotes(left, right, zh: zh);

  if (kind == PlanCompareKind.unstructured) {
    // 禁止猜差异：不生成任何字段差异项，交由用户手动选两段对读。
    return PlanCompareAnalysis(
      kind: kind,
      mode: PlanCompareMode.unstructured,
      fields: const [],
      unitTimezoneNotes: notes,
      leftParagraphs: left.trim().isEmpty ? const [] : [left.trim()],
      rightParagraphs: right.trim().isEmpty ? const [] : [right.trim()],
    );
  }

  if (kind == PlanCompareKind.writing) {
    return PlanCompareAnalysis(
      kind: kind,
      mode: PlanCompareMode.writing,
      fields: const [],
      unitTimezoneNotes: notes,
      leftParagraphs: left
          .split(RegExp(r'\n\s*\n'))
          .map((e) => e.trim())
          .where((e) => e.isNotEmpty)
          .toList(),
      rightParagraphs: right
          .split(RegExp(r'\n\s*\n'))
          .map((e) => e.trim())
          .where((e) => e.isNotEmpty)
          .toList(),
    );
  }

  final slots = kind == PlanCompareKind.itinerary
      ? _itinerarySlots
      : kind == PlanCompareKind.study
          ? _studySlots
          : const <_SlotSpec>[];

  // 规范化映射：label -> value
  String? pick(Map<String, String> m, _SlotSpec slot) {
    for (final e in m.entries) {
      if (_matchSlot(e.key, [slot]) != null) return e.value;
    }
    return null;
  }

  final fields = <PlanCompareField>[];
  final consumedLabels = <String>{};

  for (final slot in slots) {
    final lv = pick(lMap, slot), rv = pick(rMap, slot);
    consumedLabels.add(slot.label);
    // 两侧都缺失的标准槽位不强行堆「未知」噪音；只要任一侧提及该类维度或属于核心槽位则展示。
    final core = kind == PlanCompareKind.itinerary &&
            (slot.label == '出发' || slot.label == '到达' || slot.label == '费用') ||
        kind == PlanCompareKind.study &&
            (slot.label == '假设' || slot.label == '方法');
    if (lv == null && rv == null && !core) continue;
    fields.add(PlanCompareField(
      key: slot.label,
      leftValue: lv ?? (zh ? '未知' : 'Unknown'),
      rightValue: rv ?? (zh ? '未知' : 'Unknown'),
      missingLeft: lv == null,
      missingRight: rv == null,
      isStandardSlot: true,
    ));
  }

  // 其余自定义键值也如实保留（左侧或右侧独有的一方标「未知」，绝不编值）。
  final orderedKeys = <String>[...lMap.keys, ...rMap.keys];
  final seenRaw = <String>{};
  for (final rawKey in orderedKeys) {
    final nk = _normKey(rawKey);
    if (nk.isEmpty || !seenRaw.add(nk)) continue;
    final slotMatch = _matchSlot(rawKey, slots);
    if (slotMatch != null && consumedLabels.contains(slotMatch)) continue;
    String? findVal(Map<String, String> m) {
      for (final e in m.entries) {
        if (_normKey(e.key) == nk) return e.value;
      }
      return null;
    }

    final lv = findVal(lMap), rv = findVal(rMap);
    if (lv == null && rv == null) continue;
    fields.add(PlanCompareField(
      key: rawKey,
      leftValue: lv ?? (zh ? '未知' : 'Unknown'),
      rightValue: rv ?? (zh ? '未知' : 'Unknown'),
      missingLeft: lv == null,
      missingRight: rv == null,
      isStandardSlot: false,
    ));
  }

  return PlanCompareAnalysis(
    kind: kind,
    mode: PlanCompareMode.fields,
    fields: fields,
    unitTimezoneNotes: notes,
    leftParagraphs: left.trim().isEmpty ? const [] : [left.trim()],
    rightParagraphs: right.trim().isEmpty ? const [] : [right.trim()],
  );
}

// ============================================================================
// ④ 离开后有何变化：按每工作区/会话单调事件游标去重，不只按时间戳；切前台不等于读完
// ============================================================================

enum AwayChangeKind { completed, failed, needsDecision }

@immutable
class AwayChangeEntry {
  const AwayChangeEntry({
    required this.messageId,
    required this.threadId,
    required this.cursor,
    required this.kind,
    required this.label,
    required this.offsetInList,
  });

  final String messageId;
  final String threadId;
  final int cursor;
  final AwayChangeKind kind;
  final String label;
  final int offsetInList;
}

@immutable
class AwayChangeSummary {
  const AwayChangeSummary({
    required this.threadId,
    required this.entries,
    required this.cursorBaseline,
    required this.maxLiveCursor,
  });

  final String threadId;
  final List<AwayChangeEntry> entries;
  final int cursorBaseline;
  final int maxLiveCursor;

  int get completedCount =>
      entries.where((e) => e.kind == AwayChangeKind.completed).length;
  int get failedCount =>
      entries.where((e) => e.kind == AwayChangeKind.failed).length;
  int get decisionCount =>
      entries.where((e) => e.kind == AwayChangeKind.needsDecision).length;
  bool get isEmpty => entries.isEmpty;
}

class AwayChangesLedger {
  AwayChangesLedger({
    Future<Map<String, Object?>?> Function(String key)? readState,
    Future<void> Function(String key, Map<String, Object?> value)? writeState,
  })  : _read = readState ?? _defaultRead,
        _write = writeState ?? _defaultWrite;

  static Future<Map<String, Object?>?> _defaultRead(String key) async {
    try {
      return await mozeFrontendChannel
          .invokeMapMethod<String, Object?>('getWidgetState', {'key': key});
    } catch (_) {
      return null;
    }
  }

  static Future<void> _defaultWrite(
      String key, Map<String, Object?> value) async {
    try {
      await mozeFrontendChannel.invokeMethod<void>('saveWidgetState', {
        'key': key,
        'state': value,
      });
    } catch (e, st) {
          mozeLog.warn('delta_models_801', 'caught exception in delta_models_801._defaultWrite', e, st);
        }
  }

  static const String storageKey = 'moze_away_cursor_v1';
  static final AwayChangesLedger shared = AwayChangesLedger();

  final Future<Map<String, Object?>?> Function(String key)? _read;
  final Future<void> Function(String key, Map<String, Object?> value)? _write;

  /// 每个 threadId 的已读游标（来自持久化或「读到这里」明确操作）。
  final Map<String, int> _readCursor = <String, int>{};
  // 每个 thread 当前存活消息 id -> 该消息首次被观察到的单调事件游标。
  final Map<String, Map<String, int>> _aliveCursors =
      <String, Map<String, int>>{};
  final Map<String, Map<String, int>> _aliveAts = <String, Map<String, int>>{};
  final Map<String, int> _readAnchorAts = <String, int>{};
  int _localClock = 0;
  bool _restored = false;
  Future<void>? _restoring;

  /// Test-only：清空内存游标与存活映射，不写盘。
  void resetMemoryForTest() {
    _readCursor.clear();
    _aliveCursors.clear();
    _aliveAts.clear();
    _readAnchorAts.clear();
    _localClock = 0;
    _restored = false;
    _restoring = null;
  }

  static Map<String, int> _intMap(Object? raw) {
    final out = <String, int>{};
    if (raw is Map) {
      raw.forEach((k, v) {
        if (v is num) out['$k'] = v.toInt();
      });
    }
    return out;
  }

  Future<void> restore() {
    if (_restored) return Future<void>.value();
    if (_restoring != null) return _restoring!;
    _restoring = () async {
      final reader = _read;
      if (reader != null) {
        try {
          final raw = await reader(storageKey);
          if (raw?['schemaVersion'] == 2) {
            _readCursor.addAll(_intMap(raw?['readCursors']));
            _readAnchorAts.addAll(_intMap(raw?['readAnchorAts']));
            final alive = raw?['aliveCursors'];
            if (alive is Map) {
              alive.forEach((k, v) {
                _aliveCursors['$k'] = _intMap(v);
              });
            }
            final ats = raw?['aliveAts'];
            if (ats is Map) {
              ats.forEach((k, v) {
                _aliveAts['$k'] = _intMap(v);
              });
            }
            final clock = raw?['clock'];
            if (clock is num) _localClock = clock.toInt();
          }
        } catch (e, st) {
          mozeLog.warn('delta_models_801', 'caught exception in delta_models_801.toInt', e, st);
        }
      }
      _restored = true;
    }();
    return _restoring!;
  }

  Future<void> _persist() async {
    final writer = _write;
    if (writer == null) return;
    try {
      await writer(storageKey, {
        'schemaVersion': 2,
        'clock': _localClock,
        'readCursors': Map<String, int>.from(_readCursor),
        'readAnchorAts': Map<String, int>.from(_readAnchorAts),
        'aliveCursors': {
          for (final e in _aliveCursors.entries)
            e.key: Map<String, int>.from(e.value),
        },
        'aliveAts': {
          for (final e in _aliveAts.entries)
            e.key: Map<String, int>.from(e.value),
        },
      });
    } catch (e, st) {
          mozeLog.warn('delta_models_801', 'caught exception in delta_models_801.from', e, st);
        }
  }

  /// 观察当前窗口可见的 bot 消息。分页窗口外的旧映射保留在缓存里，不按窗口裁剪；
  /// 已删除/撤权的行只由 [summaryFor] 按当前存活集合过滤，或由 [removeMessage]/[purgeThread] 显式清除。
  void observeAliveBotMessages(
    String threadId,
    List<Map<String, Object?>> aliveBotMessages, {
    int? Function(Map<String, Object?> row)? cursorOf,
    Set<String>? freshIds,
  }) {
    if (aliveBotMessages.isEmpty) return;
    final map = _aliveCursors.putIfAbsent(threadId, () => <String, int>{});
    final atMap = _aliveAts.putIfAbsent(threadId, () => <String, int>{});
    final firstSight = !_readCursor.containsKey(threadId);
    var maxSeen = _readCursor[threadId] ?? 0;
    var maxAt = _readAnchorAts[threadId] ?? 0;
    var validCount = 0;

    for (var i = 0; i < aliveBotMessages.length; i++) {
      final m = aliveBotMessages[i];
      final id = '${m['id'] ?? ''}';
      if (id.isEmpty) continue;
      validCount++;
      final rawAt = m['at'];
      if (rawAt is num && rawAt.toInt() > maxAt) maxAt = rawAt.toInt();
      if (rawAt is num) atMap[id] = rawAt.toInt();

      var c = map[id] ?? 0;
      final external = cursorOf?.call(m) ?? 0;
      if (c <= 0 && external > 0 && !(map.values.contains(external))) {
        c = external;
      } else if (c <= 0) {
        final baseline = _readCursor[threadId] ?? 0;
        final anchorAt = _readAnchorAts[threadId];
        final alreadyReadOldRow = !firstSight &&
            freshIds?.contains(id) != true &&
            rawAt is num &&
            anchorAt != null &&
            rawAt.toInt() < anchorAt;
        if (alreadyReadOldRow) {
          c = baseline;
        } else {
          if (_localClock < baseline) _localClock = baseline;
          _localClock++;
          while (map.values.contains(_localClock)) {
            _localClock++;
          }
          c = _localClock;
        }
      }
      if (c > _localClock) _localClock = c;
      map[id] = c;
      if (c > maxSeen) maxSeen = c;
    }

    if (validCount == 0) return;

    // 首次见到且磁盘也没有已读游标时：以当前末尾为基线，不把全部历史误报为「离开后新发生」。
    if (firstSight) {
      _readCursor[threadId] = maxSeen;
      _readAnchorAts[threadId] = maxAt;
    } else {
      var readMaxAt = _readAnchorAts[threadId] ?? 0;
      final baseline = _readCursor[threadId] ?? 0;
      for (final entry in map.entries) {
        if (entry.value <= baseline) {
          final at = atMap[entry.key] ?? 0;
          if (at > readMaxAt) readMaxAt = at;
        }
      }
      _readAnchorAts[threadId] = readMaxAt;
    }

    // 兜底上限只淘汰「已读且已被水位线覆盖」的映射，不影响已读语义。
    if (map.length > 10000) {
      final baseline = _readCursor[threadId] ?? 0;
      final evictable = map.entries
          .where((e) => e.value <= baseline)
          .map((e) => e.key)
          .take(map.length - 10000)
          .toList();
      for (final id in evictable) {
        map.remove(id);
        atMap.remove(id);
      }
    }
  }

  /// 仅由用户明确点击「读到这里」或「全部读完」调用；App 切前台绝不可调用。
  Future<void> markReadUpTo(String threadId, int cursor) async {
    final prev = _readCursor[threadId] ?? 0;
    final next = cursor > prev ? cursor : prev;
    _readCursor[threadId] = next;
    final map = _aliveCursors[threadId];
    final atMap = _aliveAts[threadId];
    var anchor = _readAnchorAts[threadId] ?? 0;
    if (map != null && atMap != null) {
      for (final e in map.entries) {
        if (e.value <= next) {
          final at = atMap[e.key] ?? 0;
          if (at > anchor) anchor = at;
        }
      }
    }
    _readAnchorAts[threadId] = anchor;
    await _persist();
  }

  AwayChangeSummary summaryFor(
    String threadId,
    List<Map<String, Object?>> currentAliveBotMessages, {
    required bool Function(Map<String, Object?> row) isFailed,
    required bool Function(Map<String, Object?> row) needsDecision,
    required String Function(Map<String, Object?> row) labelOf,
    int? Function(Map<String, Object?> row)? cursorOf,
  }) {
    final baseline = _readCursor[threadId] ?? 0;
    final known = _aliveCursors[threadId] ?? const <String, int>{};
    // 只认当前仍然存活的行，已删除/撤权一律不出现。
    final liveById = <String, Map<String, Object?>>{};
    final liveIndex = <String, int>{};
    for (var i = 0; i < currentAliveBotMessages.length; i++) {
      final m = currentAliveBotMessages[i];
      final id = '${m['id'] ?? ''}';
      if (id.isNotEmpty) {
        liveById.putIfAbsent(id, () => m);
        liveIndex.putIfAbsent(id, () => i);
      }
    }

    final entries = <AwayChangeEntry>[];
    final emittedIds = <String>{};
    var maxLive = baseline;

    for (final m in currentAliveBotMessages) {
      final id = '${m['id'] ?? ''}';
      if (id.isEmpty || emittedIds.contains(id)) continue;
      if (!liveById.containsKey(id)) continue;
      var c = known[id] ?? cursorOf?.call(m) ?? 0;
      if (c <= 0) {
        // 未被 observe 记录过的行只有在严格大于 baseline 时才计入。
        if (c <= baseline) continue;
      }
      if (c > maxLive) maxLive = c;
      if (c <= baseline) continue;
      emittedIds.add(id);
      final kind = needsDecision(m)
          ? AwayChangeKind.needsDecision
          : isFailed(m)
              ? AwayChangeKind.failed
              : AwayChangeKind.completed;
      entries.add(AwayChangeEntry(
        messageId: id,
        threadId: threadId,
        cursor: c,
        kind: kind,
        label: labelOf(m),
        offsetInList: liveIndex[id] ?? 0,
      ));
    }

    entries.sort((a, b) => a.cursor.compareTo(b.cursor));
    return AwayChangeSummary(
      threadId: threadId,
      entries: List<AwayChangeEntry>.unmodifiable(entries),
      cursorBaseline: baseline,
      maxLiveCursor: maxLive,
    );
  }

  void removeMessage(String threadId, String messageId) {
    _aliveCursors[threadId]?.remove(messageId);
    _aliveAts[threadId]?.remove(messageId);
  }

  void purgeThread(String threadId) {
    _aliveCursors.remove(threadId);
    _aliveAts.remove(threadId);
    _readAnchorAts.remove(threadId);
    _readCursor.remove(threadId);
    _persist();
  }
}

// ============================================================================
// ⑤ 我有 15 分钟：5/15/30/自定义分钟，排除忙碌/无权限/离线，未知耗时本人补，暂停≠完成
// ============================================================================

@immutable
class TimeFitCandidate {
  const TimeFitCandidate({
    required this.id,
    required this.title,
    required this.sourceKind, // todo | today | source
    required this.rawKind,
    this.detail = '',
    this.dueAtMs,
    this.estimateMinutes,
    this.materials,
    this.needsOnline = false,
    this.available = true,
    this.unavailableReason,
    this.threadId,
    this.sourceRef,
  });

  final String id;
  final String title;
  final String sourceKind;
  final String rawKind;
  final String detail;
  final int? dueAtMs;
  final int? estimateMinutes;
  final String? materials;
  final bool needsOnline;
  final bool available;
  final String? unavailableReason;
  final String? threadId;
  final String? sourceRef;

  TimeFitCandidate copyWith({int? estimateMinutes}) => TimeFitCandidate(
        id: id,
        title: title,
        sourceKind: sourceKind,
        rawKind: rawKind,
        detail: detail,
        dueAtMs: dueAtMs,
        estimateMinutes: estimateMinutes ?? this.estimateMinutes,
        materials: materials,
        needsOnline: needsOnline,
        available: available,
        unavailableReason: unavailableReason,
        threadId: threadId,
        sourceRef: sourceRef,
      );
}

@immutable
class TimeFitBusyWindow {
  const TimeFitBusyWindow({
    required this.startMs,
    required this.endMs,
    required this.title,
  });

  final int startMs;
  final int endMs;
  final String title;
}

@immutable
class TimeFitOption {
  const TimeFitOption({
    required this.candidate,
    required this.effectiveMinutes,
    required this.filledByUser,
    required this.dueText,
    required this.materialsText,
    required this.windowNote,
  });

  final TimeFitCandidate candidate;
  final int effectiveMinutes;
  final bool filledByUser;
  final String dueText;
  final String materialsText;
  final String windowNote;
}

@immutable
class TimeFitExcluded {
  const TimeFitExcluded({
    required this.candidate,
    required this.reason,
  });

  final TimeFitCandidate candidate;
  final String reason;
}

@immutable
class TimeFitResult {
  const TimeFitResult({
    required this.budgetMinutes,
    required this.nowMs,
    required this.fits,
    required this.unknownDuration,
    required this.deferred,
    required this.unavailable,
    required this.emptyReason,
    required this.nextBusyStartMs,
  });

  final int budgetMinutes;
  final int nowMs;
  final List<TimeFitOption> fits;
  final List<TimeFitCandidate> unknownDuration;
  final List<TimeFitExcluded> deferred;
  final List<TimeFitExcluded> unavailable;
  final String? emptyReason;
  final int? nextBusyStartMs;
}

String _hhmm(int ms) {
  final d = DateTime.fromMillisecondsSinceEpoch(ms);
  final hh = d.hour.toString().padLeft(2, '0');
  final mm = d.minute.toString().padLeft(2, '0');
  return '$hh:$mm';
}

TimeFitResult computeTimeFit({
  required int budgetMinutes,
  required int nowMs,
  required List<TimeFitCandidate> candidates,
  required List<TimeFitBusyWindow> busyWindows,
  Map<String, int> manualEstimates = const {},
  bool deviceOnline = true,
  bool zh = true,
}) {
  final cleanBusy = <TimeFitBusyWindow>[
    for (final b in busyWindows)
      if (b.endMs > nowMs && b.endMs > b.startMs) b,
  ]..sort((a, b) => a.startMs.compareTo(b.startMs));

  final activeNow =
      cleanBusy.where((b) => b.startMs <= nowMs && b.endMs > nowMs).toList();

  int? nextBusyStart;
  for (final b in cleanBusy) {
    if (b.startMs > nowMs) {
      nextBusyStart = b.startMs;
      break;
    }
  }
  final effectiveBudget = budgetMinutes <= 0 ? 0 : budgetMinutes.clamp(1, 240);
  final windowEndMs = effectiveBudget <= 0
      ? nowMs
      : (nowMs + effectiveBudget * 60000 < (nextBusyStart ?? 1 << 62)
          ? nowMs + effectiveBudget * 60000
          : nextBusyStart!);
  final usableMinutes =
      effectiveBudget <= 0 ? 0 : ((windowEndMs - nowMs) ~/ 60000);

  final fits = <TimeFitOption>[];
  final unknown = <TimeFitCandidate>[];
  final deferred = <TimeFitExcluded>[];
  final unavailable = <TimeFitExcluded>[];

  for (final c in candidates) {
    if (!c.available) {
      unavailable.add(TimeFitExcluded(
        candidate: c,
        reason: c.unavailableReason ??
            (zh ? '缺少执行权限或材料未就绪' : 'Permission or material missing'),
      ));
      continue;
    }
    if (c.needsOnline && !deviceOnline) {
      unavailable.add(TimeFitExcluded(
        candidate: c,
        reason: zh ? '设备离线，该项需要在线来源' : 'Offline: requires online source',
      ));
      continue;
    }
    final filledByUser =
        manualEstimates.containsKey(c.id) && (manualEstimates[c.id] ?? 0) > 0;
    final est = manualEstimates[c.id] ?? c.estimateMinutes;
    if (est == null || est <= 0) {
      unknown.add(c);
      continue;
    }
    if (est > budgetMinutes) {
      deferred.add(TimeFitExcluded(
        candidate: c,
        reason: zh
            ? '预计 $est 分钟，超出 $budgetMinutes 分钟时间片'
            : 'Estimated $est min exceeds $budgetMinutes min slice',
      ));
      continue;
    }
    if (activeNow.isNotEmpty) {
      deferred.add(TimeFitExcluded(
        candidate: c,
        reason: zh
            ? '当前正处于固定安排「${activeNow.first.title}」（至 ${_hhmm(activeNow.first.endMs)}），不自动挪日程'
            : 'Inside fixed event "${activeNow.first.title}" until ${_hhmm(activeNow.first.endMs)}',
      ));
      continue;
    }
    if (est > usableMinutes) {
      deferred.add(TimeFitExcluded(
        candidate: c,
        reason: zh
            ? '预计 $est 分钟，下一段固定安排将于 ${_hhmm(nextBusyStart ?? windowEndMs)} 开始，只剩 $usableMinutes 分钟（不自动挪日程）'
            : '$usableMinutes min before next fixed commitment at ${_hhmm(nextBusyStart ?? windowEndMs)}',
      ));
      continue;
    }

    final dueText = c.dueAtMs == null
        ? (zh ? '截止时间：未知/未设' : 'Due: unknown')
        : (zh ? '截止：${_hhmm(c.dueAtMs!)}' : 'Due ${_hhmm(c.dueAtMs!)}');
    final matText = c.materials != null && c.materials!.trim().isNotEmpty
        ? (zh
            ? '材料：${c.materials!.trim()}'
            : 'Materials: ${c.materials!.trim()}')
        : (c.detail.trim().isNotEmpty
            ? (zh ? '材料/说明：${c.detail.trim()}' : 'Notes: ${c.detail.trim()}')
            : (zh ? '材料：本机已有内容（无额外材料说明）' : 'Uses local context'));

    fits.add(TimeFitOption(
      candidate: c,
      effectiveMinutes: est,
      filledByUser: filledByUser,
      dueText: dueText,
      materialsText: matText,
      windowNote: zh
          ? '预计 $est 分钟，可在当前 $budgetMinutes 分钟片内完成，不撞固定安排'
          : '$est min fits within $budgetMinutes min without colliding fixed events',
    ));
  }

  fits.sort((a, b) {
    // 有截止时间的优先按时长贴合，其次时长升序。
    final da = a.candidate.dueAtMs ?? 1 << 62;
    final db = b.candidate.dueAtMs ?? 1 << 62;
    if (da != db) return da.compareTo(db);
    return a.effectiveMinutes.compareTo(b.effectiveMinutes);
  });

  String? emptyReason;
  if (fits.isEmpty) {
    final parts = <String>[];
    if (effectiveBudget <= 0)
      parts.add(zh ? '可用分钟数需大于 0' : 'Budget must be > 0');
    if (activeNow.isNotEmpty) {
      parts.add(zh
          ? '当前正在固定安排「${activeNow.first.title}」中（到 ${_hhmm(activeNow.first.endMs)}）'
          : 'Currently in fixed commitment until ${_hhmm(activeNow.first.endMs)}');
    }
    if (unknown.isNotEmpty) {
      parts.add(zh
          ? '有 ${unknown.length} 件事尚未填写预计耗时（可先补充分钟数再匹配）'
          : '${unknown.length} item(s) lack duration estimates');
    }
    if (deferred.isNotEmpty && activeNow.isEmpty && effectiveBudget > 0) {
      parts.add(zh
          ? '有 ${deferred.length} 件事预计耗时超出 $budgetMinutes 分钟片或临近固定安排'
          : '${deferred.length} item(s) do not fit this slice');
    }
    if (unavailable.isNotEmpty) {
      parts.add(zh
          ? '有 ${unavailable.length} 件事因离线或缺权限暂不可做'
          : '${unavailable.length} item(s) unavailable offline or without permission');
    }
    if (parts.isEmpty) {
      parts.add(
          zh ? '当前时间片内没有已知的合适待办事项' : 'No suitable items in this time slice');
    }
    emptyReason =
        '${parts.join(zh ? '；' : '; ')}。${zh ? '不会为你自动挪动任何日程。' : 'No schedule was moved automatically.'}';
  }

  return TimeFitResult(
    budgetMinutes: budgetMinutes,
    nowMs: nowMs,
    fits: List<TimeFitOption>.unmodifiable(fits),
    unknownDuration: List<TimeFitCandidate>.unmodifiable(unknown),
    deferred: List<TimeFitExcluded>.unmodifiable(deferred),
    unavailable: List<TimeFitExcluded>.unmodifiable(unavailable),
    emptyReason: emptyReason,
    nextBusyStartMs: nextBusyStart,
  );
}

@immutable
class TimeFitPauseRecord {
  const TimeFitPauseRecord({
    required this.itemId,
    required this.title,
    required this.note,
    required this.pausedAtMs,
    this.currentStep = '',
    this.sourceAnchor,
    this.remainingMinutes,
  });

  final String itemId;
  final String title;
  final String note;
  final int pausedAtMs;
  final String currentStep;
  final String? sourceAnchor;
  final int? remainingMinutes;

  Map<String, Object?> toJson() => {
        'itemId': itemId,
        'title': title,
        'note': note,
        'pausedAtMs': pausedAtMs,
        if (currentStep.isNotEmpty) 'currentStep': currentStep,
        if (sourceAnchor != null) 'sourceAnchor': sourceAnchor,
        if (remainingMinutes != null) 'remainingMinutes': remainingMinutes,
      };

  static TimeFitPauseRecord? fromJson(Object? raw) {
    if (raw is! Map) return null;
    final id = raw['itemId'];
    if (id is! String || id.isEmpty) return null;
    return TimeFitPauseRecord(
      itemId: id,
      title: raw['title'] is String ? raw['title'] as String : '',
      note: raw['note'] is String ? raw['note'] as String : '',
      pausedAtMs: (raw['pausedAtMs'] as num?)?.toInt() ?? 0,
      currentStep:
          raw['currentStep'] is String ? raw['currentStep'] as String : '',
      sourceAnchor:
          raw['sourceAnchor'] is String ? raw['sourceAnchor'] as String : null,
      remainingMinutes: (raw['remainingMinutes'] as num?)?.toInt(),
    );
  }
}

/// 时间片进度账本：「暂停保存进度」只写暂停记录，绝不调用完成接口；
/// 只有用户明确点「完成」才走真实的 completeTodo 并清除暂停记录。
class TimeFitProgressLedger extends ChangeNotifier {
  final Map<String, TimeFitPauseRecord> _paused = {};

  List<TimeFitPauseRecord> get pausedRecords {
    final list = _paused.values.toList()
      ..sort((a, b) => b.pausedAtMs.compareTo(a.pausedAtMs));
    return List.unmodifiable(list);
  }

  TimeFitPauseRecord? pausedFor(String itemId) => _paused[itemId];

  void pauseItem({
    required String itemId,
    required String title,
    required String note,
    required int nowMs,
    String currentStep = '',
    String? sourceAnchor,
    int? remainingMinutes,
  }) {
    _paused[itemId] = TimeFitPauseRecord(
      itemId: itemId,
      title: title,
      note: note,
      pausedAtMs: nowMs,
      currentStep: currentStep,
      sourceAnchor: sourceAnchor,
      remainingMinutes: remainingMinutes,
    );
    notifyListeners();
  }

  void clearPaused(String itemId) {
    if (_paused.remove(itemId) != null) notifyListeners();
  }

  void restoreAll(Iterable<TimeFitPauseRecord> records) {
    for (final r in records) {
      _paused[r.itemId] = r;
    }
    notifyListeners();
  }

  Map<String, Object?> toJson() => {
        'paused': _paused.values.map((r) => r.toJson()).toList(),
      };

  void loadFromJson(Object? raw) {
    if (raw is! Map || raw['paused'] is! List) return;
    _paused.clear();
    for (final e in raw['paused'] as List) {
      final r = TimeFitPauseRecord.fromJson(e);
      if (r != null) _paused[r.itemId] = r;
    }
  }
}

// ============================================================================
// ⑥ 变更预演：取消个别变更重算冲突、过期失效、部分失败≠全成功、外发单独确认
// ============================================================================

@immutable
class PreviewChangeItem {
  const PreviewChangeItem({
    required this.id,
    required this.objectLabel,
    required this.reason,
    required this.beforeText,
    required this.afterText,
    required this.alternativeText,
    required this.selected,
    required this.reversible,
    this.irreversible = false,
    this.external = false,
    this.category = 'schedule',
  });

  final String id;
  final String objectLabel;
  final String reason;
  final String beforeText;
  final String afterText;
  final String alternativeText;
  final bool selected;
  final bool reversible;
  final bool irreversible;
  final bool external;
  final String
      category; // departure | reminder | material | schedule | file | external

  PreviewChangeItem copyWith({bool? selected}) => PreviewChangeItem(
        id: id,
        objectLabel: objectLabel,
        reason: reason,
        beforeText: beforeText,
        afterText: afterText,
        alternativeText: alternativeText,
        selected: selected ?? this.selected,
        reversible: reversible,
        irreversible: irreversible,
        external: external,
        category: category,
      );

  bool get needsSeparateConfirm => external || irreversible;

  String undoScopeZh() {
    if (external) return '外发动作无法承诺撤回；只能另外发送更正说明。';
    if (!reversible) return '此项不可自动撤销，请在执行前单独确认后果。';
    switch (category) {
      case 'file':
        return '仅撤销本次已核实且未被后续修改的本地文件项，不触碰未列出的文件。';
      default:
        return '仅撤销本次预演中已选中并成功落盘的本地变更项，其余保持不变。';
    }
  }
}

class ChangePreviewSession {
  ChangePreviewSession({
    required List<PreviewChangeItem> items,
    required this.inputVersion,
    required this.createdAtMs,
    this.ttlMs = 10 * 60 * 1000,
  }) : items = <PreviewChangeItem>[...items];

  List<PreviewChangeItem> items;
  final String inputVersion;
  final int createdAtMs;
  final int ttlMs;

  final Set<String> separatelyConfirmedIds = <String>{};
  List<String> conflicts = const [];
  bool Function(String id)? _specialGate;

  List<PreviewChangeItem> get selectedItems =>
      items.where((e) => e.selected).toList(growable: false);

  bool isExpired(int nowMs) => nowMs - createdAtMs > ttlMs;

  bool isStale({required String currentInputVersion, required int nowMs}) {
    // 改稿、改范围或权限变化都会改变 inputVersion，旧确认随之失效。
    return inputVersion != currentInputVersion || isExpired(nowMs);
  }

  /// 输入版本指纹：任何对象集合、目标范围、权限上下文、版本号变化都会改变它。
  static String fingerprintVersion({
    required String operation,
    required String targetScope,
    required String permissionContext,
    required Iterable<String> itemFingerprints,
  }) {
    final joined = [
      operation,
      targetScope,
      permissionContext,
      ...itemFingerprints
    ].join('|');
    return carryFingerprint(joined);
  }

  void toggleSelected(String id, bool selected) {
    items = [
      for (final e in items)
        if (e.id == id) e.copyWith(selected: selected) else e,
    ];
    if (!selected) {
      separatelyConfirmedIds.remove(id);
      _specialGate?.call(id);
    }
  }

  void confirmSpecial(String id, bool confirmed) {
    final item = items.where((e) => e.id == id).firstOrNull;
    if (item == null || !item.needsSeparateConfirm) return;
    if (confirmed) {
      separatelyConfirmedIds.add(id);
    } else {
      separatelyConfirmedIds.remove(id);
    }
  }

  void setSpecialGate(bool Function(String id) gate) => _specialGate = gate;

  /// 每次勾选变化后由调用方重算真实冲突；这里统一执行并返回当前冲突列表。
  List<String> recomputeConflicts(
      List<String> Function(List<PreviewChangeItem> selected) evaluator) {
    conflicts = List<String>.unmodifiable(evaluator(selectedItems));
    return conflicts;
  }

  String? confirmBlockReason(
      {required int nowMs,
      required String currentInputVersion,
      bool zh = true}) {
    if (isStale(currentInputVersion: currentInputVersion, nowMs: nowMs)) {
      return zh
          ? '草案已过期或来源/范围/权限已变化，请重新预检生成最新草案后再确认。'
          : 'Draft expired or inputs/scope/permissions changed; re-run preview.';
    }
    if (conflicts.isNotEmpty) {
      return conflicts.first;
    }
    if (selectedItems.isEmpty) {
      return zh ? '未选择任何变更项。' : 'No change selected.';
    }
    final unconfirmed = selectedItems
        .where((e) =>
            e.needsSeparateConfirm && !separatelyConfirmedIds.contains(e.id))
        .toList();
    if (unconfirmed.isNotEmpty) {
      return zh
          ? '有 ${unconfirmed.length} 项外发或不可逆变更需要单独确认后才能执行。'
          : '${unconfirmed.length} irreversible/external change(s) need separate confirmation.';
    }
    return null;
  }

  bool canConfirm({required int nowMs, required String currentInputVersion}) =>
      confirmBlockReason(
          nowMs: nowMs, currentInputVersion: currentInputVersion) ==
      null;
}

/// 批次结果摘要：部分失败绝不当整批成功汇报。
String describeBatchOutcome({
  required int attempted,
  required int completed,
  required int failed,
  required int unverified,
  required int cancelled,
  required int undone,
  bool zh = true,
}) {
  final otherIncomplete = failed + unverified + cancelled;
  final allDone =
      attempted > 0 && otherIncomplete == 0 && completed == attempted;
  if (allDone) {
    return zh
        ? '整批 $attempted 项已完成并逐项回读核实。'
        : 'All $attempted items completed and verified individually.';
  }
  return zh
      ? '未全部完成（部分完成）：已核实成功 $completed · 确定失败 $failed · 待核实 $unverified · 已取消 $cancelled · 已撤销 $undone（共尝试 $attempted 项）'
      : 'Not fully completed: verified $completed · failed $failed · unverified $unverified · cancelled $cancelled · undone $undone (attempted $attempted)';
}

/// 只重试「已核实未改动」的确定失败项；丢回执（unverified）绝不重试，必须先查证。
List<String> retryableFailureIds(
  Iterable<({String id, bool isVerifiedFailure})> statuses,
) =>
    [
      for (final s in statuses)
        if (s.isVerifiedFailure) s.id,
    ];
