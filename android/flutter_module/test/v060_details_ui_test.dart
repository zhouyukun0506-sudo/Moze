import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:openmausbot_flutter/chat_open_trace.dart';
import 'package:openmausbot_flutter/core/workspace_viewport.dart';
import 'package:openmausbot_flutter/features/v060/v060.dart';
import 'package:openmausbot_flutter/open_failure_diagnostics.dart';
import 'package:openmausbot_flutter/widgets/chat_markdown.dart';
import 'package:openmausbot_flutter/widgets/moze_diagnostics_preview.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  const channel = MethodChannel('com.openmausbot.android/frontend');
  final messenger =
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;

  tearDown(() => messenger.setMockMethodCallHandler(channel, null));

  test('D01/D06/D07/D10/D12 helpers preserve semantics & privacy', () {
    // D01 & D12: Open process trace counts manual retries without PII.
    final trace = MozeOpenProcessTrace();
    trace.begin(MozeOpenSource.notification);
    trace.mark(MozeOpenProcessPhase.intent);
    trace.recordManualRetry();
    trace.recordManualRetry();
    final map = trace.toRedactedMap();
    expect(map['manualRetryCount'], 2);
    final formatted =
        formatRedactedProcessTrace(map, (en, _) => en);
    expect(formatted, contains('manual retries: 2'));

    // D06: Strip uniform line numbers without touching normal indented code.
    expect(
      mozeStripCodeLineNumbers('  1 | final x = 1;\n  2 | print(x);'),
      'final x = 1;\nprint(x);',
    );
    expect(
      mozeStripCodeLineNumbers('void main() {\n  print(42);\n}'),
      'void main() {\n  print(42);\n}',
    );

    // D07: Middle ellipsis preserves file extension.
    final short = mozeMiddleEllipsisFilename(
      'very_long_quarterly_budget_spreadsheet_final_v2.xlsx',
      maxChars: 24,
    );
    expect(short.endsWith('.xlsx'), isTrue);
    expect(short, contains('…'));
    expect(short.length, lessThanOrEqualTo(24));

    // D10: Unified 840px layout breakpoint.
    expect(usesMozeDesktop(840), isTrue);
    expect(usesMozeDesktop(839), isFalse);
  });

  testWidgets('D11 MozeStorageSettingsPage shows breakdown & clears cache only',
      (tester) async {
    var cleared = false;
    messenger.setMockMethodCallHandler(channel, (call) async {
      if (call.method == 'getWorkspaceStorageSummary') {
        return {
          'docsBytes': 4096,
          'docsCount': 1,
          'attachmentsBytes': 8192,
          'attachmentsCount': 1,
          'rebuildableCacheBytes': cleared ? 0 : 10240,
          'rebuildableCacheCount': cleared ? 0 : 2,
          'userFilesBytes': 2048,
          'userFilesCount': 1,
        };
      }
      if (call.method == 'clearAppRebuildableCache') {
        cleared = true;
        return {'clearedBytes': 10240, 'clearedCount': 2, 'skippedCount': 0, 'failedCount': 0};
      }
      return null;
    });

    await tester.pumpWidget(const MaterialApp(
      home: MozeStorageSettingsPage(workspaceScope: 'local'),
    ));
    await tester.pumpAndSettle();

    await tester.scrollUntilVisible(find.text('10.0KB'), 200);
    expect(find.text('10.0KB'), findsOneWidget);
    expect(find.text('4.0KB'), findsOneWidget);
    expect(find.text('2.0KB'), findsOneWidget);
    await tester.scrollUntilVisible(find.text('Clear rebuildable cache'), 200);
    await tester.tap(find.text('Clear rebuildable cache'));
    await tester.pumpAndSettle();

    expect(cleared, isTrue);
    expect(find.text('4.0KB'), findsOneWidget);
    await tester.scrollUntilVisible(find.textContaining('Cleared 10.0KB'), 200);
    expect(find.textContaining('Cleared 10.0KB'), findsOneWidget);
    expect(find.textContaining('documents and workspace files were kept'),
        findsOneWidget);
  });
}
