import 'dart:async';
import 'dart:io';
import 'dart:ui' as ui;

import 'package:cupertino_ui/cupertino_ui.dart' as cupertino;
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_localizations/flutter_localizations.dart'
    hide GlobalMaterialLocalizations, GlobalCupertinoLocalizations;
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:openmausbot_flutter/main.dart' show WorkbenchPage;
import 'package:openmausbot_flutter/predictive_back.dart';

import 'predictive_back_test.dart' show sendBackGesture;

const _channel = MethodChannel('com.openmausbot.android/frontend');
const _frame = ValueKey('fixture-frame');
const _list = PageStorageKey('work-list');

class _Routes extends NavigatorObserver {
  int pushes = 0;
  @override
  void didPush(Route<dynamic> route, Route<dynamic>? previousRoute) {
    if (previousRoute != null) pushes++;
  }
}

class _Fixture {
  final routes = _Routes();
  final calls = <Map>[];
  final chats = <String>[];
  bool offline = false, detailError = false, moreError = false;
  Completer<void>? pending, slowDetail;
  int total = 12;
  int pageSize = 60;
  int offset = 0;
  int? revision;
  bool chinese = false;
  bool activeTask = false;
  bool collide = false;
  Iterable<Map> requests(String name) =>
      calls.where((c) => c['action'] == name);
  Map<String, Object?> task(int i) {
    final now = DateTime.now();
    final at = DateTime(now.year, now.month, now.day, 15, 42)
        .subtract(Duration(minutes: i * 17))
        .millisecondsSinceEpoch;
    const titles = [
      '核对行程中的酒店和车站',
      '整理产品访谈记录',
      '周报导出为 PDF',
      '同步设计稿批注',
      '归档已完成的任务',
      '规划下周学习时间',
      '课堂笔记整理',
      '整理图片和附件',
      '核对会议结论',
      '查找重复资料',
      '更新开发环境',
      '校对英文摘要',
    ];
    return {
      'botId': collide && i == 1 ? 'other' : 'lab',
      'botName': chinese ? ['旅行助手', '研究员', '写作助手'][i % 3] : 'Lab',
      'threadId': collide && i == 1 ? 't0' : 't$i',
      'updated': at,
      'title': chinese ? titles[i % titles.length] : 'Atlas job $i',
      'model': 'Moze',
      'status': chinese
          ? const [
              'waiting',
              'running',
              'done',
              'failed',
              'done',
              'done'
            ][i % 6]
          : activeTask && i == 0
              ? 'running'
              : 'done',
      if (chinese && i % 6 == 1) 'step': '归纳重点',
    };
  }

  Future<Object?> mock(MethodCall call) async {
    if (call.method != 'mozeWorkbench') throw StateError(call.method);
    final args = call.arguments as Map;
    calls.add(args);
    if (args['action'] == 'list') {
      if (pending != null) await pending!.future;
      final start = int.parse(args['cursor'] as String? ?? '0');
      if (offline || (moreError && start > 0)) {
        throw PlatformException(code: 'network', message: 'Offline');
      }
      return {
        'tasks': [
          for (var i = start; i < start + pageSize && i < total; i++)
            task(i + offset),
        ],
        'bots': [
          {'id': 'lab', 'name': 'Lab'},
          if (collide) {'id': 'other', 'name': 'Other'},
        ],
        'capabilities': {'listPages': 1},
        if (start + pageSize < total) 'cursor': '${start + pageSize}',
        'total': total,
        if (revision != null) 'revision': revision,
      };
    }
    if (args['action'] == 'detail') {
      if (detailError) {
        throw PlatformException(code: 'detail', message: 'Retry detail');
      }
      final i = args['botId'] == 'other'
          ? 1
          : int.parse((args['threadId'] as String).substring(1));
      if (slowDetail != null && i == 0) await slowDetail!.future;
      return {
        ...task(i),
        'handoffSource': {'origin': 'local'},
        'events': [
          {
            'id': 'm1',
            'at': (task(i)['updated'] as int) - 60000,
            'role': 'user',
            'kind': 'text',
            'text': chinese ? '请列出从酒店到车站的换乘路线。' : 'Request $i'
          },
          {
            'id': 'm2',
            'at': task(i)['updated'],
            'role': 'bot',
            'kind': 'text',
            'text': chinese ? '两段路线已整理，出发时间需要你确认。' : 'Result $i'
          },
        ],
      };
    }
    throw StateError('Unexpected command $args');
  }

  Future<void> start(WidgetTester t,
      {Size size = const Size(390, 844),
      bool mac = false,
      bool dark = false,
      double scale = 1,
      bool reduce = false,
      bool settle = true}) async {
    t.view.devicePixelRatio = 1;
    t.view.physicalSize = size;
    final messenger = t.binding.defaultBinaryMessenger;
    messenger.setMockMethodCallHandler(_channel, mock);
    addTearDown(() {
      messenger.setMockMethodCallHandler(_channel, null);
      t.view.resetDevicePixelRatio();
      t.view.resetPhysicalSize();
    });
    final router = PredictiveBackRouter();
    final colors = ColorScheme.fromSeed(
      seedColor: const Color(0xff4386d5),
      brightness: dark ? Brightness.dark : Brightness.light,
    ).copyWith(
      primary: dark ? const Color(0xff9bc4ff) : const Color(0xff285d9f),
      surface: dark ? const Color(0xff121419) : const Color(0xfff3f5f8),
      surfaceContainerLow: dark ? const Color(0xff191c22) : Colors.white,
      secondaryContainer:
          dark ? const Color(0xff27384d) : const Color(0xffdce8f8),
      outlineVariant: dark ? const Color(0xff30353e) : const Color(0xffe0e4ea),
    );
    await t.pumpWidget(RepaintBoundary(
      key: _frame,
      child: MaterialApp(
        debugShowCheckedModeBanner: false,
        navigatorObservers: [routes, router],
        locale: Locale(chinese ? 'zh' : 'en'),
        supportedLocales: const [Locale('en'), Locale('zh')],
        localizationsDelegates: const [
          GlobalMaterialLocalizations.delegate,
          GlobalWidgetsLocalizations.delegate,
          cupertino.GlobalCupertinoLocalizations.delegate,
        ],
        theme: ThemeData(
          platform: mac ? TargetPlatform.macOS : TargetPlatform.android,
          useMaterial3: true,
          colorScheme: colors,
          fontFamily: 'GoogleSans',
          fontFamilyFallback: const ['NotoSansSC', 'sans-serif'],
          pageTransitionsTheme: PageTransitionsTheme(builders: {
            ...const PageTransitionsTheme().builders,
            TargetPlatform.android:
                const MozePredictiveBackPageTransitionsBuilder(),
          }),
        ),
        builder: (context, child) => MediaQuery(
          data: MediaQuery.of(context).copyWith(
              textScaler: TextScaler.linear(scale), disableAnimations: reduce),
          child: PredictiveBackPopups(router: router, child: child!),
        ),
        home: Scaffold(
          appBar: chinese ? AppBar(title: const Text('任务中心')) : null,
          body: WorkbenchPage(
            active: true,
            onChat: (bot, id) async => chats.add('$bot/$id'),
            onRoute: (r) async => fail('unexpected route: $r'),
            onTemplate: (_) async => fail('unexpected template'),
          ),
        ),
      ),
    ));
    if (settle) await t.pumpAndSettle();
  }
}

Future<void> _shot(WidgetTester t, String name) async {
  final dir = Platform.environment['MOZE_WORKBENCH_SHOTS'];
  if (dir == null || dir.isEmpty) return;
  final boundary = t.renderObject<RenderRepaintBoundary>(find.byKey(_frame));
  await t.runAsync(() async {
    final image = await boundary.toImage(pixelRatio: 1.5);
    try {
      final bytes = await image.toByteData(format: ui.ImageByteFormat.png);
      await File('$dir/$name.png').writeAsBytes(bytes!.buffer.asUint8List());
    } finally {
      image.dispose();
    }
  });
}

Future<void> _fonts(WidgetTester t) async {
  if (!Platform.environment.containsKey('MOZE_WORKBENCH_SHOTS')) return;
  await t.runAsync(() async {
    for (final font in {
      'MaterialIcons': 'fonts/MaterialIcons-Regular.otf',
      'GoogleSans': 'assets/fonts/GoogleSans-Variable.ttf',
      'NotoSansSC': 'assets/fonts/NotoSansSC-Variable.ttf',
    }.entries) {
      final loader = FontLoader(font.key)..addFont(rootBundle.load(font.value));
      await loader.load();
    }
  });
}

void main() {
  testWidgets(
      'double open, mid-flight back, second visit and predictive cancel/commit',
      (t) async {
    final f = _Fixture();
    await f.start(t);
    final row = find.text('Atlas job 0');
    final tap = t.widget<InkWell>(find.byKey(const ValueKey('work-t0'))).onTap!;
    tap();
    tap();
    await t.pump();
    await t.pump(const Duration(milliseconds: 64));
    expect(f.routes.pushes, 1);
    expect(f.requests('detail'), hasLength(1));
    await t.binding.handlePopRoute();
    await t.pump(const Duration(milliseconds: 12));
    tap();
    await t.pumpAndSettle();
    expect(f.routes.pushes, 1);
    expect(row, findsOneWidget);
    await t.tap(row);
    await t.pumpAndSettle();
    expect(f.routes.pushes, 2);
    for (final cancel in [true, false]) {
      await sendBackGesture(t, 'startBackGesture');
      await sendBackGesture(t, 'updateBackGestureProgress', touchX: 140);
      await sendBackGesture(
          t, cancel ? 'cancelBackGesture' : 'commitBackGesture');
      await t.pumpAndSettle();
      expect(find.text('Task details'), cancel ? findsOneWidget : findsNothing);
    }
    expect(f.chats, isEmpty);
    await t.pumpWidget(const SizedBox());
  });

  testWidgets(
      'page 2, search, status, polling and exact return offset survive; deleted rows expire',
      (t) async {
    final f = _Fixture()
      ..total = 78
      ..activeTask = true;
    await f.start(t);
    await t.enterText(find.byKey(const ValueKey('work-search')), 'Atlas');
    await t.pumpAndSettle();
    final done = find.byKey(const ValueKey('work-filter-done'));
    await t.ensureVisible(done);
    await t.pumpAndSettle();
    await t.tap(done);
    await t.pumpAndSettle();
    final more = find.byKey(const ValueKey('more-workbench'));
    final scroll = find
        .descendant(of: find.byKey(_list), matching: find.byType(Scrollable))
        .first;
    await t.scrollUntilVisible(more, 475, scrollable: scroll);
    await t.pumpAndSettle();
    f.moreError = true;
    await t.tap(more);
    await t.pumpAndSettle();
    expect(find.text('Offline'), findsOneWidget);
    f.moreError = false;
    await t.tap(find.text('Retry'));
    await t.pumpAndSettle();
    final row = find.text('Atlas job 66');
    await t.scrollUntilVisible(row, 165, scrollable: scroll);
    await t.pumpAndSettle();
    final before = t.getTopLeft(row).dy;
    await t.tap(row);
    await t.pumpAndSettle();
    expect(find.text('Result 66'), findsOneWidget);
    await t.pageBack();
    await t.pumpAndSettle();
    await t.pump(const Duration(milliseconds: 350));
    await t.pumpAndSettle();
    expect(t.getTopLeft(row).dy, closeTo(before, .5));
    await t.pump(const Duration(seconds: 7));
    await t.pumpAndSettle();
    expect(t.getTopLeft(row).dy, closeTo(before, .5));
    expect(f.requests('list').last['cursor'], '60');
    f.total = 60;
    await t.pump(const Duration(seconds: 7));
    await t.pumpAndSettle();
    expect(row, findsNothing);
    t.state<ScrollableState>(scroll).position.jumpTo(0);
    await t.pumpAndSettle();
    expect(
        t
            .widget<TextField>(find.byKey(const ValueKey('work-search')))
            .controller!
            .text,
        'Atlas');
    expect(find.text('Atlas job 0'), findsNothing);
    expect(find.text('Atlas job 1'), findsOneWidget);
    await t.pumpWidget(const SizedBox());
  });

  testWidgets(
      'Mac switch with colliding ids, late first response, Esc, Cmd-F, Enter and chat',
      (t) async {
    final f = _Fixture()
      ..collide = true
      ..slowDetail = Completer<void>();
    await f.start(t, mac: true, size: const Size(1220, 800));
    await t.tap(find.text('Atlas job 0'));
    await t.pump();
    await t.tap(find.text('Atlas job 1'));
    await t.pumpAndSettle();
    f.slowDetail!.complete();
    await t.pumpAndSettle();
    expect(find.text('Result 1'), findsOneWidget);
    expect(find.text('Result 0'), findsNothing);
    expect(f.routes.pushes, 0);
    await t.sendKeyEvent(LogicalKeyboardKey.escape);
    await t.pumpAndSettle();
    expect(find.text('Task details'), findsNothing);
    await t.sendKeyDownEvent(LogicalKeyboardKey.metaLeft);
    await t.sendKeyEvent(LogicalKeyboardKey.keyF);
    await t.sendKeyUpEvent(LogicalKeyboardKey.metaLeft);
    await t.pumpAndSettle();
    expect(
        t
            .widget<TextField>(find.byKey(const ValueKey('work-search')))
            .focusNode!
            .hasFocus,
        isTrue);
    await t.enterText(find.byKey(const ValueKey('work-search')), 'Atlas job 1');
    await t.testTextInput.receiveAction(TextInputAction.search);
    await t.pumpAndSettle();
    expect(find.text('Result 1'), findsOneWidget);
    await t.tap(find.text('View result'));
    await t.pumpAndSettle();
    expect(f.chats, ['other/t0']);
    expect(find.byKey(_list), findsOneWidget);
    await t.pumpWidget(const SizedBox());
  });

  testWidgets(
      'Mac keyboard navigation and Esc during entry do not pop the shell',
      (t) async {
    final f = _Fixture();
    await f.start(t, mac: true, size: const Size(1100, 820));
    Focus.of(t.element(find.text('Atlas job 0'))).requestFocus();
    await t.pumpAndSettle();
    await t.sendKeyEvent(LogicalKeyboardKey.arrowDown);
    await t.pumpAndSettle();
    await t.sendKeyEvent(LogicalKeyboardKey.enter);
    await t.pump();
    await t.pump(const Duration(milliseconds: 64));
    expect(f.requests('detail').single['threadId'], 't1');
    await t.sendKeyEvent(LogicalKeyboardKey.escape);
    await t.pumpAndSettle();
    expect(find.text('Task details'), findsNothing);
    expect(find.byKey(_list), findsOneWidget);
    await t.tap(find.text('Atlas job 2'));
    await t.pumpAndSettle();
    await t.tap(find.byTooltip('Move to project'));
    await t.pumpAndSettle();
    expect(find.text('Unassigned'), findsOneWidget);
    await t.sendKeyEvent(LogicalKeyboardKey.escape);
    await t.pumpAndSettle();
    expect(find.text('Unassigned'), findsNothing);
    expect(find.byKey(_list), findsOneWidget);
    expect(f.chats, isEmpty);
    await t.pumpWidget(const SizedBox());
  });

  Future<Finder> secondPage(WidgetTester t) async {
    final scroller = find
        .descendant(of: find.byKey(_list), matching: find.byType(Scrollable))
        .first;
    final more = find.byKey(const ValueKey('more-workbench'));
    await t.scrollUntilVisible(more, 420, scrollable: scroller);
    await t.pumpAndSettle();
    await t.tap(more);
    await t.pumpAndSettle();
    final item = find.text('Atlas job 66');
    await t.scrollUntilVisible(item, 145, scrollable: scroller);
    await t.pumpAndSettle();
    return item;
  }

  testWidgets(
      'three new tasks before the visible selection preserve task y across refresh',
      (t) async {
    final f = _Fixture()
      ..total = 87
      ..activeTask = true
      ..revision = 1;
    await f.start(t);
    final item = await secondPage(t);
    final before = t.getTopLeft(item).dy;
    await t.tap(item);
    await t.pumpAndSettle();
    f.offset = -3;
    f.total += 3;
    f.revision = 2;
    await t.binding.handlePopRoute();
    await t.pumpAndSettle();
    await t.pump(const Duration(milliseconds: 450));
    await t.pumpAndSettle();
    expect(t.getTopLeft(item).dy, closeTo(before, .5));
    final count = f.requests('list').length;
    await t.pump(const Duration(seconds: 7));
    await t.pumpAndSettle();
    expect(f.requests('list').length, count + 1,
        reason:
            'Do not refetch a quiet tail under an identical signed boundary and revision.');
    expect(t.getTopLeft(item).dy, closeTo(before, .5));
    await t.pumpWidget(const SizedBox());
  });

  testWidgets(
      'Mac Cmd-F remounts an offscreen search; refresh expires a removed pane',
      (t) async {
    final f = _Fixture()..total = 80;
    await f.start(t, mac: true, size: const Size(1250, 850));
    final item = await secondPage(t);
    await t.tap(item);
    await t.pumpAndSettle();
    await t.sendKeyDownEvent(LogicalKeyboardKey.metaLeft);
    await t.sendKeyEvent(LogicalKeyboardKey.keyF);
    await t.sendKeyUpEvent(LogicalKeyboardKey.metaLeft);
    await t.pumpAndSettle();
    expect(
        t
            .widget<TextField>(find.byKey(const ValueKey('work-search')))
            .focusNode!
            .hasFocus,
        isTrue);
    expect(find.text('Result 66'), findsOneWidget);
    f.total = 1;
    await t.tap(find.byTooltip('Refresh').first);
    await t.pumpAndSettle();
    expect(find.text('Result 66'), findsNothing);
    expect(find.text('View result'), findsNothing);
    expect(find.text('Atlas job 0'), findsOneWidget);
    expect(f.chats, isEmpty);
    await t.pumpWidget(const SizedBox());
  });

  testWidgets(
      'overflowing filters expose a scroll thumb and key traversal reveals the last tab',
      (t) async {
    final f = _Fixture()..activeTask = true;
    await f.start(t, mac: true, size: const Size(820, 760), scale: 1.6);
    final bar = t
        .widget<Scrollbar>(find.byKey(const ValueKey('work-filter-scrollbar')));
    expect(bar.thumbVisibility, isTrue);
    expect(bar.controller!.position.maxScrollExtent, greaterThan(0));
    Focus.of(t.element(find.text('All  12'))).requestFocus();
    await t.pumpAndSettle();
    for (var step = 0; step < 4; step++) {
      await t.sendKeyEvent(LogicalKeyboardKey.arrowRight);
      await t.pumpAndSettle();
    }
    expect(bar.controller!.offset, greaterThan(0));
    expect(find.text('Done  11').hitTestable(), findsOneWidget);
    await t.sendKeyEvent(LogicalKeyboardKey.enter);
    await t.pumpAndSettle();
    expect(find.text('Atlas job 0'), findsNothing);
    expect(find.text('Atlas job 1'), findsOneWidget);
    await t.pumpWidget(const SizedBox());
  });

  testWidgets('initial error, retry, no matches, clearing, detail retry',
      (t) async {
    final f = _Fixture()
      ..pending = Completer<void>()
      ..offline = true;
    await f.start(t, settle: false);
    await t.pump();
    expect(find.byType(LinearProgressIndicator), findsOneWidget);
    f.pending!.complete();
    await t.pumpAndSettle();
    expect(find.text('Offline'), findsOneWidget);
    f.offline = false;
    await t.tap(find.text('Retry'));
    await t.pumpAndSettle();
    await t.enterText(find.byKey(const ValueKey('work-search')), 'missing');
    await t.pumpAndSettle();
    await t.tap(find.text('Clear filters'));
    await t.pumpAndSettle();
    f.detailError = true;
    await t.tap(find.text('Atlas job 1'));
    await t.pumpAndSettle();
    expect(find.text('Retry detail'), findsOneWidget);
    f.detailError = false;
    await t.tap(find.text('Retry'));
    await t.pumpAndSettle();
    expect(find.text('Result 1'), findsOneWidget);
    await t.pumpWidget(const SizedBox());
  });

  testWidgets('lazy list with 5000 rows builds the visible window only',
      (t) async {
    final f = _Fixture()
      ..pageSize = 5000
      ..total = 5000;
    await f.start(t);
    expect(find.textContaining('Atlas job').evaluate().length,
        inInclusiveRange(1, 22));
    expect(find.text('Atlas job 4999'), findsNothing);
    await t.pumpWidget(const SizedBox());
  });

  for (final variant in [
    ('android-list', const Size(390, 844), false, false, 1.0, false),
    ('android-wide', const Size(844, 390), false, true, 1.0, true),
    ('android-200', const Size(320, 640), false, false, 2.0, false),
    ('mac-split', const Size(1220, 800), true, true, 1.0, false),
    ('mac-820', const Size(820, 690), true, false, 1.0, true),
  ]) {
    testWidgets('synthetic preview: ${variant.$1}', (t) async {
      final f = _Fixture()..chinese = true;
      await _fonts(t);
      await f.start(t,
          size: variant.$2,
          mac: variant.$3,
          dark: variant.$4,
          scale: variant.$5,
          reduce: variant.$6);
      final first = find.text('核对行程中的酒店和车站');
      await _shot(t, variant.$1);
      if (first.hitTestable().evaluate().isEmpty) {
        await t.ensureVisible(first);
        await t.pumpAndSettle();
      }
      await t.tap(first);
      await t.pumpAndSettle();
      expect(f.routes.pushes, variant.$3 ? 0 : 1);
      expect(find.text('任务详情'), findsOneWidget);
      expect(t.takeException(), isNull);
      await _shot(t, '${variant.$1}-detail');
      if (variant.$3) {
        t.view.physicalSize = const Size(550, 750);
        await t.pumpAndSettle();
        expect(find.text('任务详情'), findsOneWidget);
        await t.tap(find.byTooltip('关闭详情'));
      } else {
        await t.binding.handlePopRoute();
      }
      await t.pumpAndSettle();
      expect(find.text('任务详情'), findsNothing);
      expect(first, findsOneWidget);
      if (variant.$1 == 'android-list') await _shot(t, 'android-return');
      await t.pumpWidget(const SizedBox());
    });
  }
}
