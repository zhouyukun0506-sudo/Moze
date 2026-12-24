import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:openmausbot_flutter/main.dart';

const native = MethodChannel('com.openmausbot.android/frontend');
const events = MethodChannel('com.openmausbot.android/frontend/chat-events');

class Fixture {
  Fixture(this.id, this.rows);
  final String id;
  final List<Map<String, Object?>> rows;
  final calls = <MethodCall>[];

  Future<Object?> handle(MethodCall call) async {
    calls.add(call);
    switch (call.method) {
      case 'getActiveWorkspace':
        return {'mode': 'local'};
      case 'getChatSnapshot':
        return {
          'ownerName': 'Atlas',
          'engine': 'Local preview',
          'threadId': id,
          'threads': [
            {'threadId': id, 'title': 'Study'}
          ],
          'messages': rows,
          'showToolCalls': true,
          'busy': false,
        };
      case 'getChatAttachmentsDraft':
        return [];
      case 'getSurfaceSnapshot':
        return {
          'files': [
            {'path': '/workspace/notes.md'}
          ]
        };
      case 'readFilePreview':
        return 'Only registered files';
      case 'getChatDraft':
        return '';
      default:
        return null;
    }
  }

  Future<void> open(WidgetTester t, {double width = 390}) async {
    final messenger = t.binding.defaultBinaryMessenger;
    messenger.setMockMethodCallHandler(native, handle);
    messenger.setMockMethodCallHandler(events, (_) async => null);
    t.view.devicePixelRatio = 1;
    t.view.physicalSize = Size(width, 896);
    addTearDown(() {
      messenger.setMockMethodCallHandler(native, null);
      messenger.setMockMethodCallHandler(events, null);
      t.view.resetPhysicalSize();
      t.view.resetDevicePixelRatio();
    });
    await t.pumpWidget(MaterialApp(
      theme: ThemeData(platform: TargetPlatform.android),
      home: FlutterChatPage(threadId: id, botId: 'local'),
    ));
    await t.pump();
    await t.pump(const Duration(milliseconds: 400));
    await t.pump();
  }

  Future<void> event(WidgetTester t, String thread, String type,
      [String? text]) async {
    final data = events.codec.encodeSuccessEnvelope({
      'kind': 'runtime',
      'event': {
        'type': type,
        'threadId': thread,
        if (text != null) ...{'streamKind': 'assistant_text', 'delta': text},
      },
    });
    await t.binding.defaultBinaryMessenger
        .handlePlatformMessage(events.name, data, (_) {});
    await t.pump();
    await t.pump(const Duration(milliseconds: 50));
    await t.pump();
  }

  Future<void> close(WidgetTester t) async {
    await t.pumpWidget(const SizedBox());
    await t.pump(const Duration(seconds: 2));
    expect(calls.map((c) => c.method), isNot(contains('sendChatMessage')));
    expect(t.takeException(), isNull);
  }
}

Map<String, Object?> message(int index, String text) => {
      'id': 'm$index',
      'role': index.isEven ? 'user' : 'assistant',
      'kind': 'text',
      'text': text,
    };

void main() {
  testWidgets(
      'stream retains a detached reader and only commits its own thread',
      (t) async {
    final h =
        Fixture('anchor', List.generate(1000, (i) => message(i, 'Row $i')));
    await h.open(t);
    await h.event(t, 'foreign', 'content.delta', 'do not render');
    await h.event(t, h.id, 'content.delta', 'reply');
    expect(find.text('reply'), findsOneWidget);
    expect(find.text('do not render'), findsNothing);
    final list = find.byKey(const ValueKey('transcript:anchor'));
    final scroll = t.widget<ListView>(list).controller!;
    expect(scroll.offset, 0);
    scroll.jumpTo(146);
    await t.pump();
    await t.pump(const Duration(milliseconds: 250));
    final anchor = find.text('Row 995');
    final start = t.getCenter(anchor).dy;
    final input = t.widget<TextField>(find.byType(TextField).last);
    for (var i = 0; i < 6; i++) {
      await h.event(
          t, h.id, 'content.delta', '\nLine $i: another streamed paragraph.');
      expect(t.getCenter(anchor).dy, closeTo(start, 1));
      expect(identical(t.widget<TextField>(find.byType(TextField).last), input),
          isTrue);
    }
    expect(find.byType(ChatMarkdown).evaluate().length, lessThan(48));
    expect(find.text('New output'), findsOneWidget);
    final detachedOffset = scroll.offset;
    await t.tap(find.text('New output'));
    await t.pump();
    await t.pump(const Duration(milliseconds: 320));
    await t.pump();
    expect(scroll.offset, closeTo(0, .5));

    // A committed message and a cleared live tail can share one frame. Keep
    // the same saved row pinned; never consult the removed element in layout.
    scroll.jumpTo(detachedOffset);
    await t.pump();
    await t.pump(const Duration(milliseconds: 250));
    expect(t.getCenter(anchor).dy, closeTo(start, 1));
    final body = [
      'reply',
      for (var i = 0; i < 6; i++) 'Line $i: another streamed paragraph.'
    ].join('\\n');
    h.rows.add(message(1001, body));
    await h.event(t, h.id, 'turn.completed');
    await t.pump(const Duration(milliseconds: 300));
    expect(t.getCenter(anchor).dy, closeTo(start, 1));
    await h.close(t);
  });

  testWidgets('edit/retry stages a new question and never overwrites a draft',
      (t) async {
    final h = Fixture('edit', [
      message(0, 'Calculate the speed.'),
      message(1, 'Use distance / time.')
    ]);
    await h.open(t);
    expect(find.text('Local preview'), findsOneWidget);
    final field = find.byType(TextField).last;
    await t.enterText(field, 'My draft.');
    if (find.text('Retry').evaluate().isNotEmpty) {
      await t.tap(find.text('Retry'));
    } else {
      await t.tap(find.text('More'));
      await t.pumpAndSettle();
      await t.tap(find.text('Retry in composer'));
    }
    await t.pumpAndSettle();
    expect(find.text('Add to your draft?'), findsOneWidget);
    await t.tap(find.text('Cancel'));
    await t.pumpAndSettle();
    expect(t.widget<TextField>(field).controller!.text, 'My draft.');
    await t.tap(find.byKey(const ValueKey('message-actions:m0')));
    await t.pumpAndSettle();
    await t.tap(find.text('Edit as new'));
    await t.pumpAndSettle();
    await t.tap(find.text('Append'));
    await t.pumpAndSettle();
    expect(t.widget<TextField>(field).controller!.text,
        'My draft.\n\nCalculate the speed.');
    await h.close(t);
  });

  testWidgets(
      'attachment-only rows open allowlisted text; other paths stay unread',
      (t) async {
    final h = Fixture('files', [
      {
        ...message(0, ''),
        'attachments': [
          {'kind': 'file', 'name': 'notes.md', 'path': '/workspace/notes.md'},
          {
            'kind': 'file',
            'name': 'unlisted.txt',
            'path': '/elsewhere/unlisted.txt'
          },
        ],
      }
    ]);
    await h.open(t);
    await t.tap(find.text('notes.md'));
    await t.pumpAndSettle();
    expect(find.text('Only registered files'), findsOneWidget);
    await t.tap(find.byType(CloseButton));
    await t.pumpAndSettle();
    await t.tap(find.text('unlisted.txt'));
    await t.pumpAndSettle();
    expect(find.text('Preview unavailable'), findsOneWidget);
    final reads = h.calls.where((c) => c.method == 'readFilePreview');
    expect(reads.single.arguments, {'path': '/workspace/notes.md'});
    await h.close(t);
  });

  testWidgets(
      'streamed code fences keep internal blank lines and one copy action',
      (t) async {
    final block = List.filled(40, '  final word = "fixture";').join('\n');
    final prefix = '```dart\n$block\n\nprint(word);\n```\n\n';
    Future<void> render(String suffix) => t.pumpWidget(MaterialApp(
          home: Scaffold(
              body: SingleChildScrollView(
            child: ChatMarkdown(data: prefix + suffix, streaming: true),
          )),
        ));
    await render('Result');
    expect(find.text('Copy'), findsOneWidget);
    expect(find.textContaining('print(word);'), findsOneWidget);
    final chunk = t.widget<Text>(find.textContaining('print(word);'));
    await render('Result: 6');
    expect(
        identical(chunk, t.widget<Text>(find.textContaining('print(word);'))),
        isTrue);
    expect(find.text('Result: 6'), findsOneWidget);
    expect(t.takeException(), isNull);
  });
  testWidgets('Cmd+F searches virtualized history, Esc restores the draft',
      (t) async {
    final h =
        Fixture('search', List.generate(1000, (i) => message(i, 'Unique $i.')));
    await h.open(t, width: 850);
    final field = find.byType(TextField).last;
    await t.enterText(field, 'my next question');
    await t.pump();
    Future<void> openSearch() async {
      await t.sendKeyDownEvent(LogicalKeyboardKey.metaLeft);
      await t.sendKeyEvent(LogicalKeyboardKey.keyF);
      await t.sendKeyUpEvent(LogicalKeyboardKey.metaLeft);
      await t.pumpAndSettle();
      expect(find.byType(TextField), findsNWidgets(2));
    }

    await openSearch();
    await t.sendKeyEvent(LogicalKeyboardKey.escape);
    await t.pumpAndSettle();
    expect(find.byType(TextField), findsOneWidget);
    expect(t.widget<TextField>(field).controller!.text, 'my next question');
    await openSearch();
    await t.enterText(find.byType(TextField).last, 'Unique 18.');
    await t.pumpAndSettle();
    await t.tap(find.text('Unique 18.').last);
    await t.pumpAndSettle();
    expect(find.text('Unique 18.').hitTestable(), findsOneWidget);
    await h.close(t);
  });
  testWidgets('narrow code starts wrapped and can return to literal lines',
      (t) async {
    const code =
        'final weighted = measurements.map((sample) => sample * 2).toList();';
    await t.pumpWidget(const MaterialApp(
      home: Scaffold(
          body: SizedBox(
              width: 320, child: ChatMarkdown(data: '```dart\n$code\n```'))),
    ));
    expect(t.widget<Text>(find.text(code)).softWrap, isTrue);
    await t.tap(find.byTooltip('Show full lines'));
    await t.pumpAndSettle();
    expect(t.widget<Text>(find.text(code)).softWrap, isFalse);
    await t.tap(find.byTooltip('Wrap code'));
    await t.pumpAndSettle();
    expect(t.widget<Text>(find.text(code)).softWrap, isTrue);
    expect(t.takeException(), isNull);
  });
}
