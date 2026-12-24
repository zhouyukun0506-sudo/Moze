import 'dart:async';

import 'package:flutter/foundation.dart' show debugDefaultTargetPlatformOverride;
import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:openmausbot_flutter/handoff_history.dart';
import 'package:openmausbot_flutter/main.dart' show WorkbenchPage;
import 'package:openmausbot_flutter/task_artifact_handoff.dart';
import 'package:openmausbot_flutter/widgets/moze_handoff_history.dart';
import 'package:openmausbot_flutter/widgets/task_outputs.dart';

const _digest = 'a0a0a0a0a0a0a0a0a0a0a0a0a0a0a0a0a0a0a0a0a0a0a0a0a0a0a0a0a0a0a0a0';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  final messenger =
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
  const frontend = MethodChannel('com.openmausbot.android/frontend');
  const tx = 'tx_0123456789abcdef01234567';
  final now = DateTime.utc(2026, 12, 18, 12);

  setUp(() {
    MozeHandoffLedger.resetForTesting();
    MozeHandoffLedger.clock = () => now;
    messenger.setMockMethodCallHandler(frontend, (call) async {
      if (call.method == 'getWidgetState') return null;
      if (call.method == 'saveWidgetState') return null;
      return null;
    });
  });

  tearDown(() {
    messenger.setMockMethodCallHandler(frontend, null);
    MozeHandoffLedger.resetForTesting();
  });

  test('recent and same-name helpers reuse the single ledger', () async {
    final ledger = MozeHandoffLedger.instance;
    final first = await ledger.recordPhoneToMacReceipt(
      macId: 'mac-1',
      macLabel: 'Studio',
      workspace: 'local',
      requestedName: 'report.pdf',
      savedName: 'report.pdf',
      size: 100,
      sha256: _digest,
      transferId: tx,
      uploadId: 'upload-1',
      atMs: now.millisecondsSinceEpoch - 1000,
    );
    final second = await ledger.recordPhoneToMacReceipt(
      macId: 'mac-1',
      macLabel: 'Studio',
      workspace: 'local',
      requestedName: 'report.pdf',
      savedName: 'report.pdf',
      size: 200,
      sha256: 'b' * 64,
      transferId: 'tx_abcdef0123456789abcdef01',
      uploadId: 'upload-2',
      atMs: now.millisecondsSinceEpoch,
    );
    expect(first, isNotNull);
    expect(second, isNotNull);
    expect(ledger.latestForWorkspace('local', now: now)!.id, second!.id);
    expect(ledger.latestForWorkspace('mac:other', now: now), isNull);
    expect(ledger.hasDifferentContentPeer(second), isTrue);
    expect(ledger.sameNamePeers(second).single.id, first!.id);
    expect(ledger.latestForWorkspace('local',
            now: now.add(const Duration(days: 31))),
        isNull);
    await ledger.clearRecord(second.id);
    await ledger.clearRecord(first.id);
    expect(ledger.latestForWorkspace('local', now: now), isNull);
    // Legacy records without a verifiable identity are not offered by the shortcut.
    final legacy = await ledger.recordPhoneToMacReceipt(
      macId: 'mac-1',
      macLabel: 'Studio',
      workspace: 'local',
      requestedName: 'legacy.txt',
      savedName: 'legacy.txt',
      size: 3,
      atMs: now.millisecondsSinceEpoch,
    );
    expect(legacy, isNotNull);
    expect(ledger.latestForWorkspace('local', now: now), isNull);
  });

  testWidgets('recent shortcut opens location, listens to verification and disappears on clear',
      (tester) async {
    final ledger = MozeHandoffLedger.instance;
    final record = await ledger.recordPhoneToMacReceipt(
      macId: 'mac-1',
      macLabel: 'Studio',
      workspace: 'local',
      requestedName: 'report.pdf',
      savedName: 'report.pdf',
      size: 100,
      sha256: _digest,
      transferId: tx,
      uploadId: 'upload-1',
      atMs: now.millisecondsSinceEpoch,
    );
    expect(record, isNotNull);
    final calls = <String>[];
    final files = MozeHandoffFileService(invoke: (call) async {
      calls.add(call.method);
      if (call.method == 'getComputerConnections') {
        return [
          {'id': 'mac-1', 'online': true, 'state': 'connected'}
        ];
      }
      if (call.method == 'locateHandoffFile') {
        return {
          'status': 'located',
          'name': 'report.pdf',
          'size': 100,
          'sha256': _digest,
        };
      }
      return null;
    });
    await tester.pumpWidget(MaterialApp(
      home: Scaffold(
        body: SingleChildScrollView(
          child: MozeRecentHandoffShortcut(
            workspace: 'local',
            ledger: ledger,
            files: files,
          ),
        ),
      ),
    ));
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('recent-handoff-shortcut')),
        findsOneWidget);
    expect(find.text('report.pdf'), findsOneWidget);
    await tester.tap(find.byKey(const ValueKey('recent-handoff-locate')));
    await tester.pumpAndSettle();
    expect(calls, contains('locateHandoffFile'));
    expect(find.textContaining('Showed the saved file on the Mac.'),
        findsOneWidget);
    expect(ledger.recordById(record!.id)!.verifiedAtMs, isNotNull);
    await ledger.clearRecord(record.id);
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('recent-handoff-shortcut')), findsNothing);
  });

  test('artifact planner blocks missing identity, offline/revoked targets and target swap',
      () {
    const planner = MozeTaskArtifactHandoffPlanner();
    const source = MozeArtifactSource(
        name: 'report.pdf', artifactRef: 'artifact:1', size: 10, verified: true);
    const missing = MozeArtifactSource(name: 'x.txt', artifactRef: null);
    const online = MozeArtifactTarget(
        id: 'mac-1', label: 'Studio', online: true, paired: true, epoch: 1);
    const offline = MozeArtifactTarget(
        id: 'mac-1', label: 'Studio', online: false, paired: true, epoch: 1);
    const revoked = MozeArtifactTarget(
        id: 'mac-1',
        label: 'Studio',
        online: true,
        paired: true,
        revoked: true,
        epoch: 1);
    expect(planner.preview(source: missing, target: online).block,
        MozeArtifactHandoffBlock.sourceIdentityMissing);
    expect(planner.preview(source: source, target: null).block,
        MozeArtifactHandoffBlock.noTargetSelected);
    expect(planner.preview(source: source, target: offline).block,
        MozeArtifactHandoffBlock.targetOffline);
    expect(planner.preview(source: source, target: revoked).block,
        MozeArtifactHandoffBlock.targetRevoked);
    final good = planner.preview(source: source, target: online);
    expect(good.canSubmit, isTrue);
    expect(
        planner.validateForSubmit(good, freshTargets: const [offline]),
        MozeArtifactHandoffBlock.targetOffline);
    expect(
        planner.validateForSubmit(good, freshTargets: const [
          MozeArtifactTarget(
              id: 'mac-1', label: 'Studio', online: true, paired: true, epoch: 2)
        ]),
        MozeArtifactHandoffBlock.targetChanged);
    expect(
        planner.validateForSubmit(good, freshTargets: const [
          MozeArtifactTarget(
              id: 'mac-2', label: 'Other', online: true, paired: true)
        ]),
        MozeArtifactHandoffBlock.targetChanged);
    final request = planner.request(good)!;
    expect(request.sourceName, 'report.pdf');
    expect(request.targetId, 'mac-1');
    expect(request.direction, 'phoneToMac');
  });

  testWidgets('artifact handoff requires explicit target and rechecks before submit',
      (tester) async {
    final requests = <MozeArtifactHandoffRequest>[];
    var fresh = <Map<String, Object?>>[
      {'id': 'mac-1', 'label': 'Studio', 'online': true, 'paired': true, 'fileAllowed': true},
      {'id': 'mac-2', 'label': 'Travel', 'online': true, 'paired': true, 'fileAllowed': true},
    ];
    final detail = <String, Object?>{
      'threadId': 'thread-1',
      'botId': 'bot-1',
      'handoffSource': {
        'origin': 'local',
        'workspaceId': 'w1',
        'targetId': 't1'
      },
      'events': [
        {
          'id': 'msg1',
          'role': 'bot',
          'at': 100,
          'files': [
            {
              'kind': 'file',
              'name': 'report.pdf',
              'ref': 'artifact:task-1'
            }
          ],
        }
      ],
    };
    await tester.binding.setSurfaceSize(const Size(390, 900));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    await tester.pumpWidget(MaterialApp(
      home: Scaffold(
        body: ListView(children: [
          TaskOutputs(
            detail: detail,
            assistant: 'Fixture',
            time: (ms) => '$ms',
            reload: () async => detail,
            loadHandoffTargets: () async => fresh,
            onTransferArtifact: (request) async => requests.add(request),
          ),
        ]),
      ),
    ));
    await tester.pumpAndSettle();
    await tester.tap(find.text('report.pdf'));
    await tester.pumpAndSettle();
    final transfer = find.byKey(
        const ValueKey('task-artifact-transfer-msg1-0'));
    await tester.tap(transfer);
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('artifact-handoff-dialog')),
        findsOneWidget);
    expect(find.text('To be read from the source'), findsOneWidget);
    final confirm = find.byKey(const ValueKey('artifact-handoff-confirm'));
    expect(tester.widget<FilledButton>(confirm).onPressed, isNull);
    // Selecting the first item is an explicit action, not an automatic default.
    await tester.tap(find.byKey(const ValueKey('artifact-target-mac-1')));
    await tester.pumpAndSettle();
    expect(tester.widget<FilledButton>(confirm).onPressed, isNotNull);
    // Target goes offline before confirmation: block instead of choosing mac-2.
    fresh = [
      {'id': 'mac-1', 'label': 'Studio', 'online': false, 'paired': true, 'fileAllowed': true},
      {'id': 'mac-2', 'label': 'Travel', 'online': true, 'paired': true, 'fileAllowed': true},
    ];
    await tester.tap(confirm);
    await tester.pumpAndSettle();
    expect(requests, isEmpty);
    expect(find.byKey(const ValueKey('artifact-handoff-block')), findsOneWidget);
    expect(find.textContaining('offline'), findsWidgets);
    // Once the same target is online again, submit passes the exact request.
    fresh = [
      {'id': 'mac-1', 'label': 'Studio', 'online': true, 'paired': true, 'fileAllowed': true},
    ];
    await tester.tap(find.byKey(const ValueKey('artifact-target-mac-1')));
    await tester.pumpAndSettle();
    await tester.tap(confirm);
    await tester.pumpAndSettle();
    expect(requests, hasLength(1));
    expect(requests.single.sourceName, 'report.pdf');
    expect(requests.single.artifactRef, 'artifact:task-1');
    expect(requests.single.targetId, 'mac-1');
    expect(requests.single.direction, 'phoneToMac');
    expect(find.byKey(const ValueKey('artifact-handoff-dialog')),
        findsNothing);
  });

  testWidgets('task artifact without reliable identity offers no executable transfer',
      (tester) async {
    final detail = <String, Object?>{
      'threadId': 'thread-1',
      'botId': 'bot-1',
      'handoffSource': {
        'origin': 'local',
        'workspaceId': 'w1',
        'targetId': 't1'
      },
      'events': [
        {
          'id': 'msg1',
          'role': 'bot',
          'at': 100,
          'files': [
            {'kind': 'file', 'name': 'name-only.pdf'}
          ],
        }
      ],
    };
    await tester.pumpWidget(MaterialApp(
      home: Scaffold(
        body: ListView(children: [
          TaskOutputs(
            detail: detail,
            assistant: 'Fixture',
            time: (ms) => '$ms',
            reload: () async => detail,
            loadHandoffTargets: () async => const [],
            onTransferArtifact: (_) async {},
          ),
        ]),
      ),
    ));
    await tester.pumpAndSettle();
    await tester.tap(find.text('name-only.pdf'));
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('task-artifact-transfer-msg1-0')),
        findsNothing);
    expect(find.textContaining('task-artifact-transfer'), findsNothing);
  });

  testWidgets('history panel shows Check connection for offline pending phoneToMac upload',
      (tester) async {
    var verifyCalls = 0;
    var online = false;
    var connectedChecks = 0;
    messenger.setMockMethodCallHandler(frontend, (call) async {
      if (call.method == 'getWidgetState' || call.method == 'saveWidgetState') {
        return null;
      }
      if (call.method == 'verifyHandoffTransfer') {
        verifyCalls++;
        if (!online) return {'status': 'offline'};
        return {
          'status': 'found',
          'name': 'report.pdf',
          'size': 20,
          'sha256': _digest,
        };
      }
      if (call.method == 'checkComputerConnection') {
        connectedChecks++;
        return {
          'checkedAt': now.millisecondsSinceEpoch,
          'durationMs': 42,
          'steps': [
            {
              'phase': 'host',
              'state': online ? 'confirmed' : 'unavailable',
              'code': online ? 'reachable' : 'offline',
            },
            {
              'phase': 'identity',
              'state': online ? 'confirmed' : 'unverified',
              'code': online ? 'certificate_pinned' : 'not_checked',
            },
            {
              'phase': 'pairing',
              'state': online ? 'confirmed' : 'unverified',
              'code': online ? 'pairing_valid' : 'not_checked',
            },
            {
              'phase': 'capabilities',
              'state': online ? 'confirmed' : 'unverified',
              'code': online ? 'capabilities_checked' : 'not_checked',
            },
          ],
          'capabilities': {
            'workspace': {'state': online ? 'confirmed' : 'unverified', 'reason': online ? 'none' : 'not_checked'},
            'files': {'state': online ? 'confirmed' : 'unverified', 'reason': online ? 'none' : 'not_checked'},
            'desktop': {'state': online ? 'confirmed' : 'unverified', 'reason': online ? 'none' : 'not_checked'},
          },
        };
      }
      return null;
    });
    final ledger = MozeHandoffLedger.instance;
    final pending = await ledger.trackPending(
      id: tx,
      direction: MozeHandoffDirection.phoneToMac,
      deviceId: 'mac-1',
      deviceLabel: 'Studio',
      workspace: 'local',
      requestedName: 'report.pdf',
      size: 20,
    );
    expect(pending, isNotNull);

    await tester.pumpWidget(MaterialApp(
      locale: const Locale('en'),
      home: Scaffold(
        body: MozeHandoffHistoryPanel(
          initialDeviceId: 'mac-1',
          initialDeviceLabel: 'Studio',
          ledger: ledger,
        ),
      ),
    ));
    await tester.pumpAndSettle();

    await tester.tap(find.byKey(ValueKey('handoff-check-$tx')));
    await tester.pumpAndSettle();
    expect(verifyCalls, 3);

    final checkConn = find.byKey(ValueKey('handoff-check-connection-$tx'));
    expect(checkConn, findsOneWidget);
    await tester.tap(checkConn);
    await tester.pumpAndSettle();
    // Sheet opens while offline -> tap refresh to re-probe, then Close to run read-only verify.
    expect(connectedChecks, 1);
    expect(find.byKey(const ValueKey('connection-preflight-sheet')), findsOneWidget);
    online = true;
    await tester.tap(find.byKey(const ValueKey('connection-preflight-refresh')));
    await tester.pumpAndSettle();
    expect(connectedChecks, 2);
    await tester.tap(find.text('Close'));
    await tester.pumpAndSettle();

    expect(verifyCalls, 4);
    expect(ledger.pending, isEmpty);
    expect(ledger.records, hasLength(1));
  });

  testWidgets('WorkbenchPage wires recent shortcut onOpenTask and Android TaskOutputs target loader',
      (tester) async {
    debugDefaultTargetPlatformOverride = TargetPlatform.android;
    addTearDown(() => debugDefaultTargetPlatformOverride = null);
    var getComputerCalls = 0;
    messenger.setMockMethodCallHandler(frontend, (call) async {
      if (call.method == 'getWidgetState' || call.method == 'saveWidgetState') {
        return null;
      }
      if (call.method == 'getComputerConnections') {
        getComputerCalls++;
        return [
          {
            'id': 'mac-1',
            'label': 'Studio Mac',
            'online': true,
            'paired': true,
            'fileAllowed': true,
          },
        ];
      }
      if (call.method == 'mozeWorkbench') {
        final args = call.arguments as Map;
        final action = args['action'];
        if (action == 'list') {
          return {
            'bots': [
              {'id': 'b1', 'name': 'Fixture', 'projects': []},
            ],
            'tasks': [
              {
                'threadId': 'thread-a',
                'botId': 'b1',
                'botName': 'Fixture',
                'title': 'Failed Task A',
                'status': 'failed',
                'model': 'local',
              },
            ],
            'revision': 1,
          };
        }
        if (action == 'detail') {
          return {
            'threadId': 'thread-a',
            'botId': 'b1',
            'botName': 'Fixture',
            'title': 'Failed Task A',
            'status': 'failed',
            'revision': 1,
            'handoffSource': {
              'origin': 'local',
              'targetId': 'local',
              'workspaceId': 'w1',
            },
            'events': [
              {
                'id': 'msg-out',
                'role': 'bot',
                'at': now.millisecondsSinceEpoch,
                'files': [
                  {
                    'kind': 'file',
                    'name': 'artifact.pdf',
                    'ref': 'artifact:thread-a:msg-out:0',
                    'size': 256,
                    'verified': true,
                  },
                ],
              },
            ],
          };
        }
        return {'ok': true};
      }
      return null;
    });

    final ledger = MozeHandoffLedger.instance;
    await ledger.recordPhoneToMacReceipt(
      macId: 'mac-1',
      macLabel: 'Studio Mac',
      workspace: 'local',
      requestedName: 'artifact.pdf',
      savedName: 'artifact.pdf',
      size: 256,
      sha256: _digest,
      transferId: tx,
      artifactRef: 'artifact:thread-a:msg-out:0',
      sourceTask: 'Failed Task A',
      sourceDevice: 'This device',
      atMs: now.millisecondsSinceEpoch,
    );

    tester.view.physicalSize = const Size(390, 900);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    await tester.pumpWidget(MaterialApp(
      locale: const Locale('en'),
      home: Scaffold(
        body: WorkbenchPage(
          active: true,
          onChat: (_, __) async {},
          onRoute: (_) async {},
          onTemplate: (_) async {},
        ),
      ),
    ));
    await tester.pumpAndSettle();

    final openTask = find.byKey(const ValueKey('recent-handoff-task'));
    expect(openTask, findsOneWidget);
    await tester.ensureVisible(openTask);
    await tester.pumpAndSettle();
    await tester.tap(openTask);
    await tester.pumpAndSettle();

    // Detail view opened for Failed Task A and Android TaskOutputs shows transfer button when expanded.
    expect(find.text('Failed Task A'), findsWidgets);
    await tester.ensureVisible(find.text('artifact.pdf').first);
    await tester.tap(find.text('artifact.pdf').first);
    await tester.pumpAndSettle();
    final transferBtn = find.byKey(const ValueKey('task-artifact-transfer-msg-out-0'));
    await tester.ensureVisible(transferBtn);
    await tester.pumpAndSettle();
    await tester.tap(transferBtn);
    await tester.pumpAndSettle();

    expect(getComputerCalls, 1);
    expect(find.byKey(const ValueKey('artifact-handoff-dialog')), findsOneWidget);
    expect(find.text('Studio Mac'), findsWidgets);
    await tester.pumpWidget(const SizedBox());
  });
}
