import 'package:flutter_test/flutter_test.dart';
import 'package:openmausbot_flutter/run_delta.dart';

void main() {
  Map<String, Object?> run({
    required String id,
    required String status,
    Object? startedAt = 1000,
    Object? endedAt = 1900,
    List<Map<String, Object?>> steps = const [],
    List<Map<String, Object?>> artifacts = const [],
  }) =>
      <String, Object?>{
        'id': id,
        'status': status,
        if (startedAt != null) 'startedAt': startedAt,
        if (endedAt != null) 'endedAt': endedAt,
        'steps': steps,
        'artifacts': artifacts,
      };

  Map<String, Object?> step(String label, String state) =>
      {'label': label, 'state': state};

  Map<String, Object?> artifact(String id, String name, String kind) => {
        'id': id,
        'messageId': 'm-$id',
        'ordinal': 0,
        'name': name,
        'kind': kind
      };

  test('computes newly succeeded, still failed and artifact differences', () {
    final earlier = run(
      id: 'run-a',
      status: 'failed',
      startedAt: 1000,
      endedAt: 1900,
      steps: [
        step('Search files', 'failed'),
        step('Read config', 'ok'),
        step('Write report', 'failed'),
      ],
      artifacts: [
        artifact('a1', 'report.md', 'file'),
        artifact('a2', 'old.txt', 'file'),
      ],
    );
    final later = run(
      id: 'run-b',
      status: 'failed',
      startedAt: 2000,
      endedAt: 2900,
      steps: [
        step('Search files', 'ok'),
        step('Read config', 'ok'),
        step('Write report', 'failed'),
        step('Render page', 'failed'),
      ],
      artifacts: [
        artifact('b1', 'report.md', 'file'),
        artifact('b2', 'new.png', 'image'),
      ],
    );
    final delta = mozeCompareRuns(earlier, later);
    expect(delta.verifiable, isTrue);
    expect(delta.issue, MozeRunDeltaIssue.none);
    expect(delta.newlySucceeded, ['Search files']);
    expect(delta.stillFailed, ['Write report']);
    expect(delta.newlyFailed, ['Render page']);
    expect(delta.newArtifacts, ['new.png']);
    expect(delta.rewrittenArtifacts, ['report.md']);
    expect(delta.earlierStatus, 'failed');
    expect(delta.laterStatus, 'failed');
    expect(delta.earlierArtifactCount, 2);
    expect(delta.laterArtifactCount, 2);
  });

  test('a successful retry reports changed steps without losing artifacts', () {
    final earlier = run(
      id: 'run-a',
      status: 'failed',
      steps: [step('Run checks', 'failed'), step('Read code', 'ok')],
    );
    final later = run(
      id: 'run-b',
      status: 'done',
      startedAt: 2000,
      endedAt: 2800,
      steps: [
        step('Run checks', 'ok'),
        step('Read code', 'ok'),
        step('Write patch', 'ok'),
      ],
      artifacts: [artifact('b1', 'patch.diff', 'file')],
    );
    final delta = mozeCompareRuns(earlier, later);
    expect(delta.verifiable, isTrue);
    expect(delta.newlySucceeded, ['Run checks', 'Write patch']);
    expect(delta.stillFailed, isEmpty);
    expect(delta.newArtifacts, ['patch.diff']);
  });

  test('unverifiable relations expose only each run facts', () {
    final base = run(id: 'a', status: 'done');
    expect(mozeCompareRuns(base, base).issue, MozeRunDeltaIssue.sameRun);

    final live = run(id: 'b', status: 'running');
    expect(
      mozeCompareRuns(base, live).issue,
      MozeRunDeltaIssue.notTerminal,
    );

    final noTime = run(id: 'b', status: 'done', startedAt: null, endedAt: null);
    final missing = mozeCompareRuns(base, noTime);
    expect(missing.verifiable, isFalse);
    expect(missing.issue, MozeRunDeltaIssue.missingTime);
    expect(missing.earlierStatus, 'done');
    expect(missing.laterStatus, 'done');
    expect(missing.newlySucceeded, isEmpty);
    expect(missing.newArtifacts, isEmpty);

    final reversed = run(id: 'b', status: 'done', startedAt: 500, endedAt: 900);
    expect(
        mozeCompareRuns(base, reversed).issue, MozeRunDeltaIssue.unclearOrder);

    final overlapping =
        run(id: 'b', status: 'done', startedAt: 1500, endedAt: 2500);
    expect(mozeCompareRuns(base, overlapping).issue,
        MozeRunDeltaIssue.overlapping);

    final noId = <String, Object?>{...base, 'id': ''};
    expect(
        mozeCompareRuns(noId, base).issue, MozeRunDeltaIssue.missingIdentity);
  });
}
