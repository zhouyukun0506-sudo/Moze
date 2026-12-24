import 'dart:math' as math;

class MozeBranchNode {
  const MozeBranchNode({
    required this.threadId,
    required this.title,
    required this.updatedAt,
    required this.busy,
    required this.unread,
    required this.pinned,
    required this.archived,
    this.originThreadId,
    this.originMessageId,
    this.originPreview,
    this.depth = 0,
    this.children = const [],
  });

  final String threadId;
  final String title;
  final int updatedAt;
  final bool busy;
  final bool unread;
  final bool pinned;
  final bool archived;
  final String? originThreadId;
  final String? originMessageId;
  final String? originPreview;
  final int depth;
  final List<MozeBranchNode> children;

  bool get isBranch =>
      originThreadId != null &&
      originThreadId!.isNotEmpty &&
      originMessageId != null &&
      originMessageId!.isNotEmpty;

  /// Bounded indentation prevents deep sub-branches from squeezing text.
  double visualIndentPx([double step = 14.0]) => math.min(depth, 3) * step;
}

class MozeBranchTree {
  MozeBranchTree._({
    required this.roots,
    required this.byId,
    required this.byOriginMessage,
    required this.flattened,
  });

  final List<MozeBranchNode> roots;
  final Map<String, MozeBranchNode> byId;
  final Map<String, List<MozeBranchNode>> byOriginMessage;
  final List<MozeBranchNode> flattened;

  static MozeBranchTree build(
    List<Map<String, Object?>> rawThreads, {
    Map<String, String> messagePreviews = const {},
  }) {
    final parsed = <String, _RawNode>{};
    for (final raw in rawThreads) {
      final tid = (raw['threadId'] as String?)?.trim() ?? '';
      if (tid.isEmpty) continue;
      final origin = raw['origin'] is Map ? raw['origin'] as Map : null;
      final oThread = (origin?['threadId'] as String?)?.trim();
      final oMsg = (origin?['messageId'] as String?)?.trim();
      final updated = raw['updatedAt'] is num
          ? (raw['updatedAt'] as num).toInt()
          : (raw['createdAt'] is num ? (raw['createdAt'] as num).toInt() : 0);
      parsed[tid] = _RawNode(
        threadId: tid,
        title: ((raw['title'] as String?)?.trim().isNotEmpty == true)
            ? (raw['title'] as String).trim()
            : 'Untitled',
        updatedAt: updated,
        busy: raw['busy'] == true,
        unread: raw['unread'] == true,
        pinned: raw['pinned'] == true,
        archived: raw['archived'] == true,
        originThreadId: oThread?.isNotEmpty == true ? oThread : null,
        originMessageId: oMsg?.isNotEmpty == true ? oMsg : null,
        originPreview: oMsg != null ? messagePreviews[oMsg] : null,
      );
    }

    final childrenMap = <String, List<_RawNode>>{};
    final rootsRaw = <_RawNode>[];
    for (final node in parsed.values) {
      final parentId = node.originThreadId;
      if (parentId != null &&
          parentId != node.threadId &&
          parsed.containsKey(parentId)) {
        childrenMap.putIfAbsent(parentId, () => []).add(node);
      } else {
        rootsRaw.add(node);
      }
    }

    int byOrder(_RawNode a, _RawNode b) => b.updatedAt.compareTo(a.updatedAt);
    rootsRaw.sort(byOrder);
    for (final list in childrenMap.values) {
      list.sort(byOrder);
    }

    final byId = <String, MozeBranchNode>{};
    final byOriginMessage = <String, List<MozeBranchNode>>{};
    final flattened = <MozeBranchNode>[];
    final visited = <String>{};

    MozeBranchNode buildNode(_RawNode raw, int depth) {
      visited.add(raw.threadId);
      final childRaws = childrenMap[raw.threadId] ?? const [];
      final builtChildren = <MozeBranchNode>[];
      for (final c in childRaws) {
        if (!visited.contains(c.threadId)) {
          builtChildren.add(buildNode(c, depth + 1));
        }
      }
      final node = MozeBranchNode(
        threadId: raw.threadId,
        title: raw.title,
        updatedAt: raw.updatedAt,
        busy: raw.busy,
        unread: raw.unread,
        pinned: raw.pinned,
        archived: raw.archived,
        originThreadId: raw.originThreadId,
        originMessageId: raw.originMessageId,
        originPreview: raw.originPreview,
        depth: depth,
        children: List.unmodifiable(builtChildren),
      );
      byId[node.threadId] = node;
      if (node.isBranch) {
        final key = '${node.originThreadId}:${node.originMessageId}';
        byOriginMessage.putIfAbsent(key, () => []).add(node);
      }
      return node;
    }

    final roots = <MozeBranchNode>[];
    for (final r in rootsRaw) {
      if (!visited.contains(r.threadId)) {
        roots.add(buildNode(r, 0));
      }
    }
    // Guard against orphaned cycle components.
    for (final raw in parsed.values) {
      if (!visited.contains(raw.threadId)) {
        roots.add(buildNode(raw, 0));
      }
    }

    void flatten(MozeBranchNode n) {
      flattened.add(n);
      for (final c in n.children) {
        flatten(c);
      }
    }

    for (final r in roots) {
      flatten(r);
    }

    return MozeBranchTree._(
      roots: List.unmodifiable(roots),
      byId: Map.unmodifiable(byId),
      byOriginMessage: Map.unmodifiable(byOriginMessage),
      flattened: List.unmodifiable(flattened),
    );
  }

  List<MozeBranchNode> branchesAtMessage(String threadId, String messageId) =>
      byOriginMessage['$threadId:$messageId'] ?? const [];

  bool get hasAnyBranches => byOriginMessage.isNotEmpty;

  /// Ancestor chain from root thread down to [threadId].
  List<MozeBranchNode> ancestorsOf(String threadId) {
    final chain = <MozeBranchNode>[];
    final seen = <String>{};
    var current = byId[threadId];
    while (current != null && seen.add(current.threadId)) {
      chain.add(current);
      final pid = current.originThreadId;
      current = pid != null ? byId[pid] : null;
    }
    return chain.reversed.toList(growable: false);
  }

  /// Sibling branches sharing the same parent thread (or same origin message).
  List<MozeBranchNode> siblingsOf(String threadId) {
    final current = byId[threadId];
    if (current == null || current.originThreadId == null) return const [];
    final parent = byId[current.originThreadId!];
    if (parent == null) return const [];
    return parent.children
        .where((c) => c.threadId != threadId)
        .toList(growable: false);
  }

  /// Whether the branch's source parent thread or origin message is missing.
  bool isOriginMissing(
    String threadId,
    Set<String> visibleMessageIds, {
    String? visibleMessagesThreadId,
  }) {
    final current = byId[threadId];
    if (current == null || !current.isBranch) return false;
    if (!byId.containsKey(current.originThreadId)) return true;
    final matchesOriginThread = visibleMessagesThreadId == null ||
        visibleMessagesThreadId == current.originThreadId;
    if (matchesOriginThread &&
        visibleMessageIds.isNotEmpty &&
        current.originMessageId != null &&
        !visibleMessageIds.contains(current.originMessageId)) {
      return true;
    }
    return false;
  }

  List<MozeBranchNode> search(String query) {
    final q = query.trim().toLowerCase();
    if (q.isEmpty) return flattened;
    return flattened
        .where((n) =>
            n.title.toLowerCase().contains(q) ||
            (n.originPreview?.toLowerCase().contains(q) ?? false))
        .toList(growable: false);
  }
}

class _RawNode {
  const _RawNode({
    required this.threadId,
    required this.title,
    required this.updatedAt,
    required this.busy,
    required this.unread,
    required this.pinned,
    required this.archived,
    this.originThreadId,
    this.originMessageId,
    this.originPreview,
  });

  final String threadId;
  final String title;
  final int updatedAt;
  final bool busy;
  final bool unread;
  final bool pinned;
  final bool archived;
  final String? originThreadId;
  final String? originMessageId;
  final String? originPreview;
}

/// Generates a stable idempotency key for one branch-creation intent so double
/// taps or timeout retries return the exact same branch without creating two.
String mozeNewForkClientRequestId(String threadId, String messageId, int seq) {
  final safeT = threadId.replaceAll(RegExp(r'[^A-Za-z0-9_-]'), '');
  final safeM = messageId.replaceAll(RegExp(r'[^A-Za-z0-9_-]'), '');
  return 'fork_${safeT.isEmpty ? 't' : safeT.substring(0, math.min(12, safeT.length))}_${safeM.isEmpty ? 'm' : safeM.substring(0, math.min(12, safeM.length))}_$seq';
}

String mozeSummarizeKeptExcerpt(String text, {int maxChars = 120}) {
  final compact = text.replaceAll(RegExp(r'\s+'), ' ').trim();
  if (compact.length <= maxChars) return compact;
  return '${compact.substring(0, maxChars - 1)}…';
}
