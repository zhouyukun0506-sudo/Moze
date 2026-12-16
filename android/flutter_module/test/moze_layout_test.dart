import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:openmausbot_flutter/moze_layout.dart';

const channel = MethodChannel('com.openmausbot.android/frontend');

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('legacy layouts append newly introduced stable components', () {
    final migrated = MozeLayoutConfig.parse({
      'version': 1,
      'pages': {
        'home': [
          {'id': 'pinned', 'visible': false}
        ]
      }
    });
    expect(migrated.pages['home']!.first['id'], 'pinned');
    expect(migrated.pages['home']!.first['visible'], false);
    expect(migrated.pages['home']!.map((row) => row['id']), contains('usage'));
  });

  testWidgets('layout edits support undo redo and save separately',
      (tester) async {
    final messenger = tester.binding.defaultBinaryMessenger;
    MozeLayoutStore.shared
      ..loaded = false
      ..config = MozeLayoutConfig.defaults()
      ..history = [];
    Map<String, Object?>? saved;
    messenger.setMockMethodCallHandler(channel, (call) async {
      if (call.method == 'getMozeLayoutConfig') return null;
      if (call.method == 'saveMozeLayoutConfig') {
        saved =
            Map<String, Object?>.from((call.arguments as Map)['config'] as Map);
        return true;
      }
      return null;
    });
    addTearDown(() {
      messenger.setMockMethodCallHandler(channel, null);
      MozeLayoutStore.shared.loaded = false;
    });

    await tester.pumpWidget(
        const MaterialApp(home: MozeLayoutEditorPage(pageId: 'home')));
    await tester.pumpAndSettle();
    final firstSwitch = tester.widget<Switch>(find.byType(Switch).first);
    expect(firstSwitch.value, true);
    await tester.tap(find.byType(Switch).first);
    await tester.pump();
    await tester.tap(find.byTooltip('Undo'));
    await tester.pump();
    expect(tester.widget<Switch>(find.byType(Switch).first).value, true);
    await tester.tap(find.byTooltip('Redo'));
    await tester.pump();
    expect(tester.widget<Switch>(find.byType(Switch).first).value, false);
    await tester.tap(find.text('Save layout'));
    await tester.pumpAndSettle();
    expect(saved, isNotNull);
    final home = (saved!['pages'] as Map)['home'] as List;
    expect((home.first as Map)['visible'], false);
  });

  testWidgets('invalid current config falls back to a valid history snapshot',
      (tester) async {
    final messenger = tester.binding.defaultBinaryMessenger;
    MozeLayoutStore.shared.loaded = false;
    final recoverable = MozeLayoutConfig.defaults().toJson();
    (recoverable['pages'] as Map)['home'] = [
      {'id': 'usage', 'visible': false}
    ];
    messenger.setMockMethodCallHandler(
        channel,
        (call) async => {
              'config': {'broken': true},
              'history': [recoverable],
            });
    addTearDown(() {
      messenger.setMockMethodCallHandler(channel, null);
      MozeLayoutStore.shared.loaded = false;
    });
    await MozeLayoutStore.shared.load();
    expect(
        MozeLayoutStore.shared.config.pages['home']!.first['visible'], false);
  });

  testWidgets('configured chat toolbar applies order, visibility and recovery',
      (tester) async {
    final config = MozeLayoutConfig.defaults();
    config.pages['chat'] = [
      {'id': 'board', 'visible': true},
      {'id': 'tools', 'visible': false},
      {'id': 'threads', 'visible': true},
    ];
    MozeLayoutStore.shared.config = config;
    await tester.pumpWidget(MaterialApp(
      home: Scaffold(
        appBar: AppBar(actions: [
          IconButton(
              key: const ValueKey('layout-editor'),
              onPressed: () {},
              icon: const Icon(Icons.tune)),
          MozeConfiguredToolbar(
            pageId: 'chat',
            actions: {
              for (final id in const ['threads', 'tools', 'board'])
                id: IconButton(
                    key: ValueKey('action-$id'),
                    onPressed: () {},
                    icon: const Icon(Icons.circle)),
            },
          ),
        ]),
      ),
    ));
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('toolbar:tools')), findsNothing);
    expect(find.byKey(const ValueKey('layout-editor')), findsOneWidget);
    final boardX =
        tester.getTopLeft(find.byKey(const ValueKey('toolbar:board'))).dx;
    final threadsX =
        tester.getTopLeft(find.byKey(const ValueKey('toolbar:threads'))).dx;
    expect(boardX, lessThan(threadsX));

    config.pages['chat']![0]['visible'] = false;
    MozeLayoutStore.shared.config = config;
    await tester.tap(find.byKey(const ValueKey('toolbar-expand')));
    await tester.pump();
    expect(find.byKey(const ValueKey('toolbar:board')), findsNothing);
    expect(find.byKey(const ValueKey('layout-editor')), findsOneWidget);
  });
}
