import 'dart:async';
import 'dart:convert';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:openmausbot_flutter/interactive_terminal.dart';
import 'package:openmausbot_flutter/main.dart' show SearchPage;
import 'package:openmausbot_flutter/productivity_501.dart';
import 'package:openmausbot_flutter/workspace_scope.dart';
import 'package:openmausbot_flutter/workspace_settings.dart';
import 'package:xterm/xterm.dart';

const _front = MethodChannel('com.openmausbot.android/frontend');
const _cli = MethodChannel('com.openmausbot.android/cli-tools');
const _doc = MethodChannel('com.openmausbot.android/workspace-settings');
const _uuid = '47c7a51c-0910-4f8a-a228-1e184cc91f14';
const _grant = '80f4be10-d547-4659-aaaa-fb34f4f87042';
const _local = {'mode': 'local', 'workspaceEpoch': 17, 'label': 'Test Mac'};
const _inventory = <String, Object?>{
  'bots': 1,
  'groups': 0,
  'threads': 3,
  'messages': 45,
  'files': 20,
  'directories': 4,
  'bytes': 1800,
  'previewNonce': _uuid,
};
const _turn = <String, Object?>{
  'id': 'thread~turn',
  'source': 'routine',
  'usageStatus': 'complete',
  'input': 23,
  'output': 9,
  'tokens': 32,
};
const _run = <String, Object?>{
  'id': 'r1',
  'threadId': 'thread',
  'routineId': 'a1',
  'status': 'done',
  'startedAt': 1704000000000,
  'finishedAt': 1704000003500,
};
const _snapshot = <String, Object?>{
  'runs': [_run],
  'routines': [
    {
      'id': 'a1',
      'name': 'Physics review',
      'botId': 'b',
      'enabled': true,
      'nextAt': 1704100000000
    }
  ],
};
const _tasks = <MozeDataRow>[
  {
    'botId': 'b',
    'ownerKind': 'bot',
    'threadId': 'thread',
    'routineRunId': 'r1',
  }
];

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  final messenger =
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
  late Object owner;
  setUp(() {
    owner = WorkspaceScope.acquire();
    messenger.setMockMethodCallHandler(_front, (call) async {
      if (call.method == 'getActiveWorkspace') return _local;
      throw MissingPluginException();
    });
  });
  tearDown(() {
    WorkspaceScope.release(owner);
    for (final channel in [_front, _cli, _doc]) {
      messenger.setMockMethodCallHandler(channel, null);
    }
  });
  test(
      'D16 workspace binding, scoped filename, task and model body, stale result discarded',
      () async {
    var revision = 17;
    final load = Completer<Object?>();
    messenger.setMockMethodCallHandler(_front, (call) async {
      switch (call.method) {
        case 'getActiveWorkspace':
          return {..._local, 'workspaceEpoch': revision};
        case 'getSurfaceSnapshot':
          return {
            'workspaceRoot': '/test',
            'files': [
              {
                'name': 'June.md',
                'originKind': 'workspace',
                'path': '/test/June.md',
                'size': 4,
                'modified': 1
              },
              {'name': 'June-private.txt', 'originKind': 'system'},
              {'name': '.June-hidden', 'originKind': 'workspace'},
            ]
          };
        case 'mozeWorkbench':
          return {
            'tasks': [
              {'title': 'June exam', 'botId': 'b', 'threadId': 't'},
              {'title': 'Other exam', 'botId': 'b', 'threadId': 't2'},
            ]
          };
        case 'searchMessages':
          if (call.arguments['query'] == 'stale') return load.future;
          return [
            {
              'botId': 'b',
              'threadId': 't',
              'messageId': 'm',
              'title': 'Physics',
              'snippet': 'June answer'
            }
          ];
        default:
          throw MissingPluginException();
      }
    });
    final ticket = (await WorkspaceScope.capture())!;
    final page = await mozeSearchWorkspace('June', ticket, () => true);
    expect(page.hits.map((e) => e['kind']), ['message', 'file', 'task']);
    expect(page.hits.every((e) => e['source'] == 'local'), isTrue);
    expect(page.unavailable, isEmpty);
    final stale = mozeSearchWorkspace('stale', ticket, () => true);
    revision = 18;
    load.complete([]);
    await expectLater(stale, throwsFormatException);
  });

  testWidgets(
      'D16 search page only sends an explicit search.read; stale grant, malformed rows and revocation fail closed',
      (tester) async {
    var requests = 0;
    var allowed = true;
    var hiddenPath = false;
    var current = true;
    messenger.setMockMethodCallHandler(_front, (call) async {
      switch (call.method) {
        case 'getActiveWorkspace':
          return _local;
        case 'searchMessages':
          return [];
        case 'mozeWorkbench':
          return {'tasks': []};
        case 'getSurfaceSnapshot':
          return {'files': []};
        case 'getPhoneRelayState':
          return {
            'v': 1,
            'deviceId': 'phone',
            'grantId': _grant,
            'connected': true,
            'delegated': true,
            'scopes': allowed ? ['chat', 'files', 'tasks'] : ['chat'],
            'expiresAt': DateTime.now().millisecondsSinceEpoch + 60000
          };
        case 'requestPhoneRelay':
          requests++;
          expect(call.arguments, {
            'id': 'phone',
            'grantId': _grant,
            'kind': 'search.read',
            'body': {'query': 'June'}
          });
          return {'v': 1, 'id': _uuid};
        case 'readPhoneRelay':
          return {
            'v': 1,
            'status': 'ok',
            'body': {
              'items': [
                {
                  'kind': hiddenPath ? 'file' : 'message',
                  'title': hiddenPath ? '../file' : 'Exam',
                  'snippet': 'June feedback',
                  'botId': hiddenPath ? '' : 'a',
                  'threadId': hiddenPath ? '' : 't',
                  'messageId': hiddenPath ? '' : 'm'
                },
              ]
            }
          };
        default:
          throw MissingPluginException();
      }
    });
    await tester.pumpWidget(MaterialApp(
        home: SearchPage(
            bots: const [],
            threads: const [],
            onOpenChat: (_, __, {messageId, query}) async {
              fail('phone hit routed locally');
            },
            phoneId: 'phone',
            phoneGrant: () => current ? _grant : null,
            openPhoneResult: (_) => false)));
    await tester.pumpAndSettle();
    await tester.enterText(find.byType(EditableText), 'June');
    await tester.pump(const Duration(milliseconds: 350));
    await tester.pumpAndSettle();
    expect(requests, 0);
    await tester.tap(find.text('Also search paired phone'));
    await tester.pumpAndSettle();
    expect(requests, 1);
    expect(find.textContaining('June feedback'), findsOneWidget);
    current = false;
    await tester.pump(const Duration(seconds: 6));
    await tester.pumpAndSettle();
    expect(find.textContaining('June feedback'), findsNothing);
    final peer =
        MozePhoneQuery(id: 'phone', grant: _grant, current: () => true);
    hiddenPath = true;
    await expectLater(peer.find('June'), throwsFormatException);
    allowed = false;
    await expectLater(peer.find('June'), throwsFormatException);
    expect(requests, 2);
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets(
      'D17 two PTYs: loss mid-UTF8 preserves decoder, scrollback and tab; no command replay',
      (tester) async {
    var starts = 0;
    final inputs = <List<int>>[];
    final sequence = <int>[];
    final read = Completer<Uint8List>();
    final second = Completer<Uint8List>();
    final bytes = utf8.encode('abc你好end');
    var attempts = 0;
    messenger.setMockMethodCallHandler(_cli, (call) async {
      final arg = call.arguments as Map;
      switch (call.method) {
        case 'ptyStart':
          return 's${++starts}';
        case 'ptyInput':
          if (arg['data'] != null) inputs.add(arg['data'] as Uint8List);
          return null;
        case 'ptyRead':
          if (arg['id'] == 's2') return second.future;
          sequence.add(arg['sequence'] as int);
          if (arg['sequence'] == 0) {
            return Uint8List.fromList(bytes.take(4).toList());
          }
          if (arg['sequence'] == 1) {
            if (++attempts <= 4) {
              throw PlatformException(code: 'pty_interrupted');
            }
            return Uint8List.fromList(bytes.skip(4).toList());
          }
          return read.future;
        case 'ptyResume':
          return arg['id'] == 's1';
        case 'ptyStop':
          return null;
        default:
          throw MissingPluginException();
      }
    });
    await tester.pumpWidget(const MaterialApp(home: InteractiveTerminal()));
    await tester.pump();
    for (var i = 0; i < 6; i++) {
      await tester.pump(const Duration(seconds: 1));
    }
    expect(find.byKey(const ValueKey('pty-resume')), findsOneWidget);
    await tester.tap(find.byKey(const ValueKey('pty-add')));
    await tester.pump();
    await tester.tap(find.byKey(const ValueKey('pty-tab-1')));
    await tester.pump();
    await tester.tap(find.byKey(const ValueKey('pty-resume')));
    await tester.pump();
    await tester.pump();
    expect(starts, 2);
    expect(inputs, isEmpty);
    expect(sequence, [0, 1, 1, 1, 1, 1, 2]);
    expect(
        tester
            .widget<TerminalView>(find.byType(TerminalView))
            .terminal
            .buffer
            .getText(),
        contains('abc你好end'));
    read.complete(Uint8List(0));
    second.complete(Uint8List(0));
    await tester.pump();
    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pump();
  });

  test(
      'D18 task result de-clips only with an exact bound note; tool and private fields excluded',
      () async {
    const detail = <String, Object?>{
      'title': 'Demo\nInjected',
      'threadId': 't',
      'botId': 'b',
      'private': 'SENSITIVE',
      'events': [
        {
          'id': 'm',
          'kind': 'text',
          'role': 'bot',
          'noteRef': 'ref',
          'text': 'first',
          'clipped': true
        },
        {
          'role': 'bot',
          'kind': 'activity',
          'text': 'SENSITIVE',
          'tool': 'exec'
        },
      ]
    };
    final result =
        await mozeTaskResult(detail, chinese: true, fetchFull: (request) async {
      expect(request,
          {'botId': 'b', 'threadId': 't', 'message': 'm', 'ref': 'ref'});
      return {...request, 'text': r'first $F=ma$' '\n```dart\n  demo();\n```'};
    });
    expect(result, contains('Demo Injected'));
    expect(result, contains('  demo();'));
    expect(result, contains(r'$F=ma$'));
    expect(result, isNot(contains('SENSITIVE')));
    await expectLater(
        mozeTaskResult(detail,
            chinese: false,
            fetchFull: (r) async => {...r, 'botId': 'other', 'text': 'first'}),
        throwsFormatException);
    await expectLater(
        mozeTaskResult({...detail, 'events': []},
            chinese: false, fetchFull: (r) async => r),
        throwsFormatException);
  });

  testWidgets(
      'D18 export action binds visible workspace, sends distinct format and exact thread, no path',
      (tester) async {
    final formats = <String>[];
    messenger.setMockMethodCallHandler(_doc, (call) async {
      expect(call.method, 'exportDocument501');
      final args = call.arguments as Map;
      expect(args.keys.toSet(),
          {'workspace', 'workspaceEpoch', 'threadId', 'format'});
      expect(args['threadId'], 't');
      expect(args['workspaceEpoch'], 17);
      formats.add(args['format'] as String);
      return {
        'name': 'file.${args['format']}',
        'ok': true,
        'shared': true,
        'bytes': 16
      };
    });
    await tester.pumpWidget(MaterialApp(
        home: Scaffold(
            body: Builder(
                builder: (context) => TextButton(
                    onPressed: () => showMozeDocumentExport(context,
                        title: 'Physics', threadId: 't', current: () => true),
                    child: const Text('Export'))))));
    for (final choice in ['Markdown', 'PDF · A4', 'Plain text']) {
      await tester.tap(find.text('Export'));
      await tester.pumpAndSettle();
      await tester.tap(find.text(choice));
      await tester.pumpAndSettle();
    }
    expect(formats, ['md', 'pdf', 'txt']);
  });

  test(
      'D19 only distinct exact dedicated run roots count. Unavailable, partial and zero are distinct',
      () {
    expect(mozeRunEntries(_snapshot).length, 2);
    final linked = mozeLinkedUsage(_snapshot, _tasks, [
      _turn,
      _turn,
      {..._turn, 'id': 'other~turn'}
    ]);
    final verified = mozeMeasureRun(_run, linked);
    expect(verified.tokens, 32);
    expect(verified.durationMs, 3500);
    expect(verified.roots, 1);
    expect(
        mozeLinkedUsage(
            {
              ..._snapshot,
              'runs': [
                _run,
                {..._run, 'id': 'other'}
              ]
            },
            _tasks,
            [_turn]),
        isEmpty);
    expect(
        mozeLinkedUsage(_snapshot, _tasks, [
          {..._turn, 'source': 'person'}
        ]),
        isEmpty);
    expect(
        mozeLinkedUsage(_snapshot, [
          {..._tasks.single, 'routineRunId': 'other'}
        ], [
          _turn
        ]),
        isEmpty);
    expect(
        mozeMeasureRun(_run, [
          {...linked.first, 'usageStatus': 'unavailable'}
        ]).tokens,
        isNull);
    expect(
        mozeMeasureRun(_run, [
          {...linked.first, 'usageStatus': 'partial'}
        ]).partial,
        isTrue);
    expect(
        mozeMeasureRun(_run, [
          {...linked.first, 'input': 0, 'output': 0, 'tokens': 0}
        ]).tokens,
        0);
    expect(
        mozeMeasureRun({..._run, 'finishedAt': 0}, linked).durationMs, isNull);
    expect(mozeMeasureRun(_run, linked, exhausted: false).partial, isTrue);
  });

  testWidgets(
      'D19 open real calendar page and inspect captured run usage at narrow 200% scale',
      (tester) async {
    tester.view.physicalSize = const Size(320, 760);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    messenger.setMockMethodCallHandler(_front, (call) async {
      if (call.method == 'getActiveWorkspace') return _local;
      if (call.method == 'getSurfaceSnapshot') return {'conversations': _tasks};
      if (call.method == 'getUsageTraces') {
        return {
          'roots': [_turn]
        };
      }
      throw MissingPluginException();
    });
    const data = <String, Object?>{
      'runs': [_run],
      'routines': [
        {'name': 'Physics review', 'botId': 'b', 'id': 'a1'}
      ],
    };
    await tester.pumpWidget(MaterialApp(
        builder: (context, child) => MediaQuery(
            data: MediaQuery.of(context)
                .copyWith(textScaler: TextScaler.linear(2.0)),
            child: child!),
        home: MozeRunCalendar(
            snapshot: data, workspace: (await WorkspaceScope.capture())!)));
    await tester.pumpAndSettle();
    await tester.ensureVisible(find.text('Physics review'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Physics review'));
    await tester.pumpAndSettle();
    expect(find.text('32'), findsOneWidget);
    expect(find.text('3.5 s'), findsOneWidget);
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pumpAndSettle();
  });

  test(
      'D20 typed backup manifest rejects unknown/invalid counters and missing lease',
      () {
    expect(mozeVerifiedInventory(_inventory), isTrue);
    for (final value in [-1, 1.5, true, '100', null]) {
      expect(
          mozeVerifiedInventory({..._inventory, 'messages': value}), isFalse);
    }
    expect(
        mozeVerifiedInventory({..._inventory, 'previewNonce': null}), isFalse);
    expect(mozeVerifiedInventory(null), isFalse);
  });

  testWidgets(
      'D20 real transfer route, preview redaction, explicit confirmation and one-use nonce',
      (tester) async {
    var restores = 0;
    messenger.setMockMethodCallHandler(_doc, (call) async {
      switch (call.method) {
        case 'backup':
          return {'busy': false, 'pending': false};
        case 'progress':
          return null;
        case 'pickBackup':
          return true;
        case 'previewBackup':
          return {..._inventory, 'warnings': 'SECRET-HOST-PATH'};
        case 'restoreBackup':
          expect(call.arguments,
              {'confirmed': true, 'previewNonce': _uuid, 'workspaceEpoch': 17});
          restores++;
          return {'verified': true, 'restarting': false};
        default:
          throw MissingPluginException();
      }
    });
    await tester.pumpWidget(const MaterialApp(home: WorkspaceTransferPage()));
    await tester.pumpAndSettle();
    Future<void> hit(String label) async {
      await tester.ensureVisible(find.text(label));
      // Preview opens a modal password dialog while the underlying operation
      // intentionally owns an indeterminate progress animation.
      await tester.pump(const Duration(milliseconds: 400));
      await tester.tap(find.text(label));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 400));
      await tester.pump();
    }

    await hit('Restore backup');
    await tester.enterText(find.byType(EditableText), 'synthetic-key-123');
    await tester.pump();
    await hit('Preview');
    expect(find.textContaining(_uuid), findsNothing);
    expect(find.textContaining('SECRET-HOST-PATH'), findsNothing);
    expect(restores, 0);
    await hit('Restore this backup');
    await hit('Cancel');
    expect(restores, 0);
    await hit('Restore this backup');
    await hit('Confirm');
    expect(restores, 1);
    expect(find.text('Restore this backup'), findsNothing);
    await tester.pumpWidget(const SizedBox.shrink());
  });
}
