import 'package:flutter/services.dart';
import 'package:flutter_localizations/flutter_localizations.dart'
    hide GlobalMaterialLocalizations, GlobalCupertinoLocalizations;
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:openmausbot_flutter/bot_edit_page.dart';
import 'package:openmausbot_flutter/main.dart' show SettingsHubPage;
import 'package:openmausbot_flutter/moze_layout.dart';

const frontend = MethodChannel('com.openmausbot.android/frontend');

Map<String, Object?> _fullBot({
  String name = 'Research assistant',
  String title = 'Researcher',
  String description = 'Helps with research.',
  String soul = 'Be concise and cite sources.',
  bool defaultBot = false,
  bool sidebarHidden = false,
  Map<String, Object?>? modelSelection,
}) =>
    <String, Object?>{
      'id': 'bot-a',
      'name': name,
      'title': title,
      'description': description,
      'soul': soul,
      'color': 'blue',
      'mascotBody': 'hexagon',
      'mascotExpression': 'idle',
      'mascotFaceColor': 'white',
      'mascotBodyColor': null,
      'mascotMaterial': 'matte',
      'avatarUrl': null,
      'avatarCrop': 'mascot',
      'avatarZoom': 1.0,
      'avatarFocusX': .5,
      'avatarFocusY': .5,
      'modelSelection': modelSelection,
      'defaultBot': defaultBot,
      'sidebarHidden': sidebarHidden,
      'mainThreadId': 'thread-a',
    };

Map<String, Object?> _catalog() => <String, Object?>{
      'instances': <Map<String, Object?>>[
        {
          'instanceId': 'instance-a',
          'displayName': 'OpenAI',
          'available': true,
          'models': [
            {'id': 'model-a', 'label': 'GPT-A'},
          ],
          'effortLevels': ['low', 'high'],
        },
        {
          'instanceId': 'instance-b',
          'displayName': 'Local only',
          'available': false,
          'models': [
            {'id': 'model-b', 'label': 'Local B'},
          ],
          'effortLevels': <String>[],
        },
      ],
    };

late Map<String, Object?> serverBot;
late Map<String, Object?> catalog;
late List<Map<String, Object?>> patchCalls;
late List<Map<String, Object?>> visibilityCalls;
late List<Map<String, Object?>> hiddenBots;
late PlatformException? patchFailure;
late PlatformException? visibilityFailure;
late int botReads;
late int restored;

TextEditingController _controller(WidgetTester tester, String key) =>
    tester.widget<TextField>(find.byKey(ValueKey(key))).controller!;

String _textValue(WidgetTester tester, String key) =>
    _controller(tester, key).text;

bool? _saveEnabled(WidgetTester tester) =>
    tester.widget<FilledButton>(find.byKey(const ValueKey('bot-edit-save')))
        .onPressed !=
    null;

Future<void> _scrollTo(WidgetTester tester, String key) async {
  await tester.scrollUntilVisible(
    find.byKey(ValueKey(key)),
    220,
    scrollable: find.byType(Scrollable).first,
  );
  await tester.pumpAndSettle();
}

void _installMock(WidgetTester tester) {
  final messenger = tester.binding.defaultBinaryMessenger;
  messenger.setMockMethodCallHandler(frontend, (call) async {
    switch (call.method) {
      case 'getBotEditData':
        botReads++;
        return Map<String, Object?>.from(serverBot);
      case 'getBotModelCatalog':
        return catalog;
      case 'patchBotDetails':
        final arguments = Map<String, Object?>.from(call.arguments as Map);
        patchCalls.add(arguments);
        final failure = patchFailure;
        if (failure != null) throw failure;
        final fields =
            Map<String, Object?>.from(arguments['fields'] as Map? ?? const {});
        serverBot = <String, Object?>{...serverBot, ...fields};
        return true;
      case 'setBotSidebarHidden':
        final arguments = Map<String, Object?>.from(call.arguments as Map);
        visibilityCalls.add(arguments);
        final failure = visibilityFailure;
        if (failure != null) throw failure;
        serverBot = <String, Object?>{
          ...serverBot,
          'sidebarHidden': arguments['hidden'],
        };
        return true;
      case 'listHiddenBots':
        return List<Map<String, Object?>>.from(hiddenBots);
      case 'getAllFilesAccess':
        return true;
      case 'resolveBackendUrl':
        return null;
      default:
        return null;
    }
  });
  addTearDown(() {
    messenger.setMockMethodCallHandler(frontend, null);
  });
}

Future<void> _openBotEdit(WidgetTester tester,
    {Map<String, Object?>? initialBot,
    BotEditAppearanceCallback? onEditAppearance}) async {
  _installMock(tester);
  await tester.pumpWidget(MaterialApp(
    localizationsDelegates: const [
      GlobalMaterialLocalizations.delegate,
      GlobalWidgetsLocalizations.delegate,
    ],
    supportedLocales: const [Locale('en'), Locale('zh', 'CN')],
    home: _EditLauncher(
      botId: 'bot-a',
      initialBot: initialBot,
      onEditAppearance: onEditAppearance,
    ),
  ));
  await tester.tap(find.byKey(const ValueKey('open-bot-edit')));
  await tester.pumpAndSettle();
}

Future<void> _pumpSettings(WidgetTester tester) async {
  _installMock(tester);
  await tester.pumpWidget(MaterialApp(
    localizationsDelegates: const [
      GlobalMaterialLocalizations.delegate,
      GlobalWidgetsLocalizations.delegate,
    ],
    supportedLocales: const [Locale('en')],
    home: SettingsHubPage(
      running: true,
      language: 'en',
      onLanguageChanged: (_) {},
      showToolCalls: false,
      onShowToolCallsChanged: (_) {},
      onOpenNativeRoute: (_) {},
      onOpenAppearance: () {},
      onBotsChanged: () async => restored++,
    ),
  ));
  await tester.pumpAndSettle();
}

class _EditLauncher extends StatelessWidget {
  const _EditLauncher({
    required this.botId,
    this.initialBot,
    this.onEditAppearance,
  });

  final String botId;
  final Map<String, Object?>? initialBot;
  final BotEditAppearanceCallback? onEditAppearance;

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      body: Center(
        child: Builder(
          builder: (context) => TextButton(
            key: const ValueKey('open-bot-edit'),
            onPressed: () => Navigator.of(context).push<bool>(
              MaterialPageRoute(
                builder: (_) => BotEditPage(
                  botId: botId,
                  initialBot: initialBot,
                  onEditAppearance: onEditAppearance,
                ),
              ),
            ),
            child: const Text('Open bot editor'),
          ),
        ),
      ),
    );
  }
}

void main() {
  setUp(() {
    MozeLayoutStore.shared
      ..loaded = true
      ..config = MozeLayoutConfig.defaults();
    serverBot = _fullBot();
    catalog = _catalog();
    patchCalls = [];
    visibilityCalls = [];
    hiddenBots = [];
    patchFailure = null;
    visibilityFailure = null;
    botReads = 0;
    restored = 0;
  });

  tearDown(() {
    MozeLayoutStore.shared
      ..loaded = false
      ..config = MozeLayoutConfig.defaults();
  });

  testWidgets('loads full fields and patches only what changed', (tester) async {
    await _openBotEdit(tester);

    expect(_textValue(tester, 'bot-edit-name'), 'Research assistant');
    expect(_textValue(tester, 'bot-edit-title'), 'Researcher');
    expect(_textValue(tester, 'bot-edit-description'), 'Helps with research.');
    expect(_textValue(tester, 'bot-edit-soul'),
        'Be concise and cite sources.');

    await tester.enterText(
        find.byKey(const ValueKey('bot-edit-name')), 'Research lead');
    await _scrollTo(tester, 'bot-edit-description');
    await tester.enterText(
        find.byKey(const ValueKey('bot-edit-description')), 'Updated scope.');
    await _scrollTo(tester, 'bot-edit-soul');
    await tester.enterText(
        find.byKey(const ValueKey('bot-edit-soul')), 'Always cite sources.');
    await tester.pump();

    await tester.tap(find.byKey(const ValueKey('bot-edit-save')));
    await tester.pumpAndSettle();

    expect(patchCalls, hasLength(1));
    expect(patchCalls.single['botId'], 'bot-a');
    final fields =
        Map<String, Object?>.from(patchCalls.single['fields'] as Map);
    expect(fields.keys.toSet(), {'name', 'description', 'soul'});
    expect(fields['name'], 'Research lead');
    expect(fields['description'], 'Updated scope.');
    expect(fields['soul'], 'Always cite sources.');
    // The page popped back to the launcher.
    expect(find.byKey(const ValueKey('open-bot-edit')), findsOneWidget);
  });

  testWidgets('an empty name or too-large behavior blocks Save', (tester) async {
    await _openBotEdit(tester);

    await tester.enterText(find.byKey(const ValueKey('bot-edit-name')), '');
    await tester.pump();
    expect(_saveEnabled(tester), isFalse);
    expect(find.text('Name is required.'), findsOneWidget);

    await tester.enterText(find.byKey(const ValueKey('bot-edit-name')), 'Valid');
    await _scrollTo(tester, 'bot-edit-soul');
    await tester.enterText(
        find.byKey(const ValueKey('bot-edit-soul')), 'a' * 24001);
    await tester.pump();
    expect(_saveEnabled(tester), isFalse);
    expect(find.text('Use 24000 bytes or fewer.'), findsOneWidget);
    expect(patchCalls, isEmpty);
  });

  testWidgets('model sheet lists instances and sends the chosen effort',
      (tester) async {
    await _openBotEdit(tester);

    await _scrollTo(tester, 'bot-edit-model');
    await tester.tap(find.byKey(const ValueKey('bot-edit-model')));
    await tester.pumpAndSettle();

    expect(find.byKey(const ValueKey('model-use-default')), findsOneWidget);
    expect(find.byKey(const ValueKey('model-instance-instance-a')),
        findsOneWidget);
    expect(find.byKey(const ValueKey('model-instance-instance-b')),
        findsOneWidget);
    expect(find.byKey(const ValueKey('model-option-model-a')), findsOneWidget);
    expect(find.byKey(const ValueKey('model-option-model-b')), findsOneWidget);
    expect(
        tester
            .widget<ListTile>(find.byKey(const ValueKey('model-option-model-b')))
            .enabled,
        isFalse);

    await tester.tap(find.byKey(const ValueKey('model-option-model-a')));
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('model-effort-high')), findsOneWidget);
    await tester.tap(find.byKey(const ValueKey('model-effort-high')));
    await tester.pumpAndSettle();

    expect(find.text('GPT-A · high'), findsOneWidget);
    await tester.tap(find.byKey(const ValueKey('bot-edit-save')));
    await tester.pumpAndSettle();

    final fields =
        Map<String, Object?>.from(patchCalls.single['fields'] as Map);
    expect(fields, {
      'modelSelection': {
        'instanceId': 'instance-a',
        'model': 'model-a',
        'effort': 'high',
      }
    });
  });

  testWidgets('default bot visibility switch updates immediately',
      (tester) async {
    serverBot = _fullBot(defaultBot: true, sidebarHidden: true);
    await _openBotEdit(tester);

    await _scrollTo(tester, 'bot-edit-visibility');
    expect(
        tester
            .widget<SwitchListTile>(
                find.byKey(const ValueKey('bot-edit-visibility')))
            .value,
        isFalse);
    expect(find.text('Hidden from Home'), findsOneWidget);

    await tester.tap(find.byKey(const ValueKey('bot-edit-visibility')));
    await tester.pumpAndSettle();

    expect(visibilityCalls, [
      {'botId': 'bot-a', 'hidden': false},
    ]);
    expect(
        tester
            .widget<SwitchListTile>(
                find.byKey(const ValueKey('bot-edit-visibility')))
            .value,
        isTrue);
    expect(find.text('Visible on Home'), findsOneWidget);
  });

  testWidgets('non-default bot does not show the visibility switch',
      (tester) async {
    await _openBotEdit(tester);
    await _scrollTo(tester, 'bot-edit-appearance');
    expect(find.byKey(const ValueKey('bot-edit-visibility')), findsNothing);
    expect(find.textContaining('Only the default bot'), findsOneWidget);
    expect(visibilityCalls, isEmpty);
  });

  testWidgets('conflict read-back reloads or keeps the local draft',
      (tester) async {
    await _openBotEdit(tester);

    await tester.enterText(
        find.byKey(const ValueKey('bot-edit-name')), 'My local name');
    await tester.pump();
    serverBot = {...serverBot, 'name': 'Changed elsewhere'};

    await tester.tap(find.byKey(const ValueKey('bot-edit-save')));
    await tester.pumpAndSettle();
    expect(find.text('This bot changed elsewhere'), findsOneWidget);
    expect(patchCalls, isEmpty);

    await tester.tap(find.byKey(const ValueKey('bot-edit-conflict-reload')));
    await tester.pumpAndSettle();
    expect(_textValue(tester, 'bot-edit-name'), 'Changed elsewhere');
    expect(find.text('This bot changed elsewhere'), findsNothing);

    await tester.enterText(
        find.byKey(const ValueKey('bot-edit-name')), 'Keep my name');
    await tester.pump();
    serverBot = {...serverBot, 'name': 'Changed again'};
    await tester.tap(find.byKey(const ValueKey('bot-edit-save')));
    await tester.pumpAndSettle();
    expect(find.text('This bot changed elsewhere'), findsOneWidget);
    await tester.tap(find.byKey(const ValueKey('bot-edit-conflict-keep')));
    await tester.pumpAndSettle();

    expect(patchCalls, hasLength(1));
    final fields =
        Map<String, Object?>.from(patchCalls.single['fields'] as Map);
    expect(fields, {'name': 'Keep my name'});
  });

  testWidgets('a failed save keeps the draft and shows the server message',
      (tester) async {
    patchFailure = PlatformException(
      code: 'bad_request',
      message: 'Name is reserved',
      details: const <String, Object?>{'status': 400},
    );
    await _openBotEdit(tester);

    await tester.enterText(
        find.byKey(const ValueKey('bot-edit-name')), 'Reserved name');
    await tester.pump();
    await tester.tap(find.byKey(const ValueKey('bot-edit-save')));
    await tester.pumpAndSettle();

    expect(_textValue(tester, 'bot-edit-name'), 'Reserved name');
    expect(find.byType(BotEditPage), findsOneWidget);
    final inline =
        tester.widget<Text>(find.byKey(const ValueKey('bot-edit-error')));
    expect(inline.data, contains('Name is reserved'));
    expect(find.text('Name is reserved'), findsWidgets);
    expect(_saveEnabled(tester), isTrue);
  });

  testWidgets('hidden bots page lists hidden bots and restores one',
      (tester) async {
    hiddenBots = [
      _fullBot(
          name: 'MausBot',
          description: 'The workspace host.',
          defaultBot: true,
          sidebarHidden: true),
    ];
    await _pumpSettings(tester);

    await tester.tap(find.byKey(const ValueKey('hidden-bots')));
    await tester.pumpAndSettle();
    expect(find.text('MausBot'), findsOneWidget);
    expect(find.text('Default bot'), findsOneWidget);
    expect(find.text('The workspace host.'), findsOneWidget);
    expect(find.byKey(const ValueKey('hidden-bot-show-bot-a')), findsOneWidget);

    await tester.tap(find.byKey(const ValueKey('hidden-bot-show-bot-a')));
    await tester.pumpAndSettle();

    expect(visibilityCalls, [
      {'botId': 'bot-a', 'hidden': false},
    ]);
    expect(restored, 1);
    expect(find.text('Show on Home'), findsNothing);
  });

  testWidgets('hidden bots page explains when there is nothing to restore',
      (tester) async {
    hiddenBots = [];
    await _pumpSettings(tester);

    await tester.tap(find.byKey(const ValueKey('hidden-bots')));
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('hidden-bots-empty')), findsOneWidget);
    expect(find.text('No hidden bots'), findsOneWidget);
    expect(find.text('Show on Home'), findsNothing);
  });
}
