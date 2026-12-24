import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:openmausbot_flutter/main.dart';
import 'package:openmausbot_flutter/features/v081/delta_models_801.dart';
import 'package:openmausbot_flutter/widgets/moze_chat_composer.dart';

const _nativeCh = MethodChannel('com.openmausbot.android/frontend');
const _eventCh = MethodChannel('com.openmausbot.android/frontend/chat-events');

class _AwayMockHost {
  Map<String, List<Map<String, Object?>>> messagesByThread = {};
  Map<String, Map<String, Object?>> widgetState = {};
  int? snapshotLimit;

  Future<Object?> handle(MethodCall call) async {
    final args = call.arguments is Map
        ? Map<String, Object?>.from(call.arguments as Map)
        : <String, Object?>{};
    switch (call.method) {
      case 'getActiveWorkspace':
        return <String, Object?>{'mode': 'local'};
      case 'getChatDraft':
        return '';
      case 'getChatAttachmentsDraft':
        return <Object?>[];
      case 'getChatSnapshot':
        final tid = '${args['threadId'] ?? 'tA'}';
        final all = messagesByThread[tid] ?? <Map<String, Object?>>[];
        final lim = snapshotLimit;
        final rows = lim != null && all.length > lim
            ? all.sublist(all.length - lim)
            : List<Map<String, Object?>>.from(all);
        return <String, Object?>{
          'ownerName': 'Maus',
          'botId': args['botId'] ?? 'local',
          'groupId': '',
          'threadId': tid,
          'threads': [
            {'threadId': 'tA', 'title': '主线会话'},
            {'threadId': 'tB', 'title': '岔路会话'},
          ],
          'messages': rows,
          'showToolCalls': false,
          'busy': false,
          'hasMore': lim != null && all.length > lim,
        };
      case 'loadChatMessages':
        final tid = '${args['threadId'] ?? ''}';
        return <String, Object?>{
          'messages': messagesByThread[tid] ?? <Map<String, Object?>>[],
          'hasMore': false,
        };
      case 'getWidgetState':
        return widgetState['${args['key']}'];
      case 'saveWidgetState':
        final st = args['state'];
        widgetState['${args['key']}'] = st is Map
            ? Map<String, Object?>.from(st)
            : <String, Object?>{};
        return null;
      default:
        return null;
    }
  }
}

Map<String, Object?> _row(String id, String text, int at) =>
    <String, Object?>{
      'id': id,
      'role': 'assistant',
      'kind': 'text',
      'text': text,
      'at': at,
    };

Future<void> _pumpUntil(WidgetTester tester, bool Function() cond,
    {int maxTicks = 120}) async {
  for (var i = 0; i < maxTicks; i++) {
    await tester.pump(const Duration(milliseconds: 50));
    if (cond()) return;
  }
}

Future<void> _mountChat(WidgetTester tester, {String threadId = 'tA'}) async {
  await tester.pumpWidget(MaterialApp(
    debugShowCheckedModeBanner: false,
    locale: const Locale('zh'),
    supportedLocales: const [Locale('en'), Locale('zh')],
    localizationsDelegates: GlobalMaterialLocalizations.delegates,
    theme: ThemeData(platform: TargetPlatform.android),
    home: FlutterChatPage(threadId: threadId, botId: 'local'),
  ));
  await _pumpUntil(
      tester, () => find.byType(MozeComposerField).evaluate().isNotEmpty);
  await tester.pump(const Duration(milliseconds: 300));
}

Future<void> _leaveChat(WidgetTester tester) async {
  await tester.pumpWidget(const MaterialApp(home: SizedBox.shrink()));
  await tester.pump(const Duration(milliseconds: 100));
}

Future<void> _tapKey(WidgetTester tester, ValueKey<String> key) async {
  final f = find.byKey(key);
  expect(f, findsWidgets, reason: '按钮 $key 已渲染');
  final w = tester.widget(f.first);
  final cb = switch (w) {
    TextButton w => w.onPressed,
    InkWell w => w.onTap,
    IconButton w => w.onPressed,
    _ => null,
  };
  expect(cb, isNotNull, reason: '$key 回调可用');
  cb!();
  await tester.pump(const Duration(milliseconds: 100));
}

Future<void> _pushLiveMessage(WidgetTester tester, Map<String, Object?> m) async {
  const codec = StandardMethodCodec();
  final envelope = codec.encodeSuccessEnvelope(
      <String, Object?>{'kind': 'message', 'threadId': 'tA', 'message': m});
  await tester.binding.defaultBinaryMessenger.handlePlatformMessage(
    'com.openmausbot.android/frontend/chat-events',
    envelope,
    (data) {},
  );
  await tester.pump(const Duration(milliseconds: 150));
}

bool _hasBanner() =>
    find.byKey(const ValueKey('away-changes-banner')).evaluate().isNotEmpty;

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late _AwayMockHost host;

  setUp(() {
    resetChatEventHubForTest();
    AwayChangesLedger.shared.resetMemoryForTest();
    host = _AwayMockHost();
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
    AwayChangesLedger.shared.resetMemoryForTest();
  });

  group('AwayChangesLedger 跨重启与窗口裁剪', () {
    test('重启+窗口裁剪后旧消息不复活，只有真实离开期新增被统计，读全后重启仍为零', () async {
      final disk = <String, Map<String, Object?>>{};
      Future<Map<String, Object?>?> rd(String k) async => disk[k];
      Future<void> wr(String k, Map<String, Object?> v) async =>
          disk[k] = Map<String, Object?>.from(v);

      final l1 = AwayChangesLedger(readState: rd, writeState: wr);
      await l1.restore();
      final old = [
        _row('greet', 'Bot 问候语', 1000),
        _row('m2', '旧回复二', 2000),
      ];
      l1.observeAliveBotMessages('t1', old);
      await l1.markReadUpTo('t1', l1.summaryFor('t1', old,
          isFailed: (_) => false, needsDecision: (_) => false, labelOf: (m) => '${m['text']}').maxLiveCursor);

      // 离开期间新增 3 条，但本地分页窗口只露出尾部 4 条（m2 + 3 新）。
      final tail = [
        old[1],
        _row('n1', '新完成一', 3000),
        _row('n2', '新完成二', 4000),
        _row('n3', '新完成三', 5000),
      ];
      final l2 = AwayChangesLedger(readState: rd, writeState: wr);
      await l2.restore();
      l2.observeAliveBotMessages('t1', tail);
      final s1 = l2.summaryFor('t1', tail,
          isFailed: (_) => false, needsDecision: (_) => false, labelOf: (m) => '${m['text']}');
      expect(s1.entries.map((e) => e.messageId), ['n1', 'n2', 'n3'],
          reason: '窗口首行 m2 是已读旧回复，不得因游标缓存被窗口裁剪/重启丢失而计入');

      // 再次重启且分页加载回完整历史（含问候语）。
      final l3 = AwayChangesLedger(readState: rd, writeState: wr);
      await l3.restore();
      final full = [...old, ...tail.skip(1)];
      l3.observeAliveBotMessages('t1', full);
      final s2 = l3.summaryFor('t1', full,
          isFailed: (_) => false, needsDecision: (_) => false, labelOf: (m) => '${m['text']}');
      expect(s2.entries.map((e) => e.messageId), ['n1', 'n2', 'n3'],
          reason: '加载更早历史把问候语带回窗口时也不得误报');

      await l3.markReadUpTo('t1', s2.maxLiveCursor);
      final l4 = AwayChangesLedger(readState: rd, writeState: wr);
      await l4.restore();
      l4.observeAliveBotMessages('t1', full);
      expect(l4.summaryFor('t1', full,
          isFailed: (_) => false, needsDecision: (_) => false, labelOf: (m) => '${m['text']}').isEmpty, isTrue);
    });

    test('反例：未在缓存中的真正新消息与同毫秒到达消息不能因时间水位线被漏报', () async {
      final disk = <String, Map<String, Object?>>{};
      final l1 = AwayChangesLedger(
        readState: (k) async => disk[k],
        writeState: (k, v) async => disk[k] = Map<String, Object?>.from(v),
      );
      await l1.restore();
      final base = [
        _row('a', '旧一', 1000),
        _row('b', '旧二', 2000),
      ];
      l1.observeAliveBotMessages('t1', base);
      final c0 = l1.summaryFor('t1', base,
          isFailed: (_) => false, needsDecision: (_) => false, labelOf: (m) => '${m['text']}');
      await l1.markReadUpTo('t1', c0.maxLiveCursor);

      // 另一台设备/重启后首次见到的旧历史（at 早于水位线）→ 不算新。
      final l2 = AwayChangesLedger(
        readState: (k) async => disk[k],
        writeState: (k, v) async => disk[k] = Map<String, Object?>.from(v),
      );
      await l2.restore();
      final withOlder = [
        _row('older-unseen', '更早未加载过的旧消息', 500),
        ...base,
      ];
      l2.observeAliveBotMessages('t1', withOlder);
      expect(l2.summaryFor('t1', withOlder,
          isFailed: (_) => false, needsDecision: (_) => false, labelOf: (m) => '${m['text']}').isEmpty, isTrue);

      // 与已读水位线同一毫秒到达的新消息（at == 水位线但不在映射里）→ 必须算新。
      final sameMs = [
        ...withOlder,
        _row('same-ms-new', '同毫秒新到回复', 2000),
      ];
      l2.observeAliveBotMessages('t1', sameMs);
      final s = l2.summaryFor('t1', sameMs,
          isFailed: (_) => false, needsDecision: (_) => false, labelOf: (m) => '${m['text']}');
      expect(s.entries.map((e) => e.messageId), ['same-ms-new']);
    });
  });

  testWidgets('ISS-06 真实页面入口：全部已读后跨重启与分页窗口切换，问候语与已读回复不误报',
      (tester) async {
    tester.view.physicalSize = const Size(480, 2400);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    host.messagesByThread['tA'] = [
      _row('m1', 'Hi, 我是验收机器人的问候语', 1000),
      _row('m2', '离开前已读的第二版报价', 2000),
    ];
    await _mountChat(tester);
    await _pushLiveMessage(tester, _row('pre-away', '离开前最后一条已读回复', 2500));
    await _pumpUntil(tester, _hasBanner);
    expect(_hasBanner(), isTrue);

    await _tapKey(tester, const ValueKey('away-expand-toggle'));
    await _tapKey(tester, const ValueKey('away-read-all'));
    await _pumpUntil(tester, () => !_hasBanner());
    expect(_hasBanner(), isFalse);
    expect(host.widgetState['moze_away_cursor_v1'], isNotNull);

    await _leaveChat(tester);
    // 离开期间精确新增 3 条完成回复。
    host.messagesByThread['tA'] = [
      ...host.messagesByThread['tA']!,
      _row('n1', '离开后的新报价 A', 3000),
      _row('n2', '离开后的新报价 B', 4000),
      _row('n3', '离开后的新报价 C', 5000),
    ];

    // 模拟进程重启（清空内存游标，只保留 host.widgetState 落盘数据）+ 窗口只含尾部 4 条。
    AwayChangesLedger.shared.resetMemoryForTest();
    resetChatEventHubForTest();
    host.snapshotLimit = 4;
    await _mountChat(tester);
    await _pumpUntil(tester, _hasBanner);
    expect(find.textContaining('3 项完成'), findsWidgets,
        reason: '窗口含已读的 m2 时也只应统计离开后的 3 条新回复');
    await _tapKey(tester, const ValueKey('away-expand-toggle'));
    expect(find.byKey(const ValueKey('away-entry-n1')), findsOneWidget);
    expect(find.byKey(const ValueKey('away-entry-n2')), findsOneWidget);
    expect(find.byKey(const ValueKey('away-entry-n3')), findsOneWidget);
    expect(find.byKey(const ValueKey('away-entry-m2')), findsNothing);

    // 反例：分页加载回更早历史后，问候语 m1 也不得被算作新变化。
    await _leaveChat(tester);
    AwayChangesLedger.shared.resetMemoryForTest();
    resetChatEventHubForTest();
    host.snapshotLimit = null;
    await _mountChat(tester);
    await _pumpUntil(tester, () => find.textContaining('项完成').evaluate().isNotEmpty);
    expect(find.textContaining('3 项完成'), findsWidgets,
        reason: '完整历史重新加载后仍只显示 3 项新变化');
    await _tapKey(tester, const ValueKey('away-expand-toggle'));
    expect(find.byKey(const ValueKey('away-entry-m1')), findsNothing,
        reason: '问候语绝不能出现在离开后变化里');
    expect(find.byKey(const ValueKey('away-entry-m2')), findsNothing);
    expect(find.byKey(const ValueKey('away-entry-n1')), findsOneWidget);
    expect(find.byKey(const ValueKey('away-entry-n3')), findsOneWidget);
  });

  testWidgets('ISS-07 真实页面入口：同实例经会话菜单普通切回会话完成 _load 后立即刷新横幅',
      (tester) async {
    tester.view.physicalSize = const Size(1000, 2400);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    host.messagesByThread['tA'] = [
      _row('m1', '已有的第一条回复', 1000),
    ];
    host.messagesByThread['tB'] = [
      _row('tb1', '岔路会话已有回复', 1200),
    ];
    await _mountChat(tester);
    await _pushLiveMessage(tester, _row('m2-read', '用户在场时已读的一条', 1500));
    await _pumpUntil(tester, _hasBanner);
    await _tapKey(tester, const ValueKey('away-expand-toggle'));
    await _tapKey(tester, const ValueKey('away-read-all'));
    await _pumpUntil(tester, () => !_hasBanner());
    expect(_hasBanner(), isFalse);

    Future<void> switchViaMenu(String title) async {
      await tester.tap(find.byKey(const ValueKey('chat-toolbar-threads')));
      await tester.pump(const Duration(milliseconds: 400));
      final item = find.text(title);
      expect(item, findsWidgets, reason: '会话菜单项「$title」可见');
      await tester.tap(item.last, warnIfMissed: false);
      await tester.pump(const Duration(milliseconds: 100));
      for (var i = 0; i < 60; i++) {
        await tester.pump(const Duration(milliseconds: 100));
      }
    }

    // 同一 State 经工具栏会话菜单切到 tB。
    await switchViaMenu('岔路会话');
    expect(_hasBanner(), isFalse);

    // 在 tB 期间，tA 在服务端新增了 2 条已完成回复（无 SSE、无切前后台）。
    host.messagesByThread['tA'] = [
      ...host.messagesByThread['tA']!,
      _row('away-a', '离开期间完成的第一项', 2000),
      _row('away-b', '离开期间完成的第二项', 3000),
    ];

    // 同一 State 经同一会话菜单普通切回 tA，只走 _switchThread -> _load()。
    await switchViaMenu('主线会话');
    await _pumpUntil(tester, _hasBanner);
    expect(_hasBanner(), isTrue,
        reason: '普通切回会话完成快照加载后应立即出现离开后变化横幅');
    expect(find.textContaining('2 项完成'), findsWidgets);
    await _tapKey(tester, const ValueKey('away-expand-toggle'));
    expect(find.byKey(const ValueKey('away-entry-away-a')), findsOneWidget);
    expect(find.byKey(const ValueKey('away-entry-away-b')), findsOneWidget);
    expect(find.byKey(const ValueKey('away-entry-m1')), findsNothing);
    expect(find.byKey(const ValueKey('away-entry-m2-read')), findsNothing);
  });
}
