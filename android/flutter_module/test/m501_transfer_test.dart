import 'dart:async';
import 'dart:convert';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:openmausbot_flutter/core/moze_bridge.dart';
import 'package:openmausbot_flutter/remote_file_transfer.dart';
import 'package:openmausbot_flutter/widgets/phone_delivery_queue.dart';
import 'package:openmausbot_flutter/widgets/phone_share_photos.dart';
import 'package:openmausbot_flutter/widgets/phone_transfer_tools.dart';

const _grant = 'f183f6f4-b985-4386-827d-e3e579c32f88';
const _other = 'f183f6f4-b985-4386-827d-e3e579c32f89';
const _accepted = {'accepted': true};
const _saved = {'saved': true};
const _delivered = PhoneDeliveryState.delivered;
const _refused = PhoneDeliveryState.refused;
const _pending = PhoneDeliveryState.pending;
const _offline = PhoneDeliveryException(retryable: true);
const _denied = PhoneDeliveryException(retryable: false);

PhoneDeliveryQueue _queue(
        {String device = 'phone',
        String grant = _grant,
        String thread = 'phoneThread'}) =>
    PhoneDeliveryQueue.forThread(
        deviceId: device, grantId: grant, botId: 'phoneBot', threadId: thread);

class _Native {
  int _rev = 1;
  String storage = 'a' * 64;
  String rev = '';
  String? content;
  bool writeFailure = false;
  bool macReady = true;
  String thread = 'macThread';
  String workspace = 'local';
  Map<String, Object?>? file = const {'name': 'notes.txt', 'data': 'YWJj'};
  Map<String, Object?>? clipboard;
  final sends = <Map>[];
  final calls = <String>[];
  bool badAck = false;

  Future<Object?> handle(MethodCall call) async {
    calls.add(call.method);
    final args = call.arguments is Map ? call.arguments as Map : const {};
    switch (call.method) {
      case 'readRelayOutbox':
        return {'value': content, 'storageId': storage, 'rev': rev};
      case 'writeRelayOutbox':
        if (args['storageId'] != storage ||
            args['expected'] != rev ||
            writeFailure) {
          throw PlatformException(code: 'write_failed');
        }
        content = args['value'] as String?;
        rev =
            content == null ? '' : (_rev++).toRadixString(16).padLeft(64, '0');
        return rev;
      case 'getActiveWorkspace':
        return {'mode': workspace, 'id': null};
      case 'getHomeSnapshot':
        return {
          'running': macReady,
          'threads': [
            {
              'botId': 'macBot',
              'threadId': thread,
              'title': 'Notes',
              'botName': 'Editor'
            }
          ]
        };
      case 'sendChatMessage':
        sends.add(args);
        return {
          'ok': true,
          'threadId': badAck ? 'wrong' : thread,
          'message': {'id': 'm', 'sendId': args['sendId']}
        };
      case 'getChatSnapshot':
        return {
          'botId': 'macBot',
          'threadId': thread,
          'threads': [
            {'threadId': thread}
          ],
          'messages': [
            {'role': 'user', 'text': 'question'},
            {'role': 'assistant', 'text': 'tool', 'tool': true},
            {'role': 'assistant', 'text': 'local result'},
          ]
        };
      case 'pickPhoneRelayFile':
        return file;
      case 'pastePhoneRelayClipboard':
        return clipboard;
      case 'chooseRelayPhotos':
        return 2;
      case 'clearRelayPhotos':
        return true;
      default:
        throw MissingPluginException(call.method);
    }
  }
}

Future<void> _pumpDesktopPicker(WidgetTester tester) async {
  await tester.pumpWidget(MaterialApp(
      home: Scaffold(
          body: Builder(
              builder: (ctx) => TextButton(
                  onPressed: () => pickDesktopFiles(ctx, 'mac-1', 'Mac'),
                  child: const Text('pick-mac-files'))))));
  await tester.tap(find.text('pick-mac-files'));
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late _Native native;
  final messenger =
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
  setUp(() {
    native = _Native();
    messenger.setMockMethodCallHandler(mozeFrontendChannel, native.handle);
  });
  tearDown(() => messenger.setMockMethodCallHandler(mozeFrontendChannel, null));

  test(
      'encrypted-store handoff precedes network; same sendId after lost receipt, dedup and restart',
      () async {
    final ids = <String>[];
    Future<Map<String, Object?>> offline(
        String kind, Map<String, Object?> body) async {
      expect(native.content, isNotNull);
      expect(kind, 'chat.send');
      ids.add(body['clientId'] as String);
      expect(body['botId'], 'phoneBot');
      expect(body['threadId'], 'phoneThread');
      throw _offline;
    }

    final q = _queue();
    expect(await q.send('你好', offline), _pending);
    expect(await q.send('你好', offline), _pending);
    expect(q.pendingCount, 1);
    final next = _queue();
    await next.restore();
    expect(next.pendingMessage, '你好');
    expect(
        await next.flush((kind, body) async {
          ids.add(body['clientId'] as String);
          return _accepted;
        }),
        _delivered);
    expect(ids, hasLength(3));
    expect(ids.toSet(), hasLength(1));
    expect(ids.first, matches(RegExp(r'^moze_[a-f0-9]{64}$')));
    expect(native.content, isNull);
    expect(next.pendingCount, 0);
  });

  test('offline draft CAS forms a chain even when three edits share a baseline',
      () async {
    final q = _queue();
    for (final text in ['one', 'two', 'three']) {
      expect(
          await q.draft(text, 'original', (kind, body) async => throw _offline),
          _pending);
    }
    final replay = <String>[];
    expect(
        await _queue().flush((kind, body) async {
          expect(kind, 'chat.draft');
          replay.add(body['expectedDraft'] as String);
          return _saved;
        }),
        _delivered);
    expect(replay, ['original', 'one', 'two']);
    expect(native.content, isNull);
  });

  test(
      'CAS conflict, scope change, overflow and malformed native records do not send',
      () async {
    expect(() => _queue(device: '../outside'), throwsFormatException);
    expect(() => _queue(grant: 'old'), throwsFormatException);
    final q = _queue();
    int sent = 0;
    Future<Map<String, Object?>> send(
        String kind, Map<String, Object?> body) async {
      sent++;
      return _accepted;
    }

    native.writeFailure = true;
    expect(await q.send('first', send), _refused);
    native.writeFailure = false;
    expect(await q.send('汉' * 3000, send), _refused);
    expect(await q.send('a\x00b', send), _refused);
    expect(await q.send('stable', (_, __) async => throw _offline), _pending);
    native.storage = 'b' * 64;
    expect(await q.flush(send), _refused);
    expect(await _queue().flush(send), _refused);
    native.storage = 'a' * 64;
    native.content = '{"v":1,"items":[]}';
    expect(await q.flush(send), _refused);
    expect(sent, 0);
  });

  test(
      'denials, malformed receipts and expired entries require explicit review',
      () async {
    final q = _queue();
    expect(await q.send('original', (_, __) async => throw _denied), _refused);
    expect(q.blocked, isTrue);
    expect(q.heldText, 'original');
    var calls = 0;
    expect(
        await q.flush((_, __) async {
          calls++;
          return _accepted;
        }),
        _refused);
    expect(calls, 0);
    await q.discardHeld();
    expect(
        await q.send(
            'wrong ack', (_, __) async => {'accepted': true, 'extra': 1}),
        _refused);
    await q.discardHeld();
    expect(await q.send('expired', (_, __) async => throw _offline), _pending);
    final saved = jsonDecode(native.content!) as Map;
    saved['items'][0]['created'] = 1;
    native.content = jsonEncode(saved);
    expect(
        await q.flush((_, __) async {
          calls++;
          return _accepted;
        }),
        _refused);
    expect(q.heldText, 'expired');
    expect(calls, 0);
  });

  test(
      'concurrent views preserve ordering; a revoked grant cannot drain or accept a late ack',
      () async {
    final q = _queue(grant: _other);
    final entered = Completer<void>();
    final finish = Completer<Map<String, Object?>>();
    final first = q.send('one', (kind, body) async {
      entered.complete();
      return finish.future;
    });
    await entered.future;
    final second =
        _queue(grant: _other).send('two', (_, __) async => fail('retired'));
    final clear = q.clear();
    finish.complete(_accepted);
    expect(await first, _refused);
    expect(await second, _refused);
    await clear;
    expect(native.content, isNull);
    expect(await _queue(grant: _other).flush((_, __) async => fail('retired')),
        _refused);
  });

  test(
      'cleanup failure after successful network receipt preserves original sendId',
      () async {
    final q = _queue();
    String? original;
    expect(
        await q.send('network ok', (_, body) async {
          original = body['clientId'] as String;
          native.writeFailure = true;
          return _accepted;
        }),
        _pending);
    native.writeFailure = false;
    expect(
        await _queue().flush((_, body) async {
          expect(body['clientId'], original);
          return _accepted;
        }),
        _delivered);
  });

  test(
      'Mac execution uses an explicit current local target; never falls back to another thread',
      () async {
    final controller = PhoneTransferController();
    addTearDown(controller.dispose);
    Future<PhoneDeliveryState> send(String text) =>
        controller.sendOnMac(text, active: () => true);
    expect(controller.isMac, isFalse);
    expect(await send('test'), _refused);
    final target = (await controller.targets()).single;
    controller.select(target);
    expect(controller.targetTitle, 'Editor · Notes');
    native.thread = 'someoneElse';
    expect(await send('test'), _refused);
    native.thread = 'macThread';
    native.workspace = 'mac';
    expect(await send('test'), _refused);
    native.workspace = 'local';
    expect(await send('<attached-file path="x" />'), _refused);
    expect(native.sends, isEmpty);
    native.badAck = true;
    expect(await send('hello'), _refused);
    native.badAck = false;
    expect(await send('hello'), _delivered);
    expect(native.sends.first['sendId'], native.sends.last['sendId']);
    expect(
        native.sends
            .singleWhere((e) => identical(e, native.sends.last))['botId'],
        'macBot');
    expect(native.sends.last['threadId'], 'macThread');
    expect(native.sends.last['sendWorkspace'], 'local');
    expect(await controller.readOnMac(active: () => true), ['local result']);
    controller.reset();
    expect(controller.isMac, isFalse);
  });

  test('safe URLs and thumbnail size, metadata and reference validation', () {
    expect(phoneShareLink('https://example.org/a?text=x'), isTrue);
    for (final link in [
      'file:///x',
      'https://user:pass@example.org',
      'javascript:alert(1)',
      'https://a.example/\n',
      'https://a.example/ x'
    ]) {
      expect(phoneShareLink(link), isFalse);
    }
    const jpeg = [
      255,
      216,
      255,
      192,
      0,
      8,
      8,
      0,
      16,
      0,
      12,
      1,
      255,
      218,
      0,
      2,
      9,
      255,
      217
    ];
    final row = {'id': _grant, 'data': base64Encode(jpeg)};
    expect(
        phoneTransferPhotos({
          'items': [row]
        }).single.bytes,
        jpeg);
    for (final invalid in [
      [row, row],
      [
        {...row, 'extra': 'provider'}
      ],
      [
        {...row, 'id': '../p'}
      ],
      [
        {
          ...row,
          'data': base64Encode([...jpeg]..[8] = 180)
        }
      ],
      [
        {
          ...row,
          'data': base64Encode([...jpeg]..[3] = 225)
        }
      ],
      [
        {...row, 'data': base64Encode(List.filled(20000, 0))}
      ],
    ]) {
      expect(
          () => phoneTransferPhotos({'items': invalid}), throwsFormatException);
    }
  });

  testWidgets('phone picker and explicit revoke are invoked by local taps only',
      (t) async {
    await t.pumpWidget(const MaterialApp(
        home: Scaffold(body: PhoneSharePhotoButton(macId: 'Mac1'))));
    expect(native.calls, isEmpty);
    await t.tap(find.text('Choose photos for Mac'));
    await t.pumpAndSettle();
    expect(find.text('2 selected · 5 min'), findsOneWidget);
    await t.tap(find.byTooltip('Withdraw photo selection'));
    await t.pumpAndSettle();
    expect(native.calls, ['chooseRelayPhotos', 'clearRelayPhotos']);
    expect(find.text('Choose photos for Mac'), findsOneWidget);
  });

  testWidgets('Mac switch and results fit 220px toolbar at double font scale',
      (t) async {
    final controller = PhoneTransferController();
    final editor = TextEditingController();
    addTearDown(editor.dispose);
    addTearDown(controller.dispose);
    await t.pumpWidget(MaterialApp(
        home: Scaffold(
            body: MediaQuery(
                data: const MediaQueryData(textScaler: TextScaler.linear(2)),
                child: SizedBox(
                    width: 220,
                    height: 48,
                    child: PhoneTransferTools(
                        deviceId: 'phone',
                        botId: 'bot',
                        threadId: 'thread',
                        transfer: controller,
                        controller: editor,
                        active: () => true,
                        onChanged: () {},
                        request: (_, __) async =>
                            fail('unexpected relay')))))));
    await t.tap(find.byTooltip('Use Mac model'));
    await t.pumpAndSettle();
    expect(find.text('Editor · Notes'), findsOneWidget);
    await t.tap(find.text('Editor · Notes'));
    await t.pumpAndSettle();
    expect(controller.isMac, isTrue);
    await t.tap(find.byTooltip('Mac replies'));
    await t.pumpAndSettle();
    expect(find.text('local result'), findsOneWidget);
    await t.tap(find.text('Close'));
    await t.pumpAndSettle();
    await t.tap(find.byTooltip('Switch to phone model'));
    await t.pumpAndSettle();
    expect(controller.isMac, isFalse);
    expect(t.takeException(), isNull);
  });

  testWidgets(
      'file and selected link require review; invalid path and changing target cannot send',
      (t) async {
    final controller = PhoneTransferController();
    final editor = TextEditingController(text: 'summarize');
    addTearDown(editor.dispose);
    addTearDown(controller.dispose);
    bool active = true;
    final requests = <(String, Map)>[];
    await t.pumpWidget(MaterialApp(
        home: Scaffold(
            body: PhoneTransferTools(
                deviceId: 'phone',
                botId: 'bot',
                threadId: 'thread',
                transfer: controller,
                controller: editor,
                active: () => active,
                onChanged: () {},
                request: (kind, body) async {
                  requests.add((kind, body));
                  return _accepted;
                }))));
    Future<void> choose(String label) async {
      await t.tap(find.byTooltip('Share with phone assistant'));
      await t.pumpAndSettle();
      await t.tap(find.text(label));
      await t.pumpAndSettle();
    }

    await choose('Choose a file…');
    expect(requests, isEmpty);
    expect(find.text('notes.txt · 3 B'), findsOneWidget);
    await t.tap(find.text('Send'));
    await t.pumpAndSettle();
    expect(requests.single.$1, 'chat.file');
    expect(requests.single.$2['name'], 'notes.txt');
    expect(requests.single.$2['data'], 'YWJj');
    expect(requests.single.$2['text'], 'summarize');
    expect(editor.text, isEmpty);
    editor.text = 'use https://example.org for later';
    editor.selection = const TextSelection(baseOffset: 4, extentOffset: 23);
    await choose('Selected text or link');
    await t.tap(find.text('Send'));
    await t.pumpAndSettle();
    expect(requests.last.$1, 'chat.send');
    expect(requests.last.$2['text'], 'https://example.org');
    expect(editor.text, 'use https://example.org for later');
    native.file = {'name': '../path', 'data': 'YWJj'};
    await choose('Choose a file…');
    expect(find.text('Send'), findsNothing);
    await choose('Selected text or link');
    active = false;
    await t.tap(find.text('Send'));
    await t.pumpAndSettle();
    expect(requests.length, 2);
  });

  testWidgets(
      'a pasted screenshot in a supported image format is reviewed as chat.file',
      (t) async {
    const screenshot =
        'iVBORw0KGgoAAAANSUhEUgAAAAIAAAACCAYAAABytg0kAAAAFUlEQVR4nGP8z8Dwn4GBgYEJRIAwAB8XAgICR7MUAAAAAElFTkSuQmCC';
    native.clipboard = {
      'name': 'Screenshot 2026-12-14 at 22.30.15.png',
      'data': screenshot,
    };
    final controller = PhoneTransferController();
    final editor = TextEditingController(text: 'summarize');
    addTearDown(editor.dispose);
    addTearDown(controller.dispose);
    final requests = <(String, Map)>[];
    await t.pumpWidget(MaterialApp(
        home: Scaffold(
            body: PhoneTransferTools(
                deviceId: 'phone',
                botId: 'bot',
                threadId: 'thread',
                transfer: controller,
                controller: editor,
                active: () => true,
                onChanged: () {},
                request: (kind, body) async {
                  requests.add((kind, body));
                  return _accepted;
                }))));
    await t.tap(find.byTooltip('Share with phone assistant'));
    await t.pumpAndSettle();
    await t.tap(find.text('Paste and review'));
    await t.pumpAndSettle();
    expect(requests, isEmpty);
    expect(find.text('Screenshot 2026-12-14 at 22.30.15.png · 78 B'),
        findsOneWidget);
    expect(find.byType(Image), findsOneWidget);
    await t.tap(find.text('Send'));
    await t.pumpAndSettle();
    expect(requests.single.$1, 'chat.file');
    expect(requests.single.$2['name'], 'Screenshot 2026-12-14 at 22.30.15.png');
    expect(requests.single.$2['data'], screenshot);
    expect(requests.single.$2['text'], 'summarize');
    expect(editor.text, isEmpty);
  });

  group('desktop file upload 505', () {
    const desktopChannel = MethodChannel('com.openmausbot.android/frontend');
    final messenger =
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    tearDown(() => messenger.setMockMethodCallHandler(desktopChannel, null));

    testWidgets('shows per-item receipts, marks unprocessed files and retries only failed items',
        (tester) async {
      final uploads = <String>[];
      final progressHandles = <String>[];
      messenger.setMockMethodCallHandler(desktopChannel, (call) async {
        switch (call.method) {
          case 'pickDesktopFiles':
            return [
              {'handle': 'h1', 'name': 'first.txt', 'size': 10},
              {'handle': 'h2', 'name': 'second.txt', 'size': 20},
              {'handle': 'h3', 'name': 'third.txt', 'size': 30},
            ];
          case 'uploadDesktopFile':
            final handle = (call.arguments as Map)['handle'] as String;
            uploads.add(handle);
            if (uploads.length == 1) return {'name': 'first.txt', 'size': 10};
            if (uploads.length == 2) {
              throw PlatformException(
                  code: 'desktop_upload', message: 'unknown:连接中断');
            }
            if (handle == 'h2') return {'name': 'second (1).txt', 'size': 20};
            return {'name': 'third.txt', 'size': 30};
          case 'desktopUploadProgress':
            progressHandles.add((call.arguments as Map)['handle'] as String);
            return 5;
          case 'cancelDesktopUpload':
            return null;
        }
        return null;
      });
      await _pumpDesktopPicker(tester);
      await tester.pumpAndSettle();
      expect(uploads, isEmpty);
      await tester.tap(find.byKey(const ValueKey('confirm-mac-upload')));
      await tester.pumpAndSettle();
      expect(uploads, ['h1', 'h2']);
      expect(find.textContaining('first.txt'), findsOneWidget);
      expect(find.textContaining('second.txt'), findsOneWidget);
      expect(find.textContaining('third.txt'), findsOneWidget);
      expect(find.text('Saved on Mac'), findsOneWidget);
      expect(find.text('Not processed'), findsOneWidget);
      expect(find.textContaining('Connection lost'), findsOneWidget);
      expect(find.text('Upload complete'), findsNothing);
      expect(find.text('Retry failed (2)'), findsOneWidget);

      await tester.tap(find.byKey(const ValueKey('retry-mac-upload')));
      await tester.pumpAndSettle();
      expect(uploads, ['h1', 'h2', 'h2', 'h3']);
      expect(find.textContaining('second (1).txt'), findsOneWidget);
      expect(find.text('Upload complete'), findsOneWidget);
      expect(find.text('Saved on Mac'), findsNWidgets(3));
      expect(find.byKey(const ValueKey('retry-mac-upload')), findsNothing);
      await tester.tap(find.byKey(const ValueKey('done-mac-upload')));
      await tester.pumpAndSettle();
      expect(find.text('Upload complete'), findsNothing);
    });

    testWidgets('peer rejection, expired handles and missing receipts stay distinct and retryable',
        (tester) async {
      final uploads = <String>[];
      var phase = 0;
      messenger.setMockMethodCallHandler(desktopChannel, (call) async {
        switch (call.method) {
          case 'pickDesktopFiles':
            return [
              {'handle': 'h1', 'name': 'a.txt', 'size': 1},
              {'handle': 'h2', 'name': 'b.txt', 'size': 2},
              {'handle': 'h3', 'name': 'c.txt', 'size': 3},
            ];
          case 'uploadDesktopFile':
            final handle = (call.arguments as Map)['handle'] as String;
            uploads.add(handle);
            if (phase == 0) {
              if (handle == 'h1') return {'name': 'a.txt', 'size': 1};
              if (handle == 'h2') {
                throw PlatformException(
                    code: 'desktop_upload', message: 'peer_rejected:文件校验失败');
              }
            } else if (phase == 1) {
              if (handle == 'h2') {
                throw PlatformException(
                    code: 'desktop_upload', message: 'expired:请重新选择文件。');
              }
            } else {
              // Missing receipt: result unknown, never shown as success.
              return <String, Object?>{};
            }
          case 'desktopUploadProgress':
            return 0;
          case 'cancelDesktopUpload':
            return null;
        }
        return null;
      });
      await _pumpDesktopPicker(tester);
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const ValueKey('confirm-mac-upload')));
      await tester.pumpAndSettle();
      expect(uploads, ['h1', 'h2']);
      expect(find.text('The Mac rejected this file.'), findsOneWidget);
      expect(find.text('Retry failed (2)'), findsOneWidget);
      expect(find.textContaining('Mac rejected'), findsOneWidget);

      phase = 1;
      await tester.tap(find.byKey(const ValueKey('retry-mac-upload')));
      await tester.pumpAndSettle();
      expect(uploads, ['h1', 'h2', 'h2']);
      expect(find.textContaining('File access expired'), findsOneWidget);
      // Expired items are not retried; only the unprocessed third file remains.
      expect(find.text('Retry failed (1)'), findsOneWidget);
      phase = 2;
      await tester.tap(find.byKey(const ValueKey('retry-mac-upload')));
      await tester.pumpAndSettle();
      expect(uploads, ['h1', 'h2', 'h2', 'h3']);
      expect(find.textContaining('The upload result is unconfirmed'), findsOneWidget);
      expect(find.text('Upload complete'), findsNothing);
      expect(find.text('Saved on Mac'), findsOneWidget);
      // Retrying an unknown result asks the native layer again, which verifies
      // the Mac receipt before re-uploading.
      phase = 3;
      messenger.setMockMethodCallHandler(desktopChannel, (call) async {
        if (call.method == 'uploadDesktopFile') {
          final handle = (call.arguments as Map)['handle'] as String;
          uploads.add(handle);
          return {'name': 'c (1).txt', 'size': 3};
        }
        if (call.method == 'desktopUploadProgress') return 3;
        if (call.method == 'cancelDesktopUpload') return null;
        return null;
      });
      await tester.tap(find.byKey(const ValueKey('retry-mac-upload')));
      await tester.pumpAndSettle();
      expect(uploads, ['h1', 'h2', 'h2', 'h3', 'h3']);
      expect(find.textContaining('c (1).txt'), findsOneWidget);
      // The expired second file stays visible as not uploaded; it is never
      // shown as success and needs picking again.
      expect(find.text('Some files were not uploaded'), findsOneWidget);
      expect(find.textContaining('File access expired'), findsOneWidget);
      expect(find.byKey(const ValueKey('retry-mac-upload')), findsNothing);
      expect(find.text('Saved on Mac'), findsNWidgets(2));
    });

    testWidgets('progress anomalies never decide success; receipt does and polling stops after close',
        (tester) async {
      final uploads = <String>[];
      final done = Completer<Map<String, Object?>>();
      var progressCalls = 0;
      messenger.setMockMethodCallHandler(desktopChannel, (call) async {
        switch (call.method) {
          case 'pickDesktopFiles':
            return [
              {'handle': 'h1', 'name': 'big.bin', 'size': 10},
            ];
          case 'uploadDesktopFile':
            uploads.add((call.arguments as Map)['handle'] as String);
            return done.future;
          case 'desktopUploadProgress':
            progressCalls++;
            // Bigger than the declared size: anomalous sample.
            return 99;
          case 'cancelDesktopUpload':
            return null;
        }
        return null;
      });
      await _pumpDesktopPicker(tester);
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const ValueKey('confirm-mac-upload')));
      await tester.pump();
      expect(uploads, ['h1']);
      await tester.pump(const Duration(milliseconds: 400));
      await tester.pump();
      expect(progressCalls, 1);
      expect(find.textContaining('Progress unavailable'), findsOneWidget);
      expect(find.text('Saved on Mac'), findsNothing);
      expect(find.text('Upload complete'), findsNothing);
      // Polling stopped on the anomalous sample; no repeating requests.
      await tester.pump(const Duration(milliseconds: 900));
      expect(progressCalls, 1);
      done.complete({'name': 'big (1).bin', 'size': 10});
      await tester.pumpAndSettle();
      expect(find.textContaining('big (1).bin'), findsOneWidget);
      expect(find.text('Saved on Mac'), findsOneWidget);
      expect(find.text('Upload complete'), findsOneWidget);
      final beforeClose = progressCalls;
      await tester.tap(find.byKey(const ValueKey('done-mac-upload')));
      await tester.pumpAndSettle();
      await tester.pump(const Duration(seconds: 1));
      expect(progressCalls, beforeClose);
      expect(find.text('Upload complete'), findsNothing);
    });

    testWidgets('picker cancel is silent and cleanup failure is reported separately from the real error',
        (tester) async {
      var pickResult = <Object?>[];
      var cancels = 0;
      var pickerFails = false;
      messenger.setMockMethodCallHandler(desktopChannel, (call) async {
        switch (call.method) {
          case 'pickDesktopFiles':
            if (pickerFails) {
              throw PlatformException(code: 'desktop_picker', message: 'boom');
            }
            return pickResult;
          case 'cancelDesktopUpload':
            cancels++;
            return null;
        }
        return null;
      });
      await _pumpDesktopPicker(tester);
      await tester.pumpAndSettle();
      expect(find.text('Upload to Mac'), findsNothing);
      expect(find.byType(SnackBar), findsNothing);
      expect(cancels, 0);
      pickerFails = true;
      await tester.pumpWidget(const SizedBox());
      await _pumpDesktopPicker(tester);
      await tester.pumpAndSettle();
      expect(find.text('Could not open the file picker.'), findsOneWidget);
      expect(find.textContaining('Cannot open'), findsNothing);
      expect(find.textContaining('无法打开文件'), findsNothing);

      pickerFails = false;
      pickResult = [
        {'handle': 'h1', 'name': 'reject.txt', 'size': 4},
      ];
      messenger.setMockMethodCallHandler(desktopChannel, (call) async {
        switch (call.method) {
          case 'pickDesktopFiles':
            return pickResult;
          case 'uploadDesktopFile':
            throw PlatformException(
                code: 'desktop_upload', message: 'peer_rejected:校验失败');
          case 'desktopUploadProgress':
            return 0;
          case 'cancelDesktopUpload':
            throw PlatformException(code: 'cleanup', message: 'cleanup failed');
        }
        return null;
      });
      await tester.pumpWidget(const SizedBox());
      await _pumpDesktopPicker(tester);
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const ValueKey('confirm-mac-upload')));
      await tester.pumpAndSettle();
      expect(find.text('The Mac rejected this file.'), findsOneWidget);
      await tester.tap(find.byKey(const ValueKey('done-mac-upload')));
      await tester.pumpAndSettle();
      expect(find.textContaining('did not confirm cleanup'), findsOneWidget);
      expect(find.textContaining('Cannot open'), findsNothing);
      expect(find.textContaining('无法打开文件'), findsNothing);
    });

    testWidgets('stop is repeatable, async cancel ends unfinished files and polling stops',
        (tester) async {
      final uploads = <String>[];
      var cancels = 0;
      var progressCalls = 0;
      final second = Completer<Map<String, Object?>>();
      messenger.setMockMethodCallHandler(desktopChannel, (call) async {
        switch (call.method) {
          case 'pickDesktopFiles':
            return [
              {'handle': 'h1', 'name': 'one.txt', 'size': 5},
              {'handle': 'h2', 'name': 'two.txt', 'size': 5},
              {'handle': 'h3', 'name': 'three.txt', 'size': 5},
            ];
          case 'uploadDesktopFile':
            final handle = (call.arguments as Map)['handle'] as String;
            uploads.add(handle);
            if (handle == 'h1') return {'name': 'one.txt', 'size': 5};
            if (handle == 'h2') return second.future;
            return {'name': 'three.txt', 'size': 5};
          case 'desktopUploadProgress':
            progressCalls++;
            return 2;
          case 'cancelDesktopUpload':
            cancels++;
            return null;
        }
        return null;
      });
      await _pumpDesktopPicker(tester);
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const ValueKey('confirm-mac-upload')));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 10));
      expect(uploads, ['h1', 'h2']);
      expect(find.text('Saved on Mac'), findsOneWidget);
      await tester.pump(const Duration(milliseconds: 400));
      expect(progressCalls, greaterThanOrEqualTo(1));
      // Stop twice: the action is idempotent and always callable.
      await tester.tap(find.byKey(const ValueKey('stop-mac-upload')));
      await tester.pump();
      await tester.tap(find.byKey(const ValueKey('stop-mac-upload')));
      await tester.pump();
      expect(cancels, 2);
      final pollsAfterStop = progressCalls;
      await tester.pump(const Duration(milliseconds: 900));
      expect(progressCalls, pollsAfterStop);
      // The in-flight upload finishes asynchronously cancelled.
      second.completeError(PlatformException(
          code: 'desktop_upload', message: 'cancelled:传输已取消。'));
      await tester.pumpAndSettle();
      expect(find.text('Stopped'), findsWidgets);
      expect(find.text('Not processed'), findsOneWidget);
      expect(find.text('Saved on Mac'), findsOneWidget);
      expect(find.text('Upload complete'), findsNothing);
      expect(find.text('Retry failed (2)'), findsOneWidget);
      await tester.tap(find.byKey(const ValueKey('done-mac-upload')));
      await tester.pumpAndSettle();
      await tester.pump(const Duration(seconds: 1));
      expect(progressCalls, pollsAfterStop);
      expect(cancels, 4); // two stops + cleanup during close/finally
      expect(uploads, ['h1', 'h2']);
      expect(find.text('Stopped'), findsNothing);
    });
  });
}
