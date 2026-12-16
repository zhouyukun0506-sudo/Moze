import 'dart:async';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:openmausbot_flutter/main.dart' show FlutterDataPage;

void main() {
  const ch = MethodChannel('com.openmausbot.android/frontend');
  final m =
      TestWidgetsFlutterBinding.ensureInitialized().defaultBinaryMessenger;
  tearDown(() => m.setMockMethodCallHandler(ch, null));

  const root = '/synthetic/alpha';
  String active = root;
  bool local = true;
  final mutations = <Map>[];
  Map<String, Object?> item(String rel) => {
        'name': rel.split('/').last,
        'path': '$active/$rel',
        'size': 42,
        'modified': 201,
        'origin': 'Demo',
        'originKind': 'workspace',
        'mime': 'text/plain',
        'isText': true,
      };
  Future<void> open(WidgetTester t,
      {String id = 'a',
      Future<Object?> Function(Map)? mutate,
      bool modern = true,
      bool mac = false}) async {
    active = root;
    local = true;
    mutations.clear();
    m.setMockMethodCallHandler(ch, (call) async {
      switch (call.method) {
        case 'getActiveWorkspace':
          return local
              ? {'mode': 'local', 'workspaceEpoch': 3}
              : {
                  'mode': 'mac',
                  'id': 'paired',
                  'label': 'Other',
                  'workspaceEpoch': 4
                };
        case 'getSurfaceSnapshot':
          return {
            'workspaceRoot': active,
            'workspaceId': id,
            'workspaceName': 'Demo',
            'files': [
              item('imports/one.txt'),
              item('imports/two.txt'),
              item('archive/old.txt'),
              {
                ...item('foreign.txt'),
                'path': '/synthetic/alpha-old/foreign.txt'
              },
              {...item('outside.txt'), 'path': '$active/imports/../outside.txt'}
            ],
            'fileOps': ifNullOps(modern),
            'trashedFiles': [
              item(mac
                  ? 'imports/.moze-trash/beta/kept.txt'
                  : '.moze-trash/beta/kept.txt')
            ],
          };
        case 'readFilePreview':
          return 'hello world';
        case 'importWorkspaceFiles':
          return {
            'count': 1,
            'duplicateCount': 2,
            'failedCount': 3,
            'failures': [
              {'name': 'private', 'reason': '/private/home/key'}
            ]
          };
        case 'mutateWorkspaceFile':
          final arg = call.arguments as Map;
          mutations.add(arg);
          if (mutate != null) return await mutate(arg);
          if (arg['operation'] == 'restore') {
            return {'path': '$active/imports/kept.txt', 'name': 'kept.txt'};
          }
          if (arg['operation'] == 'copy') {
            return {
              'path': '$active/archive/one (2).txt',
              'name': 'one (2).txt'
            };
          }
          return {
            'path': '$active/.moze-trash/demo/one.txt',
            'name': 'one.txt'
          };
        case 'renameWorkspaceFile':
        case 'deleteWorkspaceFile':
          mutations.add(call.arguments as Map);
          return false;
      }
      return null;
    });
    await t.pumpWidget(MaterialApp(
        theme: ThemeData(
            platform: mac ? TargetPlatform.macOS : TargetPlatform.android),
        home: FlutterDataPage(
            surface: 'files', bots: const [], onOpenChat: (_, __) async {})));
    await t.pumpAndSettle();
  }

  Finder menu(String n) =>
      find.byKey(ValueKey('file-menu-$root/imports/$n.txt'));
  Future<void> choose(WidgetTester t, String txt) async {
    final checked = find.ancestor(
        of: find.text(txt),
        matching: find.byType(CheckedPopupMenuItem<String>));
    await t
        .tap(checked.evaluate().isEmpty ? find.text(txt).last : checked.last);
    await t.pumpAndSettle();
  }

  testWidgets('snapshot paths and breadcrumbs stay in the active project',
      (t) async {
    await open(t, id: 'browse');
    expect(find.text('one.txt'), findsOneWidget);
    expect(find.text('foreign.txt'), findsNothing);
    expect(find.text('outside.txt'), findsNothing);
    await t.tap(find.byTooltip('File view'));
    await t.pumpAndSettle();
    await choose(t, 'Folders');
    await choose(t, 'imports');
    expect(find.text('one.txt'), findsOneWidget);
    expect(find.text('old.txt'), findsNothing);
    await t.tap(find.byTooltip('Favorite folder'));
    await t.pumpAndSettle();
    await t.tap(find.text('one.txt'));
    await t.pumpAndSettle();
    expect(find.text('hello world'), findsOneWidget);
    await t.binding.handlePopRoute();
    await t.pumpAndSettle();
    await t.tap(find.byTooltip('File view'));
    await t.pumpAndSettle();
    await choose(t, 'Recently opened');
    expect(find.text('one.txt'), findsOneWidget);
    expect(find.text('two.txt'), findsNothing);
    active = '/synthetic/bravo';
    await t.tap(find.byTooltip('Refresh'));
    await t.pumpAndSettle();
    await t.tap(find.byTooltip('File view'));
    await t.pumpAndSettle();
    await choose(t, 'Favorite folders');
    expect(find.text('imports'), findsNothing);
  });
  testWidgets(
      'delete uses recoverable trash with pinned paths and real results',
      (t) async {
    await open(t, id: 'trash');
    await t.tap(menu('one'));
    await t.pumpAndSettle();
    await choose(t, 'Move to Trash');
    expect(mutations, isEmpty);
    await choose(t, 'Move to Trash');
    expect(mutations.single, containsPair('operation', 'trash'));
    expect(mutations.single, containsPair('workspaceRoot', root));
    expect(mutations.single, containsPair('expectedSize', 42));
    expect(mutations.single, containsPair('expectedModified', 201));
    await t.tap(find.byTooltip('File view'));
    await t.pumpAndSettle();
    await choose(t, 'Trash');
    expect(find.text('kept.txt'), findsOneWidget);
    await t.tap(find.byTooltip('File actions'));
    await t.pumpAndSettle();
    await choose(t, 'Restore');
    expect(mutations.last, containsPair('operation', 'restore'));
  });
  testWidgets('workspace changes during confirmation reject the write',
      (t) async {
    await open(t, id: 'switch');
    await t.tap(menu('one'));
    await t.pumpAndSettle();
    await choose(t, 'Move to Trash');
    local = false;
    await choose(t, 'Move to Trash');
    expect(mutations, isEmpty);
    expect(find.text('one.txt'), findsNothing);
  });
  testWidgets(
      'stop batch only after the current item and never use hard delete',
      (t) async {
    final pending = Completer<Object?>();
    await open(t, id: 'batch', mutate: (_) => pending.future);
    await t.longPress(find.text('one.txt'));
    await t.pumpAndSettle();
    await choose(t, 'two.txt');
    await t.tap(find.byTooltip('Move to Trash'));
    await t.pumpAndSettle();
    await t.tap(find.text('Move to Trash').last);
    await t.pump();
    await t.pump(const Duration(milliseconds: 400));
    expect(mutations, hasLength(1));
    await t.tap(find.byTooltip('Stop after this file'));
    await t.pump();
    pending.complete(
        {'path': '$active/.moze-trash/demo/one.txt', 'name': 'one.txt'});
    await t.pumpAndSettle();
    expect(mutations, hasLength(1));
    expect(mutations.first['operation'], 'trash');
    expect(t.takeException(), isNull);
  });
  testWidgets('Mac trash in original folder survives scoped filtering',
      (t) async {
    await open(t, id: 'mac', mac: true);
    await t.tap(find.byTooltip('File view'));
    await t.pumpAndSettle();
    await choose(t, 'Trash');
    expect(find.text('kept.txt'), findsOneWidget);
    await t.tap(find.byTooltip('File actions'));
    await t.pumpAndSettle();
    await choose(t, 'Restore');
    expect(mutations.single['path'], '$root/imports/.moze-trash/beta/kept.txt');
    expect(find.textContaining('1 of 1 completed'), findsOneWidget);
  });
  testWidgets('copy picks only a known folder and reports collision names',
      (t) async {
    await open(t, id: 'copy');
    await t.tap(menu('one'));
    await t.pumpAndSettle();
    await choose(t, 'Copy to…');
    await choose(t, 'archive');
    expect(mutations.single['directory'], '$root/archive');
    expect(find.textContaining('one (2).txt'), findsOneWidget);
  });
  testWidgets('failed trash stops the batch without deleting permanently',
      (t) async {
    await open(t, id: 'failure', mutate: (_) async => null);
    await t.longPress(find.text('one.txt'));
    await t.pumpAndSettle();
    await choose(t, 'two.txt');
    await t.tap(find.byTooltip('Move to Trash'));
    await t.pumpAndSettle();
    await choose(t, 'Move to Trash');
    expect(mutations.single['operation'], 'trash');
    expect(find.textContaining('Unconfirmed'), findsOneWidget);
  });
  testWidgets('partial import shows accurate counts and no backend details',
      (t) async {
    await open(t, id: 'import');
    await t.tap(find.byTooltip('Import files'));
    await t.pumpAndSettle();
    expect(find.textContaining('1 imported'), findsOneWidget);
    expect(find.textContaining('2 duplicates'), findsOneWidget);
    expect(find.textContaining('3 failed'), findsOneWidget);
    expect(find.textContaining('/private/home'), findsNothing);
  });
}

List<String> ifNullOps(bool enabled) =>
    enabled ? ['copy', 'move', 'trash', 'restore'] : [];
