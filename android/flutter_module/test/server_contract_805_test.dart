@Timeout(Duration(minutes: 3))
library;

import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:openmausbot_flutter/bridge/bridge_contract.dart';

class _ApiResult {
  _ApiResult(this.status, this.body);
  final int status;
  final String body;

  Map<String, Object?> get json {
    final decoded = jsonDecode(body);
    if (decoded is Map) return Map<String, Object?>.from(decoded);
    return <String, Object?>{};
  }
}

String _findRepoRoot() {
  var dir = Directory.current;
  for (var i = 0; i < 10; i++) {
    if (Directory('${dir.path}/android/flutter_module/lib/bridge/contract').existsSync() &&
        File('${dir.path}/upstream/scripts/control-omb.ts').existsSync()) {
      return dir.path;
    }
    final parent = dir.parent;
    if (parent.path == dir.path) break;
    dir = parent;
  }
  throw StateError('Cannot locate repo root from ${Directory.current.path}');
}

String _findNode() {
  final candidates = <String>[
    if (Platform.environment['MOZE_NODE_BIN'] != null) Platform.environment['MOZE_NODE_BIN']!,
    '/opt/homebrew/opt/node@26/bin/node',
    ...(Platform.environment['PATH'] ?? '')
        .split(':')
        .where((e) => e.isNotEmpty)
        .map((e) => '$e/node'),
  ];
  for (final c in candidates) {
    if (File(c).existsSync()) {
      final r = Process.runSync(c, const ['--version']);
      final v = '${r.stdout}'.trim();
      final major = int.tryParse(v.replaceFirst('v', '').split('.').first) ?? 0;
      if (major >= 24) return c;
    }
  }
  throw StateError('Node >= 24 not found');
}

void main() {
  final repoRoot = _findRepoRoot();
  final nodeBin = _findNode();
  final nodeDir = File(nodeBin).parent.path;

  late Process serverProcess;
  late String baseUrl;
  late HttpClient http;
  final serverLogs = StringBuffer();

  Future<_ApiResult> api(String method, String path, [Object? body]) async {
    final uri = Uri.parse('$baseUrl$path');
    final req = await http.openUrl(method, uri).timeout(const Duration(seconds: 10));
    req.headers.set(HttpHeaders.contentTypeHeader, 'application/json');
    req.headers.set('origin', baseUrl);
    if (body != null) {
      req.add(utf8.encode(jsonEncode(body)));
    }
    final res = await req.close().timeout(const Duration(seconds: 30));
    final text = await utf8.decoder.bind(res).join();
    return _ApiResult(res.statusCode, text);
  }

  Future<Map<String, Object?>> createBot(String name) async {
    final res = await api('POST', '/api/bots', <String, Object?>{'name': name});
    expect(res.status, 201, reason: res.body);
    final bot = Map<String, Object?>.from(res.json['bot'] as Map);
    expect(bot['id'], isA<String>());
    return bot;
  }

  String mainThreadId(Map<String, Object?> bot) {
    final tid = bot['threadId'] ?? bot['activeThreadId'];
    if (tid is String && tid.isNotEmpty) return tid;
    final tasks = bot['tasks'];
    if (tasks is List && tasks.isNotEmpty && tasks.first is Map) {
      final t = (tasks.first as Map)['threadId'];
      if (t is String && t.isNotEmpty) return t;
    }
    throw StateError('Bot has no threadId: $bot');
  }

  Future<Map<String, Object?>> findBot(String botId) async {
    final res = await api('GET', '/api/bots?messages=0');
    expect(res.status, 200, reason: res.body);
    final bots = res.json['bots'] as List? ?? const [];
    for (final b in bots) {
      if (b is Map && b['id'] == botId) return Map<String, Object?>.from(b);
    }
    throw StateError('Bot $botId not found in /api/bots: ${res.body}');
  }

  Future<bool> isBusy(String botId) async {
    final bot = await findBot(botId);
    return bot['busy'] == true;
  }

  Future<List<Map<String, Object?>>> messagesOf(String threadId) async {
    final res = await api('GET', '/api/threads/$threadId/messages?limit=200');
    expect(res.status, 200, reason: res.body);
    final list = res.json['messages'] as List? ?? const [];
    return [
      for (final m in list)
        if (m is Map) Map<String, Object?>.from(m)
    ];
  }

  Future<void> waitForNotBusy(String botId, {Duration timeout = const Duration(seconds: 30)}) async {
    final deadline = DateTime.now().add(timeout);
    while (DateTime.now().isBefore(deadline)) {
      if (!await isBusy(botId)) {
        await Future<void>.delayed(const Duration(milliseconds: 250));
        if (!await isBusy(botId)) return;
      }
      await Future<void>.delayed(const Duration(milliseconds: 100));
    }
    fail('Bot $botId still busy after $timeout');
  }

  setUpAll(() async {
    final launcher =
        '$repoRoot/android/flutter_module/test/support/contract_server_805.mts';
    final env = <String, String>{
      ...Platform.environment,
      'PATH': '$nodeDir:${Platform.environment['PATH'] ?? ''}',
      'MOZE_UPSTREAM_DIR': '$repoRoot/upstream',
      'FAKE_CLAUDE_STREAM_CADENCE': '1:120',
    };
    serverProcess = await Process.start(
      nodeBin,
      ['--experimental-strip-types', launcher],
      environment: env,
      workingDirectory: '$repoRoot/upstream',
    );
    final ready = Completer<String>();
    final sub = serverProcess.stdout
        .transform(utf8.decoder)
        .transform(const LineSplitter())
        .listen((line) {
      serverLogs.writeln(line);
      if (line.startsWith('CONTRACT_SERVER_READY ') && !ready.isCompleted) {
        ready.complete(line.substring('CONTRACT_SERVER_READY '.length));
      }
    });
    serverProcess.stderr
        .transform(utf8.decoder)
        .transform(const LineSplitter())
        .listen((line) => serverLogs.writeln(line));
    final exitFuture = serverProcess.exitCode.then((code) {
      if (!ready.isCompleted) {
        ready.completeError(StateError('Contract server exited ($code) before ready:\n$serverLogs'));
      }
      return code;
    });
    unawaited(exitFuture);
    final jsonStr = await ready.future.timeout(const Duration(seconds: 90));
    final info = Map<String, Object?>.from(jsonDecode(jsonStr) as Map);
    baseUrl = info['url'] as String;
    expect(baseUrl, startsWith('http://127.0.0.1:'));
    http = HttpClient()..connectionTimeout = const Duration(seconds: 10);
    addTearDown(() async {
      http.close(force: true);
      await sub.cancel();
    });
  });

  tearDownAll(() async {
    if (!serverProcess.kill(ProcessSignal.sigterm)) {
      return;
    }
    await serverProcess.exitCode.timeout(const Duration(seconds: 10),
        onTimeout: () {
      serverProcess.kill(ProcessSignal.sigkill);
      return -9;
    });
  });

  group('bridge contract JSON schemas + Dart validation', () {
    test('JSON schema files exist and match validator contract rules', () {
      final dir = Directory('$repoRoot/android/flutter_module/lib/bridge/contract');
      expect(dir.existsSync(), isTrue);
      Map<String, Object?> loadSchema(String name) => Map<String, Object?>.from(
          jsonDecode(File('${dir.path}/$name.json').readAsStringSync()) as Map);
      final action = loadSchema('chatThreadAction');
      expect(action['required'], containsAll(<String>['action', 'threadId']));
      final actionProps = Map<String, Object?>.from(action['properties'] as Map);
      expect(action['additionalProperties'], isFalse);
      final actionEnum = (actionProps['action'] as Map)['enum'] as List;
      expect(actionEnum, containsAll(<String>['fork', 'delete']));

      final send = loadSchema('sendChatMessage');
      expect(send['required'],
          containsAll(<String>['sendWorkspace', 'threadId', 'sendId', 'text']));
      final sendProps = Map<String, Object?>.from(send['properties'] as Map);
      expect((sendProps['sendWorkspace'] as Map)['const'], 'local');
      expect((sendProps['sendId'] as Map)['minLength'], 16);
      expect((sendProps['sendId'] as Map)['maxLength'], 80);
      expect(((sendProps['followUp'] as Map)['enum'] as List), <String>['queue', 'steer']);

      final stop = loadSchema('stopChat');
      expect(stop['required'], contains('threadId'));

      final steer = loadSchema('steerQueuedChatMessage');
      expect(steer['required'],
          containsAll(<String>['sendWorkspace', 'groupId', 'threadId', 'queueId']));
    });

    test('rejects ISS-02 threadId-as-messageId before bridge dispatch', () {
      const threadId = 'thread-iss02';
      for (final args in <Map<String, Object?>>[
        <String, Object?>{
          'action': 'fork',
          'botId': 'bot-1',
          'threadId': threadId,
          'messageId': 'msg-1',
          'branchLeafId': threadId,
        },
        <String, Object?>{
          'action': 'fork',
          'botId': 'bot-1',
          'threadId': threadId,
          'messageId': threadId,
          'branchLeafId': threadId,
        },
      ]) {
        Object? caught;
        try {
          validateChatThreadAction(args);
        } catch (e) {
          caught = e;
        }
        expect(caught, isA<BridgeContractError>());
        expect((caught as BridgeContractError).code, 'invalid_fork_target');
        expect(caught.toMap()['ok'], isFalse);
      }
      expect(
          () => buildForkThreadAction(
              botId: 'bot-1', threadId: threadId, messageId: threadId),
          throwsA(isA<BridgeContractError>()));

      // Other schema guard checks.
      expect(() => validateSendChatMessage(<String, Object?>{
            'sendWorkspace': 'local',
            'botId': 'bot-1',
            'groupId': '',
            'threadId': 't1',
            'sendId': 'too-short',
            'text': 'hi',
          }), throwsA(isA<BridgeContractError>()));
      expect(() => validateSendChatMessage(<String, Object?>{
            'sendWorkspace': 'local',
            'botId': 'bot-1',
            'groupId': 'g1',
            'threadId': 't1',
            'sendId': '0123456789abcdef',
            'text': 'hi',
          }), throwsA(isA<BridgeContractError>()));
      expect(() => validateStopChat(<String, Object?>{
            'botId': 'bot-1',
            'threadId': 123,
          }), throwsA(isA<BridgeContractError>()));
    });
  });

  group('bridge_contract validators unit coverage', () {
    Matcher throwsBridgeError(String code, [String? field]) {
      var matcher = isA<BridgeContractError>().having((e) => e.code, 'code', code);
      if (field != null) {
        matcher = matcher.having((e) => e.field, 'field', field);
      }
      return throwsA(matcher);
    }

    Map<String, Object?> validSend() => <String, Object?>{
          'sendWorkspace': 'local',
          'botId': 'bot-1',
          'threadId': 'thread-1',
          'sendId': '0123456789abcdef',
          'text': 'hello',
        };

    test('BridgeContractError serializes code, message, and optional field', () {
      const withField = BridgeContractError('bad_field', 'bad value', field: 'x');
      expect(withField.toMap(), <String, Object?>{
        'ok': false,
        'code': 'bad_field',
        'error': 'bad value',
        'field': 'x',
      });
      expect(withField.toString(), 'BridgeContractError(bad_field, x: bad value)');
      const noField = BridgeContractError('bad_target', 'missing target');
      expect(noField.toMap().containsKey('field'), isFalse);
      expect(noField.toString(), 'BridgeContractError(bad_target: missing target)');
    });

    test('validateChatThreadAction accepts valid actions and targets', () {
      for (final action in <String>[
        'rename', 'pin', 'archive', 'unarchive', 'delete', 'export'
      ]) {
        expect(
            () => validateChatThreadAction(<String, Object?>{
                  'action': action,
                  'threadId': ' t1 ',
                  'botId': 'bot-1',
                  if (action == 'rename') 'title': 'New title',
                  if (action == 'pin') 'pinned': true,
                }),
            returnsNormally,
            reason: action);
      }
      expect(
          () => validateChatThreadAction(<String, Object?>{
                'action': 'fork',
                'groupId': 'g1',
                'threadId': 't1',
                'messageId': 'm1',
                'branchLeafId': 'm0',
                'clientRequestId': 'req-1',
              }),
          returnsNormally);
      expect(
          () => validateChatThreadAction(<String, Object?>{
                'action': 'fork',
                'botId': 'bot-1',
                'threadId': 't1',
                'latest': true,
              }),
          returnsNormally);
      expect(
          () => validateChatThreadAction(<String, Object?>{
                'action': 'fork',
                'botId': 'bot-1',
                'threadId': 't1',
                'messageId': null,
                'latest': true,
                'title': null,
                'pinned': null,
              }),
          returnsNormally);
    });

    test('validateChatThreadAction rejects malformed fields and targets', () {
      expect(() => validateChatThreadAction(<String, Object?>{
            'action': 'delete',
            'threadId': 't1',
            'botId': 'b1',
            'extra': 1,
          }), throwsBridgeError('unexpected_field', 'extra'));
      expect(() => validateChatThreadAction(<String, Object?>{
            'action': 'bogus',
            'threadId': 't1',
            'botId': 'b1',
          }), throwsBridgeError('invalid_action', 'action'));
      expect(() => validateChatThreadAction(<String, Object?>{
            'action': 'delete',
            'threadId': 't1',
            'botId': 'b1',
            'latest': 'yes',
          }), throwsBridgeError('invalid_field_type', 'latest'));
      expect(() => validateChatThreadAction(<String, Object?>{
            'action': 'pin',
            'threadId': 't1',
            'botId': 'b1',
            'pinned': 1,
          }), throwsBridgeError('invalid_field_type', 'pinned'));
      for (final key in <String>['messageId', 'branchLeafId', 'title', 'clientRequestId']) {
        expect(() => validateChatThreadAction(<String, Object?>{
              'action': 'rename',
              'threadId': 't1',
              'botId': 'b1',
              key: 42,
            }), throwsBridgeError('invalid_field_type', key), reason: key);
      }
      for (final key in <String>['messageId', 'branchLeafId', 'clientRequestId']) {
        expect(() => validateChatThreadAction(<String, Object?>{
              'action': 'rename',
              'threadId': 't1',
              'botId': 'b1',
              key: '   ',
            }), throwsBridgeError('invalid_field', key), reason: key);
      }
      for (final threadId in <Object?>[null, '', '   ', 123]) {
        expect(() => validateChatThreadAction(<String, Object?>{
              'action': 'delete',
              'threadId': threadId,
              'botId': 'b1',
            }), throwsBridgeError('invalid_thread_id', 'threadId'));
      }
      expect(() => validateChatThreadAction(<String, Object?>{
            'action': 'delete',
            'threadId': 't1',
          }), throwsBridgeError('invalid_target'));
      expect(() => validateChatThreadAction(<String, Object?>{
            'action': 'delete',
            'threadId': 't1',
            'botId': '   ',
            'groupId': '',
          }), throwsBridgeError('invalid_target'));
      expect(() => validateChatThreadAction(<String, Object?>{
            'action': 'delete',
            'threadId': 't1',
            'botId': 99,
          }), throwsBridgeError('invalid_field_type', 'botId'));
      expect(() => validateChatThreadAction(<String, Object?>{
            'action': 'delete',
            'threadId': 't1',
            'groupId': 99,
          }), throwsBridgeError('invalid_field_type', 'groupId'));
    });

    test('validateChatThreadAction fork-specific guards catch ISS-02 shapes', () {
      expect(() => validateChatThreadAction(<String, Object?>{
            'action': 'fork',
            'botId': 'b1',
            'threadId': 't1',
          }), returnsNormally);
      expect(() => validateChatThreadAction(<String, Object?>{
            'action': 'fork',
            'botId': 'b1',
            'threadId': 't1',
            'latest': false,
          }), throwsBridgeError('invalid_fork_target', 'messageId'));
      expect(() => validateChatThreadAction(<String, Object?>{
            'action': 'fork',
            'botId': 'b1',
            'threadId': 't1',
            'latest': false,
            'messageId': '',
          }), throwsBridgeError('invalid_fork_target', 'messageId'));
      expect(() => validateChatThreadAction(<String, Object?>{
            'action': 'fork',
            'botId': 'b1',
            'threadId': 't1',
            'latest': false,
            'messageId': '   ',
          }), throwsBridgeError('invalid_field', 'messageId'));
      expect(() => validateChatThreadAction(<String, Object?>{
            'action': 'fork',
            'botId': 'b1',
            'threadId': 't1',
            'messageId': 't1',
          }), throwsBridgeError('invalid_fork_target', 'messageId'));
      expect(() => validateChatThreadAction(<String, Object?>{
            'action': 'fork',
            'botId': 'b1',
            'threadId': 't1',
            'messageId': 'm1',
            'branchLeafId': 't1',
          }), throwsBridgeError('invalid_fork_target', 'branchLeafId'));
    });

    test('buildForkThreadAction builds trimmed payloads and enforces validation', () {
      final explicit = buildForkThreadAction(
        botId: 'b1',
        threadId: 't1',
        messageId: '  m1  ',
        branchLeafId: ' m0 ',
        title: 'Branch',
        clientRequestId: 'req-9',
      );
      expect(explicit['action'], 'fork');
      expect(explicit['botId'], 'b1');
      expect(explicit['groupId'], '');
      expect(explicit['messageId'], 'm1');
      expect(explicit['branchLeafId'], 'm0');
      expect(explicit['title'], 'Branch');
      expect(explicit['clientRequestId'], 'req-9');
      expect(explicit.containsKey('latest'), isFalse);
      expect(() => validateChatThreadAction(explicit), returnsNormally);

      final fallback = buildForkThreadAction(botId: 'b1', threadId: 't1', messageId: '  ');
      expect(fallback['latest'], isTrue);
      expect(fallback.containsKey('messageId'), isFalse);

      final latestFlag = buildForkThreadAction(
          groupId: 'g1', threadId: 't2', latest: true, title: '  ', clientRequestId: '');
      expect(latestFlag['latest'], isTrue);
      expect(latestFlag.containsKey('title'), isFalse);
      expect(latestFlag.containsKey('clientRequestId'), isFalse);

      final defaultLatest = buildForkThreadAction(botId: 'b1', threadId: 't1');
      expect(defaultLatest['latest'], isTrue);
      expect(defaultLatest.containsKey('messageId'), isFalse);
      expect(() => buildForkThreadAction(botId: 'b1', threadId: 't1', messageId: 't1'),
          throwsBridgeError('invalid_fork_target', 'messageId'));
    });

    test('validateSendChatMessage happy paths including bot queue/steer and goal', () {
      expect(() => validateSendChatMessage(validSend()), returnsNormally);
      expect(
          () => validateSendChatMessage(<String, Object?>{
                ...validSend(),
                'goal': true,
                'replyToId': 'msg-1',
              }),
          returnsNormally);
      expect(
          () => validateSendChatMessage(<String, Object?>{
                ...validSend(),
                'botId': null,
                'groupId': 'g1',
              }),
          returnsNormally);
      expect(
          () => validateSendChatMessage(<String, Object?>{
                ...validSend(),
                'followUp': 'queue',
              }),
          returnsNormally);
      expect(
          () => validateSendChatMessage(<String, Object?>{
                ...validSend(),
                'followUp': 'steer',
              }),
          returnsNormally);
      expect(
          () => validateSendChatMessage(<String, Object?>{
                ...validSend(),
                'followUp': null,
              }),
          returnsNormally);
    });

    test('validateSendChatMessage rejects invalid workspace, xor target, sendId, text', () {
      expect(() => validateSendChatMessage(<String, Object?>{
            ...validSend(),
            'sendWorkspace': 'cloud',
          }), throwsBridgeError('invalid_workspace', 'sendWorkspace'));
      expect(() => validateSendChatMessage(<String, Object?>{
            ...validSend(),
            'sendWorkspace': null,
          }), throwsBridgeError('invalid_workspace', 'sendWorkspace'));
      expect(() => validateSendChatMessage(<String, Object?>{
            ...validSend(),
            'groupId': 'g1',
          }), throwsBridgeError('invalid_target'));
      expect(() => validateSendChatMessage(<String, Object?>{
            ...validSend(),
            'botId': '',
            'groupId': '  ',
          }), throwsBridgeError('invalid_target'));
      expect(() => validateSendChatMessage(<String, Object?>{
            ...validSend(),
            'botId': 7,
          }), throwsBridgeError('invalid_field_type', 'botId'));
      expect(() => validateSendChatMessage(<String, Object?>{
            ...validSend(),
            'threadId': ' ',
          }), throwsBridgeError('invalid_thread_id', 'threadId'));
      for (final sendId in <Object?>['short', 'a' * 81, null, 12345]) {
        expect(() => validateSendChatMessage(<String, Object?>{
              ...validSend(),
              'sendId': sendId,
            }), throwsBridgeError('invalid_send_id', 'sendId'), reason: '$sendId');
      }
      expect(() => validateSendChatMessage(<String, Object?>{
            ...validSend(),
            'sendId': 'a' * 16,
          }), returnsNormally);
      expect(() => validateSendChatMessage(<String, Object?>{
            ...validSend(),
            'sendId': 'b' * 80,
          }), returnsNormally);
      for (final text in <Object?>['', '   ', null, 42]) {
        expect(() => validateSendChatMessage(<String, Object?>{
              ...validSend(),
              'text': text,
            }), throwsBridgeError('invalid_text', 'text'));
      }
      expect(() => validateSendChatMessage(<String, Object?>{
            ...validSend(),
            'goal': 'yes',
          }), throwsBridgeError('invalid_field_type', 'goal'));
      expect(() => validateSendChatMessage(<String, Object?>{
            ...validSend(),
            'replyToId': 12,
          }), throwsBridgeError('invalid_field_type', 'replyToId'));
      expect(() => validateSendChatMessage(<String, Object?>{
            ...validSend(),
            'unknown': true,
          }), throwsBridgeError('unexpected_field', 'unknown'));
    });

    test('validateSendChatMessage followUp restrictions', () {
      for (final followUp in <Object?>['steer', 'queue', 123, 'other', '']) {
        expect(() => validateSendChatMessage(<String, Object?>{
              ...validSend(),
              'botId': null,
              'groupId': 'g1',
              'followUp': followUp,
            }), throwsBridgeError('invalid_follow_up', 'followUp'), reason: 'group $followUp');
      }
      for (final followUp in <Object?>[123, 'other', '']) {
        expect(() => validateSendChatMessage(<String, Object?>{
              ...validSend(),
              'followUp': followUp,
            }), throwsBridgeError('invalid_follow_up', 'followUp'), reason: '$followUp');
      }
      expect(() => validateSendChatMessage(<String, Object?>{
            ...validSend(),
            'goal': true,
            'followUp': 'queue',
          }), throwsBridgeError('invalid_follow_up', 'followUp'));
    });

    test('validateStopChat and validateSteerQueuedChatMessage guards', () {
      expect(() => validateStopChat(<String, Object?>{
            'botId': 'b1',
            'threadId': 't1',
          }), returnsNormally);
      expect(() => validateStopChat(<String, Object?>{
            'groupId': 'g1',
            'threadId': 't1',
          }), returnsNormally);
      expect(() => validateStopChat(<String, Object?>{
            'threadId': 't1',
          }), throwsBridgeError('invalid_target'));
      expect(() => validateStopChat(<String, Object?>{
            'botId': 'b1',
            'threadId': ' ',
          }), throwsBridgeError('invalid_thread_id', 'threadId'));
      expect(() => validateStopChat(<String, Object?>{
            'botId': 'b1',
            'threadId': 't1',
            'extra': true,
          }), throwsBridgeError('unexpected_field', 'extra'));

      final validSteer = <String, Object?>{
        'sendWorkspace': 'local',
        'groupId': 'g1',
        'threadId': 't1',
        'queueId': 'q1',
      };
      expect(() => validateSteerQueuedChatMessage(validSteer), returnsNormally);
      expect(() => validateSteerQueuedChatMessage(<String, Object?>{
            ...validSteer,
            'sendWorkspace': 'cloud',
          }), throwsBridgeError('invalid_target'));
      expect(() => validateSteerQueuedChatMessage(<String, Object?>{
            ...validSteer,
            'botId': 'b1',
          }), throwsBridgeError('invalid_target'));
      for (final key in <String>['groupId', 'threadId', 'queueId']) {
        expect(() => validateSteerQueuedChatMessage(<String, Object?>{
              ...validSteer,
              key: '',
            }), throwsBridgeError('invalid_field', key), reason: key);
        expect(() => validateSteerQueuedChatMessage(<String, Object?>{
              ...validSteer,
              key: 5,
            }), throwsBridgeError('invalid_field', key), reason: key);
      }
      expect(() => validateSteerQueuedChatMessage(<String, Object?>{
            ...validSteer,
            'text': 'not allowed',
          }), throwsBridgeError('unexpected_field', 'text'));
    });

    test('bridgeHttpPlan maps all supported methods and encodes path segments', () {
      final deleteBot = bridgeHttpPlan('chatThreadAction', <String, Object?>{
        'action': 'delete',
        'botId': 'bot a',
        'threadId': 't/1',
      });
      expect(deleteBot['method'], 'DELETE');
      expect(deleteBot['path'], '/api/bots/bot%20a/tasks/t%2F1');
      expect(deleteBot.containsKey('body'), isFalse);

      final deleteGroup = bridgeHttpPlan('chatThreadAction', <String, Object?>{
        'action': 'delete',
        'groupId': 'g 1',
        'threadId': 't1',
      });
      expect(deleteGroup['path'], '/api/groups/g%201/tasks/t1');

      final forkLatest = bridgeHttpPlan('chatThreadAction', <String, Object?>{
        'action': 'fork',
        'groupId': 'g1',
        'threadId': 't1',
        'title': 'Fork title',
      });
      expect(forkLatest['method'], 'POST');
      expect(forkLatest['path'], '/api/groups/g1/tasks/t1/forks');
      expect(forkLatest['body'], <String, Object?>{
        'latest': true,
        'title': 'Fork title',
      });

      final forkMsg = bridgeHttpPlan('chatThreadAction', <String, Object?>{
        'action': 'fork',
        'botId': 'b1',
        'threadId': 't1',
        'messageId': 'm1',
        'branchLeafId': 'm0',
        'clientRequestId': 'c1',
      });
      expect(forkMsg['body'], <String, Object?>{
        'messageId': 'm1',
        'branchLeafId': 'm0',
        'clientRequestId': 'c1',
      });

      expect(() => bridgeHttpPlan('chatThreadAction', <String, Object?>{
            'action': 'rename',
            'botId': 'b1',
            'threadId': 't1',
            'title': 'x',
          }), throwsBridgeError('unsupported_http_plan'));

      final sendGoal = bridgeHttpPlan('sendChatMessage', <String, Object?>{
        ...validSend(),
        'goal': true,
        'replyToId': 'm9',
      });
      expect(sendGoal['method'], 'POST');
      expect(sendGoal['path'], '/api/bots/bot-1/messages');
      expect(sendGoal['body'], <String, Object?>{
        'threadId': 'thread-1',
        'text': 'hello',
        'sendId': '0123456789abcdef',
        'mode': 'goal',
        'replyToId': 'm9',
      });

      final sendGroupSteer = bridgeHttpPlan('sendChatMessage', <String, Object?>{
        ...validSend(),
        'followUp': 'steer',
      });
      expect(sendGroupSteer['path'], '/api/bots/bot-1/messages');
      final steerBody = sendGroupSteer['body'] as Map<String, Object?>;
      expect(steerBody['mode'], 'chat');
      expect(steerBody['followUp'], 'steer');

      final sendGroup = bridgeHttpPlan('sendChatMessage', <String, Object?>{
        ...validSend(),
        'botId': null,
        'groupId': 'g1',
      });
      expect(sendGroup['path'], '/api/groups/g1/messages');
      expect((sendGroup['body'] as Map<String, Object?>).containsKey('followUp'), isFalse);

      final stopBot = bridgeHttpPlan('stopChat', <String, Object?>{
        'botId': 'b1',
        'threadId': 't1',
      });
      expect(stopBot, <String, Object?>{
        'method': 'POST',
        'path': '/api/bots/b1/interrupt',
        'body': <String, Object?>{'threadId': 't1'},
      });
      final stopGroup = bridgeHttpPlan('stopChat', <String, Object?>{
        'groupId': 'g 2',
        'threadId': 't2',
      });
      expect(stopGroup['path'], '/api/groups/g%202/interrupt');

      final steerPlan = bridgeHttpPlan('steerQueuedChatMessage', <String, Object?>{
        'sendWorkspace': 'local',
        'groupId': 'g 1',
        'threadId': 't1',
        'queueId': 'q/2',
      });
      expect(steerPlan, <String, Object?>{
        'method': 'POST',
        'path': '/api/groups/g%201/queue/q%2F2/steer',
        'body': <String, Object?>{'threadId': 't1'},
      });

      expect(() => bridgeHttpPlan('unknownMethod', <String, Object?>{}),
          throwsBridgeError('unsupported_method'));
      expect(() => bridgeHttpPlan('sendChatMessage', validSend()..['text'] = ''),
          throwsBridgeError('invalid_text', 'text'));
    });
  });

  group('real local server contract (127.0.0.1 ephemeral port)', () {
    test('fork succeeds on settled branch and 801 ISS-02 replay is caught by server + validator', () async {
      final bot = await createBot('Contract Fork Bot');
      final botId = bot['id'] as String;
      final threadId = mainThreadId(bot);

      final sendArgs = <String, Object?>{
        'sendWorkspace': 'local',
        'botId': botId,
        'groupId': '',
        'threadId': threadId,
        'sendId': 'fork-anchor-${DateTime.now().microsecondsSinceEpoch}',
        'text': 'Anchor question for fork contract',
      };
      final sendPlan = bridgeHttpPlan('sendChatMessage', sendArgs);
      final sent = await api(sendPlan['method'] as String, sendPlan['path'] as String, sendPlan['body']);
      expect(sent.status, 202, reason: sent.body);
      expect(sent.json['ok'], isTrue);
      expect(sent.json['threadId'], threadId);
      await waitForNotBusy(botId);

      final srcMessages = await messagesOf(threadId);
      final anchorIdx = srcMessages.indexWhere(
          (m) => '${m['role'] ?? ''}' == 'user' && '${m['text'] ?? ''}'.contains('Anchor question'));
      expect(anchorIdx, greaterThanOrEqualTo(0), reason: 'user anchor in $srcMessages');
      final anchorId = '${srcMessages[anchorIdx]['id']}';
      final botReplies = srcMessages
          .skip(anchorIdx + 1)
          .where((m) => '${m['role'] ?? ''}' != 'user')
          .toList();
      expect(botReplies, isNotEmpty, reason: 'real server generated a bot reply');

      final forkArgs = buildForkThreadAction(
        botId: botId,
        groupId: '',
        threadId: threadId,
        messageId: anchorId,
        branchLeafId: anchorId,
        title: 'Contract branch',
        clientRequestId: 'fork-req-${DateTime.now().microsecondsSinceEpoch}',
      );
      final forkPlan = bridgeHttpPlan('chatThreadAction', forkArgs);
      expect(forkPlan['method'], 'POST');
      expect(forkPlan['path'], '/api/bots/$botId/tasks/$threadId/forks');
      final forkRes = await api(forkPlan['method'] as String, forkPlan['path'] as String, forkPlan['body']);
      expect(forkRes.status, 201, reason: forkRes.body);
      final forkTask = Map<String, Object?>.from(forkRes.json['task'] as Map);
      final forkThreadId = forkTask['threadId'] as String;
      expect(forkThreadId, isNotEmpty);
      expect(forkThreadId, isNot(threadId));
      final origin = Map<String, Object?>.from(forkTask['origin'] as Map);
      expect(origin['threadId'], threadId);
      expect(origin['messageId'], anchorId);

      final forkMessages = await messagesOf(forkThreadId);
      final expectedPrefixIds = [
        for (final m in srcMessages.take(anchorIdx + 1)) '${m['id']}'
      ];
      final forkIds = [for (final m in forkMessages) '${m['id']}'];
      expect(forkIds.take(expectedPrefixIds.length).toList(), expectedPrefixIds);

      // Replay 801 ISS-02 payloads against the REAL server (no mocked responses).
      // 801 passed originTid (threadId) as branchLeafId / messageId.
      final replay801Leaf = await api(
          'POST',
          '/api/bots/$botId/tasks/$threadId/forks',
          <String, Object?>{'messageId': anchorId, 'branchLeafId': threadId});
      expect(replay801Leaf.status, greaterThanOrEqualTo(400),
          reason: 'ISS-02 must not succeed: ${replay801Leaf.body}');
      expect(replay801Leaf.json['code'], 'message_not_found_in_branch');
      expect(replay801Leaf.json['error'], isNotEmpty);
      expect(replay801Leaf.json['task'], isNull);

      final replay801Msg = await api('POST',
          '/api/bots/$botId/tasks/$threadId/forks', <String, Object?>{'messageId': threadId});
      expect(replay801Msg.status, greaterThanOrEqualTo(400),
          reason: replay801Msg.body);
      expect(replay801Msg.json['code'], 'message_not_found_in_branch');

      // Malformed and nonexistent-thread fork requests return structured errors.
      final malformed = await api('POST', '/api/bots/$botId/tasks/$threadId/forks',
          <String, Object?>{'latest': false});
      expect(malformed.status, 400);
      expect(malformed.json['error'], isNotEmpty);
      final missingThread = await api(
          'POST',
          '/api/bots/$botId/tasks/no-such-thread-805/forks',
          <String, Object?>{'messageId': anchorId});
      expect(missingThread.status, 404);
      expect(missingThread.json['error'], isNotEmpty);

      // Verify delete contract on the forked conversation.
      final deleteArgs = <String, Object?>{
        'action': 'delete',
        'botId': botId,
        'groupId': '',
        'threadId': forkThreadId,
      };
      validateChatThreadAction(deleteArgs);
      final deletePlan = bridgeHttpPlan('chatThreadAction', deleteArgs);
      final del = await api(deletePlan['method'] as String, deletePlan['path'] as String);
      expect(del.status, 200, reason: del.body);
      final afterBot = await findBot(botId);
      final tasks = afterBot['tasks'];
      if (tasks is List) {
        expect(tasks.any((t) => t is Map && t['threadId'] == forkThreadId), isFalse,
            reason: 'deleted thread must be gone from bot.tasks');
      }
      final goneMsgs = await api('GET', '/api/threads/$forkThreadId/messages?limit=10');
      expect(goneMsgs.status, isNot(200));
    });

    test('send -> steer -> stop contract against live turn on real server', () async {
      final bot = await createBot('Contract Send Bot');
      final botId = bot['id'] as String;
      final threadId = mainThreadId(bot);
      final stamp = DateTime.now().microsecondsSinceEpoch;

      final send1 = <String, Object?>{
        'sendWorkspace': 'local',
        'botId': botId,
        'groupId': '',
        'threadId': threadId,
        'sendId': 'send-one-$stamp',
        'text': 'Start a long streaming reply for steer test',
      };
      final plan1 = bridgeHttpPlan('sendChatMessage', send1);
      final r1 = await api(plan1['method'] as String, plan1['path'] as String, plan1['body']);
      expect(r1.status, 202, reason: r1.body);
      expect(r1.json['ok'], isTrue);
      expect(r1.json['threadId'], threadId);

      // Wait until the turn is actually running on the server.
      final busyDeadline = DateTime.now().add(const Duration(seconds: 15));
      var sawBusy = false;
      while (DateTime.now().isBefore(busyDeadline)) {
        if (await isBusy(botId)) {
          sawBusy = true;
          break;
        }
        await Future<void>.delayed(const Duration(milliseconds: 50));
      }
      expect(sawBusy, isTrue, reason: 'first turn should be running before steer');

      final steerArgs = <String, Object?>{
        'sendWorkspace': 'local',
        'botId': botId,
        'groupId': '',
        'threadId': threadId,
        'sendId': 'send-steer-$stamp',
        'text': 'Steer follow-up contract question',
        'followUp': 'steer',
      };
      final steerPlan = bridgeHttpPlan('sendChatMessage', steerArgs);
      final sr = await api(steerPlan['method'] as String, steerPlan['path'] as String, steerPlan['body']);
      expect(sr.status, 202, reason: sr.body);
      expect(sr.json['ok'], isTrue);
      expect(sr.json['steered'], isTrue, reason: sr.body);

      final stopArgs = <String, Object?>{
        'botId': botId,
        'groupId': '',
        'threadId': threadId,
      };
      final stopPlan = bridgeHttpPlan('stopChat', stopArgs);
      final st = await api(stopPlan['method'] as String, stopPlan['path'] as String, stopPlan['body']);
      expect(st.status, 200, reason: st.body);
      expect(st.json['ok'], isTrue);
      await waitForNotBusy(botId, timeout: const Duration(seconds: 20));

      final finalMessages = await messagesOf(threadId);
      final userTexts = [
        for (final m in finalMessages)
          if ('${m['role'] ?? ''}' == 'user') '${m['text'] ?? ''}'
      ];
      expect(userTexts.any((t) => t.contains('Start a long streaming reply')), isTrue,
          reason: 'user messages persisted: $userTexts');

      // Server rejects an invalid send payload (not silently accepted).
      final badRaw = await api('POST', '/api/bots/$botId/messages', <String, Object?>{
        'threadId': threadId,
        'text': '',
        'sendId': 'short',
        'mode': 'chat',
      });
      expect(badRaw.status, greaterThanOrEqualTo(400));
      expect(badRaw.status, isNot(202));
    });
  });
}
