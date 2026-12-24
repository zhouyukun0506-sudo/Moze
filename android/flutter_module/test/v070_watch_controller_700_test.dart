import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:openmausbot_flutter/core/moze_bridge.dart';
import 'package:openmausbot_flutter/features/v070/v070.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  final messenger =
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;

  final store = MozeAssistant700Store.shared;
  final watch = MozeV070WatchController.shared;

  late Map<String, Object?> widgetState;
  late List<Map<String, Object?>> runs;
  late List<Map<String, Object?>> inboxNeedsYou;
  late Map<String, Object?> folderSnapshot;
  late int reminderSyncCalls;

  Future<void> waitUntil(
    bool Function() condition, {
    Duration timeout = const Duration(seconds: 3),
  }) async {
    final end = DateTime.now().add(timeout);
    while (!condition()) {
      if (DateTime.now().isAfter(end)) {
        fail('condition not met within $timeout');
      }
      await Future<void>.delayed(const Duration(milliseconds: 20));
    }
  }

  MozeWatchRule rule({
    required String id,
    required String sourceKind,
    required String scope,
    required String condition,
    String action = 'notify',
  }) =>
      MozeWatchRule(
        id: id,
        workspace: 'local',
        name: '测试规则 $id',
        sourceKind: sourceKind,
        scope: scope,
        condition: condition,
        action: action,
        stopAtMs: DateTime.now().millisecondsSinceEpoch + 3600000,
        maxNotifications: 5,
        debounceMs: 0,
        createdAtMs: DateTime.now().millisecondsSinceEpoch,
      );

  setUp(() async {
    widgetState = <String, Object?>{};
    runs = [
      <String, Object?>{'id': 'run1', 'status': 'running', 'output': ''},
    ];
    inboxNeedsYou = <Map<String, Object?>>[];
    folderSnapshot = <String, Object?>{
      'ok': true,
      'granted': true,
      'files': []
    };
    reminderSyncCalls = 0;

    messenger.setMockMethodCallHandler(mozeFrontendChannel, (call) async {
      switch (call.method) {
        case 'getWidgetState':
          return widgetState['${(call.arguments as Map)['key']}'];
        case 'saveWidgetState':
          final args = Map<String, Object?>.from(call.arguments as Map);
          widgetState['${args['key']}'] =
              Map<String, Object?>.from(args['state'] as Map);
          return null;
        case 'getSurfaceSnapshot':
          final surface = '${(call.arguments as Map)['surface']}';
          if (surface == 'routines') {
            return {
              'routines': <Map<String, Object?>>[],
              'runs': [
                for (final row in runs) Map<String, Object?>.from(row),
              ],
            };
          }
          if (surface == 'inbox') {
            return {
              'needsYou': [
                for (final row in inboxNeedsYou) Map<String, Object?>.from(row),
              ],
            };
          }
          return <String, Object?>{};
        case 'v070WatchSnapshot':
          return Map<String, Object?>.from(folderSnapshot);
        case 'v070SyncReminders':
          reminderSyncCalls++;
          return {
            'ok': true,
            'granted': true,
            'scheduled': (call.arguments as Map)['items'] is List
                ? ((call.arguments as Map)['items'] as List).length
                : 0,
          };
        default:
          return null;
      }
    });

    store.resetForTest();
    await store.ensureLoaded('local');
    watch.resetForTest();
    await MozeV070Native.disposeForTest();
    watch.onRemindersChanged = (ws) async {
      await MozeV070AssistantCenter.shared.syncReminders(ws);
    };
    watch.init();
  });

  tearDown(() async {
    MozeV070AssistantCenter.shared.cancelPendingReminderSync();
    watch.onRemindersChanged = null;
    watch.resetForTest();
    await MozeV070Native.disposeForTest();
    store.resetForTest();
    messenger.setMockMethodCallHandler(mozeFrontendChannel, null);
  });

  test('real task output events wake rules and persist the delivered alert',
      () async {
    final initial = rule(
      id: 'result',
      sourceKind: 'task_event',
      scope: 'routines',
      condition: 'result_arrived',
    );
    await store.upsertRule('local', initial);
    final baseline = await watch.checkRule(
      'local',
      initial,
      dryRun: false,
      establishBaseline: true,
    );
    expect(baseline, isNotNull);
    expect(store.alertsFor('local'), isEmpty);

    runs[0] = {
      'id': 'run1',
      'status': 'running',
      'output': '会前清单已生成',
      'finishedAt': DateTime.now().millisecondsSinceEpoch,
    };
    // This is the real product notification path used by the assistant center
    // when task/run sources refresh.
    watch.notifyTaskSourcesChanged('local');
    await waitUntil(() => store.rulesFor('local').single.notifyCount == 1);
    await waitUntil(() => reminderSyncCalls == 1);

    final alerts = store.alertsFor('local');
    expect(alerts.length, 1);
    expect(alerts.single['targetKind'], 'watch');
    expect('${alerts.single['body']}', contains('会前清单已生成'));
    expect(store.rulesFor('local').single.lastReason, isNot('no_change'));
    final persisted = widgetState[MozeAssistant700Store.storageKey('local')]
        as Map<String, Object?>;
    expect((persisted['alerts'] as List).length, 1);
  });

  test('rule-created todos are fenced from retriggering the same task rule',
      () async {
    await store.upsertTodo(
      'local',
      MozeLocalTodo(
        id: 'seed_todo',
        workspace: 'local',
        title: '准备材料',
        createdAtMs: 1,
        dueAtMs: 1200000,
      ),
    );
    final initial = rule(
      id: 'todo_rule',
      sourceKind: 'task_event',
      scope: 'schedules',
      condition: 'any_change',
      action: 'create_todo',
    );
    await store.upsertRule('local', initial);
    await watch.checkRule(
      'local',
      initial,
      dryRun: false,
      establishBaseline: true,
    );

    await store.upsertTodo(
      'local',
      MozeLocalTodo(
        id: 'seed_todo',
        workspace: 'local',
        title: '准备全部材料',
        createdAtMs: 1,
        dueAtMs: 1600000,
      ),
    );
    watch.notifyLocalEventsChanged('local');
    await waitUntil(
      () => store.todosFor('local').any((t) => t.id.startsWith('todo_watch_')),
    );
    final firstCheckAt = watch.lastCheckFor('todo_rule')!.atMs;
    final revisions = store.revisionFor('local');
    final todoCount = store.todosFor('local').length;

    // The store notification caused by the rule's own todo write must not run
    // the rule again or produce a second todo.
    watch.notifyLocalEventsChanged('local');
    await Future<void>.delayed(const Duration(milliseconds: 520));
    expect(watch.lastCheckFor('todo_rule')!.atMs, firstCheckAt);
    expect(store.revisionFor('local'), revisions);
    expect(store.todosFor('local').length, todoCount);
    expect(
      store
          .todosFor('local')
          .where((t) => t.id.startsWith('todo_watch_'))
          .length,
      1,
    );
  });

  test('permission revocation removes pending watch alerts and resyncs',
      () async {
    folderSnapshot = {
      'ok': true,
      'granted': true,
      'files': [
        {
          'relativePath': 'quote.csv',
          'name': 'quote.csv',
          'modifiedMs': 1,
          'bytes': 10,
          'content': 'price,120',
          'version': 'v1',
        }
      ],
    };
    final initial = rule(
      id: 'folder_rule',
      sourceKind: 'folder',
      scope: 'grant-test',
      condition: 'content_changed',
    );
    await store.upsertRule('local', initial);
    await watch.checkRule(
      'local',
      initial,
      dryRun: false,
      establishBaseline: true,
    );
    folderSnapshot = {
      'ok': true,
      'granted': true,
      'files': [
        {
          'relativePath': 'quote.csv',
          'name': 'quote.csv',
          'modifiedMs': 2,
          'bytes': 10,
          'content': 'price,135',
          'version': 'v2',
        }
      ],
    };
    await watch.checkRule('local', initial, dryRun: false);
    expect(store.alertsFor('local').length, 1);
    final beforeRevoke = reminderSyncCalls;

    folderSnapshot = {
      'ok': false,
      'granted': false,
      'code': 'permission_revoked',
      'error': '目录权限已撤销',
    };
    final current = store.rulesFor('local').single;
    final revoked = await watch.checkRule('local', current, dryRun: false);
    expect(revoked, isNotNull);
    expect(store.alertsFor('local'), isEmpty);
    expect(store.rulesFor('local').single.lastReason, 'permission_revoked');
    expect(reminderSyncCalls, greaterThan(beforeRevoke));
  });
}
