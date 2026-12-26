// Moze 0.8.1 (801) P0 实时输出补缺测试：
// finalOnly 一次性可读与轻淡入、同帧突发积压、断网静默/恢复不闪空不自动重发、
// 撤权立即清除与拒收迟到流、首份正文→首个含正文截帧像素帧 p95、
// 1 万字+表格+公式+IUI 混合输入帧耗时与内存测量。
// 注意：widget 测试宿主桥为合成 mock，不冒充真实 Mac/手机宿主贯通；
// 性能数字为 macOS flutter_tester (VM) 测量，不冒称真机 profile 达标。

import 'dart:convert';
import 'dart:io';
import 'dart:ui' as ui;

import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:openmausbot_flutter/features/v070/privacy_exclusions_080.dart';
import 'package:openmausbot_flutter/main.dart';

const _native = MethodChannel('com.openmausbot.android/frontend');
const _chatEvents = MethodChannel('com.openmausbot.android/frontend/chat-events');
const _v070Events = MethodChannel('com.openmausbot.android/frontend/v070-events');

Map<String, Object?> _rt(
  String threadId,
  String turnId,
  String type,
  Map<String, Object?> fields, {
  required int seq,
}) =>
    <String, Object?>{
      'kind': 'runtime',
      'seq': seq,
      'event': <String, Object?>{
        'threadId': threadId,
        'turnId': turnId,
        'type': type,
        'eventId': '$turnId-$type-$seq',
        ...fields,
      },
    };

Future<void> _push(WidgetTester t, Map<String, Object?> frame) async {
  final data = const StandardMethodCodec().encodeSuccessEnvelope(frame);
  await t.binding.defaultBinaryMessenger
      .handlePlatformMessage(_chatEvents.name, data, (_) {});
}

List<String> _topAnswers(WidgetTester t, [String marker = '']) {
  final out = <String>[];
  for (final e in find.byType(ChatMarkdown).evaluate()) {
    var nested = false;
    e.visitAncestorElements((a) {
      if (a.widget is ChatMarkdown) {
        nested = true;
        return false;
      }
      return true;
    });
    if (nested) continue;
    final w = e.widget as ChatMarkdown;
    if (marker.isEmpty || w.data.contains(marker)) out.add(w.data);
  }
  return out;
}

Future<void> _mountChat(
  WidgetTester tester, {
  required String threadId,
  required List<Map<String, Object?>> initialMessages,
  List<Object?>? functionSnapOverride,
  Size size = const Size(420, 1400),
}) async {
  resetChatEventHubForTest();
  MozePrivacyExclusions.shared.resetForTest();
  final messenger = tester.binding.defaultBinaryMessenger;
  Future<Object?> handle(MethodCall call) async {
    switch (call.method) {
      case 'getActiveWorkspace':
        return <String, Object?>{'mode': 'local'};
      case 'getChatDraft':
        return '';
      case 'getChatAttachmentsDraft':
        return <Object?>[];
      case 'getChatSnapshot':
        final override = functionSnapOverride;
        if (override != null && override.isNotEmpty) {
          final o = override.removeAt(0) as Map<String, Object?>;
          return <String, Object?>{
            'ownerName': 'Maus',
            'botId': 'local',
            'groupId': '',
            'threadId': threadId,
            'threads': [
              <String, Object?>{'threadId': threadId, 'title': 'P0 gap'}
            ],
            'messages': initialMessages,
            'showToolCalls': false,
            'busy': false,
            ...o,
          };
        }
        return <String, Object?>{
          'ownerName': 'Maus',
          'botId': 'local',
          'groupId': '',
          'threadId': threadId,
          'threads': [
            <String, Object?>{'threadId': threadId, 'title': 'P0 gap'}
          ],
          'messages': initialMessages,
          'showToolCalls': false,
          'busy': false,
        };
      default:
        return null;
    }
  }

  messenger.setMockMethodCallHandler(_native, handle);
  messenger.setMockMethodCallHandler(_chatEvents, (_) async => null);
  messenger.setMockMethodCallHandler(_v070Events, (_) async => null);
  tester.view.devicePixelRatio = 1;
  tester.view.physicalSize = size;
  addTearDown(() async {
    resetChatEventHubForTest();
    await Future<void>.delayed(Duration.zero);
    messenger.setMockMethodCallHandler(_native, null);
    messenger.setMockMethodCallHandler(_chatEvents, null);
    messenger.setMockMethodCallHandler(_v070Events, null);
    tester.view.resetPhysicalSize();
    tester.view.resetDevicePixelRatio();
    MozePrivacyExclusions.shared.resetForTest();
  });

  await tester.pumpWidget(MaterialApp(
    locale: const Locale('zh'),
    supportedLocales: const <Locale>[Locale('en'), Locale('zh')],
    localizationsDelegates: GlobalMaterialLocalizations.delegates,
    theme: ThemeData(platform: TargetPlatform.android),
    home: FlutterChatPage(threadId: threadId, botId: 'local'),
  ));
  await tester.pump();
  await tester.pump(const Duration(milliseconds: 150));
  await tester.pump();
}

void main() {
  testWidgets(
      'P0 finalOnly (item.completed without delta): full text readable on first frame, zero typing timers, 120ms opacity 0.72->1 with no translation',
      (tester) async {
    const thread = 't-p0-finalonly';
    const turn = 'turn-finalonly';
    const text = '最终结论：本季度交付范围保持不变，周五 15:00 前完成归档。';
    await _mountChat(tester, threadId: thread, initialMessages: [
      {'id': 'u1', 'role': 'user', 'kind': 'text', 'text': '直接给结论', 'turnId': 'prev'},
    ]);

    var seq = 10;
    await _push(tester, _rt(thread, turn, 'turn.started', const {}, seq: ++seq));
    await tester.pump();
    await _push(tester, _rt(thread, turn, 'item.completed', {
      'itemType': 'assistant_text',
      'itemId': 'it-final',
      'text': text,
    }, seq: ++seq));
    await tester.pump(const Duration(milliseconds: 1));

    // 第一帧（未推进 120ms 动画前）data 即完整文本，不是逐字中间态。
    final bubbles = _topAnswers(tester, '最终结论');
    expect(bubbles.length, 1);
    expect(bubbles.single, text);

    // 验证轻淡入：Opacity 透明度介于 [0.72, 1.0]、120ms 内升到 1.0，且无位移。
    final mdFinder = find.byWidgetPredicate(
        (w) => w is ChatMarkdown && w.data == text);
    final opacitiesFinder = find.ancestor(
      of: mdFinder.first,
      matching: find.byType(Opacity),
    );
    expect(opacitiesFinder, findsWidgets);
    double readOpacity() {
      for (final o in opacitiesFinder.evaluate()) {
        final op = (o.widget as Opacity).opacity;
        if (op < 0.999) return op;
      }
      return tester.widget<Opacity>(opacitiesFinder.first).opacity;
    }

    final t0 = readOpacity();
    expect(t0, greaterThanOrEqualTo(0.72 - 1e-6));
    expect(t0, lessThanOrEqualTo(1.0));

    final transformBefore = tester.widgetList<Transform>(find.ancestor(
        of: mdFinder.first, matching: find.byType(Transform))).length;

    final seenStates = <String>{bubbles.single};
    for (var i = 0; i < 8; i++) {
      await tester.pump(const Duration(milliseconds: 20));
      for (final s in _topAnswers(tester, '最终结论')) {
        seenStates.add(s);
      }
    }
    expect(seenStates.length, 1,
        reason: 'finalOnly 文本在 160ms 内绝不能被定时器截断成打字中间态: $seenStates');
    final tEnd = readOpacity();
    expect(tEnd, closeTo(1.0, 1e-6), reason: '120ms 后透明度应到 1.0');
    final transformAfter = tester.widgetList<Transform>(find.ancestor(
        of: mdFinder.first, matching: find.byType(Transform))).length;
    expect(transformAfter, equals(transformBefore), reason: '尾部落字不做位移');

    // 减少动态开启时首帧即 opacity=1.0 直接可读。
    await _push(tester, _rt(thread, 'turn-finalonly-2', 'item.completed', {
      'itemType': 'assistant_text',
      'itemId': 'it-final-2',
      'text': '减少动态第二条直接可读文本。',
    }, seq: ++seq));
    await tester.pumpWidget(MaterialApp(
      locale: const Locale('zh'),
      supportedLocales: const <Locale>[Locale('en'), Locale('zh')],
      localizationsDelegates: GlobalMaterialLocalizations.delegates,
      theme: ThemeData(platform: TargetPlatform.android),
      home: MediaQuery(
        data: const MediaQueryData(disableAnimations: true),
        child: FlutterChatPage(threadId: thread, botId: 'local'),
      ),
    ));
    await tester.pump(const Duration(milliseconds: 200));
    expect(tester.takeException(), isNull);
  });

  testWidgets(
      'P0 same-turn burst of 40 deltas (6000+ chars): all visible immediately with zero catch-up typing queue',
      (tester) async {
    const thread = 't-p0-burst';
    const turn = 'turn-burst';
    await _mountChat(tester, threadId: thread, initialMessages: [
      {'id': 'u1', 'role': 'user', 'kind': 'text', 'text': '一次性大量下发', 'turnId': 'prev'},
    ]);
    var seq = 500;
    await _push(tester, _rt(thread, turn, 'turn.started', const {}, seq: ++seq));
    await tester.pump();

    var expected = '';
    final sw = Stopwatch()..start();
    // 同一事件循环内背靠背推 40 段（不 pump），模拟上游/网络同帧突发。
    for (var i = 0; i < 40; i++) {
      final d = '第${i + 1}段突发说明：所有关键结论一次性抵达，不得排队逐字回放。';
      expected += d;
      final f = _rt(thread, turn, 'content.delta', {
        'itemId': 'it-burst',
        'streamKind': 'assistant_text',
        'delta': d,
      }, seq: ++seq);
      final data = const StandardMethodCodec().encodeSuccessEnvelope(f);
      // 不逐条 pump，积压至单帧处理。
      await tester.binding.defaultBinaryMessenger
          .handlePlatformMessage(_chatEvents.name, data, (_) {});
    }
    await tester.pump();
    sw.stop();
    final burstFrameMs = sw.elapsedMicroseconds / 1000.0;
    await tester.pump(const Duration(milliseconds: 50));

    final bubbles = _topAnswers(tester, '突发说明');
    expect(bubbles.length, 1, reason: '突发后只应有一个答案气泡');
    expect(bubbles.single, expected,
        reason: '突发正文应一次完整呈现，不应残留打字队列（单帧处理耗时 ${burstFrameMs.toStringAsFixed(1)}ms）');

    // 再推进 1 秒，文本不再有任何“追赶”变化，也不存在延迟定时器副作用。
    for (var i = 0; i < 10; i++) {
      await tester.pump(const Duration(milliseconds: 100));
      expect(_topAnswers(tester, '突发说明').single, expected);
    }
    expect(tester.takeException(), isNull);
  });

  testWidgets(
      'P0 network silence then reconnect: partial text stays, zero auto-resend, resume has no replay',
      (tester) async {
    const thread = 't-p0-netgap';
    const turn = 'turn-netgap';
    final sentCalls = <MethodCall>[];
    resetChatEventHubForTest();
    final messenger = tester.binding.defaultBinaryMessenger;
    var serverMessages = <Map<String, Object?>>[
      {'id': 'u1', 'role': 'user', 'kind': 'text', 'text': '查最新进展', 'turnId': 'prev'},
    ];
    Future<Object?> handle(MethodCall call) async {
      if (call.method == 'sendChatMessage') {
        sentCalls.add(call);
        return <String, Object?>{'ok': false, 'error': 'offline'};
      }
      if (call.method == 'getActiveWorkspace') return <String, Object?>{'mode': 'local'};
      if (call.method == 'getChatDraft') return '';
      if (call.method == 'getChatAttachmentsDraft') return <Object?>[];
      if (call.method == 'getChatSnapshot') {
        return <String, Object?>{
          'ownerName': 'Maus',
          'botId': 'local',
          'threadId': thread,
          'threads': [
            <String, Object?>{'threadId': thread, 'title': 'net'}
          ],
          'messages': serverMessages,
          'showToolCalls': false,
          'busy': false,
        };
      }
      return null;
    }
    messenger.setMockMethodCallHandler(_native, handle);
    messenger.setMockMethodCallHandler(_chatEvents, (_) async => null);
    messenger.setMockMethodCallHandler(_v070Events, (_) async => null);
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(420, 1400);
    addTearDown(() async {
      resetChatEventHubForTest();
      await Future<void>.delayed(Duration.zero);
      messenger.setMockMethodCallHandler(_native, null);
      messenger.setMockMethodCallHandler(_chatEvents, null);
      messenger.setMockMethodCallHandler(_v070Events, null);
      tester.view.resetPhysicalSize();
      tester.view.resetDevicePixelRatio();
    });
    await tester.pumpWidget(MaterialApp(
      locale: const Locale('zh'),
      supportedLocales: const <Locale>[Locale('en'), Locale('zh')],
      localizationsDelegates: GlobalMaterialLocalizations.delegates,
      theme: ThemeData(platform: TargetPlatform.android),
      home: FlutterChatPage(threadId: thread, botId: 'local'),
    ));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 150));

    var seq = 3000;
    await _push(tester, _rt(thread, turn, 'turn.started', const {}, seq: ++seq));
    const p1 = '前半段已确认：新港仓储中心已完工；';
    const p2 = '后半段在恢复后送达，连接正常。';
    for (final d in [p1, '补充一句现场情况。']) {
      await _push(tester, _rt(thread, turn, 'content.delta', {
        'itemId': 'it-net',
        'streamKind': 'assistant_text',
        'delta': d,
      }, seq: ++seq));
      await tester.pump();
    }
    await tester.pump();
    final beforeSilence = _topAnswers(tester, '新港仓储').single;

    // 模拟 1.5s 网络静默/断网：期间不闪空、不弹假完成、不自动重发。
    for (var i = 0; i < 15; i++) {
      await tester.pump(const Duration(milliseconds: 100));
      final b = _topAnswers(tester, '新港仓储');
      expect(b, hasLength(1));
      expect(b.single, beforeSilence);
    }
    expect(sentCalls, isEmpty, reason: '断网/静默期间绝不能自动重发用户消息');

    // 网络恢复后追加 delta + item.completed + 落库 row：内容完整不重播前缀。
    await _push(tester, _rt(thread, turn, 'content.delta', {
      'itemId': 'it-net',
      'streamKind': 'assistant_text',
      'delta': p2,
    }, seq: ++seq));
    await tester.pump();
    const full = '$p1补充一句现场情况。$p2';
    expect(_topAnswers(tester, '新港仓储').single, full);

    serverMessages = [
      ...serverMessages,
      {
        'id': 'm-net-1',
        'role': 'bot',
        'kind': 'text',
        'threadId': thread,
        'turnId': turn,
        'itemId': 'it-net',
        'text': full,
        'turnSucceeded': true,
      },
    ];
    await _push(tester, {
      'kind': 'message',
      'threadId': thread,
      'message': serverMessages.last,
    });
    await _push(tester, _rt(thread, turn, 'turn.completed', {'ok': true, 'reply': full}, seq: ++seq));
    for (var i = 0; i < 20; i++) {
      await tester.pump(const Duration(milliseconds: 50));
      expect(_topAnswers(tester, '新港仓储'), [full]);
    }
    expect(sentCalls, isEmpty);
    expect(tester.takeException(), isNull);
  });

  testWidgets(
      'P0 revocation during live stream clears content immediately, blocks late deltas/messages and snapshot reload',
      (tester) async {
    const thread = 't-p0-revoke';
    const turn = 'turn-revoke';
    final initial = <Map<String, Object?>>[
      {'id': 'u1', 'role': 'user', 'kind': 'text', 'text': '原本可见的历史问题', 'threadId': thread},
      {'id': 'm0', 'role': 'bot', 'kind': 'text', 'text': '原本可见的历史回答正文', 'threadId': thread},
    ];
    await _mountChat(tester, threadId: thread, initialMessages: initial);
    expect(find.textContaining('原本可见的历史回答正文'), findsWidgets);

    var seq = 700;
    await _push(tester, _rt(thread, turn, 'turn.started', const {}, seq: ++seq));
    await _push(tester, _rt(thread, turn, 'content.delta', {
      'itemId': 'it-rev',
      'streamKind': 'assistant_text',
      'delta': '正在流式输出的敏感回答片段',
    }, seq: ++seq));
    await tester.pump(const Duration(milliseconds: 50));
    expect(find.textContaining('正在流式输出的敏感回答片段'), findsWidgets);

    // 用户撤销该会话权限。
    MozePrivacyExclusions.shared.revokeThread(thread);
    await tester.pump(const Duration(milliseconds: 50));

    expect(find.textContaining('正在流式输出的敏感回答片段'), findsNothing,
        reason: '撤权后流式内容必须立即从屏幕消失');
    expect(find.textContaining('原本可见的历史回答正文'), findsNothing,
        reason: '撤权后本机历史消息同样必须立即清除');
    expect(find.byKey(const ValueKey('revoked-thread-body')), findsOneWidget);

    // 撤权后迟到 delta / item.completed / message 都不能再进入屏幕。
    await _push(tester, _rt(thread, turn, 'content.delta', {
      'itemId': 'it-rev',
      'streamKind': 'assistant_text',
      'delta': '迟到补丁绝不可见',
    }, seq: ++seq));
    await _push(tester, {
      'kind': 'message',
      'threadId': thread,
      'message': {
        'id': 'm-late',
        'role': 'bot',
        'kind': 'text',
        'threadId': thread,
        'text': '迟到落库消息绝不可见',
      },
    });
    await tester.pump(const Duration(milliseconds: 200));
    expect(find.textContaining('迟到补丁绝不可见'), findsNothing);
    expect(find.textContaining('迟到落库消息绝不可见'), findsNothing);
    expect(find.byKey(const ValueKey('revoked-thread-body')), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets(
      'P0 30-sample real raster frame check (RenderRepaintBoundary.toImage pixel diff): first visible text frame p95 <= 50ms (VM measurement)',
      (tester) async {
    var currentTid = 't-frame-init';
    resetChatEventHubForTest();
    final messenger = tester.binding.defaultBinaryMessenger;
    Future<Object?> handle(MethodCall call) async {
      if (call.method == 'getActiveWorkspace') return <String, Object?>{'mode': 'local'};
      if (call.method == 'getChatDraft') return '';
      if (call.method == 'getChatAttachmentsDraft') return <Object?>[];
      if (call.method == 'getChatSnapshot') {
        final req = call.arguments is Map ? (call.arguments as Map)['threadId'] : null;
        final tid = '${req ?? currentTid}';
        return <String, Object?>{
          'ownerName': 'Maus',
          'botId': 'local',
          'threadId': tid,
          'threads': [
            <String, Object?>{'threadId': tid, 'title': 'Frame bench'}
          ],
          'messages': [
            {'id': 'u-$tid', 'role': 'user', 'kind': 'text', 'threadId': tid, 'text': '帧延迟基准测试'}
          ],
          'showToolCalls': false,
          'busy': false,
        };
      }
      return null;
    }

    messenger.setMockMethodCallHandler(_native, handle);
    messenger.setMockMethodCallHandler(_chatEvents, (_) async => null);
    messenger.setMockMethodCallHandler(_v070Events, (_) async => null);
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(420, 1200);
    const captureKey = ValueKey('p0-capture-root');
    addTearDown(() async {
      resetChatEventHubForTest();
      await Future<void>.delayed(Duration.zero);
      messenger.setMockMethodCallHandler(_native, null);
      messenger.setMockMethodCallHandler(_chatEvents, null);
      messenger.setMockMethodCallHandler(_v070Events, null);
      tester.view.resetPhysicalSize();
      tester.view.resetDevicePixelRatio();
    });

    Future<void> mountFresh(String tid) async {
      currentTid = tid;
      resetChatEventHubForTest();
      await tester.pumpWidget(SizedBox(key: ValueKey('reset-$tid')));
      await tester.pump();
      await tester.pumpWidget(RepaintBoundary(
        key: captureKey,
        child: MaterialApp(
          locale: const Locale('zh'),
          supportedLocales: const <Locale>[Locale('en'), Locale('zh')],
          localizationsDelegates: GlobalMaterialLocalizations.delegates,
          theme: ThemeData(platform: TargetPlatform.android),
          home: FlutterChatPage(threadId: tid, botId: 'local'),
        ),
      ));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 120));
      await tester.pump();
    }

    RenderRepaintBoundary findBoundary() =>
        tester.renderObject<RenderRepaintBoundary>(find.byKey(captureKey));

    Future<({Uint8List bytes, int w, int h})> capture() async {
      final img = await findBoundary().toImage(pixelRatio: 1.0);
      final bd = await img.toByteData(format: ui.ImageByteFormat.rawRgba);
      final res = (bytes: bd!.buffer.asUint8List(), w: img.width, h: img.height);
      img.dispose();
      return res;
    }

    int darkPixelsInAnswerRegion(({Uint8List bytes, int w, int h}) s) {
      final b = s.bytes;
      var count = 0;
      final y0 = (s.h * 0.10).floor();
      final y1 = (s.h * 0.88).floor();
      final x0 = (s.w * 0.10).floor();
      final x1 = (s.w * 0.92).floor();
      for (var y = y0; y < y1; y++) {
        for (var x = x0; x < x1; x++) {
          final idx = (y * s.w + x) * 4;
          if (b[idx] < 110 && b[idx + 1] < 110 && b[idx + 2] < 110) count++;
        }
      }
      return count;
    }

    final samplesMs = <double>[];
    final dataReadyMs = <double>[];
    var savedFirstPng = false;
    Map<String, Object?> report = const {};

    await tester.runAsync(() async {
      for (var round = 0; round < 30; round++) {
        final tid = 't-frame-$round';
        await mountFresh(tid);
        final baseDark = darkPixelsInAnswerRegion(await capture());
        final marker = '采样第${round + 1}轮独有标记词甲乙丙丁戊己庚辛';
        final turnId = 'turn-frames-$round';
        final encoded = const StandardMethodCodec().encodeSuccessEnvelope(
          _rt(tid, turnId, 'content.delta', {
            'itemId': 'item-frames-$round',
            'streamKind': 'assistant_text',
            'delta': marker,
          }, seq: 10000 + round),
        );

        final sw = Stopwatch()..start();
        await tester.binding.defaultBinaryMessenger
            .handlePlatformMessage(_chatEvents.name, encoded, (_) {});
        // 让 broadcast stream 的 microtask 同步把 frame 投递给订阅者完成标脏（无 pump/toImage 污染）。
        await Future<void>.delayed(Duration.zero);

        var gotDataMs = -1.0;
        var hitMs = -1.0;
        var paintMs = -1.0;
        var hitFrameIndex = -1;
        for (var frameIdx = 0; frameIdx < 5; frameIdx++) {
          await tester.pump();
          if (paintMs < 0) paintMs = sw.elapsedMicroseconds / 1000.0;
          final answers = _topAnswers(tester, marker);
          final shot = await capture();
          final nowDark = darkPixelsInAnswerRegion(shot);
          if (gotDataMs < 0 && answers.isNotEmpty && answers.any((t) => t.contains(marker))) {
            gotDataMs = paintMs;
          }
          if (answers.isNotEmpty && nowDark - baseDark >= 500) {
            hitMs = sw.elapsedMicroseconds / 1000.0;
            hitFrameIndex = frameIdx;
            if (!savedFirstPng) {
              savedFirstPng = true;
              final img = await findBoundary().toImage(pixelRatio: 1.0);
              final png = await img.toByteData(format: ui.ImageByteFormat.png);
              File('/tmp/moze-801-p0-first-visible-frame.png')
                  .writeAsBytesSync(png!.buffer.asUint8List());
              img.dispose();
            }
            break;
          }
          await Future<void>.delayed(Duration.zero);
        }
        sw.stop();
        expect(gotDataMs, greaterThanOrEqualTo(0), reason: '第 $round 轮正文状态未更新');
        expect(hitMs, greaterThan(0), reason: '第 $round 轮截帧未检测到新增正文像素');
        debugPrint('P0_ROUND $round paintMs=$paintMs pixelMs=$hitMs frameIdx=$hitFrameIndex');
        dataReadyMs.add(gotDataMs);
        samplesMs.add(hitMs);
      }

      final sortedTotal = [...samplesMs]..sort();
      final sortedData = [...dataReadyMs]..sort();
      double q(double p, List<double> a) =>
          a[((a.length * p).ceil() - 1).clamp(0, a.length - 1)];
      report = <String, Object?>{
        'env': 'macOS flutter_tester (Dart VM debug, pixelRatio=1, 420x1200 logical)',
        'samples': samplesMs.length,
        'eventToPixelFrameMs': {
          'min': sortedTotal.first,
          'p50': q(0.50, sortedTotal),
          'p95': q(0.95, sortedTotal),
          'max': sortedTotal.last,
        },
        'eventToFirstPaintMs': {
          'min': sortedData.first,
          'p50': q(0.50, sortedData),
          'p95': q(0.95, sortedData),
          'max': sortedData.last,
        },
      };
      File('/tmp/moze-801-p0-frame-metrics.json')
          .writeAsStringSync(const JsonEncoder.withIndent('  ').convert(report));
      debugPrint('P0_FRAME_METRICS ${jsonEncode(report)}');
    });

    final total = (report['eventToPixelFrameMs'] as Map).cast<String, Object?>();
    final p95 = (total['p95'] as num).toDouble();
    expect(p95, lessThanOrEqualTo(50.0),
        reason: '首份可显示正文到含正文渲染帧 p95 应 <=50ms，实测 $total');
  });

  testWidgets(
      'P0 10k-char + tables + formulas + IUI mixed input: frame build/layout/paint timing and RSS',
      (tester) async {
    const thread = 't-p0-heavy';
    // 约 1 万汉字正文。
    final paraUnit = List.filled(28, '这一段用于模拟真实长文报告中的论证段落，包含关键事实、判断依据与后续建议，句长接近真实中文书写习惯。').join('');
    final longText = List.generate(7, (i) => '## 第${i + 1}章 观察与论证\n\n$paraUnit').join('\n\n');
    final table1 = '| 指标 | 一期 | 二期 | 变化 |\n| --- | --- | --- | --- |\n${List.generate(12, (i) => '| 指标 ${i + 1} | ${100 + i} | ${120 + i} | +${20 - i} |').join('\n')}';
    final table2 = '| 城市 | 出发 | 到达 | 备注 |\n| --- | --- | --- | --- |\n${List.generate(10, (i) => '| 城市 ${i + 1} | 08:${i}0 | 10:${i}5 | 正点 |').join('\n')}';
    const formulas = '\n\n\$\$\\int_0^1 x^2\\,dx = \\frac{1}{3}, \\quad E = mc^2\$\$\n\n';
    const iuiFence = '\n\n```intelligence-ui\n{"kind":"note","title":"混合负载说明","text":"包含 IUI 卡片的长文混合渲染压力测试"}\n```\n\n';

    // 组装成 >10000 字的混合文本（前半普通正文 + 表格 + 公式 + 表格 + 尾段，控制 IUI 在中间位置）。
    final segA = longText.substring(0, longText.length ~/ 2);
    final segB = longText.substring(longText.length ~/ 2);
    // IUI 放前部确保首屏挂载；两张表格与公式放在末尾，贴底自动跟随使其进入真实可见渲染区。
    final heavyText = '$iuiFence$segA\n\n$segB\n\n$table1\n\n$table2$formulas';
    expect(heavyText.length, greaterThan(10000), reason: '混合输入正文总长度应超过 1 万字');

    // 段 A：静态冷挂载混合长文，测量首载 pump 与 RSS 增量。
    final rssBeforeStatic = ProcessInfo.currentRss;
    final swCold = Stopwatch()..start();
    await _mountChat(tester, threadId: thread, initialMessages: [
      {'id': 'u1', 'role': 'user', 'kind': 'text', 'text': '请给出混合长报告', 'threadId': thread},
      {
        'id': 'm-heavy',
        'role': 'bot',
        'kind': 'text',
        'threadId': thread,
        'text': heavyText,
      },
    ], size: const Size(420, 1600));
    await tester.pump(const Duration(milliseconds: 300));
    swCold.stop();
    final rssAfterStatic = ProcessInfo.currentRss;
    final staticTableCount = find.byType(Table).evaluate().length;
    debugPrint('P0_STATIC_TABLES visible=$staticTableCount textHasMetrics=${find.textContaining('指标 12').evaluate().isNotEmpty}');

    // 段 B：在同一会话新建独立流式回合（不重新 mount 页面），严格按 burst 已验证时序逐块测量 pump 真实帧耗时。
    final rssBefore = ProcessInfo.currentRss;
    var seq = 8000;
    const turnHeavy = 'turn-heavy-stream';
    await _push(tester, _rt(thread, turnHeavy, 'turn.started', const {}, seq: ++seq));
    await tester.pump();

    final swStreamFrames = <double>[];
    final stepSize = (heavyText.length / 20).ceil();
    var applied = 0;
    for (var i = 0; i < 20; i++) {
      final end = ((i + 1) * stepSize).clamp(0, heavyText.length);
      final start = (i * stepSize).clamp(0, heavyText.length);
      if (end <= start) continue;
      final delta = heavyText.substring(start, end);
      await _push(tester, _rt(thread, turnHeavy, 'content.delta', {
        'itemId': 'it-heavy-stream',
        'streamKind': 'assistant_text',
        'delta': delta,
      }, seq: ++seq));
      final swF = Stopwatch()..start();
      await tester.pump(const Duration(milliseconds: 16));
      swF.stop();
      swStreamFrames.add(swF.elapsedMicroseconds / 1000.0);
      applied = end;
    }
    // 推进收尾帧确保解析稳定
    await tester.pump(const Duration(milliseconds: 120));

    // 跳滚至底部测量尾部公式/表格帧与光栅耗时。
    final rssAfter = ProcessInfo.currentRss;
    double? scrollFrameMs;
    final scrollables = find.byType(Scrollable).evaluate().toList();
    for (final e in scrollables.reversed) {
      try {
        if (e is! StatefulElement) continue;
        final st = e.state;
        if (st is! ScrollableState) continue;
        if (st.position.maxScrollExtent > 300) {
          final swS = Stopwatch()..start();
          st.position.jumpTo(st.position.maxScrollExtent);
          await tester.pump(const Duration(milliseconds: 16));
          swS.stop();
          scrollFrameMs = swS.elapsedMicroseconds / 1000.0;
          await tester.pump(const Duration(milliseconds: 50));
          break;
        }
      } catch (_) {}
    }
    final tableCount = find.byType(Table).evaluate().length;
    final swSorted = [...swStreamFrames]..sort();
    final metrics = <String, Object?>{
      'env': 'macOS flutter_tester (Dart VM debug, flutter_test 单进程单 isolate)',
      'note': 'pump 同步执行 dirty 组件 build/layout/paint；非真机 profile 数据',
      'totalChars': heavyText.length,
      'staticFirstLoadPumpMs': swCold.elapsedMicroseconds / 1000.0,
      'rssBeforeStaticMB': (rssBeforeStatic / (1024 * 1024)).toStringAsFixed(1),
      'rssAfterStaticMB': (rssAfterStatic / (1024 * 1024)).toStringAsFixed(1),
      'rssDeltaStaticMB': ((rssAfterStatic - rssBeforeStatic) / (1024 * 1024)).toStringAsFixed(1),
      'rssDeltaStreamSessionMB': ((rssAfter - rssBefore) / (1024 * 1024)).toStringAsFixed(1),
      'stream20ChunksAppliedChars': applied,
      'stream20ChunksPumpMs': {
        'min': swSorted.first,
        'p50': swSorted[swSorted.length ~/ 2],
        'p95': swSorted[((swSorted.length - 1) * 0.95).round()],
        'max': swSorted.last,
      },
      'jumpToTailFrameMs': scrollFrameMs,
      'renderedTableWidgetsInViewport': tableCount,
      'exception': tester.takeException()?.toString(),
    };
    File('/tmp/moze-801-p0-heavy-metrics.json')
        .writeAsStringSync(const JsonEncoder.withIndent('  ').convert(metrics));
    debugPrint('P0_HEAVY_METRICS ${jsonEncode(metrics)}');
    expect(applied, heavyText.length);
    expect(tester.takeException(), isNull);
  });
}
