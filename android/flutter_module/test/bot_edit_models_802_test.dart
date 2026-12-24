import 'package:flutter/services.dart';
import 'package:flutter_localizations/flutter_localizations.dart'
    hide GlobalMaterialLocalizations, GlobalCupertinoLocalizations;
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:openmausbot_flutter/bot_edit_page.dart';
import 'package:openmausbot_flutter/moze_layout.dart';

const frontend = MethodChannel('com.openmausbot.android/frontend');

Map<String, Object?> _bot({Map<String, Object?>? selection}) => {
      'id': 'bot-1',
      'name': 'OldBot',
      'title': 'Assistant',
      'description': 'desc',
      'soul': 'soul',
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
      'modelSelection': selection ?? {'instanceId': 'inst-a', 'model': 'm-a', 'label': 'Alpha'},
      'defaultBot': false,
      'sidebarHidden': false,
      'mainThreadId': 'thread-1',
    };

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('802 parseBotModels', () {
    test('parses List and id-keyed Map with Map/String values', () {
      final fromList = parseBotModels([
        {'id': 'x', 'label': 'X'},
        'y',
      ]);
      expect(fromList.map((e) => e['id']), ['x', 'y']);
      expect(fromList[1]['label'], 'y');

      final fromMap = parseBotModels({
        'm-a': {'label': 'Alpha'},
        'm-b': {'id': 'm-b-custom', 'label': 'Beta'},
        'm-c': 'Gamma label',
      });
      expect(fromMap.map((e) => e['id']), ['m-a', 'm-b-custom', 'm-c']);
      expect(fromMap.map((e) => e['label']), ['Alpha', 'Beta', 'Gamma label']);
    });

    test('malformed structures flag correctly', () {
      expect(isBotModelsMalformed(42), isTrue);
      expect(isBotModelsMalformed('bad'), isTrue);
      expect(isBotModelsMalformed([{'noId': true}]), isTrue);
      expect(isBotModelsMalformed(<String, Object?>{}), isFalse);
      expect(isBotModelsMalformed(null), isFalse);
      expect(parseBotModels(42), isEmpty);
      expect(parseBotModels([{'noId': true}, 'ok']).map((e) => e['id']).toList(), ['ok']);
    });
  });

  late Map<String, Object?> serverBot;
  late Map<String, Object?> catalog;
  late List<Map<String, Object?>> patchCalls;

  setUp(() {
    MozeLayoutStore.shared
      ..loaded = true
      ..config = MozeLayoutConfig.defaults();
    patchCalls = [];
    serverBot = _bot(selection: {
      'instanceId': 'inst-a',
      'model': 'm-a',
      'label': 'Alpha',
    });
    catalog = {
      'instances': [
        {
          'instanceId': 'inst-a',
          'displayName': 'Provider A',
          'available': true,
          'models': {
            'm-a': {'label': 'Alpha'},
            'm-b': {'label': 'Beta'},
          },
          'effortLevels': <String>[],
        },
      ],
    };
  });

  tearDown(() {
    MozeLayoutStore.shared
      ..loaded = false
      ..config = MozeLayoutConfig.defaults();
  });

  Future<void> openEditorFromLauncher(WidgetTester tester) async {
    final messenger = tester.binding.defaultBinaryMessenger;
    messenger.setMockMethodCallHandler(frontend, (call) async {
      switch (call.method) {
        case 'getBotEditData':
          return Map<String, Object?>.from(serverBot);
        case 'getBotModelCatalog':
          return catalog;
        case 'patchBotDetails':
          final args = Map<String, Object?>.from(call.arguments as Map);
          patchCalls.add(args);
          final fields = Map<String, Object?>.from(args['fields'] as Map? ?? {});
          serverBot = {...serverBot, ...fields};
          return true;
        case 'setBotSidebarHidden':
          return true;
        case 'listHiddenBots':
          return <Object?>[];
        case 'getAllFilesAccess':
          return true;
        default:
          return null;
      }
    });
    await tester.pumpWidget(MaterialApp(
      locale: const Locale('en'),
      supportedLocales: const [Locale('en')],
      localizationsDelegates: const [
        GlobalMaterialLocalizations.delegate,
        GlobalWidgetsLocalizations.delegate,
      ],
      home: Builder(builder: (context) => Scaffold(
        body: Center(
          child: ElevatedButton(
            key: const ValueKey('open-bot-edit'),
            onPressed: () => Navigator.of(context).push<bool>(
              MaterialPageRoute(builder: (_) => BotEditPage(botId: 'bot-1', initialBot: serverBot)),
            ),
            child: const Text('Open'),
          ),
        ),
      )),
    ));
    await tester.tap(find.byKey(const ValueKey('open-bot-edit')));
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);
  }

  Future<void> scrollToKey(WidgetTester tester, String key) async {
    await tester.scrollUntilVisible(
      find.byKey(ValueKey(key)),
      220,
      scrollable: find.byType(Scrollable).first,
    );
    await tester.pumpAndSettle();
  }

  Future<void> openPicker(WidgetTester tester) async {
    await scrollToKey(tester, 'bot-edit-model');
    await tester.tap(find.byKey(const ValueKey('bot-edit-model')));
    await tester.pumpAndSettle();
  }

  testWidgets('Map models catalog does not grey-screen, switch model saves and reopens with id and label',
      (tester) async {
    await openEditorFromLauncher(tester);

    await scrollToKey(tester, 'bot-edit-name');
    await tester.enterText(find.byKey(const ValueKey('bot-edit-name')), 'Unsaved Name Draft');
    await tester.pump();

    await openPicker(tester);
    expect(tester.takeException(), isNull);
    expect(find.byKey(const ValueKey('model-option-m-a')), findsOneWidget);
    expect(find.byKey(const ValueKey('model-option-m-b')), findsOneWidget);

    await tester.tap(find.byKey(const ValueKey('model-option-m-b')));
    await tester.pumpAndSettle();
    expect(tester.widget<TextField>(find.byKey(const ValueKey('bot-edit-name'))).controller!.text,
        'Unsaved Name Draft');

    await scrollToKey(tester, 'bot-edit-save');
    await tester.tap(find.byKey(const ValueKey('bot-edit-save')));
    await tester.pumpAndSettle();

    expect(patchCalls, hasLength(1));
    final fields = Map<String, Object?>.from(patchCalls.single['fields'] as Map);
    expect(fields['modelSelection'], isA<Map>());
    final sel = Map<String, Object?>.from(fields['modelSelection'] as Map);
    expect(sel['instanceId'], 'inst-a');
    expect(sel['model'], 'm-b');
    expect(fields['name'], 'Unsaved Name Draft');

    // 重开验证 ID 与标签
    await openEditorFromLauncher(tester);
    await scrollToKey(tester, 'bot-edit-model');
    final tile = tester.widget<ListTile>(find.byKey(const ValueKey('bot-edit-model')));
    expect('${tile.title} ${tile.subtitle}', contains('Beta'));
    expect(tester.takeException(), isNull);
  });

  testWidgets('malformed models structure keeps current model, offers retry and never writes empty model config',
      (tester) async {
    catalog = {
      'instances': [
        {
          'instanceId': 'inst-a',
          'displayName': 'Provider A',
          'available': true,
          'models': 12345,
        },
      ],
    };
    await openEditorFromLauncher(tester);

    await openPicker(tester);
    expect(tester.takeException(), isNull);
    expect(find.byKey(const ValueKey('model-catalog-recovery')), findsOneWidget);
    expect(find.byKey(const ValueKey('model-malformed-inst-a')), findsOneWidget);

    catalog = {
      'instances': [
        {
          'instanceId': 'inst-a',
          'displayName': 'Provider A',
          'available': true,
          'models': {
            'm-a': {'label': 'Alpha'},
            'm-b': {'label': 'Beta'},
          },
        },
      ],
    };
    await tester.tap(find.byKey(const ValueKey('model-catalog-retry-btn')));
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('model-malformed-inst-a')), findsNothing);
    expect(find.byKey(const ValueKey('model-option-m-b')), findsOneWidget);

    await tester.binding.handlePopRoute();
    await tester.pumpAndSettle();

    await scrollToKey(tester, 'bot-edit-description');
    await tester.enterText(find.byKey(const ValueKey('bot-edit-description')), 'changed description');
    await tester.pump();
    await scrollToKey(tester, 'bot-edit-save');
    await tester.tap(find.byKey(const ValueKey('bot-edit-save')));
    await tester.pumpAndSettle();

    expect(patchCalls, hasLength(1));
    final fields = Map<String, Object?>.from(patchCalls.single['fields'] as Map);
    expect(fields.containsKey('modelSelection'), isFalse);
    expect((serverBot['modelSelection'] as Map)['model'], 'm-a');
    expect(tester.takeException(), isNull);
  });
}
