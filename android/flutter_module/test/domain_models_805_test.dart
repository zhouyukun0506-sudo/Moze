import 'package:flutter_test/flutter_test.dart';
import 'package:openmausbot_flutter/domain/domain.dart';

void main() {
  group('ChatMessage', () {
    test('fromMap tolerates missing fields and defaults safely', () {
      final m = ChatMessage.fromMap(<String, Object?>{});
      expect(m.id, '');
      expect(m.role, 'bot');
      expect(m.kind, 'text');
      expect(m.text, '');
      expect(m.turnSucceeded, isNull);
      expect(m.turnTerminal, isFalse);
      expect(m.attachments, isEmpty);
      expect(ChatMessage.fromMap(null).toMap(), isA<Map<String, Object?>>());
    });

    test('fromMap tolerates List/Map/num/bool where String/Bool/Int expected', () {
      final m = ChatMessage.fromMap({
        'id': 42,
        'role': {'bad': 1},
        'kind': ['bad'],
        'text': ['a', 'b'],
        'threadId': 99,
        'turnTerminal': 'true',
        'turnSucceeded': 0,
        'requestPending': 'yes',
        'createdAtMs': 'not-a-date',
        'attachments': {'not': 'a list'},
      });
      expect(m.id, '42');
      expect(m.role, 'bot');
      expect(m.kind, 'text');
      expect(m.text, '');
      expect(m.threadId, '99');
      expect(m.turnTerminal, isTrue);
      expect(m.turnSucceeded, isFalse);
      expect(m.requestPending, isTrue);
      expect(m.createdAtMs, isNull);
      expect(m.attachments, isEmpty);
    });

    test('preserves extra fields, round-trips, copyWith and equality', () {
      final map = {
        'id': 'm1',
        'role': 'user',
        'text': 'hi',
        'turnSucceeded': true,
        'customBridgeField': {'nested': [1, 2]},
      };
      final m = ChatMessage.fromMap(map);
      expect(m.extra['customBridgeField'], isNotNull);
      expect(m.toMap()['customBridgeField'], {'nested': [1, 2]});
      expect(ChatMessage.fromMap(m.toMap()), equals(m));
      expect(m.copyWith(text: 'changed').text, 'changed');
      expect(m.copyWith(turnSucceeded: null).turnSucceeded, isNull);
      expect(() => m.extra['x'] = 1, throwsUnsupportedError);
      expect(() => m.attachments.add(const {}), throwsUnsupportedError);
    });
  });

  group('ChatThread', () {
    test('handles missing, wrong types and extra fields', () {
      final empty = ChatThread.fromMap('not a map');
      expect(empty.threadId, '');
      expect(empty.title, '');
      final t = ChatThread.fromMap({
        'id': 't-1',
        'title': {'text': 'wrong'},
        'pinned': 'true',
        'archived': 1,
        'updatedAt': 1720000000000,
        'unlisted': true,
      });
      expect(t.threadId, 't-1');
      expect(t.title, '');
      expect(t.pinned, isTrue);
      expect(t.archived, isTrue);
      expect(t.updatedAtMs, 1720000000000);
      expect(t.toMap()['unlisted'], isTrue);
      expect(t.copyWith(archived: false).archived, isFalse);
      expect(ChatThread.fromMap(t.toMap()).threadId, 't-1');
    });
  });

  group('Bot', () {
    test('handles missing, wrong types and extra fields', () {
      final b = Bot.fromMap({
        'id': 7,
        'name': ['List'],
        'avatarZoom': '1.5',
        'modelSelection': 'not-a-map',
        'themeHint': 'warm',
      });
      expect(b.id, '7');
      expect(b.name, '');
      expect(b.avatarZoom, 1.5);
      expect(b.modelSelection, isEmpty);
      expect(b.toMap()['themeHint'], 'warm');
      expect(b.copyWith(name: 'Moze').name, 'Moze');
      expect(Bot.fromMap(null).avatarCrop, 'mascot');
    });
  });

  group('ModelInstance (ISS-01 regression)', () {
    test('models as Map keyed by model id parses without throwing', () {
      final inst = ModelInstance.fromMap({
        'instanceId': 'inst-map',
        'models': {
          'gpt-a': {'label': 'GPT A'},
          'claude-b': 'Claude B',
        },
      });
      expect(inst.modelsMalformed, isFalse);
      expect(inst.models.map((m) => m.id), ['gpt-a', 'claude-b']);
      expect(inst.models.map((m) => m.label), ['GPT A', 'Claude B']);
    });

    test('models as List parses strings and maps and drops empty ids', () {
      final inst = ModelInstance.fromMap({
        'instanceId': 'inst-list',
        'models': [
          {'id': 'm1', 'label': 'M1'},
          'plain-id',
          {'label': 'no id'},
          123,
        ],
      });
      expect(inst.models.map((m) => m.id), ['m1', 'plain-id', '123']);
      expect(inst.modelsMalformed, isFalse);
    });

    test('models with malformed scalar or unusable structure flags malformed', () {
      expect(ModelInstance.fromMap({'models': 'oops'}).modelsMalformed, isTrue);
      expect(ModelInstance.fromMap({'models': 99}).modelsMalformed, isTrue);
      expect(
        ModelInstance.fromMap({'models': [{'noId': true}]}).modelsMalformed,
        isTrue,
      );
      expect(ModelInstance.fromMap({'models': []}).modelsMalformed, isFalse);
      expect(ModelInstance.fromMap({'models': null}).modelsMalformed, isFalse);
    });

    test('missing fields, extra fields, immutability', () {
      final inst = ModelInstance.fromMap({'id': 'legacy-id', 'extraKey': 5});
      expect(inst.instanceId, 'legacy-id');
      expect(inst.toMap()['extraKey'], 5);
      expect(() => inst.models.add(const ModelSummary(id: 'x', label: 'x')),
          throwsUnsupportedError);
      expect(ModelInstance.fromMap(const {}).instanceId, '');
    });
  });

  group('TurnState', () {
    test('derives status from flags and handles wrong types', () {
      final running = TurnState.fromMap({
        'runId': 'r1',
        'requestPending': true,
        'text': {'oops': true},
      });
      expect(running.turnId, 'r1');
      expect(running.status, 'running');
      expect(running.text, '');

      final failed = TurnState.fromMap({'turnSucceeded': false, 'turnTerminal': true});
      expect(failed.status, 'failed');
      expect(failed.isRunning, isFalse);

      final done = TurnState.fromMap({'turnTerminal': true, 'turnSucceeded': true});
      expect(done.status, 'completed');

      expect(TurnState.fromMap(null).status, 'idle');
      expect(TurnState.fromMap([]).status, 'idle');
      expect(running.copyWith(status: 'stopped').status, 'stopped');
    });
  });
}
