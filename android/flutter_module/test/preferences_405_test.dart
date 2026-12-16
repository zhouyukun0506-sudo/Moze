import 'dart:async';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:openmausbot_flutter/main.dart' show OpenMausBotApp;

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  final binary = TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
  const native = MethodChannel('com.openmausbot.android/frontend');
  tearDown(() => binary.setMockMethodCallHandler(native, null));

  testWidgets('appearance retains the last acknowledged value inside the open route',
      (tester) async {
    final attempt = Completer<Object?>();
    var calls = 0;
    binary.setMockMethodCallHandler(native, (call) async => switch (call.method) {
          'getAppearance' => {'mode': 'dark'},
          'getLanguage' => 'en',
          'setAppearance' => (++calls == 1 ? await attempt.future : true),
          _ => null,
        });
    await tester.pumpWidget(const OpenMausBotApp(window: {'route': 'appearance'}));
    await tester.pumpAndSettle();
    RadioGroup<String> group() =>
        tester.widget<RadioGroup<String>>(find.byType(RadioGroup<String>));
    expect(group().groupValue, 'dark');
    await tester.tap(find.text('Light'));
    await tester.pump();
    expect(group().groupValue, 'dark');
    attempt.complete(false);
    await tester.pumpAndSettle();
    expect(find.text('Could not save the preference. Try again.'), findsOneWidget);
    expect(group().groupValue, 'dark');
    await tester.tap(find.text('Light'));
    await tester.pumpAndSettle();
    expect(group().groupValue, 'light');
    expect(calls, 2);
  });
}
