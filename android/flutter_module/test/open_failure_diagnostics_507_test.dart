import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:openmausbot_flutter/main.dart' show HelpAboutPage;
import 'package:openmausbot_flutter/widgets/moze_diagnostics_preview.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  const channel = MethodChannel('com.openmausbot.android/frontend');
  final messenger =
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
  const platform = SystemChannels.platform;

  tearDown(() {
    messenger.setMockMethodCallHandler(channel, null);
    messenger.setMockMethodCallHandler(platform, null);
  });

  test('trace records only typed stages and finds the first incomplete step',
      () {
    var tick = 0;
    final trace = MozeOpenTrace(
      clock: () => DateTime.fromMillisecondsSinceEpoch(1800000000000 + tick++),
    );
    expect(trace.report, isNull);
    trace.begin(MozeOpenSource.notification);
    expect(trace.report, isNull, reason: 'a fresh attempt has no outcome yet');
    trace.complete(MozeOpenStage.notification);
    trace.fail(MozeOpenStage.workspace, MozeOpenIssue.workspaceOffline);
    final report = trace.report!;
    expect(report.primaryIncomplete, MozeOpenStage.workspace);
    expect(report.entry, MozeOpenEntry.workspaceSwitch);
    expect(report.record(MozeOpenStage.notification).outcome,
        MozeOpenStageOutcome.completed);
    expect(report.record(MozeOpenStage.authorization).outcome,
        MozeOpenStageOutcome.notStarted);

    final map = report.toRedactedMap();
    expect(map['source'], 'notification');
    expect((map['workspace'] as Map)['issue'], 'workspaceOffline');
    for (final value in map.values) {
      if (value is Map) {
        expect(value.keys.toSet(), {'outcome', 'issue'});
      }
    }

    trace.begin(MozeOpenSource.history);
    trace.complete(MozeOpenStage.notification);
    trace.complete(MozeOpenStage.workspace);
    trace.complete(MozeOpenStage.authorization);
    trace.fail(MozeOpenStage.history, MozeOpenIssue.historyRunMissing);
    expect(trace.report!.primaryIncomplete, MozeOpenStage.history);
    expect(trace.report!.entry, MozeOpenEntry.attention);

    trace.begin(MozeOpenSource.deepLink);
    trace.complete(MozeOpenStage.notification);
    trace.skip(MozeOpenStage.workspace);
    trace.fail(MozeOpenStage.fileVerify, MozeOpenIssue.fileOffline);
    expect(trace.report!.primaryIncomplete, MozeOpenStage.fileVerify);
    expect(trace.report!.entry, MozeOpenEntry.handoffHistory);

    trace.begin(MozeOpenSource.attention);
    trace.complete(MozeOpenStage.notification);
    trace.finish();
    expect(trace.report!.hasIncomplete, isFalse,
        reason: 'untouched stages are not needed after a settled open');
    expect(trace.report!.record(MozeOpenStage.workspace).outcome,
        MozeOpenStageOutcome.skipped);

    trace.begin(MozeOpenSource.fileAction);
    trace.fail(MozeOpenStage.fileVerify, MozeOpenIssue.workspaceOffline);
    expect(trace.report!.record(MozeOpenStage.fileVerify).issue,
        MozeOpenIssue.unknown,
        reason: 'an issue from another stage is never attributed to this one');
  });

  test('copy vocabulary contains only fixed bilingual labels', () {
    final trace = MozeOpenTrace();
    trace.begin(MozeOpenSource.notification);
    trace.complete(MozeOpenStage.notification);
    trace.fail(MozeOpenStage.authorization, MozeOpenIssue.authorizationRevoked);
    final report = trace.report!;
    final copy = MozeOpenFailureCopy(report);
    final en = copy.lines((english, chinese) => english);
    final zh = copy.lines((english, chinese) => chinese);
    expect(en, contains('Notification: Completed'));
    expect(en, contains('Access: Not finished'));
    expect(en, contains('access was revoked'));
    expect(en, contains('Next step: Devices and access'));
    expect(zh, contains('通知: 已完成'));
    expect(zh, contains('授权: 未完成'));
    expect(zh, contains('授权已在另一端被撤销'));
    expect(zh, contains('下一步: 设备与授权'));
  });

  Future<void> mockAbout(WidgetTester tester) async {
    messenger.setMockMethodCallHandler(channel, (call) async {
      if (call.method == 'getAboutInfo') {
        return <String, Object?>{
          'appVersion': '0.5.7',
          'versionCode': 507,
          'android': '16',
          'sdk': '36',
          'serverVersion': '0.1.184',
          'harnessPhase': 'READY',
        };
      }
      if (call.method == 'getDiagnosticsPreview') {
        return <String, Object?>{
          'appVersion': '0.5.7',
          'buildNumber': 507,
          'platform': 'android',
          'osVersion': '16',
          'sdk': '36',
          'clientType': 'daily',
          'serviceStatus': 'connected',
          'serverVersion': '0.1.184',
        };
      }
      return null;
    });
  }

  testWidgets('diagnostics page explains the failed stage and offers its entry',
      (tester) async {
    tester.view.physicalSize = const Size(420, 1400);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    final clipboard = <String>[];
    messenger.setMockMethodCallHandler(platform, (call) async {
      if (call.method == 'Clipboard.setData') {
        clipboard.add((call.arguments as Map)['text'] as String);
      }
      return null;
    });
    await mockAbout(tester);
    final trace = MozeOpenTrace()
      ..begin(MozeOpenSource.notification)
      ..complete(MozeOpenStage.notification)
      ..fail(MozeOpenStage.workspace, MozeOpenIssue.workspaceOffline);
    var opened = 0;
    await tester.pumpWidget(MaterialApp(
      home: HelpAboutPage(
        openTrace: trace,
        onOpenWorkspaceSwitch: () => opened++,
      ),
    ));
    await tester.pumpAndSettle();

    final card = find.byKey(const ValueKey('open-failure-card'));
    await tester.scrollUntilVisible(card, 200,
        scrollable: find.byType(Scrollable).first);
    await tester.pumpAndSettle();
    expect(card, findsOneWidget);
    expect(
      tester
          .widget<Text>(
              find.byKey(const ValueKey('open-failure-stage-notification')))
          .data,
      'Notification · Completed',
    );
    expect(
      tester
          .widget<Text>(
              find.byKey(const ValueKey('open-failure-stage-workspace')))
          .data,
      contains('Workspace · Not finished'),
    );
    expect(
      tester
          .widget<Text>(find.byKey(const ValueKey('open-failure-reason')))
          .data,
      contains('the target device is offline'),
    );
    expect(clipboard, isEmpty);
    final preview = tester.widget<SelectableText>(
        find.byKey(const ValueKey('open-failure-preview')));
    expect(preview.data, contains('Why this open did not finish'));
    expect(preview.data, contains('Workspace: Not finished'));
    expect(preview.data, contains('Next step: Switch workspace'));

    final entry = find.byKey(const ValueKey('open-failure-entry'));
    await tester.scrollUntilVisible(entry, 120,
        scrollable: find.byType(Scrollable).first);
    await tester.tap(entry);
    await tester.pumpAndSettle();
    expect(opened, 1);
    expect(clipboard, isEmpty);

    final copy = find.byKey(const ValueKey('open-failure-copy'));
    await tester.scrollUntilVisible(copy, 120,
        scrollable: find.byType(Scrollable).first);
    await tester.tap(copy);
    await tester.pumpAndSettle();
    expect(clipboard, hasLength(1));
    expect(clipboard.single, contains('Workspace: Not finished'));
    expect(clipboard.single, contains('Switch workspace'));
  });

  testWidgets('diagnostics page shows empty and completed states honestly',
      (tester) async {
    tester.view.physicalSize = const Size(420, 1400);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    await mockAbout(tester);
    final empty = MozeOpenTrace();
    await tester.pumpWidget(MaterialApp(
      home: HelpAboutPage(openTrace: empty),
    ));
    await tester.pumpAndSettle();
    final card = find.byKey(const ValueKey('open-failure-card'));
    await tester.scrollUntilVisible(card, 200,
        scrollable: find.byType(Scrollable).first);
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('open-failure-empty')), findsOneWidget);
    expect(find.byKey(const ValueKey('open-failure-entry')), findsNothing);

    final done = MozeOpenTrace()
      ..begin(MozeOpenSource.attention)
      ..complete(MozeOpenStage.notification)
      ..skip(MozeOpenStage.workspace)
      ..skip(MozeOpenStage.authorization)
      ..complete(MozeOpenStage.history)
      ..skip(MozeOpenStage.fileVerify);
    await tester.pumpWidget(MaterialApp(
      home: HelpAboutPage(openTrace: done),
    ));
    await tester.pumpAndSettle();
    await tester.scrollUntilVisible(card, 200,
        scrollable: find.byType(Scrollable).first);
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('open-failure-ok')), findsOneWidget);
    expect(find.byKey(const ValueKey('open-failure-entry')), findsNothing);
  });
}
