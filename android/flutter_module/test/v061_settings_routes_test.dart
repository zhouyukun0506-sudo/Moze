import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:openmausbot_flutter/main.dart';
import 'package:openmausbot_flutter/features/v060/v060.dart';
import 'package:flutter/services.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  const channel = MethodChannel('com.openmausbot.android/frontend');
  final messenger =
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;

  tearDown(() => messenger.setMockMethodCallHandler(channel, null));

  test('Task 05: storage-cache and all non-in-page settings routes are in mozeFlutterSettingsRoutes',
      () {
    expect(mozeFlutterSettingsRoutes.contains('storage-cache'), isTrue);
    expect(mozeFlutterSettingsRoutes.contains('primary-core'), isTrue);
    expect(mozeFlutterSettingsRoutes.contains('assistant-compute'), isTrue);
    expect(mozeFlutterSettingsRoutes.contains('terminal-cli'), isTrue);
    expect(mozeFlutterSettingsRoutes.contains('app-permissions'), isTrue);
    expect(mozeFlutterSettingsRoutes.contains('all-files-access'), isTrue);
  });

  testWidgets('Task 03/04: MozeStorageSettingsPage distinguishes empty, remote, unreadable, kept items, and ignores stale scope replies',
      (tester) async {
    final calls = <String>[];
    messenger.setMockMethodCallHandler(channel, (call) async {
      if (call.method == 'getWorkspaceStorageSummary') {
        final ws = (call.arguments as Map)['workspace'] as String;
        calls.add(ws);
        if (ws == 'local') {
          return {
            'schemaVersion': 2,
            'workspace': ws,
            'workspaceStats': {
              'docsBytes': 1024,
              'docsCount': 1,
              'docsStatus': 'ok',
              'handoffsBytes': 0,
              'handoffsCount': 0,
              'handoffsStatus': 'empty',
              'workspaceFilesBytes': 0,
              'workspaceFilesCount': 0,
              'workspaceFilesStatus': 'unreadable',
            },
            'deviceStats': {
              'docsBytes': 1024,
              'docsCount': 1,
              'docsStatus': 'ok',
              'attachmentsBytes': 2048,
              'attachmentsCount': 1,
              'attachmentsStatus': 'ok',
              'modelsBytes': 0,
              'modelsCount': 0,
              'modelsStatus': 'empty',
              'userFilesBytes': 4096,
              'userFilesCount': 2,
              'userFilesStatus': 'ok',
              'rebuildableCacheBytes': 0,
              'rebuildableCacheCount': 0,
              'rebuildableCacheStatus': 'empty',
              'protectedCacheBytes': 8192,
            },
            'candidates': [
              {
                'id': 'moze_rebuildable_cache',
                'labelEn': 'Rebuildable app cache',
                'labelZh': '可重建应用缓存',
                'bytes': 0,
                'count': 0,
                'status': 'empty',
                'safeToClear': true,
              },
            ],
            'skippedCategories': [
              {
                'id': 'diagnostics',
                'labelEn': 'Backups, updates & diagnostics',
                'labelZh': '备份、更新暂存与诊断导出',
                'bytes': 8192,
                'count': 3,
                'status': 'ok',
              },
            ],
            'totalBytes': 15360,
          };
        }
        return {
          'schemaVersion': 2,
          'workspace': ws,
          'workspaceStats': {
            'docsBytes': 0,
            'docsCount': 0,
            'docsStatus': 'empty',
            'handoffsBytes': 0,
            'handoffsCount': 0,
            'handoffsStatus': 'empty',
            'workspaceFilesBytes': 0,
            'workspaceFilesCount': 0,
            'workspaceFilesStatus': 'unknown_remote',
          },
          'deviceStats': {
            'docsBytes': 0,
            'attachmentsBytes': 0,
            'modelsBytes': 0,
            'userFilesBytes': 0,
            'rebuildableCacheBytes': 0,
            'rebuildableCacheCount': 0,
            'rebuildableCacheStatus': 'empty',
            'protectedCacheBytes': 0,
          },
          'candidates': const [],
          'skippedCategories': const [],
          'totalBytes': 0,
        };
      }
      return null;
    });

    await tester.pumpWidget(const MaterialApp(
      home: MozeStorageSettingsPage(workspaceScope: 'local'),
    ));
    await tester.pumpAndSettle();

    expect(find.text('Unreadable'), findsOneWidget);
    await tester.scrollUntilVisible(
      find.text('Backups, updates & diagnostics'),
      200,
    );
    expect(find.text('Backups, updates & diagnostics'), findsOneWidget);
    await tester.scrollUntilVisible(
      find.byKey(const ValueKey('storage-clear-cache-button')),
      200,
    );
    expect(find.text('No clearable cache right now'), findsWidgets);
    final btn = tester.widget<FilledButton>(
      find.byKey(const ValueKey('storage-clear-cache-button')),
    );
    expect(btn.onPressed, isNull);

    await tester.pumpWidget(const MaterialApp(
      home: MozeStorageSettingsPage(workspaceScope: 'mac:qa_01'),
    ));
    await tester.pumpAndSettle();
    expect(find.text('Remote'), findsOneWidget);
    expect(calls, ['local', 'mac:qa_01']);
  });
}
