// Only the transport is replaced. These tests exercise the actual paired
// sidebar, phone pane, transcript, draft, consent and receipt controllers.
import 'dart:async';
import 'dart:io';
import 'dart:ui' as ui;

import 'package:flutter/foundation.dart'
    show debugDefaultTargetPlatformOverride;
import 'package:openmausbot_flutter/widgets/m502_phonechat_content.dart';
import 'package:flutter/rendering.dart' show RenderRepaintBoundary;
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:openmausbot_flutter/core/moze_bridge.dart';
import 'package:openmausbot_flutter/features/iui/iui_card.dart';
import 'package:openmausbot_flutter/widgets/moze_chat_composer.dart';
import 'package:openmausbot_flutter/widgets/moze_theme.dart';
import 'package:openmausbot_flutter/widgets/paired_phone_workspace.dart';

const _screen = ValueKey('phone-503-screenshot');
const _summary = 'Checking travel times and transfer options.';
const _body = 'Start at **Kyoto Station** at 08:15.';
const _part = '\n\n~~~intelligence-ui\n{"kind":"tasks","title":"Morning plan",';
const _rest = '"items":[{"label":"Take the local train","done":false}]}\n~~~';
final _run = 'd' * 64;
const _other = 'tokyo';
Finder _key(String key) => find.byKey(ValueKey(key));
const _question = 'Can you plan the first morning in Kyoto?';
const _chat = 'weekend';
const _phone = 'phone503';
const _bot = 'guide';
int _serial = 0;
String _token(int n) =>
    'a66b498f-8204-40fb-85c9-${n.toString().padLeft(12, '0')}';

class _Fixture {
  _Fixture(this.t);
  final WidgetTester t;
  final c = MozeInlinePhoneController();
  final grant = _token(++_serial);
  bool progress = true, allowed = true, busy = true, stopFails = false;
  bool waiting = false, append = false, denyProgress = false;
  String text = '', summary = _summary;
  String cursor = 'a' * 64;
  String revision = 'f' * 64;
  // PhoneChatProgress maps search tools to the allowed public label.
  String task = '检索';
  String? answer;
  final controls = <String, Object?>{};
  Completer<void>? hold;
  String? holdFor;
  String? stopRun;
  String question = _question;
  int historyLength = 0;
  Iterable<Map> calls(String kind, [String room = _chat]) =>
      tickets.values.where((entry) =>
          entry['kind'] == 'chat.$kind' &&
          (entry['body'] as Map)['threadId'] == room);
  TextEditingController get editor =>
      t.widget<TextField>(find.byType(TextField).last).controller!;
  String get publicText =>
      t.widget<Text>(_key('inline-progress-summary')).data!;
  String get liveText =>
      t.widget<MozePairedMessageContent>(_key('inline-progress-body')).text;
  MozeComposerActions get action =>
      t.widget<MozeComposerActions>(find.byType(MozeComposerActions));
  final methods = <String>[];
  final tickets = <String, Map>{};
  Future<Object?> native(MethodCall call) async {
    methods.add(call.method);
    final a = call.arguments is Map ? call.arguments as Map : const {};
    switch (call.method) {
      case 'getActiveWorkspace':
        return {'mode': 'local', 'id': null};
      case 'getPhoneAccessState':
        return {
          'supported': true,
          'enabled': true,
          'tls': true,
          'pairedPhones': [
            {'id': _phone, 'name': 'PKC110', 'connected': true}
          ]
        };
      case 'getPhoneRelayState':
        return {
          'v': 1,
          'deviceId': _phone,
          'connected': true,
          'delegated': allowed,
          if (progress) 'progress': true,
          'grantId': grant,
          'scopes': ['chat'],
          'expiresAt': DateTime.now().millisecondsSinceEpoch + 1200000
        };
      case 'getPairedPhoneSnapshot':
        return {
          'v': 1,
          'deviceId': _phone,
          'snapshotId': _token(42),
          'remainingMs': 300000,
          'rows': [
            {
              'kind': 'bot',
              'id': _bot,
              'title': 'Trip planner',
              'unread': false,
              'busy': false
            },
            {
              'kind': 'thread',
              'id': _chat,
              'botId': _bot,
              'title': 'Kyoto in the morning',
              'unread': false,
              'busy': busy,
              'updatedAt': 1797207060000
            },
            {
              'kind': 'thread',
              'id': _other,
              'botId': _bot,
              'title': 'Tokyo museums',
              'unread': false,
              'busy': false,
              'updatedAt': 1797206040000
            },
          ]
        };
      case 'readRelayOutbox':
        return {'storageId': 'a' * 64, 'rev': '', 'value': null};
      case 'writeRelayOutbox':
        return a['value'] == null ? '' : 'e' * 64;
      case 'requestPhoneRelay':
        final id = _token(100 + tickets.length);
        tickets[id] = a;
        return {'v': 1, 'id': id};
      case 'readPhoneRelay':
        final ticket = tickets[a['requestId']]!;
        final payload = ticket['body'] as Map;
        expectSync(ticket['id'], _phone);
        expectSync(ticket['grantId'], grant);
        expectSync(payload['botId'], _bot);
        final name = payload['threadId'] as String;
        final here = name == _chat;
        final running = busy && here;
        Map ok(Map data) => {'v': 1, 'status': 'ok', 'body': data};
        switch (ticket['kind']) {
          case 'chat.read':
            return ok({
              'title': here ? 'Kyoto in the morning' : 'Tokyo museums',
              'draft': '',
              'anchor': null,
              if (progress) 'revision': revision,
              'messages': [
                for (int i = 0; i < historyLength; i++)
                  {
                    'id': 'previous$i',
                    'role': 'assistant',
                    'text': 'Earlier answer $i. ' * 5
                  },
                {
                  'id': 'u',
                  'role': 'user',
                  'text': here ? question : 'Museum hours'
                },
                if (here && answer != null)
                  {'id': 'a', 'role': 'assistant', 'text': answer},
              ]
            });
          case 'chat.progress':
            final prior = payload['cursor'] as String;
            final changed = prior != cursor;
            final data = <String, Object?>{
              'cursor': cursor,
              'revision': revision,
              'changed': changed,
              'busy': running,
              'runId': running && !waiting ? _run : '',
              'messageId': running && !waiting ? 'a' : '',
              'thinking': running && changed ? summary : '',
              'text': running && changed ? text : '',
              'tools': [
                if (running && changed && task.isNotEmpty)
                  {
                    'id': 'search',
                    'name': task,
                    'status': append ? 'done' : 'running'
                  },
              ],
              'elapsedMs': running ? 1200 : 0,
              if (append && changed) ...{'append': true, 'baseCursor': prior},
              ...controls,
            };
            if (holdFor == name) await hold?.future;
            if (denyProgress) return {'v': 1, 'status': 'denied', 'body': {}};
            return ok(data);
          case 'chat.send':
            return ok({'accepted': true});
          case 'chat.stop':
            stopRun = payload['runId'] as String;
            if (stopFails) return {'v': 1, 'status': 'failed', 'body': {}};
            return ok({'accepted': true});
          case 'chat.anchor':
          case 'chat.draft':
            return ok({'saved': true});
          default:
            fail('Unexpected operation: $ticket');
        }
      default:
        return null;
    }
  }

  Future<void> step([int ms = 100]) async {
    await t.pump(Duration(milliseconds: ms));
    for (int i = 0; i < 3; i++) {
      await t.pump(const Duration(milliseconds: 5));
    }
  }

  Future<void> select(String room) async {
    expect(c.openThread(deviceId: _phone, botId: _bot, threadId: room), isTrue);
    await step(10);
  }

  Future<void> show({bool narrow = false, bool dark = false}) async {
    debugDefaultTargetPlatformOverride = TargetPlatform.macOS;
    t.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    t.view.devicePixelRatio = 1;
    t.view.physicalSize = narrow ? const Size(320, 430) : const Size(1120, 760);
    final messenger = t.binding.defaultBinaryMessenger;
    messenger.setMockMethodCallHandler(mozeFrontendChannel, native);
    addTearDown(() {
      messenger.setMockMethodCallHandler(mozeFrontendChannel, null);
      t.view.resetPhysicalSize();
      t.view.resetDevicePixelRatio();
      debugDefaultTargetPlatformOverride = null;
    });
    if (Platform.environment.containsKey('MOZE_503_PHONE_SHOTS')) {
      await t.runAsync(() async {
        await (FontLoader('MaterialIcons')
              ..addFont(rootBundle.load('fonts/MaterialIcons-Regular.otf')))
            .load();
        for (final family in ['GoogleSans', 'NotoSansSC']) {
          await (FontLoader(family)
                ..addFont(rootBundle.load('assets/fonts/$family-Variable.ttf')))
              .load();
        }
      });
    }
    c.selectDevice(_phone);
    final pane =
        MozeInlinePhonePane(controller: c, fallback: const Text('This Mac'));
    await t.pumpWidget(RepaintBoundary(
        key: _screen,
        child: MaterialApp(
          debugShowCheckedModeBanner: false,
          theme: buildMozeTheme(dark ? Brightness.dark : Brightness.light,
              amoled: false, platform: TargetPlatform.macOS),
          builder: (context, child) => MediaQuery(
              data: MediaQuery.of(context).copyWith(
                  textScaler: TextScaler.linear(narrow ? 2 : 1),
                  disableAnimations: narrow),
              child: child!),
          home: Scaffold(
              body: Row(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                if (!narrow)
                  SizedBox(
                      width: 254,
                      child: SingleChildScrollView(
                          child: MozeInlinePhoneSidebar(
                              controller: c, onOpen: () {}, onManage: () {}))),
                Expanded(child: pane),
              ])),
        )));
    await step(10);
    await select(_chat);
    await step(420);
  }

  Future<void> snap(String name) async {
    final dir = Platform.environment['MOZE_503_PHONE_SHOTS'];
    if (dir == null) return;
    final layer = t.renderObject<RenderRepaintBoundary>(find.byKey(_screen));
    await t.runAsync(() async {
      final img = await layer.toImage(pixelRatio: 1.5);
      try {
        final b = await img.toByteData(format: ui.ImageByteFormat.png);
        await File('$dir/$name.png').writeAsBytes(b!.buffer.asUint8List());
      } finally {
        img.dispose();
      }
    });
  }

  Future<void> finish({int sends = 0}) async {
    await t.pumpWidget(const SizedBox.shrink());
    c.dispose();
    await t.pump();
    expect(t.takeException(), isNull);
    expect(
        methods.where({
          'sendChatMessage',
          'openExternalUrl',
          'pressChatWidget',
          'getWidgetState',
          'getWidgetPayload',
          'saveWidgetState',
          'openIuiHtml'
        }.contains),
        isEmpty);
    expect(calls('send'), hasLength(sends));
    for (final ticket in tickets.values) {
      expect(ticket['id'], _phone);
      expect(ticket['grantId'], grant);
      expect((ticket['body'] as Map)['botId'], _bot);
    }
  }
}

void main() {
  for (final dark in [false, true]) {
    testWidgets('503 paired live visual $dark', (t) async {
      final f = _Fixture(t)..text = _body + _part + _rest;
      await f.show(dark: dark);
      expect(_key('inline-phone-chat'), findsOneWidget);
      await f.snap(dark ? 'paired-stream-dark' : 'paired-stream-light');
      expect(f.publicText, _summary);
      expect(find.byType(FlutterIuiCard), findsOneWidget);
      expect(find.textContaining('Search ·'), findsOneWidget);
      expect(find.textContaining('"kind":"tasks"'), findsNothing);
      expect(f.action.commands.busy, isTrue);
      await f.finish();
    });
  }
  testWidgets(
      'cursor suffix, partial ITUI, timer, collapse, settlement without duplicate history',
      (t) async {
    final f = _Fixture(t)..text = _body;
    await f.show();
    final input = f.editor;
    expect(f.publicText, _summary);
    expect(f.liveText, _body);
    await f.snap('paired-summary');
    final start = t.widget<Text>(_key('inline-progress-elapsed')).data!;
    await t.tap(_key('inline-progress-toggle'));
    await f.step(1050);
    expect(_key('inline-progress-summary'), findsNothing);
    expect(t.widget<Text>(_key('inline-progress-elapsed')).data, isNot(start));
    f
      ..cursor = 'b' * 64
      ..append = true
      ..text = _part
      ..summary = ' Then checking arrivals.';
    await f.step();
    expect(_key('inline-progress-summary'), findsNothing);
    expect(f.liveText, _body + _part);
    expect(find.byType(IuiStreamingPlaceholder), findsOneWidget);
    await f.snap('paired-partial-itui');
    expect(find.textContaining('"kind":"tasks"'), findsNothing);
    expect(find.textContaining('Search · Done'), findsOneWidget);
    await t.tap(_key('inline-progress-toggle'));
    await f.step(260);
    expect(f.publicText, '$_summary Then checking arrivals.');
    f
      ..cursor = 'c' * 64
      ..text = _rest
      ..summary = '';
    await f.step();
    expect(f.liveText, _body + _part + _rest);
    expect(find.byType(FlutterIuiCard), findsOneWidget);
    expect(find.byType(IuiStreamingPlaceholder), findsNothing);
    expect(f.editor, same(input));
    await f.snap('paired-complete-itui');
    expect(f.calls('read'), hasLength(1));
    f
      ..busy = false
      ..cursor = 'e' * 64
      ..revision = 'e' * 64
      ..answer = _body + _part + _rest
      ..append = false;
    await f.step(300);
    await f.step(1700);
    expect(_key('inline-live'), findsNothing);
    expect(f.action.commands.busy, isFalse);
    expect(find.byType(FlutterIuiCard), findsOneWidget);
    expect(f.calls('read'), hasLength(2));
    expect(f.c.visibleMessages().last['text'], f.answer);
    await f.snap('paired-result');
    await f.finish();
  });
  testWidgets('stop binds a real turn once and leaves next IME draft untouched',
      (t) async {
    final f = _Fixture(t)..waiting = true;
    await f.show();
    expect(_key('inline-progress-wait'), findsOneWidget);
    expect(f.calls('stop'), isEmpty);
    f
      ..waiting = false
      ..cursor = 'b' * 64;
    await f.step();
    const composing = TextEditingValue(
        text: '拼音',
        selection: TextSelection.collapsed(offset: 2),
        composing: TextRange(start: 0, end: 2));
    f.editor.value = composing;
    final stop = f.action.commands.onStop;
    stop();
    stop();
    await f.step();
    expect(f.stopRun, _run);
    expect(f.calls('stop'), hasLength(1));
    expect(_key('inline-progress-wait'), findsOneWidget);
    expect(f.editor.value, composing);
    f
      ..busy = false
      ..cursor = 'c' * 64
      ..answer = 'Stopped';
    await f.step();
    expect(f.action.commands.busy, isFalse);
    expect(f.editor.value, composing);
    await f.finish();
  });
  testWidgets('stop refusal preserves controls and editor; no automated retry',
      (t) async {
    final f = _Fixture(t)..stopFails = true;
    await f.show();
    f.action.commands.onStop();
    await f.step(450);
    expect(f.calls('stop'), hasLength(1));
    expect(f.action.commands.busy, isTrue);
    expect(_key('inline-progress-wait'), findsNothing);
    await f.finish();
  });
  testWidgets(
      'read-only warm switch revalidates digest without a second full read',
      (t) async {
    final f = _Fixture(t)..busy = false;
    await f.show();
    await f.select(_other);
    expect(f.c.visibleMessages().single['text'], 'Museum hours');
    f
      ..holdFor = _chat
      ..hold = Completer<void>();
    await f.select(_chat);
    expect(_key('inline-cache-preview'), findsOneWidget);
    expect(find.text(_question), findsOneWidget);
    expect(find.byType(TextField), findsNothing);
    expect(f.c.visibleMessages(), isEmpty);
    f.hold!.complete();
    await f.step();
    expect(_key('inline-cache-preview'), findsNothing);
    expect(f.c.visibleMessages().single['text'], _question);
    expect(f.calls('read'), hasLength(1));
    await f.select(_other);
    f
      ..question = 'Revised question'
      ..revision = 'b' * 64
      ..cursor = 'c' * 64;
    await f.select(_chat);
    expect(f.c.visibleMessages().single['text'], 'Revised question');
    expect(f.calls('read'), hasLength(2));
    await f.finish();
  });
  testWidgets('late response for the old room never mutates the new room',
      (t) async {
    final f = _Fixture(t)
      ..holdFor = _chat
      ..hold = Completer<void>()
      ..text = 'late content';
    await f.show();
    expect(f.calls('progress'), hasLength(1));
    await f.select(_other);
    f.hold!.complete();
    await f.step();
    expect(f.c.visibleMessages().single['text'], 'Museum hours');
    expect(_key('inline-live'), findsNothing);
    expect(f.calls('read', _other), hasLength(1));
    await f.finish();
  });
  testWidgets(
      'authorization loss during a suspended progress frame clears current and cached rooms',
      (t) async {
    final f = _Fixture(t)..busy = false;
    await f.show();
    await f.select(_other);
    f
      ..holdFor = _chat
      ..hold = Completer<void>();
    await f.select(_chat);
    expect(_key('inline-cache-preview'), findsOneWidget);
    f.allowed = false;
    f.hold!.complete();
    await f.step();
    expect(_key('inline-phone-chat'), findsNothing);
    expect(f.c.visibleMessages(), isEmpty);
    f.allowed = true;
    await f.c.refresh();
    await f.step();
    f.hold = Completer<void>();
    await f.select(_chat);
    expect(_key('inline-cache-preview'), findsNothing);
    expect(f.calls('read'), hasLength(2));
    f.hold!.complete();
    await f.step();
    await f.finish();
  });
  for (final mode in [
    'invalid delta',
    'unprojected key',
    'unknown tool input',
    'wrong run',
    'oversize'
  ]) {
    testWidgets(
        'invalid frame is fail-closed with blank-cursor recovery: $mode',
        (t) async {
      final f = _Fixture(t)..text = 'first';
      await f.show();
      f
        ..append = true
        ..text = 'untrusted'
        ..cursor = 'b' * 64;
      switch (mode) {
        case 'invalid delta':
          f.controls['baseCursor'] = 'f' * 64;
        case 'unprojected key':
          f.controls['internal'] = 'not permitted';
        case 'unknown tool input':
          f.controls['tools'] = [
            {'id': 't', 'name': 'unsafe', 'status': 'running', 'input': 'no'}
          ];
        case 'wrong run':
          f.controls['runId'] = 'e' * 64;
        case 'oversize':
          f.controls['text'] = '字' * 44000;
      }
      await f.step();
      expect(_key('inline-live'), findsNothing);
      expect(_key('inline-stale'), findsOneWidget);
      expect(f.action.commands.busy, isFalse);
      expect(f.c.visibleMessages().single['text'], _question);
      final badAt = f.calls('progress').length;
      f
        ..append = false
        ..text = 'recovered';
      f.controls.clear();
      await f.step(220);
      expect(
          (f.calls('progress').elementAt(badAt)['body'] as Map)['cursor'], '');
      expect(f.liveText, 'recovered');
      expect(_key('inline-stale'), findsNothing);
      await f.finish();
    });
  }
  testWidgets('explicit grant denial removes the run immediately', (t) async {
    final f = _Fixture(t);
    await f.show();
    f.denyProgress = true;
    await f.step();
    expect(_key('inline-phone-chat'), findsNothing);
    expect(f.c.visibleMessages(), isEmpty);
    await f.finish();
  });
  testWidgets('read-only partial history and active tail render once',
      (t) async {
    final f = _Fixture(t)
      ..text = 'Updated response'
      ..answer = 'First part';
    await f.show();
    expect(find.byType(MozePairedMessageContent), findsNWidgets(2));
    expect(find.byKey(const ValueKey(('inline-message', 'a'))), findsNothing);
    expect(f.liveText, 'Updated response');
    f
      ..busy = false
      ..cursor = 'b' * 64
      ..answer = 'Updated response';
    await f.step();
    expect(_key('inline-live'), findsNothing);
    expect(f.c.visibleMessages().last['text'], 'Updated response');
    await f.finish();
  });
  testWidgets('legacy phone keeps the original snapshot route', (t) async {
    final f = _Fixture(t)
      ..progress = false
      ..busy = false;
    await f.show();
    await f.step(3300);
    expect(f.calls('read'), hasLength(2));
    expect(f.calls('progress'), isEmpty);
    expect(_key('inline-live'), findsNothing);
    await f.finish();
  });
  testWidgets(
      '320dp dark 200% and reduced motion tolerate long live text and tool status',
      (t) async {
    final f = _Fixture(t)
      ..summary = 'Checking the shared document. ' * 25
      ..task = 'x' * 64
      ..text = 'Result ' * 120;
    await f.show(narrow: true, dark: true);
    expect(f.publicText, f.summary);
    expect(f.liveText, f.text);
    expect(find.textContaining(f.task), findsNothing);
    expect(find.textContaining('Tool ·'), findsOneWidget);
    await f.finish();
  });
  testWidgets(
      'the last painted suffix survives a lagging history commit without duplicate turns',
      (t) async {
    final f = _Fixture(t)..text = 'Public ending';
    await f.show();
    f
      ..busy = false
      ..cursor = 'b' * 64;
    await f.step();
    expect(f.action.commands.busy, isFalse);
    expect(t.widget<MozePairedMessageContent>(_key('inline-finishing')).text,
        'Public ending');
    expect(f.c.visibleMessages().single['text'], _question);
    expect(f.calls('read'), hasLength(2));
    f.answer = 'Public ending';
    await f.step(300);
    expect(_key('inline-finishing'), findsNothing);
    expect(f.c.visibleMessages().last['text'], 'Public ending');
    expect(f.calls('read'), hasLength(3));
    await f.step(2000);
    expect(f.calls('read'), hasLength(3));
    await f.finish();
  });
  testWidgets(
      'reading history does not follow or acknowledge a streaming reply',
      (t) async {
    final f = _Fixture(t)
      ..text = 'This is still arriving.'
      ..historyLength = 17;
    await f.show();
    final scroll =
        t.widget<SingleChildScrollView>(_key('inline-transcript')).controller!;
    expect(scroll.position.maxScrollExtent, greaterThan(200));
    scroll.jumpTo(65);
    await f.step();
    final before = scroll.position.pixels;
    f
      ..cursor = 'b' * 64
      ..append = true
      ..text = ' Another line.\n' * 24
      ..summary = '';
    await f.step(650);
    expect(scroll.position.pixels, closeTo(before, 1));
    expect(_key('inline-latest'), findsOneWidget);
    expect(
        f.calls('anchor').where((a) => (a['body'] as Map)['messageId'] == 'a'),
        isEmpty);
    await t.tap(_key('inline-latest'));
    await f.step();
    expect(scroll.position.extentAfter, lessThan(2));
    await f.finish();
  });
  testWidgets(
      'confirmed bookmark stays in its message and leaves no stale notice after a switch',
      (t) async {
    final f = _Fixture(t)..busy = false;
    await f.show();
    await t.tap(find.byKey(const ValueKey(('inline-menu', 'u'))));
    await f.step(550);
    await t.tap(find.text('Bookmark on phone'));
    await f.step(550);
    await f.step(200);
    expect(_key('inline-bookmark-receipt'), findsOneWidget);
    await f.select(_other);
    expect(_key('inline-bookmark-receipt'), findsNothing);
    expect(find.text('Phone reading position saved.'), findsNothing);
    await f.finish();
  });
  testWidgets(
      'cached room is forgotten on backgrounding; a new grant check and read are required',
      (t) async {
    final f = _Fixture(t)..busy = false;
    await f.show();
    await f.select(_other);
    t.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
    t.binding.handleAppLifecycleStateChanged(AppLifecycleState.hidden);
    await f.step();
    expect(_key('inline-phone-chat'), findsNothing);
    expect(f.c.visibleMessages(), isEmpty);
    t.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
    t.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    await f.step();
    f
      ..holdFor = _chat
      ..hold = Completer<void>();
    await f.select(_chat);
    expect(f.calls('read'), hasLength(2));
    expect(_key('inline-cache-preview'), findsNothing);
    f.hold!.complete();
    await f.step();
    await f.finish();
  });

  testWidgets(
      'late phone turn after accepted send wakes fast without duplicate full reads or writes',
      (t) async {
    final f = _Fixture(t)..busy = false;
    await f.show();
    f.editor.text = 'Please continue';
    f.action.commands.submit();
    await f.step(30);
    expect(f.calls('send'), hasLength(1));
    final reads = f.calls('read').length;
    f
      ..busy = true
      ..cursor = 'b' * 64
      ..text = 'Continuing';
    await f.step(160);
    expect(f.publicText, _summary);
    expect(f.liveText, 'Continuing');
    expect(f.calls('read'), hasLength(reads));
    expect(f.editor.text, isEmpty);
    await f.finish(sends: 1);
  });
}
