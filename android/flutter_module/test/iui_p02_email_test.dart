import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:openmausbot_flutter/core/sha256_digest.dart';
import 'package:openmausbot_flutter/features/actions/email_draft_controller.dart';
import 'package:openmausbot_flutter/features/actions/host_action_journal.dart';
import 'package:openmausbot_flutter/features/iui/iui_table_tools.dart';

import 'support/simulated_batch_host.dart';

void main() {
  late Directory tempDir;
  late HttpServer server;
  late SimulatedDiskState disk;
  late SimulatedBatchHost host;

  final outbox = <Map<String, Object?>>[];
  final sentCount = <String, int>{};
  bool dropNextReceipt = false;
  bool rejectNext = false;
  bool partialReject = false;

  EmailDraftController newController({LoopbackMailAdapter? adapter, String key = 'mail-test-1'}) =>
      EmailDraftController(
        host: host,
        storageKey: key,
        spec: const {
          'to': 'alice@example.test',
          'subject': '周五合同确认',
          'body': '您好，更新后的合同见附件，正文请以此版本为准。',
          'account': 'me@example.test',
          'attachments': [
            {'name': 'contract-v2.pdf', 'size': 2048},
          ],
        },
        adapter: adapter,
      );

  Future<List<Map<String, Object?>>> fetchOutboxViaHttp() async {
    final client = HttpClient();
    try {
      final req = await client.getUrl(Uri.parse('http://127.0.0.1:${server.port}/outbox'));
      final res = await req.close();
      final text = await utf8.decodeStream(res);
      return [for (final e in (jsonDecode(text) as List)) Map<String, Object?>.from(e as Map)];
    } finally {
      client.close(force: true);
    }
  }

  setUp(() async {
    tempDir = Directory.systemTemp.createTempSync('moze-p02-mail-');
    disk = SimulatedDiskState(tempDir)
      ..emailStatus = {
        'state': 'connected',
        'accounts': [
          {
            'address': 'me@example.test',
            'smtpHost': 'smtp.example.test',
            'imapHost': 'imap.example.test',
          },
          {
            'address': 'readonly@example.test',
            'imapHost': 'imap.example.test',
            'sendingProblem': 'Outgoing server not configured',
          },
        ],
      };
    host = SimulatedBatchHost(disk);
    outbox.clear();
    sentCount.clear();
    dropNextReceipt = false;
    rejectNext = false;
    partialReject = false;

    server = await HttpServer.bind('127.0.0.1', 0);
    server.listen((req) async {
      final path = req.uri.path;
      if (path == '/send' && req.method == 'POST') {
        final raw = await utf8.decodeStream(req);
        final body = Map<String, Object?>.from(jsonDecode(raw) as Map);
        final draft = Map<String, Object?>.from(body['draft'] as Map);
        final actionId = '${body['actionId']}';
        // Adapter-level idempotency by original actionId.
        final existingIdx = outbox.indexWhere((m) => m['actionId'] == actionId);
        if (existingIdx >= 0) {
          req.response.statusCode = 200;
          req.response.write(jsonEncode({
            'messageId': outbox[existingIdx]['messageId'],
            'accepted': (outbox[existingIdx]['draft'] as Map)['to'],
            'rejected': const [],
            'deduplicated': true,
          }));
          await req.response.close();
          return;
        }
        if (rejectNext) {
          rejectNext = false;
          req.response.statusCode = 400;
          req.response.write(jsonEncode({'code': 'invalid_recipient', 'error': 'mailbox rejected recipient'}));
          await req.response.close();
          return;
        }
        final toList = [for (final e in (draft['to'] as List)) '$e'];
        final accepted = partialReject && toList.length > 1 ? [toList.first] : toList;
        final rejected = partialReject && toList.length > 1 ? [toList.last] : <String>[];
        partialReject = false;
        final msgId = '<msg-${outbox.length + 1}@loopback.test>';
        outbox.add({
          'messageId': msgId,
          'actionId': actionId,
          'draft': draft,
          'receivedAt': DateTime.now().toIso8601String(),
        });
        sentCount[actionId] = (sentCount[actionId] ?? 0) + 1;
        if (dropNextReceipt) {
          dropNextReceipt = false;
          final sock = await req.response.detachSocket();
          sock.destroy();
          return;
        }
        req.response.headers.contentType = ContentType.json;
        req.response.write(jsonEncode({
          'messageId': msgId,
          'accepted': accepted,
          'rejected': rejected,
          'filed': true,
        }));
        await req.response.close();
        return;
      }
      if (path.startsWith('/messages/')) {
        final mid = Uri.decodeComponent(path.substring('/messages/'.length));
        final found = outbox.where((m) => m['messageId'] == mid).toList();
        req.response.headers.contentType = ContentType.json;
        if (found.isEmpty) {
          req.response.statusCode = 404;
          req.response.write('{}');
        } else {
          req.response.write(jsonEncode({'message': found.first}));
        }
        await req.response.close();
        return;
      }
      if (path.startsWith('/by-action/')) {
        final aid = Uri.decodeComponent(path.substring('/by-action/'.length));
        final found = outbox.where((m) => m['actionId'] == aid).toList();
        req.response.headers.contentType = ContentType.json;
        req.response.write(jsonEncode({'message': found.isEmpty ? null : found.first}));
        await req.response.close();
        return;
      }
      if (path == '/outbox') {
        req.response.headers.contentType = ContentType.json;
        req.response.write(jsonEncode(outbox));
        await req.response.close();
        return;
      }
      req.response.statusCode = 404;
      await req.response.close();
    });
  });

  tearDown(() async {
    await server.close(force: true);
    if (tempDir.existsSync()) tempDir.deleteSync(recursive: true);
  });

  test('sha256 and CSV round-trip match standard vectors and tricky cells', () {
    expect(sha256HexOfString(''), 'e3b0c44298fc1c149afbf4c8996fb92427ae41e4649b934ca495991b7852b855');
    expect(sha256HexOfString('abc'), 'ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad');
    expect(
      sha256HexOfString('abcdbcdecdefdefgefghfghighijhijkijkljklmklmnlmnomnopnopq'),
      '248d6a61d20638b8e5c026930c3e6039a33ce45964ff2167f6ecedd419db06c1',
    );
    final matrix = [
      ['名称', '金额', '备注'],
      ['甲,乙', '1,200', '含"引号"\n换行'],
      ['丙', '=SUM(B2)', ' 前后空格 '],
    ];
    expect(parseCsvTable(buildCsv(matrix)), matrix);
    expect(cleanNumericLikeText(' ¥1,234.50 '), '1234.50');
  });

  test('loopback HTTP mail adapter verifies account, recipients, body, attachments by outbox read-back', () async {
    final adapter = LoopbackMailAdapter(baseUri: Uri.parse('http://127.0.0.1:${server.port}'));
    final c = newController(adapter: adapter);
    await c.init();
    expect(c.accountQueryOk, isTrue);
    expect(c.accountVerifiedSendable, isTrue);
    final digest = c.draft.digest;
    final ok = await c.confirmAndSend(digest, c.draft.account);
    expect(ok, isTrue);
    expect(c.status, HostItemStatus.completed);
    expect(c.receipt?['verifiedReadback'], isTrue);
    expect(c.receipt?['evidence'], contains('隔离邮箱适配器'));

    final remoteOutbox = await fetchOutboxViaHttp();
    expect(remoteOutbox.length, 1);
    final storedDraft = Map<String, Object?>.from(remoteOutbox.single['draft'] as Map);
    expect(storedDraft['to'], ['alice@example.test']);
    expect(storedDraft['body'], '您好，更新后的合同见附件，正文请以此版本为准。');
    expect(storedDraft['account'], 'me@example.test');
    expect((storedDraft['attachments'] as List).length, 1);
  });

  test('post-confirm body edit, account switch and attachment change invalidate old confirmation', () async {
    final adapter = LoopbackMailAdapter(baseUri: Uri.parse('http://127.0.0.1:${server.port}'));

    // Body edited after confirmation snapshot.
    final c1 = newController(adapter: adapter, key: 'm-body');
    await c1.init();
    final d1 = c1.draft.digest;
    c1.editDraft(body: '确认后临时改掉的正文');
    final ok1 = await c1.confirmAndSend(d1, 'me@example.test');
    expect(ok1, isFalse);
    expect(c1.message, contains('旧确认已失效'));
    expect((await fetchOutboxViaHttp()).length, 0);

    // Account switched after confirmation.
    final c2 = newController(adapter: adapter, key: 'm-acc');
    await c2.init();
    final d2 = c2.draft.digest;
    c2.selectAccount('readonly@example.test');
    final ok2 = await c2.confirmAndSend(d2, 'me@example.test');
    expect(ok2, isFalse);
    expect((await fetchOutboxViaHttp()).length, 0);

    // Attachment file size changed on disk after confirmation.
    final wsFile = File('${tempDir.path}/contract-v2.pdf')..writeAsBytesSync(List.filled(100, 65));
    final adapter2 = LoopbackMailAdapter(baseUri: Uri.parse('http://127.0.0.1:${server.port}'));
    final c3 = EmailDraftController(
      host: host,
      storageKey: 'm-att',
      spec: {
        'to': 'bob@example.test',
        'account': 'me@example.test',
        'subject': '附件测试',
        'body': '正文',
        'attachments': [{'name': 'contract-v2.pdf', 'path': wsFile.path, 'expectedSize': 100}],
      },
      adapter: adapter2,
    );
    await c3.init();
    final d3 = c3.draft.digest;
    wsFile.writeAsBytesSync(List.filled(300, 66));
    final ok3 = await c3.confirmAndSend(d3, 'me@example.test');
    expect(ok3, isFalse);
    expect(c3.status, HostItemStatus.conflict);
    expect((await fetchOutboxViaHttp()).length, 0);
  });

  test('double tap, explicit rejection, partial rejection and unsendable account handled truthfully', () async {
    final adapter = LoopbackMailAdapter(baseUri: Uri.parse('http://127.0.0.1:${server.port}'));
    final c1 = newController(adapter: adapter, key: 'm-double');
    await c1.init();
    final d = c1.draft.digest;
    await Future.wait([
      c1.confirmAndSend(d, c1.draft.account),
      c1.confirmAndSend(d, c1.draft.account),
    ]);
    expect((await fetchOutboxViaHttp()).length, 1);

    rejectNext = true;
    final c2 = newController(adapter: adapter, key: 'm-reject');
    await c2.init();
    expect(await c2.confirmAndSend(c2.draft.digest, c2.draft.account), isFalse);
    expect(c2.status, HostItemStatus.failed);
    expect(c2.message, contains('明确拒绝'));

    // Partial delivery is never reported as clean success or undoable.
    partialReject = true;
    final c3 = EmailDraftController(
      host: host,
      storageKey: 'm-partial',
      spec: const {'to': 'a@example.test, b@example.test', 'subject': 'p', 'body': 'p', 'account': 'me@example.test'},
      adapter: adapter,
    );
    await c3.init();
    expect(await c3.confirmAndSend(c3.draft.digest, c3.draft.account), isFalse);
    expect(c3.status, isNot(HostItemStatus.completed));
    expect(c3.message, contains('不可撤回'));

    // Account without sending capability: send refused, local draft still works.
    final c4 = newController(adapter: adapter, key: 'm-ro');
    await c4.init();
    c4.selectAccount('readonly@example.test');
    final before = (await fetchOutboxViaHttp()).length;
    expect(await c4.confirmAndSend(c4.draft.digest, 'readonly@example.test'), isFalse);
    expect(c4.message, contains('仅可保存草稿'));
    expect((await fetchOutboxViaHttp()).length, before);
    expect(await c4.saveLocalDraft(), isTrue);
    expect(c4.message, contains('邮件未发送'));
    expect(c4.status, HostItemStatus.pending);
  });

  test('lost receipt after adapter commit recovers via actionId and restart never re-sends', () async {
    final adapter = LoopbackMailAdapter(baseUri: Uri.parse('http://127.0.0.1:${server.port}'));
    dropNextReceipt = true; // server commits outbox then destroys HTTP response socket
    final c = newController(adapter: adapter, key: 'm-lost');
    await c.init();
    final ok = await c.confirmAndSend(c.draft.digest, c.draft.account);
    expect(ok, isTrue);
    expect(c.status, HostItemStatus.completed);
    expect(c.message, contains('原发送回执丢失'));
    expect(c.message, contains('未重复发送'));
    expect((await fetchOutboxViaHttp()).length, 1, reason: 'receipt loss must not produce a second email');
    expect(outbox.length, 1);

    // Simulate process restart with journal left in running state.
    final saved = disk.widgetState[c.storageKey]!;
    final actionId = outbox.single['actionId'] as String;
    disk.widgetState[c.storageKey] = {
      ...saved,
      'status': 'running',
      'actionId': actionId,
    };
    final restarted = newController(adapter: adapter, key: 'm-lost');
    await restarted.init();
    expect(restarted.status, HostItemStatus.completed);
    expect(restarted.message, contains('未重复发送'));
    expect((await fetchOutboxViaHttp()).length, 1);
  });
}
