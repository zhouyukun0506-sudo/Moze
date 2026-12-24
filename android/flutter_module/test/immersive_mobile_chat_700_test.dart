import 'dart:math' as math;

import 'package:fl_clash/ui/icons/icons.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:openmausbot_flutter/app_icon.dart';
import 'package:openmausbot_flutter/chat_composer_layout.dart';
import 'package:openmausbot_flutter/core/moze_bridge.dart';
import 'package:openmausbot_flutter/features/v070/v070.dart';
import 'package:openmausbot_flutter/main.dart'
    show
        FlutterChatPage,
        ThinkingBrainCapsule,
        mozeChatEdgeMistStops,
        resetChatEventHubForTest;
import 'package:openmausbot_flutter/widgets/chat_ui_components.dart';
import 'package:openmausbot_flutter/widgets/moze_chat_composer.dart';
import 'package:openmausbot_flutter/widgets/moze_theme.dart';
import 'package:openmausbot_flutter/widgets/thought_clouds.dart';

class _ImmersiveChatHarness {
  _ImmersiveChatHarness({
    required this.threadId,
    required this.messages,
    this.busy = false,
  });

  final String threadId;
  List<Map<String, Object?>> messages;
  bool busy;
  String initialDraft = '';
  List<Map<String, Object?>> initialAttachments = <Map<String, Object?>>[];
  int cancelCalls = 0;

  static const _events =
      MethodChannel('com.openmausbot.android/frontend/chat-events');
  static const _v070Events =
      MethodChannel('com.openmausbot.android/frontend/v070-events');

  Future<Object?> _handle(MethodCall call) async {
    final args = (call.arguments as Map?)?.cast<String, Object?>() ?? const {};
    switch (call.method) {
      case 'getActiveWorkspace':
        return {'mode': 'local'};
      case 'getChatSnapshot':
        return {
          'threadId': threadId,
          'botId': 'b1',
          'ownerName': '个人助理',
          'model': '默认模型',
          'threads': [
            {'threadId': threadId, 'title': '沉浸阅读测试'},
          ],
          'messages': messages,
          'busy': busy,
          if (busy) 'phase': 'responding',
          if (busy) 'activeTurn': {'phase': 'responding', 'startedAt': 1000},
        };
      case 'getChatDraft':
        return initialDraft;
      case 'saveChatDraft':
        initialDraft = '${args['text'] ?? ''}';
        return null;
      case 'getChatAttachmentsDraft':
        return List<Map<String, Object?>>.from(initialAttachments);
      case 'saveChatAttachmentsDraft':
        initialAttachments = [
          for (final item in (args['attachments'] as List? ?? const []))
            Map<String, Object?>.from(item as Map),
        ];
        return null;
      case 'getAllFilesAccess':
        return true;
      case 'pickChatAttachments':
        return [
          {
            'id': 'att_1',
            'kind': 'file',
            'name': '报价单.pdf',
            'mime': 'application/pdf',
            'sizeBytes': 2048,
            'sourceUri': 'content://mock/quote.pdf',
            'text': '报价单摘要：周三提交终版',
          },
        ];
      case 'getDeliveryOutbox':
      case 'listThreadDeliveryEntries':
        return <Object?>[];
      case 'setMessageActionState':
        return null;
      case 'cancelRun':
      case 'stopChat':
        cancelCalls++;
        busy = false;
        return {'cancelled': true};
      case 'analyzeV070Content':
        return {
          'kind': 'text',
          'name': '${args['name'] ?? '报价单.pdf'}',
          'text': '周三下午两点评审报价单。',
          'truncated': false,
        };
      default:
        return null;
    }
  }

  Future<void> open(
    WidgetTester t, {
    double width = 390,
    double height = 844,
    Brightness brightness = Brightness.light,
    bool amoled = false,
    double textScale = 1.0,
    bool disableAnimations = false,
    Locale locale = const Locale('zh'),
  }) async {
    final messenger = t.binding.defaultBinaryMessenger;
    messenger.setMockMethodCallHandler(mozeFrontendChannel, _handle);
    messenger.setMockMethodCallHandler(_events, (_) async => null);
    messenger.setMockMethodCallHandler(_v070Events, (_) async => null);
    t.view.devicePixelRatio = 1;
    t.view.physicalSize = Size(width, height);
    addTearDown(() {
      messenger.setMockMethodCallHandler(mozeFrontendChannel, null);
      messenger.setMockMethodCallHandler(_events, null);
      messenger.setMockMethodCallHandler(_v070Events, null);
      t.view.resetPhysicalSize();
      t.view.resetDevicePixelRatio();
    });
    await t.pumpWidget(
      MaterialApp(
        debugShowCheckedModeBanner: false,
        locale: locale,
        supportedLocales: const [Locale('en'), Locale('zh')],
        localizationsDelegates: GlobalMaterialLocalizations.delegates,
        theme: buildMozeTheme(brightness, amoled: amoled)
            .copyWith(platform: TargetPlatform.android),
        builder: (context, child) => MediaQuery(
          data: MediaQuery.of(context).copyWith(
            textScaler: TextScaler.linear(textScale),
            disableAnimations: disableAnimations,
          ),
          child: child!,
        ),
        home: FlutterChatPage(botId: 'b1', threadId: threadId),
      ),
    );
    await t.pump();
    await t.pump(const Duration(milliseconds: 400));
    await t.pump();
  }

  Future<void> emitChatEvent(
    WidgetTester t, {
    required String type,
    String? delta,
    String? eventId,
    String streamKind = 'assistant_text',
  }) async {
    final data = const StandardMethodCodec().encodeSuccessEnvelope({
      'kind': 'runtime',
      'event': {
        if (eventId != null) 'eventId': eventId,
        'type': type,
        'threadId': threadId,
        if (delta != null) ...{
          'streamKind': streamKind,
          'delta': delta,
        },
      },
    });
    await t.binding.defaultBinaryMessenger
        .handlePlatformMessage(_events.name, data, (_) {});
    await t.pump();
    await t.pump(const Duration(milliseconds: 60));
    await t.pump();
  }

  Future<void> close(WidgetTester t) async {
    await t.pumpWidget(const SizedBox());
    await t.pump(const Duration(seconds: 3));
  }
}

List<Map<String, Object?>> _sampleThread(int count, {String prefix = 'Row'}) {
  final out = <Map<String, Object?>>[];
  final now = 1760000000000;
  for (var i = 0; i < count; i++) {
    final userTurn = i.isEven;
    out.add({
      'id': userTurn ? 'u_$i' : 'a_$i',
      'role': userTurn ? 'user' : 'assistant',
      'text': userTurn
          ? '$prefix $i：请问会议和出差安排进展如何？'
          : '$prefix $i：\n第一段说明具体行程节点，包含火车车次、到达时间与会前资料准备清单。\n\n第二段确认餐饮、发票和会后纪要安排，方便回看整段对话。',
      'createdAt': now + i * 60000,
    });
  }
  return out;
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  Future<void> clearIntakes() async {
    final controller = MozeV070IntakeController.shared;
    for (final intake in List<MozeV070Intake>.from(controller.intakes)) {
      await controller.dismiss(intake.eventId);
    }
  }

  setUp(() async {
    await clearIntakes();
    MozeAssistant700Store.shared.resetForTest();
    MozeV070CalendarService.shared.resetForTest();
    MozeV070IslandCoordinator.shared.resetForTest();
    MozeV070VoiceService.shared.clearCandidate();
  });

  tearDown(() async {
    await clearIntakes();
    MozeAssistant700Store.shared.resetForTest();
    MozeV070CalendarService.shared.resetForTest();
    MozeV070IslandCoordinator.shared.resetForTest();
    MozeV070VoiceService.shared.clearCandidate();
    await MozeV070Native.disposeForTest();
  });

  testWidgets(
      'floating chrome replaces AppBar, scroll collapses with hysteresis & reading lock, and tap/bottom restore editor',
      (t) async {
    final h = _ImmersiveChatHarness(
      threadId: 'imm_collapse',
      messages: _sampleThread(18),
    );
    await h.open(t);

    void expectScrollToBottomVisible(bool expected) {
      final finder = find.byKey(const ValueKey('chat-scroll-to-bottom'));
      expect(finder, findsOneWidget);
      expect(t.widget<ChatScrollToBottomButton>(finder).visible, expected);
      expect(finder.hitTestable(), expected ? findsOneWidget : findsNothing);
    }

    expect(find.byType(AppBar), findsNothing);
    expect(find.byKey(const ValueKey('chat-mobile-back')), findsOneWidget);
    expect(find.byKey(const ValueKey('chat-transcript-model')), findsOneWidget);
    expect(find.byKey(const ValueKey('chat-live-status-pill')), findsNothing);
    expect(find.byKey(const ValueKey('chat-collapsed-composer-pill')),
        findsNothing);
    expectScrollToBottomVisible(false);

    final fieldFinder = find.byType(TextField).last;
    final initialField = t.widget<TextField>(fieldFinder);
    final initialEditable = t.state<EditableTextState>(find.byType(EditableText).last);

    final listFinder = find.byKey(const ValueKey('transcript:imm_collapse'));
    final scroll = t.widget<ListView>(listFinder).controller!;
    expect(scroll.position.maxScrollExtent, greaterThan(120));

    // Scroll into history past collapse threshold (64dp) -> collapses cleanly.
    scroll.jumpTo(120);
    await t.pump();
    await t.pump(const Duration(milliseconds: 260));
    expect(find.byKey(const ValueKey('chat-collapsed-composer-pill')),
        findsOneWidget);
    expectScrollToBottomVisible(true);
    expect(identical(t.widget<TextField>(fieldFinder), initialField), isTrue);
    expect(
      identical(t.state<EditableTextState>(find.byType(EditableText).last),
          initialEditable),
      isTrue,
    );

    // Capsule + scroll-to-bottom sit cleanly in bottom band and do not overlap scrolled transcript content.
    final pillRect =
        t.getRect(find.byKey(const ValueKey('chat-collapsed-composer-pill')));
    final toBottomRect =
        t.getRect(find.byKey(const ValueKey('chat-scroll-to-bottom')));
    expect(pillRect.top, greaterThan(720));
    expect(toBottomRect.top, greaterThan(720));
    expect((pillRect.center.dx - 195).abs(), lessThan(24));

    // Hysteresis zone (24..64dp): stays collapsed at 40dp, expands below 24dp, stays expanded at 45dp.
    scroll.jumpTo(40);
    await t.pump();
    await t.pump(const Duration(milliseconds: 220));
    expect(find.byKey(const ValueKey('chat-collapsed-composer-pill')),
        findsOneWidget);

    scroll.jumpTo(10);
    await t.pump();
    await t.pump(const Duration(milliseconds: 220));
    expect(find.byKey(const ValueKey('chat-collapsed-composer-pill')),
        findsNothing);

    scroll.jumpTo(45);
    await t.pump();
    await t.pump(const Duration(milliseconds: 220));
    expect(find.byKey(const ValueKey('chat-collapsed-composer-pill')),
        findsNothing);

    // Scroll deeper into history, then tap collapsed capsule -> expands + focuses without losing reading offset.
    scroll.jumpTo(260);
    await t.pump();
    await t.pump(const Duration(milliseconds: 260));
    expect(find.byKey(const ValueKey('chat-collapsed-composer-pill')),
        findsOneWidget);

    final anchor = find.textContaining('Row 14').first;
    final anchorTopBefore = t.getRect(anchor).top;
    expect(anchorTopBefore, lessThan(pillRect.top));

    await t.tap(find.byKey(const ValueKey('chat-collapsed-composer-pill')));
    await t.pump();
    await t.pump(const Duration(milliseconds: 260));
    expect(find.byKey(const ValueKey('chat-collapsed-composer-pill')),
        findsNothing);
    expect(scroll.offset, greaterThan(200));
    expect(t.getRect(anchor).top, closeTo(anchorTopBefore, 2.0));
    expect(t.widget<EditableText>(find.byType(EditableText).last).focusNode.hasFocus,
        isTrue);
    expect(identical(t.widget<TextField>(fieldFinder), initialField), isTrue);

    // Unfocus and nudge scroll so composer collapses again, then tap Scroll-to-bottom -> jumps to 0 & restores editor.
    FocusManager.instance.primaryFocus?.unfocus();
    await t.pump();
    scroll.jumpTo(262);
    await t.pump();
    await t.pump(const Duration(milliseconds: 260));
    expect(find.byKey(const ValueKey('chat-scroll-to-bottom')), findsOneWidget);

    await t.tap(find.byKey(const ValueKey('chat-scroll-to-bottom')));
    await t.pumpAndSettle();
    expect(scroll.offset, closeTo(0, 1.5));
    expect(find.byKey(const ValueKey('chat-collapsed-composer-pill')),
        findsNothing);
    expectScrollToBottomVisible(false);
    expect(t.takeException(), isNull);
    await h.close(t);
  });

  testWidgets(
      'streaming deltas while reading history do not pull back and respect reduced motion',
      (t) async {
    final h = _ImmersiveChatHarness(
      threadId: 'imm_stream',
      busy: true,
      messages: _sampleThread(20, prefix: 'Item'),
    );
    await h.open(t, disableAnimations: true);

    final scroll =
        t.widget<ListView>(find.byKey(const ValueKey('transcript:imm_stream')))
            .controller!;
    scroll.jumpTo(260);
    await t.pump();

    expect(find.byKey(const ValueKey('chat-collapsed-composer-pill')),
        findsOneWidget);
    final toBottomBtn = t.widget<ChatScrollToBottomButton>(
      find.byKey(const ValueKey('chat-scroll-to-bottom')),
    );
    expect(toBottomBtn.visible, isTrue);
    expect(toBottomBtn.streaming, isTrue);

    // Verify reduced-motion duration is zero on bottom collapse wrappers.
    final composerOpacity = t.widget<AnimatedOpacity>(
      find
          .ancestor(
            of: find.byType(TextField).last,
            matching: find.byType(AnimatedOpacity),
          )
          .first,
    );
    expect(composerOpacity.duration, Duration.zero);
    final toBottomPos = t.widget<AnimatedPositionedDirectional>(
      find
          .ancestor(
            of: find.byKey(const ValueKey('chat-scroll-to-bottom')),
            matching: find.byType(AnimatedPositionedDirectional),
          )
          .first,
    );
    expect(toBottomPos.duration, Duration.zero);

    final anchor = find.textContaining('Item 14').first;
    final anchorY = t.getCenter(anchor).dy;
    final offsetBefore = scroll.offset;

    for (var i = 0; i < 4; i++) {
      await h.emitChatEvent(
        t,
        type: 'content.delta',
        eventId: 'ev_$i',
        delta: '\n流式补充第 $i 行输出内容。',
      );
      expect(scroll.offset, closeTo(offsetBefore, 0.5));
      expect(t.getCenter(anchor).dy, closeTo(anchorY, 1.5));
      expect(find.byKey(const ValueKey('chat-collapsed-composer-pill')),
          findsOneWidget);
    }

    // Returning to bottom jumps cleanly with reduced motion and expands composer.
    await t.tap(find.byKey(const ValueKey('chat-scroll-to-bottom')));
    await t.pump();
    await t.pump(const Duration(milliseconds: 220));
    expect(scroll.offset, closeTo(0, 1.5));
    expect(find.byKey(const ValueKey('chat-collapsed-composer-pill')),
        findsNothing);
    expect(t.takeException(), isNull);
    await h.close(t);
  });

  testWidgets(
      'focus, draft, IME composition, reply quote, attachment, voice, intake, and pending card protect composer collapse',
      (t) async {
    final h = _ImmersiveChatHarness(
      threadId: 'imm_guards',
      messages: _sampleThread(18, prefix: 'Guard'),
    );
    await h.open(t);

    final scroll =
        t.widget<ListView>(find.byKey(const ValueKey('transcript:imm_guards')))
            .controller!;
    final fieldFinder = find.byType(TextField).last;

    Future<void> scrollHistory() async {
      scroll.jumpTo(240);
      await t.pump();
      await t.pump(const Duration(milliseconds: 220));
    }

    void expectExpanded() {
      expect(find.byKey(const ValueKey('chat-collapsed-composer-pill')),
          findsNothing);
      final toBottom = find.byKey(const ValueKey('chat-scroll-to-bottom'));
      expect(t.widget<ChatScrollToBottomButton>(toBottom).visible, isTrue);
    }

    void expectCollapsed() {
      expect(find.byKey(const ValueKey('chat-collapsed-composer-pill')),
          findsOneWidget);
    }

    // 1. Focus guard.
    await t.tap(fieldFinder);
    await t.pump();
    await scrollHistory();
    expectExpanded();
    FocusManager.instance.primaryFocus?.unfocus();
    await t.pump();
    scroll.jumpTo(242);
    await t.pump();
    await t.pump(const Duration(milliseconds: 220));
    expectCollapsed();

    // Expand back for subsequent state checks.
    scroll.jumpTo(0);
    await t.pump();
    await t.pump(const Duration(milliseconds: 220));

    // 2. Draft guard.
    await t.enterText(fieldFinder, '草稿内容不该被折叠');
    await t.pump();
    FocusManager.instance.primaryFocus?.unfocus();
    await scrollHistory();
    expectExpanded();

    // 3. IME composition guard (with composing range).
    final editable = t.state<EditableTextState>(find.byType(EditableText).last);
    editable.updateEditingValue(const TextEditingValue(
      text: 'zhong',
      selection: TextSelection.collapsed(offset: 5),
      composing: TextRange(start: 0, end: 5),
    ));
    await t.pump();
    await scrollHistory();
    expectExpanded();

    await t.enterText(fieldFinder, '');
    editable.updateEditingValue(TextEditingValue.empty);
    FocusManager.instance.primaryFocus?.unfocus();
    await t.pump();
    scroll.jumpTo(244);
    await t.pump();
    await t.pump(const Duration(milliseconds: 220));
    expectCollapsed();

    // 4. Reply quote guard.
    scroll.jumpTo(0);
    await t.pump();
    await t.pump(const Duration(milliseconds: 220));
    await t.tap(find.text('回复').last);
    await t.pumpAndSettle();
    FocusManager.instance.primaryFocus?.unfocus();
    await scrollHistory();
    expectExpanded();

    if (find
        .byKey(const ValueKey('v070-composer-cancel-reply'))
        .evaluate()
        .isEmpty) {
      await t.tap(find.byKey(const ValueKey('v070-composer-summary-toggle')));
      await t.pumpAndSettle();
    }
    await t.tap(find.byKey(const ValueKey('v070-composer-cancel-reply')));
    await t.pumpAndSettle();
    scroll.jumpTo(246);
    await t.pump();
    await t.pump(const Duration(milliseconds: 220));
    expectCollapsed();

    // 5. Attachment + Intake guard via pickChatAttachments.
    scroll.jumpTo(0);
    await t.pump();
    await t.pump(const Duration(milliseconds: 220));
    await t.tap(find.byTooltip('附件与输入选项'));
    await t.pumpAndSettle();
    await t.tap(find.text('文件'));
    await t.pumpAndSettle();
    await t.tap(find.text('选择本次附件'));
    await t.pumpAndSettle();
    FocusManager.instance.primaryFocus?.unfocus();
    await scrollHistory();
    expectExpanded();

    // Remove attachment and intake.
    for (final intake in List<MozeV070Intake>.from(
        MozeV070IntakeController.shared.intakes)) {
      await MozeV070IntakeController.shared.dismiss(intake.eventId);
    }
    await t.pumpAndSettle();
    final removeAtt = find.byTooltip('移除附件');
    if (removeAtt.evaluate().isNotEmpty) {
      await t.tap(removeAtt.first);
      await t.pumpAndSettle();
    }
    scroll.jumpTo(248);
    await t.pump();
    await t.pump(const Duration(milliseconds: 220));
    expectCollapsed();

    // 6. Voice panel guard.
    scroll.jumpTo(0);
    await t.pump();
    await t.pump(const Duration(milliseconds: 220));
    await t.tap(find.byTooltip('附件与输入选项'));
    await t.pump();
    await t.pump(const Duration(milliseconds: 280));
    await t.tap(find.text('连续语音 · 可打断和改口'));
    await t.pump();
    await t.pump(const Duration(milliseconds: 280));
    expect(find.byKey(const ValueKey('chat-live-status-pill')), findsOneWidget);
    FocusManager.instance.primaryFocus?.unfocus();
    await scrollHistory();
    expectExpanded();

    await t.tap(find.byKey(const ValueKey('v070-composer-summary-toggle')));
    await t.pump();
    await t.pump(const Duration(milliseconds: 280));
    scroll.jumpTo(250);
    await t.pump();
    await t.pump(const Duration(milliseconds: 220));
    expectCollapsed();
    await h.close(t);

    // 7. Pending request card guard + status pill jump.
    final reqMessages = _sampleThread(16, prefix: 'Req');
    reqMessages[2] = {
      'id': 'req_msg',
      'role': 'assistant',
      'text': '需要你的确认。',
      'createdAt': 1760000000000,
      'card': {
        'requestId': 'req1',
        'title': '确认发送本周汇报？',
        'options': ['批准', '暂不'],
      },
    };
    final hReq = _ImmersiveChatHarness(
      threadId: 'imm_req_guard',
      messages: reqMessages,
    );
    await hReq.open(t);
    final reqScroll = t
        .widget<ListView>(find.byKey(const ValueKey('transcript:imm_req_guard')))
        .controller!;
    reqScroll.jumpTo(240);
    await t.pump();
    await t.pump(const Duration(milliseconds: 220));
    expect(find.byKey(const ValueKey('chat-collapsed-composer-pill')),
        findsNothing);
    final statusPill = find.byKey(const ValueKey('chat-live-status-pill'));
    expect(statusPill, findsOneWidget);
    expect(find.descendant(of: statusPill, matching: find.text('等待确认')),
        findsOneWidget);
    await t.tap(statusPill);
    await t.pumpAndSettle();
    expect(find.text('确认发送本周汇报？'), findsWidgets);
    expect(t.takeException(), isNull);
    await hReq.close(t);
  });

  testWidgets(
      'Layer-2 busy status opens real activity inspector with Stop, and historical replies stay quiet while latest keeps calm actions',
      (t) async {
    final msgs = [
      {
        'id': 'u_hist',
        'role': 'user',
        'text': '历史提问内容',
        'createdAt': 1760000000000,
      },
      {
        'id': 'a_hist',
        'role': 'assistant',
        'text': '这是历史回复，应当保持页面沉静，只保留单一菜单入口。',
        'createdAt': 1760000060000,
      },
      ..._sampleThread(12, prefix: 'Mid'),
      {
        'id': 'u_last',
        'role': 'user',
        'text': '最新问题内容',
        'createdAt': 1760000900000,
      },
      {
        'id': 'a_last',
        'role': 'assistant',
        'text': '这是最新一条助手回复，保留复制、回复与更多。',
        'createdAt': 1760000960000,
      },
    ];
    final h = _ImmersiveChatHarness(
      threadId: 'imm_status',
      busy: true,
      messages: msgs,
    );
    await h.open(t);

    // Layer-2 live status visible when busy and opens activity sheet without fake percentages.
    final statusPill = find.byKey(const ValueKey('chat-live-status-pill'));
    expect(statusPill, findsOneWidget);
    await t.tap(statusPill);
    await t.pump();
    await t.pump(const Duration(milliseconds: 300));
    expect(find.text('会话活动'), findsOneWidget);
    expect(find.text('停止'), findsWidgets);
    expect(find.textContaining('%'), findsNothing);
    Navigator.of(t.element(find.text('会话活动'))).pop();
    await t.pump();
    await t.pump(const Duration(milliseconds: 300));

    // Latest assistant reply shows calm ChatMessageActionRow: 复制, 回复, 更多 (not inline 重试/说人话).
    final latestRow = find.byType(ChatMessageActionRow);
    expect(latestRow, findsOneWidget);
    expect(find.descendant(of: latestRow, matching: find.text('复制')),
        findsOneWidget);
    expect(find.descendant(of: latestRow, matching: find.text('回复')),
        findsOneWidget);
    expect(find.descendant(of: latestRow, matching: find.text('更多')),
        findsOneWidget);
    expect(find.descendant(of: latestRow, matching: find.text('重试')),
        findsNothing);
    expect(find.descendant(of: latestRow, matching: find.text('说人话')),
        findsNothing);

    await t.tap(find.descendant(of: latestRow, matching: find.text('更多')));
    await t.pump();
    await t.pump(const Duration(milliseconds: 300));
    expect(find.text('重新编辑提问'), findsOneWidget);
    expect(find.text('说人话'), findsOneWidget);
    Navigator.of(t.element(find.text('重新编辑提问'))).pop();
    await t.pump();
    await t.pump(const Duration(milliseconds: 300));

    // Scroll to collapsed state: Stop moves to top status capsule cleanly (unique '停止' tooltip) and triggers cancelRun.
    final scroll =
        t.widget<ListView>(find.byKey(const ValueKey('transcript:imm_status')))
            .controller!;
    scroll.jumpTo(260);
    await t.pump();
    await t.pump(const Duration(milliseconds: 220));
    expect(find.byKey(const ValueKey('chat-collapsed-composer-pill')),
        findsOneWidget);
    expect(find.byKey(const ValueKey('chat-status-stop')), findsOneWidget);
    expect(find.byTooltip('停止'), findsOneWidget);

    await t.tap(find.byKey(const ValueKey('chat-status-stop')));
    await t.pump();
    await t.pump(const Duration(milliseconds: 300));
    expect(h.cancelCalls, 1);

    // Scroll to historical a_hist: only quiet menu button (message-actions:a_hist) + long-press sheet.
    scroll.jumpTo(scroll.position.maxScrollExtent);
    await t.pump();
    await t.pump(const Duration(milliseconds: 220));
    final histMenuBtn = find.byKey(const ValueKey('message-actions:a_hist'));
    expect(histMenuBtn, findsOneWidget);
    await t.tap(histMenuBtn);
    await t.pumpAndSettle();
    expect(find.text('复制文本'), findsOneWidget);
    expect(find.text('引用回复'), findsOneWidget);
    expect(find.text('重新编辑提问'), findsOneWidget);
    expect(find.text('说人话'), findsOneWidget);
    Navigator.of(t.element(find.text('重新编辑提问'))).pop();
    await t.pumpAndSettle();

    final histArea = find.byKey(const ValueKey('message-highlight-area-a_hist'));
    await t.longPressAt(t.getTopLeft(histArea) + const Offset(4, 8));
    await t.pumpAndSettle();
    expect(find.text('重新编辑提问'), findsOneWidget);
    expect(t.takeException(), isNull);
    await h.close(t);
  });

  testWidgets(
      'AMOLED pure black dark mode, 320dp + 1.8x textScale, and Semantics work cleanly without overflow',
      (t) async {
    final semantics = t.ensureSemantics();
    try {
      final h = _ImmersiveChatHarness(
        threadId: 'imm_a11y',
        messages: _sampleThread(16, prefix: 'Dark'),
      );
      await h.open(
        t,
        width: 320,
        height: 680,
        brightness: Brightness.dark,
        amoled: true,
        textScale: 1.8,
      );

      final scaffold = t.widget<Scaffold>(find.byType(Scaffold).first);
      expect(scaffold.backgroundColor, const Color(0xFF000000));
      expect(t.takeException(), isNull);

      expect(
        t.getSemantics(find.byKey(const ValueKey('chat-mobile-back'))),
        isSemantics(isButton: true, hasTapAction: true),
      );
      expect(
        t.getSemantics(find.byKey(const ValueKey('chat-transcript-model'))),
        isSemantics(isButton: true, hasTapAction: true),
      );

      expect(
        find.descendant(
          of: find.byKey(const ValueKey('chat-scroll-to-bottom')),
          matching: find.bySemanticsLabel('回到底部'),
        ),
        findsNothing,
      );

      final scroll =
          t.widget<ListView>(find.byKey(const ValueKey('transcript:imm_a11y')))
              .controller!;
      scroll.jumpTo(200);
      await t.pump();
      await t.pump(const Duration(milliseconds: 240));
      expect(t.takeException(), isNull);

      expect(
        t.getSemantics(
            find.byKey(const ValueKey('chat-collapsed-composer-pill'))),
        isSemantics(isButton: true, hasTapAction: true),
      );
      expect(
        t.getSemantics(
          find.descendant(
            of: find.byKey(const ValueKey('chat-scroll-to-bottom')),
            matching: find.bySemanticsLabel('回到底部'),
          ),
        ),
        isSemantics(isButton: true, hasTapAction: true),
      );
      await h.close(t);
    } finally {
      semantics.dispose();
    }
  });

  testWidgets(
      '320dp + 272 keyboard + multiline draft or unfocused attachment keeps scroll-to-bottom clear of readable text and readable top/latest',
      (t) async {
    final msgs = [
      {
        'id': 'u_first',
        'role': 'user',
        'text': '下周去杭州出差，帮我理一下要带的东西。',
        'createdAt': 1760000000000,
      },
      {
        'id': 'a_first',
        'role': 'assistant',
        'text': '先把票和身份证放好，电脑、充电器放进随身包。\n\n如果现场要演示，最好再带一根转接线。',
        'createdAt': 1760000060000,
      },
      ..._sampleThread(10, prefix: 'Trip'),
      {
        'id': 'u_last',
        'role': 'user',
        'text': '下午三点开会，几点从酒店走？',
        'createdAt': 1760000900000,
      },
      {
        'id': 'a_last',
        'role': 'assistant',
        'text': '从酒店步行到会场大约需要 15 分钟。建议你 14:35 出发，带上电脑和会前提醒清单。',
        'createdAt': 1760000960000,
      },
    ];
    final h = _ImmersiveChatHarness(
      threadId: 'imm_320_edit',
      messages: msgs,
    );
    t.view.padding = const FakeViewPadding(top: 32, bottom: 18);
    t.view.viewPadding = const FakeViewPadding(top: 32, bottom: 18);
    addTearDown(t.view.reset);
    await h.open(t, width: 320, height: 680);

    final listFinder = find.byKey(const ValueKey('transcript:imm_320_edit'));
    final scroll = t.widget<ListView>(listFinder).controller!;

    // 1. Scroll to very top -> first message completely readable below header.
    scroll.jumpTo(scroll.position.maxScrollExtent);
    await t.pump();
    await t.pump(const Duration(milliseconds: 240));
    final firstMsg = find.textContaining('下周去杭州出差').first;
    expect(
      t.getRect(firstMsg).top,
      greaterThanOrEqualTo(
          t.getRect(find.byKey(const ValueKey('chat-mobile-back'))).bottom),
    );

    // 2. Scroll to mid history -> tap collapsed pill -> type multiline draft + 272 keyboard.
    scroll.jumpTo(280);
    await t.pump();
    await t.pump(const Duration(milliseconds: 240));
    expect(find.byKey(const ValueKey('chat-collapsed-composer-pill')),
        findsOneWidget);
    await t.tap(find.byKey(const ValueKey('chat-collapsed-composer-pill')));
    await t.pumpAndSettle();
    const draftText = '提前十分钟提醒我，记得带报价单和会议纪要，顺便确认明天早上几点的车合适。';
    await t.enterText(find.byType(TextField).last, draftText);
    t.view.viewInsets = const FakeViewPadding(bottom: 272);
    t.view.padding = const FakeViewPadding(top: 32);
    await t.pump();
    await t.pump(const Duration(milliseconds: 300));

    final editableFinder = find.byType(EditableText).last;
    expect(t.getRect(editableFinder).bottom, lessThan(680 - 272));

    final toBottomFinder = find.byKey(const ValueKey('chat-scroll-to-bottom'));
    expect(toBottomFinder.hitTestable(), findsOneWidget);
    final toBottomRect = t.getRect(toBottomFinder);
    final composerRect = t.getRect(find.byType(TextField).last);
    final headerBottom =
        t.getRect(find.byKey(const ValueKey('chat-mobile-back'))).bottom;
    // Scroll-to-bottom stays beside/below the composer band, completely clear of
    // the readable transcript area above the composer.
    expect(toBottomRect.left, greaterThan(composerRect.right));
    expect(toBottomRect.bottom, lessThanOrEqualTo(680 - 272));

    final readableBounds = Rect.fromLTRB(
      0,
      headerBottom,
      320,
      math.min(composerRect.top, toBottomRect.top),
    );
    expect(toBottomRect.overlaps(readableBounds), isFalse);

    // Every visible transcript line inside the readable band is clear of toBottomRect.
    final renderList = t.renderObject<RenderBox>(listFinder);
    final listRect =
        renderList.localToGlobal(Offset.zero) & renderList.size;
    expect(listRect.bottom, lessThanOrEqualTo(680 - 272));
    for (final el in find
        .descendant(of: listFinder, matching: find.byType(RichText))
        .evaluate()) {
      final box = el.renderObject;
      if (box is! RenderBox || !box.hasSize) continue;
      final rect = box.localToGlobal(Offset.zero) & box.size;
      if (rect.top >= headerBottom && rect.bottom <= composerRect.top) {
        expect(rect.overlaps(toBottomRect), isFalse,
            reason: 'Scroll-to-bottom must not overlap readable text at $rect');
      }
    }

    // 3. Tapping scroll-to-bottom jumps to latest, preserves draft, and keeps last message readable.
    await t.tap(toBottomFinder);
    await t.pumpAndSettle();
    expect(scroll.offset, closeTo(0, 1.5));
    expect(t.widget<TextField>(find.byType(TextField).last).controller!.text,
        draftText);
    final lastMsg = find.textContaining('会前提醒清单').last;
    expect(t.getRect(lastMsg).bottom, lessThan(t.getRect(editableFinder).top));

    // 4. Unfocused + attachment in history keeps composer expanded and scroll-to-bottom non-overlapping.
    await t.enterText(find.byType(TextField).last, '');
    t.view.viewInsets = FakeViewPadding.zero;
    t.view.padding = const FakeViewPadding(top: 32, bottom: 18);
    await t.pump();
    await t.tap(find.byTooltip('附件与输入选项'));
    await t.pumpAndSettle();
    await t.tap(find.text('文件'));
    await t.pumpAndSettle();
    await t.tap(find.text('选择本次附件'));
    await t.pumpAndSettle();
    FocusManager.instance.primaryFocus?.unfocus();
    scroll.jumpTo(260);
    await t.pump();
    await t.pump(const Duration(milliseconds: 260));
    expect(find.byKey(const ValueKey('chat-collapsed-composer-pill')),
        findsNothing);
    expect(toBottomFinder.hitTestable(), findsOneWidget);
    final attComposerTop =
        t.getRect(find.byKey(const ValueKey('v070-composer-input-island'))).top;
    expect(t.getRect(toBottomFinder).top, greaterThan(attComposerTop));

    expect(t.takeException(), isNull);
    await h.close(t);
  });

  testWidgets(
      'conversation activity excludes ordinary prose/markdown, localizes cleanly, and keeps real tools/stop',
      (t) async {
    final proseOnlyMsgs = [
      {
        'id': 'u1',
        'role': 'user',
        'text': '下周去杭州出差，帮我理一下要带的东西。',
        'createdAt': 1760000000000,
      },
      {
        'id': 'a1',
        'role': 'assistant',
        'text': '**出发之前**\n\n先把票和身份证放好。',
        'createdAt': 1760000060000,
      },
    ];

    // Busy with prose only: no fake Activity entries, no Markdown prose, localized empty hint + Stop.
    final hBusy = _ImmersiveChatHarness(
      threadId: 'imm_act_empty',
      busy: true,
      messages: proseOnlyMsgs,
    );
    await hBusy.open(t);
    await t.tap(find.byKey(const ValueKey('chat-live-status-pill')));
    await t.pump();
    await t.pump(const Duration(milliseconds: 300));
    final sheet = find.byType(BottomSheet);
    expect(find.descendant(of: sheet, matching: find.text('会话活动')),
        findsOneWidget);
    expect(find.descendant(of: sheet, matching: find.text('暂无工具执行记录')),
        findsOneWidget);
    expect(find.descendant(of: sheet, matching: find.text('Activity')),
        findsNothing);
    expect(
        find.descendant(
            of: sheet, matching: find.textContaining('**出发之前**')),
        findsNothing);
    expect(
        find.descendant(
            of: sheet, matching: find.textContaining('下周去杭州出差')),
        findsNothing);
    await t.tap(find.descendant(of: sheet, matching: find.text('停止')));
    await t.pump();
    await t.pump(const Duration(milliseconds: 300));
    expect(hBusy.cancelCalls, 1);
    await hBusy.close(t);

    // English locale + real tool activity mixed with chat prose.
    final withRealTools = [
      ...proseOnlyMsgs,
      {
        'id': 'act_tool',
        'role': 'bot',
        'kind': 'activity',
        'tool': {
          'name': 'search_files',
          'summary': 'Search quote PDFs',
          'ok': true,
          'output': 'Found quote-v2.pdf',
        },
        'createdAt': 1760000120000,
      },
      {
        'id': 'act_digest',
        'role': 'bot',
        'kind': 'digest',
        'text': '[digest] Synced itinerary reminders',
        'createdAt': 1760000180000,
      },
    ];
    final hReal = _ImmersiveChatHarness(
      threadId: 'imm_act_real',
      busy: true,
      messages: withRealTools,
    );
    await hReal.open(t, locale: const Locale('en'));
    await t.tap(find.byKey(const ValueKey('chat-live-status-pill')));
    await t.pump();
    await t.pump(const Duration(milliseconds: 300));
    final realSheet = find.byType(BottomSheet);
    expect(
        find.descendant(
            of: realSheet, matching: find.text('Conversation activity')),
        findsOneWidget);
    expect(
        find.descendant(
            of: realSheet, matching: find.text('Search quote PDFs')),
        findsOneWidget);
    expect(find.descendant(of: realSheet, matching: find.text('Run summary')),
        findsOneWidget);
    expect(find.descendant(of: realSheet, matching: find.text('Activity')),
        findsNothing);
    expect(
        find.descendant(
            of: realSheet, matching: find.textContaining('**出发之前**')),
        findsNothing);
    expect(
        find.descendant(
            of: realSheet, matching: find.textContaining('下周去杭州出差')),
        findsNothing);
    Navigator.of(t.element(find.text('Conversation activity'))).pop();
    await t.pump();
    await t.pump(const Duration(milliseconds: 300));
    await hReal.close(t);
  });

  testWidgets(
      'busy mobile omits duplicate bottom thinking box, preserves dots/stop/reasoning expand, and uses horizontal ellipsis on historical replies',
      (t) async {
    resetChatEventHubForTest();
    addTearDown(resetChatEventHubForTest);
    final semantics = t.ensureSemantics();
    try {
      final msgs = [
        {
          'id': 'u_old',
          'role': 'user',
          'text': '旧问题内容',
          'createdAt': 1760000000000,
        },
        {
          'id': 'a_old',
          'role': 'assistant',
          'text': '旧助手回答内容。',
          'createdAt': 1760000060000,
        },
        {
          'id': 'u_now',
          'role': 'user',
          'text': '下午三点开会，几点走？',
          'createdAt': 1760000120000,
        },
      ];
      final h = _ImmersiveChatHarness(
        threadId: 'imm_busy_calm',
        busy: true,
        messages: msgs,
      );
      await h.open(t);

      // Top has thinking status pill, bottom omits duplicate empty ThinkingBrainCapsule box,
      // shows quiet opening dots and retains Stop action in composer.
      expect(find.byKey(const ValueKey('chat-live-status-pill')), findsOneWidget);
      expect(find.byType(ThinkingBrainCapsule), findsNothing);
      expect(find.text('正在思考'), findsNothing);
      expect(find.bySemanticsLabel('正在准备回复'), findsOneWidget);
      expect(find.byTooltip('停止'), findsOneWidget);

      // Real reasoning tokens reveal the thought-cloud cluster (hero + cloudlets);
      // tapping a cloudlet expands its detail excerpt.
      await h.emitChatEvent(
        t,
        type: 'content.delta',
        eventId: 'r1',
        streamKind: 'reasoning_text',
        delta: '先核对会议地点\n步行约 15 分钟',
      );
      expect(find.byType(ThinkingBrainCapsule), findsNothing);
      expect(find.byType(ThoughtCloudCluster), findsOneWidget);
      expect(find.text('核对会议地点'), findsOneWidget);
      expect(find.textContaining('先核对会议地点'), findsNothing);
      await t.tap(find.text('核对会议地点'));
      await t.pump();
      expect(find.textContaining('先核对会议地点'), findsOneWidget);

      await h.emitChatEvent(
        t,
        type: 'content.delta',
        eventId: 't1',
        streamKind: 'assistant_text',
        delta: '建议 14:35 出发。',
      );
      expect(find.textContaining('建议 14:35 出发'), findsOneWidget);

      // Historical assistant uses light horizontal ellipsis glyph (never vertical AppGlyphs.more)
      // while keeping touch area, semantics, tap, long-press, and keyboard activation.
      final histMore = find.byKey(const ValueKey('message-actions:a_old'));
      expect(histMore, findsOneWidget);
      expect(t.getSize(histMore).width, greaterThanOrEqualTo(48));
      expect(t.getSize(histMore).height, greaterThanOrEqualTo(34));
      final glyphIcon = t.widget<GlyphIcon>(
        find.descendant(of: histMore, matching: find.byType(GlyphIcon)),
      );
      expect(glyphIcon.glyph, same(AppIcon.overflowHorizGlyph));
      expect(glyphIcon.glyph, isNot(same(AppGlyphs.more)));
      expect(
        t.getSemantics(histMore),
        isSemantics(isButton: true, hasTapAction: true),
      );

      // Keyboard activation opens the full menu cleanly.
      final inkFocus = Focus.of(
        t.element(find.descendant(
          of: histMore,
          matching: find.byType(Column),
        )),
      );
      inkFocus.requestFocus();
      await t.pump();
      await t.sendKeyEvent(LogicalKeyboardKey.enter);
      await t.pump();
      await t.pump(const Duration(milliseconds: 300));
      expect(find.text('复制文本'), findsOneWidget);
      expect(find.text('重新编辑提问'), findsOneWidget);
      Navigator.of(t.element(find.text('复制文本'))).pop();
      await t.pump();
      await t.pump(const Duration(milliseconds: 300));

      expect(t.takeException(), isNull);
      await h.close(t);
    } finally {
      semantics.dispose();
    }
  });

  testWidgets(
      'composer eliminates ghost contextRows padding, keeps idle/single/multiline vertical symmetry, and aligns action & scroll-to-bottom centers',
      (t) async {
    await t.runAsync(() async {
      for (final name in ['GoogleSans', 'NotoSansSC']) {
        await (FontLoader(name)
              ..addFont(rootBundle.load('assets/fonts/$name-Variable.ttf')))
            .load();
      }
    });
    await t.pump();
    final h = _ImmersiveChatHarness(
      threadId: 'imm_sym',
      messages: _sampleThread(12, prefix: 'Sym'),
    );
    t.view.padding = const FakeViewPadding(top: 30, bottom: 6);
    t.view.viewPadding = const FakeViewPadding(top: 30, bottom: 6);
    addTearDown(t.view.reset);
    await h.open(t, width: 390, height: 858);

    final layoutFinder = find.byType(ChatComposerLayout);
    final fieldFinder = find.byType(MozeComposerField);
    final cardFinder = find
        .descendant(of: layoutFinder, matching: find.byType(AnimatedContainer))
        .first;
    final toolsFinder = find.byKey(const ValueKey('tools'));
    final actionFinder = find.byKey(const ValueKey('action'));

    // 1. Idle: empty contextRows add 0px height; outer margins are symmetric
    // above SafeArea; hint, +, and mic centers align within <= 2px.
    final layoutRect = t.getRect(layoutFinder);
    final idleCardRect = t.getRect(cardFinder);
    final idleFieldRect = t.getRect(fieldFinder);
    expect(idleCardRect.height, closeTo(idleFieldRect.height, 2.0));
    final topOuterMargin = idleCardRect.top - layoutRect.top;
    final botOuterMargin = (layoutRect.bottom - 6.0) - idleCardRect.bottom;
    expect(topOuterMargin, closeTo(botOuterMargin, 0.5));
    final hintRect = t.getRect(find.text('发消息'));
    expect((hintRect.center.dy - idleCardRect.center.dy).abs(),
        lessThanOrEqualTo(2.0));
    expect((t.getRect(toolsFinder).center.dy - idleCardRect.center.dy).abs(),
        lessThanOrEqualTo(1.5));
    expect((t.getRect(actionFinder).center.dy - idleCardRect.center.dy).abs(),
        lessThanOrEqualTo(1.5));

    // 2. Scroll up -> tap collapsed pill -> single-line text, cursor, +, send,
    // and scroll-to-bottom share the exact same vertical center (<= 2px).
    final scroll =
        t.widget<ListView>(find.byKey(const ValueKey('transcript:imm_sym')))
            .controller!;
    scroll.jumpTo(200);
    await t.pump();
    await t.pump(const Duration(milliseconds: 260));
    await t.tap(find.byKey(const ValueKey('chat-collapsed-composer-pill')));
    await t.pumpAndSettle();

    await t.enterText(find.byType(TextField).last, '再讲讲第二问');
    await t.pump();
    await t.pump(const Duration(milliseconds: 260));

    final singleCardRect = t.getRect(cardFinder);
    final singleEdRect = t.getRect(find.byType(EditableText).last);
    final toBottomRect =
        t.getRect(find.byKey(const ValueKey('chat-scroll-to-bottom')));
    expect((singleEdRect.top - singleCardRect.top) -
            (singleCardRect.bottom - singleEdRect.bottom),
        closeTo(0, 2.5));
    expect((singleEdRect.center.dy - singleCardRect.center.dy).abs(),
        lessThanOrEqualTo(2.0));
    expect((t.getRect(toolsFinder).center.dy - singleCardRect.center.dy).abs(),
        lessThanOrEqualTo(1.5));
    expect((t.getRect(actionFinder).center.dy - singleCardRect.center.dy).abs(),
        lessThanOrEqualTo(1.5));
    expect((toBottomRect.center.dy - singleCardRect.center.dy).abs(),
        lessThanOrEqualTo(2.0));

    // 3. Multiline text preserves symmetric top/bottom inset and anchors
    // tools/action cleanly with the last line & scroll-to-bottom.
    await t.enterText(
        find.byType(TextField).last, '用更简单的方式解释一下，为什么速度只增加一倍？');
    await t.pump();
    await t.pump(const Duration(milliseconds: 260));
    final multiCardRect = t.getRect(cardFinder);
    final multiEdRect = t.getRect(find.byType(EditableText).last);
    expect(multiEdRect.height, greaterThan(36));
    expect((multiEdRect.top - multiCardRect.top) -
            (multiCardRect.bottom - multiEdRect.bottom),
        closeTo(0, 2.5));
    expect((t.getRect(actionFinder).bottom - multiCardRect.bottom).abs(),
        lessThanOrEqualTo(2.0));
    expect((t.getRect(toolsFinder).center.dy - t.getRect(actionFinder).center.dy).abs(),
        lessThanOrEqualTo(1.0));
    expect((toBottomRect.center.dy - t.getRect(actionFinder).center.dy).abs(),
        lessThanOrEqualTo(2.0));
    expect(t.takeException(), isNull);
    await h.close(t);
    await t.pump();
  });

  test('mozeChatEdgeMistStops stays gentle behind controls and extends to viewport edges', () {
    double sampleAlphaAtY(
      ({List<Color> colors, List<double> stops}) spec,
      double height,
      double y,
    ) {
      final t = (y / height).clamp(0.0, 1.0);
      for (var i = 0; i < spec.stops.length - 1; i++) {
        final s0 = spec.stops[i];
        final s1 = spec.stops[i + 1];
        if (t <= s1 || i == spec.stops.length - 2) {
          final span = math.max(1e-6, s1 - s0);
          final local = ((t - s0) / span).clamp(0.0, 1.0);
          final a0 = spec.colors[i].a;
          final a1 = spec.colors[i + 1].a;
          return a0 + (a1 - a0) * local;
        }
      }
      return spec.colors.last.a;
    }

    final standard = mozeChatEdgeMistStops(
      height: 858,
      topInset: 96,
      bottomInset: 78,
      safeTop: 30,
      safeBottom: 6,
    );
    expect(standard.stops.length, standard.colors.length);
    for (var i = 1; i < standard.stops.length; i++) {
      expect(standard.stops[i], greaterThanOrEqualTo(standard.stops[i - 1]));
    }
    expect(standard.stops.first, 0.0);
    expect(standard.stops.last, 1.0);

    // Floating header title midline (~y=58) stays dim behind controls;
    // body center is 100% opaque; bottom pill top (858-78=780) still has clear
    // content that gently fades past the pill midline (~y=808) toward y=856.
    expect(sampleAlphaAtY(standard, 858, 58), lessThanOrEqualTo(0.32));
    expect(sampleAlphaAtY(standard, 858, 400), closeTo(1.0, 0.01));
    expect(sampleAlphaAtY(standard, 858, 780), greaterThanOrEqualTo(0.68));
    final pillMidAlpha = sampleAlphaAtY(standard, 858, 808);
    expect(pillMidAlpha, inInclusiveRange(0.20, 0.45));
    expect(sampleAlphaAtY(standard, 858, 857), closeTo(0.0, 0.01));

    // Compact height with keyboard open remains strictly monotonic without overlap.
    final keyboardCompact = mozeChatEdgeMistStops(
      height: 408,
      topInset: 96,
      bottomInset: 76,
      safeTop: 30,
      safeBottom: 0,
    );
    for (var i = 1; i < keyboardCompact.stops.length; i++) {
      expect(
        keyboardCompact.stops[i],
        greaterThanOrEqualTo(keyboardCompact.stops[i - 1]),
      );
    }

    // Tiny viewports disable edge masking cleanly.
    final tiny = mozeChatEdgeMistStops(
      height: 120,
      topInset: 96,
      bottomInset: 76,
      safeTop: 30,
      safeBottom: 0,
    );
    expect(tiny.colors, [Colors.white, Colors.white]);
    expect(tiny.stops, [0.0, 1.0]);
  });

  testWidgets(
      'edge mist fade extends past chrome gaps, tap shield blocks hidden hits, ordered markers stay single-line with bundled font, and reading cards avoid nested IUI cards',
      (t) async {
    await t.runAsync(() async {
      for (final name in ['GoogleSans', 'NotoSansSC']) {
        await (FontLoader(name)
              ..addFont(rootBundle.load('assets/fonts/$name-Variable.ttf')))
            .load();
      }
    });
    await t.pump();
    final msgs = [
      ..._sampleThread(8, prefix: 'Mid'),
      {
        'id': 'u1',
        'role': 'user',
        'text': '导轨问题请展开说明。',
        'createdAt': 1760000600000,
      },
      {
        'id': 'a1',
        'role': 'assistant',
        'text':
            '**01　受力分析**\n\n1. **先看受力。** 磁场强度和电流成正比。\n\n2. **再看速度。** 动能变为四倍，末速度翻倍。\n\n补充说明：\n\n10. **十号条目。** 验证双位数编号不折行。',
        'createdAt': 1760000660000,
      },
      {
        'id': 'u_iui',
        'role': 'user',
        'text': '给一个交互确认和对比表。',
        'createdAt': 1760000900000,
      },
      {
        'id': 'a_iui',
        'role': 'assistant',
        'text':
            '整理如下：\n\n```intelligence-ui\n{"kind":"decision","title":"方案比较","options":[{"title":"地铁","recommended":true,"fields":[{"label":"耗时","value":"38 分钟"}]}]}\n```',
        'createdAt': 1760000960000,
      },
      {
        'id': 'u_last',
        'role': 'user',
        'text': '最后再确认一遍。',
        'createdAt': 1760001000000,
      },
      {
        'id': 'a_last',
        'role': 'assistant',
        'text': '已确认，末尾可操作行应当清晰可见。',
        'createdAt': 1760001060000,
      },
    ];
    final h = _ImmersiveChatHarness(
      threadId: 'imm_mist_cards',
      messages: msgs,
    );
    t.view.padding = const FakeViewPadding(top: 30, bottom: 6);
    t.view.viewPadding = const FakeViewPadding(top: 30, bottom: 6);
    addTearDown(t.view.reset);
    await h.open(t, width: 390, height: 858);

    // 1. Resting at bottom: latest action row sits clearly above composer,
    // and ShaderMask produces a valid Shader across the transcript viewport.
    final latestRow = find.byType(ChatMessageActionRow);
    final latestComposerTop = t.getRect(find.byType(TextField).last).top;
    expect(t.getRect(latestRow).bottom, lessThan(latestComposerTop));

    expect(find.byKey(const ValueKey('chat-edge-mist-fade')), findsOneWidget);
    final topScrim = t.getSize(find.byKey(const ValueKey('chat-edge-mist-top-scrim')));
    final bottomScrim = t.getSize(find.byKey(const ValueKey('chat-edge-mist-bottom-scrim')));
    expect(topScrim.width, 390);
    expect(topScrim.height, greaterThan(80), reason: '顶部雾纱覆盖安全区与顶栏高度');
    expect(bottomScrim.height, greaterThan(50), reason: '底部雾纱覆盖底部输入区');
    expect(
      find.ancestor(
        of: find.byKey(const ValueKey('transcript:imm_mist_cards')),
        matching: find.byType(ShaderMask),
      ),
      findsNothing,
      reason: '列表由前景渐变遮罩做雾纱，不再用全屏 ShaderMask 离屏纹理',
    );

    final scroll = t
        .widget<ListView>(find.byKey(const ValueKey('transcript:imm_mist_cards')))
        .controller!;

    // 2. Scroll IUI reply slightly into bottom chrome shield zone: hidden buttons
    // behind the collapsed pill are blocked from accidental hits while chrome
    // pills stay clickable and transparent gap drags still scroll.
    scroll.jumpTo(120);
    await t.pump();
    await t.pump(const Duration(milliseconds: 260));
    final pillFinder = find.byKey(const ValueKey('chat-collapsed-composer-pill'));
    final toBottomFinder = find.byKey(const ValueKey('chat-scroll-to-bottom'));
    expect(pillFinder.hitTestable(), findsOneWidget);
    expect(toBottomFinder.hitTestable(), findsOneWidget);

    final iuiActionBtn = find.byKey(const ValueKey('message-actions:a_iui'));
    expect(iuiActionBtn, findsOneWidget);
    final pillRect = t.getRect(pillFinder);
    final toBottomRect = t.getRect(toBottomFinder);
    final currentBtnCenterY = t.getRect(iuiActionBtn).center.dy;
    final intoBottomShieldDelta = pillRect.center.dy - currentBtnCenterY;
    scroll.jumpTo(math.max(0.0, scroll.offset + intoBottomShieldDelta));
    await t.pump();
    await t.pump(const Duration(milliseconds: 260));
    expect(iuiActionBtn, findsOneWidget);
    expect(
      t.getRect(iuiActionBtn).center.dy,
      inInclusiveRange(pillRect.top - 12, 858),
    );
    expect(iuiActionBtn.hitTestable(), findsNothing);

    final offsetBeforeGapDrag = scroll.offset;
    final gapDragStart = Offset(
      (pillRect.right + toBottomRect.left) * 0.5,
      pillRect.center.dy,
    );
    // Dragging vertically down in the transparent gap inside the bottom shield
    // still scrolls the reverse ListView upward toward older messages.
    await t.dragFrom(gapDragStart, const Offset(0, 60));
    await t.pump();
    expect(scroll.offset, greaterThan(offsetBeforeGapDrag));

    // 3. Check IUI reply has NO enclosing r=22 reading card (no nested heavy cards).
    final iuiCardFinder = find.byKey(const ValueKey('iui-a_iui-0'));
    expect(iuiCardFinder, findsOneWidget);
    final readingCardPredicate = find.byWidgetPredicate((w) {
      if (w is! DecoratedBox || w.decoration is! ShapeDecoration) {
        return false;
      }
      final shape = (w.decoration as ShapeDecoration).shape;
      return shape is RoundedSuperellipseBorder &&
          shape.borderRadius == BorderRadius.circular(22);
    });
    expect(
      find.ancestor(of: iuiCardFinder, matching: readingCardPredicate),
      findsNothing,
      reason: 'complex IUI/charts must not be wrapped in nested reading cards',
    );

    // 4. Scroll up to prose assistant reply a1: wrapped in single rounded reading
    // card, and ordered markers ('1.', '2.', '10.') use bundled GoogleSans on 1 line.
    scroll.jumpTo(offsetBeforeGapDrag + 260);
    await t.pump();
    await t.pump(const Duration(milliseconds: 260));
    await t.ensureVisible(find.textContaining('先看受力'));
    await t.pump();

    for (final marker in ['1.', '2.', '10.']) {
      final finder = find.text(marker);
      expect(finder, findsOneWidget);
      final tx = t.widget<Text>(finder);
      expect(tx.style?.fontFamily, 'GoogleSans');
      expect(t.getRect(finder).height, lessThan(34));
    }
    expect(
      find.ancestor(of: find.textContaining('先看受力'), matching: readingCardPredicate),
      findsOneWidget,
    );

    expect(t.takeException(), isNull);
    await h.close(t);
    await t.pump();
  });
}
