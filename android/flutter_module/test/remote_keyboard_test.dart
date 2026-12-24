import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:openmausbot_flutter/remote_keyboard.dart';
import 'package:openmausbot_flutter/remote_file_transfer.dart';

void main() {
  testWidgets('Draft never pastes uncommitted pinyin', (t) async {
    final draft = TextEditingController(text: '原文');
    final sent = <Map>[];
    await t.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: RemoteKeyboard(
            draft: draft,
            ready: true,
            send: (e) async {
              sent.add(e);
              return true;
            },
          ),
        ),
      ),
    );
    await t.pumpAndSettle();
    final field = find.byKey(const ValueKey('mac-desktop-keyboard'));
    await t.showKeyboard(field);
    t.testTextInput.updateEditingValue(
      const TextEditingValue(
        text: '原文ni',
        selection: TextSelection.collapsed(offset: 4),
        composing: TextRange(start: 2, end: 4),
      ),
    );
    final submit = find.byKey(const ValueKey('send-mac-text'));
    await t.tap(submit);
    await t.pump();
    expect(sent, isEmpty);
    await t.enterText(field, '原文你');
    await t.tap(submit);
    await t.pump();
    expect(sent.single['text'], '原文你');
    await t.pumpWidget(const SizedBox());
    draft.dispose();
  });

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

  testWidgets('Chinese composition commits once; mixed text, emoji and multiline paste stay intact',
      (tester) async {
    final draft = TextEditingController();
    final sent = <Map<String, Object?>>[];
    await tester.pumpWidget(MaterialApp(
        home: Scaffold(
            body: RemoteKeyboard(
      draft: draft,
      ready: true,
      send: (event) async {
        sent.add(event);
        return true;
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
    for (final composing in ['​n', '​ni', '​nih', '​nihao']) {
      edit(composing, composing: true);
      await tester.pump(const Duration(milliseconds: 20));
    }
    expect(sent, isEmpty);
    edit('​你好');
    await tester.pump();
    expect(sent, [
      {'type': 'text', 'text': '你好'}
    ]);
    edit('​hello ');
    await tester.pump();
    edit('​😀');
    await tester.pump();
    expect(sent.skip(1).toList(), [
      {'type': 'text', 'text': 'hello '},
      {'type': 'text', 'text': '😀'},
    ]);
    // No intermediate pinyin or duplicate candidate commits were sent.
    expect(sent.where((e) => e['text'] == '你好').length, 1);

    await tester.tap(find.byKey(const ValueKey('remote-input-mode')));
    await tester.pumpAndSettle();
    const multiline = '第一行\nsecond line 😀';
    await tester.enterText(field, multiline);
    await tester.pump();
    await tester.tap(find.byKey(const ValueKey('send-mac-text')));
    await tester.pumpAndSettle();
    expect(sent.last, {'type': 'paste', 'text': multiline});
    expect(draft.text, isEmpty);
    await tester.pumpWidget(const SizedBox());
    draft.dispose();
  });

  testWidgets('unfocused or disconnected input keeps text and offers a refocus entry',
      (tester) async {
    final draft = TextEditingController();
    final sent = <Map<String, Object?>>[];
    var ready = true;
    late StateSetter rebuild;
    await tester.pumpWidget(MaterialApp(
        home: Scaffold(
            body: StatefulBuilder(builder: (context, setState) {
      rebuild = setState;
      return RemoteKeyboard(
          draft: draft,
          ready: ready,
          send: (event) async {
            sent.add(event);
            return true;
          });
    }))));
    await tester.pumpAndSettle();
    final field = find.byKey(const ValueKey('mac-desktop-keyboard'));
    await tester.showKeyboard(field);
    tester.testTextInput.updateEditingValue(const TextEditingValue(
        text: '\u200bni',
        selection: TextSelection.collapsed(offset: 3),
        composing: TextRange(start: 1, end: 3)));
    await tester.pump();
    expect(sent, isEmpty);
    // Focus loss during composition keeps the composition text locally.
    FocusManager.instance.primaryFocus?.unfocus();
    await tester.pump();
    await tester.pump();
    expect(sent, isEmpty);
    expect(find.byKey(const ValueKey('remote-keyboard-refocus')), findsOneWidget);
    expect(tester.widget<TextField>(field).controller!.text, contains('ni'));
    await tester.tap(find.byKey(const ValueKey('remote-keyboard-refocus')));
    await tester.pump();
    expect(sent, isEmpty);
    await tester.showKeyboard(field);
    tester.testTextInput.updateEditingValue(const TextEditingValue(
        text: '\u200b你',
        selection: TextSelection.collapsed(offset: 2)));
    await tester.pump();
    expect(sent, [
      {'type': 'text', 'text': '你'}
    ]);

    // Connection change while composing: text is kept, not sent; the refocus
    // entry restores input and only the confirmed candidate is sent once.
    tester.testTextInput.updateEditingValue(const TextEditingValue(
        text: '\u200bhao',
        selection: TextSelection.collapsed(offset: 4),
        composing: TextRange(start: 1, end: 4)));
    await tester.pump();
    rebuild(() => ready = false);
    await tester.pump();
    expect(sent.length, 1);
    expect(find.byKey(const ValueKey('remote-keyboard-refocus')), findsOneWidget);
    expect(find.textContaining('Text kept on this phone'), findsOneWidget);
    expect(tester.widget<TextField>(field).controller!.text, contains('hao'));
    await tester.tap(find.byKey(const ValueKey('remote-keyboard-refocus')));
    await tester.pump();
    expect(sent.length, 1);
    expect(find.textContaining('Waiting for the Mac connection'), findsOneWidget);
    rebuild(() => ready = true);
    await tester.pump();
    // Recovery never auto-sends kept text: confirm the Mac focus first.
    expect(sent.length, 1);
    expect(find.byKey(const ValueKey('remote-keyboard-confirm-focus')), findsOneWidget);
    expect(find.byKey(const ValueKey('remote-keyboard-recovery-hint')), findsOneWidget);
    // While disconnected the field was read-only; after recovery it may still
    // finish composing locally, but nothing is sent before confirmation.
    expect(tester.widget<TextField>(field).readOnly, isFalse);
    await tester.showKeyboard(field);
    tester.testTextInput.updateEditingValue(const TextEditingValue(
        text: '\u200b好',
        selection: TextSelection.collapsed(offset: 2)));
    await tester.pump();
    expect(sent.length, 1);
    expect(tester.widget<TextField>(field).controller!.text, contains('好'));
    await tester.tap(find.byKey(const ValueKey('remote-keyboard-confirm-focus')));
    await tester.pump();
    await tester.pump();
    expect(sent.length, 2);
    expect(sent.last, {'type': 'text', 'text': '好'});
    expect(find.byKey(const ValueKey('remote-keyboard-confirm-focus')), findsNothing);
    expect(find.byKey(const ValueKey('remote-keyboard-refocus')), findsNothing);
    expect(tester.widget<TextField>(field).readOnly, isFalse);
    // After confirmation, new commits flow once again.
    tester.testTextInput.updateEditingValue(const TextEditingValue(
        text: '\u200b!',
        selection: TextSelection.collapsed(offset: 2)));
    await tester.pump();
    expect(sent.length, 3);
    expect(sent.last, {'type': 'text', 'text': '!'});
    await tester.pumpWidget(const SizedBox());
    draft.dispose();
  });

  testWidgets('closing the live field keeps pending text as a draft and never logs it',
      (tester) async {
    final draft = TextEditingController();
    final sent = <Map<String, Object?>>[];
    final logs = <String>[];
    final original = debugPrint;
    debugPrint = (message, {wrapWidth}) {
      if (message != null) logs.add(message);
    };
    addTearDown(() => debugPrint = original);
    await tester.pumpWidget(MaterialApp(
        home: Scaffold(
            body: RemoteKeyboard(
      draft: draft,
      ready: true,
      send: (event) async {
        sent.add(event);
        return true;
      },
    ))));
    await tester.pumpAndSettle();
    final field = find.byKey(const ValueKey('mac-desktop-keyboard'));
    await tester.showKeyboard(field);
    tester.testTextInput.updateEditingValue(const TextEditingValue(
        text: '​秘密 draft',
        selection: TextSelection.collapsed(offset: 9),
        composing: TextRange(start: 1, end: 9)));
    await tester.pump();
    FocusManager.instance.primaryFocus?.unfocus();
    await tester.pump();
    await tester.pumpWidget(const SizedBox());
    await tester.pump();
    expect(sent, isEmpty);
    expect(draft.text, '秘密 draft');
    expect(logs.where((line) => line.contains('秘密')), isEmpty);
    await tester.pumpWidget(MaterialApp(
        home: Scaffold(
            body: RemoteKeyboard(
      draft: draft,
      ready: true,
      send: (event) async {
        sent.add(event);
        return true;
      },
    ))));
    await tester.pumpAndSettle();
    expect(find.text('秘密 draft'), findsOneWidget);
    expect(find.byKey(const ValueKey('send-mac-text')), findsOneWidget);
    await tester.pumpWidget(const SizedBox());
    draft.dispose();
  });

  testWidgets('backgrounding clears latched modifiers before the next key',
      (tester) async {
    final draft = TextEditingController();
    final sent = <Map<String, Object?>>[];
    await tester.pumpWidget(MaterialApp(
        home: Scaffold(
            body: RemoteKeyboard(
      draft: draft,
      ready: true,
      send: (event) async {
        sent.add(event);
        return true;
      },
    ))));
    await tester.pumpAndSettle();
    final field = find.byKey(const ValueKey('mac-desktop-keyboard'));
    await tester.showKeyboard(field);
    final modifier = find.text('⌘');
    await tester.ensureVisible(modifier);
    await tester.pump();
    await tester.tap(modifier);
    await tester.pump();
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.hidden);
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.paused);
    await tester.pump();
    await tester.showKeyboard(field);
    tester.testTextInput.updateEditingValue(const TextEditingValue(
        text: '​a',
        selection: TextSelection.collapsed(offset: 2)));
    await tester.pump();
    expect(sent, [
      {'type': 'text', 'text': 'a'}
    ]);
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.hidden);
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    await tester.pump();
    await tester.pumpWidget(const SizedBox());
    draft.dispose();
  });
}
