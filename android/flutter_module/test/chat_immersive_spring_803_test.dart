import "package:flutter/services.dart";
import "package:material_ui/material_ui.dart";
import "package:flutter_test/flutter_test.dart";
import "package:openmausbot_flutter/main.dart";
import "package:openmausbot_flutter/widgets/moze_product_motion.dart";
import "package:fl_clash/ui/navigation_dock.dart" as fl;
import "package:openmausbot_flutter/predictive_back.dart";

const _ch = MethodChannel("com.openmausbot.android/frontend");

Widget wrapZh(Widget home) => MaterialApp(
      locale: const Locale("zh"),
      supportedLocales: const [Locale("en"), Locale("zh")],
      localizationsDelegates: GlobalMaterialLocalizations.delegates,
      home: home,
    );

List<Map<String, Object?>> makeMessages(int count) => [
      for (var i = 1; i <= count; i++)
        {
          "id": "m$i",
          "role": i.isOdd ? "user" : "assistant",
          "text": "第 $i 条测试消息内容，用于撑起滚动区域并观察顶栏与贴底表现。",
          "createdAtMs": 1000 + i * 10,
        },
    ];

void main() {
  final stateStore = <String, Map<String, Object?>>{};
  late List<Map<String, Object?>> messages;
  final sentTexts = <String>[];

  Future<void> mockNative() async {
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(_ch, (call) async {
      final args = call.arguments is Map
          ? Map.from(call.arguments as Map)
          : <dynamic, dynamic>{};
      if (call.method == "getWidgetState") {
        return stateStore[args["key"] as String];
      }
      if (call.method == "saveWidgetState") {
        stateStore[args["key"] as String] =
            Map<String, Object?>.from(args["state"] as Map);
        return null;
      }
      if (call.method == "getActiveWorkspace") return {"mode": "local"};
      if (call.method == "getChatSnapshot") {
        return {
          "threadId": "t1",
          "botId": "bot",
          "ownerName": "助手",
          "model": "合成",
          "phoneReadingAnchor": "m10",
          "threads": [
            {"threadId": "t1", "title": "沉浸测试助手"}
          ],
          "messages": messages,
          "busy": false,
        };
      }
      if (call.method == "sendChatMessage") {
        final text = "${args["text"] ?? ""}";
        sentTexts.add(text);
        final id = "srv_${messages.length + 1}";
        messages = [
          ...messages,
          {
            "id": "u_${messages.length + 1}",
            "role": "user",
            "text": text,
            "createdAtMs": 99999 + messages.length,
          },
          {
            "id": id,
            "role": "assistant",
            "text": "已收到：$text",
            "createdAtMs": 999999 + messages.length,
          },
        ];
        return {"ok": true, "messageId": id, "threadId": "t1"};
      }
      if (call.method == "getChatDraft") return "";
      if (call.method == "getChatAttachmentsDraft") return const [];
      if (call.method == "v070TakePendingShare") return {"events": <Object?>[]};
      return null;
    });
  }

  setUp(() async {
    stateStore.clear();
    sentTexts.clear();
    messages = makeMessages(20);
    await mockNative();
  });

  tearDown(() {
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(_ch, null);
  });

  test("M3 spatial springs overshoot while effects springs never overshoot",
      () {
    var maxSpatial = 0.0;
    for (var i = 0; i <= 100; i++) {
      final v = MozeMotion.spatialCurve.transform(i / 100.0);
      if (v > maxSpatial) maxSpatial = v;
    }
    expect(maxSpatial, greaterThan(1.01), reason: "spatial 弹簧必须过冲");
    var maxEffects = 0.0;
    for (var i = 0; i <= 100; i++) {
      final v = MozeMotion.effectsCurve.transform(i / 100.0);
      if (v > maxEffects) maxEffects = v;
    }
    expect(maxEffects, lessThanOrEqualTo(1.001), reason: "effects 曲线不过冲");
    expect(MozeMotion.spatialCurve.transform(1.0), closeTo(1.0, 1e-6));

    // Message arrival spring must produce a clearly visible bounce (>2 logical px),
    // not a sub-pixel overshoot that looks like plain ease-out.
    var peakArrival = 0.0;
    for (var i = 0; i <= 1000; i++) {
      final v = MozeMotion.springySpatialCurve.transform(i / 1000.0);
      if (v > peakArrival) peakArrival = v;
    }
    final bouncePx = (peakArrival - 1) * kMozeMessageArrivalRise;
    expect(bouncePx, greaterThan(2.0),
        reason: "消息入场回弹需 >2px（实际 ${bouncePx.toStringAsFixed(2)}px）");

    // Dialog/popup style curve must stay strictly bounded so FadeTransition opacity never exceeds 1.
    for (var i = 0; i <= 1000; i++) {
      final v = MozeMotion.snapCurve.transform(i / 1000.0);
      expect(v, inInclusiveRange(0.0, 1.0));
    }
    expect(MozeMotion.snapCurve.transform(63 / 180), greaterThan(0.88),
        reason: "全局弹层样式前 63ms 应完成 88% 以上，拒绝慢吞吞起步");
  });

  testWidgets("手机沉浸顶栏无底线、列表不被 ShaderMask 离屏包裹", (tester) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(390, 844);
    addTearDown(tester.view.reset);

    await tester.pumpWidget(
        wrapZh(const FlutterChatPage(botId: "bot", threadId: "t1")));
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);

    expect(find.byKey(const ValueKey("chat-mobile-back")), findsOneWidget);
    expect(find.byType(AppBar), findsNothing);

    final backElement =
        tester.element(find.byKey(const ValueKey("chat-mobile-back")));
    bool hasBorderLine = false;
    backElement.visitAncestorElements((el) {
      final w = el.widget;
      if (w is DecoratedBox && w.decoration is BoxDecoration) {
        final bd = w.decoration as BoxDecoration;
        if (bd.border != null) hasBorderLine = true;
      }
      return true;
    });
    expect(hasBorderLine, isFalse, reason: "悬浮顶栏祖先不允许出现任何 Border 底线");

    expect(
      find.ancestor(
          of: find.byType(ListView).first, matching: find.byType(ShaderMask)),
      findsNothing,
    );
  });

  testWidgets("短对话（2 条消息）钉在底部输入框上方，而不是 shrinkWrap 缩在顶部", (tester) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(390, 844);
    addTearDown(tester.view.reset);
    messages = makeMessages(2);

    await tester.pumpWidget(
        wrapZh(const FlutterChatPage(botId: "bot", threadId: "t1")));
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);

    final lv = tester.widget<ListView>(find.byType(ListView).first);
    expect(lv.shrinkWrap, isFalse);
    final lastText = find.text("第 2 条测试消息内容，用于撑起滚动区域并观察顶栏与贴底表现。");
    expect(lastText, findsOneWidget);
    final bottom = tester.getBottomLeft(lastText).dy;
    expect(bottom, greaterThan(844 * 0.55),
        reason: "短对话末条应在下半屏贴近输入框处（实际 y=$bottom）");
  });

  testWidgets("存在旧 phoneReadingAnchor 书签时发送消息：发送后必须滚到最底部，绝不跳回书签",
      (tester) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(390, 844);
    addTearDown(tester.view.reset);
    messages = makeMessages(30);

    await tester.pumpWidget(
        wrapZh(const FlutterChatPage(botId: "bot", threadId: "t1")));
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);

    final lvFinder = find.byType(ListView).first;
    final controller = tester.widget<ListView>(lvFinder).controller!;
    controller.jumpTo(420);
    await tester.pump();
    expect(controller.offset, greaterThan(100));

    // 若处于收起胶囊态先真实点开输入胶囊，恢复展开输入框
    final pillHit = find
        .byKey(const ValueKey("chat-collapsed-composer-pill"))
        .hitTestable();
    if (pillHit.evaluate().isNotEmpty) {
      await tester.tap(pillHit.first);
      await tester.pumpAndSettle();
    }
    final tfFinder = find.byType(TextField).hitTestable();
    expect(tfFinder, findsWidgets, reason: "展开稳定后输入框应可命中");
    final tfw = tester.widget<TextField>(tfFinder.first);
    const typed = "发完必须贴底的一条新消息";
    tfw.controller!.value = const TextEditingValue(
        text: typed, selection: TextSelection.collapsed(offset: 12));
    tfw.onChanged?.call(typed);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 150));

    final sendFinder =
        find.byKey(ValueKey((Icons.arrow_upward, true))).hitTestable();
    expect(sendFinder, findsWidgets,
        reason: "发送 IconButton 必须在屏且可点击（不被回到最新胶囊遮挡）");
    await tester.tap(sendFinder.first);

    for (var i = 0; i < 30; i++) {
      await tester.pump(const Duration(milliseconds: 40));
    }
    await tester.pump(const Duration(milliseconds: 300));
    expect(tester.takeException(), isNull);

    expect(sentTexts.where((t) => t.contains("发完必须贴底")).toList(), isNotEmpty,
        reason: "消息确实通过真实发送入口提交");
    expect(controller.offset, closeTo(controller.position.minScrollExtent, 1.0),
        reason: "发送完成后滚动位置必须在 minScrollExtent（最底部），实际=${controller.offset}");
    final newMsg = find.text("已收到：发完必须贴底的一条新消息");
    expect(newMsg, findsWidgets, reason: "最新回复已渲染在屏幕内");
  });

  testWidgets("按压反馈传入的物理缩放深度不再是 0.975", (tester) async {
    await tester.pumpWidget(wrapZh(const Scaffold(
      body: Center(
        child: ElasticPress(
          child: SizedBox(key: ValueKey("press-box"), width: 48, height: 48),
        ),
      ),
    )));
    await tester.pumpAndSettle();
    final ep =
        tester.widget<fl.ElasticPress>(find.byType(fl.ElasticPress).first);
    expect(ep.pressedScale, isNotNull);
    expect(ep.pressedScale!, closeTo(0.90, 1e-6), reason: "按压深度需明显可感（默认 0.90）");
  });

  testWidgets("真实按压-松手后按钮回弹超过原尺寸再落定，且底部弹层样式使用弹簧位移曲线", (tester) async {
    await tester.pumpWidget(wrapZh(Scaffold(
      body: Center(
        child: ElasticPress(
          child: SizedBox(
              key: ValueKey("spring-press-box"),
              width: 200,
              height: 60,
              child: InkWell(onTap: () {})),
        ),
      ),
    )));
    await tester.pumpAndSettle();
    final box = tester.renderObject<RenderBox>(
        find.byKey(const ValueKey("spring-press-box")));
    final press = await tester.startGesture(
        tester.getCenter(find.byKey(const ValueKey("spring-press-box"))));
    for (var i = 0; i < 20; i++) {
      await tester.pump(const Duration(milliseconds: 16));
    }
    final pressedW = fl.ElasticPress.paintBoundsOf(box).width;
    expect(pressedW, closeTo(180, 0.5),
        reason: "按住时应压到约 180px（0.90），实际 $pressedW");

    await press.up();
    var maxReleaseW = pressedW;
    for (var i = 0; i < 30; i++) {
      await tester.pump(const Duration(milliseconds: 16));
      final w = fl.ElasticPress.paintBoundsOf(box).width;
      if (w > maxReleaseW) maxReleaseW = w;
    }
    expect(maxReleaseW, greaterThan(201.5),
        reason: "松手回弹应冲过原宽 200px 形成可见回弹（峰值 $maxReleaseW）");
    await tester.pumpAndSettle();
    expect(fl.ElasticPress.paintBoundsOf(box).width, closeTo(200, 0.01));

    late AnimationStyle sheet;
    late AnimationStyle dialogStyle;
    await tester.pumpWidget(MaterialApp(home: Builder(builder: (c) {
      sheet = MozeMotion.sheetStyle(c);
      dialogStyle = MozeMotion.style(c);
      return const SizedBox.shrink();
    })));
    expect(sheet.duration, const Duration(milliseconds: 280));
    expect(sheet.curve, MozeMotion.sheetSpringCurve);
    expect(dialogStyle.curve, MozeMotion.snapCurve);
  });

  testWidgets("普通进会话即使有指向用户消息的 phoneReadingAnchor 书签，也停在最新回复底部", (tester) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(390, 844);
    addTearDown(tester.view.reset);
    messages = makeMessages(30);

    await tester
        .pumpWidget(wrapZh(const FlutterChatPage(botId: "bot", threadId: "t1")));
    await tester.pumpAndSettle();
    await tester.pump(const Duration(milliseconds: 450));
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);

    final controller = tester.widget<ListView>(find.byType(ListView).first).controller!;
    expect(controller.offset, closeTo(controller.position.minScrollExtent, 1.0),
        reason: "普通进会话不允许跳 phoneReadingAnchor(m10)，应停在回复末尾最底部，实际=${controller.offset}");
    final lastBottom = tester.getBottomLeft(
        find.text("第 30 条测试消息内容，用于撑起滚动区域并观察顶栏与贴底表现。")).dy;
    expect(lastBottom, lessThanOrEqualTo(844.0), reason: "最新回复底部必须完整可见");
  });

  testWidgets("取消侧滑返回后的回弹动画期间不拦截页面按钮点击", (tester) async {
    final key = GlobalKey();
    var taps = 0;
    var lastDrag = 0.0;
    await tester.pumpWidget(wrapZh(Material(
      child: PredictiveBackStep(
        key: key,
        enabled: true,
        onBack: () {},
        builder: (context, drag) {
          lastDrag = drag;
          final step = context.findAncestorStateOfType<PredictiveBackStepState>()!;
          return Center(
            child: AbsorbPointer(
              absorbing: step.isTrackingGesture,
              child: ElevatedButton(
                onPressed: () => taps++,
                child: const Text("可点按钮"),
              ),
            ),
          );
        },
      ),
    )));
    await tester.pumpAndSettle();
    final step = tester.state<PredictiveBackStepState>(find.byType(PredictiveBackStep));

    step.startGesture();
    step.updateGesture(0.6);
    await tester.pump();
    expect(step.isTrackingGesture, isTrue);
    await tester.tap(find.text("可点按钮"), warnIfMissed: false);
    await tester.pump();
    expect(taps, 0, reason: "手指按住拖动预览期间不响应点击");

    step.cancelGesture();
    await tester.pump();
    expect(step.isTrackingGesture, isFalse);
    expect(lastDrag, greaterThan(0), reason: "取消后视觉仍在弹簧回弹中");
    await tester.tap(find.text("可点按钮"), warnIfMissed: false);
    await tester.pump();
    expect(taps, 1, reason: "手指抬起取消后立即可点，不得等回弹结束");
    await tester.pumpAndSettle();
    expect(lastDrag, closeTo(0, 0.001));
  });
}
