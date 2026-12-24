import 'dart:async';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:openmausbot_flutter/remote_edit.dart';
import 'package:openmausbot_flutter/remote_keyboard.dart';

TextEditingValue value(String text) => TextEditingValue(
    text: text, selection: TextSelection.collapsed(offset: text.length));

void main() {
  test(
      'replacement, deletion and selection offsets stay on Unicode scalar boundaries',
      () {
    final strings = [
      '',
      '世界',
      'A😀B',
      'A😁B',
      'A𐀀B',
      'A𐐀B',
      '😀😀',
      '你👩‍💻好吗',
      'e\u0301'
    ];
    for (final old in strings) {
      for (final next in strings) {
        final patch = remoteEditDelta(value(old), value(next));
        final offset = patch['from'] as int;
        final end = offset + (patch['length'] as int);
        final insert = patch['insert'] as String;
        expect(old.replaceRange(offset, end, insert), next);
        for (final part in [
          old.substring(0, offset),
          insert,
          old.substring(end)
        ]) {
          expect(part.runes.any((c) => c >= 0xd800 && c <= 0xdfff), isFalse);
        }
      }
    }
  });

  testWidgets(
      'edits are serialized, composing input stays local and conflicts preserve text',
      (tester) async {
    final events = <Map>[];
    final first = Completer<bool>();
    final session = RemoteEditSession('Test', value('原文'), (event) async {
      events.add(event);
      return events.length == 1 ? await first.future : false;
    });
    await tester.pumpWidget(MaterialApp(
        home: Scaffold(
            body: RemoteEditField(
                session: session, live: () {}, reload: () {}))));
    await tester.pumpAndSettle();
    final field = find.byKey(const ValueKey('mac-synced-editor'));
    await tester.showKeyboard(field);
    tester.testTextInput.updateEditingValue(
        value('原文ni').copyWith(composing: const TextRange(start: 2, end: 4)));
    await tester.pump(const Duration(milliseconds: 100));
    expect(events, isEmpty);
    tester.testTextInput.updateEditingValue(value('原文你'));
    await tester.pump(const Duration(milliseconds: 100));
    expect(events.single['insert'], '你');
    tester.testTextInput.updateEditingValue(value('原文你好'));
    await tester.pump(const Duration(milliseconds: 200));
    expect(events.length, 1);
    first.complete(true);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 100));
    await tester.pump();
    expect(events.last['insert'], '好');
    expect(session.paused, true);
    expect(session.controller.text, '原文你好');
    expect(find.text('Copy'), findsOneWidget);
    await tester.pumpWidget(const SizedBox());
    session.dispose();
  });

  testWidgets(
      'rapid deletions combine, moving the cursor sends no text, pause cancels pending updates',
      (tester) async {
    final events = <Map>[];
    final session = RemoteEditSession('Test', value('a' * 100), (event) async {
      events.add(event);
      return true;
    });
    for (int i = 99; i >= 0; i--) {
      session.controller.value = value('a' * i);
    }
    await tester.pump(const Duration(milliseconds: 100));
    expect(events.single['length'], 100);
    session.controller.value = value('中文');
    await tester.pump(const Duration(milliseconds: 100));
    session.controller.selection =
        const TextSelection(baseOffset: 1, extentOffset: 0);
    await tester.pump(const Duration(milliseconds: 100));
    expect(events.last['count'], 1);
    expect(events.last['length'], 0);
    expect(events.last['insert'], '');
    session.controller.value = value('changed');
    session.pause();
    await tester.pump(const Duration(milliseconds: 200));
    expect(events.length, 3);
    session.dispose();
  });

  testWidgets('a lost acknowledgement keeps the draft and exposes recovery',
      (tester) async {
    final session = RemoteEditSession('Fixture', value('已有内容'), (_) async {
      throw PlatformException(code: 'disconnected');
    });
    var liveTapped = false;
    await tester.pumpWidget(MaterialApp(home: Scaffold(body: RemoteEditField(
      session: session, live: () => liveTapped = true, reload: () {},
    ))));
    session.controller.value = value('已有内容 + 草稿');
    await tester.pump(const Duration(milliseconds: 130));
    await tester.pump();
    expect(session.paused, isTrue);
    expect(session.busy, isFalse);
    expect(session.controller.text, '已有内容 + 草稿');
    await tester.tap(find.byKey(const ValueKey('remote-live-input')));
    expect(liveTapped, isTrue);
    await tester.pumpWidget(const SizedBox());
    session.dispose();
  });

  testWidgets('protected controls cannot expose an earlier draft',
      (tester) async {
    final draft = TextEditingController(text: 'private draft');
    await tester.pumpWidget(MaterialApp(
        home: Scaffold(
            body: RemoteKeyboard(
                draft: draft,
                secure: true,
                ready: true,
                send: (event) async => true))));
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('remote-input-mode')), findsNothing);
    expect(find.text('private draft'), findsNothing);
    expect(
        tester.widget<TextField>(find.byType(TextField)).obscureText, isTrue);
    await tester.pumpWidget(const SizedBox());
    draft.dispose();
  });

  testWidgets('composing emoji and multiline edits send once, keep text when paused and never log it',
      (tester) async {
    final events = <Map<String, Object?>>[];
    final logs = <String>[];
    final original = debugPrint;
    debugPrint = (message, {wrapWidth}) {
      if (message != null) logs.add(message);
    };
    addTearDown(() => debugPrint = original);
    final session = RemoteEditSession('Test', value('原文'), (event) async {
      events.add(event);
      return true;
    });
    await tester.pumpWidget(MaterialApp(
        home: Scaffold(
            body: RemoteEditField(
                session: session, live: () {}, reload: () {}))));
    await tester.pumpAndSettle();
    final field = find.byKey(const ValueKey('mac-synced-editor'));
    await tester.showKeyboard(field);
    tester.testTextInput.updateEditingValue(value('原文ni')
        .copyWith(composing: const TextRange(start: 2, end: 4)));
    await tester.pump(const Duration(milliseconds: 120));
    expect(events, isEmpty);
    tester.testTextInput.updateEditingValue(value('原文你好😀\n第二行'));
    await tester.pump(const Duration(milliseconds: 100));
    expect(events, hasLength(1));
    expect(events.single['type'], 'edit');
    expect(events.single['from'], 2);
    expect(events.single['length'], 0);
    expect(events.single['insert'], '你好😀\n第二行');
    await tester.pump();
    expect(session.dirty, isFalse);
    expect(logs.where((line) => line.contains('你好')), isEmpty);

    session.controller.value = value('原文你好😀\n第二行 + 草稿');
    await tester.pump(const Duration(milliseconds: 100));
    session.pause();
    await tester.pump();
    expect(session.controller.text, contains('草稿'));
    expect(find.text('Copy'), findsOneWidget);
    expect(find.byKey(const ValueKey('remote-live-input')), findsOneWidget);
    expect(find.byKey(const ValueKey('remote-reload')), findsOneWidget);
    await tester.pumpWidget(const SizedBox());
    session.dispose();
  });
}
