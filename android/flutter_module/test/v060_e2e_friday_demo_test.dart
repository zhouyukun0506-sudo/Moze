import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:openmausbot_flutter/chat_open_trace.dart';
import 'package:openmausbot_flutter/features/v060/v060.dart';
import 'package:openmausbot_flutter/open_failure_diagnostics.dart';
import 'package:openmausbot_flutter/widgets/moze_diagnostics_preview.dart';

/// Continuous 6-step synthetic Friday demo covering F1–F6, UI 1–10, and D12.
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  const channel = MethodChannel('com.openmausbot.android/frontend');
  final messenger =
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;

  tearDown(() {
    MozeCompareStagingController.shared.clear();
    MozeContextFolderStore.shared.resetForTest();
    MozeEditableDocStore.shared.resetForTest();
    MozeContinuationController.shared.resetForTest();
    MozeFollowUpReminderStore.shared.resetForTest();
    messenger.setMockMethodCallHandler(channel, null);
  });

  test('Friday 6-step E2E workflow preserves provenance, safety & redaction',
      () async {
    messenger.setMockMethodCallHandler(channel, (call) async {
      switch (call.method) {
        case 'writeEditableDocs':
          return {'status': 'saved', 'revision': 1};
        case 'offerContinuationHandoff':
          throw PlatformException(code: 'timeout', message: 'Dropped receipt');
        case 'verifyContinuationHandoff':
          return {
            'handoff': {
              'handoffId': call.arguments['handoffId'],
              'direction': 'phoneToMac',
              'deviceId': 'mac_qa_01',
              'deviceLabel': 'QA Mac',
              'workspaceScope': 'mac:mac_qa_01',
              'hasSharedWorkspaceAccess': true,
              'location': {
                'botId': 'bot_qa',
                'threadId': 'thread_qa',
                'messageId': 'm_2',
              },
              'status': 'pending',
              'writeCount': 0,
              'updatedAtMs': 1000,
            },
          };
        case 'respondContinuationHandoff':
          return {
            'handoff': {
              'handoffId': call.arguments['handoffId'],
              'direction': 'phoneToMac',
              'deviceId': 'mac_qa_01',
              'deviceLabel': 'QA Mac',
              'workspaceScope': 'mac:mac_qa_01',
              'hasSharedWorkspaceAccess': true,
              'location': {
                'botId': 'bot_qa',
                'threadId': 'thread_qa',
                'messageId': 'm_2',
              },
              'status': 'accepted',
              'writeCount': 0,
              'draftText': 'Please double-check Friday table totals.',
              'updatedAtMs': 2000,
            },
          };
        case 'scheduleFollowUpReminder':
          return {'granted': true};
        default:
          return {'ok': true};
      }
    });

    // Step 1 (F2): Compare two synthetic replies and synthesize with provenance.
    const ansA = MozeCompareCandidate(
      id: 'm1',
      workspace: 'mac:mac_qa_01',
      botId: 'bot_qa',
      threadId: 'thread_qa',
      messageId: 'm_1',
      threadTitle: 'Friday Release Plan',
      assistantName: 'Planner A',
      timestampMs: 1000,
      text: '# Summary\n\nTarget latency is 120ms.\n\nKeep backup active.',
    );
    const ansB = MozeCompareCandidate(
      id: 'm2',
      workspace: 'mac:mac_qa_01',
      botId: 'bot_qa',
      threadId: 'thread_qa',
      messageId: 'm_2',
      threadTitle: 'Friday Release Plan',
      assistantName: 'Planner B',
      timestampMs: 1500,
      text: '# Summary\n\nTarget latency is 95ms.\n\nKeep backup active.',
    );
    MozeCompareStagingController.shared.stageFirst(ansA);
    final compare = MozeCompareSessionState(
      left: MozeCompareStagingController.shared.first!,
      right: ansB,
    );
    compare.picks[compare.result.diffIndices.single] = MozeComparePick.right;
    final synth = compare.buildSynthesis();
    expect(synth[1].source.messageId, 'm_2');

    // Step 2 (F4 + UI 8): Create editable doc, edit, version, restore 1 paragraph.
    final docStore = MozeEditableDocStore.shared;
    final doc = docStore.createFromSegments(
      workspace: 'mac:mac_qa_01',
      title: 'Friday Final Brief',
      segments: synth
          .map((s) => (text: s.markdown, source: s.source))
          .toList(growable: false),
    );
    final v1 = doc.versions.first;
    docStore.updateMarkdown(
      'mac:mac_qa_01',
      doc.id,
      markdown:
          '# Summary (Updated)\n\nTarget latency is 95ms.\n\nKeep /Users/qa/secret/notes.txt backup active.',
      debounce: Duration.zero,
    );
    docStore.saveNamedVersion('mac:mac_qa_01', doc.id, label: 'v2');
    final restored = docStore.restoreParagraphFromVersion(
      workspace: 'mac:mac_qa_01',
      docId: doc.id,
      paragraphIndex: 0,
      fromVersionId: v1.versionId,
    );
    expect(restored!.paragraphs[0].text, '# Summary');
    expect(restored.paragraphs[1].text, 'Target latency is 95ms.');
    final exportMd = docStore.buildExportPreview(
      restored,
      format: 'md',
      includeSources: true,
    );
    expect(exportMd, isNot(contains('/Users/qa')));

    // Step 3 (F3): Save doc excerpt & artifact into Context Folder.
    final folderStore = MozeContextFolderStore.shared;
    final folder = folderStore.createFolder('mac:mac_qa_01', 'Friday Kit');
    folderStore.addItem(
      workspace: 'mac:mac_qa_01',
      folderId: folder.id,
      kind: MozeContextItemKind.excerpt,
      title: 'Brief P2',
      content: restored.paragraphs[1].text,
      source: restored.paragraphs[1].source!,
    );
    final preview = folderStore.buildSendPreview(
      workspace: 'mac:mac_qa_01',
      folderId: folder.id,
      recipientAssistant: 'Reviewer',
    );
    expect(preview.hasSendable, isTrue);

    // Step 4 (F5): Bidirectional handoff with dropped receipt -> read-only verify.
    final handoffCtrl = MozeContinuationController.shared;
    await handoffCtrl.offerHandoff(
      deviceId: 'mac_qa_01',
      deviceLabel: 'QA Mac',
      workspaceScope: 'mac:mac_qa_01',
      hasSharedWorkspaceAccess: true,
      location: const {'botId': 'bot_qa', 'threadId': 'thread_qa', 'messageId': 'm_2'},
      consent: const MozeContinuationConsent(includeDraft: true),
      draftText: 'Please double-check Friday table totals.',
    );
    expect(handoffCtrl.lastStatus, MozeContinuationUiStatus.needsVerify);
    final verified = await handoffCtrl.verifyReadOnly(
      handoffId: handoffCtrl.lastHandoffId!,
      deviceId: 'mac_qa_01',
      workspaceScope: 'mac:mac_qa_01',
    );
    expect(verified?.writeCount, 0);
    await handoffCtrl.respond(
      item: verified!,
      decision: 'accept',
      workspaceScope: 'mac:mac_qa_01',
    );
    expect(
      handoffCtrl.independentDraftFor('mac:mac_qa_01:thread_qa'),
      'Please double-check Friday table totals.',
    );

    // Step 5 (F1 + F6): Fork tree + reminder arrival.
    final branchTree = MozeBranchTree.build([
      {'threadId': 'thread_qa', 'title': 'Friday Release Plan', 'updatedAt': 100},
      {
        'threadId': 'thread_branch_1',
        'title': 'Latency Sub-Branch',
        'updatedAt': 200,
        'origin': {'threadId': 'thread_qa', 'messageId': 'm_2'},
      },
    ]);
    expect(branchTree.branchesAtMessage('thread_qa', 'm_2').single.threadId,
        'thread_branch_1');

    final remStore = MozeFollowUpReminderStore.shared;
    final rem = await remStore.createReminder(
      workspace: 'mac:mac_qa_01',
      deviceId: 'mac_qa_01',
      targetKind: MozeReminderTargetKind.message,
      source: const MozeSourceRef(
        workspace: 'mac:mac_qa_01',
        botId: 'bot_qa',
        threadId: 'thread_qa',
        messageId: 'm_2',
      ),
      title: 'Verify Friday numbers',
      dueAtMs: DateTime.now()
          .subtract(const Duration(minutes: 1))
          .millisecondsSinceEpoch,
    );
    remStore.markArrived(rem.reminderId);
    expect(remStore.activeReturnReminderId, rem.reminderId);

    // Step 6 (D12): Redacted diagnostics check.
    final trace = MozeOpenProcessTrace();
    trace.begin(MozeOpenSource.notification);
    trace.mark(MozeOpenProcessPhase.interactive);
    final traceText =
        formatRedactedProcessTrace(trace.toRedactedMap(), (en, _) => en);
    expect(traceText, isNot(contains('Tokyo VPS')));
    expect(traceText, isNot(contains('mac_qa_01')));
  });
}
