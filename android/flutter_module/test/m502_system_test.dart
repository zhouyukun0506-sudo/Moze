import 'dart:async';

import 'package:fl_clash/ui/surface.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:openmausbot_flutter/main.dart' show HiddenBotsPage;
import 'package:openmausbot_flutter/usage_traces_page.dart';
import 'package:openmausbot_flutter/widgets/moze_chat_inbox.dart';
import 'package:openmausbot_flutter/widgets/moze_product_components.dart';
import 'package:openmausbot_flutter/widgets/moze_settings_layout.dart';
import 'package:openmausbot_flutter/widgets/moze_theme.dart';

const _bridge = MethodChannel('com.openmausbot.android/frontend');
const _noticeKey = ValueKey('moze-passive-notice');

Widget _app(
  Widget page, {
  Brightness brightness = Brightness.light,
  bool black = false,
  double scale = 1,
  bool reduce = false,
  bool desktop = false,
  double keyboard = 0,
}) =>
    MaterialApp(
      theme: buildMozeTheme(brightness,
          amoled: black,
          platform: desktop ? TargetPlatform.macOS : TargetPlatform.android),
      scrollBehavior: const MozeScrollBehavior(),
      builder: (context, child) => MediaQuery(
        data: MediaQuery.of(context).copyWith(
          disableAnimations: reduce,
          textScaler: TextScaler.linear(scale),
          viewInsets: EdgeInsets.only(bottom: keyboard),
        ),
        child: child!,
      ),
      home: page,
    );

void _screen(WidgetTester t, [Size size = const Size(320, 640)]) {
  t.view.devicePixelRatio = 1;
  t.view.physicalSize = size;
  addTearDown(t.view.reset);
}

void main() {
  for (final (brightness, black) in [
    (Brightness.light, false),
    (Brightness.dark, false),
    (Brightness.dark, true),
  ]) {
    testWidgets(
        '502: 320dp 200% grouped surfaces, mixed scripts and partial usage: $brightness black=$black',
        (t) async {
      _screen(t);
      await t.pumpWidget(_app(
        Scaffold(
            body: ListView(
          padding: const EdgeInsets.all(12),
          children: [
            const SettingsGroup(
                child: Padding(
              padding: EdgeInsets.all(8),
              child: SettingsGroup(
                  child: Padding(
                padding: EdgeInsets.all(8),
                child: SettingsGroup(
                  child: Text('本机 Mac 12 · 手机 PKC110'),
                ),
              )),
            )),
            MozeUsageSummary(
              title: '本月用量 · Trial 001',
              reading: UsageReading.plan(const {
                'tokens': 123456789,
                'turns': 17,
                'unpricedTurns': 2,
                'cost': 1.27,
                'estimatedCost': .16,
              }),
            ),
          ],
        )),
        brightness: brightness,
        black: black,
        scale: 2,
      ));
      await t.pumpAndSettle();
      final theme = Theme.of(t.element(find.text('本月用量 · Trial 001')));
      expect(theme.textTheme.bodyMedium!.fontFamilyFallback,
          contains('NotoSansSC'));
      expect(theme.textTheme.labelMedium!.fontFeatures,
          contains(const FontFeature.tabularFigures()));
      expect(theme.dividerTheme.thickness, 0);
      expect(theme.dividerColor.a, closeTo(.14, .005));
      final levels = <SurfaceLevel>[
        SurfaceLevel.card,
        SurfaceLevel.block,
        SurfaceLevel.inset
      ];
      final grouping = find.byType(SettingsGroup);
      expect(grouping, findsNWidgets(3));
      for (var i = 0; i < levels.length; i++) {
        final material = t.widget<Material>(find
            .descendant(
              of: grouping.at(i),
              matching: find.byType(Material),
            )
            .first);
        final shape = material.shape! as RoundedSuperellipseBorder;
        expect(shape.borderRadius.resolve(TextDirection.ltr).topLeft.x,
            MozeStyle.corner(levels[i]));
        expect(material.color, levels[i].colorOf(theme.colorScheme));
        if (i > 0) {
          expect(MozeStyle.corner(levels[i]),
              lessThan(MozeStyle.corner(levels[i - 1])));
        }
      }
      if (black) expect(theme.scaffoldBackgroundColor, Colors.black);
      final partial = find.byWidgetPredicate(
          (w) => w is MozeFeedback && w.kind == MozeFeedbackKind.partial);
      await t.ensureVisible(partial);
      await t.pumpAndSettle();
      expect(t.getRect(partial).right, lessThanOrEqualTo(320));
      expect(t.getRect(partial).bottom, lessThanOrEqualTo(641));
      expect(find.text('123456789'), findsOneWidget);
      expect(find.text(r'$1.27'), findsOneWidget);
      expect(find.text(r'$0.00'), findsNothing);
      expect(t.takeException(), isNull);
    });
  }

  testWidgets(
      '502: short settings hint keeps a full spoken name and composing text when the pane grows',
      (t) async {
    _screen(t, const Size(900, 720));
    final focus = FocusNode();
    final input = TextEditingController();
    addTearDown(input.dispose);
    addTearDown(focus.dispose);
    Widget host(double width) => _app(
        Scaffold(
            body: SizedBox(
          width: width,
          child: MozeSearchField(
            controller: input,
            focusNode: focus,
            hint: 'Search settings',
            compactHint: 'Search',
            onChanged: (_) {},
          ),
        )),
        desktop: true,
        scale: 2);
    await t.pumpWidget(host(290));
    await t.pumpAndSettle();
    expect(find.text('Search'), findsOneWidget);
    expect(find.bySemanticsLabel(RegExp('Search settings')), findsOneWidget);
    await t.showKeyboard(find.byType(TextField));
    const value = TextEditingValue(
      text: '工作qu',
      selection: TextSelection.collapsed(offset: 4),
      composing: TextRange(start: 2, end: 4),
    );
    t.testTextInput.updateEditingValue(value);
    await t.pump();
    await t.pumpWidget(host(800));
    await t.pumpAndSettle();
    expect(input.value, value);
    expect(focus.hasFocus, isTrue);
    expect(t.widget<TextField>(find.byType(TextField)).decoration!.hintText,
        'Search settings');
    expect(t.takeException(), isNull);
  });

  testWidgets(
      '502: both run windows are fully on-screen without sideways scroll at 320dp and 200%',
      (t) async {
    _screen(t, const Size(320, 740));
    final messenger =
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    final days = <int>[];
    messenger.setMockMethodCallHandler(_bridge, (call) async {
      expect(call.method, 'getUsageTraces');
      days.add(call.arguments['days'] as int);
      return const {'roots': []};
    });
    addTearDown(() => messenger.setMockMethodCallHandler(_bridge, null));
    await t.pumpWidget(_app(const UsageTracesPage(),
        scale: 2, brightness: Brightness.dark, black: true));
    await t.pumpAndSettle();
    for (final label in ['Last 7 days', 'Last 30 days']) {
      final choice = find.text(label);
      final rect = t.getRect(choice);
      expect(rect.left, greaterThanOrEqualTo(0));
      expect(rect.right, lessThanOrEqualTo(320));
      expect(rect.bottom, lessThanOrEqualTo(740));
      await t.tap(choice);
      await t.pumpAndSettle();
    }
    expect(days, [30, 7, 30]);
    expect(t.takeException(), isNull);
  });

  for (final desktop in [false, true]) {
    testWidgets(
        '502: native controls and list targets have 44dp hit areas ($desktop)',
        (t) async {
      _screen(t);
      var taps = 0;
      await t.pumpWidget(_app(
          Scaffold(
              body: Column(children: [
            IconButton(onPressed: () => taps++, icon: const Icon(Icons.add)),
            TextButton(onPressed: () => taps++, child: const Text('Open')),
            OutlinedButton(onPressed: () => taps++, child: const Text('Edit')),
            FilledButton(onPressed: () => taps++, child: const Text('OK')),
            Switch(value: true, onChanged: (_) => taps++),
            ListTile(title: const Text('Phone'), onTap: () => taps++),
            MozeSettingRow(title: '状态', onTap: () => taps++),
          ])),
          desktop: desktop));
      for (final type in <Type>[
        IconButton,
        TextButton,
        OutlinedButton,
        FilledButton,
        Switch,
        ListTile,
        MozeSettingRow
      ]) {
        final target = find.byType(type);
        final box = t.getRect(target);
        expect(box.width, greaterThanOrEqualTo(44), reason: '$type width');
        expect(box.height, greaterThanOrEqualTo(44), reason: '$type height');
        final count = taps;
        await t.tapAt(box.topCenter.translate(0, 2));
        await t.pumpAndSettle();
        expect(taps, count + 1, reason: '$type edge hit');
      }
      expect(t.takeException(), isNull);
    });
  }

  testWidgets(
      '502: offline hidden bot state can retry at 200% in a short viewport',
      (t) async {
    _screen(t, const Size(320, 310));
    final messenger =
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    final pending = Completer<Object?>();
    var count = 0;
    messenger.setMockMethodCallHandler(_bridge, (call) async {
      expect(call.method, 'listHiddenBots');
      return ++count == 1 ? await pending.future : const [];
    });
    addTearDown(() => messenger.setMockMethodCallHandler(_bridge, null));
    await t.pumpWidget(_app(const HiddenBotsPage(), scale: 2, reduce: true));
    await t.pump();
    expect(t.widget<MozeFeedback>(find.byType(MozeFeedback)).kind,
        MozeFeedbackKind.loading);
    expect(find.byType(CircularProgressIndicator), findsNothing);
    pending.completeError(PlatformException(
        code: 'offline', message: 'Connection unavailable. Please try again.'));
    await t.pumpAndSettle();
    expect(t.widget<MozeFeedback>(find.byType(MozeFeedback)).kind,
        MozeFeedbackKind.error);
    final retry = find.byKey(const ValueKey('hidden-bots-retry'));
    await t.ensureVisible(retry);
    await t.pumpAndSettle();
    expect(t.getRect(retry).bottom, lessThanOrEqualTo(311));
    await t.tap(retry);
    await t.pumpAndSettle();
    expect(count, 2);
    expect(find.byKey(const ValueKey('hidden-bots-empty')), findsOneWidget);
    expect(t.takeException(), isNull);
  });

  testWidgets(
      '502: refreshing a trace window keeps its content; stale figures are labelled',
      (t) async {
    _screen(t, const Size(390, 900));
    final messenger =
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    final pending = Completer<Object?>();
    var count = 0;
    messenger.setMockMethodCallHandler(_bridge, (call) async {
      expect(call.method, 'getUsageTraces');
      if (++count == 2) return pending.future;
      return const {
        'roots': [
          {'id': 'run-1', 'title': 'Run Alpha', 'durationMs': 41, 'tokens': 834}
        ],
        'totals': {'durationMs': 41, 'tokens': 834, 'costUsd': 1.22},
      };
    });
    addTearDown(() => messenger.setMockMethodCallHandler(_bridge, null));
    await t.pumpWidget(_app(const UsageTracesPage()));
    await t.pumpAndSettle();
    final pos = t.getTopLeft(find.text('Run Alpha')).dy;
    await t.tap(find.byTooltip('Refresh'));
    await t.pump();
    expect(find.text('Run Alpha'), findsOneWidget);
    expect(
        t.getTopLeft(find.text('Run Alpha')).dy - pos, lessThanOrEqualTo(2.1));
    pending.completeError(PlatformException(code: 'lost', message: 'Offline'));
    await t.pumpAndSettle();
    expect(find.text('Run Alpha'), findsOneWidget);
    expect(t.widget<MozeFeedback>(find.byType(MozeFeedback)).kind,
        MozeFeedbackKind.partial);
    await t.tap(find.text('Try again'));
    await t.pumpAndSettle();
    expect(find.text('Offline'), findsNothing);
    expect(count, 3);
    expect(t.takeException(), isNull);
  });

  testWidgets(
      '502: bot status follows supplied data, pulse is finite and respects reduce motion',
      (t) async {
    _screen(t);
    Widget host({bool? online, bool running = false, bool reduce = false}) =>
        _app(
            Scaffold(
                body: MozeInboxRow(
              data: {
                'id': 'bot',
                if (online != null) 'online': online,
                'unreadCount': 124
              },
              title: '晨间助手 · App',
              subtitle: 'Task 73',
              identity: const Icon(Icons.person),
              text: (en, _) => en,
              isBot: true,
              activeLabel: running ? 'Running' : null,
              onOpen: () async {},
              onAction: (_) async {},
            )),
            scale: 2,
            reduce: reduce);
    await t.pumpWidget(host());
    expect(find.byType(MozePresenceMark), findsNothing);
    expect(find.bySemanticsLabel(RegExp('124 unread')), findsOneWidget);
    await t.pumpWidget(host(online: true));
    expect(find.byKey(const ValueKey('bot-online-mark')), findsOneWidget);
    await t.pumpWidget(host(online: true, running: true));
    final running = find.byKey(const ValueKey('bot-running-mark'));
    final normal = t.getRect(running).width;
    await t.pump(const Duration(milliseconds: 290));
    expect(t.getRect(running).width, greaterThan(normal));
    await t.pumpAndSettle();
    expect(t.getRect(running).width, closeTo(normal, .1));
    await t.pumpWidget(host(online: false, running: true, reduce: true));
    expect(
        find.descendant(
            of: find.byType(MozePresenceMark),
            matching: find.byType(TweenAnimationBuilder<double>)),
        findsNothing);
    expect(find.text('99+'), findsOneWidget);
    expect(t.takeException(), isNull);
  });

  testWidgets(
      '502: notices stay above IME, replace in place, let taps through and leave no stale route',
      (t) async {
    _screen(t);
    var taps = 0;
    final focus = FocusNode();
    addTearDown(focus.dispose);
    await t.pumpWidget(_app(
        Scaffold(
            body: Column(children: [
          GestureDetector(
            behavior: HitTestBehavior.opaque,
            onTap: () => taps++,
            child: const SizedBox(width: 320, height: 110),
          ),
          TextField(focusNode: focus),
        ])),
        keyboard: 260,
        scale: 2));
    await t.showKeyboard(find.byType(TextField));
    final ctx = t.element(find.byType(TextField));
    showMozeNotice(ctx, '保存成功');
    await t.pumpAndSettle();
    final top = t.getRect(find.byKey(_noticeKey));
    expect(top.bottom, lessThan(t.getRect(find.byType(TextField)).top));
    await t.tapAt(top.center);
    await t.pump();
    expect(taps, 1);
    expect(focus.hasFocus, isTrue);
    await t.pump(const Duration(milliseconds: 2400));
    showMozeNotice(ctx, '第二条');
    await t.pumpAndSettle();
    expect(find.byKey(_noticeKey), findsOneWidget);
    expect(find.text('保存成功'), findsNothing);
    expect(find.text('第二条'), findsOneWidget);
    Navigator.of(ctx).push(MaterialPageRoute<void>(
        builder: (_) => const Scaffold(body: Text('Route B'))));
    await t.pumpAndSettle();
    expect(find.byKey(_noticeKey, skipOffstage: false), findsNothing);
    Navigator.of(t.element(find.text('Route B'))).pop();
    await t.pumpAndSettle();
    expect(find.text('第二条'), findsNothing);
    expect(t.takeException(), isNull);
  });

  testWidgets(
      '502: passive notice auto-dismisses at reduced motion with no delayed frames',
      (t) async {
    _screen(t);
    await t.pumpWidget(_app(const Scaffold(body: Text('page')), reduce: true));
    final ctx = t.element(find.text('page'));
    showMozeNotice(ctx, '已复制');
    await t.pump();
    expect(find.text('已复制'), findsOneWidget);
    await t.pump(const Duration(milliseconds: 2500));
    await t.pumpAndSettle();
    expect(find.byKey(_noticeKey), findsNothing);
    expect(t.takeException(), isNull);
  });

  for (final reduced in [false, true]) {
    testWidgets(
        '502: Android bounds preserve scroll position through interrupted overscroll; reduced=$reduced',
        (t) async {
      _screen(t);
      final scroller = ScrollController();
      addTearDown(scroller.dispose);
      await t.pumpWidget(_app(
          Scaffold(
              body: ListView.builder(
            controller: scroller,
            itemCount: 60,
            itemExtent: 56,
            itemBuilder: (context, i) => Text('row $i'),
          )),
          reduce: reduced));
      final stretch = find.byType(StretchingOverscrollIndicator);
      expect(stretch, findsOneWidget);
      final boundary =
          find.ancestor(of: stretch, matching: find.byType(ClipRect)).first;
      final saved = t.element(boundary);
      final indicator = t.widget<StretchingOverscrollIndicator>(stretch);
      expect(indicator.clipBehavior, Clip.none);
      expect(
          indicator.notificationPredicate(ScrollEndNotification(
              metrics: scroller.position, context: t.element(stretch))),
          !reduced);
      final gesture = await t.startGesture(const Offset(144, 120));
      await gesture.moveBy(const Offset(0, 240));
      await t.pump(const Duration(milliseconds: 26));
      expect(scroller.offset, 0);
      await gesture.moveBy(const Offset(0, -190));
      await t.pump(const Duration(milliseconds: 40));
      expect(scroller.offset, greaterThan(0));
      await gesture.up();
      await t.pumpAndSettle();
      expect(t.element(boundary), same(saved));
      scroller.jumpTo(scroller.position.maxScrollExtent);
      await t.drag(find.byType(ListView), const Offset(0, -100));
      await t.pumpAndSettle();
      expect(scroller.offset, scroller.position.maxScrollExtent);
      expect(t.takeException(), isNull);
    });
  }
}
