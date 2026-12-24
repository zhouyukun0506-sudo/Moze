import 'dart:math' as math;
import 'package:flutter/foundation.dart';
import '../../core/moze_bridge.dart';
import 'source_ref.dart';
import '../../core/moze_diagnostics_log.dart';

class MozeCompareCandidate {
  const MozeCompareCandidate({
    required this.id,
    required this.workspace,
    this.botId,
    this.groupId,
    required this.threadId,
    required this.messageId,
    required this.threadTitle,
    required this.assistantName,
    this.modelName,
    required this.timestampMs,
    required this.text,
  });

  final String id;
  final String workspace;
  final String? botId;
  final String? groupId;
  final String threadId;
  final String messageId;
  final String threadTitle;
  final String assistantName;

  /// Null when unknown: UI must never guess a model name.
  final String? modelName;
  final int timestampMs;
  final String text;

  String get contentDigest => mozeSha256Hex(text);

  Map<String, Object?> toJson() => {
        'id': id,
        'workspace': workspace,
        if (botId != null) 'botId': botId,
        if (groupId != null) 'groupId': groupId,
        'threadId': threadId,
        'messageId': messageId,
        'threadTitle': threadTitle,
        'assistantName': assistantName,
        if (modelName != null) 'modelName': modelName,
        'timestampMs': timestampMs,
        'text': text,
      };

  static MozeCompareCandidate? fromJson(Object? raw) {
    if (raw is! Map) return null;
    final id = raw['id'];
    final ws = raw['workspace'];
    final threadId = raw['threadId'];
    final messageId = raw['messageId'];
    final text = raw['text'];
    if (id is! String ||
        ws is! String ||
        threadId is! String ||
        messageId is! String ||
        text is! String) {
      return null;
    }
    return MozeCompareCandidate(
      id: id,
      workspace: ws,
      botId: raw['botId'] is String ? raw['botId'] as String : null,
      groupId: raw['groupId'] is String ? raw['groupId'] as String : null,
      threadId: threadId,
      messageId: messageId,
      threadTitle: raw['threadTitle'] is String ? raw['threadTitle'] as String : '',
      assistantName:
          raw['assistantName'] is String ? raw['assistantName'] as String : '',
      modelName: raw['modelName'] is String ? raw['modelName'] as String : null,
      timestampMs: raw['timestampMs'] is num ? (raw['timestampMs'] as num).toInt() : 0,
      text: text,
    );
  }

  MozeSourceRef toSourceRef() => MozeSourceRef(
        workspace: workspace,
        botId: botId,
        groupId: groupId,
        threadId: threadId,
        messageId: messageId,
        contentDigest: contentDigest,
        displayTitle: threadTitle,
        createdAtMs: timestampMs,
      );
}

enum MozeCompareBlockKind { heading, paragraph, list, code, table, quote }

class MozeMarkdownBlock {
  const MozeMarkdownBlock({
    required this.kind,
    required this.raw,
    required this.normalized,
    required this.index,
  });

  final MozeCompareBlockKind kind;
  final String raw;
  final String normalized;
  final int index;
}

enum MozeDiffOp { equal, changed, added, removed }

enum MozeInlineSpanKind { equal, added, removed }

class MozeInlineSpan {
  const MozeInlineSpan(this.kind, this.text);
  final MozeInlineSpanKind kind;
  final String text;
}

class MozeCompareGroup {
  const MozeCompareGroup({
    required this.index,
    required this.op,
    this.left,
    this.right,
    this.leftSpans = const [],
    this.rightSpans = const [],
    this.reorderedFromLeft = false,
  });

  final int index;
  final MozeDiffOp op;
  final MozeMarkdownBlock? left;
  final MozeMarkdownBlock? right;
  final List<MozeInlineSpan> leftSpans;
  final List<MozeInlineSpan> rightSpans;
  final bool reorderedFromLeft;

  bool get isDifferent => op != MozeDiffOp.equal;
}

enum MozeComparePick { left, right, both, skip }

class MozeCompareResult {
  const MozeCompareResult({
    required this.groups,
    required this.diffIndices,
    required this.totalLeftBlocks,
    required this.totalRightBlocks,
    required this.truncated,
    required this.cancelled,
  });

  final List<MozeCompareGroup> groups;
  final List<int> diffIndices;
  final int totalLeftBlocks;
  final int totalRightBlocks;
  final bool truncated;
  final bool cancelled;

  int get changeCount => diffIndices.length;
}

/// Parses Markdown locally into structural blocks (headings, paragraphs, lists,
/// fenced code blocks, tables, quotes) with 0 model requests.
List<MozeMarkdownBlock> mozeParseMarkdownBlocks(String markdown) {
  final lines = markdown.replaceAll('\r\n', '\n').split('\n');
  final blocks = <MozeMarkdownBlock>[];
  final buf = <String>[];
  MozeCompareBlockKind? currentKind;
  var inFence = false;
  var fenceMarker = '';

  void flush() {
    if (buf.isEmpty || currentKind == null) {
      buf.clear();
      currentKind = null;
      return;
    }
    final raw = buf.join('\n').trimRight();
    if (raw.trim().isNotEmpty) {
      blocks.add(MozeMarkdownBlock(
        kind: currentKind!,
        raw: raw,
        normalized: raw.replaceAll(RegExp(r'\s+'), ' ').trim(),
        index: blocks.length,
      ));
    }
    buf.clear();
    currentKind = null;
  }

  for (var i = 0; i < lines.length; i++) {
    final line = lines[i];
    final trimmed = line.trim();

    if (inFence) {
      buf.add(line);
      if (trimmed.startsWith(fenceMarker) && trimmed.length >= fenceMarker.length) {
        inFence = false;
        fenceMarker = '';
        flush();
      }
      continue;
    }

    if (trimmed.startsWith('```') || trimmed.startsWith('~~~')) {
      flush();
      inFence = true;
      fenceMarker = trimmed.startsWith('```') ? '```' : '~~~';
      currentKind = MozeCompareBlockKind.code;
      buf.add(line);
      continue;
    }

    if (trimmed.isEmpty) {
      flush();
      continue;
    }

    if (RegExp(r'^#{1,6}\s+').hasMatch(trimmed)) {
      flush();
      currentKind = MozeCompareBlockKind.heading;
      buf.add(line);
      flush();
      continue;
    }

    if (trimmed.startsWith('|') && trimmed.contains('|')) {
      if (currentKind != MozeCompareBlockKind.table) flush();
      currentKind = MozeCompareBlockKind.table;
      buf.add(line);
      continue;
    }

    if (trimmed.startsWith('>')) {
      if (currentKind != MozeCompareBlockKind.quote) flush();
      currentKind = MozeCompareBlockKind.quote;
      buf.add(line);
      continue;
    }

    if (RegExp(r'^(?:[-*+]|\d+[.)])\s+').hasMatch(trimmed)) {
      if (currentKind != MozeCompareBlockKind.list) flush();
      currentKind = MozeCompareBlockKind.list;
      buf.add(line);
      continue;
    }

    if (currentKind != MozeCompareBlockKind.paragraph) {
      flush();
      currentKind = MozeCompareBlockKind.paragraph;
    }
    buf.add(line);
  }
  flush();
  return blocks;
}

/// Tokenizes text keeping numbers (with sign/commas/decimals), units, CJK
/// characters, words, and whitespace distinct so "1,200" -> "-1,020" and
/// "20 分钟" -> "3 分钟" highlight only the exact changed spans.
List<String> mozeTokenizeForDiff(String text) {
  final re = RegExp(
    r'[-+]?\d[\d,]*(?:\.\d+)?|[A-Za-z_][A-Za-z0-9_]*|[\u4e00-\u9fff]|[^\S\r\n]+|\n|.',
  );
  return re.allMatches(text).map((m) => m.group(0)!).toList(growable: false);
}

({List<MozeInlineSpan> left, List<MozeInlineSpan> right}) mozeInlineDiff(
  String a,
  String b,
) {
  if (a == b) {
    return (
      left: [MozeInlineSpan(MozeInlineSpanKind.equal, a)],
      right: [MozeInlineSpan(MozeInlineSpanKind.equal, b)],
    );
  }
  final ta = mozeTokenizeForDiff(a);
  final tb = mozeTokenizeForDiff(b);
  // Bound DP table for extreme single-block inputs while staying exact for typical paragraphs.
  if (ta.length * tb.length > 160000) {
    return (
      left: [MozeInlineSpan(MozeInlineSpanKind.removed, a)],
      right: [MozeInlineSpan(MozeInlineSpanKind.added, b)],
    );
  }

  final n = ta.length;
  final m = tb.length;
  final dp = List.generate(n + 1, (_) => List<int>.filled(m + 1, 0));
  for (var i = n - 1; i >= 0; i--) {
    for (var j = m - 1; j >= 0; j--) {
      if (ta[i] == tb[j]) {
        dp[i][j] = 1 + dp[i + 1][j + 1];
      } else {
        dp[i][j] = math.max(dp[i + 1][j], dp[i][j + 1]);
      }
    }
  }

  final leftSpans = <MozeInlineSpan>[];
  final rightSpans = <MozeInlineSpan>[];

  void push(List<MozeInlineSpan> list, MozeInlineSpanKind kind, String text) {
    if (text.isEmpty) return;
    if (list.isNotEmpty && list.last.kind == kind) {
      list[list.length - 1] = MozeInlineSpan(kind, list.last.text + text);
    } else {
      list.add(MozeInlineSpan(kind, text));
    }
  }

  var i = 0, j = 0;
  while (i < n && j < m) {
    if (ta[i] == tb[j]) {
      push(leftSpans, MozeInlineSpanKind.equal, ta[i]);
      push(rightSpans, MozeInlineSpanKind.equal, tb[j]);
      i++;
      j++;
    } else if (dp[i + 1][j] >= dp[i][j + 1]) {
      push(leftSpans, MozeInlineSpanKind.removed, ta[i]);
      i++;
    } else {
      push(rightSpans, MozeInlineSpanKind.added, tb[j]);
      j++;
    }
  }
  while (i < n) {
    push(leftSpans, MozeInlineSpanKind.removed, ta[i++]);
  }
  while (j < m) {
    push(rightSpans, MozeInlineSpanKind.added, tb[j++]);
  }
  return (left: leftSpans, right: rightSpans);
}

double _blockSimilarity(MozeMarkdownBlock a, MozeMarkdownBlock b) {
  if (a.raw == b.raw) return 1.0;
  if (a.kind != b.kind) {
    // Headings vs paragraphs don't merge unless identical.
    if (a.kind == MozeCompareBlockKind.code ||
        b.kind == MozeCompareBlockKind.code) {
      return 0.0;
    }
  }
  final ta = mozeTokenizeForDiff(a.raw).where((t) => t.trim().isNotEmpty).toSet();
  final tb = mozeTokenizeForDiff(b.raw).where((t) => t.trim().isNotEmpty).toSet();
  if (ta.isEmpty || tb.isEmpty) return 0.0;
  final inter = ta.intersection(tb).length;
  final union = ta.union(tb).length;
  return union == 0 ? 0.0 : inter / union;
}

/// Aligns and diffs two Markdown answers locally without any model requests.
/// Supports chunked block limits and cancellation for very long answers.
MozeCompareResult mozeAlignAndDiff(
  String leftMarkdown,
  String rightMarkdown, {
  int? maxBlocksPerSide,
  bool Function()? isCancelled,
}) {
  final allLeft = mozeParseMarkdownBlocks(leftMarkdown);
  final allRight = mozeParseMarkdownBlocks(rightMarkdown);
  final cap = maxBlocksPerSide ?? 100000;
  final truncated = allLeft.length > cap || allRight.length > cap;
  final left = allLeft.take(cap).toList(growable: false);
  final right = allRight.take(cap).toList(growable: false);

  final n = left.length;
  final m = right.length;
  final dp = List.generate(n + 1, (_) => List<int>.filled(m + 1, 0));
  for (var i = n - 1; i >= 0; i--) {
    if (isCancelled?.call() == true) {
      return MozeCompareResult(
        groups: const [],
        diffIndices: const [],
        totalLeftBlocks: allLeft.length,
        totalRightBlocks: allRight.length,
        truncated: truncated,
        cancelled: true,
      );
    }
    for (var j = m - 1; j >= 0; j--) {
      if (left[i].normalized == right[j].normalized) {
        dp[i][j] = 1 + dp[i + 1][j + 1];
      } else {
        dp[i][j] = math.max(dp[i + 1][j], dp[i][j + 1]);
      }
    }
  }

  final leftNormSet = left.map((b) => b.normalized).toSet();
  final groups = <MozeCompareGroup>[];
  final pendingRemoved = <MozeMarkdownBlock>[];
  final pendingAdded = <MozeMarkdownBlock>[];

  void flushPending() {
    var li = 0;
    var ri = 0;
    while (li < pendingRemoved.length && ri < pendingAdded.length) {
      final a = pendingRemoved[li];
      final b = pendingAdded[ri];
      if (_blockSimilarity(a, b) >= 0.22 ||
          (a.kind == b.kind &&
              pendingRemoved.length == 1 &&
              pendingAdded.length == 1)) {
        final inline = mozeInlineDiff(a.raw, b.raw);
        groups.add(MozeCompareGroup(
          index: groups.length,
          op: MozeDiffOp.changed,
          left: a,
          right: b,
          leftSpans: inline.left,
          rightSpans: inline.right,
        ));
        li++;
        ri++;
      } else {
        groups.add(MozeCompareGroup(
          index: groups.length,
          op: MozeDiffOp.removed,
          left: a,
          leftSpans: [MozeInlineSpan(MozeInlineSpanKind.removed, a.raw)],
        ));
        li++;
      }
    }
    while (li < pendingRemoved.length) {
      final a = pendingRemoved[li++];
      groups.add(MozeCompareGroup(
        index: groups.length,
        op: MozeDiffOp.removed,
        left: a,
        leftSpans: [MozeInlineSpan(MozeInlineSpanKind.removed, a.raw)],
      ));
    }
    while (ri < pendingAdded.length) {
      final b = pendingAdded[ri++];
      groups.add(MozeCompareGroup(
        index: groups.length,
        op: MozeDiffOp.added,
        right: b,
        rightSpans: [MozeInlineSpan(MozeInlineSpanKind.added, b.raw)],
        reorderedFromLeft: leftNormSet.contains(b.normalized),
      ));
    }
    pendingRemoved.clear();
    pendingAdded.clear();
  }

  var i = 0, j = 0;
  while (i < n && j < m) {
    if (isCancelled?.call() == true) {
      return MozeCompareResult(
        groups: const [],
        diffIndices: const [],
        totalLeftBlocks: allLeft.length,
        totalRightBlocks: allRight.length,
        truncated: truncated,
        cancelled: true,
      );
    }
    if (left[i].normalized == right[j].normalized) {
      flushPending();
      groups.add(MozeCompareGroup(
        index: groups.length,
        op: MozeDiffOp.equal,
        left: left[i],
        right: right[j],
      ));
      i++;
      j++;
    } else if (dp[i + 1][j] >= dp[i][j + 1]) {
      pendingRemoved.add(left[i++]);
    } else {
      pendingAdded.add(right[j++]);
    }
  }
  while (i < n) {
    pendingRemoved.add(left[i++]);
  }
  while (j < m) {
    pendingAdded.add(right[j++]);
  }
  flushPending();

  final diffIndices = [
    for (var idx = 0; idx < groups.length; idx++)
      if (groups[idx].isDifferent) idx,
  ];

  return MozeCompareResult(
    groups: List.unmodifiable(groups),
    diffIndices: List.unmodifiable(diffIndices),
    totalLeftBlocks: allLeft.length,
    totalRightBlocks: allRight.length,
    truncated: truncated,
    cancelled: false,
  );
}

class MozeSynthesizedSegment {
  const MozeSynthesizedSegment({
    required this.markdown,
    required this.source,
    required this.sourceSide,
  });

  final String markdown;
  final MozeSourceRef source;
  final String sourceSide; // 'A' or 'B'
}

class MozeCompareSessionState {
  MozeCompareSessionState({
    required this.left,
    required this.right,
  }) {
    recompute();
  }

  MozeCompareCandidate left;
  MozeCompareCandidate right;
  bool diffOnly = false;
  int blockCap = 120;
  int activeDiffCursor = 0;
  final Set<int> expandedEqualIndices = <int>{};
  final Map<int, MozeComparePick> picks = <int, MozeComparePick>{};
  late MozeCompareResult result;

  void recompute({bool Function()? isCancelled}) {
    result = mozeAlignAndDiff(
      left.text,
      right.text,
      maxBlocksPerSide: blockCap,
      isCancelled: isCancelled,
    );
    // Default pick: keep equal blocks automatically from left, leave changed
    // blocks selectable (default left so preview is meaningful, user picks freely).
    for (final g in result.groups) {
      picks.putIfAbsent(
        g.index,
        () => g.op == MozeDiffOp.added
            ? MozeComparePick.right
            : MozeComparePick.left,
      );
    }
    if (activeDiffCursor >= result.diffIndices.length) {
      activeDiffCursor = math.max(0, result.diffIndices.length - 1);
    }
  }

  void swapSides() {
    final prevLeft = left;
    left = right;
    right = prevLeft;
    picks.clear();
    expandedEqualIndices.clear();
    activeDiffCursor = 0;
    recompute();
  }

  void loadMoreBlocks() {
    blockCap += 120;
    recompute();
  }

  List<MozeSynthesizedSegment> buildSynthesis() {
    final out = <MozeSynthesizedSegment>[];
    final refA = left.toSourceRef();
    final refB = right.toSourceRef();
    for (final g in result.groups) {
      final pick = picks[g.index] ?? MozeComparePick.skip;
      switch (pick) {
        case MozeComparePick.left:
          if (g.left != null) {
            out.add(MozeSynthesizedSegment(
              markdown: g.left!.raw,
              source: refA,
              sourceSide: 'A',
            ));
          }
        case MozeComparePick.right:
          if (g.right != null) {
            out.add(MozeSynthesizedSegment(
              markdown: g.right!.raw,
              source: refB,
              sourceSide: 'B',
            ));
          }
        case MozeComparePick.both:
          if (g.left != null) {
            out.add(MozeSynthesizedSegment(
              markdown: g.left!.raw,
              source: refA,
              sourceSide: 'A',
            ));
          }
          if (g.right != null) {
            out.add(MozeSynthesizedSegment(
              markdown: g.right!.raw,
              source: refB,
              sourceSide: 'B',
            ));
          }
        case MozeComparePick.skip:
          break;
      }
    }
    return out;
  }

  String synthesizeMarkdown() =>
      buildSynthesis().map((s) => s.markdown).join('\n\n');
}

/// Global staging controller for UI 2 ("暂存第一条答案"):
/// allows picking A in one thread/branch, switching threads, restarts, and picking B.
class MozeCompareStagingController extends ChangeNotifier {
  MozeCompareStagingController._();
  static final MozeCompareStagingController shared =
      MozeCompareStagingController._();

  static const String storageKey = 'moze_compare_staging_v1';
  MozeCompareCandidate? _first;
  bool _loaded = false;
  MozeCompareCandidate? get first => _first;
  bool get hasFirst => _first != null;

  Future<void> ensureLoaded() async {
    if (_loaded) return;
    _loaded = true;
    try {
      final res = await mozeFrontendChannel.invokeMapMethod<String, Object?>(
        'getWidgetState',
        {'key': storageKey},
      );
      final parsed = MozeCompareCandidate.fromJson(res?['first']);
      if (parsed != null) {
        _first = parsed;
        notifyListeners();
      }
    } catch (e, st) {
          mozeLog.warn('answer_compare', 'caught exception in answer_compare.notifyListeners', e, st);
        }
  }

  Future<void> _persist() async {
    try {
      await mozeFrontendChannel.invokeMethod<void>('saveWidgetState', {
        'key': storageKey,
        'state': {
          'schemaVersion': 1,
          if (_first != null) 'first': _first!.toJson(),
        },
      });
    } catch (e, st) {
          mozeLog.warn('answer_compare', 'caught exception in answer_compare.toJson', e, st);
        }
  }

  void stageFirst(MozeCompareCandidate candidate) {
    _first = candidate;
    notifyListeners();
    _persist();
  }

  void clear() {
    if (_first == null) return;
    _first = null;
    notifyListeners();
    _persist();
  }

  /// Clears staged answer immediately if its source workspace/thread/bot was revoked.
  void purgeRevokedSource({
    required String workspace,
    String? threadId,
    String? botId,
  }) {
    final cur = _first;
    if (cur == null || cur.workspace != workspace) return;
    final hit = (threadId != null && cur.threadId == threadId) ||
        (botId != null && cur.botId == botId);
    if (hit) clear();
  }
}
