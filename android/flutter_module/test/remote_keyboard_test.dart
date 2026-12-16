import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:openmausbot_flutter/remote_keyboard.dart';
import 'package:openmausbot_flutter/remote_file_transfer.dart';

void main() {
  testWidgets('IME commits once and backspace reaches Mac after input clears',
      (tester) async {
    final draft = TextEditingController();
    final sent = <Map<String, Object?>>[];
    var ok = true;
    await tester.pumpWidget(MaterialApp(
        home: Scaffold(
            body: RemoteKeyboard(
      draft: draft,
      ready: true,
      send: (event) async {
        sent.add(event);
        return ok;
      },
    ))));
    await tester.pumpAndSettle();
    final field = find.byKey(const ValueKey('mac-desktop-keyboard'));
    await tester.showKeyboard(field);
    void edit(String text, {bool composing = false}) {
      tester.testTextInput.updateEditingValue(TextEditingValue(
          text: text,
          selection: TextSelection.collapsed(offset: text.length),
          composing: composing
              ? TextRange(start: 1, end: text.length)
              : TextRange.empty));
    }

    edit('\u200bni', composing: true);
    expect(sent, isEmpty);
    edit('\u200b你');
    await tester.pump();
    edit('');
    await tester.pump();
    expect(sent, [
      {'type': 'text', 'text': '你'},
      {'type': 'key', 'key': 'backspace'}
    ]);
    edit('\u200bn', composing: true);
    edit('');
    await tester.pump();
    expect(sent.length, 2);
    await tester.sendKeyEvent(LogicalKeyboardKey.backspace);
    expect(sent.length, 3);
    await tester.tap(find.byKey(const ValueKey('remote-input-mode')));
    await tester.pumpAndSettle();
    await tester.enterText(field, 'Hello 世界');
    ok = false;
    final submit = find.byKey(const ValueKey('send-mac-text'));
    await tester.tap(submit);
    await tester.pumpAndSettle();
    expect(draft.text, 'Hello 世界');
    ok = true;
    await tester.tap(submit);
    await tester.pumpAndSettle();
    expect(sent.last, {'type': 'paste', 'text': 'Hello 世界'});
    expect(draft.text, isEmpty);
    expect(submit, findsNothing);
    await tester.showKeyboard(field);
    edit('');
    await tester.pump();
    expect(sent.last['key'], 'backspace');
    final del = find.byKey(const ValueKey('remote-backspace'));
    final press = await tester.startGesture(tester.getCenter(del));
    await tester.pump(const Duration(milliseconds: 510));
    await tester.pump(const Duration(milliseconds: 120));
    await press.up();
    final count = sent.length;
    expect(count, greaterThanOrEqualTo(8));
    await tester.pump(const Duration(milliseconds: 350));
    expect(sent.length, count);
    await tester.pumpWidget(const SizedBox());
    draft.dispose();
  });

  testWidgets('file picker requires confirmation and displays saved names',
      (tester) async {
    const channel = MethodChannel('com.openmausbot.android/frontend');
    final messenger = tester.binding.defaultBinaryMessenger;
    final uploads = <String>[];
    messenger.setMockMethodCallHandler(channel, (call) async {
      if (call.method == 'pickDesktopFiles') {
        return [
          for (final key in ['1', '2'])
            {'handle': key, 'name': 'test.txt', 'size': 12}
        ];
      }
      if (call.method == 'uploadDesktopFile') {
        expect(call.arguments['id'], 'paired');
        uploads.add(call.arguments['handle'] as String);
        return {
          'name': uploads.length == 1 ? 'test.txt' : 'test (1).txt',
          'size': 12
        };
      }
      return null;
    });
    addTearDown(() => messenger.setMockMethodCallHandler(channel, null));
    await tester.pumpWidget(MaterialApp(
        home: Scaffold(
            body: Builder(
                builder: (ctx) => TextButton(
                    onPressed: () => pickDesktopFiles(ctx, 'paired', 'Mac'),
                    child: const Text('pick'))))));
    await tester.tap(find.text('pick'));
    await tester.pumpAndSettle();
    expect(uploads, isEmpty);
    await tester.tap(find.byKey(const ValueKey('confirm-mac-upload')));
    await tester.pumpAndSettle();
    expect(uploads, ['1', '2']);
    expect(find.textContaining('test (1).txt'), findsOneWidget);
    await tester.tap(find.text('Done'));
    await tester.pumpAndSettle();
  });
}
