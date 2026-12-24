import 'package:flutter/foundation.dart';

import '../../core/moze_bridge.dart';
import '../v070/privacy_exclusions_080.dart';
import '../../core/moze_diagnostics_log.dart';

/// ① 带着问：把选中的段落、表格行、图表点、文件片段或已采纳答案作为草稿引用带走。
/// 原消息不动、不发送；只在这里记录引用与校验规则，实际发送由聊天页在用户主动确认后触发。
enum CarryRefKind { text, tableRow, chartPoint, file, answer }

extension CarryRefKindLabel on CarryRefKind {
  String labelZh() => switch (this) {
        CarryRefKind.text => '段落',
        CarryRefKind.tableRow => '表格行',
        CarryRefKind.chartPoint => '图表点',
        CarryRefKind.file => '文件片段',
        CarryRefKind.answer => '支线答案',
      };

  String labelEn() => switch (this) {
        CarryRefKind.text => 'Passage',
        CarryRefKind.tableRow => 'Table row',
        CarryRefKind.chartPoint => 'Chart point',
        CarryRefKind.file => 'File excerpt',
        CarryRefKind.answer => 'Branch answer',
      };
}

/// 稳定、跨平台一致的 FNV-1a 32 位指纹（用于判断原段是否被改动/替换，不做安全用途）。
String carryFingerprint(String text) {
  var hash = 0x811c9dc5;
  for (final codeUnit in text.codeUnits) {
    hash ^= codeUnit;
    hash = (hash * 0x01000193) & 0xffffffff;
  }
  return hash.toRadixString(16).padLeft(8, '0');
}

@immutable
class CarryRefItem {
  const CarryRefItem({
    required this.refId,
    required this.workspace,
    required this.sourceThreadId,
    required this.sourceId,
    required this.sourceVersion,
    required this.excerpt,
    required this.fullContext,
    required this.rangeStart,
    required this.rangeEnd,
    required this.kind,
    required this.sourceLabel,
    this.privateThread = false,
  });

  final String refId;
  final String workspace;
  final String sourceThreadId;
  final String sourceId;
  final String sourceVersion;
  final String excerpt;
  final String fullContext;
  final int rangeStart;
  final int rangeEnd;
  final CarryRefKind kind;
  final String sourceLabel;
  final bool privateThread;

  factory CarryRefItem.create({
    required String workspace,
    required String sourceThreadId,
    required String sourceId,
    required String excerpt,
    required String fullContext,
    required CarryRefKind kind,
    required String sourceLabel,
    bool privateThread = false,
    int? rangeStart,
    int? rangeEnd,
  }) {
    final full = fullContext.isEmpty ? excerpt : fullContext;
    var start = rangeStart ?? full.indexOf(excerpt);
    if (start < 0 || start > full.length) start = 0;
    final end = rangeEnd != null && rangeEnd >= start && rangeEnd <= full.length
        ? rangeEnd
        : (start + excerpt.length).clamp(0, full.length);
    final stamp = DateTime.now().microsecondsSinceEpoch;
    final idSeed = '$sourceThreadId|$sourceId|${carryFingerprint('$start:$end:$excerpt')}';
    return CarryRefItem(
      refId: 'cr-$stamp-${carryFingerprint(idSeed)}',
      workspace: workspace,
      sourceThreadId: sourceThreadId,
      sourceId: sourceId,
      sourceVersion: carryFingerprint(full),
      excerpt: excerpt,
      fullContext: full,
      rangeStart: start,
      rangeEnd: end,
      kind: kind,
      sourceLabel: sourceLabel,
      privateThread: privateThread,
    );
  }

  CarryRefItem copyWith({
    String? excerpt,
    String? fullContext,
    String? sourceVersion,
    int? rangeStart,
    int? rangeEnd,
    String? sourceThreadId,
    String? sourceId,
    String? sourceLabel,
    String? workspace,
  }) =>
      CarryRefItem(
        refId: refId,
        workspace: workspace ?? this.workspace,
        sourceThreadId: sourceThreadId ?? this.sourceThreadId,
        sourceId: sourceId ?? this.sourceId,
        sourceVersion: sourceVersion ?? this.sourceVersion,
        excerpt: excerpt ?? this.excerpt,
        fullContext: fullContext ?? this.fullContext,
        rangeStart: rangeStart ?? this.rangeStart,
        rangeEnd: rangeEnd ?? this.rangeEnd,
        kind: kind,
        sourceLabel: sourceLabel ?? this.sourceLabel,
        privateThread: privateThread,
      );

  Map<String, Object?> toJson() => {
        'refId': refId,
        'workspace': workspace,
        'sourceThreadId': sourceThreadId,
        'sourceId': sourceId,
        'sourceVersion': sourceVersion,
        'excerpt': excerpt,
        'fullContext': fullContext,
        'rangeStart': rangeStart,
        'rangeEnd': rangeEnd,
        'kind': kind.name,
        'sourceLabel': sourceLabel,
        'privateThread': privateThread,
      };

  static CarryRefItem? fromJson(Object? raw) {
    if (raw is! Map) return null;
    String str(String k) => raw[k] is String ? raw[k] as String : '';
    final refId = str('refId');
    final excerpt = str('excerpt');
    if (refId.isEmpty || excerpt.isEmpty) return null;
    final kindName = str('kind');
    final kind = CarryRefKind.values.firstWhere(
      (k) => k.name == kindName,
      orElse: () => CarryRefKind.text,
    );
    final start = (raw['rangeStart'] as num?)?.toInt() ?? 0;
    final end = (raw['rangeEnd'] as num?)?.toInt() ?? (start + excerpt.length);
    return CarryRefItem(
      refId: refId,
      workspace: str('workspace'),
      sourceThreadId: str('sourceThreadId'),
      sourceId: str('sourceId'),
      sourceVersion: str('sourceVersion'),
      excerpt: excerpt,
      fullContext: str('fullContext').isEmpty ? excerpt : str('fullContext'),
      rangeStart: start < 0 ? 0 : start,
      rangeEnd: end < start ? start + excerpt.length : end,
      kind: kind,
      sourceLabel: str('sourceLabel'),
      privateThread: raw['privateThread'] == true,
    );
  }
}

enum CarryIssueKind { missing, changed, workspaceMismatch, privateCrossThread }

@immutable
class CarryIssue {
  const CarryIssue(this.item, this.kind);

  final CarryRefItem item;
  final CarryIssueKind kind;

  String reasonZh() => switch (kind) {
        CarryIssueKind.missing => '来源已删除、撤权或当前无法读取',
        CarryIssueKind.changed => '来源内容已变化，与选中时不一致',
        CarryIssueKind.workspaceMismatch => '来源属于其它工作区，未确认跨区发送',
        CarryIssueKind.privateCrossThread => '来自私密会话，不能跨会话发送',
      };

  String reasonEn() => switch (kind) {
        CarryIssueKind.missing => 'Source deleted, revoked or unreadable',
        CarryIssueKind.changed => 'Source content changed since selection',
        CarryIssueKind.workspaceMismatch => 'Source belongs to another workspace',
        CarryIssueKind.privateCrossThread =>
          'From a private thread and cannot cross threads',
      };
}

/// 带着问草稿引用仓库。默认使用与对照暂存一致的 getWidgetState/saveWidgetState 持久化。
/// 私密会话片段只保留在内存，绝不写入持久化。
class CarryAskStore extends ChangeNotifier {
  CarryAskStore({
    Future<Map<String, Object?>?> Function(String key)? readState,
    Future<void> Function(String key, Map<String, Object?> value)? writeState,
  })  : _readState = readState ?? _defaultRead,
        _writeState = writeState ?? _defaultWrite;

  static final CarryAskStore shared = CarryAskStore();

  static const String storageKey = 'moze_carry_ask_v1';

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
          mozeLog.warn('carry_ask_801', 'caught exception in carry_ask_801._defaultWrite', e, st);
        }
  }

  final Future<Map<String, Object?>?> Function(String key) _readState;
  final Future<void> Function(String key, Map<String, Object?> value) _writeState;

  final Map<String, List<CarryRefItem>> _byDraft = <String, List<CarryRefItem>>{};
  bool _loadedFromDisk = false;
  Future<void>? _loading;

  List<CarryRefItem> itemsFor(String draftKey) =>
      List<CarryRefItem>.unmodifiable(_byDraft[draftKey] ?? const []);

  /// 当前内存中指定工作区下已有引用的非私密草稿桶 key（供跨会话明确选目标草稿）。
  List<String> draftKeysWithItems({String? workspace, String? excluding}) {
    final keys = <String>[];
    _byDraft.forEach((key, list) {
      if (key.isEmpty || key == excluding) return;
      if (MozePrivacyExclusions.shared.isPrivateThread(key)) return;
      if (!list.any((e) => !e.privateThread)) return;
      if (workspace != null && list.every((e) => e.workspace != workspace)) return;
      keys.add(key);
    });
    return keys;
  }

  Future<void> ensureLoaded() {
    if (_loadedFromDisk) return Future<void>.value();
    return _loading ??= _loadFromDisk().whenComplete(() => _loading = null);
  }

  Future<void> _loadFromDisk() async {
    final raw = await _readState(storageKey);
    _loadedFromDisk = true;
    final drafts = raw?['drafts'];
    if (drafts is! Map) return;
    for (final entry in drafts.entries) {
      final key = '${entry.key}';
      if (key.isEmpty) continue;
      final list = entry.value;
      if (list is! List) continue;
      final items = <CarryRefItem>[
        ..._byDraft[key] ?? const <CarryRefItem>[],
      ];
      final knownIds = items.map((e) => e.refId).toSet();
      for (final el in list) {
        final parsed = CarryRefItem.fromJson(el);
        // 私密引用永不从磁盘恢复；即使磁盘异常存有也直接丢弃。
        if (parsed == null || parsed.privateThread) continue;
        if (knownIds.contains(parsed.refId)) continue;
        knownIds.add(parsed.refId);
        items.add(parsed);
      }
      if (items.isNotEmpty) _byDraft[key] = items;
    }
    notifyListeners();
  }

  Future<void> _persist() async {
    final serializable = <String, Object?>{};
    _byDraft.forEach((key, list) {
      // 草稿目标 thread 若已被标记为私密会话，其全部引用摘录也绝不落盘。
      if (MozePrivacyExclusions.shared.isPrivateThread(key)) return;
      final clean = list
          .where((e) =>
              !e.privateThread &&
              !MozePrivacyExclusions.shared.isPrivateThread(e.sourceThreadId))
          .map((e) => e.toJson())
          .toList();
      if (clean.isNotEmpty) serializable[key] = clean;
    });
    await _writeState(storageKey, {'schemaVersion': 1, 'drafts': serializable});
  }

  /// 添加引用。返回 true 表示新增成功；同一片段重复添加不会重复入列。
  /// [allowCrossThread] 必须由用户在跨会话确认弹窗中明确同意后传 true。
  bool addItem(
    String draftKey,
    CarryRefItem item, {
    bool allowCrossThread = false,
  }) {
    final existing = _byDraft[draftKey] ?? <CarryRefItem>[];
    if (!allowCrossThread && item.sourceThreadId != draftKey) {
      // sourceThreadId 为空（新会话草稿）时不视为跨会话。
      if (item.sourceThreadId.isNotEmpty && draftKey.isNotEmpty) {
        throw StateError('cross_thread_target_required');
      }
    }
    if (item.privateThread &&
        item.sourceThreadId.isNotEmpty &&
        draftKey.isNotEmpty &&
        item.sourceThreadId != draftKey) {
      throw StateError('private_thread_cannot_cross');
    }
    final dup = existing.any((e) =>
        e.sourceThreadId == item.sourceThreadId &&
        e.sourceId == item.sourceId &&
        e.rangeStart == item.rangeStart &&
        e.rangeEnd == item.rangeEnd &&
        e.excerpt == item.excerpt);
    if (dup) return false;
    _byDraft[draftKey] = <CarryRefItem>[...existing, item];
    notifyListeners();
    if (!item.privateThread) {
      // 持久化会排除私密项，但本桶其它非私密引用仍需落盘。
      unawaitedPersist();
    }
    return true;
  }

  void unawaitedPersist() {
    _persist();
  }

  /// Test-only：清空内存缓存与加载标记，不写盘（配合内存 getWidgetState mock 隔离测试）。
  void resetMemoryForTest() {
    _byDraft.clear();
    _loadedFromDisk = false;
    _loading = null;
  }

  Future<void> persistNow() => _persist();

  void remove(String draftKey, String refId) {
    final list = _byDraft[draftKey];
    if (list == null) return;
    final next = list.where((e) => e.refId != refId).toList();
    if (next.length == list.length) return;
    if (next.isEmpty) {
      _byDraft.remove(draftKey);
    } else {
      _byDraft[draftKey] = next;
    }
    notifyListeners();
    unawaitedPersist();
  }

  void removeWhere(String draftKey, bool Function(CarryRefItem item) test) {
    final list = _byDraft[draftKey];
    if (list == null) return;
    final next = list.where((e) => !test(e)).toList();
    if (next.length == list.length) return;
    if (next.isEmpty) {
      _byDraft.remove(draftKey);
    } else {
      _byDraft[draftKey] = next;
    }
    notifyListeners();
    unawaitedPersist();
  }

  void clearDraft(String draftKey) {
    if (_byDraft.remove(draftKey) != null) {
      notifyListeners();
      unawaitedPersist();
    }
  }

  /// 上移/下移调整引用顺序（[from] 原下标，[to] 目标插入后的下标）。
  void reorder(String draftKey, int from, int to) {
    final list = _byDraft[draftKey];
    if (list == null || from < 0 || from >= list.length) return;
    if (to < 0 || to >= list.length || from == to) return;
    final next = <CarryRefItem>[...list];
    final item = next.removeAt(from);
    next.insert(to, item);
    _byDraft[draftKey] = next;
    notifyListeners();
    unawaitedPersist();
  }

  void replaceItem(String draftKey, String refId, CarryRefItem nextItem) {
    final list = _byDraft[draftKey];
    if (list == null) return;
    final idx = list.indexWhere((e) => e.refId == refId);
    if (idx < 0) return;
    final next = <CarryRefItem>[...list];
    next[idx] = nextItem;
    _byDraft[draftKey] = next;
    notifyListeners();
    unawaitedPersist();
  }

  /// 撤权或工作区解绑时同步清理引用（包括跨会话引用与磁盘快照）。
  void purgeRevokedSource({
    required String workspace,
    String? threadId,
    String? botId,
    String Function(String refId)? botIdOf,
  }) {
    var changed = false;
    for (final key in _byDraft.keys.toList()) {
      final list = _byDraft[key]!;
      final next = list.where((e) {
        if (e.workspace != workspace) return true;
        final threadHit = threadId != null && e.sourceThreadId == threadId;
        final botHit = botId != null &&
            botIdOf != null &&
            botIdOf(e.refId) == botId;
        return !(threadHit || botHit);
      }).toList();
      if (next.length != list.length) {
        changed = true;
        if (next.isEmpty) {
          _byDraft.remove(key);
        } else {
          _byDraft[key] = next;
        }
      }
    }
    if (changed) {
      notifyListeners();
      unawaitedPersist();
    }
  }

  /// 发送前校验：[rowsLookup] 返回来源 thread 当前存活的「消息 id → 行」映射；
  /// 返回 null 表示该来源会话当前无法读取（不能静默假定它仍然存在且未变）。
  List<CarryIssue> validate({
    required String currentWorkspace,
    required String draftKey,
    required Map<String, Map<String, Object?>>? Function(String sourceThreadId)
        rowsLookup,
    List<CarryRefItem>? candidates,
  }) {
    final list = candidates ?? itemsFor(draftKey);
    final issues = <CarryIssue>[];
    for (final item in list) {
      if (item.workspace != currentWorkspace) {
        issues.add(CarryIssue(item, CarryIssueKind.workspaceMismatch));
        continue;
      }
      if (item.privateThread && item.sourceThreadId != draftKey) {
        issues.add(CarryIssue(item, CarryIssueKind.privateCrossThread));
        continue;
      }
      final rows = rowsLookup(item.sourceThreadId);
      if (rows == null) {
        issues.add(CarryIssue(item, CarryIssueKind.missing));
        continue;
      }
      final row = rows[item.sourceId];
      if (row == null) {
        issues.add(CarryIssue(item, CarryIssueKind.missing));
        continue;
      }
      final liveFull = '${row['text'] ?? ''}';
      if (carryFingerprint(liveFull) != item.sourceVersion) {
        issues.add(CarryIssue(item, CarryIssueKind.changed));
      }
    }
    return issues;
  }

  /// 用来源当前内容重新绑定版本与范围（用户在「内容变化」弹窗里点「使用最新内容」时调用）。
  CarryRefItem rebindToLiveRow(CarryRefItem item, Map<String, Object?> liveRow) {
    final full = '${liveRow['text'] ?? ''}';
    // 原选段仍包含在新正文里则保留选段并更新偏移；否则退化为重新截取或整段交由用户确认。
    var start = item.rangeStart;
    if (start < 0 || start + item.excerpt.length > full.length ||
        full.substring(start, start + item.excerpt.length) != item.excerpt) {
      final idx = full.indexOf(item.excerpt);
      if (idx >= 0) {
        start = idx;
      } else {
        final fallback = item.excerpt.length <= full.length
            ? full.substring(0, item.excerpt.length)
            : full;
        return item.copyWith(
          excerpt: fallback,
          fullContext: full,
          sourceVersion: carryFingerprint(full),
          rangeStart: 0,
          rangeEnd: fallback.length,
        );
      }
    }
    return item.copyWith(
      fullContext: full,
      sourceVersion: carryFingerprint(full),
      rangeStart: start,
      rangeEnd: start + item.excerpt.length,
    );
  }

  /// 生成实际发送时拼接进正文的引用块。预览与实际发送共用同一函数，保证逐字一致。
  static String buildOutgoingBlock(
    List<CarryRefItem> items, {
    bool chinese = true,
  }) {
    if (items.isEmpty) return '';
    final buf = StringBuffer();
    buf.writeln(chinese
        ? '【带着问 · 引用片段（共 ${items.length} 段）】'
        : '[Ask with quotes · ${items.length} excerpt(s)]');
    for (var i = 0; i < items.length; i++) {
      final it = items[i];
      final label = it.sourceLabel.trim().isEmpty
          ? (chinese ? '来源 ${it.sourceId}' : 'Source ${it.sourceId}')
          : it.sourceLabel.trim();
      buf.writeln(chinese
          ? '${i + 1}. 来源「$label」（${it.kind.labelZh()}）:'
          : '${i + 1}. Source "$label" (${it.kind.labelEn()}):');
      final lines = it.excerpt.trimRight().split('\n');
      for (final line in lines) {
        buf.writeln(line.isEmpty ? '>' : '> $line');
      }
      if (i < items.length - 1) buf.writeln();
    }
    return buf.toString().trimRight();
  }

  /// 把引用块与用户输入拼成最终发送文本（与 _send 保持一致）。
  static String composeBody(String carryBlock, String contextPrefix, String text) {
    return (<String>[
      if (contextPrefix.trim().isNotEmpty) contextPrefix.trim(),
      if (carryBlock.trim().isNotEmpty) carryBlock.trim(),
      if (text.trim().isNotEmpty) text.trim(),
    ]).join('\n\n');
  }

  /// 发送成功后只移除本次快照中实际发出的项，保留发送途中新加的片段。
  void removeSentSnapshot(String draftKey, List<CarryRefItem> sentSnapshot) {
    if (sentSnapshot.isEmpty) return;
    final sentIds = sentSnapshot.map((e) => e.refId).toSet();
    removeWhere(draftKey, (item) => sentIds.contains(item.refId));
  }
}
