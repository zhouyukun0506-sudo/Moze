import 'dart:async';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:openmausbot_flutter/remote_edit.dart';

TextEditingValue v(String text, [int? pos]) => TextEditingValue(
    text: text, selection: TextSelection.collapsed(offset: pos ?? text.length));

void main() {
  testWidgets('a stale read cannot undo a later pointer selection', (t) async {
    final first = Completer<RemoteEditorSnapshot?>();
    var reads = 0;
    final session = RemoteEditSession('Mac', v('abc'), (e) async => true,
        read: () async => ++reads == 1
            ? await first.future
            : RemoteEditorSnapshot(v('abc', 1), 'new'));
    addTearDown(session.dispose);
    final before = session.refresh();
    session.invalidateCursor();
    await session.refresh();
    first.complete(RemoteEditorSnapshot(v('abc', 2), 'old'));
    await before;
    expect(session.controller.selection.start, 1);
    expect(session.revision, 'new');
  });
  testWidgets(
      'Return flushes immediately and expires without replaying a delayed write',
      (t) async {
    final receipt = Completer<bool>();
    var sent = 0;
    final session = RemoteEditSession('Mac', v(''), (e) {
      sent++;
      return receipt.future;
    });
    addTearDown(session.dispose);
    session.controller.value = v('你好');
    final result = session.confirmForReturn();
    expect(sent, 1);
    await t.pump(const Duration(seconds: 4));
    expect(await result, isFalse);
    receipt.complete(true);
    await t.pump();
    expect(sent, 1);
    expect(session.dirty, isFalse);
  });
  testWidgets('no Return during composition, failed receipt or pause',
      (t) async {
    final receipt = Completer<bool>();
    final session = RemoteEditSession('Mac', v(''), (e) => receipt.future);
    addTearDown(session.dispose);
    session.controller.value =
        v('ni').copyWith(composing: const TextRange(start: 0, end: 2));
    expect(await session.confirmForReturn(), isFalse);
    session.controller.value = v('你');
    final result = session.confirmForReturn();
    receipt.complete(false);
    expect(await result, isFalse);
    expect(session.paused, isTrue);
    expect(session.controller.text, '你');
  });

  test('only accept snapshots for the same editor and exact UTF-16 boundaries',
      () {
    final reply = {
      'text': '中😀文',
      'start': 1,
      'count': 2,
      'seq': 6,
      'target': 'a',
      'revision': 'rr'
    };
    expect(RemoteEditorSnapshot.parse(reply, 'a', 6)!.value.selection.end, 3);
    expect(RemoteEditorSnapshot.parse(reply, 'a', 5), isNull);
    expect(RemoteEditorSnapshot.parse(reply, 'b', 6), isNull);
    expect(RemoteEditorSnapshot.parse({...reply, 'count': 1}, 'a', 6), isNull);
  });
  testWidgets('mirror Mac cursor and edits without echo or clobbering pinyin',
      (t) async {
    final out = <Map>[];
    var next = Completer<RemoteEditorSnapshot?>();
    final s = RemoteEditSession('fixture', v('中'), (e) async {
      out.add(e);
      return true;
    }, read: () => next.future);
    addTearDown(s.dispose);
    next.complete(RemoteEditorSnapshot(v('中文', 1), 'r1'));
    await s.refresh();
    expect(s.controller.value, v('中文', 1));
    await t.pump(const Duration(milliseconds: 100));
    expect(out, isEmpty);
    next = Completer();
    final pending = s.refresh();
    s.controller.value =
        v('中pin文', 4).copyWith(composing: const TextRange(start: 1, end: 4));
    next.complete(RemoteEditorSnapshot(v('中文', 2), 'r2'));
    await pending;
    await t.pump(const Duration(milliseconds: 80));
    expect(s.controller.text, '中pin文');
    expect(out, isEmpty);
    s.controller.value = v('中拼文', 2);
    await t.pump(const Duration(milliseconds: 40));
    expect(out.single['insert'], '拼');
    expect(out.single['revision'], 'r1');
    expect(out.single['start'], 2);
  });
  testWidgets(
      'lost acknowledgement reads back exact write once then sends only new characters',
      (t) async {
    final out = <Map>[];
    final reply = Completer<RemoteEditorSnapshot?>();
    final s = RemoteEditSession('fixture', v('原'), (e) async {
      out.add(e);
      return out.length > 1;
    }, read: () => reply.future);
    addTearDown(s.dispose);
    s.controller.value = v('原文');
    await t.pump(const Duration(milliseconds: 40));
    s.controller.value = v('原文好');
    await t.pump(const Duration(milliseconds: 60));
    expect(out.length, 1);
    reply.complete(RemoteEditorSnapshot(v('原文'), 'confirmed'));
    await t.pump();
    expect(out.map((e) => e['insert']), ['文', '好']);
    expect(s.paused || s.dirty, false);
  });
  testWidgets(
      'a different Mac value never triggers a second write or replaces phone draft',
      (t) async {
    int n = 0;
    final s = RemoteEditSession('fixture', v(''), (e) async {
      n++;
      return false;
    }, read: () async => RemoteEditorSnapshot(v('别的文字'), 'conflict'));
    addTearDown(s.dispose);
    s.controller.value = v('手机草稿');
    await t.pump(const Duration(milliseconds: 100));
    await s.refresh();
    expect(s.paused, true);
    expect(s.controller.text, '手机草稿');
    expect(n, 1);
  });

  testWidgets(
      'an unavailable snapshot clears the synced indication and recovers without sending',
      (t) async {
    bool reachable = false;
    var writes = 0;
    final s = RemoteEditSession('Mac', v('草稿'), (e) async {
      writes++;
      return true;
    },
        read: () async =>
            reachable ? RemoteEditorSnapshot(v('草稿'), 'r1') : null);
    addTearDown(s.dispose);
    await s.refresh();
    expect(s.awaitingMac, isTrue);
    expect(s.paused, isFalse);
    reachable = true;
    await s.refresh();
    expect(s.awaitingMac, isFalse);
    expect(writes, 0);
    expect(s.controller.text, '草稿');
  });
}
