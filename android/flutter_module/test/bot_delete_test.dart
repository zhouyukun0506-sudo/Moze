import 'package:flutter/services.dart';
import 'package:flutter_localizations/flutter_localizations.dart'
    hide GlobalMaterialLocalizations, GlobalCupertinoLocalizations;
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:openmausbot_flutter/bot_edit_page.dart';
import 'package:openmausbot_flutter/main.dart'
    show BotAvatarEditorPage, HomeShell;
import 'package:openmausbot_flutter/moze_boards_page.dart'
    show MozeGoUsageStore;
import 'package:openmausbot_flutter/moze_layout.dart';

const frontend = MethodChannel('com.openmausbot.android/frontend');
const board = MethodChannel('com.openmausbot.android/moze-board');

Map<String, Object?> _bot({
  String id = 'bot-a',
  String name = 'Research assistant',
  int taskCount = 3,
  int? routineCount = 2,
}) =>
    <String, Object?>{
      'id': id,
      'name': name,
      'initials': 'RA',
      'subtitle': 'Ready',
      'color': 'blue',
      'mascotBody': 'hexagon',
      'avatarUrl': null,
      'avatarCrop': 'mascot',
      'taskCount': taskCount,
      'routineCount': routineCount,
    };

void main() {
  late List<Map<String, Object?>> bots;
  late List<Map<String, Object?>> deleteCalls;
  late PlatformException? deleteFailure;
  late int homeSnapshotCalls;

  setUp(() {
    MozeLayoutStore.shared
      ..loaded = true
      ..config = MozeLayoutConfig.defaults();
    MozeGoUsageStore.shared.value.value = {};
    bots = [_bot()];
    deleteCalls = [];
    deleteFailure = null;
    homeSnapshotCalls = 0;
  });

  tearDown(() {
    MozeLayoutStore.shared.loaded = false;
    MozeGoUsageStore.shared.value.value = {};
  });

  Future<void> pumpHome(WidgetTester tester,
      {Locale locale = const Locale('en')}) async {
    final messenger = tester.binding.defaultBinaryMessenger;
    messenger.setMockMethodCallHandler(frontend, (call) async {
      switch (call.method) {
        case 'getHomeSnapshot':
          homeSnapshotCalls++;
          return <String, Object?>{
            'running': true,
            'engines': 0,
            'bots': bots,
            'threads': const <Map<String, Object?>>[],
          };
        case 'getHomeBoardPin':
          return null;
        case 'deleteBot':
          final arguments = Map<String, Object?>.from(call.arguments as Map);
          deleteCalls.add(arguments);
          final failure = deleteFailure;
          if (failure != null) throw failure;
          bots = bots
              .where((bot) => bot['id'] != arguments['botId'])
              .toList(growable: false);
          return true;
        default:
          return null;
      }
    });
    messenger.setMockMethodCallHandler(board, (call) async {
      if (call.method == 'getUsage') {
        return <String, Object?>{'status': 'ok', 'usage': <String, Object?>{}};
      }
      return null;
    });
    addTearDown(() {
      messenger.setMockMethodCallHandler(frontend, null);
      messenger.setMockMethodCallHandler(board, null);
    });
    await tester.pumpWidget(MaterialApp(
      localizationsDelegates: const [
        GlobalMaterialLocalizations.delegate,
        GlobalWidgetsLocalizations.delegate,
      ],
      supportedLocales: const [Locale('en')],
      builder: (context, child) => Localizations.override(
        context: context,
        locale: locale,
        child: child!,
      ),
      home: HomeShell(
        onThemeChanged: (_) {},
        appearanceMode: 'dark',
        language: locale.languageCode,
        onLanguageChanged: (_) {},
      ),
    ));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 50));
  }

  Future<void> openBotMenu(WidgetTester tester, String botId) async {
    await tester.tap(find.byKey(ValueKey('bot-menu-$botId')));
    await tester.pumpAndSettle();
  }

  testWidgets(
      'bot row menu keeps edit, avatar settings and a destructive delete',
      (tester) async {
    await pumpHome(tester);
    await openBotMenu(tester, 'bot-a');
    expect(find.text('Edit bot'), findsOneWidget);
    expect(find.text('Avatar settings'), findsOneWidget);
    expect(find.text('Delete bot'), findsOneWidget);
    await tester.tap(find.text('Avatar settings'));
    await tester.pumpAndSettle();
    expect(find.byType(BotAvatarEditorPage), findsOneWidget);
  });

  testWidgets('the Edit bot menu item opens the full bot editor',
      (tester) async {
    await pumpHome(tester);
    await openBotMenu(tester, 'bot-a');
    await tester.tap(find.text('Edit bot'));
    await tester.pumpAndSettle();
    expect(find.byType(BotEditPage), findsOneWidget);
  });

  testWidgets(
      'delete dialog names the bot and its impact, and cancel changes nothing',
      (tester) async {
    await pumpHome(tester);
    await openBotMenu(tester, 'bot-a');
    await tester.tap(find.text('Delete bot'));
    await tester.pumpAndSettle();

    expect(find.text('Delete bot?'), findsOneWidget);
    expect(find.textContaining('Delete “Research assistant”'), findsOneWidget);
    expect(find.textContaining('Its 3 conversations'), findsOneWidget);
    expect(
        find.textContaining('its 2 scheduled tasks/routines'), findsOneWidget);
    expect(find.textContaining('cannot be recovered'), findsOneWidget);
    expect(find.text('This cannot be undone.'), findsOneWidget);

    await tester.tap(find.byKey(const ValueKey('bot-delete-cancel')));
    await tester.pumpAndSettle();
    expect(deleteCalls, isEmpty);
    expect(find.text('Research assistant'), findsOneWidget);
    expect(find.text('Delete bot?'), findsNothing);
  });

  testWidgets(
      'confirming delete calls the channel, drops the row and refreshes',
      (tester) async {
    await pumpHome(tester);
    final snapshotCallsBefore = homeSnapshotCalls;
    await openBotMenu(tester, 'bot-a');
    await tester.tap(find.text('Delete bot'));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('bot-delete-confirm')));
    await tester.pumpAndSettle();

    expect(deleteCalls, [
      <String, Object?>{'botId': 'bot-a'},
    ]);
    expect(find.text('Research assistant'), findsNothing);
    expect(find.textContaining('Deleted “Research assistant”'), findsOneWidget);
    expect(homeSnapshotCalls, greaterThan(snapshotCallsBefore));
  });

  testWidgets('default bot refusal shows the reason and the next step',
      (tester) async {
    bots = [
      _bot(id: 'bot-maus', name: 'MausBot', taskCount: 2, routineCount: 0)
    ];
    deleteFailure = PlatformException(
      code: 'bot_delete_refused',
      message: "MausBot can't be deleted or archived. To take it off the "
          'sidebar, choose Hide in its menu, or turn off "Show MausBot in '
          'the sidebar" in Settings → General.',
      details: const <String, Object?>{'status': 409},
    );
    await pumpHome(tester);
    await openBotMenu(tester, 'bot-maus');
    await tester.tap(find.text('Delete bot'));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('bot-delete-confirm')));
    await tester.pumpAndSettle();

    expect(find.text("Bot wasn't deleted"), findsOneWidget);
    expect(find.textContaining('“MausBot” is the default bot'), findsOneWidget);
    expect(find.textContaining('Settings → General'), findsOneWidget);
    expect(find.text('MausBot'), findsOneWidget);
    expect(deleteCalls, hasLength(1));
    await tester.tap(find.byKey(const ValueKey('bot-delete-error-ok')));
    await tester.pumpAndSettle();
    expect(find.text("Bot wasn't deleted"), findsNothing);
  });

  testWidgets('busy refusal maps to stop-the-running-work guidance',
      (tester) async {
    deleteFailure = PlatformException(
      code: 'bot_delete_refused',
      message: "stop this bot's active routine before deleting the bot",
      details: const <String, Object?>{'status': 409},
    );
    await pumpHome(tester);
    await openBotMenu(tester, 'bot-a');
    await tester.tap(find.text('Delete bot'));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('bot-delete-confirm')));
    await tester.pumpAndSettle();

    expect(find.text("Bot wasn't deleted"), findsOneWidget);
    expect(find.text('Stop what this bot is running first, then delete it.'),
        findsOneWidget);
    expect(find.text('Research assistant'), findsOneWidget);
  });

  testWidgets('unknown refusal falls back to the server message verbatim',
      (tester) async {
    deleteFailure = PlatformException(
      code: 'bot_delete_refused',
      message: 'cloud computer inventory is unavailable. The bot was kept so '
          'its computer can be retried safely',
      details: const <String, Object?>{'status': 503},
    );
    await pumpHome(tester);
    await openBotMenu(tester, 'bot-a');
    await tester.tap(find.text('Delete bot'));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('bot-delete-confirm')));
    await tester.pumpAndSettle();

    expect(
        find.text('cloud computer inventory is unavailable. The bot was kept '
            'so its computer can be retried safely'),
        findsOneWidget);
  });

  testWidgets('a bot deleted elsewhere becomes a 404 that refreshes the list',
      (tester) async {
    deleteFailure = PlatformException(
      code: 'bot_delete_refused',
      message: 'no such bot',
      details: const <String, Object?>{'status': 404},
    );
    await pumpHome(tester);
    bots = const <Map<String, Object?>>[];
    await openBotMenu(tester, 'bot-a');
    await tester.tap(find.text('Delete bot'));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('bot-delete-confirm')));
    await tester.pumpAndSettle();

    expect(find.textContaining('This bot no longer exists'), findsOneWidget);
    await tester.tap(find.byKey(const ValueKey('bot-delete-error-ok')));
    await tester.pumpAndSettle();
    expect(find.text('Research assistant'), findsNothing);
  });

  testWidgets('chinese UI keeps the menu, dialog and refusal localized',
      (tester) async {
    bots = [
      _bot(id: 'bot-maus', name: 'MausBot', taskCount: 2, routineCount: 0)
    ];
    deleteFailure = PlatformException(
      code: 'bot_delete_refused',
      message: "MausBot can't be deleted or archived. To take it off the "
          'sidebar, choose Hide in its menu, or turn off "Show MausBot in '
          'the sidebar" in Settings → General.',
      details: const <String, Object?>{'status': 409},
    );
    await pumpHome(tester, locale: const Locale('zh'));
    await openBotMenu(tester, 'bot-maus');
    expect(find.text('编辑机器人'), findsOneWidget);
    expect(find.text('头像设置'), findsOneWidget);
    expect(find.text('删除机器人'), findsOneWidget);
    await tester.tap(find.text('删除机器人'));
    await tester.pumpAndSettle();
    expect(find.text('删除机器人？'), findsOneWidget);
    expect(find.textContaining('它的 2 个对话'), findsOneWidget);
    await tester.tap(find.byKey(const ValueKey('bot-delete-confirm')));
    await tester.pumpAndSettle();
    expect(find.text('机器人未删除'), findsOneWidget);
    expect(find.textContaining('是默认机器人'), findsOneWidget);
    expect(find.textContaining('设置 → 通用'), findsOneWidget);
  });

  testWidgets('an unreachable server gets a readable localized error',
      (tester) async {
    deleteFailure = PlatformException(
      code: 'bot_delete_refused',
      message: 'Failed to connect to /127.0.0.1:8801',
      details: const <String, Object?>{'status': -1},
    );
    await pumpHome(tester);
    await openBotMenu(tester, 'bot-a');
    await tester.tap(find.text('Delete bot'));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('bot-delete-confirm')));
    await tester.pumpAndSettle();

    expect(find.text("The app's local server couldn't be reached. Try again."),
        findsOneWidget);
    expect(find.text('Research assistant'), findsOneWidget);
  });

  testWidgets('narrow and large-text home still opens the bot delete dialog',
      (tester) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(320, 640);
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    bots = [
      _bot(
          id: 'bot-long',
          name: 'A very long research assistant name that keeps wrapping',
          taskCount: 12,
          routineCount: 4),
    ];
    await pumpHome(tester);
    await openBotMenu(tester, 'bot-long');
    await tester.tap(find.text('Delete bot'));
    await tester.pumpAndSettle();
    expect(find.textContaining('12 conversations'), findsOneWidget);
    expect(find.textContaining('4 scheduled tasks/routines'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });
}
