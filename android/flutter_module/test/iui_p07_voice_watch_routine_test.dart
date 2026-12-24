import 'package:flutter_test/flutter_test.dart';
import 'package:openmausbot_flutter/features/v070/followup_watch_700.dart';
import 'package:openmausbot_flutter/features/v070/proactive_rules_080.dart';

void main() {
  MozeWatchRule rule({bool paused = false, int stopAt = 2000000000000, int maxN = 5}) =>
      MozeWatchRule(
        id: 'wr1', workspace: 'local', name: '合同目录', sourceKind: 'folder',
        scope: '/shared', condition: 'content_changed', action: 'notify',
        stopAtMs: stopAt, maxNotifications: maxN, paused: paused,
      );

  test('folder watch pause, expiry, permission revoke clearing cache and offline gap recording', () {
    final f = const MozeWatchedFile(path: '/shared/a.txt', name: 'a.txt', modifiedMs: 10, bytes: 3, content: 'abc', version: 'v1');
    // Pause -> zero notifications, unchanged rule.
    final p = mozeCheckFolderWatch(rule: rule(paused: true), files: [f], nowMs: 1000);
    expect(p.notifications, isEmpty);
    expect(p.notes.join(' '), contains('暂停'));

    // Expiry -> zero notifications and stop note.
    final e = mozeCheckFolderWatch(rule: rule(stopAt: 500), files: [f], nowMs: 1000);
    expect(e.notifications, isEmpty);
    expect(e.notes.join(' '), contains('到期'));

    // Offline -> records offlineGaps for catch-up window instead of claiming checked.
    final off = mozeCheckFolderWatch(rule: rule(), files: [f], nowMs: 1000, online: false);
    expect(off.notifications, isEmpty);
    expect(off.nextRule.offlineGaps, isNotEmpty);

    // Revoke permission -> stops preview state and clears snapshot.
    final live = mozeCheckFolderWatch(rule: rule(), files: [f], nowMs: 1000);
    expect(live.nextRule.lastSnapshot, isNotNull);
    final rev = mozeCheckFolderWatch(rule: live.nextRule, files: [f], nowMs: 2000, permissionGranted: false);
    expect(rev.notifications, isEmpty);
    expect(rev.nextRule.lastReason, 'permission_revoked');
    expect(rev.nextRule.lastSnapshot, isNull);
    expect(rev.notes.join(' '), contains('目录权限已撤销'));
  });

  test('bounded proactive rules: two-end dedup, quiet hours defer, daily cap, project exceptions and ignore once', () {
    // Quiet 23:00-07:00 at local 23:30 (UTC+8).
    final nowMs = DateTime.utc(2026, 12, 23, 15, 30).millisecondsSinceEpoch;
    const policy = MozeProactivePolicy(
      quietStartHour: 23, quietEndHour: 7, dailyCap: 2,
      exemptProjectIds: {'p-critical'}, mutedProjectIds: {'p-muted'},
    );
    final candidates = [
      const MozeProactiveCandidate(eventKey: 'ev-1', title: '文件到达', atMs: 1, sourceDevice: 'phone', projectId: 'p-normal', priority: 1),
      const MozeProactiveCandidate(eventKey: 'ev-1', title: '文件到达', atMs: 2, sourceDevice: 'mac', projectId: 'p-normal', priority: 1),
      const MozeProactiveCandidate(eventKey: 'ev-critical', title: '生产异常', atMs: 3, sourceDevice: 'mac', projectId: 'p-critical', priority: 1),
      const MozeProactiveCandidate(eventKey: 'ev-mutedproj', title: '静默项目变更', atMs: 4, sourceDevice: 'mac', projectId: 'p-muted', priority: 2),
      const MozeProactiveCandidate(eventKey: 'ev-ignore', title: '本次忽略项', atMs: 5, sourceDevice: 'mac', projectId: 'p-normal'),
    ];
    final res = selectMozeProactiveAlerts(
      candidates: candidates, policy: policy, nowMs: nowMs, tzOffsetMinutes: 480,
      ignoredOnceKeys: {'ev-ignore'},
    );
    // Quiet hours deferred for non-exempt 'ev-1' (merged once), critical exempt shown immediately.
    expect(res.deferred.keys, contains('ev-1'));
    expect(mozeProactiveMergedSourceDevices(candidates, 'ev-1'), {'phone', 'mac'});
    expect(res.shown.map((e) => e.eventKey).toList(), ['ev-critical']);
    expect(res.suppressedReasons['ev-mutedproj'], contains('静默的项目例外'));
    expect(res.suppressedReasons['ev-ignore'], contains('仅忽略这一次'));
    final deferredLocalHour = DateTime.fromMillisecondsSinceEpoch(res.deferred['ev-1']! + 480 * 60000, isUtc: true).hour;
    expect(deferredLocalHour, 7);

    // Daytime daily cap 2 (already shown 1 today) -> only 1 more non-exempt shown, excess suppressed.
    final noonMs = DateTime.utc(2026, 12, 23, 4, 0).millisecondsSinceEpoch; // 12:00 local
    final capRes = selectMozeProactiveAlerts(
      candidates: candidates.where((c) => c.projectId == 'p-normal').toList() +
          const [
            MozeProactiveCandidate(eventKey: 'ev-n2', title: 'N2', atMs: 10, sourceDevice: 'mac', projectId: 'p-normal'),
            MozeProactiveCandidate(eventKey: 'ev-n3', title: 'N3', atMs: 11, sourceDevice: 'mac', projectId: 'p-normal'),
          ],
      policy: policy, nowMs: noonMs, tzOffsetMinutes: 480, alreadyShownTodayCount: 1,
    );
    expect(capRes.shown.length, 1, reason: 'dailyCap=2 minus alreadyShown=1 allows 1 new non-exempt alert');
    expect(capRes.suppressedReasons.values.where((r) => r.contains('每日主动提醒上限')).length, greaterThanOrEqualTo(1));
  });
}
