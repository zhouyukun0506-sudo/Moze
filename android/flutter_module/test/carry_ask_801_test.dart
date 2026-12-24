import 'package:flutter_test/flutter_test.dart';
import 'package:openmausbot_flutter/features/v081/carry_ask_801.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  CarryRefItem makeItem({
    required String thread,
    required String id,
    required String excerpt,
    required String full,
    String workspace = 'local',
    bool privateThread = false,
  }) =>
      CarryRefItem.create(
        workspace: workspace,
        sourceThreadId: thread,
        sourceId: id,
        excerpt: excerpt,
        fullContext: full,
        kind: CarryRefKind.text,
        sourceLabel: '行程讨论 $id',
        privateThread: privateThread,
      );

  test('binds workspace, source id, version and exact range', () {
    final full = '本周安排如下。周五 15:00 交材料，地点三楼会议室。其他不变。';
    const excerpt = '周五 15:00 交材料';
    final item = makeItem(thread: 't1', id: 'm1', excerpt: excerpt, full: full);
    expect(item.workspace, 'local');
    expect(item.sourceId, 'm1');
    expect(item.sourceThreadId, 't1');
    expect(full.substring(item.rangeStart, item.rangeEnd), excerpt);
    expect(item.sourceVersion, carryFingerprint(full));
  });

  test('multiple quotes fold count, reorder and remove keep draft order', () async {
    final disk = <String, Map<String, Object?>>{};
    final store = CarryAskStore(
      readState: (k) async => disk[k],
      writeState: (k, v) async => disk[k] = v,
    );
    final a = makeItem(thread: 't1', id: 'm1', excerpt: '甲段', full: '前文 甲段 后文');
    final b = makeItem(thread: 't1', id: 'm2', excerpt: '乙段', full: '前文 乙段 后文');
    final c = makeItem(thread: 't1', id: 'm3', excerpt: '丙段', full: '前文 丙段 后文');
    expect(store.addItem('t1', a), isTrue);
    expect(store.addItem('t1', b), isTrue);
    expect(store.addItem('t1', c), isTrue);
    // 同一选段重复添加不重复入列
    expect(store.addItem('t1', a), isFalse);
    expect(store.itemsFor('t1').length, 3);

    store.reorder('t1', 2, 0);
    expect(store.itemsFor('t1').map((e) => e.sourceId).toList(), ['m3', 'm1', 'm2']);
    store.reorder('t1', -1, 0);
    expect(store.itemsFor('t1').map((e) => e.sourceId).toList(), ['m3', 'm1', 'm2']);

    store.remove('t1', a.refId);
    expect(store.itemsFor('t1').map((e) => e.sourceId).toList(), ['m3', 'm2']);
    await store.persistNow();

    // 模拟重启恢复
    final restored = CarryAskStore(
      readState: (k) async => disk[k],
      writeState: (k, v) async => disk[k] = v,
    );
    await restored.ensureLoaded();
    expect(restored.itemsFor('t1').map((e) => e.sourceId).toList(), ['m3', 'm2']);
  });

  test('private thread quotes never persist and never cross threads', () async {
    final written = <Map<String, Object?>>[];
    final store = CarryAskStore(
      readState: (_) async => null,
      writeState: (_, v) async => written.add(v),
    );
    final pub = makeItem(thread: 't1', id: 'm1', excerpt: '公开段', full: '公开段内容');
    final priv = makeItem(
        thread: 'secret', id: 'm9', excerpt: '机密片段', full: '机密片段全文', privateThread: true);
    store.addItem('t1', pub);
    store.addItem('secret', priv);
    await store.persistNow();
    expect(written, isNotEmpty);
    final last = written.last.toString();
    expect(last.contains('机密片段'), isFalse, reason: '私密摘录不得写入磁盘');
    expect(last.contains('公开段'), isTrue);

    expect(() => store.addItem('t1', priv, allowCrossThread: true),
        throwsA(isA<StateError>()));
  });

  test('cross-thread quote requires explicit target confirmation', () {
    final store = CarryAskStore(
      readState: (_) async => null,
      writeState: (_, __) async {},
    );
    final fromOther = makeItem(thread: 'other', id: 'r1', excerpt: '另一会话要求：预算减半', full: '另一会话要求：预算减半');
    expect(() => store.addItem('current', fromOther), throwsA(isA<StateError>()));
    expect(store.addItem('current', fromOther, allowCrossThread: true), isTrue);
    expect(store.itemsFor('current').single.sourceThreadId, 'other');
  });

  test('revoked, missing or changed source blocks silent send until resolved', () {
    final store = CarryAskStore(
      readState: (_) async => null,
      writeState: (_, __) async {},
    );
    final full = '周五 15:00 交材料，三楼会议室';
    final item = makeItem(thread: 't1', id: 'm1', excerpt: '周五 15:00', full: full);
    store.addItem('t1', item);

    // 正常未变：无拦截
    final okRows = {
      'm1': <String, Object?>{'id': 'm1', 'text': full},
    };
    expect(
        store.validate(
            currentWorkspace: 'local',
            draftKey: 't1',
            rowsLookup: (_) => okRows),
        isEmpty);

    // 来源删除：missing 阻止
    expect(
        store.validate(
                currentWorkspace: 'local',
                draftKey: 't1',
                rowsLookup: (_) => <String, Map<String, Object?>>{})
            .single
            .kind,
        CarryIssueKind.missing);

    // 来源会话不可读取（撤权/未加载）：同样按丢失拦截，绝不静默发送
    expect(
        store.validate(
                currentWorkspace: 'local',
                draftKey: 't1',
                rowsLookup: (_) => null)
            .single
            .kind,
        CarryIssueKind.missing);

    // 内容被修改：changed 阻止
    final edited = {
      'm1': <String, Object?>{'id': 'm1', 'text': '周四 10:00 交材料，三楼会议室'}
    };
    final issues = store.validate(
        currentWorkspace: 'local',
        draftKey: 't1',
        rowsLookup: (_) => edited);
    expect(issues.single.kind, CarryIssueKind.changed);

    // 用户选择「重绑最新内容」后重新校验通过
    final rebound = store.rebindToLiveRow(item, edited['m1']!);
    store.replaceItem('t1', item.refId, rebound);
    expect(
        store.validate(
            currentWorkspace: 'local',
            draftKey: 't1',
            rowsLookup: (_) => edited),
        isEmpty);

    // 撤权清理立即移除引用
    store.purgeRevokedSource(workspace: 'local', threadId: 't1');
    expect(store.itemsFor('t1'), isEmpty);
  });

  test('send failure keeps quotes; success removes only sent snapshot', () {
    final store = CarryAskStore(
      readState: (_) async => null,
      writeState: (_, __) async {},
    );
    final a = makeItem(thread: 't1', id: 'm1', excerpt: '片段A', full: '片段A详情');
    final b = makeItem(thread: 't1', id: 'm2', excerpt: '片段B', full: '片段B详情');
    store.addItem('t1', a);
    final snapshot = store.itemsFor('t1');

    // 模拟发送途中用户又加了一段 B
    store.addItem('t1', b);
    // 第一次发送失败：不清除任何引用
    expect(store.itemsFor('t1').length, 2);

    // 第二次发送快照成功：只移除 A，途中新加的 B 保留
    store.removeSentSnapshot('t1', snapshot);
    expect(store.itemsFor('t1').map((e) => e.sourceId).toList(), ['m2']);
  });

  test('outgoing block contains exact excerpt, not unselected tail', () {
    final full = '背景说明无需带走。周五 15:00 交材料。末尾隐私备注不应发送。';
    final item = makeItem(
        thread: 't1', id: 'm1', excerpt: '周五 15:00 交材料。', full: full);
    final block = CarryAskStore.buildOutgoingBlock([item], chinese: true);
    expect(block.contains('> 周五 15:00 交材料。'), isTrue);
    expect(block.contains('背景说明无需带走'), isFalse);
    expect(block.contains('末尾隐私备注不应发送'), isFalse);
    final body = CarryAskStore.composeBody(block, '', '如果改到周四呢');
    expect(body.endsWith('如果改到周四呢'), isTrue);
    expect(body.startsWith(block), isTrue);
  });
}
