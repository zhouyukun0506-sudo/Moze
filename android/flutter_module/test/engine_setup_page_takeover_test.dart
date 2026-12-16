import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

import 'package:openmausbot_flutter/engine_setup_page.dart';

void main() {
  const cli = MethodChannel('com.openmausbot.android/cli-tools');
  const app = MethodChannel('com.openmausbot.android/frontend');

  late List<Map<String, Object?>> cliCalls;
  late List<String> appCalls;
  late Map<String, Object?> engine;
  late bool authenticated;
  late Future<Map<String, Object?>> Function(String action, String? flowId)
      onSetup;

  setUp(() {
    cliCalls = [];
    appCalls = [];
    authenticated = false;
    engine = {
      'instanceId': 'codex',
      'name': 'Codex',
      'driverKind': 'codex',
      'cliDefault': 'codex',
      'cli': 'codex',
      'ready': true,
      'localSetup': false,
      'hasAuth': true,
      'authenticated': false,
      'canSignOut': false,
    };
    onSetup = (action, flowId) async => {
          'phase': 'waiting',
          'flowId': 'flow-1',
          'url': 'https://accounts.example.invalid/login',
        };
    final messenger =
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    messenger.setMockMethodCallHandler(cli, (call) async {
      expect(call.method, 'engineSetup');
      final args = Map<String, Object?>.from(call.arguments as Map);
      cliCalls.add(args);
      final action = args['action'] as String;
      if (action == 'probe') return {'ok': true};
      if (action == 'cancel' || action == 'signOut') return {'ok': true};
      return onSetup(action, args['flowId'] as String?);
    });
    messenger.setMockMethodCallHandler(app, (call) async {
      appCalls.add(call.method);
      if (call.method == 'getAiSettings') {
        return {
          'engines': [
            {...engine, 'authenticated': authenticated},
          ],
        };
      }
      return null;
    });
  });

  tearDown(() {
    final messenger =
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    messenger.setMockMethodCallHandler(cli, null);
    messenger.setMockMethodCallHandler(app, null);
  });

  int countAction(String action) =>
      cliCalls.where((call) => call['action'] == action).length;

  Future<void> pumpPage(WidgetTester tester) async {
    tester.view.physicalSize = const Size(420, 900);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    await tester.pumpWidget(MaterialApp(home: EngineSetupPage(engine: engine)));
    await tester.pumpAndSettle();
  }

  testWidgets(
      'waiting sign-in polling retries transient errors with backoff, clears the error, and stops on terminal phase',
      (tester) async {
    final pollTimes = <DateTime>[];
    var statusCount = 0;
    Future<void> waitForPolls(int target) async {
      for (var i = 0; i < 400 && statusCount < target; i++) {
        await tester.pump(const Duration(milliseconds: 100));
      }
      expect(statusCount, target, reason: 'poll #$target should have fired');
      await tester.pumpAndSettle();
    }
    onSetup = (action, flowId) async {
      if (action == 'start') {
        return {
          'phase': 'waiting',
          'flowId': 'flow-1',
          'url': 'https://accounts.example.invalid/login',
        };
      }
      if (action == 'status') {
        statusCount++;
        pollTimes.add(tester.binding.clock.now());
        if (statusCount <= 2) {
          throw PlatformException(
              code: 'offline', message: 'temporary network failure');
        }
        if (statusCount == 3) {
          return {
            'phase': 'waiting',
            'flowId': 'flow-1',
            'url': 'https://accounts.example.invalid/login',
          };
        }
        return {'phase': 'failed', 'flowId': 'flow-1', 'reason': 'expired'};
      }
      return {'ok': true};
    };
    await pumpPage(tester);
    expect(countAction('status'), 0);
    final started = tester.binding.clock.now();

    await tester.tap(find.text('Sign in'));
    await tester.pumpAndSettle();
    expect(countAction('start'), 1);
    expect(find.text('Cancel login'), findsOneWidget);
    expect(find.textContaining('Could not check sign-in.'), findsNothing);

    // First scheduled poll fires after 3s and fails transiently.
    await waitForPolls(1);
    expect(find.textContaining('Could not check sign-in.'), findsOneWidget);
    expect(find.textContaining('Sign-in ended'), findsNothing);
    expect(find.text('Cancel login'), findsOneWidget);

    // A transient failure is retried with backoff instead of stopping polling.
    await waitForPolls(2);
    expect(find.textContaining('Could not check sign-in.'), findsOneWidget);

    // Repeated transient failures cap the retry delay at 10s.
    await waitForPolls(3);
    // A successful poll clears the transient error and restores the base interval.
    expect(find.textContaining('Could not check sign-in.'), findsNothing);

    await waitForPolls(4);

    // Terminal phase stops polling permanently and uses the distinct message.
    expect(find.textContaining('Sign-in ended. Start again'), findsOneWidget);
    expect(find.textContaining('Could not check sign-in.'), findsNothing);
    expect(find.text('Cancel login'), findsNothing);
    await tester.pump(const Duration(seconds: 30));
    await tester.pumpAndSettle();
    expect(statusCount, 4);

    expect(pollTimes, hasLength(4));
    final firstDelay = pollTimes[0].difference(started).inMilliseconds;
    final retryDelay = pollTimes[1].difference(pollTimes[0]).inMilliseconds;
    final cappedDelay = pollTimes[2].difference(pollTimes[1]).inMilliseconds;
    final restoredDelay = pollTimes[3].difference(pollTimes[2]).inMilliseconds;
    expect(firstDelay, greaterThanOrEqualTo(2800));
    expect(retryDelay, greaterThanOrEqualTo(4800));
    expect(cappedDelay, greaterThanOrEqualTo(9800));
    expect(restoredDelay, greaterThanOrEqualTo(2800));
    expect(retryDelay, lessThan(cappedDelay));
    expect(restoredDelay, lessThan(retryDelay));
    expect(tester.takeException(), isNull);
  });

  testWidgets('successful sign-in reloads the provider and stops polling',
      (tester) async {
    onSetup = (action, flowId) async {
      if (action == 'start') return {'phase': 'waiting', 'flowId': 'flow-1'};
      if (action == 'status') {
        authenticated = true;
        return {'phase': 'succeeded', 'flowId': 'flow-1'};
      }
      return {'ok': true};
    };
    await pumpPage(tester);
    await tester.tap(find.text('Sign in'));
    await tester.pumpAndSettle();
    await tester.pump(const Duration(seconds: 3));
    await tester.pumpAndSettle();
    expect(countAction('status'), 1);
    expect(appCalls, contains('getAiSettings'));
    expect(find.text('Cancel login'), findsNothing);
    expect(find.text('Sign in'), findsNothing);
    expect(find.textContaining('Sign-in ended'), findsNothing);
    expect(find.textContaining('Could not check sign-in.'), findsNothing);
    await tester.pump(const Duration(seconds: 30));
    await tester.pumpAndSettle();
    expect(countAction('status'), 1);
    expect(tester.takeException(), isNull);
  });

  testWidgets('cancelling sign-in stops polling and cancels the active flow',
      (tester) async {
    onSetup = (action, flowId) async {
      if (action == 'start') return {'phase': 'waiting', 'flowId': 'flow-1'};
      if (action == 'status') return {'phase': 'waiting', 'flowId': 'flow-1'};
      return {'ok': true};
    };
    await pumpPage(tester);
    await tester.tap(find.text('Sign in'));
    await tester.pumpAndSettle();
    expect(find.text('Cancel login'), findsOneWidget);
    await tester.tap(find.text('Cancel login'));
    await tester.pumpAndSettle();
    expect(
      cliCalls.any(
          (call) => call['action'] == 'cancel' && call['flowId'] == 'flow-1'),
      isTrue,
    );
    expect(find.text('Cancel login'), findsNothing);
    expect(find.text('Sign in'), findsOneWidget);
    await tester.pump(const Duration(seconds: 30));
    await tester.pumpAndSettle();
    expect(countAction('status'), 0);
    expect(tester.takeException(), isNull);
  });

  testWidgets(
      'disposing the page cancels the pending retry timer and active flow',
      (tester) async {
    var statusCount = 0;
    onSetup = (action, flowId) async {
      if (action == 'start') return {'phase': 'waiting', 'flowId': 'flow-1'};
      if (action == 'status') {
        statusCount++;
        throw PlatformException(code: 'offline', message: 'temporary');
      }
      return {'ok': true};
    };
    await pumpPage(tester);
    await tester.tap(find.text('Sign in'));
    await tester.pumpAndSettle();
    await tester.pump(const Duration(seconds: 3));
    await tester.pumpAndSettle();
    expect(statusCount, 1);
    expect(find.textContaining('Could not check sign-in.'), findsOneWidget);

    // A retry timer is now pending (5s). Disposing must cancel it; a leaked
    // timer would also be caught by the test binding at the end.
    await tester.pumpWidget(const MaterialApp(home: SizedBox()));
    await tester.pump(const Duration(milliseconds: 200));
    expect(
      cliCalls.any(
          (call) => call['action'] == 'cancel' && call['flowId'] == 'flow-1'),
      isTrue,
    );
    expect(statusCount, 1);
    expect(tester.takeException(), isNull);
  });
}
