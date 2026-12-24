import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:openmausbot_flutter/core/moze_bridge.dart';
import 'package:openmausbot_flutter/features/v060/v060.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  final savedState = <String, Map<String, Object?>>{};
  final channelCalls = <String>[];

  setUp(() {
    savedState.clear();
    channelCalls.clear();
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(mozeFrontendChannel, (call) async {
      channelCalls.add(call.method);
      if (call.method == 'saveWidgetState') {
        final args = Map<String, Object?>.from(call.arguments as Map);
        savedState['${args['key']}'] =
            Map<String, Object?>.from(args['state'] as Map);
        return null;
      }
      if (call.method == 'getWidgetState') {
        final args = Map<String, Object?>.from(call.arguments as Map);
        return savedState['${args['key']}'];
      }
      if (call.method == 'cancelFollowUpReminder' ||
          call.method == 'scheduleFollowUpReminder') {
        return <String, Object?>{'granted': true};
      }
      if (call.method == 'writeEditableDocs') {
        return <String, Object?>{'status': 'saved', 'revision': 1};
      }
      if (call.method == 'readEditableDocs') {
        return <String, Object?>{'revision': 0, 'docs': const []};
      }
      return null;
    });
  });

  tearDown(() {
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(mozeFrontendChannel, null);
    MozeEditableDocStore.shared.resetForTest();
    MozeFollowUpReminderStore.shared.resetForTest();
    MozeContextFolderStore.shared.resetForTest();
    MozeCompareStagingController.shared.clear();
  });

  test('compare staging persists json and purges on revocation', () async {
    final c = MozeCompareCandidate(
      id: 'm1',
      workspace: 'local',
      botId: 'botA',
      threadId: 'th1',
      messageId: 'm1',
      threadTitle: 'Thread 1',
      assistantName: 'Helper',
      modelName: 'local-stub',
      timestampMs: 1700000000000,
      text: 'Answer A',
    );
    final decoded = MozeCompareCandidate.fromJson(c.toJson());
    expect(decoded, isNotNull);
    expect(decoded!.modelName, 'local-stub');
    expect(decoded.text, 'Answer A');

    MozeCompareStagingController.shared.stageFirst(c);
    expect(savedState.containsKey(MozeCompareStagingController.storageKey), isTrue);

    MozeCompareStagingController.shared
        .purgeRevokedSource(workspace: 'local', botId: 'botA');
    expect(MozeCompareStagingController.shared.hasFirst, isFalse);
  });

  test('editable doc preserves paragraph ids across blank line insert and reorder',
      () {
    final store = MozeEditableDocStore.shared;
    final srcA = const MozeSourceRef(
      workspace: 'local',
      threadId: 't1',
      messageId: 'm1',
    );
    final srcB = const MozeSourceRef(
      workspace: 'local',
      threadId: 't1',
      messageId: 'm2',
    );
    final doc = store.createFromSegments(
      workspace: 'local',
      title: 'Draft',
      segments: [
        (text: 'First paragraph content', source: srcA),
        (text: 'Second paragraph content', source: srcB),
      ],
    );
    final idA = doc.paragraphs[0].id;
    final idB = doc.paragraphs[1].id;

    // Reorder and insert a blank line between paragraphs.
    store.updateMarkdown(
      'local',
      doc.id,
      markdown: 'Second paragraph content\n\n\n\nFirst paragraph content',
      debounce: Duration.zero,
    );
    final updated = store.docById('local', doc.id)!;
    expect(updated.paragraphs[0].id, idB);
    expect(updated.paragraphs[0].source?.messageId, 'm2');
    expect(updated.paragraphs[1].id, idA);
    expect(updated.paragraphs[1].source?.messageId, 'm1');
  });

  test('reminder reschedule cancels old alarm before scheduling replacement',
      () async {
    final store = MozeFollowUpReminderStore.shared;
    final rem = await store.createReminder(
      workspace: 'local',
      deviceId: 'local',
      targetKind: MozeReminderTargetKind.message,
      source: const MozeSourceRef(
        workspace: 'local',
        threadId: 't1',
        messageId: 'm21',
      ),
      title: 'Check msg 21',
      dueAtMs: DateTime.now().add(const Duration(hours: 1)).millisecondsSinceEpoch,
    );
    channelCalls.clear();
    final nextDue =
        DateTime.now().add(const Duration(hours: 3)).millisecondsSinceEpoch;
    await store.reschedule(rem.reminderId, nextDue);
    expect(channelCalls.indexOf('cancelFollowUpReminder'),
        lessThan(channelCalls.indexOf('scheduleFollowUpReminder')));
    expect(store.byId(rem.reminderId)!.dueAtMs, nextDue);

    await store.complete(rem.reminderId);
    expect(store.byId(rem.reminderId)!.status, MozeReminderStatus.completed);
    await store.reopen(rem.reminderId);
    expect(store.byId(rem.reminderId)!.status, MozeReminderStatus.pending);
  });

  testWidgets('context folder footer names exceeding items and recipient model',
      (tester) async {
    final store = MozeContextFolderStore.shared;
    final folder = store.createFolder('local', 'Docs');
    store.addItem(
      workspace: 'local',
      folderId: folder.id,
      kind: MozeContextItemKind.file,
      title: 'Huge.txt',
      fileName: 'Huge.txt',
      content: 'x' * 100,
      byteSize: MozeContextFolderStore.maxSingleItemBytes + 10,
      source: const MozeSourceRef(workspace: 'local', messageId: 'm1'),
    );
    await tester.pumpWidget(MaterialApp(
      home: Scaffold(
        body: MozeContextFolderSheet(
          store: store,
          workspaceScope: 'local',
          assistantName: 'Helper',
          modelName: null,
        ),
      ),
    ));
    await tester.pumpAndSettle();
    expect(find.textContaining('Huge.txt'), findsWidgets);
    expect(find.textContaining('Model unknown'), findsOneWidget);
    expect(find.byTooltip('Move down'), findsOneWidget);
  });

  testWidgets('safe markdown preview renders heading, code, quote, table, formula',
      (tester) async {
    final store = MozeEditableDocStore.shared;
    final doc = store.createFromSegments(
      workspace: 'local',
      title: 'Spec',
      segments: const [
        (
          text: '# Title\n\n> quote\n\n```dart\nfinal x = 1;\n```\n\n| A | B |\n| - | - |\n\n\$\$E=mc^2\$\$',
          source: null,
        ),
      ],
    );
    await tester.pumpWidget(MaterialApp(
      home: Scaffold(
        body: MozeEditableDocView(
          store: store,
          workspaceScope: 'local',
          docId: doc.id,
          onClose: () {},
        ),
      ),
    ));
    await tester.pumpAndSettle();
    await tester.tap(find.byTooltip('Preview & citations'));
    await tester.pumpAndSettle();
    expect(find.text('Title'), findsOneWidget);
    expect(find.text('quote'), findsOneWidget);
    expect(find.textContaining('final x = 1;'), findsOneWidget);
    expect(find.textContaining('| A | B |'), findsOneWidget);
    expect(find.textContaining(r'$$E=mc^2$$'), findsOneWidget);
  });
}
