import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:moze_macos/main.dart' as host;
import 'package:openmausbot_flutter/main.dart' show HomeShell, OpenMausBotApp;

void main() {
  testWidgets('macOS host mounts the shared Moze application', (tester) async {
    final savedErrorHandler = FlutterError.onError;
    final savedErrorBuilder = ErrorWidget.builder;
    debugDefaultTargetPlatformOverride = TargetPlatform.macOS;
    addTearDown(() {
      debugDefaultTargetPlatformOverride = null;
    });
    final messenger = TestDefaultBinaryMessengerBinding
        .instance.defaultBinaryMessenger;
    const native = MethodChannel('com.openmausbot.android/frontend');
    const events = MethodChannel('com.openmausbot.android/frontend/chat-events');
    messenger.setMockMethodCallHandler(native, (call) async {
      return switch (call.method) {
        'getAppearance' => {'mode': 'dark'},
        'getLanguage' => 'en',
        'getHomeSnapshot' => {'running': false, 'bots': [], 'threads': []},
        _ => null,
      };
    });
    messenger.setMockMethodCallHandler(events, (_) async => null);
    addTearDown(() {
      messenger.setMockMethodCallHandler(events, null);
      messenger.setMockMethodCallHandler(native, null);
      native.setMethodCallHandler(null);
    });

    try {
      await tester.runAsync(host.main);
    } finally {
      // The actual shared entry installs a production error handler.
      FlutterError.onError = savedErrorHandler;
      ErrorWidget.builder = savedErrorBuilder;
    }
    // Production idle visuals can keep a ticker alive. Pump until mounted.
    for (var frame = 0; frame < 25; frame++) {
      await tester.pump(const Duration(milliseconds: 40));
      if (find.byType(HomeShell).evaluate().isNotEmpty) break;
    }
    await tester.pump(const Duration(milliseconds: 350));
    expect(find.byType(OpenMausBotApp), findsOneWidget);
    expect(find.byType(HomeShell), findsOneWidget);
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(const SizedBox());
  });
}
