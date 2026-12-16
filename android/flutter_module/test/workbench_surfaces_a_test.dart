import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:openmausbot_flutter/usage_traces_page.dart';
import 'package:openmausbot_flutter/vps_sites_page.dart';
import 'package:openmausbot_flutter/webhook_tasks_page.dart';

const _bridge = MethodChannel('com.openmausbot.android/frontend');
const _boards = MethodChannel('com.openmausbot.android/moze-board');

Future<void> _present(WidgetTester t, Widget page) async {
  t.view.devicePixelRatio = 1;
  t.view.physicalSize = const Size(320, 720);
  addTearDown(t.view.resetDevicePixelRatio);
  addTearDown(t.view.resetPhysicalSize);
  await t.pumpWidget(MaterialApp(
    theme: ThemeData.dark(),
    builder: (context, child) => MediaQuery(
      data: MediaQuery.of(context).copyWith(
        textScaler: const TextScaler.linear(2),
        disableAnimations: true,
      ),
      child: child!,
    ),
    home: page,
  ));
  await t.pumpAndSettle();
}

void main() {
  testWidgets('320dp / 200%: run range, source row, details, no export',
      (t) async {
    final messenger = t.binding.defaultBinaryMessenger;
    final calls = <MethodCall>[];
    const run = {
      'id': 'trace-a',
      'startedAt': 1500000000000,
      'title': 'Sample run',
      'tokens': 52000,
      'durationMs': 234099,
    };
    messenger.setMockMethodCallHandler(_bridge, (call) async {
      calls.add(call);
      return switch (call.method) {
        'getUsageTraces' => {
            'roots': [run],
            'totals': run
          },
        'getUsageTraceDetail' => {
            'root': run,
            'turns': [
              {'botName': 'Local demo', 'durationMs': 234099, 'tokens': 52000},
            ],
          },
        _ => throw StateError(call.method),
      };
    });
    addTearDown(() => messenger.setMockMethodCallHandler(_bridge, null));
    await _present(t, const UsageTracesPage());
    final earlier = find.text('Last 7 days');
    await t.ensureVisible(earlier);
    await t.pumpAndSettle();
    await t.tap(earlier);
    await t.pumpAndSettle();
    expect(calls.map((c) => c.arguments['days']), [30, 7]);
    await t.scrollUntilVisible(find.text('Sample run'), 260,
        scrollable: find.byType(Scrollable).first);
    await t.pumpAndSettle();
    await t.tap(find.text('Sample run'));
    await t.pumpAndSettle();
    expect(find.byKey(const ValueKey('usage-trace-detail')), findsOneWidget);
    expect(calls.last.method, 'getUsageTraceDetail');
    expect(calls.last.arguments, {'id': 'trace-a', 'at': 1500000000000});
    expect(t.takeException(), isNull);
  });

  testWidgets('320dp / 200%: webhook form adapts without saving a trigger',
      (t) async {
    final messenger = t.binding.defaultBinaryMessenger;
    final calls = <String>[];
    messenger.setMockMethodCallHandler(_bridge, (call) async {
      calls.add(call.method);
      return {
        'ingress': {'available': false},
        'webhooks': [
          {'id': 'fixture', 'enabled': true, 'name': 'Run report'},
        ],
      };
    });
    addTearDown(() => messenger.setMockMethodCallHandler(_bridge, null));
    await _present(
        t,
        WebhookTasksPage(
          bots: const [
            {'id': 'demo', 'name': 'Local demo'}
          ],
          onOpenThread: (_, __) async {},
        ));
    await t.tap(find.byTooltip('Add trigger'));
    await t.pumpAndSettle();
    final field = find.text('Payload field');
    final value = find.text('Must equal');
    expect(t.getTopLeft(field).dy, lessThan(t.getTopLeft(value).dy));
    expect(calls, ['getWebhooks']);
    expect(t.takeException(), isNull);
  });

  testWidgets(
      '320dp / 200%: long runtime name and quotas wrap, logs still reachable',
      (t) async {
    final messenger = t.binding.defaultBinaryMessenger;
    messenger.setMockMethodCallHandler(
        _bridge, (call) async => <String, Object?>{});
    messenger.setMockMethodCallHandler(_boards, (call) async {
      return switch (call.method) {
        'vpsConfig' => {
            'config': {'configured': true, 'label': 'Demo environment'}
          },
        'vpsOverview' => {
            'host': {'memTotalMb': 12345678, 'memUsedMb': 1234567},
            'sites': [
              {
                'slug': 'demo',
                'title': 'Demo project',
                'status': 'running',
                'type': 'dynamic',
                'runtime': 'Long runtime name for testing'
              },
            ],
          },
        'vpsSiteLogs' => {'logs': 'sample log output'},
        _ => throw StateError(call.method),
      };
    });
    addTearDown(() {
      messenger.setMockMethodCallHandler(_boards, null);
      messenger.setMockMethodCallHandler(_bridge, null);
    });
    await _present(t, const VpsSitesPage());
    await t.scrollUntilVisible(find.text('Logs'), 240,
        scrollable: find.byType(Scrollable).first);
    await t.pumpAndSettle();
    await t.tap(find.text('Logs'));
    await t.pumpAndSettle();
    expect(find.textContaining('sample log output'), findsOneWidget);
    expect(t.takeException(), isNull);
  });
}
