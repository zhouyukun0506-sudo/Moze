import 'dart:async';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:openmausbot_flutter/core/moze_bridge.dart';
import 'package:openmausbot_flutter/main.dart' show FlutterChatPage;
import 'package:openmausbot_flutter/productivity_501.dart'
    show MozeMessageHighlight;
import 'package:openmausbot_flutter/workspace_switch.dart'
    show MozeChatLeaving;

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
  Future<Object?> Function(Map<String, Object?> args)? onGetDraft;
  bool failDraftSave = false;
  final List<MethodCall> calls = <MethodCall>[];
  final List<Map<String, Object?>> loadArgs = <Map<String, Object?>>[];
  final List<String> savedDrafts = <String>[];

  Future<Object?> onCall(MethodCall call) async {
    calls.add(call);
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
        if (onGetDraft != null) return onGetDraft!(raw);
        return '';
      case 'getChatAttachmentsDraft':
        return const <Object?>[];
      case 'saveChatDraft':
        savedDrafts.add('${raw['text'] ?? ''}');
        if (failDraftSave) throw PlatformException(code: 'disk_full');
        return null;
      case 'saveChatAttachmentsDraft':
        if (failDraftSave) throw PlatformException(code: 'disk_full');
        return null;
      case 'loadChatMessages':
        loadArgs.add(raw);
        if (onLoadMessages != null) {
          return onLoadMessages!(raw, loadArgs.length - 1);
        }
        return {'messages': messages, 'hasMore': false};
      default:
        return null;
    }
  }

  Iterable<String> get methods => calls.map((call) => call.method);
}

Widget _app({
  required Widget home,
  double textScale = 1,
  bool zh = false,
}) =>
    MaterialApp(
      locale: Locale(zh ? 'zh' : 'en'),
      supportedLocales: const [Locale('en'), Locale('zh')],
      localizationsDelegates: GlobalMaterialLocalizations.delegates,
      home: Builder(
        builder: (context) => MediaQuery(
          data: MediaQuery.of(context)
              .copyWith(textScaler: TextScaler.linear(textScale)),
          child: home,
        ),
      ),
    );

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

  Future<void> settle(WidgetTester t, {int pumps = 14}) async {
    await t.pump();
    for (var i = 0; i < pumps; i++) {
      await t.pump(const Duration(milliseconds: 60));
    }
  }

  ScrollController transcript(WidgetTester t) => t
      .widget<ListView>(find.byKey(const ValueKey('transcript:a')))
      .controller!;

  void expectInsideTranscript(WidgetTester t, Finder target) {
    final listRect =
        t.getRect(find.byKey(const ValueKey('transcript:a')));
    final rect = t.getRect(target);
    expect(rect.center.dy, greaterThanOrEqualTo(listRect.top - 2),
        reason: 'target should be visible inside the transcript');
    expect(rect.center.dy, lessThanOrEqualTo(listRect.bottom + 2),
        reason: 'target should be visible inside the transcript');
  }

  Future<void> mount(
    WidgetTester t, {
    String? initialMessageId,
    String? initialReadingAnchor,
    double? initialReadingFraction,
    void Function(String?, double)? onReadingPosition,
    VoidCallback? onInputActivity,
  }) async {
    t.view.devicePixelRatio = 1;
    t.view.physicalSize = const Size(420, 760);
    addTearDown(t.view.resetPhysicalSize);
    addTearDown(t.view.resetDevicePixelRatio);
    await t.pumpWidget(_app(
      home: FlutterChatPage(
        botId: 'bot',
        threadId: 'a',
        initialMessageId: initialMessageId,
        initialReadingAnchor: initialReadingAnchor,
        initialReadingFraction: initialReadingFraction,
        onReadingPosition: onReadingPosition,
        onInputActivity: onInputActivity,
      ),
    ));
  }

  group('item 15: reading position restore', () {
    testWidgets(
        'missing anchor loads older history, lands on the stable message and survives late layout growth, large text and rotation',
        (tester) async {
      host.messages = [
        for (var i = 40; i <= 60; i++) _msg('m$i', 'latest message $i'),
      ];
      host.onLoadMessages = (args, _) {
        if (args['around'] == 'm12') {
          // Simulate an older host that ignores around and paginates backwards.
          return {'messages': <Object?>[], 'hasMore': true};
        }
        if (args['before'] == 'm40') {
          return {
            'messages': [
              for (var i = 1; i <= 30; i++)
                _msg('m$i',
                    i == 12 ? 'ANCHOR_M12 target message' : 'history row $i'),
            ],
            'hasMore': false,
          };
        }
        return {'messages': <Object?>[], 'hasMore': false};
      };
      final reported = <(String?, double)>[];
      await mount(
        tester,
        initialReadingAnchor: 'm12',
        initialReadingFraction: 0.45,
        onReadingPosition: (anchor, fraction) => reported.add((anchor, fraction)),
      );
      await settle(tester);
      // Required history was requested around the missing anchor and then by
      // backward pagination until the anchor was found.
      expect(host.loadArgs.first['around'], 'm12');
      expect(host.loadArgs.any((args) => args['before'] == 'm40'), isTrue);
      final anchorFinder = find.textContaining('ANCHOR_M12');
      expect(anchorFinder, findsOneWidget);
      expectInsideTranscript(tester, anchorFinder);
      expect(find.byKey(const ValueKey('reading-position-notice')), findsNothing);
      expect(transcript(tester).offset, greaterThan(24));
      expect(reported, isNotEmpty);
      expect(reported.last.$1, isNotNull);
      expect(reported.last.$2, inInclusiveRange(0.01, 0.99));

    });

    testWidgets(
        'late text scale change and rotation keep the restored anchor visible in the same state',
        (tester) async {
      host.messages = [
        for (var i = 1; i <= 34; i++)
          _msg('m$i',
              i == 10 ? 'ANCHOR_M10 stable target' : 'row $i with some readable body text'),
      ];
      final scale = ValueNotifier<double>(1);
      addTearDown(scale.dispose);
      tester.view.devicePixelRatio = 1;
      tester.view.physicalSize = const Size(420, 760);
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      await tester.pumpWidget(MaterialApp(
        home: ValueListenableBuilder<double>(
          valueListenable: scale,
          builder: (context, value, child) => MediaQuery(
            data: MediaQuery.of(context)
                .copyWith(textScaler: TextScaler.linear(value)),
            child: child!,
          ),
          child: const FlutterChatPage(
            botId: 'bot',
            threadId: 'a',
            initialReadingAnchor: 'm10',
            initialReadingFraction: 0.4,
          ),
        ),
      ));
      await settle(tester);
      expectInsideTranscript(tester, find.textContaining('ANCHOR_M10'));

      // Large text (row heights grow afterwards): anchor stays visible.
      scale.value = 2.0;
      await settle(tester, pumps: 20);
      expect(tester.takeException(), isNull);
      expectInsideTranscript(tester, find.textContaining('ANCHOR_M10'));

      // Rotation (viewport width/height swap): anchor stays visible again.
      tester.view.physicalSize = const Size(760, 420);
      await tester.pump();
      await settle(tester, pumps: 20);
      expect(tester.takeException(), isNull);
      expectInsideTranscript(tester, find.textContaining('ANCHOR_M10'));

      // A person's drag releases the restore lock, so later layout changes do
      // not fight the finger.
      final listFinder = find.byKey(const ValueKey('transcript:a'));
      final before = transcript(tester).offset;
      await tester.drag(listFinder, const Offset(0, 140));
      await tester.pump(const Duration(milliseconds: 120));
      scale.value = 1.2;
      await settle(tester, pumps: 16);
      expect(transcript(tester).offset, isNot(before));
      expect(tester.takeException(), isNull);
    });

    testWidgets(
        'deleted anchor falls back to a nearby readable position with notice and never snaps to bottom',
        (tester) async {
      host.messages = [
        for (var i = 1; i <= 30; i++)
          _msg('m$i', 'conversation row $i readable content'),
      ];
      host.onLoadMessages = (args, _) =>
          {'messages': host.messages, 'hasMore': false};
      final reported = <(String?, double)>[];
      await mount(
        tester,
        initialReadingAnchor: 'deleted-message',
        initialReadingFraction: 0.5,
        onReadingPosition: (anchor, fraction) => reported.add((anchor, fraction)),
      );
      await settle(tester, pumps: 24);
      expect(host.loadArgs.first['around'], 'deleted-message');
      expect(find.byKey(const ValueKey('reading-position-notice')),
          findsOneWidget);
      expect(
          find.textContaining('original reading position is no longer'),
          findsOneWidget);
      final offset = transcript(tester).offset;
      expect(offset, greaterThan(24),
          reason: 'must land at a nearby position, not the bottom');
      expect(reported, isNotEmpty);
      expect(reported.last.$2, greaterThan(0.05));
      expect(reported.last.$2, lessThan(0.95));

      // Repeated frames and layout updates never bounce back to the bottom.
      await settle(tester, pumps: 20);
      expect(transcript(tester).offset, greaterThan(24));
      expect(find.byKey(const ValueKey('reading-position-notice')),
          findsOneWidget);

      // Notice is dismissible and no chat action was triggered.
      await tester.tap(find.byTooltip('Dismiss'));
      await tester.pump();
      expect(find.byKey(const ValueKey('reading-position-notice')), findsNothing);
      expect(host.methods.where((m) => m == 'sendChatMessage'), isEmpty);
      expect(host.methods.where((m) => m.contains('approve')), isEmpty);
    });

    testWidgets(
        'search initialMessageId keeps priority over the reading restore and restore triggers no side effects',
        (tester) async {
      host.messages = [
        for (var i = 1; i <= 30; i++)
          _msg('m$i', i == 20 ? 'SEARCH_TARGET m20' : 'row $i'),
      ];
      await mount(
        tester,
        initialMessageId: 'm20',
        initialReadingAnchor: 'm3',
        initialReadingFraction: 0.2,
      );
      await settle(tester);
      expect(host.loadArgs, isEmpty,
          reason: 'search target already loaded; reading anchor m3 not restored');
      final highlight =
          find.byKey(const ValueKey('message-highlight-m20'));
      expect(highlight, findsOneWidget);
      expect(tester.widget<MozeMessageHighlight>(highlight).active, isTrue);
      expect(find.byKey(const ValueKey('reading-position-notice')), findsNothing);

      // Restore-only mount never sends, approves, controls a desktop, replays
      // keys or fills the composer with old draft text.
      final restoredHost = _ChatHost()
        ..messages = [
          for (var i = 1; i <= 24; i++)
            _msg('m$i', i == 8 ? 'RESTORE_TARGET m8' : 'conversation row $i'),
        ]
        ..onGetDraft = (_) async => 'stale draft body';
      messenger.setMockMethodCallHandler(
          mozeFrontendChannel, restoredHost.onCall);
      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pump();
      await tester.pumpWidget(_app(
        home: const FlutterChatPage(
          botId: 'bot',
          threadId: 'a',
          initialReadingAnchor: 'm8',
          initialReadingFraction: 0.3,
        ),
      ));
      await settle(tester, pumps: 20);
      // The normal draft loader may show the saved draft, but restoring the
      // reading scene itself never sends/approves/controls/replays.
      for (final method in restoredHost.methods) {
        expect(method.contains('sendChatMessage'), isFalse, reason: method);
        expect(method.toLowerCase().contains('approve'), isFalse,
            reason: method);
        expect(method.toLowerCase().contains('remote'), isFalse,
            reason: method);
        expect(method.toLowerCase().contains('desktop'), isFalse,
            reason: method);
        expect(method.toLowerCase().contains('keyboard'), isFalse,
            reason: method);
        expect(method.toLowerCase().contains('replay'), isFalse,
            reason: method);
      }
      expect(restoredHost.methods.where((m) => m.startsWith('save')), isEmpty,
          reason: 'restoring must not write drafts or mutate host state');
      expectInsideTranscript(tester, find.textContaining('RESTORE_TARGET'));
    });
  });

  group('item 17: composer protection, IME composition and late drafts', () {
    testWidgets(
        'IME pinyin composition is reported for impact counts and never saved as raw draft text',
        (tester) async {
      host.messages = [_msg('m1', 'hello')];
      var inputEvents = 0;
      await mount(tester, onInputActivity: () => inputEvents++);
      await settle(tester);
      final field = find.byType(TextField).first;
      await tester.showKeyboard(field);
      await tester.pump();
      expect(FlutterChatPage.activeComposing, isFalse);
      expect(FlutterChatPage.activeReadingAnchor, isNull);
      expect(FlutterChatPage.activeReadingFraction, 1.0);

      // Raw pinyin composition inside the IME.
      tester.testTextInput.updateEditingValue(const TextEditingValue(
        text: 'ni',
        selection: TextSelection.collapsed(offset: 2),
        composing: TextRange(start: 0, end: 2),
      ));
      await tester.pump();
      expect(FlutterChatPage.activeComposing, isTrue);
      expect(FlutterChatPage.activeDraftCount, 1);
      expect(inputEvents, greaterThan(0));
      await tester.pump(const Duration(milliseconds: 500));
      expect(host.savedDrafts, isEmpty,
          reason: 'uncommitted pinyin must not be written as draft text');

      // The IME commits the Chinese character; now the draft is persisted.
      tester.testTextInput.updateEditingValue(const TextEditingValue(
        text: '你',
        selection: TextSelection.collapsed(offset: 1),
      ));
      await tester.pump();
      expect(FlutterChatPage.activeComposing, isFalse);
      expect(FlutterChatPage.activeDraftCount, 1);
      await tester.pump(const Duration(milliseconds: 450));
      expect(host.savedDrafts, contains('你'));
      expect(host.savedDrafts, isNot(contains('ni')));
      expect(host.methods.where((m) => m == 'sendChatMessage'), isEmpty);

      // Saving before a switch persists the editor text even mid-composition
      // and reports host failure honestly.
      tester.testTextInput.updateEditingValue(const TextEditingValue(
        text: 'ni',
        selection: TextSelection.collapsed(offset: 2),
        composing: TextRange(start: 0, end: 2),
      ));
      await tester.pump();
      expect(FlutterChatPage.activeComposing, isTrue);
      final saved = await FlutterChatPage.saveActiveDraft();
      expect(saved, isTrue);
      expect(host.savedDrafts.last, 'ni');
      host.failDraftSave = true;
      tester.testTextInput.updateEditingValue(const TextEditingValue(
        text: 'ni hao',
        selection: TextSelection.collapsed(offset: 6),
        composing: TextRange(start: 3, end: 6),
      ));
      await tester.pump();
      final failed = await FlutterChatPage.saveActiveDraft();
      expect(failed, isFalse);
      expect(host.methods.where((m) => m == 'sendChatMessage'), isEmpty);
    });

    testWidgets('newer typing wins over a late older draft from the host',
        (tester) async {
      host.messages = [_msg('m1', 'hello')];
      final lateDraft = Completer<String>();
      host.onGetDraft = (_) => lateDraft.future;
      await mount(tester);
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 100));
      await tester.enterText(find.byType(TextField).first, 'newer local input');
      await tester.pump();
      // The old host draft arrives after the person already typed.
      lateDraft.complete('stale old draft');
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 450));
      final field = tester.widget<TextField>(find.byType(TextField).first);
      expect(field.controller!.text, 'newer local input');
      expect(find.text('stale old draft'), findsNothing);
      expect(host.savedDrafts, contains('newer local input'));
      expect(host.savedDrafts, isNot(contains('stale old draft')));
    });

    testWidgets('closing the chat emits its scope, identity and reading position once',
        (tester) async {
      host.messages = [
        for (var i = 1; i <= 30; i++) _msg('m$i', 'scroll row $i content'),
      ];
      tester.view.devicePixelRatio = 1;
      tester.view.physicalSize = const Size(420, 760);
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      final leaves = <MozeChatLeaving>[];
      await tester.pumpWidget(_app(
        home: FlutterChatPage(
          botId: 'bot',
          threadId: 'a',
          resumeScope: 'mac:studio',
          onLeave: leaves.add,
        ),
      ));
      await settle(tester);
      transcript(tester).jumpTo(150);
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 100));
      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pump();
      expect(leaves.length, 1);
      final left = leaves.single;
      expect(left.scope, 'mac:studio');
      expect(left.botId, 'bot');
      expect(left.groupId, '');
      expect(left.threadId, 'a');
      expect(left.messageId, isNotNull);
      expect(left.fraction, lessThan(1.0));
      expect(host.methods.where((m) => m == 'sendChatMessage'), isEmpty);
    });

    testWidgets(
        'visible reading anchor and fraction update while scrolling and the callback reports them',
        (tester) async {
      host.messages = [
        for (var i = 1; i <= 30; i++) _msg('m$i', 'scroll row $i content'),
      ];
      final reported = <(String?, double)>[];
      await mount(
        tester,
        onReadingPosition: (anchor, fraction) => reported.add((anchor, fraction)),
      );
      await settle(tester);
      expect(FlutterChatPage.activeReadingFraction, 1.0);
      expect(FlutterChatPage.activeReadingAnchor, isNull);
      final ctrl = transcript(tester);
      ctrl.jumpTo(160);
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 100));
      expect(FlutterChatPage.activeReadingFraction, lessThan(1.0));
      expect(FlutterChatPage.activeReadingAnchor, isNotNull);
      expect(reported, isNotEmpty);
      expect(reported.last.$1, isNotNull);
      expect(reported.last.$2, lessThan(1.0));
      expect(FlutterChatPage.activeAttachmentCount, 0);
    });
  });
}
