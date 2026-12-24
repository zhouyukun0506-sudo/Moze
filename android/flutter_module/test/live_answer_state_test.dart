import 'package:flutter_test/flutter_test.dart';
import 'package:openmausbot_flutter/live_answer_state.dart';

Map<String, Object?> _rt(String type, Map<String, Object?> extra) =>
    <String, Object?>{'type': type, 'threadId': 't1', ...extra};

void main() {
  group('LiveAnswerTracker', () {
    test('20 streamed chunks remain visible through item.completed and turn.completed before persistence', () {
      final tracker = LiveAnswerTracker(threadId: 't1');
      tracker.consumeRuntimeEvent(_rt('turn.started', {'turnId': 'turn-a', 'eventId': 'e-start'}));
      final seen = <String>{};
      var expected = '';
      for (var i = 0; i < 20; i++) {
        final delta = '第${i + 1}节观察内容。';
        expected += delta;
        tracker.consumeRuntimeEvent(_rt('content.delta', {
          'turnId': 'turn-a',
          'eventId': 'd$i',
          'seq': i + 1,
          'itemId': 'item-1',
          'streamKind': 'assistant_text',
          'delta': delta,
        }));
        final visible = tracker.items.map((e) => e.text).join();
        expect(visible, expected);
        seen.add(visible);
      }
      expect(seen.length, 20);

      tracker.consumeRuntimeEvent(_rt('item.completed', {
        'turnId': 'turn-a',
        'eventId': 'ic-1',
        'itemType': 'assistant_text',
        'itemId': 'item-1',
        'text': expected,
      }));
      expect(tracker.hasLiveText, isTrue);
      expect(tracker.items.single.text, expected);
      expect(tracker.busy, isTrue, reason: 'item.completed must not end the turn');

      tracker.consumeRuntimeEvent(_rt('turn.completed', {
        'turnId': 'turn-a',
        'eventId': 'tc-1',
        'ok': true,
      }));
      expect(tracker.busy, isFalse);
      expect(tracker.items.single.text, expected,
          reason: 'turn.completed must not erase unpersisted visible text');
    });

    test('item.completed without prior deltas renders whole reply immediately as finalOnly', () {
      final tracker = LiveAnswerTracker(threadId: 't1');
      tracker.consumeRuntimeEvent(_rt('turn.started', {'turnId': 'ta', 'eventId': 's'}));
      tracker.consumeRuntimeEvent(_rt('item.completed', {
        'turnId': 'ta',
        'eventId': 'ic',
        'itemType': 'assistant_text',
        'itemId': 'im',
        'text': '整包返回的完整答案',
      }));
      expect(tracker.items.single.text, '整包返回的完整答案');
      expect(tracker.items.single.finalOnly, isTrue);
      expect(tracker.busy, isTrue);
      tracker.consumeRuntimeEvent(_rt('turn.completed', {'turnId': 'ta', 'ok': true, 'eventId': 'tc'}));
      expect(tracker.items.single.text, '整包返回的完整答案');
    });

    test('delivery: final content.delta renders immediately without holding text for fake typing', () {
      final tracker = LiveAnswerTracker(threadId: 't1');
      tracker.consumeRuntimeEvent(_rt('content.delta', {
        'turnId': 'ta',
        'eventId': 'd1',
        'streamKind': 'assistant_text',
        'delivery': 'final',
        'delta': '一次性全文：第一段完整句子在这里。',
      }));
      expect(tracker.items.single.text, '一次性全文：第一段完整句子在这里。');
      expect(tracker.items.single.finalOnly, isTrue);
    });

    test('multi-item turn with tool work keeps earlier items and starts next ordinal item', () {
      final tracker = LiveAnswerTracker(threadId: 't1');
      tracker.consumeRuntimeEvent(_rt('turn.started', {'turnId': 't', 'eventId': 's'}));
      tracker.consumeRuntimeEvent(_rt('content.delta', {
        'turnId': 't', 'eventId': 'd1', 'streamKind': 'assistant_text', 'delta': '第一项结论', 'itemId': 'i1',
      }));
      tracker.consumeRuntimeEvent(_rt('item.completed', {
        'turnId': 't', 'eventId': 'ic1', 'itemType': 'assistant_text', 'itemId': 'i1', 'text': '第一项结论',
      }));
      tracker.consumeRuntimeEvent(_rt('item.started', {
        'turnId': 't', 'eventId': 'ts1', 'itemType': 'tool', 'itemId': 'tool-1',
      }));
      tracker.consumeRuntimeEvent(_rt('item.completed', {
        'turnId': 't', 'eventId': 'tc-tool', 'itemType': 'tool', 'itemId': 'tool-1', 'ok': true,
      }));
      tracker.consumeRuntimeEvent(_rt('content.delta', {
        'turnId': 't', 'eventId': 'd2', 'streamKind': 'assistant_text', 'delta': '第二项补充', 'itemId': 'i2',
      }));

      expect(tracker.items.length, 2);
      expect(tracker.items.map((e) => e.text).toList(), ['第一项结论', '第二项补充']);
      expect(tracker.items[1].key, isNot(tracker.items[0].key));
      expect(tracker.busy, isTrue);
    });

    test('repeated "哈哈" deltas both survive while duplicate eventId is ignored; global seq gaps ignored', () {
      final tracker = LiveAnswerTracker(threadId: 't1');
      tracker.consumeRuntimeEvent(_rt('content.delta', {
        'turnId': 't', 'eventId': 'ev-1', 'streamKind': 'assistant_text', 'delta': '哈哈', 'seq': 100,
      }));
      // Same eventId delivered again (reconnect replay): deduped.
      tracker.consumeRuntimeEvent(_rt('content.delta', {
        'turnId': 't', 'eventId': 'ev-1', 'streamKind': 'assistant_text', 'delta': '哈哈', 'seq': 100,
      }));
      // Different eventId, identical text: NOT deduped. Global seq jumped by 405 (other traffic) — must not matter.
      tracker.consumeRuntimeEvent(_rt('content.delta', {
        'turnId': 't', 'eventId': 'ev-2', 'streamKind': 'assistant_text', 'delta': '哈哈', 'seq': 505,
      }));
      tracker.consumeRuntimeEvent(_rt('content.delta', {
        'turnId': 't', 'eventId': 'ev-3', 'streamKind': 'assistant_text', 'delta': '呀', 'seq': 9012,
      }));
      expect(tracker.items.single.text, '哈哈哈哈呀');
    });

    test('atomic handoff with itemId binding: live item removed only when matching row exists, keeping liveKey', () {
      final tracker = LiveAnswerTracker(threadId: 't1');
      tracker.consumeRuntimeEvent(_rt('content.delta', {
        'turnId': 'ta', 'eventId': 'd1', 'streamKind': 'assistant_text', 'itemId': 'item-77', 'delta': '答案全文',
      }));
      // Stale snapshot without the persisted row: item MUST stay.
      tracker.reconcileWithMessages(<Map<String, Object?>>[
        {'id': 'u1', 'role': 'user', 'kind': 'text', 'text': '问题'},
      ]);
      expect(tracker.hasLiveText, isTrue);

      // Snapshot or SSE carrying the row: handoff happens now.
      tracker.reconcileWithMessages(<Map<String, Object?>>[
        {'id': 'u1', 'role': 'user', 'kind': 'text', 'text': '问题'},
        {'id': 'm-final', 'role': 'bot', 'kind': 'text', 'turnId': 'ta', 'itemId': 'item-77', 'text': '答案全文'},
      ]);
      expect(tracker.items, isEmpty);
      expect(tracker.liveKeyByRowId['m-final'], 'ta#0');
    });

    test('ordinal handoff never collapses identical answer items ("哈哈" twice)', () {
      final tracker = LiveAnswerTracker(threadId: 't1');
      tracker.consumeRuntimeEvent(_rt('item.completed', {
        'turnId': 'ta', 'eventId': 'ic1', 'itemType': 'assistant_text', 'text': '哈哈',
      }));
      tracker.consumeRuntimeEvent(_rt('item.completed', {
        'turnId': 'ta', 'eventId': 'ic2', 'itemType': 'assistant_text', 'text': '哈哈',
      }));
      expect(tracker.items.length, 2);
      expect(tracker.items.map((e) => e.key).toList(), ['ta#0', 'ta#1']);

      final rows = <Map<String, Object?>>[
        {'id': 'm1', 'role': 'bot', 'kind': 'text', 'turnId': 'ta', 'text': '哈哈'},
        {'id': 'm2', 'role': 'bot', 'kind': 'text', 'turnId': 'ta', 'text': '哈哈'},
      ];
      tracker.reconcileWithMessages(rows);
      expect(tracker.items, isEmpty);
      expect(tracker.liveKeyByRowId['m1'], 'ta#0');
      expect(tracker.liveKeyByRowId['m2'], 'ta#1');
    });

    test('authoritative item.completed text replaces streamed text (redaction) instead of appending two copies', () {
      final tracker = LiveAnswerTracker(threadId: 't1');
      tracker.consumeRuntimeEvent(_rt('content.delta', {
        'turnId': 'ta', 'eventId': 'd1', 'streamKind': 'assistant_text', 'delta': '密钥是 sk-secret-123',
      }));
      tracker.consumeRuntimeEvent(_rt('item.completed', {
        'turnId': 'ta', 'eventId': 'ic1', 'itemType': 'assistant_text', 'text': '密钥是 [已隐藏]',
      }));
      expect(tracker.items.single.text, '密钥是 [已隐藏]');
    });

    test('person stop / cancelled turn and terminal error preserve partial text and never end with blank', () {
      final cancelTracker = LiveAnswerTracker(threadId: 't1');
      cancelTracker.consumeRuntimeEvent(_rt('content.delta', {
        'turnId': 'tc1', 'eventId': 'd1', 'streamKind': 'assistant_text', 'delta': '写到一半的分析：',
      }));
      cancelTracker.consumeRuntimeEvent(_rt('turn.completed', {
        'turnId': 'tc1', 'eventId': 'tc', 'ok': false, 'stopReason': 'cancelled',
      }));
      expect(cancelTracker.items.single.text, '写到一半的分析：');
      expect(cancelTracker.items.single.turnEnded, isTrue);
      expect(cancelTracker.items.single.turnOk, isFalse);
      expect(cancelTracker.busy, isFalse);

      final errTracker = LiveAnswerTracker(threadId: 't1');
      errTracker.consumeRuntimeEvent(_rt('content.delta', {
        'turnId': 'te', 'eventId': 'd2', 'streamKind': 'assistant_text', 'delta': '网络断开前的半句',
      }));
      errTracker.consumeRuntimeEvent(_rt('runtime.error', {
        'turnId': 'te', 'eventId': 're', 'terminal': true, 'message': 'connection lost',
      }));
      expect(errTracker.items.single.text, '网络断开前的半句');
      expect(errTracker.busy, isFalse);
    });

    test('cross-thread events never leak into this thread tracker', () {
      final tracker = LiveAnswerTracker(threadId: 't1');
      final changed = tracker.consumeRuntimeEvent({
        'type': 'content.delta',
        'threadId': 'other-thread',
        'turnId': 'other-turn',
        'eventId': 'x1',
        'streamKind': 'assistant_text',
        'delta': '别人的回答',
      });
      expect(changed, isFalse);
      expect(tracker.items, isEmpty);
    });

    test('structuralRevision only changes on membership, not on plain delta growth', () {
      final tracker = LiveAnswerTracker(threadId: 't1');
      tracker.consumeRuntimeEvent(_rt('content.delta', {
        'turnId': 'ta', 'eventId': 'd1', 'streamKind': 'assistant_text', 'delta': 'A',
      }));
      final structAfterFirst = tracker.structuralRevision;
      tracker.consumeRuntimeEvent(_rt('content.delta', {
        'turnId': 'ta', 'eventId': 'd2', 'streamKind': 'assistant_text', 'delta': 'B',
      }));
      expect(tracker.structuralRevision, structAfterFirst);
      tracker.consumeRuntimeEvent(_rt('item.completed', {
        'turnId': 'ta', 'eventId': 'ic1', 'itemType': 'assistant_text', 'text': 'AB',
      }));
      expect(tracker.structuralRevision, structAfterFirst,
          reason: 'item.completed without item-count change stays non-structural');
      // Next delta after item.completed creates a second item -> structural.
      tracker.consumeRuntimeEvent(_rt('content.delta', {
        'turnId': 'ta', 'eventId': 'd3', 'streamKind': 'assistant_text', 'delta': 'C',
      }));
      expect(tracker.structuralRevision, greaterThan(structAfterFirst));
    });
  });
}
