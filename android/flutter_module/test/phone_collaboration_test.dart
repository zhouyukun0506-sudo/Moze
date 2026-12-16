import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:openmausbot_flutter/core/moze_bridge.dart';
import 'package:openmausbot_flutter/widgets/phone_collaboration.dart';

const mac = <String, Object?>{
  'id': 'mac-A',
  'deviceId': 'phone-B',
  'pairedAt': 41,
  'label': 'Studio Mac',
};

class _Rig {
  _Rig(this.t) {
    t.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    final messenger = t.binding.defaultBinaryMessenger;
    messenger.setMockMethodCallHandler(mozeFrontendChannel, reply);
    addTearDown(() {
      messenger.setMockMethodCallHandler(mozeFrontendChannel, null);
      t.view.resetPhysicalSize();
      t.view.resetDevicePixelRatio();
    });
  }
  final WidgetTester t;
  bool enabled = false, paused = false, notification = false, wrong = false;
  bool manualPaused = false;
  List<String> scopes = ['chat'];
  final calls = <MethodCall>[];
  final end =
      DateTime.now().add(const Duration(hours: 1)).millisecondsSinceEpoch;
  Future<Object?> reply(MethodCall call) async {
    calls.add(call);
    final a = call.arguments as Map;
    switch (call.method) {
      case 'getPhoneCollaboration':
        break;
      case 'setPhoneCollaboration':
        if (notification) {
          throw PlatformException(code: 'phone_grant_notification');
        }
        enabled = a['enabled'] == true;
        if (enabled) {
          scopes = (a['scopes'] as List).cast<String>();
        }
        paused = false;
      case 'resumePhoneCollaboration':
        if (a['manualOnly'] == true) {
          manualPaused = false;
        } else {
          paused = false;
        }
      case 'pausePhoneCollaboration':
        paused = true;
      default:
        throw StateError(call.method);
    }
    return {
      'manualPaused': manualPaused,
      'enabled': enabled,
      'paused': paused,
      'running': enabled && !paused,
      'online': false,
      'expiresAt': enabled ? end : 0,
      'scopes': enabled ? scopes : <String>[],
      'peerId': wrong ? 'unexpected' : a['id']
    };
  }

  Future<void> show({bool canStart = true}) async {
    t.view.physicalSize = const Size(320, 640);
    t.view.devicePixelRatio = 1;
    await t.pumpWidget(MaterialApp(
        theme: ThemeData(platform: TargetPlatform.android),
        builder: (context, child) => MediaQuery(
            data: MediaQuery.of(context)
                .copyWith(textScaler: TextScaler.linear(2)),
            child: child!),
        home: Scaffold(
            body: SingleChildScrollView(
                child: PhoneCollaborationPanel(
                    computer: mac, canStart: canStart)))));
    await t.pumpAndSettle();
  }

  Future<void> tap(String id) async {
    final button = find.byKey(ValueKey(id));
    await t.ensureVisible(button);
    await t.pumpAndSettle();
    await t.tap(button);
    await t.pumpAndSettle();
  }

  Future<void> dispose() async {
    await t.pumpWidget(const SizedBox.shrink());
    await t.pumpAndSettle();
  }
}

void main() {
  testWidgets(
      'privacy resume clears the one-shot queue without resuming the durable grant',
      (t) async {
    final r = _Rig(t)
      ..enabled = true
      ..paused = true
      ..manualPaused = true;
    await r.show(canStart: false);
    expect(r.calls.map((c) => c.method), ['getPhoneCollaboration']);
    await r.tap('grant-unfreeze');
    expect(r.calls.last.arguments, {
      'id': 'mac-A',
      'deviceId': 'phone-B',
      'pairedAt': 41,
      'manualOnly': true
    });
    expect(r.manualPaused, isFalse);
    expect(r.paused, isTrue);
    expect(find.byKey(const ValueKey('grant-resume')), findsOneWidget);
    await r.dispose();
  });

  testWidgets(
      'explicit scopes, immutable peer identity and duration; pause/resume without renewal',
      (t) async {
    final r = _Rig(t);
    await r.show();
    expect(r.calls.map((c) => c.method), ['getPhoneCollaboration']);
    await r.tap('grant-options');
    await r.tap('grant-scope-files');
    await r.tap('grant-hours-168');
    expect(r.calls.length, 1);
    await r.tap('grant-confirm');
    expect(r.calls.last.arguments, {
      'id': 'mac-A',
      'deviceId': 'phone-B',
      'pairedAt': 41,
      'enabled': true,
      'durationHours': 168,
      'scopes': ['chat', 'files']
    });
    expect(find.byKey(const ValueKey('grant-options')), findsNothing);
    await r.tap('grant-pause');
    expect(r.paused, true);
    await r.tap('grant-resume');
    expect(r.calls.last.method, 'resumePhoneCollaboration');
    expect(r.calls.last.arguments,
        {'id': 'mac-A', 'deviceId': 'phone-B', 'pairedAt': 41});
    await r.tap('grant-revoke');
    expect(r.calls.last.arguments, {'id': 'mac-A', 'enabled': false});
    expect(r.enabled, false);
    await r.dispose();
  });
  testWidgets(
      'offline revoke, no implicit resume on lifecycle, wrong peer fails closed',
      (t) async {
    final r = _Rig(t)
      ..enabled = true
      ..paused = true;
    await r.show(canStart: false);
    t.binding.handleAppLifecycleStateChanged(AppLifecycleState.paused);
    t.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    await t.pumpAndSettle();
    expect(r.calls.every((c) => c.method == 'getPhoneCollaboration'), isTrue);
    expect(
        t
            .widget<OutlinedButton>(find.byKey(const ValueKey('grant-resume')))
            .onPressed,
        isNull);
    await r.tap('grant-revoke');
    expect(r.enabled, isFalse);
    await r.dispose();
    r.wrong = true;
    await r.show();
    expect(find.byKey(const ValueKey('grant-options')), findsNothing);
    expect(find.byKey(const ValueKey('grant-confirm')), findsNothing);
    await r.dispose();
  });
  testWidgets('no scopes and denied notifications cannot start ongoing access',
      (t) async {
    final r = _Rig(t)..notification = true;
    await r.show();
    await r.tap('grant-options');
    await r.tap('grant-scope-chat');
    expect(
        t
            .widget<FilledButton>(find.byKey(const ValueKey('grant-confirm')))
            .onPressed,
        isNull);
    await r.tap('grant-scope-terminal');
    await r.tap('grant-confirm');
    expect(r.enabled, isFalse);
    expect(find.textContaining('notifications'), findsOneWidget);
    expect(find.byKey(const ValueKey('grant-pause')), findsNothing);
    await r.dispose();
  });
}
