/// Pure comparison between two task runs using only structured, server-derived
/// run records. No model calls, no extra requests, no guessed identities.
library;

enum MozeRunDeltaIssue {
  none,
  sameRun,
  missingIdentity,
  notTerminal,
  missingTime,
  unclearOrder,
  overlapping,
}

class MozeRunDelta {
  const MozeRunDelta({
    required this.verifiable,
    required this.issue,
    required this.earlierStatus,
    required this.laterStatus,
    required this.earlierArtifactCount,
    required this.laterArtifactCount,
    this.newlySucceeded = const [],
    this.stillFailed = const [],
    this.newlyFailed = const [],
    this.newArtifacts = const [],
    this.rewrittenArtifacts = const [],
  });

  final bool verifiable;
  final MozeRunDeltaIssue issue;
  final String? earlierStatus;
  final String? laterStatus;
  final int earlierArtifactCount;
  final int laterArtifactCount;
  final List<String> newlySucceeded;
  final List<String> stillFailed;
  final List<String> newlyFailed;
  final List<String> newArtifacts;
  final List<String> rewrittenArtifacts;

  bool get hasChanges =>
      newlySucceeded.isNotEmpty ||
      stillFailed.isNotEmpty ||
      newlyFailed.isNotEmpty ||
      newArtifacts.isNotEmpty ||
      rewrittenArtifacts.isNotEmpty;
}

const _terminalStatuses = {'done', 'failed', 'stopped', 'interrupted'};

List<Map<String, Object?>> _maps(Object? value) => value is List
    ? value
        .whereType<Map>()
        .map((row) => Map<String, Object?>.from(row))
        .toList(growable: false)
    : const [];

int? _time(Object? value) {
  if (value is int && value > 0 && value < 8640000000000000) return value;
  if (value is num) {
    final rounded = value.round();
    if (rounded > 0 && rounded < 8640000000000000) return rounded;
  }
  return null;
}

String _cleanLabel(Object? value) =>
    '${value ?? ''}'.replaceAll(RegExp(r'\s+'), ' ').trim();

class _RunFacts {
  _RunFacts(Map<String, Object?> run)
      : status = run['status'] is String ? run['status'] as String : null,
        startedAt = _time(run['startedAt']),
        endedAt = _time(run['endedAt']),
        steps = _maps(run['steps']),
        artifacts = _maps(run['artifacts']);

  final String? status;
  final int? startedAt;
  final int? endedAt;
  final List<Map<String, Object?>> steps;
  final List<Map<String, Object?>> artifacts;
}

MozeRunDelta _unverifiable(
  MozeRunDeltaIssue issue,
  _RunFacts earlier,
  _RunFacts later,
) =>
    MozeRunDelta(
      verifiable: false,
      issue: issue,
      earlierStatus: earlier.status,
      laterStatus: later.status,
      earlierArtifactCount: earlier.artifacts.length,
      laterArtifactCount: later.artifacts.length,
    );

/// Compare [earlier] to [later]. The relation is only considered verifiable
/// when both runs are distinct, terminal and have non-overlapping timestamps
/// in the same conversation order supplied by the caller.
MozeRunDelta mozeCompareRuns(
  Map<String, Object?> earlier,
  Map<String, Object?> later,
) {
  final a = _RunFacts(earlier);
  final b = _RunFacts(later);
  final aid = earlier['id'];
  final bid = later['id'];
  if (aid is! String || bid is! String || aid.isEmpty || bid.isEmpty) {
    return _unverifiable(MozeRunDeltaIssue.missingIdentity, a, b);
  }
  if (aid == bid) return _unverifiable(MozeRunDeltaIssue.sameRun, a, b);
  if (!_terminalStatuses.contains(a.status) ||
      !_terminalStatuses.contains(b.status)) {
    return _unverifiable(MozeRunDeltaIssue.notTerminal, a, b);
  }
  if (a.startedAt == null ||
      a.endedAt == null ||
      b.startedAt == null ||
      b.endedAt == null) {
    return _unverifiable(MozeRunDeltaIssue.missingTime, a, b);
  }
  if (a.startedAt! >= b.startedAt! || a.endedAt! > b.endedAt!) {
    return _unverifiable(MozeRunDeltaIssue.unclearOrder, a, b);
  }
  if (a.endedAt! > b.startedAt!) {
    return _unverifiable(MozeRunDeltaIssue.overlapping, a, b);
  }

  List<String> stepLabels(List<Map<String, Object?>> steps, String state) {
    final out = <String>[];
    final seen = <String>{};
    for (final step in steps) {
      if (step['state'] != state) continue;
      final label = _cleanLabel(step['label']);
      if (label.isNotEmpty && seen.add(label)) out.add(label);
    }
    return out;
  }

  final aOk = stepLabels(a.steps, 'ok').toSet();
  final aBad = stepLabels(a.steps, 'failed').toSet();
  final bOk = stepLabels(b.steps, 'ok');
  final bBad = stepLabels(b.steps, 'failed');
  final newlySucceeded = [
    for (final label in bOk)
      if (!aOk.contains(label)) label
  ];
  final stillFailed = [
    for (final label in bBad)
      if (aBad.contains(label)) label
  ];
  final newlyFailed = [
    for (final label in bBad)
      if (!aBad.contains(label)) label
  ];

  String artifactKey(Map<String, Object?> artifact) =>
      '${_cleanLabel(artifact['kind'])}|${_cleanLabel(artifact['name'])}';
  String artifactId(Map<String, Object?> artifact) {
    final id = artifact['id'];
    final msg = artifact['messageId'];
    return '${id ?? ''}|${msg ?? ''}|${artifact['ordinal'] ?? ''}';
  }

  final earlierArtifacts = <String, Set<String>>{};
  for (final artifact in a.artifacts) {
    earlierArtifacts.putIfAbsent(artifactKey(artifact), () => <String>{}).add(
          artifactId(artifact),
        );
  }
  final newArtifacts = <String>[];
  final rewritten = <String>[];
  final seenNew = <String>{};
  final seenRewritten = <String>{};
  for (final artifact in b.artifacts) {
    final key = artifactKey(artifact);
    final name = _cleanLabel(artifact['name']);
    if (name.isEmpty) continue;
    final before = earlierArtifacts[key];
    if (before == null) {
      if (seenNew.add(key)) newArtifacts.add(name);
    } else if (!before.contains(artifactId(artifact))) {
      // Same file name regenerated by a later run: never confused with the
      // earlier run's artifact, and never reported as a brand-new name.
      if (seenRewritten.add(key)) rewritten.add(name);
    }
  }

  return MozeRunDelta(
    verifiable: true,
    issue: MozeRunDeltaIssue.none,
    earlierStatus: a.status,
    laterStatus: b.status,
    earlierArtifactCount: a.artifacts.length,
    laterArtifactCount: b.artifacts.length,
    newlySucceeded: List.unmodifiable(newlySucceeded),
    stillFailed: List.unmodifiable(stillFailed),
    newlyFailed: List.unmodifiable(newlyFailed),
    newArtifacts: List.unmodifiable(newArtifacts),
    rewrittenArtifacts: List.unmodifiable(rewritten),
  );
}
