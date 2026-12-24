import 'dart:async';
import 'dart:convert';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:openmausbot_flutter/core/moze_bridge.dart';
import 'package:openmausbot_flutter/main.dart' show FlutterChatPage;

Map<String, Object?> _msg(String id, String text, {String role = 'bot'}) => {
      'id': id,
      'role': role,
      'kind': 'text',
      'text': text,
    };

class _ChatHost {
  List<Map<String, Object?>> messages = [];
  FutureOr<Object?> Function(Map<String, Object?> args, int call)?
      onLoadMessages;
  bool failHistory = false;
  final List<Map<String, Object?>> loadArgs = <Map<String, Object?>>[];
  final List<String> calls = <String>[];

  Future<Object?> onCall(MethodCall call) async {
    calls.add(call.method);
    final raw = call.arguments is Map
        ? Map<String, Object?>.from(call.arguments as Map)
        : <String, Object?>{};
    switch (call.method) {
      case 'getActiveWorkspace':
        return {'mode': 'local', 'workspaceEpoch': 2};
      case 'getChatSnapshot':
        return {
          'ownerName': 'Scout',
          'botId': 'bot',
          'groupId': '',
          'threadId': 'a',
          'threads': [
            {'threadId': 'a', 'title': 'Alpha'},
          ],
          'messages': messages,
          'busy': false,
        };
      case 'getChatDraft':
        return '';
      case 'getChatAttachmentsDraft':
        return const <Object?>[];
      case 'saveChatDraft':
      case 'saveChatAttachmentsDraft':
        return null;
      case 'loadChatMessages':
        loadArgs.add(raw);
        if (failHistory) {
          throw PlatformException(code: 'offline', message: 'offline');
        }
        if (onLoadMessages != null) {
          return onLoadMessages!(raw, loadArgs.length - 1);
        }
        return {'messages': messages, 'hasMore': false};
      default:
        return null;
    }
  }
}

Widget _app({required Widget home}) => MaterialApp(
      locale: const Locale('en'),
      supportedLocales: const [Locale('en'), Locale('zh')],
      localizationsDelegates: GlobalMaterialLocalizations.delegates,
      home: home,
    );

List<Map<String, Object?>> _shortThread(int count) => [
      for (var i = 1; i <= count; i++)
        _msg('m$i',
            'Synthetic message $i: isolated reading regression row with stable short text.'),
    ];

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  final messenger =
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
  late _ChatHost host;

  setUp(() {
    host = _ChatHost();
    FlutterChatPage.activeDraftCount = 0;
    messenger.setMockMethodCallHandler(mozeFrontendChannel, host.onCall);
  });

  tearDown(() {
    messenger.setMockMethodCallHandler(mozeFrontendChannel, null);
    FlutterChatPage.activeDraftCount = 0;
  });

  Future<void> settle(WidgetTester t, {int pumps = 30}) async {
    await t.pump();
    for (var i = 0; i < pumps; i++) {
      await t.pump(const Duration(milliseconds: 40));
    }
  }

  ScrollController transcript(WidgetTester t) => t
      .widget<ListView>(find.byKey(const ValueKey('transcript:a')))
      .controller!;

  Rect listRect(WidgetTester t) =>
      t.getRect(find.byKey(const ValueKey('transcript:a')));

  Future<List<(String?, double)>> mount(
    WidgetTester t, {
    String? anchor,
    double fraction = 0.5,
  }) async {
    final reported = <(String?, double)>[];
    t.view.devicePixelRatio = 1;
    t.view.physicalSize = const Size(420, 760);
    addTearDown(t.view.resetPhysicalSize);
    addTearDown(t.view.resetDevicePixelRatio);
    await t.pumpWidget(_app(
      home: FlutterChatPage(
        botId: 'bot',
        threadId: 'a',
        initialReadingAnchor: anchor,
        initialReadingFraction: fraction,
        onReadingPosition: (a, f) => reported.add((a, f)),
      ),
    ));
    return reported;
  }

  bool inside(Rect outer, Rect inner) =>
      inner.top >= outer.top - 1 && inner.bottom <= outer.bottom + 1;

  group('602 items 07-11: reading anchor restore does not drift', () {
    testWidgets(
        '40 short messages: anchor 21 restore keeps 20/21/22 visible, commits 21 (not a visible edge row), five exit/re-enter cycles never drift',
        (tester) async {
      final watch = Stopwatch()..start();
      final records = <Map<String, Object?>>[];
      String? savedAnchor = 'm21';
      double savedFraction = 0.5;
      for (var cycle = 1; cycle <= 5; cycle++) {
        host = _ChatHost()..messages = _shortThread(40);
        messenger.setMockMethodCallHandler(mozeFrontendChannel, host.onCall);
        final reported = await mount(tester,
            anchor: savedAnchor, fraction: savedFraction);
        await settle(tester);
        final list = listRect(tester);
        final r21 = tester.getRect(find.textContaining('Synthetic message 21:'));
        final r20 = tester.getRect(find.textContaining('Synthetic message 20:'));
        final r22 = tester.getRect(find.textContaining('Synthetic message 22:'));
        final firstLayoutOffset = transcript(tester).offset;
        expect(inside(list, r21), isTrue,
            reason: 'cycle $cycle target 21 fully readable');
        expect(inside(list, r20), isTrue,
            reason: 'cycle $cycle neighbor 20 visible');
        expect(inside(list, r22), isTrue,
            reason: 'cycle $cycle neighbor 22 visible');
        expect(reported, isNotEmpty);
        expect(reported.last.$1, 'm21',
            reason: 'cycle $cycle must commit target 21, not the '
                'topmost visible row or a neighbor');
        expect(FlutterChatPage.activeReadingAnchor, 'm21');
        records.add({
          'input_anchor': savedAnchor,
          'cycle': cycle,
          'first_layout_offset': firstLayoutOffset,
          'target_bounds': [r21.left, r21.top, r21.right, r21.bottom],
          'neighbor_20_visible': inside(list, r20),
          'neighbor_22_visible': inside(list, r22),
          'committed_anchor': reported.last.$1,
          'committed_fraction': reported.last.$2,
          'next_read_anchor': FlutterChatPage.activeReadingAnchor,
          't_ms': watch.elapsedMilliseconds,
        });
        savedAnchor = FlutterChatPage.activeReadingAnchor;
        savedFraction =
            transcript(tester).offset /
                (transcript(tester).position.maxScrollExtent == 0
                    ? 1
                    : transcript(tester).position.maxScrollExtent);
        // Normal exit / dispose.
        await tester.pumpWidget(const SizedBox.shrink());
        await tester.pump();
      }
      expect(records.map((r) => r['committed_anchor']).toSet(), {'m21'});
      // ignore: avoid_print
      print('reading-position-regression ${jsonEncode(records)}');
    });

    testWidgets(
        'long target message restores to its first readable segment near the top and commits the target id',
        (tester) async {
      final lines = <String>[
        'LONG_START first readable paragraph of the long synthetic message.',
        for (var i = 1; i <= 70; i++)
          'long synthetic paragraph $i with wrapped body text for layout growth.',
        'LONG_END final paragraph must not be the restored position.',
      ];
      host.messages = [
        for (var i = 1; i <= 26; i++)
          if (i == 12)
            _msg('m12', lines.join('\n'))
          else
            _msg('m$i', 'Short row $i around the long message.'),
      ];
      final reported = await mount(tester, anchor: 'm12', fraction: 0.4);
      await settle(tester, pumps: 40);
      final list = listRect(tester);
      final first = tester.getRect(find.textContaining('LONG_START'));
      expect(first.top, greaterThanOrEqualTo(list.top - 1));
      expect(first.top, lessThan(list.top + list.height * 0.35),
          reason: 'first readable segment should sit near the top');
      expect(find.textContaining('LONG_END').hitTestable(), findsNothing,
          reason: 'tail of a long message is not the restored position');
      expect(reported.last.$1, 'm12');
      // ignore: avoid_print
      print('long-message-restore '
          '${first.top.toStringAsFixed(1)}/${list.top.toStringAsFixed(1)} '
          'relative=${((first.top - list.top) / list.height).toStringAsFixed(3)}');
    });

    testWidgets(
        'offline history load does not claim deletion and keeps the original anchor for the next attempt',
        (tester) async {
      host.messages = [
        for (var i = 30; i <= 40; i++)
          _msg('m$i', 'Latest window message $i.'),
      ]..forEach((m) {});
      host.failHistory = true;
      final reported = await mount(tester, anchor: 'm5', fraction: 0.5);
      await settle(tester, pumps: 30);
      expect(find.byKey(const ValueKey('reading-position-notice')),
          findsOneWidget);
      expect(find.textContaining('not available yet'), findsOneWidget);
      expect(find.textContaining('no longer'), findsNothing,
          reason: 'offline history must not be reported as deleted');
      expect(reported, isNotEmpty);
      expect(reported.last.$1, 'm5',
          reason: 'original anchor is kept until history can be checked');
      expect(transcript(tester).offset, greaterThan(24));

      // Reopen when history succeeds: same anchor is restored correctly.
      host = _ChatHost()
        ..messages = [
          for (var i = 30; i <= 40; i++)
            _msg('m$i', 'Latest window message $i.'),
        ]
        ..onLoadMessages = (args, _) {
          if (args['around'] == 'm5') {
            return {
              'messages': [
                for (var i = 1; i <= 40; i++)
                  _msg('m$i',
                      i == 5 ? 'ANCHOR_M5 restored after reconnect' : 'Row $i'),
              ],
              'hasMore': false,
            };
          }
          return {'messages': <Object?>[], 'hasMore': false};
        };
      messenger.setMockMethodCallHandler(mozeFrontendChannel, host.onCall);
      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pump();
      final reported2 = await mount(tester, anchor: 'm5', fraction: 0.5);
      await settle(tester, pumps: 30);
      expect(find.textContaining('ANCHOR_M5'), findsOneWidget);
      expect(find.byKey(const ValueKey('reading-position-notice')), findsNothing);
      expect(reported2.last.$1, 'm5');
    });

    testWidgets(
        'user drag cancels the restore lock and late layout growth follows the new position, not the old anchor',
        (tester) async {
      final scale = ValueNotifier<double>(1);
      addTearDown(scale.dispose);
      host.messages = _shortThread(40);
      tester.view.devicePixelRatio = 1;
      tester.view.physicalSize = const Size(420, 760);
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      final reported = <(String?, double)>[];
      await tester.pumpWidget(MaterialApp(
        home: ValueListenableBuilder<double>(
          valueListenable: scale,
          builder: (context, value, child) => MediaQuery(
            data: MediaQuery.of(context)
                .copyWith(textScaler: TextScaler.linear(value)),
            child: child!,
          ),
          child: FlutterChatPage(
            botId: 'bot',
            threadId: 'a',
            initialReadingAnchor: 'm21',
            initialReadingFraction: 0.5,
            onReadingPosition: (a, f) => reported.add((a, f)),
          ),
        ),
      ));
      await settle(tester);
      expect(reported.last.$1, 'm21');
      // User drags the transcript; the restore lock is released immediately.
      final listFinder = find.byKey(const ValueKey('transcript:a'));
      await tester.drag(listFinder, const Offset(0, -620));
      await settle(tester, pumps: 12);
      final draggedAnchor = FlutterChatPage.activeReadingAnchor;
      final draggedOffset = transcript(tester).offset;
      expect(draggedAnchor, isNotNull);
      expect(draggedAnchor, isNot('m21'),
          reason: 'dragging to newer messages moves the saved anchor');
      // Late layout growth must not snap back to the old target.
      scale.value = 1.6;
      await settle(tester, pumps: 24);
      expect(FlutterChatPage.activeReadingAnchor, draggedAnchor);
      expect(find.textContaining('Synthetic message 21:').hitTestable(),
          findsNothing,
          reason: 'late text growth must not snap back to the old target');
      expect(draggedOffset, lessThan(3805.0));
      expect(tester.takeException(), isNull);
    });

    testWidgets(
        'late layout growth, text scale and rotation while locked keep the target anchor visible without changing the saved id',
        (tester) async {
      final scale = ValueNotifier<double>(1);
      addTearDown(scale.dispose);
      host.messages = _shortThread(40);
      tester.view.devicePixelRatio = 1;
      tester.view.physicalSize = const Size(420, 760);
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      final reported = <(String?, double)>[];
      await tester.pumpWidget(MaterialApp(
        home: ValueListenableBuilder<double>(
          valueListenable: scale,
          builder: (context, value, child) => MediaQuery(
            data: MediaQuery.of(context)
                .copyWith(textScaler: TextScaler.linear(value)),
            child: child!,
          ),
          child: FlutterChatPage(
            botId: 'bot',
            threadId: 'a',
            initialReadingAnchor: 'm21',
            initialReadingFraction: 0.5,
            onReadingPosition: (a, f) => reported.add((a, f)),
          ),
        ),
      ));
      await settle(tester);
      expect(inside(listRect(tester),
          tester.getRect(find.textContaining('Synthetic message 21:'))), isTrue);
      scale.value = 1.8;
      await settle(tester, pumps: 30);
      expect(FlutterChatPage.activeReadingAnchor, 'm21');
      expect(inside(listRect(tester),
          tester.getRect(find.textContaining('Synthetic message 21:'))), isTrue);
      tester.view.physicalSize = const Size(760, 420);
      await tester.pump();
      await settle(tester, pumps: 30);
      expect(FlutterChatPage.activeReadingAnchor, 'm21');
      expect(inside(listRect(tester),
          tester.getRect(find.textContaining('Synthetic message 21:'))), isTrue);
      expect(reported.map((e) => e.$1).toSet(), {'m21'});
      expect(tester.takeException(), isNull);
    });

    testWidgets(
        'explicit search target wins over a stale reading restore and nothing is written before verify',
        (tester) async {
      host.messages = _shortThread(30);
      tester.view.devicePixelRatio = 1;
      tester.view.physicalSize = const Size(420, 760);
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      final reported = <(String?, double)>[];
      await tester.pumpWidget(_app(
        home: FlutterChatPage(
          botId: 'bot',
          threadId: 'a',
          initialMessageId: 'm20',
          initialReadingAnchor: 'm3',
          initialReadingFraction: 0.2,
          onReadingPosition: (a, f) => reported.add((a, f)),
        ),
      ));
      await settle(tester);
      expect(host.loadArgs, isEmpty);
      expect(find.byKey(const ValueKey('message-highlight-m20')),
          findsOneWidget);
      expect(FlutterChatPage.activeReadingAnchor, isNot('m3'));
      expect(reported.any((r) => r.$1 == 'm3'), isFalse);
    });
  });
}
