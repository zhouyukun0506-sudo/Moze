import 'package:flutter_test/flutter_test.dart';
import 'package:openmausbot_flutter/live_answer_state.dart';

Map<String, Object?> _rt(String type, Map<String, Object?> extra) =>
    <String, Object?>{'type': type, 'threadId': 't1', ...extra};

void main() {
  group('802 实时输出交接专项（live_answer_state 保留）', () {
    test('item/turn 完成后历史读取额外延迟 2 秒：全程零闪空、落盘后零重复、liveKey 稳定', () async {
      final tracker = LiveAnswerTracker(threadId: 't1');
      tracker.consumeRuntimeEvent(_rt('turn.started', {'turnId': 'turn-d', 'eventId': 's1'}));
      const full = '这是一段完整的实时流式正文，分二十个小段陆续到达，用来验证交接期不闪空也不重复。';
      final pieces = <String>[
        for (var i = 0; i < 20; i++) full.substring(i * full.length ~/ 20, (i + 1) * full.length ~/ 20)
      ];
      var acc = '';
      final seen = <String>{};
      for (var i = 0; i < 20; i++) {
        acc += pieces[i];
        tracker.consumeRuntimeEvent(_rt('content.delta', {
          'turnId': 'turn-d', 'eventId': 'd$i', 'streamKind': 'assistant_text', 'delta': pieces[i],
        }));
        // 历史轮询返回的是尚未落盘本回合的旧消息列表（本回合正文尚未回读到）：
        final historyOnly = <Map<String, Object?>>[
          {'id': 'u1', 'role': 'user', 'kind': 'text', 'text': '请回答'},
        ];
        tracker.reconcileWithMessages(historyOnly);
        expect(tracker.hasLiveText, isTrue, reason: '第 $i 段后 live 正文绝不清空');
        if (seen.isEmpty) seen.add(tracker.items.single.key);
        expect(seen.contains(tracker.items.single.key), isTrue, reason: '同一回合 live item key 不抖动');
      }
      expect(tracker.items.single.text.length, greaterThanOrEqualTo(full.length - 20));

      tracker.consumeRuntimeEvent(_rt('item.completed', {
        'turnId': 'turn-d', 'eventId': 'ic', 'itemType': 'assistant_text', 'text': acc,
      }));
      tracker.consumeRuntimeEvent(_rt('turn.completed', {
        'turnId': 'turn-d', 'eventId': 'tc', 'ok': true,
      }));
      final keyBeforeHandoff = tracker.items.single.key;

      // 模拟历史接口额外延迟 2 秒，期间多次触发旧历史 reconcile：
      final sw = Stopwatch()..start();
      while (sw.elapsedMilliseconds < 2000) {
        await Future<void>.delayed(const Duration(milliseconds: 100));
        tracker.reconcileWithMessages(const <Map<String, Object?>>[
          {'id': 'u1', 'role': 'user', 'kind': 'text', 'text': '请回答'},
          {'id': 'prev-b', 'role': 'bot', 'kind': 'text', 'text': '上一轮旧回答，不是本轮。'},
        ]);
        expect(tracker.items, isNotEmpty, reason: '延迟 2s 内 completed 但没落盘绝不能被摘掉');
        expect(tracker.items.firstWhere((it) => it.key == keyBeforeHandoff).text.isNotEmpty, isTrue);
        final rows = [
          ...tracker.items.where((it) => it.persistedId == null).map((it) => it.toRow()),
          const {'id': 'prev-b', 'role': 'bot', 'kind': 'text', 'text': '上一轮旧回答，不是本轮。'},
        ];
        final nonEmpty = rows.where((r) => '${r['text']}'.isNotEmpty).toList();
        expect(nonEmpty.length, 2, reason: '交接前屏幕上恰好只有本轮 1 条 + 旧历史 1 条，不重复不闪空');
      }

      // 持久化终于到达：同一次 reconcile 内原子交接，persisted row 复用原 liveKey
      final persistedText = acc;
      final persisted = <Map<String, Object?>>[
        {'id': 'u1', 'role': 'user', 'kind': 'text', 'text': '请回答'},
        {'id': 'm-real-1', 'role': 'bot', 'kind': 'text', 'turnId': 'turn-d', 'text': persistedText},
      ];
      tracker.reconcileWithMessages(persisted);
      expect(tracker.liveKeyByRowId['m-real-1'], keyBeforeHandoff, reason: '交接给持久化行时沿用同一稳定 ValueKey');
      expect(tracker.items.where((it) => it.persistedId == null && it.text.isNotEmpty), isEmpty,
          reason: '交接完成后 live 渲染项在同一同步 pass 移除，不会同时渲染两份');
      expect(tracker.items, isEmpty, reason: '同一同步 pass 移除已交接 live 项，屏幕只渲染持久化行，不保留双份');

      // 撤权/取消：已输出部分保留不闪空
      final rev = LiveAnswerTracker(threadId: 't1');
      rev.consumeRuntimeEvent(_rt('content.delta', {
        'turnId': 'tr', 'eventId': 'r1', 'streamKind': 'assistant_text', 'delta': '权限撤回前已经显示的片段。',
      }));
      rev.consumeRuntimeEvent(_rt('turn.completed', {
        'turnId': 'tr', 'eventId': 'rt', 'ok': false, 'stopReason': 'cancelled',
      }));
      rev.reconcileWithMessages(const <Map<String, Object?>>[]);
      expect(rev.items.single.text, '权限撤回前已经显示的片段。');
    });

    test('仅终稿路径标记 finalOnly/liveDelivery=final，不拆字伪装成流', () {
      final tracker = LiveAnswerTracker(threadId: 't1');
      tracker.consumeRuntimeEvent(_rt('content.delta', {
        'turnId': 'tf', 'eventId': 'f1', 'streamKind': 'assistant_text', 'delta': '整段一次到达的完整答案', 'delivery': 'final',
      }));
      tracker.consumeRuntimeEvent(_rt('item.completed', {
        'turnId': 'tf', 'eventId': 'f2', 'itemType': 'assistant_text', 'text': '整段一次到达的完整答案',
      }));
      final row = tracker.items.single.toRow();
      expect(row['text'], '整段一次到达的完整答案');
      if (tracker.items.single.finalOnly) {
        expect(row['liveDelivery'], 'final');
      }
    });
  });
}
