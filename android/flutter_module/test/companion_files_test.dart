import 'dart:async';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:openmausbot_flutter/computer_workspace_page.dart';

void main() {
  const bridge = MethodChannel('com.openmausbot.android/frontend');
  late List<MethodCall> calls;
  late Future<Object?> Function(MethodCall) transfer;
  const selected = {
    'id': 'mac-1',
    'threadId': 'thread-A',
    'messageId': 'msg',
    'ordinal': 1,
    'name': '报告.pdf',
    'path': '/synthetic/attachment-1.pdf',
  };
  const ticket = {
    'handle': 'ticket',
    'id': 'mac-1',
    'workspace': 'Phone workspace',
    'folder': 'imports',
    'name': '报告.pdf',
  };
  final receipt = {
    ...ticket,
    'name': '报告 (1).pdf',
    'size': 8192,
    'sha256': 'a' * 64,
    'duplicate': false,
  };
  const source = {
    'role': 'bot',
    'id': 'msg',
    'kind': 'text',
    'text': 'Report',
    'attachments': [
      {'kind': 'image', 'path': '/synthetic/x.png'},
      {'kind': 'file', 'path': '/synthetic/attachment-1.pdf', 'name': '报告.pdf'},
      {'kind': 'file', 'path': '/synthetic/other', 'name': '../invalid'},
    ],
  };
  Map<String, Object> page(String id) => {
        'threadId': id,
        'messages': [
          source,
          {'role': 'user', 'id': 'u', 'kind': 'text', 'text': '/bogus.txt'}
        ],
      };
  Future<Object?> channel(MethodCall call) async {
    calls.add(call);
    switch (call.method) {
      case 'getComputerThreadMessages':
        return page(call.arguments['threadId']);
      case 'prepareCompanionFile':
        return ticket;
      case 'companionFileProgress':
        return {'bytes': 4096, 'total': 8192};
      case 'cancelCompanionFile':
        return null;
      case 'getWidgetState':
      case 'saveWidgetState':
        return null;
      default:
        return transfer(call);
    }
  }

  Widget thread([String letter = 'A']) => MaterialApp(
        home: RemoteMacThreadPage(
          computer: {
            'id': letter == 'A' ? 'mac-1' : 'mac-2',
            'label': 'Studio $letter'
          },
          botId: 'assistant',
          botName: 'Notes',
          threadId: 'thread-$letter',
          title: 'Draft',
        ),
      );
  setUp(() {
    calls = [];
    transfer = (call) async => receipt;
    TestWidgetsFlutterBinding.ensureInitialized()
        .defaultBinaryMessenger
        .setMockMethodCallHandler(bridge, channel);
  });
  tearDown(() => TestWidgetsFlutterBinding.ensureInitialized()
      .defaultBinaryMessenger
      .setMockMethodCallHandler(bridge, null));
  Future<void> prepare(WidgetTester t) async {
    await t.pumpWidget(thread());
    await t.pumpAndSettle();
    expect(find.text('报告.pdf'), findsOneWidget);
    expect(find.text('../invalid'), findsNothing);
    expect(calls.where((c) => c.method == 'prepareCompanionFile'), isEmpty);
    await t.tap(find.text('报告.pdf'));
    await t.pumpAndSettle();
    expect(
        calls.singleWhere((c) => c.method == 'prepareCompanionFile').arguments,
        selected);
    expect(calls.where((c) => c.method == 'receiveCompanionFile'), isEmpty);
    expect(find.textContaining('Studio A'), findsWidgets);
    expect(find.textContaining('Phone workspace'), findsWidgets);
  }

  final confirm = find.byKey(const ValueKey('receive-mac-file'));
  testWidgets('explicit scoped receipt, verifies locate and discards ticket',
      (t) async {
    await prepare(t);
    await t.tap(confirm);
    await t.pumpAndSettle();
    expect(find.textContaining('报告 (1).pdf'), findsWidgets);
    await t.tap(find.text('Locate'));
    await t.pumpAndSettle();
    expect(find.textContaining('SHA-256'), findsWidgets);
    await t.tap(find.text('Done'));
    await t.pumpAndSettle();
    for (final method in [
      'receiveCompanionFile',
      'locateCompanionFile',
      'cancelCompanionFile'
    ]) {
      expect(calls.singleWhere((c) => c.method == method).arguments,
          {'handle': 'ticket'});
    }
  });
  testWidgets('stops before publish, prevents double submit and shows progress',
      (t) async {
    final pending = Completer<Object?>();
    transfer = (call) => pending.future;
    await prepare(t);
    await t.tap(confirm);
    await t.tap(confirm);
    await t.pump(const Duration(milliseconds: 450));
    await t.pump();
    expect(find.textContaining('4.0 KiB'), findsWidgets);
    expect(
        calls.where((c) => c.method == 'receiveCompanionFile'), hasLength(1));
    await t.tap(find.text('Stop'));
    await t.pump();
    expect(calls.where((c) => c.method == 'cancelCompanionFile'), hasLength(1));
    pending.completeError(PlatformException(code: 'file_cancelled'));
    await t.pumpAndSettle();
    expect(find.text('Stopped'), findsOneWidget);
    expect(find.text('Locate'), findsNothing);
  });
  testWidgets(
      'interruption requires explicit retry; changed receipt never counts',
      (t) async {
    var attempts = 0;
    transfer = (call) async {
      if (++attempts == 1) {
        throw PlatformException(code: 'computer_offline', message: 'private');
      }
      return {...receipt, 'id': 'mac-2'};
    };
    await prepare(t);
    await t.tap(confirm);
    await t.pumpAndSettle();
    expect(attempts, 1);
    expect(find.textContaining('private'), findsNothing);
    await t.tap(find.text('Retry'));
    await t.pumpAndSettle();
    expect(attempts, 2);
    expect(find.text('Locate'), findsNothing);
    expect(find.textContaining('报告 (1).pdf'), findsNothing);
  });
  testWidgets('late thread response cannot transfer against another Mac',
      (t) async {
    final first = Completer<Object?>();
    t.binding.defaultBinaryMessenger.setMockMethodCallHandler(bridge,
        (c) async {
      if (c.method != 'getComputerThreadMessages') return null;
      return c.arguments['id'] == 'mac-1'
          ? first.future
          : {'threadId': 'thread-B', 'messages': []};
    });
    await t.pumpWidget(thread());
    await t.pumpWidget(thread('B'));
    first.complete(page('thread-A'));
    await t.pumpAndSettle();
    expect(find.text('Report'), findsNothing);
    expect(find.text('报告.pdf'), findsNothing);
  });

  testWidgets('unrelated receipt name is rejected even on an intact ticket',
      (t) async {
    transfer = (call) async => {...receipt, 'name': 'unrelated.exe'};
    await prepare(t);
    await t.tap(confirm);
    await t.pumpAndSettle();
    expect(find.text('Locate'), findsNothing);
    expect(find.textContaining('unrelated.exe'), findsNothing);
  });
  testWidgets('compact phone with 200% text shows scoped duplicate receipt',
      (t) async {
    t.view.physicalSize = const Size(360, 740);
    t.view.devicePixelRatio = 1;
    t.platformDispatcher.textScaleFactorTestValue = 2.0;
    addTearDown(t.view.resetPhysicalSize);
    addTearDown(t.view.resetDevicePixelRatio);
    addTearDown(t.platformDispatcher.clearTextScaleFactorTestValue);
    transfer = (call) async => {...receipt, 'duplicate': true};
    await prepare(t);
    await t.tap(confirm);
    await t.pumpAndSettle();
    expect(find.text('Already saved'), findsOneWidget);
    expect(t.takeException(), isNull);
  });
  testWidgets(
      'paired transfer entry sends only to the displayed Mac on confirmation',
      (t) async {
    transfer = (call) async => switch (call.method) {
          'getComputerWorkspace' => {
              'state': 'connected',
              'id': 'mac-1',
              'label': 'Studio A'
            },
          'pickDesktopFiles' => [
              {'handle': 'selected-file', 'name': 'copy.pdf', 'size': 1024}
            ],
          'uploadDesktopFile' => {'name': 'copy (1).pdf', 'size': 1024},
          _ => null,
        };
    await t.pumpWidget(const MaterialApp(
        home: ComputerWorkspacePage(
            computer: {'id': 'mac-1', 'label': 'Studio A'})));
    await t.pumpAndSettle();
    await t.ensureVisible(find.text('Send files to Mac'));
    await t.tap(find.text('Send files to Mac'));
    await t.pumpAndSettle();
    expect(calls.where((c) => c.method == 'uploadDesktopFile'), isEmpty);
    expect(find.textContaining('Downloads/Moze'), findsWidgets);
    await t.tap(find.byKey(const ValueKey('confirm-mac-upload')));
    await t.pumpAndSettle();
    final uploadArgs =
        calls.singleWhere((c) => c.method == 'uploadDesktopFile').arguments as Map;
    expect(uploadArgs['id'], 'mac-1');
    expect(uploadArgs['handle'], 'selected-file');
    expect(uploadArgs['workspace'], 'local');
    expect(uploadArgs['transferId'],
        matches(RegExp(r'^tx_[0-9a-f]{24}$')));
    expect(find.textContaining('copy (1).pdf'), findsOneWidget);
  });
}
