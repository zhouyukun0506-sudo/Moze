// Only the transport is replaced. These tests exercise the actual paired
// sidebar, phone pane, transcript, draft, consent and receipt controllers.
import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:ui' as ui;

import 'package:flutter/foundation.dart'
    show debugDefaultTargetPlatformOverride;
import 'package:flutter/gestures.dart' show kSecondaryMouseButton;
import 'package:flutter_math_fork/flutter_math.dart' as fm;
import 'package:openmausbot_flutter/widgets/moze_skeleton.dart';
import 'package:openmausbot_flutter/widgets/m502_phonechat_content.dart';
import 'package:openmausbot_flutter/widgets/moze_desktop_tools.dart';
import 'package:openmausbot_flutter/widgets/chat_markdown.dart';
import 'package:flutter/rendering.dart' show RenderRepaintBoundary;
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:openmausbot_flutter/core/moze_bridge.dart';
import 'package:openmausbot_flutter/features/iui/iui_card.dart';
import 'package:openmausbot_flutter/widgets/moze_theme.dart';
import 'package:openmausbot_flutter/widgets/paired_phone_workspace.dart';

const _screen = ValueKey('phone-502-screenshot');
const _desktop = MethodChannel('app.moze.macos/productivity');
const _settings = MethodChannel('com.openmausbot.android/workspace-settings');
const _answer =
    r'''**Keep the first two evenings open.** Here's the route and the time you'll need.

```intelligence-ui
{"kind":"tasks","title":"Before leaving","items":[{"label":"Collect reserved tickets","done":true},{"label":"Save the station map offline","done":false}]}
```

The last train leaves at **20:10**. Allow 15 minutes to change platforms.''';
const _question = 'Can you make a short checklist for the trip?';
const _chat = 'weekend';
const _phone = 'phone502';
const _bot = 'guide';
int _serial = 0;
String _token(int n) =>
    'a66b498f-8204-40fb-85c9-${n.toString().padLeft(12, '0')}';

class _Fixture {
  _Fixture(this.t);
  final WidgetTester t;
  final c = MozeInlinePhoneController();
  final grant = _token(++_serial);
  String text = _answer;
  bool live = true, allowed = true, loseRead = false, busy = false;
  Completer<void>? wait;
  final methods = <String>[];
  final requests = <Map>[];
  final saved = <Map>[];
  final opened = <Map>[];
  final tickets = <String, Map>{};
  String? anchor, copied;
  String draft = '';
  late final TextEditingController input =
      t.widget<TextField>(find.byType(TextField).last).controller!;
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
            {'id': _phone, 'name': 'PKC110', 'connected': live}
          ]
        };
      case 'getPhoneRelayState':
        return {
          'v': 1,
          'deviceId': _phone,
          'connected': live,
          'delegated': allowed,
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
              'title': 'Weekend in the mountains',
              'unread': false,
              'busy': busy,
              'updatedAt': 1797207060000
            },
          ]
        };
      case 'readRelayOutbox':
        return {'storageId': 'a' * 64, 'rev': '', 'value': null};
      case 'writeRelayOutbox':
        return a['value'] == null ? '' : 'e' * 64;
      case 'requestPhoneRelay':
        requests.add(a);
        final id = _token(100 + requests.length);
        tickets[id] = a;
        return {'v': 1, 'id': id};
      case 'readPhoneRelay':
        final ticket = tickets[a['requestId']]!;
        final payload = ticket['body'] as Map;
        expect(ticket['id'], _phone);
        expect(ticket['grantId'], grant);
        expect(payload['botId'], _bot);
        expect(payload['threadId'], _chat);
        if (ticket['kind'] == 'chat.read') {
          await wait?.future;
          if (loseRead) return {'v': 1, 'status': 'failed', 'body': {}};
          return {
            'v': 1,
            'status': 'ok',
            'body': {
              'title': 'Weekend in the mountains',
              'draft': draft,
              'anchor': anchor,
              'messages': [
                {'id': 'user1', 'role': 'user', 'text': _question},
                {'id': 'reply2', 'role': 'assistant', 'text': text},
              ]
            }
          };
        }
        if (ticket['kind'] == 'chat.anchor') {
          anchor = payload['messageId'] as String;
        }
        if (ticket['kind'] == 'chat.draft') draft = payload['text'] as String;
        return {
          'v': 1,
          'status': 'ok',
          'body': {'saved': true}
        };
      default:
        return null;
    }
  }

  Future<void> advance([int n = 5]) async {
    for (var i = 0; i < n; i++) {
      await t.pump(const Duration(milliseconds: 16));
    }
  }

  Future<void> show(
      {bool dark = false,
      bool narrow = false,
      bool reduced = false,
      bool deck = false}) async {
    debugDefaultTargetPlatformOverride = TargetPlatform.macOS;
    t.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    t.view.devicePixelRatio = 1;
    t.view.physicalSize = narrow ? const Size(320, 430) : const Size(1120, 760);
    final messenger = t.binding.defaultBinaryMessenger;
    messenger.setMockMethodCallHandler(mozeFrontendChannel, native);
    messenger.setMockMethodCallHandler(_desktop, (call) async {
      final args = call.arguments as Map;
      if (call.method == 'desktopCommand' && args['action'] == 'open') {
        opened.add(args['target'] as Map);
        return true;
      }
      return null;
    });
    messenger.setMockMethodCallHandler(SystemChannels.platform, (call) async {
      if (call.method == 'Clipboard.setData') {
        copied = (call.arguments as Map)['text'] as String;
      }
      return null;
    });
    messenger.setMockMethodCallHandler(_settings, (call) async {
      if (call.method == 'exportDocument501') {
        final args = call.arguments as Map;
        saved.add(args);
        return {'ok': true, 'bytes': 256, 'name': 'one.${args['format']}'};
      }
      return null;
    });
    addTearDown(() {
      messenger.setMockMethodCallHandler(mozeFrontendChannel, null);
      messenger.setMockMethodCallHandler(_desktop, null);
      messenger.setMockMethodCallHandler(SystemChannels.platform, null);
      messenger.setMockMethodCallHandler(_settings, null);
      t.view.resetPhysicalSize();
      t.view.resetDevicePixelRatio();
      debugDefaultTargetPlatformOverride = null;
    });
    if (Platform.environment.containsKey('MOZE_502_PAIRED_SHOTS')) {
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
    final stage = deck
        ? ListenableBuilder(
            listenable: c,
            builder: (_, child) => MozeDesktopDeck(
              active: MozeDeskTarget.phone(
                  row: c.selectedThread, grantId: c.grantId),
              threads: const [],
              phoneController: c,
              phoneId: c.deviceId,
              phoneGrantId: c.grantId,
              flushPhone: c.flushEdits,
              ready: true,
              onSelect: (_) {},
              onNewChat: () {},
              child: child!,
            ),
            child: pane,
          )
        : pane;
    await t.pumpWidget(RepaintBoundary(
        key: _screen,
        child: MaterialApp(
          debugShowCheckedModeBanner: false,
          theme: buildMozeTheme(dark ? Brightness.dark : Brightness.light,
              amoled: false, platform: TargetPlatform.macOS),
          builder: (context, child) => MediaQuery(
              data: MediaQuery.of(context).copyWith(
                  textScaler: TextScaler.linear(narrow ? 2 : 1),
                  disableAnimations: reduced),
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
                Expanded(child: stage),
              ])),
        )));
    await advance();
    expect(
        c.openThread(deviceId: _phone, botId: _bot, threadId: _chat), isTrue);
    await advance();
    await t.pump(const Duration(milliseconds: 420));
    await advance();
  }

  Future<void> snap(String name) async {
    final dir = Platform.environment['MOZE_502_PAIRED_SHOTS'];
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

  Future<void> refresh() async {
    await t.tap(find.byKey(const ValueKey('inline-reload')));
    await advance();
  }

  Future<void> settleRoute() async {
    await advance(3);
    await t.pump(const Duration(milliseconds: 520));
    await advance();
  }

  Future<void> choose(String label, {String id = 'reply2'}) async {
    final control = find.byKey(ValueKey(('inline-menu', id)));
    await t.ensureVisible(control);
    await t.tap(control);
    await settleRoute();
    expect(find.text(label), findsOneWidget);
    await t.tap(find.text(label));
    await settleRoute();
  }

  Future<void> finish() async {
    await t.pumpWidget(const SizedBox.shrink());
    c.dispose();
    await t.pump();
    expect(t.takeException(), isNull);
    expect(methods, isNot(contains('sendChatMessage')));
    expect(methods, isNot(contains('openExternalUrl')));
    expect(methods, isNot(contains('pressChatWidget')));
    expect(methods, isNot(contains('getWidgetState')));
    expect(methods, isNot(contains('getWidgetPayload')));
    expect(methods, isNot(contains('saveWidgetState')));
    expect(methods, isNot(contains('openIuiHtml')));
    expect(requests.where((r) => r['kind'] == 'chat.send'), isEmpty);
  }
}

void main() {
  for (final dark in [false, true]) {
    testWidgets('501 and 502 same phone fixture: ${dark ? 'dark' : 'light'}',
        (t) async {
      final f = _Fixture(t);
      await f.show(dark: dark);
      expect(find.byKey(const ValueKey('inline-phone-chat')), findsOneWidget);
      await f.snap(dark ? 'paired-itui-dark' : 'paired-itui-light');
      await f.finish();
    });
  }
  testWidgets(
      'A live phone card is a native interactive widget, isolated from Mac storage',
      (t) async {
    final f = _Fixture(t);
    await f.show();
    expect(find.byType(FlutterIuiCard), findsOneWidget);
    expect(find.text('Before leaving'), findsOneWidget);
    expect(find.textContaining('"kind":"tasks"'), findsNothing);
    await t.tap(find.text('Save the station map offline'));
    await f.advance();
    expect(t.widget<CheckboxListTile>(find.byType(CheckboxListTile).last).value,
        true);
    await f.refresh();
    expect(t.widget<CheckboxListTile>(find.byType(CheckboxListTile).last).value,
        true);
    await f.finish();
  });
  testWidgets(
      'mixed Markdown, math, source code, aliases, nested roots and partial fences',
      (t) async {
    final f = _Fixture(t)
      ..text = r'''The answer is $2^3$.

```dart
final answer = 8;
```

~~~ Intelligence-UI
{"root":{"type":"Card","title":"Checking","children":[{"type":"Text","text":"One result"}]}}
~~~

This is a second card.

```intelligence-ui
{"type":"checklist","items":["A second item"]}
```

```intelligence-ui
{"title":"DO NOT SHOW","kind":"text"''';
    await f.show();
    expect(find.byType(fm.Math), findsOneWidget);
    expect(find.text('dart'), findsOneWidget);
    expect(find.byType(FlutterIuiCard), findsNWidgets(2));
    expect(find.text('Checking'), findsOneWidget);
    expect(find.text('One result'), findsOneWidget);
    expect(find.text('A second item'), findsOneWidget);
    expect(find.byType(IuiStreamingPlaceholder), findsOneWidget);
    expect(find.textContaining('DO NOT SHOW'), findsNothing);
    f.text += '}\n```';
    await f.refresh();
    expect(find.byType(FlutterIuiCard), findsNWidgets(3));
    expect(find.byType(IuiStreamingPlaceholder), findsNothing);
    await f.finish();
  });

  testWidgets(
      'an example remains code; malformed or unsafe typed cards are collapsed',
      (t) async {
    final f = _Fixture(t)
      ..text = r'''````text
```intelligence-ui
{"kind":"tasks","items":["example only"]}
```
````

```intelligence-ui
{"kind":BAD}
```

~~~intelligence-ui
{"kind":"progress","percent":"oops"}
~~~

```intelligence-ui
{"type":"Card","children":[{"type":"Progress","value":9}]}
```
Following prose''';
    await f.show();
    expect(find.byType(FlutterIuiCard), findsNothing);
    expect(find.byType(IuiBrokenCard), findsNWidgets(3));
    expect(find.textContaining('{"kind":BAD}'), findsNothing);
    expect(find.text('Following prose'), findsOneWidget);
    await f.finish();
  });

  testWidgets(
      'paired sparse tables reject amplified grids and retain exact source',
      (t) async {
    final f = _Fixture(t);
    final raw = jsonEncode({
      'root': {
        'type': ' SpReAdShEeT ',
        'fields': {for (var i = 0; i < 24; i++) 'c$i': 'Text'},
        'items': List.generate(22, (_) => <String, Object?>{}),
      },
    });
    f.text = '```intelligence-ui\n$raw\n```';
    await f.show();
    expect(find.byType(DataTable), findsNothing);
    expect(find.byType(FlutterIuiCard), findsNothing);
    expect(t.widget<IuiBrokenCard>(find.byType(IuiBrokenCard)).raw, raw);
    await t.tap(find.text('Show raw content'));
    await f.settleRoute();
    final copy = find.text('Retry copy');
    await t.ensureVisible(copy);
    await t.tap(copy);
    await f.settleRoute();
    expect(f.copied, raw);
    await f.finish();
  });

  testWidgets(
      'paired table aliases preserve small grids and cap combined visible cells',
      (t) async {
    final f = _Fixture(t)
      ..text = r'''```intelligence-ui
{"kind":"grid","headers":[{"key":"key","label":"City"},"Date"],"data":[{"key":"Osaka","Date":"May"}]}
```''';
    await f.show();
    expect(find.byType(DataTable), findsOneWidget);
    expect(find.text('City'), findsOneWidget);
    expect(find.text('Osaka'), findsOneWidget);
    expect(find.text('May'), findsOneWidget);
    final raw = jsonEncode({
      'kind': 'table',
      'columns': List.generate(16, (i) => 'x$i'),
      'rows': List.generate(16, (_) => <String>[]),
    });
    f.text = '```intelligence-ui\n$raw\n```\n```intelligence-ui\n$raw\n```';
    await f.refresh();
    expect(find.byType(DataTable), findsOneWidget);
    expect(find.byType(IuiBrokenCard), findsOneWidget);
    await f.finish();
  });

  testWidgets(
      'untrusted phone cards cannot load Mac URLs, saved payloads, or native actions',
      (t) async {
    final f = _Fixture(t)
      ..text = r'''![tracker](https://invalid.invalid/pixel)

[external](https://invalid.invalid/)

```intelligence-ui
{"kind":"text","widgetId":"mac-widget","text":"![private](file:///unused) [click](https://invalid.invalid/)"}
```

```intelligence-ui
{"type":"Card","children":[{"type":"Button","id":"mac-command","label":"External action","onClickAction":{"type":"open_url","payload":{"url":"https://invalid.invalid"}}}]}
```

```intelligence-ui
{"kind":"html","title":"No remote HTML","html":"<img src='http://invalid.invalid/render'>"}
```''';
    await f.show();
    expect(find.byType(FlutterIuiCard), findsNWidgets(3));
    final restricted = t.widgetList<ChatMarkdown>(find.byType(ChatMarkdown));
    expect(restricted.length, greaterThanOrEqualTo(3));
    expect(restricted.every((w) => !w.allowExternalResources), isTrue);
    expect(find.byType(Image), findsNothing);
    final link = find.text('external', findRichText: true);
    await t.ensureVisible(link);
    await t.tap(link);
    await f.advance();
    expect(f.methods, isNot(contains('openExternalUrl')));
    expect(find.text('Preview HTML on your phone.'), findsOneWidget);
    final external = find.text('External action');
    await t.ensureVisible(external);
    await t.tap(external);
    await f.advance();
    expect(find.text('Use this action on your phone.'), findsOneWidget);
    expect(f.input.text, isEmpty);
    await f.finish();
  });

  testWidgets(
      'card prompts require review, preserve existing drafts and never autosend',
      (t) async {
    final f = _Fixture(t)
      ..text = r'''```intelligence-ui
{"kind":"actions","actions":[{"label":"Choose","prompt":"Exact suggested text."}]}
```''';
    await f.show();
    f.input.text = 'My unsent words';
    await f.advance();
    await t.tap(find.text('Choose'));
    await f.advance();
    expect(f.input.text, 'My unsent words');
    expect(find.text('Exact suggested text.'), findsOneWidget);
    await t.tap(find.text('Add to draft'));
    await f.advance();
    expect(f.input.text, 'My unsent words\nExact suggested text.');
    await f.finish();
  });

  testWidgets(
      'menu actions copy source, append quote and bookmark the selected visible ID',
      (t) async {
    final f = _Fixture(t);
    await f.show();
    await f.choose('Copy source');
    expect(f.copied, _answer);
    f.input.text = 'Unsynced draft.';
    await f.choose('Quote reply', id: 'user1');
    expect(f.input.text, '> $_question\n\nUnsynced draft.');
    await f.choose('Bookmark on phone', id: 'user1');
    expect(f.anchor, 'user1');
    expect(f.copied, _answer);
    await f.finish();
  });

  testWidgets(
      'one-message export contains source only and rechecks the phone grant',
      (t) async {
    final f = _Fixture(t);
    await f.show();
    await f.choose('Export message');
    expect(find.text('Single message, without attachments.'), findsOneWidget);
    await t.tap(find.text('Markdown'));
    await f.settleRoute();
    expect(f.saved.single['body'], _answer);
    expect(f.saved.single['format'], 'md');
    expect(f.saved.single.containsKey('threadId'), isFalse);
    await f.choose('Export message');
    f.allowed = false;
    await t.tap(find.text('Markdown'));
    await f.settleRoute();
    expect(f.saved, hasLength(1));
    expect(find.byType(FlutterIuiCard), findsNothing);
    await f.finish();
  });

  testWidgets('long press and desktop secondary click open the anchored menu',
      (t) async {
    final f = _Fixture(t);
    await f.show();
    final question = find.text(_question);
    await t.longPress(question);
    await f.settleRoute();
    expect(find.text('Copy source'), findsOneWidget);
    await t.tap(find.text('Copy source'));
    await f.settleRoute();
    expect(f.copied, _question);
    await t.pump(const Duration(seconds: 4));
    await f.settleRoute();
    final press = await t.startGesture(t.getCenter(question),
        kind: ui.PointerDeviceKind.mouse, buttons: kSecondaryMouseButton);
    await press.up();
    await f.settleRoute();
    expect(find.text('Quote reply'), findsOneWidget);
    await f.snap('paired-menu');
    f.allowed = false;
    await t.tap(find.text('Quote reply'));
    await f.settleRoute();
    expect(find.byType(FlutterIuiCard), findsNothing);
    expect(f.requests.where((r) => r['kind'] == 'chat.draft'), isEmpty);
    await f.finish();
  });

  testWidgets(
      'loading, retry and refresh preserve the granted transcript; revocation clears it',
      (t) async {
    final f = _Fixture(t)..wait = Completer<void>();
    await f.show();
    expect(find.byType(MozeChatSkeleton), findsOneWidget);
    await f.snap('paired-loading');
    f.wait!.complete();
    await f.advance();
    expect(find.byType(FlutterIuiCard), findsOneWidget);
    final live = t.state(find.byType(FlutterIuiCard));
    final input = f.input;
    f.loseRead = true;
    await f.refresh();
    expect(find.byKey(const ValueKey('inline-stale')), findsOneWidget);
    expect(t.state(find.byType(FlutterIuiCard)), same(live));
    await f.snap('paired-retry');
    f.loseRead = false;
    await f.refresh();
    expect(find.byKey(const ValueKey('inline-stale')), findsNothing);
    expect(t.state(find.byType(FlutterIuiCard)), same(live));
    expect(t.widget<TextField>(find.byType(TextField).last).controller,
        same(input));
    f.allowed = false;
    await f.refresh();
    expect(find.byType(FlutterIuiCard), findsNothing);
    expect(find.text(_question), findsNothing);
    await f.finish();
  });

  testWidgets('offline hides text, reconnect restores the same grant only',
      (t) async {
    final f = _Fixture(t);
    await f.show();
    await f.choose('Bookmark on phone', id: 'user1');
    expect(f.anchor, 'user1');
    f.live = false;
    await f.c.refresh();
    await f.advance();
    expect(find.byType(FlutterIuiCard), findsNothing);
    expect(f.c.visibleMessages(), isEmpty);
    await f.snap('paired-offline');
    f.live = true;
    await f.c.refresh();
    await f.advance();
    await f.settleRoute();
    expect(find.byType(FlutterIuiCard), findsOneWidget);
    expect(f.c.selectedThread?.id, _chat);
    f.allowed = false;
    await f.c.refresh();
    await f.advance();
    expect(find.byType(FlutterIuiCard), findsNothing);
    expect(f.c.visibleMessages(), isEmpty);
    await f.finish();
  });

  testWidgets('the compare pane keeps native cards but has no draft actions',
      (t) async {
    const text = r'''```intelligence-ui
{"kind":"actions","actions":[{"label":"Read me","prompt":"Draft text."}]}
```

```intelligence-ui
{"kind":"form","fields":[{"id":"first","label":"Destination","type":"text"}],"useLabel":"Review answers"}
```''';
    await t.pumpWidget(const MaterialApp(
        home: Scaffold(
            body: MozePairedMessageContent(
                text: text, messageId: 'test', own: false))));
    expect(find.byType(FlutterIuiCard), findsNWidgets(2));
    for (final w in t.widgetList<FlutterIuiCard>(find.byType(FlutterIuiCard))) {
      expect(w.pairedPhone && w.previewOnly, isTrue);
      w.onPrompt('Do not append');
    }
    await t.pump();
    expect(find.text('Read me'), findsOneWidget);
    expect(find.text('Review answers'), findsNothing);
    expect(find.text('Add to draft'), findsNothing);
    expect(find.byType(FilledButton), findsNothing);
    expect(t.takeException(), isNull);
  });

  testWidgets('320dp + 200% + dark + reduce motion keep the phone chat usable',
      (t) async {
    final f = _Fixture(t);
    await f.show(dark: true, narrow: true, reduced: true);
    expect(find.byType(FlutterIuiCard), findsOneWidget);
    expect(find.byKey(const ValueKey('inline-reload')), findsOneWidget);
    expect(find.byTooltip('Use Mac model'), findsOneWidget);
    await f.snap('paired-320-200');
    await f.finish();
  });
  testWidgets(
      'the production desktop deck keeps separate and compare buttons for granted phone chats',
      (t) async {
    final f = _Fixture(t);
    await f.show(deck: true);
    final side = find.byTooltip('Compare side by side');
    final own = find.byTooltip('Open in its own window');
    expect(side, findsOneWidget);
    expect(own, findsOneWidget);
    expect(find.byTooltip('Use Mac model'), findsOneWidget);
    expect(find.byTooltip('Attachments and options'), findsOneWidget);
    await f.snap('paired-desktop-deck');
    await t.tap(find.byTooltip('Attachments and options'));
    await t.pumpAndSettle();
    expect(find.text('Phone photos'), findsOneWidget);
    expect(find.text('Files'), findsOneWidget);
    expect(find.text('Paste and review'), findsOneWidget);
    await t.tapAt(const Offset(10, 10));
    await t.pumpAndSettle();
    await t.tap(side);
    await f.settleRoute();
    expect(find.text('Compare local folder…'), findsOneWidget);
    await t.tapAt(const Offset(84, 388));
    await f.settleRoute();
    await t.tap(own);
    await f.settleRoute();
    expect(f.opened.single, {
      'kind': 'phone',
      'deviceId': _phone,
      'botId': _bot,
      'threadId': _chat,
      'grantId': f.grant
    });
    expect(f.opened.single.containsKey('text'), isFalse);
    await f.finish();
  });

  testWidgets(
      'an action review or new trailing Markdown preserves the same in-memory form',
      (t) async {
    final f = _Fixture(t)
      ..text = r'''```intelligence-ui
{"kind":"form","fields":[{"id":"first","label":"Destination","type":"text"}],"useLabel":"Review answers"}
```''';
    await f.show();
    final field = find.byType(TextField).first;
    await t.enterText(field, 'Kyoto');
    await f.advance();
    final original = t.widget<TextField>(field).controller;
    await t.tap(find.text('Review answers'));
    await f.advance();
    expect(find.text('{"first":"Kyoto"}'), findsOneWidget);
    expect(t.widget<TextField>(field).controller, same(original));
    await t.tap(find.text('Cancel'));
    await f.advance();
    f.text += '\n\nExtra text';
    await f.refresh();
    expect(t.widget<TextField>(field).controller, same(original));
    expect(original!.text, 'Kyoto');
    expect(f.input.text, isEmpty);
    await f.finish();
  });

  testWidgets(
      'a proposal cannot replace Chinese composition or write to another session',
      (t) async {
    final f = _Fixture(t)
      ..text = r'''```intelligence-ui
{"kind":"actions","actions":[{"label":"Suggestion","prompt":"Draft text."}]}
```''';
    await f.show();
    await t.tap(find.text('Suggestion'));
    await f.advance();
    const ime = TextEditingValue(
        text: 'nihao',
        selection: TextSelection.collapsed(offset: 5),
        composing: TextRange(start: 0, end: 5));
    f.input.value = ime;
    await f.advance();
    await t.tap(find.text('Add to draft'));
    await f.advance();
    expect(f.input.value, ime);
    expect(f.requests.where((r) => r['kind'] == 'chat.draft'), isEmpty);
    f.allowed = false;
    await f.refresh();
    expect(find.text('Draft text.'), findsNothing);
    await f.finish();
  });
}
