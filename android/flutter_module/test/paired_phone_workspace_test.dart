import 'dart:async';
import 'dart:io';
import 'dart:ui' as ui;

import 'package:cupertino_ui/cupertino_ui.dart' as cupertino;
import 'package:flutter/rendering.dart' show RenderRepaintBoundary;
import 'package:flutter_localizations/flutter_localizations.dart'
    show GlobalWidgetsLocalizations;
import 'package:openmausbot_flutter/widgets/moze_theme.dart';

import 'package:flutter/foundation.dart'
    show debugDefaultTargetPlatformOverride;
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:openmausbot_flutter/core/moze_bridge.dart';
import 'package:openmausbot_flutter/widgets/paired_phone_workspace.dart';
import 'package:openmausbot_flutter/main.dart' show HomeShell;

const _token = '00000000-0000-4000-8000-000000000002';
const _peers = [
  {'id': 'a', 'name': 'Pixel', 'connected': true},
  {'id': 'b', 'name': 'Nexus', 'connected': false},
];
const _access = <String, Object>{
  'supported': true,
  'enabled': true,
  'tls': true,
  'devicesUnreadable': false,
  'pairedPhones': _peers,
};

const _chat = {
  'id': 'topic',
  'title': 'Read notes',
  'kind': 'thread',
  'botId': 'assistant',
  'busy': true,
  'unread': true,
  'updatedAt': 1765526863000,
};
const _bot = {
  'id': 'assistant',
  'title': 'Tutor',
  'kind': 'bot',
  'busy': false,
  'unread': false,
  'updatedAt': 0,
};

Map<String, Object?> _preview(String id) => {
      'deviceId': id,
      'snapshotId': _token,
      'v': 1,
      'remainingMs': 300000,
      'rows': [_chat, _bot],
    };

class _Fixture {
  final List<String> recipients = [];
  final List<String> selected = [];
  int managed = 0;
  Map<String, Object?> access = {..._access};
  FutureOr<Object?> Function(String) read = _preview;

  _Fixture(WidgetTester t) {
    final messenger = t.binding.defaultBinaryMessenger;
    messenger.setMockMethodCallHandler(mozeFrontendChannel, (call) async {
      switch (call.method) {
        case 'getPhoneAccessState':
          return access;
        case 'getPairedPhoneSnapshot':
          final id = (call.arguments as Map)['id'] as String;
          expectSync(call.arguments, {'id': id});
          recipients.add(id);
          return read(id);
        default:
          fail('Unexpected call: ${call.method}');
      }
    });
    t.view.physicalSize = const Size(1180, 800);
    t.view.devicePixelRatio = 1;
    addTearDown(() {
      t.view.resetPhysicalSize();
      t.view.resetDevicePixelRatio();
      messenger.setMockMethodCallHandler(mozeFrontendChannel, null);
    });
  }

  Future<void> show(WidgetTester t,
      {String? id, PairedPhoneRow? row, double scale = 1}) async {
    await t.pumpWidget(MaterialApp(
        theme: ThemeData(platform: TargetPlatform.macOS),
        builder: (ctx, child) => MediaQuery(
              data: MediaQuery.of(ctx)
                  .copyWith(textScaler: TextScaler.linear(scale)),
              child: child!,
            ),
        home: PairedPhoneWorkspace(
          key: ValueKey((id, row)),
          initialDeviceId: id,
          initialRow: row,
          onSelectedDevice: selected.add,
          onManageDevices: () => managed++,
        )));
    await t.pumpAndSettle();
  }
}

void main() {
  testWidgets(
      'Presence alone never reads peer rows; selecting a phone scopes local search',
      (t) async {
    final f = _Fixture(t);
    await f.show(t);
    expect(find.text('Connected to Mac'), findsOneWidget);
    expect(find.text('Paired'), findsOneWidget);
    expect(f.recipients, isEmpty);
    await t.tap(find.text('Pixel'));
    await t.pumpAndSettle();
    expect(f.recipients, ['a']);
    expect(f.selected, ['a']);
    expect(find.text('Read notes'), findsOneWidget);
    expect(find.text('Tutor'), findsOneWidget);
    expect(find.textContaining('Unread'), findsOneWidget);
    await t.enterText(find.byType(TextField), 'Tut');
    await t.pumpAndSettle();
    expect(find.text('Read notes'), findsNothing);
    expect(find.text('Tutor'), findsOneWidget);
    await t.tap(find.text('Chats'));
    await t.pumpAndSettle();
    expect(find.text('No matching titles'), findsOneWidget);
    expect(f.recipients, ['a']);
    await t.tap(find.byKey(const ValueKey('paired-phone-manage')));
    await t.pumpAndSettle();
    expect(f.managed, 1);
    await t.pumpWidget(const SizedBox());
  });

  testWidgets('Untrusted or unavailable rosters never initiate a preview',
      (t) async {
    final f = _Fixture(t);
    for (final deny in [
      {'supported': false},
      {'enabled': false},
      {'tls': false},
      {'devicesUnreadable': true},
      {
        'pairedPhones': [_peers.first, _peers.first]
      },
      {
        'pairedPhones': [_peers.last]
      },
    ]) {
      f.access = {..._access, ...deny};
      expect(await readPairedPhoneSnapshot('a'), isNull);
    }
    expect(await readPairedPhoneSnapshot('../b'), isNull);
    expect(f.recipients, isEmpty);
    await f.show(t, id: 'a');
    expect(find.text('This phone is no longer paired'), findsOneWidget);
    expect(f.recipients, isEmpty);
    await t.pumpWidget(const SizedBox());
  });

  testWidgets(
      'Malformed, mismatched and expired snapshots are never search results',
      (t) async {
    final f = _Fixture(t);
    for (final reject in <Map<String, Object?>>[
      {'deviceId': 'b'},
      {'snapshotId': 'x'},
      {'v': 2},
      {'private': 'ignored'},
      {'remainingMs': 0},
      {'remainingMs': 300001},
      {'remainingMs': null},
      {'rows': List.filled(101, _chat)},
      {
        'rows': [_chat, _chat]
      },
      for (final fields in [
        {'title': '\u202eSpoof'},
        {'kind': 'terminal'},
        {'id': '../p'},
        {'busy': 'false'},
        {'messageBody': 'secret'},
        {'title': ''},
        {'updatedAt': 8640000000000001},
        {'unread': 2},
        {'botId': false},
        {'title': 'x' * 201},
      ])
        {
          'rows': [
            {..._chat, ...fields}
          ]
        },
    ]) {
      f.read = (id) => {..._preview(id), ...reject};
      expect(await readPairedPhoneSnapshot('a'), isNull,
          reason: reject.toString());
    }
    f.read = (_) =>
        throw PlatformException(code: 'error', message: 'private error body');
    await f.show(t, id: 'a');
    expect(find.textContaining('private error'), findsNothing);
    expect(find.text('Unable to verify sharing'), findsOneWidget);
    await t.pumpWidget(const SizedBox());
  });

  testWidgets('A late answer cannot replace a selection or open the wrong peer',
      (t) async {
    final f = _Fixture(t);
    final waiting = Completer<Object?>();
    f.read = (id) => id == 'a'
        ? waiting.future
        : {
            ..._preview(id),
            'rows': [_bot],
          };
    await f.show(t);
    await t.tap(find.text('Pixel'));
    await t.pump();
    await t.tap(find.text('Nexus'));
    await t.pumpAndSettle();
    waiting.complete(_preview('a'));
    await t.pumpAndSettle();
    expect(f.recipients, ['a', 'b']);
    expect(f.selected, ['b']);
    expect(find.text('Read notes'), findsNothing);
    expect(find.text('Tutor'), findsOneWidget);
    await t.pumpWidget(const SizedBox());
  });

  testWidgets(
      'Cmd+K deep link shows only the revalidated row and rejects stale revisions',
      (t) async {
    final f = _Fixture(t);
    final row = (await readPairedPhoneSnapshot('a'))!.rows.first;
    await f.show(t, id: 'a', row: row);
    expect(find.text('Read notes'), findsOneWidget);
    expect(find.text('Tutor'), findsNothing);
    await t.tap(find.text('Show all'));
    await t.pumpAndSettle();
    expect(find.text('Tutor'), findsOneWidget);
    await f.show(t, id: 'b', row: row);
    expect(f.recipients, isNot(contains('b')));
    expect(find.text('The shared list has changed'), findsOneWidget);
    f.read = (id) =>
        {..._preview(id), 'snapshotId': '196f4237-84ec-476f-ac43-e6db7fb8a3dc'};
    await f.show(t, id: 'a', row: row);
    expect(find.text('Read notes'), findsNothing);
    expect(find.text('The shared list has changed'), findsOneWidget);
    await t.pumpWidget(const SizedBox());
  });

  testWidgets('Expire locally even if a refresh never arrives', (t) async {
    final f = _Fixture(t);
    f.read = (id) => {..._preview(id), 'remainingMs': 1500};
    await f.show(t, id: 'a');
    expect(find.text('Tutor'), findsOneWidget);
    await t.pump(const Duration(seconds: 2));
    expect(find.text('Tutor'), findsNothing);
    expect(find.text('Preview expired or withdrawn'), findsOneWidget);
    await t.pump(const Duration(seconds: 10));
    expect(f.recipients, ['a']);
    await t.pumpWidget(const SizedBox());
  });

  testWidgets('Local withdrawal clears displayed rows and stops validation',
      (t) async {
    final f = _Fixture(t);
    await f.show(t, id: 'a');
    await t.enterText(find.byType(TextField), 'Tutor');
    f.read = (_) => null;
    await t.pump(const Duration(seconds: 6));
    await t.pumpAndSettle();
    expect(find.text('Tutor'), findsNothing);
    expect(find.text('Preview expired or withdrawn'), findsOneWidget);
    await t.pump(const Duration(seconds: 10));
    expect(f.recipients, ['a', 'a']);
    await t.pumpWidget(const SizedBox());
  });

  testWidgets(
      'Narrow UI handles large text and accessibility; no reads in background',
      (t) async {
    final f = _Fixture(t);
    t.view.physicalSize = const Size(320, 900);
    f.read = (id) => {
          ..._preview(id),
          'rows': [
            {..._chat, 'title': '云' * 100}
          ]
        };
    await f.show(t, id: 'a', scale: 2);
    expect(t.takeException(), isNull);
    expect(find.byType(TextField), findsOneWidget);
    t.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
    await t.pump(const Duration(seconds: 12));
    expect(f.recipients, ['a']);
    expect(find.byType(TextField), findsNothing);
    f.read = (_) => null;
    t.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    await t.pump();
    await t.pumpAndSettle();
    expect(f.recipients, ['a', 'a']);
    expect(find.text('No active preview'), findsOneWidget);
    await t.tap(find.byType(BackButton));
    await t.pumpAndSettle();
    expect(find.text('Pixel'), findsOneWidget);
    expect(t.takeException(), isNull);
    await t.pumpWidget(const SizedBox());
  });

  testWidgets(
      'Home sidebar → explicitly shared phone → Cmd+K result reopens exactly that row',
      (t) async {
    debugDefaultTargetPlatformOverride = TargetPlatform.macOS;
    final calls = <String>[];
    final messenger = t.binding.defaultBinaryMessenger;
    t.view.physicalSize = const Size(1180, 780);
    t.view.devicePixelRatio = 1;
    addTearDown(() {
      debugDefaultTargetPlatformOverride = null;
      t.view.resetPhysicalSize();
      t.view.resetDevicePixelRatio();
      messenger.setMockMethodCallHandler(mozeFrontendChannel, null);
    });
    messenger.setMockMethodCallHandler(mozeFrontendChannel, (call) async {
      calls.add(call.method);
      return switch (call.method) {
        'getHomeSnapshot' => {
            'running': true,
            'bots': [
              {'id': 'm', 'name': 'Local', 'threadId': 'one'}
            ]
          },
        'getSurfaceSnapshot' => <String, Object?>{},
        'getPhoneAccessState' => _access,
        'getPairedPhoneSnapshot' =>
          (call.arguments as Map)['id'] == 'a' ? _preview('a') : null,
        _ => null,
      };
    });
    await t.pumpWidget(MaterialApp(
        home: HomeShell(
      onThemeChanged: (_) {},
      appearanceMode: 'light',
      language: 'en',
      onLanguageChanged: (_) {},
    )));
    await t.pumpAndSettle();
    await t.tap(find.byKey(const ValueKey('desktop-workspace-switcher')));
    await t.pumpAndSettle();
    await t.tap(find.byKey(const ValueKey('desktop-workspace-phone')));
    await t.pumpAndSettle();
    expect(find.byType(PairedPhoneWorkspace), findsOneWidget);
    expect(calls, isNot(contains('getPairedPhoneSnapshot')));
    await t.tap(find.text('Pixel'));
    await t.pumpAndSettle();
    expect(find.text('Read notes'), findsOneWidget);
    await t.pageBack();
    await t.pumpAndSettle();
    await t.sendKeyDownEvent(LogicalKeyboardKey.metaLeft);
    await t.sendKeyEvent(LogicalKeyboardKey.keyK);
    await t.sendKeyUpEvent(LogicalKeyboardKey.metaLeft);
    await t.pumpAndSettle();
    final field = find.byType(TextField).hitTestable();
    expect(field, findsOneWidget);
    await t.enterText(field, 'Read notes');
    await t.pumpAndSettle();
    await t.tap(find.text('Read notes').hitTestable().last);
    await t.pumpAndSettle();
    expect(find.byType(PairedPhoneWorkspace), findsOneWidget);
    expect(find.text('Tutor'), findsNothing);
    expect(find.text('Read notes'), findsOneWidget);
    expect(calls.where((x) => x == 'getPairedPhoneSnapshot').length,
        greaterThanOrEqualTo(3));
    expect(calls, isNot(contains('sendChatMessage')));
    expect(calls, isNot(contains('setActiveWorkspace')));
    expect(t.takeException(), isNull);
    await t.pumpWidget(const SizedBox());
  });

  testWidgets(
      'Shared list stays legible across wide, compact and narrow Mac windows',
      (t) async {
    final f = _Fixture(t);
    final folder = Platform.environment['MOZE_PHONE_CAPTURE'];
    if (folder != null) {
      await t.runAsync(() async {
        for (final family in ['GoogleSans', 'NotoSansSC']) {
          await (FontLoader(family)
                ..addFont(rootBundle.load('assets/fonts/$family-Variable.ttf')))
              .load();
        }
      });
    }
    f.read = (id) => {
          ..._preview(id),
          'rows': [
            {..._chat, 'title': '新工作区 · 文件导入与回滚'},
            {
              ..._chat,
              'title': '如何安排北海道的行程？',
              'busy': false,
              'unread': false,
              'id': 'trip'
            },
            {..._bot, 'title': '学习助手'},
            {
              ..._chat,
              'title': '数学复习笔记',
              'busy': false,
              'unread': true,
              'id': 'notes'
            },
            {..._bot, 'title': '日程助手', 'id': 'planner'},
          ]
        };
    const boundary = ValueKey('phone-preview-boundary');
    for (final (size, scale, dark) in [
      (const Size(1080, 740), 1.0, false),
      (const Size(620, 640), 1.0, true),
      (const Size(320, 760), 2.0, false),
    ]) {
      t.view.physicalSize = size;
      await t.pumpWidget(RepaintBoundary(
          key: boundary,
          child: MaterialApp(
            debugShowCheckedModeBanner: false,
            theme: buildMozeTheme(dark ? Brightness.dark : Brightness.light,
                amoled: false, platform: TargetPlatform.macOS),
            locale: const Locale('zh'),
            supportedLocales: const [Locale('zh'), Locale('en')],
            localizationsDelegates: const [
              GlobalMaterialLocalizations.delegate,
              GlobalWidgetsLocalizations.delegate,
              cupertino.GlobalCupertinoLocalizations.delegate
            ],
            builder: (ctx, child) => MediaQuery(
                data: MediaQuery.of(ctx)
                    .copyWith(textScaler: TextScaler.linear(scale)),
                child: child!),
            home: PairedPhoneWorkspace(
                initialDeviceId: 'a', onManageDevices: () {}),
          )));
      await t.pumpAndSettle();
      expect(find.byType(TextField), findsOneWidget);
      expect(t.takeException(), isNull);
      if (folder != null) {
        final layer =
            t.renderObject<RenderRepaintBoundary>(find.byKey(boundary));
        await t.runAsync(() async {
          final image = await layer.toImage(pixelRatio: 1.5);
          try {
            final data = await image.toByteData(format: ui.ImageByteFormat.png);
            await File('$folder/phone-preview-${size.width.round()}.png')
                .writeAsBytes(data!.buffer.asUint8List());
          } finally {
            image.dispose();
          }
        });
      }
    }
    await t.pumpWidget(const SizedBox());
  });
}
