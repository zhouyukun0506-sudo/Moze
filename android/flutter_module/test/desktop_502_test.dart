import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:openmausbot_flutter/core/moze_bridge.dart';
import 'package:openmausbot_flutter/features/iui/iui_card.dart';
import 'package:openmausbot_flutter/widgets/m502_phonechat_content.dart';
import 'package:openmausbot_flutter/widgets/moze_desk_section.dart';
import 'package:openmausbot_flutter/widgets/moze_desktop_tools.dart';
import 'package:openmausbot_flutter/workspace_desktop_shell.dart';

const _desk = MethodChannel('app.moze.macos/productivity');
const _grip = ValueKey('desk-compare-divider');
const _editor = ValueKey('502-synthetic-editor');
const _seed = <Map<String, Object?>>[
  {
    'threadId': 'flight',
    'botId': 'routes',
    'busy': true,
    'title': 'Private title',
    'unreadCount': 2
  },
  {'threadId': 'notes', 'botId': 'lab', 'title': 'Notes'},
];

MozeDeskTarget _tab(int index) => MozeDeskTarget.local(
    threadId: _seed[index]['threadId'] as String,
    botId: _seed[index]['botId'] as String,
    groupId: null,
    threads: _seed)!;

class _Host {
  Object? width;
  String message = 'Comparison body';
  final writes = <double>[];
  final statuses = <Map>[];
  final selected = <String?>[];
  Future<Object?> command(MethodCall call) async {
    final data = call.arguments as Map;
    switch (data['action']) {
      case 'windows':
        return [];
      case 'readCompareWidth':
        return width;
      case 'writeCompareWidth':
        width = data['width'];
        writes.add(width as double);
        return true;
      case 'status':
        statuses.add(data);
        return true;
      default:
        return null;
    }
  }

  Future<Object?> front(MethodCall call) async {
    if (call.method == 'getPrimaryCore') {
      return {'version': 1, 'mode': 'computerFirst'};
    }
    if (call.method != 'getChatSnapshot') return null;
    final args = call.arguments as Map;
    return {
      'threadId': args['threadId'],
      'botId': args['botId'],
      'groupId': '',
      'messages': [
        {'id': 'm1', 'role': 'assistant', 'text': message}
      ]
    };
  }

  Future<bool> run(WidgetTester tester, String handle) async {
    const codec = StandardMethodCodec();
    final c = Completer<bool>();
    await tester.binding.defaultBinaryMessenger.handlePlatformMessage(
        _desk.name,
        codec.encodeMethodCall(MethodCall('openRunning', handle)),
        (data) =>
            c.complete(data != null && codec.decodeEnvelope(data) == true));
    await tester.pump();
    return c.future;
  }

  void install(WidgetTester tester) {
    debugDefaultTargetPlatformOverride = TargetPlatform.macOS;
    final messenger = tester.binding.defaultBinaryMessenger;
    messenger.setMockMethodCallHandler(_desk, command);
    messenger.setMockMethodCallHandler(mozeFrontendChannel, front);
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(1120, 720);
    addTearDown(() {
      messenger.setMockMethodCallHandler(_desk, null);
      messenger.setMockMethodCallHandler(mozeFrontendChannel, null);
      debugDefaultTargetPlatformOverride = null;
      tester.view.resetDevicePixelRatio();
      tester.view.resetPhysicalSize();
    });
  }

  Widget deck(
    int? index, {
    List<Map<String, Object?>> threads = _seed,
    bool local = true,
    double scale = 1,
    bool reduced = false,
  }) =>
      MaterialApp(
          builder: (context, body) => MediaQuery(
              data: MediaQuery.of(context).copyWith(
                  disableAnimations: reduced,
                  textScaler: TextScaler.linear(scale)),
              child: body!),
          home: Scaffold(
              body: MozeDesktopDeck(
            active: index == null ? null : _tab(index),
            threads: threads,
            ready: true,
            localWorkspace: local,
            onSelect: (t) => selected.add(t?.threadId),
            onNewChat: () {},
            child: const SizedBox.expand(key: _editor),
          )));

  Future<void> start(WidgetTester t, {bool reduced = false}) async {
    await t.pumpWidget(deck(0, reduced: reduced));
    await t.pumpAndSettle();
    await t.pumpWidget(deck(1, reduced: reduced));
    await t.pumpAndSettle();
  }

  Future<void> compare(WidgetTester t) async {
    await t.tap(find.byTooltip('Compare side by side'));
    await t.pumpAndSettle();
    await t.tap(find.text('Private title').last);
    await t.pumpAndSettle();
    expect(find.text('Comparison body'), findsOneWidget);
  }
}

void main() {
  testWidgets('502 sidebar disclosure reverses and remembers its section',
      (t) async {
    final host = _Host()..install(t);
    await t.pumpWidget(const MaterialApp(
        home: Scaffold(
            body: SingleChildScrollView(
                child: MozeDeskSection(
                    name: 'local',
                    title: 'Local workspace',
                    icon: Icons.laptop,
                    child: SizedBox(height: 160, child: Text('Recent')))))));
    await t.tap(find.text('Local workspace'));
    await t.pump();
    await t.pump(const Duration(milliseconds: 45));
    await t.tap(find.text('Local workspace'));
    await t.pumpAndSettle();
    expect(find.text('Recent').hitTestable(), findsOneWidget);
    expect(host.writes, isEmpty);
    await t.pumpWidget(const SizedBox.shrink());
  });

  testWidgets(
      '502 tabs: unread is source-driven; compact 200% keeps every action',
      (t) async {
    final host = _Host()..install(t);
    await host.start(t);
    final indicator = find.byKey(ValueKey(('desk-unread', _tab(0).identity)));
    expect(indicator, findsOneWidget);
    final close = find.byKey(ValueKey(('desk-close', _tab(0).identity)));
    expect(t.getSize(close).width, greaterThanOrEqualTo(44));
    expect(t.getSize(close).height, greaterThanOrEqualTo(44));
    t.view.physicalSize = const Size(420, 550);
    await t.pumpWidget(host.deck(1, scale: 2, threads: [
      {..._seed.first, 'unreadCount': 0, 'title': 'Title ' * 55},
      _seed.last
    ]));
    await t.pumpAndSettle();
    expect(indicator, findsNothing);
    expect(
        find.byTooltip('Compare side by side').hitTestable(), findsOneWidget);
    expect(t.takeException(), isNull);
    await t.pumpWidget(const SizedBox.shrink());
  });

  testWidgets(
      '502 split: drag once, restore width, preserve editor and clamp on resize',
      (t) async {
    final host = _Host()..install(t);
    host.width = 460.0;
    await host.start(t);
    final editor = t.element(find.byKey(_editor));
    await host.compare(t);
    final grip = find.byKey(_grip);
    final before = t.getCenter(grip).dx;
    expect(before, closeTo(659.5, 1));
    final pointer = await t.startGesture(t.getCenter(grip));
    await pointer.moveBy(const Offset(-25, 0));
    await t.pump();
    await pointer.moveBy(const Offset(-80, 0));
    await t.pump();
    expect(t.getCenter(grip).dx, lessThan(before - 65));
    expect(host.writes, isEmpty);
    await pointer.up();
    await t.pumpAndSettle();
    expect(host.writes, hasLength(1));
    final committed = host.writes.last;
    expect(committed, greaterThan(525));
    t.view.physicalSize = const Size(805, 620);
    await t.pumpAndSettle();
    expect(t.getSize(find.byKey(_editor)).width, greaterThanOrEqualTo(400));
    t.view.physicalSize = const Size(420, 590);
    await t.pumpAndSettle();
    await t.tap(find.byTooltip('Switch pane'));
    await t.pumpAndSettle();
    expect(t.element(find.byKey(_editor)), same(editor));
    t.view.physicalSize = const Size(1120, 720);
    await t.pumpAndSettle();
    expect(host.writes, hasLength(1));
    expect(t.getCenter(grip).dx, closeTo(1119.5 - committed, 1));
    await t.tap(find.byTooltip('Close'));
    await t.pump();
    await t.pump(const Duration(milliseconds: 65));
    expect(t.getCenter(grip).dx, greaterThan(1119.5 - committed));
    await t.pumpAndSettle();
    expect(grip, findsNothing);
    expect(t.element(find.byKey(_editor)), same(editor));
    await t.pumpWidget(const SizedBox.shrink());
    await host.start(t);
    await host.compare(t);
    expect(t.getCenter(grip).dx, closeTo(1119.5 - committed, 1));
    expect(t.takeException(), isNull);
    await t.pumpWidget(const SizedBox.shrink());
  });

  testWidgets(
      '502 split: invalid pref rejected, Escape cancels drag, no transient writes',
      (t) async {
    final host = _Host()..install(t);
    host.width = double.infinity;
    await host.start(t, reduced: true);
    await host.compare(t);
    final grip = find.byKey(_grip);
    final baseline = t.getCenter(grip).dx;
    expect(baseline, closeTo(1120 * .56 - .5, 1));
    final pointer = await t.startGesture(t.getCenter(grip));
    await pointer.moveBy(const Offset(24, 0));
    await t.pump();
    await pointer.moveBy(const Offset(70, 0));
    await t.pump();
    expect(t.getCenter(grip).dx, greaterThan(baseline));
    await t.sendKeyEvent(LogicalKeyboardKey.escape);
    await t.pumpAndSettle();
    await pointer.up();
    await t.pumpAndSettle();
    expect(t.getCenter(grip).dx, closeTo(baseline, 1));
    expect(host.writes, isEmpty);
    await t.sendKeyEvent(LogicalKeyboardKey.arrowLeft);
    await t.pumpAndSettle();
    expect(host.writes.last, closeTo(1120 * .44 + 16, .01));
    await t.sendKeyEvent(LogicalKeyboardKey.home);
    await t.pumpAndSettle();
    expect(host.writes.last, 0);
    await t.pumpWidget(const SizedBox.shrink());
  });

  testWidgets(
      '502 read-only comparison: native card, no raw payload or draft submission',
      (t) async {
    final host = _Host()..install(t);
    final fence = String.fromCharCodes([96, 96, 96]);
    host.message = 'Comparison body\n\n${fence}intelligence-ui\n'
        '{"kind":"tasks","title":"Before leaving","items":[{"label":"Collect reserved tickets","done":true}]}'
        '\n$fence';
    await host.start(t);
    await host.compare(t);
    expect(find.byType(FlutterIuiCard), findsOneWidget);
    expect(find.textContaining('"kind":"tasks"', findRichText: true),
        findsNothing);
    final content = t.widget<MozePairedMessageContent>(
        find.byType(MozePairedMessageContent));
    expect(content.messageId, 'm1');
    expect(content.onUseDraft, isNull);
    expect(
        find.ancestor(
            of: find.byType(FlutterIuiCard),
            matching: find
                .byWidgetPredicate((w) => w is IgnorePointer && w.ignoring)),
        findsWidgets);
    expect(t.getTopLeft(find.text('Comparison body')).dy, lessThan(200));
    await t.pumpWidget(const SizedBox.shrink());
  });

  testWidgets(
      '502 native tray: scoped shortcuts reject finished, stale and remote tasks',
      (t) async {
    final host = _Host()..install(t);
    await t.pumpWidget(host.deck(null));
    await t.pumpAndSettle();
    final status = host.statuses.single;
    expect(status['running'], 1);
    expect(status.toString(), isNot(contains('Private title')));
    expect(status.toString(), isNot(contains('flight')));
    final token = ((status['tasks'] as List).single as Map)['handle'] as String;
    expect(await host.run(t, 'run-invalid'), isFalse);
    expect(await host.run(t, token), isTrue);
    expect(host.selected, ['flight']);
    await t.pumpWidget(host.deck(null, threads: [
      {..._seed.first, 'busy': false}
    ]));
    await t.pumpAndSettle();
    expect(await host.run(t, token), isFalse);
    await t.pumpWidget(host.deck(null, local: false));
    await t.pumpAndSettle();
    expect(await host.run(t, token), isFalse);
    expect(host.statuses.last['tasks'], isEmpty);
    expect(host.selected, ['flight']);
    await t.pumpWidget(const SizedBox.shrink());
  });

  testWidgets(
      '502 command palette: keyboard selection and separate source badges',
      (t) async {
    _Host().install(t);
    final calls = <String>[];
    await t.pumpWidget(MaterialApp(
        home: Scaffold(
            body: Builder(
                builder: (context) => TextButton(
                    onPressed: () => showDialog<void>(
                        context: context,
                        builder: (_) => MozeCommandPaletteDialog(entries: [
                              MozeCommandEntry(
                                  title: 'Notes',
                                  subtitle: 'Local',
                                  icon: Icons.folder_open,
                                  onSelect: () => calls.add('a')),
                              MozeCommandEntry(
                                  title: 'Notes',
                                  subtitle: 'Remote',
                                  icon: Icons.phone_android,
                                  fromPhone: true,
                                  onSelect: () => calls.add('b')),
                            ])),
                    child: const Text('Open'))))));
    await t.tap(find.text('Open'));
    await t.pumpAndSettle();
    expect(
        find.byKey(const ValueKey(('desk-source', 0, false))), findsOneWidget);
    expect(
        find.byKey(const ValueKey(('desk-source', 1, true))), findsOneWidget);
    await t.sendKeyEvent(LogicalKeyboardKey.arrowDown);
    await t.pumpAndSettle();
    expect(
        t
            .widget<ListTile>(find.byKey(const ValueKey('command-result-1')))
            .selected,
        isTrue);
    await t.sendKeyEvent(LogicalKeyboardKey.enter);
    await t.pumpAndSettle();
    expect(calls, ['b']);
    await t.pumpWidget(const SizedBox.shrink());
  });
}
