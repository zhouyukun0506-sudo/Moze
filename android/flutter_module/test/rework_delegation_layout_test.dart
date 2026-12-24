import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:openmausbot_flutter/core/moze_bridge.dart';
import 'package:openmausbot_flutter/features/iui/iui_card.dart';
import 'package:openmausbot_flutter/features/v070/assistant_store_700.dart';
import 'package:openmausbot_flutter/features/v070/delegation_voice_700.dart';
import 'package:openmausbot_flutter/features/v070/v070_delegation.dart';
import 'package:openmausbot_flutter/features/v070/v070_delegation_page.dart';
import 'package:openmausbot_flutter/widgets/moze_theme.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  testWidgets('legacy delegation with null expiresAtMs never displays fabricated createdAt+1d auto-stop promise', (t) async {
    final store = MozeAssistant700Store.shared;
    final ctl = MozeV070DelegationController.shared;
    store.resetForTest();
    ctl.resetForTest();
    addTearDown(() {
      store.resetForTest();
      ctl.resetForTest();
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(mozeFrontendChannel, null);
    });

    final widgetState = <String, Map<String, Object?>>{};
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(mozeFrontendChannel, (call) async {
      final args = call.arguments is Map ? Map<String, Object?>.from(call.arguments as Map) : <String, Object?>{};
      if (call.method == 'getWidgetState') return widgetState['${args['key']}'] ?? <String, Object?>{};
      if (call.method == 'saveWidgetState') {
        widgetState['${args['key']}'] = Map<String, Object?>.from(args['state'] as Map);
        return null;
      }
      if (call.method == 'getComputerConnections') {
        return [
          {'id': 'mac-1', 'label': 'MacBook Pro', 'online': true, 'deviceId': 'dev-1'}
        ];
      }
      if (call.method == 'getActiveWorkspace') return {'mode': 'local', 'id': null, 'workspaceEpoch': 1};
      return null;
    });
    await store.ensureLoaded('local', force: true);
    final created = DateTime.now().subtract(const Duration(days: 3)).millisecondsSinceEpoch;
    final legacy = MozeDelegationPlan(
      id: 'legacy-no-exp',
      workspace: 'local',
      title: '旧版无期限委托',
      initiatorDevice: 'phone',
      createdAtMs: created,
      status: 'ready',
      steps: const [],
      expiresAtMs: null,
    );
    await store.upsertPlan('local', legacy);

    await t.pumpWidget(MaterialApp(
      theme: buildMozeTheme(Brightness.light, amoled: false, platform: TargetPlatform.android),
      home: const MozeV070DelegationPage(workspaceScope: 'local', deviceId: 'mac-1', focusPlanId: 'legacy-no-exp'),
    ));
    for (var i = 0; i < 30; i++) {
      await t.pump(const Duration(milliseconds: 80));
    }
    expect(find.byKey(const ValueKey('v070-delegation-pause')), findsOneWidget, reason: 'plan timeline action buttons must render');
    expect(find.textContaining('Expires at'), findsNothing, reason: 'English locale must also omit fabricated expiry');
    expect(find.textContaining('过期自动停止'), findsNothing,
        reason: 'legacy plan without expiresAtMs must not claim auto-stop deadline');
    expect(find.textContaining('createdAt'), findsNothing);
    expect(takeNoOverflow(t), isTrue);
  });

  testWidgets('email fields have clear vertical spacing and pass 320 large-text dark and macOS wide layout', (t) async {
    addTearDown(t.view.reset);
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(mozeFrontendChannel, (call) async {
      if (call.method == 'getWidgetState') return <String, Object?>{};
      return null;
    });
    addTearDown(() => TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(mozeFrontendChannel, null));
    final variants = [
      ('phone-320-large-dark', 320.0, 1.35, Brightness.dark, TargetPlatform.android),
      ('phone-390-light', 390.0, 1.0, Brightness.light, TargetPlatform.android),
      ('mac-880-wide', 880.0, 1.0, Brightness.light, TargetPlatform.macOS),
      ('mac-1280-wide-dark', 1280.0, 1.0, Brightness.dark, TargetPlatform.macOS),
    ];
    for (final v in variants) {
      t.view.devicePixelRatio = 1.0;
      t.view.physicalSize = Size(v.$2, 2400);
      await t.pumpWidget(MaterialApp(
        locale: const Locale('zh'),
        supportedLocales: const [Locale('en'), Locale('zh')],
        localizationsDelegates: GlobalMaterialLocalizations.delegates,
        theme: buildMozeTheme(v.$4, amoled: false, platform: v.$5),
        home: Scaffold(
          body: MediaQuery(
            data: MediaQueryData(size: Size(v.$2, 2400), textScaler: TextScaler.linear(v.$3)),
            child: SingleChildScrollView(
              child: Padding(
                padding: const EdgeInsets.all(12),
                child: Material(
                  child: FlutterIuiCard(
                    messageId: 'em-${v.$1}',
                    root: const {
                      'kind': 'email-draft',
                      'to': 'client@example.test',
                      'subject': '周五 16:00 会议改期确认',
                      'body': '您好，会议已调整到周五 16:00，更新后的合同请见附件（本机草稿未发送）。',
                      'attachments': [{'name': 'contract-v2.pdf'}],
                    },
                    rev: 0,
                    allowFileActions: false,
                    onPress: (_, __) async {},
                    onPrompt: (_) {},
                  ),
                ),
              ),
            ),
          ),
        ),
      ));
      for (var i = 0; i < 20; i++) {
        await t.pump(const Duration(milliseconds: 50));
      }
      expect(t.takeException(), isNull, reason: 'no overflow at ${v.$1}');
      final fields = find.byType(TextField);
      expect(fields, findsNWidgets(3));
      final r0 = t.getRect(fields.at(0));
      final r1 = t.getRect(fields.at(1));
      final r2 = t.getRect(fields.at(2));
      expect(r1.top - r0.bottom, greaterThanOrEqualTo(8.0),
          reason: '${v.$1}: gap between recipient and subject fields must be >= 8, got ${r1.top - r0.bottom}');
      expect(r2.top - r1.bottom, greaterThanOrEqualTo(4.0),
          reason: '${v.$1}: gap between subject and body fields');
      for (final r in [r0, r1, r2]) {
        expect(r.left, greaterThanOrEqualTo(0.0));
        expect(r.right, lessThanOrEqualTo(v.$2 + 0.5));
      }
    }
  });
}

bool takeNoOverflow(WidgetTester t) => t.takeException() == null;
