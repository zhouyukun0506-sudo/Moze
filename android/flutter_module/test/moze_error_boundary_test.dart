import 'package:material_ui/material_ui.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:openmausbot_flutter/app/moze_error_boundary.dart';
import 'package:openmausbot_flutter/core/moze_diagnostics_log.dart';

class _Boom extends StatefulWidget {
  const _Boom({required this.fail});
  final bool Function() fail;

  @override
  State<_Boom> createState() => _BoomState();
}

class _BoomState extends State<_Boom> {
  @override
  Widget build(BuildContext context) {
    if (widget.fail()) throw StateError('injected /Users/alice/secret.txt');
    return const Scaffold(body: Text('Recovered page body'));
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  testWidgets('injected build throw never grey-screens; retry, back, Esc and copy work',
      (t) async {
    final oldBuilder = ErrorWidget.builder;
    addTearDown(() => ErrorWidget.builder = oldBuilder);
    ErrorWidget.builder = mozeErrorWidgetBuilder;
    mozeLog.clearForTest();

    var shouldFail = true;
    String? copied;
    final messenger = t.binding.defaultBinaryMessenger;
    messenger.setMockMethodCallHandler(SystemChannels.platform, (call) async {
      if (call.method == 'Clipboard.setData') {
        copied = (call.arguments as Map)['text'] as String;
      }
      return null;
    });
    addTearDown(() => messenger.setMockMethodCallHandler(SystemChannels.platform, null));

    await t.pumpWidget(MaterialApp(
      locale: const Locale('en'),
      home: Builder(builder: (homeContext) {
        return Scaffold(
          body: TextButton(
            key: const ValueKey('open-boom'),
            onPressed: () => Navigator.of(homeContext).push<void>(MaterialPageRoute(
              builder: (_) => MozeRouteErrorBoundary(
                child: _Boom(fail: () => shouldFail),
              ),
            )),
            child: const Text('Open'),
          ),
        );
      }),
    ));

    Future<void> openBoom() async {
      await t.tap(find.byKey(const ValueKey('open-boom')));
      await t.pumpAndSettle();
      t.takeException();
      expect(find.byKey(const ValueKey('moze-error-card')), findsOneWidget);
      expect(find.text('This page ran into a problem'), findsOneWidget);
    }

    await openBoom();

    // Retry rebuilds the failed subtree and shows the real page once healthy.
    shouldFail = false;
    await t.tap(find.byKey(const ValueKey('moze-error-retry')));
    await t.pumpAndSettle();
    expect(t.takeException(), isNull);
    expect(find.text('Recovered page body'), findsOneWidget);
    expect(find.byKey(const ValueKey('moze-error-card')), findsNothing);

    // Pop back to home, then fail again for diagnostics/back/Esc checks.
    final navContext = t.element(find.text('Recovered page body'));
    Navigator.of(navContext).pop();
    await t.pumpAndSettle();
    // Copy diagnostics exports redacted details and never leaks paths.
    shouldFail = true;
    await openBoom();
    await t.tap(find.byKey(const ValueKey('moze-error-copy')));
    await t.pumpAndSettle();
    expect(copied, isNotNull);
    expect(copied, contains('Moze page error diagnostics'));
    expect(copied, contains('StateError'));
    expect(copied, isNot(contains('/Users/alice')));
    expect(copied, isNot(contains('injected /Users')));

    // Card back button pops back to the previous route.
    await t.tap(find.byKey(const ValueKey('moze-error-back')));
    await t.pumpAndSettle();
    expect(find.byKey(const ValueKey('open-boom')), findsOneWidget);

    // Escape key also dismisses the broken route.
    await openBoom();
    await t.sendKeyEvent(LogicalKeyboardKey.escape);
    await t.pumpAndSettle();
    expect(find.byKey(const ValueKey('open-boom')), findsOneWidget);
  });
}
