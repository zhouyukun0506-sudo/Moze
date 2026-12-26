import 'dart:async';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:openmausbot_flutter/remote_desktop_page.dart';

const _channel = MethodChannel('com.openmausbot.android/frontend');
const _videoEvents =
    EventChannel('com.openmausbot.android/frontend/desktop-video-events');
const _streamEvents =
    EventChannel('com.openmausbot.android/frontend/desktop-stream');

class _RecoveryHost {
  final starts = <int>[];
  final inputCalls = <Map<String, Object?>>[];
  late MockStreamHandlerEventSink video;
  int started = 0;
  int seq = 0;
  int focusCalls = 0;
  Map<String, Object?> editor = const {
    'mode': 'live',
    'reason': 'text_unavailable',
    'target': 'field-1',
    'app': 'Fixture',
  };
  Future<Map<String, Object?>> Function(List<Map<String, Object?>> events)?
      actionHandler;

  void install(TestWidgetsFlutterBinding binding) {
    final messenger = binding.defaultBinaryMessenger;
    messenger.setMockStreamHandler(
        _streamEvents,
        MockStreamHandler.inline(
            onListen: (_, sink) => sink.error(code: 'stream_unsupported')));
    messenger.setMockStreamHandler(
        _videoEvents,
        MockStreamHandler.inline(onListen: (_, sink) {
          video = sink;
        }));
    messenger.setMockMethodCallHandler(_channel, (call) async {
      switch (call.method) {
        case 'getComputerDesktopInfo':
          return {
            'running': true,
            'screenRecording': true,
            'accessibility': true,
            'controlAvailable': true,
          };
        case 'startDesktopVideo':
          final width = (call.arguments as Map)['maxWidth'] as int? ?? 2560;
          starts.add(width);
          started++;
          return {'textureId': started};
        case 'stopDesktopVideo':
          return null;
        case 'getComputerDesktopWindows':
          return {
            'activeWindowId': 0,
            'windows': [
              {
                'appName': 'Cursor',
                'windowId': 42,
                'pid': 7,
                'bundleId': 'fixture.cursor',
              },
            ],
          };
        case 'focusComputerDesktopWindow':
          focusCalls++;
          return {
            'ok': true,
            'activeWindowId': (call.arguments as Map)['windowId'],
          };
        case 'sendComputerDesktopInput':
          final events = ((call.arguments as Map)['events'] as List)
              .map((event) => Map<String, Object?>.from(event as Map))
              .toList();
          inputCalls.add({
            'id': (call.arguments as Map)['id'],
            'events': events,
          });
          if (events.every((event) =>
              event['type'] == 'control' || event['type'] == 'release')) {
            return {'ok': true, 'applied': 0};
          }
          if (events.first['type'] == 'openEditor') {
            return {'ok': true, 'applied': 1, 'editor': editor};
          }
          if (actionHandler != null) return actionHandler!(events);
          return {'ok': true, 'applied': events.length};
      }
      return null;
    });
  }

  void emit({int? textureId, int rendered = 1, int seqDelta = 1}) {
    seq += seqDelta;
    video.success({
      'textureId': textureId ?? started,
      'rendered': rendered,
      'seq': seq,
      'width': 1280,
      'height': 832,
      'fps': 30,
    });
  }

  List<Map<String, Object?>> get allEvents => inputCalls
      .expand((call) => (call['events'] as List).cast<Map<String, Object?>>())
      .toList();

  List<Map<String, Object?>> get actionEvents => allEvents
      .where((event) =>
          event['type'] != 'control' &&
          event['type'] != 'release' &&
          event['type'] != 'cursorConfig')
      .toList();

  List<Map<String, Object?>> get textEvents => actionEvents
      .where((event) =>
          event['type'] == 'text' ||
          event['type'] == 'paste' ||
          event['type'] == 'edit' ||
          event['type'] == 'key')
      .toList();

  /// Sessions registered by control fences, in the order the host saw them.
  List<String> get controlSessions => allEvents
      .where((event) => event['type'] == 'control')
      .map((event) => event['session'] as String)
      .toList();

  List<Map<String, Object?>> actionsSince(int mark) => inputCalls
      .skip(mark)
      .expand((call) => (call['events'] as List).cast<Map<String, Object?>>())
      .where((event) =>
          event['type'] != 'control' &&
          event['type'] != 'release' &&
          event['type'] != 'cursorConfig')
      .toList();
}

String _statusOf(WidgetTester tester) => tester
    .widget<Text>(find.byKey(const ValueKey('remote-device-status')))
    .data!;

String _pictureOf(WidgetTester tester) => tester
    .widget<Text>(find.byKey(const ValueKey('remote-picture-status')))
    .data!;

String _qualityPillOf(WidgetTester tester) => tester
    .widget<Text>(find.byKey(const ValueKey('remote-quality-label')))
    .data!;

Future<void> _backgroundAndResume(WidgetTester tester) async {
  tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
  tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.hidden);
  tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.paused);
  await tester.pump(const Duration(seconds: 26));
  tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.hidden);
  tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
  tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
  await tester.pump();
  await tester.pump();
  await tester.pump();
}

Future<void> _pumpPage(WidgetTester tester, _RecoveryHost host) async {
  await tester.pumpWidget(const MaterialApp(
    home: RemoteDesktopPage(computer: {'id': 'fixture', 'label': 'Mac'}),
  ));
  await tester.pump();
  host.emit();
  await tester.pump();
  await tester.pump();
}

void main() {
  testWidgets('a portrait Mac window keeps its width above the IME', (t) async {
    t.view.devicePixelRatio = 1;
    t.view.physicalSize = const Size(360, 790);
    addTearDown(t.view.reset);
    final host = _RecoveryHost()..install(t.binding);
    host.editor = {
      'mode': 'sync',
      'app': 'TextEdit',
      'text': '文字',
      'target': 'field',
      'start': 2,
      'count': 0,
    };
    await _pumpPage(t, host);
    host.video.success({
      'textureId': host.started,
      'seq': ++host.seq,
      'width': 900,
      'height': 1600,
      'rendered': 2,
      'fps': 30,
    });
    await t.pump();
    final screen = find.byKey(const ValueKey('mac-desktop-texture'));
    expect(t.getSize(screen).width, 360);
    await t.tap(find.byKey(const ValueKey('remote-keyboard-toggle')));
    await t.pump();
    await t.pump();
    t.view.viewInsets = const FakeViewPadding(bottom: 310);
    await t.pump();
    expect(t.getSize(screen).width, 360);
    expect(
      t.getBottomRight(find.byKey(const ValueKey('mac-synced-editor'))).dy,
      lessThanOrEqualTo(480),
    );
    await t.pumpWidget(const SizedBox());
  });

  testWidgets(
    'a click adopts the Mac caret without closing the IME or opening a second editor',
    (t) async {
      final host = _RecoveryHost()..install(t.binding);
      host.editor = {
        'mode': 'sync',
        'app': 'TextEdit',
        'text': '文字',
        'target': 'field',
        'start': 2,
        'count': 0,
        'canReadBack': true,
      };
      host.actionHandler = (events) async => {
        'ok': true,
        'applied': events.length,
        if (events.first['type'] == 'readEditor')
          'editor': {
            ...host.editor,
            'start': 0,
            'seq': 0,
            'revision': 'cursor',
          },
      };
      await _pumpPage(t, host);
      await t.tap(find.byKey(const ValueKey('remote-keyboard-toggle')));
      await t.pump();
      await t.pump();
      final field = find.byKey(const ValueKey('mac-synced-editor'));
      await t.showKeyboard(field);
      final controller = t.widget<TextField>(field).controller!;
      await t.tap(find.byKey(const ValueKey('mac-desktop-surface')));
      await t.pump(const Duration(milliseconds: 180));
      await t.pump();
      expect(t.widget<TextField>(field).controller, same(controller));
      expect(controller.selection.start, 0);
      expect(t.testTextInput.isVisible, isTrue);
      expect(
        host.allEvents.where((e) => e['type'] == 'openEditor'),
        hasLength(1),
      );
      expect(host.textEvents, isEmpty);
      await t.pumpWidget(const SizedBox());
    },
  );

  for (final keepTyping in [false, true]) {
    testWidgets('Return waits for the exact edit, further typing=$keepTyping', (
      t,
    ) async {
      final host = _RecoveryHost()..install(t.binding);
      host.editor = {
        'mode': 'sync',
        'app': 'TextEdit',
        'text': '',
        'target': 'field',
        'start': 0,
        'count': 0,
      };
      final ack = Completer<void>();
      host.actionHandler = (events) async {
        if (events.first['type'] == 'edit') await ack.future;
        return {'ok': true, 'applied': events.length};
      };
      await _pumpPage(t, host);
      await t.tap(find.byKey(const ValueKey('remote-keyboard-toggle')));
      await t.pump();
      await t.pump();
      final field = find.byKey(const ValueKey('mac-synced-editor'));
      await t.enterText(field, '中文');
      await t.pump(const Duration(milliseconds: 45));
      final enter = find.byKey(const ValueKey('remote-mac-return'));
      await t.tap(enter);
      await t.pump();
      await t.tap(enter);
      await t.pump();
      expect(host.textEvents.map((e) => e['type']), ['edit']);
      if (keepTyping) await t.enterText(field, '中文追加');
      ack.complete();
      await t.pump();
      await t.pump();
      await t.pump();
      expect(host.textEvents.map((e) => e['type']), [
        'edit',
        keepTyping ? 'edit' : 'key',
      ]);
      if (!keepTyping) {
        expect(host.textEvents.last['key'], 'return');
        expect(host.textEvents.last['checkValue'], true);
      }
      await t.pumpWidget(const SizedBox());
    });
  }

  tearDown(() {
    final messenger =
        TestWidgetsFlutterBinding.ensureInitialized().defaultBinaryMessenger;
    messenger.setMockMethodCallHandler(_channel, null);
    messenger.setMockStreamHandler(_videoEvents, null);
    messenger.setMockStreamHandler(_streamEvents, null);
  });

  testWidgets(
      'quality, window and reconnect switches require a fresh frame of the same session before input',
      (tester) async {
    final host = _RecoveryHost();
    host.install(tester.binding);
    await _pumpPage(tester, host);
    final surface = find.byKey(const ValueKey('mac-desktop-surface'));
    final stale = find.byKey(const ValueKey('mac-desktop-stale'));

    // Session 1: an ordinary right click on the accepted picture.
    await tester.tap(find.byKey(const ValueKey('right-click')));
    await tester.pump();
    await tester.pump();
    expect(
        host.actionEvents.where((e) =>
            e['type'] == 'mouse' &&
            e['action'] == 'click' &&
            e['button'] == 'right'),
        hasLength(1));
    var sessions = host.controlSessions;
    expect(sessions, hasLength(1));

    // Quality switch: the new texture is not a picture yet. Old coordinates
    // and late stats from the previous texture must not unlock input.
    await tester.tap(find.byKey(const ValueKey('remote-status-expand'))); await tester.pump();
    await tester.tap(find.byKey(const ValueKey('remote-quality-501')));
    await tester.pump();
    await tester.pump();
    expect(host.starts, [2560, 1920]);
    expect(host.started, 2);
    expect(stale, findsOneWidget);
    final afterQuality = host.inputCalls.length;
    await tester.tap(surface);
    await tester.tap(find.byKey(const ValueKey('right-click')));
    await tester.pump();
    expect(host.actionsSince(afterQuality), isEmpty);
    host.emit(textureId: 1, seqDelta: 1);
    await tester.pump();
    expect(stale, findsOneWidget, reason: 'old texture stats are ignored');
    expect(host.actionsSince(afterQuality), isEmpty);
    host.emit(textureId: 2);
    await tester.pump();
    await tester.pump();
    expect(stale, findsNothing);
    await tester.tap(find.byKey(const ValueKey('right-click')));
    await tester.pump();
    await tester.pump();
    var actions = host.actionsSince(afterQuality);
    expect(actions, hasLength(1));
    expect(actions.single['type'], 'mouse');
    sessions = host.controlSessions;
    expect(sessions, hasLength(2));
    expect(sessions[1], isNot(sessions[0]));

    // Window switch: same fence, new texture, new input session.
    final beforeWindow = host.inputCalls.length;
    await tester.tap(find.byKey(const ValueKey('remote-windows'))); await tester.pump();
    await tester.tap(find.text('Cursor'));
    await tester.pump();
    await tester.pump();
    await tester.pump();
    expect(host.focusCalls, 1);
    expect(host.starts, [2560, 1920, 1920]);
    expect(host.started, 3);
    expect(stale, findsOneWidget);
    await tester.tap(surface);
    await tester.tap(find.byKey(const ValueKey('right-click')));
    await tester.pump();
    expect(host.actionsSince(beforeWindow), isEmpty);
    host.emit(textureId: 2);
    await tester.pump();
    expect(stale, findsOneWidget, reason: 'previous window texture cannot unlock input');
    expect(host.actionsSince(beforeWindow), isEmpty);
    host.emit(textureId: 3);
    await tester.pump();
    await tester.pump();
    expect(stale, findsNothing);
    await tester.tap(find.byKey(const ValueKey('right-click')));
    await tester.pump();
    await tester.pump();
    expect(host.actionsSince(beforeWindow), hasLength(1));
    sessions = host.controlSessions;
    expect(sessions, hasLength(3));
    expect(sessions.toSet(), hasLength(3));

    // Reconnect: hold an in-flight click from session 3, reconnect, then let
    // the old response arrive after the new session is live.
    final held = Completer<Map<String, Object?>>();
    host.actionHandler = (events) {
      if (events.any((e) => e['type'] == 'mouse')) return held.future;
      return Future.value({'ok': true, 'applied': events.length});
    };
    await tester.tap(find.byKey(const ValueKey('right-click')));
    await tester.pump();
    await tester.pump();
    final beforeReconnect = host.inputCalls.length;
    await tester.tap(find.byKey(const ValueKey('remote-status-expand'))); await tester.pump();
    await tester.tap(find.byKey(const ValueKey('remote-retry-video')));
    await tester.pump();
    await tester.pump();
    await tester.pump();
    expect(host.started, 4);
    expect(stale, findsOneWidget);
    await tester.tap(surface);
    await tester.tap(find.byKey(const ValueKey('right-click')));
    await tester.pump();
    expect(host.actionsSince(beforeReconnect), isEmpty);
    host.emit(textureId: 3);
    await tester.pump();
    expect(stale, findsOneWidget);
    expect(host.actionsSince(beforeReconnect), isEmpty);
    host.emit(textureId: 4);
    await tester.pump();
    await tester.pump();
    expect(stale, findsNothing);
    // Late response from the old session arrives: fenced, no cursor change.
    held.complete({'ok': true, 'applied': 1, 'cursor': 'notAllowed'});
    await tester.pump();
    expect(find.byKey(const ValueKey('remote-cursor-windows-notAllowed')),
        findsNothing);
    host.actionHandler = null;
    await tester.tap(find.byKey(const ValueKey('right-click')));
    await tester.pump();
    await tester.pump();
    actions = host.actionsSince(beforeReconnect);
    expect(actions, hasLength(1));
    sessions = host.controlSessions;
    expect(sessions, hasLength(4));
    expect(sessions.toSet(), hasLength(4));
    // Release fences never carry a control event that could take ownership
    // back from a newer session.
    for (final call in host.inputCalls) {
      final events = (call['events'] as List).cast<Map<String, Object?>>();
      final hasControl = events.any((e) => e['type'] == 'control');
      final hasRelease = events.any((e) => e['type'] == 'release');
      if (hasRelease) expect(hasControl, isFalse);
    }
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('real quality and connection state replace Live while a new frame is pending',
      (tester) async {
    final host = _RecoveryHost();
    host.install(tester.binding);
    await _pumpPage(tester, host);
    await tester.tap(find.byKey(const ValueKey('remote-status-expand'))); await tester.pump();
    expect(_qualityPillOf(tester), 'Ultra 2.5K · target 60fps');
    expect(_statusOf(tester), contains('2.5K'));
    expect(_statusOf(tester), contains('Live'));
    expect(_pictureOf(tester), contains('Live'));

    await tester.tap(find.byKey(const ValueKey('remote-quality-501')));
    await tester.pump();
    await tester.pump();
    // The selected tier is visible right away, but it is not live yet.
    expect(_qualityPillOf(tester), 'HD 1080p · target 60fps');
    expect(_statusOf(tester), contains('1080p'));
    expect(_statusOf(tester), contains('Connecting'));
    expect(_statusOf(tester), isNot(contains('Live')));
    expect(_pictureOf(tester), contains('Connecting'));
    expect(_pictureOf(tester), isNot(contains('Live')));
    expect(find.textContaining('Waiting for a fresh frame'), findsWidgets);

    host.emit(textureId: 2);
    await tester.pump();
    await tester.pump();
    expect(_statusOf(tester), contains('Live'));
    expect(_statusOf(tester), contains('1080p'));
    expect(_pictureOf(tester), contains('Live'));
    expect(find.byKey(const ValueKey('mac-desktop-stale')), findsNothing);

    await tester.tap(find.byKey(const ValueKey('remote-retry-video')));
    await tester.pump();
    await tester.pump();
    await tester.pump();
    expect(host.started, 3);
    expect(_statusOf(tester), contains('Connecting'));
    expect(_statusOf(tester), isNot(contains('Live')));
    expect(_pictureOf(tester), contains('Connecting'));
    expect(_pictureOf(tester), isNot(contains('Live')));
    host.emit(textureId: 3);
    await tester.pump();
    await tester.pump();
    expect(_statusOf(tester), contains('Live'));
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('reconnect keeps live Chinese input, blocks on focus, and needs explicit send',
      (tester) async {
    final host = _RecoveryHost();
    host.install(tester.binding);
    await _pumpPage(tester, host);
    await tester.tap(find.byKey(const ValueKey('remote-keyboard-toggle')));
    await tester.pump();
    await tester.pump();
    final field = find.byKey(const ValueKey('mac-desktop-keyboard'));
    expect(field, findsOneWidget);
    await tester.showKeyboard(field);
    // Uncommitted pinyin stays local.
    tester.testTextInput.updateEditingValue(const TextEditingValue(
      text: '\u200bni',
      selection: TextSelection.collapsed(offset: 3),
      composing: TextRange(start: 1, end: 3),
    ));
    await tester.pump();
    expect(host.textEvents, isEmpty);

    // Network reconnect while typing: pause then resume the app lifecycle.
    await _backgroundAndResume(tester);
    expect(host.started, 2);
    expect(find.textContaining('Input paused · Check target again'), findsOneWidget);
    expect(host.textEvents, isEmpty);
    expect(tester.widget<TextField>(field).controller!.text, contains('ni'));

    host.emit(textureId: 2);
    await tester.pump();
    await tester.pump();
    expect(find.textContaining('Input paused · Check target again'), findsOneWidget);
    expect(host.textEvents, isEmpty);

    // Focus moved on the Mac: reconfirming fails and nothing is sent or lost.
    final beforeProbe = host.inputCalls.length;
    host.editor = const {'mode': 'unavailable'};
    await tester.tap(find.textContaining('Input paused · Check target again'));
    await tester.pump();
    await tester.pump();
    expect(host.actionsSince(beforeProbe)
        .where((e) => e['type'] == 'openEditor'), hasLength(1));
    expect(find.textContaining('Click a Mac field and try again'), findsOneWidget);
    expect(host.textEvents, isEmpty);
    expect(tester.widget<TextField>(field).controller!.text, contains('ni'));

    // Focus confirmed on the Mac again (new target): kept text becomes a
    // reviewable draft; it is never pasted automatically.
    host.editor = const {
      'mode': 'live',
      'reason': 'text_unavailable',
      'target': 'field-2',
      'app': 'Fixture',
    };
    await tester.tap(find.textContaining('Input paused · Check target again'));
    await tester.pump();
    await tester.pump();
    await tester.pump();
    expect(find.textContaining('Input paused · Check target again'), findsNothing);
    expect(host.textEvents, isEmpty);
    expect(find.byKey(const ValueKey('send-mac-text')), findsOneWidget);
    expect(tester.widget<TextField>(field).controller!.text, contains('ni'));

    await tester.tap(find.byKey(const ValueKey('send-mac-text')));
    await tester.pump();
    await tester.pump();
    await tester.pump();
    final pasted = host.textEvents;
    expect(pasted, hasLength(1));
    expect(pasted.single['type'], 'paste');
    expect(pasted.single['text'], 'ni');
    expect(pasted.single['target'], 'field-2');
    expect(pasted.single['seq'], 1);
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('same live target after reconnect asks to confirm Mac focus before sending',
      (tester) async {
    final host = _RecoveryHost();
    host.install(tester.binding);
    await _pumpPage(tester, host);
    await tester.tap(find.byKey(const ValueKey('remote-keyboard-toggle')));
    await tester.pump();
    await tester.pump();
    final field = find.byKey(const ValueKey('mac-desktop-keyboard'));
    await tester.showKeyboard(field);
    tester.testTextInput.updateEditingValue(const TextEditingValue(
      text: '\u200bni',
      selection: TextSelection.collapsed(offset: 3),
      composing: TextRange(start: 1, end: 3),
    ));
    await tester.pump();
    expect(host.textEvents, isEmpty);

    await _backgroundAndResume(tester);
    host.emit(textureId: 2);
    await tester.pump();
    await tester.pump();
    // Host keeps the same target token: the live field stays mounted.
    await tester.tap(find.textContaining('Input paused · Check target again'));
    await tester.pump();
    await tester.pump();
    await tester.pump();
    expect(find.byKey(const ValueKey('remote-keyboard-confirm-focus')),
        findsOneWidget);
    // The IME may still finish composing locally, but nothing reaches the Mac.
    expect(tester.widget<TextField>(field).readOnly, isFalse);
    expect(host.textEvents, isEmpty);
    tester.testTextInput.updateEditingValue(const TextEditingValue(
      text: '\u200b你好',
      selection: TextSelection.collapsed(offset: 3),
    ));
    await tester.pump();
    expect(host.textEvents, isEmpty, reason: 'candidate waits for focus confirmation');
    expect(tester.widget<TextField>(field).controller!.text, contains('你好'));
    await tester.tap(find.byKey(const ValueKey('remote-keyboard-confirm-focus')));
    await tester.pump();
    await tester.pump();
    await tester.pump();
    expect(host.textEvents, hasLength(1));
    expect(host.textEvents.single['type'], 'text');
    expect(host.textEvents.single['text'], '你好');
    expect(host.textEvents.single['target'], 'field-1');
    expect(host.textEvents.single['seq'], 1);
    expect(find.byKey(const ValueKey('remote-keyboard-confirm-focus')),
        findsNothing);
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('synced editor keeps unsent Chinese draft across reconnect and asks before reload',
      (tester) async {
    final host = _RecoveryHost();
    host.editor = const {
      'mode': 'sync',
      'app': 'Fixture',
      'target': 'edit-1',
      'text': '原文',
      'start': 2,
      'count': 0,
    };
    host.install(tester.binding);
    await _pumpPage(tester, host);
    await tester.tap(find.byKey(const ValueKey('remote-keyboard-toggle')));
    await tester.pump();
    await tester.pump();
    final editor = find.byKey(const ValueKey('mac-synced-editor'));
    expect(editor, findsOneWidget);
    await tester.showKeyboard(editor);
    tester.testTextInput.updateEditingValue(const TextEditingValue(
      text: '原文ni',
      selection: TextSelection.collapsed(offset: 4),
      composing: TextRange(start: 2, end: 4),
    ));
    await tester.pump(const Duration(milliseconds: 120));
    expect(host.textEvents, isEmpty);

    await _backgroundAndResume(tester);
    expect(host.started, 2);
    host.emit(textureId: 2);
    await tester.pump();
    await tester.pump();
    // Still paused after the picture returns; the draft stays local.
    expect(find.textContaining('Check Mac before reloading'), findsOneWidget);
    expect(tester.widget<TextField>(editor).controller!.text, '原文ni');
    expect(tester.widget<TextField>(editor).readOnly, isTrue);
    expect(host.textEvents, isEmpty);

    // Reload asks before discarding the unsynced text; Cancel keeps it.
    await tester.tap(find.byKey(const ValueKey('remote-reload')));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 300));
    expect(find.text('Reload from Mac?'), findsOneWidget);
    expect(find.textContaining('unsynced phone edits'), findsOneWidget);
    await tester.tap(find.text('Cancel'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 300));
    expect(tester.widget<TextField>(editor).controller!.text, '原文ni');
    expect(host.textEvents, isEmpty);

    // Keep the picture fresh, then confirm reload: it re-probes the Mac target
    // and loads fresh Mac text; the old draft is never sent as an edit.
    host.emit(textureId: 2);
    await tester.pump();
    host.editor = const {
      'mode': 'sync',
      'app': 'Fixture',
      'target': 'edit-2',
      'text': 'Mac 新文字',
      'start': 0,
      'count': 0,
    };
    await tester.tap(find.byKey(const ValueKey('remote-reload')));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 300));
    await tester.tap(find.descendant(
        of: find.byType(AlertDialog),
        matching: find.widgetWithText(TextButton, 'Reload')));
    await tester.pump();
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 300));
    final reloaded = find.byKey(const ValueKey('mac-synced-editor'));
    expect(reloaded, findsOneWidget);
    expect(tester.widget<TextField>(reloaded).controller!.text, 'Mac 新文字');
    expect(host.textEvents, isEmpty);
    await tester.pumpWidget(const SizedBox());
  });
}
