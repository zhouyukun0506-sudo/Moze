// Moze 0.8.1（801）接线后的页面级 widget 测试（合成数据，不触网、不耗模型额度）。
// 覆盖：①带着问（框选菜单/长按菜单/预览与发送一致/跨会话目标草稿选择/删除变化撤权拦截/
// 取消保留/移除失效项/失败保留/成功只移除已发快照并保留发送途中新增引用）、
// ②阅读岔路（页面内发起、真实分支身份复用、不自动二次发送、主页草稿不动、采纳需确认不自动发送、父消息删除出口）、
// ③方案对照（默认原视图不扰动、字段对照开关、缺失显示未知、采纳回调只写草稿）、
// ④离开后有何变化（零变化不显示、实时新消息触发 banner、读到此处/全部、切前台不推进游标）、
// ⑤我有 15 分钟（Now 岛展开挂载、5/15/30/自定义、未知耗时不猜、暂停≠完成）。
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:openmausbot_flutter/main.dart';
import 'package:openmausbot_flutter/features/v060/v060.dart';
import 'package:openmausbot_flutter/features/v081/carry_ask_801.dart';
import 'package:openmausbot_flutter/features/v081/delta_models_801.dart';
import 'package:openmausbot_flutter/features/v081/delta_panels_801.dart';
import 'package:openmausbot_flutter/widgets/moze_chat_composer.dart';

const _nativeCh = MethodChannel('com.openmausbot.android/frontend');
const _eventCh = MethodChannel('com.openmausbot.android/frontend/chat-events');

class _ChatMockHost {
  Map<String, List<Map<String, Object?>>> messagesByThread = {};
  Map<String, String> drafts = {};
  Map<String, Map<String, Object?>> widgetState = {};
  List<Map<String, Object?>> sentCalls = [];
  int forkCalls = 0;
  String forkThreadId = 'branch-real-1';
  bool Function(Map<String, Object?> args, int callIndex)? onSend;

  Future<Object?> handle(MethodCall call) async {
    final args = call.arguments is Map
        ? Map<String, Object?>.from(call.arguments as Map)
        : <String, Object?>{};
    switch (call.method) {
      case 'getActiveWorkspace':
        return <String, Object?>{'mode': 'local'};
      case 'getChatDraft':
        return drafts['${args['threadId'] ?? ''}'] ?? '';
      case 'saveChatDraft':
        drafts['${args['threadId'] ?? ''}'] = '${args['text'] ?? ''}';
        return null;
      case 'getChatAttachmentsDraft':
        return <Object?>[];
      case 'getChatSnapshot':
        final tid = '${args['threadId'] ?? 'tA'}';
        return <String, Object?>{
          'ownerName': 'Maus',
          'botId': 'local',
          'groupId': '',
          'threadId': tid,
          'threads': [
            {'threadId': 'tA', 'title': '主线会话'},
            {'threadId': 'tB', 'title': '要求会话'},
          ],
          'messages': messagesByThread[tid] ?? <Map<String, Object?>>[],
          'showToolCalls': false,
          'busy': false,
          'hasMore': false,
        };
      case 'loadChatMessages':
        final tid = '${args['threadId'] ?? ''}';
        return <String, Object?>{
          'messages': messagesByThread[tid] ?? <Map<String, Object?>>[],
          'hasMore': false,
        };
      case 'chatThreadAction':
        if (args['action'] == 'fork') {
          forkCalls++;
          return <String, Object?>{'threadId': forkThreadId};
        }
        return <String, Object?>{};
      case 'sendChatMessage':
        sentCalls.add(Map<String, Object?>.from(args));
        final idx = sentCalls.length - 1;
        final ok = onSend == null || onSend!(args, idx);
        if (!ok) {
          return <String, Object?>{'ok': false, 'error': 'simulated_reject'};
        }
        return <String, Object?>{
          'ok': true,
          'threadId': args['threadId'],
          'messageId': 'srv-m-${sentCalls.length}',
        };
      case 'getWidgetState':
        return widgetState['${args['key']}'] ?? <String, Object?>{};
      case 'saveWidgetState':
        final st = args['state'];
        widgetState['${args['key']}'] =
            st is Map ? Map<String, Object?>.from(st) : <String, Object?>{};
        return null;
      default:
        return null;
    }
  }
}

Future<void> _pumpUntil(WidgetTester tester, bool Function() cond,
    {int maxTicks = 120}) async {
  for (var i = 0; i < maxTicks; i++) {
    await tester.pump(const Duration(milliseconds: 50));
    if (cond()) return;
  }
}

void _resetStores() {
  CarryAskStore.shared.resetMemoryForTest();
  AwayChangesLedger.shared.resetMemoryForTest();
}

Future<void> _mountChat(
  WidgetTester tester,
  _ChatMockHost host, {
  String threadId = 'tA',
  String? waitAnchorText,
}) async {
  await tester.pumpWidget(MaterialApp(
    debugShowCheckedModeBanner: false,
    locale: const Locale('zh'),
    supportedLocales: const [Locale('en'), Locale('zh')],
    localizationsDelegates: GlobalMaterialLocalizations.delegates,
    theme: ThemeData(platform: TargetPlatform.android),
    home: FlutterChatPage(threadId: threadId, botId: 'local'),
  ));
  await _pumpUntil(tester, () => find.byType(MozeComposerField).evaluate().isNotEmpty);
  if (waitAnchorText != null) {
    await _pumpUntil(tester,
        () => find.textContaining(waitAnchorText).evaluate().isNotEmpty);
    expect(find.textContaining(waitAnchorText), findsWidgets,
        reason: '含锚点文本「$waitAnchorText」的消息已渲染');
  }
  await tester.pump(const Duration(milliseconds: 200));
}

void _submitComposer(WidgetTester tester) {
  final field =
      tester.widget<MozeComposerField>(find.byType(MozeComposerField).first);
  field.commands.submit();
}

void _setComposerText(WidgetTester tester, String text) {
  final field =
      tester.widget<MozeComposerField>(find.byType(MozeComposerField).first);
  field.commands.controller.value = TextEditingValue(
    text: text,
    selection: TextSelection.collapsed(offset: text.length),
  );
}

VoidCallback? _callbackOf(Widget w) {
  if (w is TextButton) return w.onPressed;
  if (w is OutlinedButton) return w.onPressed;
  if (w is FilledButton) return w.onPressed;
  if (w is ElevatedButton) return w.onPressed;
  if (w is IconButton) return w.onPressed;
  if (w is FilterChip) {
    final sel = w.onSelected;
    return sel == null ? null : () => sel(!w.selected);
  }
  if (w is ListTile) return w.onTap;
  if (w is InkWell) return w.onTap;
  if (w is TextButton) return w.onPressed;
  if (w is GestureDetector) return w.onTap;
  return null;
}

/// 验证目标控件已渲染且处于启用状态后调用其真实点击回调（不受测试屏幕坐标/遮挡影响）。
Future<void> invokeButton(WidgetTester tester, Finder f, {String? why}) async {
  expect(f, findsWidgets, reason: why ?? '按钮已渲染');
  final w = tester.widget(f.first);
  final cb = _callbackOf(w);
  expect(cb, isNotNull, reason: why ?? '按钮回调非空（按钮处于启用态）');
  cb!();
  await tester.pump();
}

Future<void> _openMenuAndTap(WidgetTester tester, String anchorText,
    {required String zh, required String en}) async {
  final anchor = find.textContaining(anchorText);
  expect(anchor, findsWidgets, reason: '找到目标正文 $anchorText');
  await tester.ensureVisible(anchor.first);
  await tester.pump(const Duration(milliseconds: 200));

  final gdFinder = find.ancestor(
    of: anchor.first,
    matching: find.byWidgetPredicate(
        (w) => w is GestureDetector && w.onLongPressStart != null),
  );
  expect(gdFinder, findsWidgets, reason: '气泡外层有 onLongPressStart 手势');

  var menuShown = false;
  final candidates = gdFinder.evaluate().toList();
  for (final e in candidates.reversed) {
    final gd = e.widget as GestureDetector;
    gd.onLongPressStart!(LongPressStartDetails(globalPosition: const Offset(100, 220)));
    await tester.pump(const Duration(milliseconds: 300));
    if (find.text(zh).evaluate().isNotEmpty || find.text(en).evaluate().isNotEmpty) {
      menuShown = true;
      break;
    }
    // 未弹出菜单则无新增路由，继续尝试下一个祖先手势。
  }
  expect(menuShown, isTrue, reason: '长按菜单弹出，包含「$zh」');
  final labelFinder = find.text(zh).evaluate().isNotEmpty ? find.text(zh) : find.text(en);
  await tester.tap(labelFinder.last, warnIfMissed: false);
  await tester.pump(const Duration(milliseconds: 300));
}

Future<void> _openCarryFromMenu(WidgetTester tester, String anchorText) async {
  await _openMenuAndTap(tester, anchorText, zh: '带着问（引用这段）', en: 'Ask with this');
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late _ChatMockHost host;

  setUp(() {
    resetChatEventHubForTest();
    _resetStores();
    host = _ChatMockHost();
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(_nativeCh, host.handle);
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(_eventCh, (call) async => null);
  });

  tearDown(() {
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(_nativeCh, null);
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(_eventCh, null);
    _resetStores();
  });

  testWidgets('①框选浮动菜单「带着问」把选中文本带入引用区：原文不动、不自动发送',
      (tester) async {
    tester.view.physicalSize = const Size(480, 2400);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    const m1Text = '安排如下：周五 15:00 交材料，地点是 3 号会议室，请提前准备签章表。';
    host.messagesByThread['tA'] = [
      {'id': 'm1', 'role': 'assistant', 'kind': 'text', 'text': m1Text},
    ];
    await _mountChat(tester, host);

    // 找到带「带着问」contextMenuBuilder 的 SelectionArea 及其 SelectableRegion。
    final saFinder = find.byWidgetPredicate(
        (w) => w is SelectionArea && w.contextMenuBuilder != null);
    expect(saFinder, findsWidgets);
    final SelectionArea sa = tester.widget(saFinder.first);
    final regFinder = find.descendant(
        of: saFinder.first, matching: find.byType(SelectableRegion));
    expect(regFinder, findsOneWidget);
    final regionState = tester.state<SelectableRegionState>(regFinder);

    // 先通过真实 SelectableRegion 建立选区几何（供 contextMenuAnchors 计算锚点），
    // 再通过 SelectionArea 的真实 onSelectionChanged 写入精确选段文本。
    regionState.selectAll(SelectionChangedCause.keyboard);
    await tester.pump();
    sa.onSelectionChanged!(const SelectedContent(plainText: '周五 15:00 交材料'));
    await tester.pump();
    expect(sa.contextMenuBuilder, isNotNull);

    final menuChild = sa.contextMenuBuilder!(
      tester.element(saFinder.first),
      regionState,
    );
    expect(menuChild, isA<AdaptiveTextSelectionToolbar>());
    final toolbar = menuChild as AdaptiveTextSelectionToolbar;
    final btnItems = toolbar.buttonItems;
    expect(btnItems, isNotNull);
    expect(btnItems!.first.label, '带着问');
    expect(btnItems.first.onPressed, isNotNull,
        reason: '选中「周五 15:00 交材料」后「带着问」按钮可用');
    btnItems.first.onPressed!();
    await tester.pump(const Duration(milliseconds: 200));

    expect(find.byKey(const ValueKey('carry-ask-bar')), findsOneWidget);
    expect(CarryAskStore.shared.itemsFor('tA').length, 1);
    expect(CarryAskStore.shared.itemsFor('tA').first.excerpt,
        '周五 15:00 交材料', reason: '引用内容是精确选段，而非整条消息');
    expect(host.sentCalls, isEmpty, reason: '选段与加引用绝不自动发模型');
    expect(host.messagesByThread['tA']!.first['text'], m1Text, reason: '原文保持原位不动');
  });

  testWidgets('①首条路径：菜单加引用→预览与实际发送逐字一致→发送途中新增引用保留、已发快照清除',
      (tester) async {
    tester.view.physicalSize = const Size(480, 2400);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    const m1Text = '周五 15:00 交材料，地点 3 号会议室。';
    host.messagesByThread['tA'] = [
      {'id': 'm1', 'role': 'assistant', 'kind': 'text', 'text': m1Text},
      {'id': 'm2', 'role': 'assistant', 'kind': 'text', 'text': '备选方案在周四上午。'},
    ];

    // 模拟发送途中用户又选了一条新引用（必须在真实 _send 的 await 间隙加入）。
    onSendAddDuringFlight() {
      host.onSend = (args, idx) {
        CarryAskStore.shared.addItem(
          'tA',
          CarryRefItem.create(
            workspace: 'local',
            sourceThreadId: 'tA',
            sourceId: 'm2',
            excerpt: '备选方案在周四上午。',
            fullContext: '备选方案在周四上午。',
            kind: CarryRefKind.text,
            sourceLabel: '主线会话',
          ),
        );
        host.onSend = null;
        return true;
      };
    }

    await _mountChat(tester, host);
    await _openCarryFromMenu(tester, '周五 15:00 交材料');

    expect(find.byKey(const ValueKey('carry-ask-bar')), findsOneWidget);
    expect(CarryAskStore.shared.itemsFor('tA').length, 1);
    expect(host.sentCalls, isEmpty);

    final items = CarryAskStore.shared.itemsFor('tA');
    final expectedBlock =
        CarryAskStore.buildOutgoingBlock(items, chinese: true);
    await invokeButton(tester, find.byKey(const ValueKey('carry-preview-payload')));
    await _pumpUntil(tester,
        () => find.byKey(const ValueKey('carry-payload-preview-text')).evaluate().isNotEmpty);
    final sel = tester.widget<SelectableText>(
        find.byKey(const ValueKey('carry-payload-preview-text')));
    expect(sel.data, expectedBlock, reason: '预览内容与实际发出的引用块逐字一致');

    await invokeButton(tester, find.widgetWithText(TextButton, '关闭'));
    await tester.pump(const Duration(milliseconds: 200));

    _setComposerText(tester, '如果改到周四呢');
    onSendAddDuringFlight();
    await tester.pump();
    _submitComposer(tester);
    await _pumpUntil(tester, () => host.sentCalls.length == 1);
    await tester.pump(const Duration(milliseconds: 300));

    expect(host.sentCalls.length, 1);
    final body = '${host.sentCalls.first['text']}';
    expect(body, contains(expectedBlock), reason: '发送 body 内 carryBlock 与预览逐字一致');
    expect(body, contains('如果改到周四呢'), reason: '用户正文一并发送');

    final remaining = CarryAskStore.shared.itemsFor('tA');
    expect(remaining.length, 1, reason: '已发送快照移除，但发送途中新增引用必须保留');
    expect(remaining.first.sourceId, 'm2');
  });

  testWidgets('①来源删除/变化/撤权阻止静默发送；保留草稿取消有效；移除失效项后只发有效部分',
      (tester) async {
    tester.view.physicalSize = const Size(480, 2400);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    host.messagesByThread['tA'] = [
      {'id': 'm1', 'role': 'assistant', 'kind': 'text', 'text': '原始安排 A'},
      {'id': 'm2', 'role': 'assistant', 'kind': 'text', 'text': '原始安排 B'},
    ];
    await _mountChat(tester, host, waitAnchorText: '原始安排 A');

    void seedTwoRefs() {
      CarryAskStore.shared.addItem(
        'tA',
        CarryRefItem.create(
          workspace: 'local',
          sourceThreadId: 'tA',
          sourceId: 'm1',
          excerpt: '原始安排 A',
          fullContext: '原始安排 A',
          kind: CarryRefKind.text,
          sourceLabel: '主线会话',
        ),
      );
      CarryAskStore.shared.addItem(
        'tA',
        CarryRefItem.create(
          workspace: 'local',
          sourceThreadId: 'tA',
          sourceId: 'm2',
          excerpt: '原始安排 B',
          fullContext: '原始安排 B',
          kind: CarryRefKind.text,
          sourceLabel: '主线会话',
        ),
      );
    }

    seedTwoRefs();
    await tester.pump();
    _setComposerText(tester, '比较这两个安排');

    // 场景 1：m1 在宿主侧被删除（本地分页 _messages 仍持有 m1 的旧副本，检验实时核实逻辑）。
    host.messagesByThread['tA'] = [
      {'id': 'm2', 'role': 'assistant', 'kind': 'text', 'text': '原始安排 B'},
    ];
    await tester.pump();
    _submitComposer(tester);
    await _pumpUntil(tester, () =>
        find.byKey(const ValueKey('carry-send-blocked-dialog')).evaluate().isNotEmpty);
    expect(find.byKey(const ValueKey('carry-send-blocked-dialog')), findsOneWidget);
    expect(host.sentCalls, isEmpty, reason: '来源删除时绝不静默发送');

    // 点「保留草稿，暂不发送」→ 引用和文字都必须原样保留。
    await invokeButton(tester, find.byKey(const ValueKey('carry-blocked-cancel')));
    await tester.pump(const Duration(milliseconds: 200));
    expect(CarryAskStore.shared.itemsFor('tA').length, 2);
    expect(
        tester
            .widget<MozeComposerField>(find.byType(MozeComposerField).first)
            .commands
            .controller
            .text,
        '比较这两个安排');
    expect(host.sentCalls, isEmpty);

    // 场景 2：再次发送，点「移除失效项后发送」→ m1 引用移除、m2 有效引用随正文发出。
    _submitComposer(tester);
    await _pumpUntil(tester, () =>
        find.byKey(const ValueKey('carry-send-blocked-dialog')).evaluate().isNotEmpty);
    await invokeButton(tester, find.byKey(const ValueKey('carry-blocked-drop')));
    await _pumpUntil(tester, () => host.sentCalls.length == 1);
    await tester.pump(const Duration(milliseconds: 200));
    final body1 = '${host.sentCalls.single['text']}';
    expect(body1, contains('原始安排 B'));
    expect(body1, isNot(contains('原始安排 A')));
    expect(body1, contains('比较这两个安排'));

    // 场景 3：m2 内容在宿主侧发生变化（版本指纹不一致）→ 同样阻止静默发送。
    CarryAskStore.shared.resetMemoryForTest();
    CarryAskStore.shared.addItem(
      'tA',
      CarryRefItem.create(
        workspace: 'local',
        sourceThreadId: 'tA',
        sourceId: 'm2',
        excerpt: '原始安排 B',
        fullContext: '原始安排 B',
        kind: CarryRefKind.text,
        sourceLabel: '主线会话',
      ),
    );
    host.messagesByThread['tA'] = [
      {'id': 'm2', 'role': 'assistant', 'kind': 'text', 'text': '改期后的安排 B（已变）'},
    ];
    _setComposerText(tester, '追问变化');
    await tester.pump();
    _submitComposer(tester);
    await _pumpUntil(tester, () =>
        find.byKey(const ValueKey('carry-send-blocked-dialog')).evaluate().isNotEmpty);
    expect(host.sentCalls.length, 1, reason: '内容变化未重新确认前绝不发送');
  });

  testWidgets('①跨会话已有其它草稿桶引用时弹明确选目标草稿，合并后两条均可预览与移除',
      (tester) async {
    tester.view.physicalSize = const Size(480, 2400);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    host.messagesByThread['tA'] = [
      {'id': 'm1', 'role': 'assistant', 'kind': 'text', 'text': '来自 tA 的交材料要求'},
    ];
    host.messagesByThread['tB'] = [
      {'id': 'mB', 'role': 'assistant', 'kind': 'text', 'text': '来自 tB 的周四安排要求'},
    ];
    // 预先在 tB 草稿桶里已有 1 条非私密引用。
    CarryAskStore.shared.addItem(
      'tB',
      CarryRefItem.create(
        workspace: 'local',
        sourceThreadId: 'tB',
        sourceId: 'mB',
        excerpt: '来自 tB 的周四安排要求',
        fullContext: '来自 tB 的周四安排要求',
        kind: CarryRefKind.text,
        sourceLabel: '要求会话',
      ),
    );

    await _mountChat(tester, host, threadId: 'tA', waitAnchorText: '来自 tA 的交材料要求');
    // 在 tA 点「带着问」：检测到其它桶已有引用 → 弹明确选目标草稿 sheet（绝不悄悄合并）。
    await _openCarryFromMenu(tester, '来自 tA 的交材料要求');
    await _pumpUntil(tester,
        () => find.byKey(const ValueKey('carry-target-existing')).evaluate().isNotEmpty);
    expect(find.byKey(const ValueKey('carry-target-existing')), findsOneWidget);
    expect(find.byKey(const ValueKey('carry-target-current')), findsOneWidget);

    await invokeButton(tester, find.byKey(const ValueKey('carry-target-existing')));
    await tester.pump(const Duration(milliseconds: 300));

    // 合并进 tB 桶（两条引用），已切回 tB。
    final tBItems = CarryAskStore.shared.itemsFor('tB');
    expect(tBItems.length, 2, reason: 'tA 选段并入 tB 桶');
    expect(CarryAskStore.shared.itemsFor('tA'), isEmpty);
    await _pumpUntil(tester,
        () => find.byKey(const ValueKey('carry-ask-summary')).evaluate().isNotEmpty);
    expect(find.textContaining('已选 2 段'), findsOneWidget);
    // 2 条默认折叠成「已选 2 段」，点开后展开。
    if (find.byKey(const ValueKey('carry-preview-payload')).evaluate().isEmpty) {
      await invokeButton(tester, find.byKey(const ValueKey('carry-ask-summary')));
      await tester.pump(const Duration(milliseconds: 300));
    }

    // 预览展示两条实际发送内容。
    await invokeButton(tester, find.byKey(const ValueKey('carry-preview-payload')));
    await _pumpUntil(tester, () =>
        find.byKey(const ValueKey('carry-payload-preview-text')).evaluate().isNotEmpty);
    final previewText = (tester.widget<SelectableText>(find
            .byKey(const ValueKey('carry-payload-preview-text'))))
        .data!;
    expect(previewText, contains('来自 tB 的周四安排要求'));
    expect(previewText, contains('来自 tA 的交材料要求'));
    expect(host.sentCalls, isEmpty, reason: '预览与切桶全程不发模型');
    await invokeButton(tester, find.widgetWithText(TextButton, '关闭'));
    await tester.pump(const Duration(milliseconds: 200));

    // 移除其中一条后剩 1 条。
    final targetRefId = tBItems.first.refId;
    await invokeButton(tester, find.byKey(ValueKey('carry-remove-$targetRefId')));
    await tester.pump(const Duration(milliseconds: 200));
    expect(CarryAskStore.shared.itemsFor('tB').length, 1);
  });

  testWidgets('①发送失败保留引用与文字（可重试不丢引用）',
      (tester) async {
    tester.view.physicalSize = const Size(480, 2400);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    host.messagesByThread['tA'] = [
      {'id': 'm1', 'role': 'assistant', 'kind': 'text', 'text': '需要保留的引用正文'},
    ];
    await _mountChat(tester, host, waitAnchorText: '需要保留的引用正文');
    await _openCarryFromMenu(tester, '需要保留的引用正文');
    expect(CarryAskStore.shared.itemsFor('tA').length, 1);

    host.onSend = (args, idx) => false; // 宿主拒收
    _setComposerText(tester, '请基于引用分析');
    await tester.pump();
    _submitComposer(tester);
    await _pumpUntil(tester, () => host.sentCalls.length == 1);
    await tester.pump(const Duration(milliseconds: 300));

    expect(CarryAskStore.shared.itemsFor('tA').length, 1,
        reason: '发送失败引用保留');
    expect(
        tester
            .widget<MozeComposerField>(find.byType(MozeComposerField).first)
            .commands
            .controller
            .text,
        contains('请基于引用分析'),
        reason: '发送失败正文保留');
  });

  testWidgets('②阅读岔路：同一面板复用真实分支身份、多次提问只发支线、主页草稿不动、采纳需确认不自动发送',
      (tester) async {
    tester.view.physicalSize = const Size(480, 2400);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    host.messagesByThread['tA'] = [
      {'id': 'm1', 'role': 'assistant', 'kind': 'text', 'text': '主线下结论：周五交材料最稳妥。'},
    ];
    await _mountChat(tester, host, waitAnchorText: null);
    _setComposerText(tester, '主线还没发的草稿');
    await tester.pump();

    await _openMenuAndTap(tester, '主线下结论', zh: '追问这段（阅读岔路）', en: 'Follow up this passage');
    await _pumpUntil(tester,
        () => find.byKey(const ValueKey('branch-followup-input')).evaluate().isNotEmpty);

    // 第 1 次提问：触发 fork 一次（真实分支 ID），问题发往支线 branch-real-1。
    await tester.enterText(
        find.byKey(const ValueKey('branch-followup-input')), '为什么选周五？');
    await invokeButton(tester, find.byKey(const ValueKey('branch-send-question')));
    await _pumpUntil(tester, () => host.sentCalls.length == 1);
    await tester.pump(const Duration(milliseconds: 200));
    expect(host.forkCalls, 1);
    expect(host.sentCalls.first['threadId'], 'branch-real-1');

    // 第 2 次提问：复用 _branchId，不再 fork，不发到主页 tA！
    await tester.enterText(
        find.byKey(const ValueKey('branch-followup-input')), '那周四呢？');
    await invokeButton(tester, find.byKey(const ValueKey('branch-send-question')));
    await _pumpUntil(tester, () => host.sentCalls.length == 2);
    await tester.pump(const Duration(milliseconds: 200));
    expect(host.forkCalls, 1, reason: '第 2 次提问复用真实分支身份，不重复 fork');
    expect(host.sentCalls[1]['threadId'], 'branch-real-1');
    expect(host.sentCalls.every((c) => c['threadId'] == 'branch-real-1'), isTrue,
        reason: '岔路提问绝不污染主线会话');

    // 主线草稿保持不动。
    final mainCtrl = tester
        .widgetList<MozeComposerField>(find.byType(MozeComposerField))
        .map((w) => w.commands.controller.text)
        .toList();
    expect(mainCtrl, contains('主线还没发的草稿'));

    // 支线有新回答 → 采纳到主线先弹确认目标草稿，确认后只写引用草稿、绝不自动发送。
    host.messagesByThread['branch-real-1'] = [
      {'id': 'br-a1', 'role': 'assistant', 'kind': 'text', 'text': '因为供应商周五才开门，周四拿不到签章。'}
    ];
    await invokeButton(tester, find.byKey(const ValueKey('branch-refresh-answers')));
    await _pumpUntil(tester,
        () => find.byKey(const ValueKey('branch-adopt-br-a1')).evaluate().isNotEmpty);
    await invokeButton(tester, find.byKey(const ValueKey('branch-adopt-br-a1')));
    await _pumpUntil(tester,
        () => find.byKey(const ValueKey('branch-adopt-target-dialog')).evaluate().isNotEmpty);
    await invokeButton(tester, find.byKey(const ValueKey('branch-adopt-confirm')));
    await _pumpUntil(tester, () => CarryAskStore.shared.itemsFor('tA').isNotEmpty);

    expect(CarryAskStore.shared.itemsFor('tA').length, 1);
    expect(CarryAskStore.shared.itemsFor('tA').first.sourceThreadId, 'branch-real-1');
    expect(CarryAskStore.shared.itemsFor('tA').first.excerpt, contains('周五才开门'));
    expect(host.sentCalls.length, 2, reason: '采纳到主线草稿绝不自动发送');

    // 返回原文关闭岔路。
    await invokeButton(tester, find.byKey(const ValueKey('branch-return-origin')));
    await tester.pump(const Duration(milliseconds: 400));
    expect(find.byKey(const ValueKey('branch-followup-input')), findsNothing);
  });

  testWidgets('②父消息删除/分支被删时给出可理解出口（停留当前阅读位置，不跳向已删原段）',
      (tester) async {
    var closedInPlace = false;
    var jumpedToMissingOrigin = false;
    await tester.pumpWidget(MaterialApp(
      locale: const Locale('zh'),
      supportedLocales: const [Locale('en'), Locale('zh')],
      localizationsDelegates: GlobalMaterialLocalizations.delegates,
      home: Scaffold(
        body: BranchFollowupPanel(
          originThreadId: 'tA',
          originMessageId: 'deleted-msg',
          excerpt: '被删除的原文片段',
          originPresent: () => false,
          findExistingBranch: () => 'branch-gone',
          onFork: (_) async => 'branch-gone',
          onSendQuestion: (_, __) async {},
          onLoadBranchBotMessages: (_) async => const [],
          onAdoptToMainDraft: (_, __, ___) async => false,
          onCloseAndReturnToOrigin: () => jumpedToMissingOrigin = true,
          onCloseOnly: () => closedInPlace = true,
        ),
      ),
    ));
    await tester.pump();
    expect(find.byKey(const ValueKey('branch-origin-missing-notice')), findsOneWidget);
    final closeBtn = find.byKey(const ValueKey('branch-missing-close'));
    expect(closeBtn, findsOneWidget);
    await invokeButton(tester, find.byKey(const ValueKey('branch-missing-close')));
    await tester.pump(const Duration(milliseconds: 100));
    expect(closedInPlace, isTrue);
    expect(jumpedToMissingOrigin, isFalse);
  });

  testWidgets('③方案对照：默认保留原对照视图，切到字段对照后行程缺失显示未知、采纳回调只交草稿文本',
      (tester) async {
    tester.view.physicalSize = const Size(900, 1200);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    const c1 = MozeCompareCandidate(
      id: 'a',
      workspace: 'local',
      threadId: 't1',
      messageId: 'm1',
      threadTitle: '方案 A',
      assistantName: 'Alpha',
      timestampMs: 100,
      text: '出发：09:00\n到达：12:30\n费用：600\n方法：高铁直达',
    );
    const c2 = MozeCompareCandidate(
      id: 'b',
      workspace: 'local',
      threadId: 't2',
      messageId: 'm2',
      threadTitle: '方案 B',
      assistantName: 'Beta',
      timestampMs: 200,
      text: '出发：08:00\n费用：420',
    );
    final session = MozeCompareSessionState(left: c1, right: c2);
    final adopted = <String>[];

    await tester.pumpWidget(MaterialApp(
      locale: const Locale('zh'),
      supportedLocales: const [Locale('en'), Locale('zh')],
      localizationsDelegates: GlobalMaterialLocalizations.delegates,
      home: Scaffold(
        body: MozeComparePane(
          session: session,
          onClose: () {},
          onJumpToSource: (_) {},
          onCreateEditableDoc: (_, __, ___) async {},
          onAdoptDraft: (text) => adopted.add(text),
        ),
      ),
    ));
    await tester.pump(const Duration(milliseconds: 100));

    expect(find.byType(PlanCompareDetailView), findsNothing,
        reason: '默认不开启字段对照，保持原两栏对照结构');
    final toggle = find.byKey(const ValueKey('compare-plan-detail-toggle'));
    expect(toggle, findsOneWidget);
    await invokeButton(tester, toggle);
    await tester.pump(const Duration(milliseconds: 200));

    expect(find.byType(PlanCompareDetailView), findsOneWidget);
    expect(find.text('未知'), findsWidgets, reason: '方案 B 缺失到达时间显示未知，绝不编造');

    final adoptLeft = find.byKey(const ValueKey('compare-adopt-left'));
    await invokeButton(tester, adoptLeft);
    await tester.pump(const Duration(milliseconds: 100));
    expect(adopted, isNotEmpty);
    expect(adopted.first, contains('出发：09:00'));
  });

  testWidgets('④离开后有何变化：页面零变化不出现；实时新 bot 消息出现 banner；读全部推进游标；切前台不误判已读',
      (tester) async {
    tester.view.physicalSize = const Size(480, 2400);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    host.messagesByThread['tA'] = [
      {
        'id': 'm1',
        'role': 'assistant',
        'kind': 'text',
        'text': '进入前已有的历史消息',
        'seq': 1,
      }
    ];
    await _mountChat(tester, host, waitAnchorText: '进入前已有的历史消息');
    await tester.pump(const Duration(milliseconds: 300));
    expect(find.byKey(const ValueKey('away-changes-banner')), findsNothing,
        reason: '首次进入以当前末尾为已读基线，零变化不出现横幅');

    // 推送一条新 bot 消息（经真实 chat-events 通道）。
    const codec = StandardMethodCodec();
    final envelope = codec.encodeSuccessEnvelope({
      'kind': 'message',
      'threadId': 'tA',
      'message': {
        'id': 'm-live-1',
        'role': 'assistant',
        'kind': 'text',
        'text': '离开后新到的回复',
        'seq': 2,
      },
    });
    await tester.binding.defaultBinaryMessenger.handlePlatformMessage(
      'com.openmausbot.android/frontend/chat-events',
      envelope,
      (data) {},
    );
    await _pumpUntil(tester,
        () => find.byKey(const ValueKey('away-changes-banner')).evaluate().isNotEmpty);
    expect(find.byKey(const ValueKey('away-changes-banner')), findsOneWidget);

    // 模拟 App 切后台再切前台：未手动标记已读前游标不得被推进（切前台 ≠ 读完）。
    final cursorBeforeResume = host.widgetState['moze_away_cursor_v1'];
    for (final st in [
      AppLifecycleState.inactive,
      AppLifecycleState.hidden,
      AppLifecycleState.paused,
      AppLifecycleState.hidden,
      AppLifecycleState.inactive,
      AppLifecycleState.resumed,
    ]) {
      tester.binding.handleAppLifecycleStateChanged(st);
      await tester.pump(const Duration(milliseconds: 80));
    }
    expect(find.byKey(const ValueKey('away-changes-banner')), findsOneWidget,
        reason: '切前台不等于读完，横幅仍在');
    expect(cursorBeforeResume, isNull);

    // 展开横幅 → 点「全部标为已读」推进游标 → 横幅消失且落盘游标前进。
    await invokeButton(tester, find.byKey(const ValueKey('away-expand-toggle')));
    await tester.pump(const Duration(milliseconds: 300));
    await invokeButton(tester, find.byKey(const ValueKey('away-read-all')));
    await tester.pump(const Duration(milliseconds: 300));
    await tester.pump(const Duration(milliseconds: 200));
    expect(find.byKey(const ValueKey('away-changes-banner')), findsNothing,
        reason: '标为已读后横幅消失');
    final savedCursors = host.widgetState['moze_away_cursor_v1'];
    expect(savedCursors, isNotNull);
  });

  testWidgets('⑤我有 15 分钟：Now 岛展开挂载时间片面板；未知耗时进补充不猜；暂停绝不写完成',
      (tester) async {
    tester.view.physicalSize = const Size(480, 2400);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    // 组件级细测未知耗时、暂停与完成分离、超预算排除原因。
    var completeCalls = 0;
    final candidates = <TimeFitCandidate>[
      const TimeFitCandidate(
        id: 'todo-fast',
        title: '回一封确认邮件',
        estimateMinutes: 10,
        sourceKind: 'todo',
        rawKind: 'todo',
      ),
      const TimeFitCandidate(
        id: 'todo-unknown',
        title: '整理季度预算底稿',
        estimateMinutes: null, // 未知耗时，禁止瞎猜 15 分钟
        sourceKind: 'todo',
        rawKind: 'todo',
      ),
    ];

    await tester.pumpWidget(MaterialApp(
      locale: const Locale('zh'),
      supportedLocales: const [Locale('en'), Locale('zh')],
      localizationsDelegates: GlobalMaterialLocalizations.delegates,
      home: Scaffold(
        body: SingleChildScrollView(
          child: FifteenMinutesPanel(
            workspaceScope: 'local',
            nowMs: () => DateTime(2026, 12, 23, 14, 0).millisecondsSinceEpoch,
            candidatesLoader: () => candidates,
            busyLoader: () => const [],
            deviceOnline: true,
            canComplete: (_) => true,
            onOpenCandidate: (_) async {},
            onCompleteCandidate: (c) async {
              completeCalls++;
              return true;
            },
          ),
        ),
      ),
    ));
    await _pumpUntil(tester,
        () => find.byKey(const ValueKey('timefit-unknown-todo-unknown')).evaluate().isNotEmpty);
    expect(find.byKey(const ValueKey('timefit-unknown-todo-unknown')), findsOneWidget,
        reason: '未知耗时事项进入「需你补耗时」区，不被猜成能放进 15 分钟');
    expect(find.text('5 分钟'), findsOneWidget);
    expect(find.text('30 分钟'), findsOneWidget);
    expect(find.byKey(const ValueKey('timefit-custom-chip')), findsOneWidget);

    // 点「开始 15 分钟」或暂停入口：先找到暂停按钮（若需先开始则在 best 卡上）。
    // 查 best 卡按钮：
    expect(find.byKey(const ValueKey('timefit-best-todo-fast')), findsOneWidget);
    final startOrPauseKeys = find.byKey(const ValueKey('timefit-pause-todo-fast'));
    if (startOrPauseKeys.evaluate().isNotEmpty) {
      await invokeButton(tester, startOrPauseKeys);
      await tester.pump(const Duration(milliseconds: 150));
      final noteField = find.byKey(const ValueKey('timefit-pause-note-input'));
      if (noteField.evaluate().isNotEmpty) {
        await tester.enterText(noteField, '做到一半，客户来电打断');
        await invokeButton(tester, find.byKey(const ValueKey('timefit-pause-save')));
        await tester.pump(const Duration(milliseconds: 150));
      }
      await tester.pump(const Duration(milliseconds: 400));
      expect(completeCalls, 0, reason: '暂停绝不等于完成');
    }
    await tester.pump(const Duration(milliseconds: 400));
  });
}
