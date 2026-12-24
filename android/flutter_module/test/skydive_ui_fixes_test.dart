import 'dart:async';
import 'dart:convert';

import 'package:fl_clash/ui/liquid_glass.dart';
import 'package:fl_clash/ui/surface.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:openmausbot_flutter/chat_composer_layout.dart';
import 'package:openmausbot_flutter/features/iui/iui_card.dart';
import 'package:openmausbot_flutter/features/v070/v070_schedule_view.dart';
import 'package:openmausbot_flutter/main.dart'
    show
        ConnectedAppsPage,
        FloatingDock,
        FlutterChatPage,
        FlutterDataPage,
        HomeShell,
        SuperBrainDetailSheet;
import 'package:openmausbot_flutter/widgets/chat_ui_components.dart';
import 'package:openmausbot_flutter/widgets/mobile_chrome.dart';
import 'package:openmausbot_flutter/widgets/moze_appearance.dart';
import 'package:openmausbot_flutter/widgets/moze_attention_center.dart';
import 'package:openmausbot_flutter/widgets/moze_desktop_chat_split.dart';
import 'package:openmausbot_flutter/widgets/moze_liquid_surface.dart';
import 'package:openmausbot_flutter/widgets/moze_startup.dart';
import 'package:openmausbot_flutter/widgets/moze_theme.dart';

const _native = MethodChannel('com.openmausbot.android/frontend');
const _events = MethodChannel('com.openmausbot.android/frontend/chat-events');

Widget _zhWrap(Widget child,
        {ThemeData? theme, Widget Function(Widget)? builder}) =>
    MaterialApp(
      locale: const Locale('zh'),
      supportedLocales: const [Locale('en'), Locale('zh')],
      localizationsDelegates: GlobalMaterialLocalizations.delegates,
      theme: theme,
      builder: (context, inner) => builder == null ? inner! : builder(inner!),
      home: child,
    );

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('mobile chat composer glass', () {
    Widget host({
      required double width,
      required TextEditingController controller,
      required FocusNode focus,
      required ValueNotifier<bool> followBottom,
      bool glass = true,
      bool floating = true,
      bool expanded = false,
      bool highContrast = false,
      bool disableAnimations = false,
    }) {
      final theme = buildMozeTheme(
        Brightness.light,
        amoled: false,
        platform: TargetPlatform.android,
      );
      return MaterialApp(
        theme: theme,
        builder: (context, child) => MediaQuery(
          data: MediaQuery.of(context).copyWith(
            highContrast: highContrast,
            disableAnimations: disableAnimations,
          ),
          child: LiquidGlassScope(
            enabled: glass,
            quality: LiquidGlassQuality.ultra,
            child: LiquidGlassHost(enabled: glass, child: child!),
          ),
        ),
        home: Scaffold(
          body: Align(
            alignment: Alignment.bottomCenter,
            child: SizedBox(
              width: width,
              child: ChatComposerLayout(
                floating: floating,
                focusNode: focus,
                trailingReserveListenable: followBottom,
                invertTrailingReserve: true,
                trailingReserveWidth: 58,
                availableHeight: 600,
                tools: const Icon(Icons.add),
                contextRows: expanded ? const [SizedBox(height: 72)] : const [],
                field: TextField(controller: controller, focusNode: focus),
                action: const SizedBox.square(dimension: 48),
              ),
            ),
          ),
        ),
      );
    }

    testWidgets(
        'trailing reserve width animation keeps clip, focus edge and shape in sync',
        (tester) async {
      final controller = TextEditingController();
      final focus = FocusNode();
      final followBottom = ValueNotifier<bool>(false);
      addTearDown(() {
        controller.dispose();
        focus.dispose();
        followBottom.dispose();
      });

      await tester.pumpWidget(host(
        width: 390,
        controller: controller,
        focus: focus,
        followBottom: followBottom,
      ));
      await tester.pump();
      final glassFinder = find.byType(LiquidGlass);
      expect(glassFinder, findsOneWidget);
      final surfaceFinder = find.byType(MozeLiquidSurface);
      expect(surfaceFinder, findsOneWidget);
      final initialRect = tester.getRect(glassFinder);
      expect(initialRect.width, lessThan(330));
      final initialShape = (tester.widget<LiquidGlass>(glassFinder).clipper!
              as ShapeBorderClipper)
          .shape;
      expect(initialShape, isA<RoundedSuperellipseBorder>());

      // Start the focus edge animation, then expand the composer mid-flight.
      focus.requestFocus();
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 30));
      followBottom.value = true;
      await tester.pump();

      var previousWidth = initialRect.width;
      for (var frame = 0; frame < 8; frame++) {
        await tester.pump(const Duration(milliseconds: 20));
        expect(tester.takeException(), isNull);
        final rect = tester.getRect(glassFinder);
        expect(rect.width, greaterThanOrEqualTo(previousWidth - 0.05));
        previousWidth = rect.width;
        final glass = tester.widget<LiquidGlass>(glassFinder);
        final clipper = glass.clipper! as ShapeBorderClipper;
        final path = clipper.getClip(rect.size);
        expect(path.getBounds().width, closeTo(rect.width, .5));
        expect(path.getBounds().height, closeTo(rect.height, .5));
        expect(
          (clipper.shape as RoundedSuperellipseBorder).borderRadius,
          (initialShape as RoundedSuperellipseBorder).borderRadius,
        );
        final foreground = tester.getRect(find.descendant(
          of: surfaceFinder,
          matching: find.byWidgetPredicate((widget) =>
              widget is DecoratedBox &&
              widget.position == DecorationPosition.foreground),
        ));
        expect(foreground.width, closeTo(rect.width, .5));
        expect(foreground.height, closeTo(rect.height, .5));
      }

      await tester.pumpAndSettle();
      final finalRect = tester.getRect(glassFinder);
      expect(finalRect.width, greaterThan(initialRect.width + 40));
      expect(finalRect.width, closeTo(362, 1.0));
      expect(tester.takeException(), isNull);

      // Focus is now settled on a thinner edge than idle while keeping the
      // glass shape aligned with the final width.
      final foreground = tester.widget<DecoratedBox>(find.descendant(
        of: surfaceFinder,
        matching: find.byWidgetPredicate((widget) =>
            widget is DecoratedBox &&
            widget.position == DecorationPosition.foreground),
      ));
      final settledShape = (foreground.decoration as ShapeDecoration).shape
          as RoundedSuperellipseBorder;
      expect(settledShape.side.width, closeTo(1.0, .01));
      expect(settledShape.side.color.a, greaterThan(.18));
    });

    testWidgets('solid and high-contrast fallbacks keep the same layout',
        (tester) async {
      final controller = TextEditingController();
      final focus = FocusNode();
      final followBottom = ValueNotifier<bool>(true);
      addTearDown(() {
        controller.dispose();
        focus.dispose();
        followBottom.dispose();
      });
      await tester.pumpWidget(host(
        width: 280,
        controller: controller,
        focus: focus,
        followBottom: followBottom,
        glass: false,
      ));
      await tester.pump();
      expect(find.byType(LiquidGlass), findsNothing);
      expect(find.byType(TextField), findsOneWidget);
      await tester.pumpWidget(host(
        width: 280,
        controller: controller,
        focus: focus,
        followBottom: followBottom,
        glass: true,
        highContrast: true,
      ));
      await tester.pump();
      expect(find.byType(LiquidGlass), findsNothing);
      await tester.pumpWidget(host(
        width: 280,
        controller: controller,
        focus: focus,
        followBottom: followBottom,
        glass: true,
        floating: false,
      ));
      await tester.pump();
      expect(find.byType(LiquidGlass), findsNothing);
      expect(tester.takeException(), isNull);
    });
  });

  group('message action row glass', () {
    testWidgets('glass padding preserves measured labels without truncation',
        (tester) async {
      tester.view.devicePixelRatio = 1;
      tester.view.physicalSize = const Size(390, 844);
      addTearDown(tester.view.reset);
      await tester.pumpWidget(_zhWrap(
        Scaffold(
          body: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 16),
            child: ChatMessageActionRow(
              text: '回复正文',
              onReply: () {},
              onRetry: () {},
              onHumanize: () {},
              onMore: (_) {},
            ),
          ),
        ),
        theme: buildMozeTheme(
          Brightness.light,
          amoled: false,
          platform: TargetPlatform.android,
        ),
        builder: (child) => LiquidGlassScope(
          enabled: true,
          quality: LiquidGlassQuality.ultra,
          child: LiquidGlassHost(enabled: true, child: child),
        ),
      ));
      await tester.pumpAndSettle();
      expect(
        find.descendant(
          of: find.byType(ChatMessageActionRow),
          matching: find.byType(MozeLiquidSurface),
        ),
        findsOneWidget,
      );
      for (final label in ['复制', '回复', '重试', '说人话', '更多']) {
        final finder = find.text(label);
        expect(finder, findsOneWidget, reason: '$label should be visible');
        final paragraph = tester.renderObject<RenderParagraph>(finder);
        expect(paragraph.didExceedMaxLines, isFalse,
            reason: '$label should not be ellipsized when it fits');
      }
      expect(tester.takeException(), isNull);
    });

    testWidgets('glass actions fold only actions that do not fit',
        (tester) async {
      tester.view.devicePixelRatio = 1;
      tester.view.physicalSize = const Size(300, 700);
      addTearDown(tester.view.reset);
      await tester.pumpWidget(_zhWrap(
        Scaffold(
          body: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 16),
            child: ChatMessageActionRow(
              text: '窄屏回复',
              onReply: () {},
              onRetry: () {},
              onHumanize: () {},
              onMore: (_) {},
            ),
          ),
        ),
        theme: buildMozeTheme(
          Brightness.light,
          amoled: false,
          platform: TargetPlatform.android,
        ),
        builder: (child) => LiquidGlassScope(
          enabled: true,
          quality: LiquidGlassQuality.ultra,
          child: LiquidGlassHost(enabled: true, child: child),
        ),
      ));
      await tester.pumpAndSettle();
      expect(find.text('说人话'), findsNothing);
      for (final label in ['复制', '回复', '重试', '更多']) {
        final finder = find.text(label);
        expect(finder, findsOneWidget);
        expect(tester.renderObject<RenderParagraph>(finder).didExceedMaxLines,
            isFalse,
            reason: '$label should not be truncated');
      }
      expect(tester.takeException(), isNull);
    });
  });

  group('IUI action prompt and narrow rows', () {
    testWidgets('action prompt is visible before tap and the button sends it',
        (tester) async {
      String? sent;
      await tester.pumpWidget(_zhWrap(Scaffold(
        body: SingleChildScrollView(
          child: FlutterIuiCard(
            messageId: 'm1',
            rev: 0,
            onPress: (_, __) async {},
            onPrompt: (value) => sent = value,
            root: const {
              'kind': 'cards',
              'cards': [
                {
                  'title': '随时可用',
                  'fields': [
                    {'label': '范围', 'value': '今日事项'},
                  ],
                  'actionPrompt': '帮我看看今天有什么要处理的',
                }
              ],
            },
          ),
        ),
      )));
      await tester.pumpAndSettle();
      expect(find.text('帮我看看今天有什么要处理的'), findsOneWidget);
      expect(find.textContaining('发送'), findsWidgets);
      await tester.tap(find.text('发送请求'));
      expect(sent, '帮我看看今天有什么要处理的');
    });

    testWidgets('narrow kv card stacks label over value; wide keeps columns',
        (tester) async {
      Map<String, Object?> card() => const {
            'kind': 'kv',
            'items': [
              {
                'label': '模型来源与配置',
                'value': '一个很长的值需要完整换行显示而不是挤在右半边',
                'copyable': true,
              }
            ],
          };
      await tester.pumpWidget(_zhWrap(Center(
        child: SizedBox(
          width: 320,
          child: FlutterIuiCard(
            messageId: 'kv-narrow',
            rev: 0,
            onPress: (_, __) async {},
            onPrompt: (_) {},
            root: card(),
          ),
        ),
      )));
      await tester.pumpAndSettle();
      final label = tester.getRect(find.text('模型来源与配置'));
      final value = tester.getRect(find.textContaining('一个很长的值'));
      expect(value.top, greaterThanOrEqualTo(label.bottom));
      expect(value.left, closeTo(label.left, 1));

      await tester.pumpWidget(_zhWrap(Center(
        child: SizedBox(
          width: 680,
          child: FlutterIuiCard(
            messageId: 'kv-wide',
            rev: 0,
            onPress: (_, __) async {},
            onPrompt: (_) {},
            root: card(),
          ),
        ),
      )));
      await tester.pumpAndSettle();
      final wideLabel = tester.getRect(find.text('模型来源与配置'));
      final wideValue = tester.getRect(find.textContaining('一个很长的值'));
      expect(wideValue.top, closeTo(wideLabel.top, 2));
      expect(wideValue.left, greaterThan(wideLabel.right));
    });
  });

  group('startup and attention scope', () {
    testWidgets('secondary route windows skip the cold launch cover',
        (tester) async {
      final page = Completer<Widget>();
      await tester.pumpWidget(MozeStartup(
        showCover: false,
        load: () => page.future,
      ));
      await tester.pump();
      expect(find.byKey(const ValueKey('moze-startup-cover')), findsNothing);
      expect(find.byKey(const ValueKey('moze-startup-placeholder')),
          findsOneWidget);
      page.complete(const Text('route page'));
      await tester.pump();
      await tester.pump();
      expect(find.text('route page'), findsOneWidget);
      expect(find.byKey(const ValueKey('moze-startup-cover')), findsNothing);
    });

    test('route survives appearance failure and times out independently',
        () async {
      const route = '{"page":"chat","botId":"b1"}';
      final failedAppearance = await resolveMozeLaunchWindow(
        page: Future<String?>.value(route),
        appearance: Future<Map<String, Object?>?>.error(
            StateError('appearance unavailable')),
        platformBrightness: Brightness.dark,
      );
      expect(failedAppearance.page, route);
      expect(failedAppearance.placeholderColor, const Color(0xff101012));

      final never = Completer<Map<String, Object?>?>();
      final watch = Stopwatch()..start();
      final slowAppearance = await resolveMozeLaunchWindow(
        page: Future<String?>.value(route),
        appearance: never.future,
        platformBrightness: Brightness.light,
        timeout: const Duration(milliseconds: 30),
      );
      watch.stop();
      expect(slowAppearance.page, route);
      expect(slowAppearance.placeholderColor, const Color(0xfff4f4f6));
      expect(watch.elapsed, lessThan(const Duration(seconds: 1)));

      final failedPage = await resolveMozeLaunchWindow(
        page: Future<String?>.error(StateError('channel unavailable')),
        appearance: Future<Map<String, Object?>?>.value({'mode': 'dark'}),
        platformBrightness: Brightness.light,
        timeout: const Duration(milliseconds: 30),
      );
      expect(failedPage.page, isNull);

      final light = await resolveMozeLaunchWindow(
        page: Future<String?>.value(route),
        appearance: Future<Map<String, Object?>?>.value({'mode': 'light'}),
        platformBrightness: Brightness.dark,
      );
      expect(light.page, route);
      expect(light.placeholderColor, const Color(0xfff4f4f6));
    });

    testWidgets('stale inbox source still raises freshness warning',
        (tester) async {
      const states = {
        MozeAttentionSource.messages:
            MozeAttentionSourceState(status: MozeAttentionSourceStatus.ready),
        MozeAttentionSource.workbench:
            MozeAttentionSourceState(status: MozeAttentionSourceStatus.ready),
        MozeAttentionSource.inbox:
            MozeAttentionSourceState(status: MozeAttentionSourceStatus.stale),
      };
      await tester.pumpWidget(_zhWrap(Scaffold(
        body: MozeAttentionEntry(
          text: (en, zh) => zh,
          counts: const MozeAttentionCounts(
            items: 0,
            conversations: 0,
            unread: 0,
            pending: 0,
            approvals: 0,
            messages: 0,
            tasks: 0,
            snoozed: 0,
          ),
          sourceStates: states,
          scope: MozeAttentionEntryScope.outsideInbox,
          onOpen: () {},
        ),
      )));
      await tester.pump();
      expect(find.text('待处理状态未完整更新'), findsOneWidget);
      expect(find.textContaining('部分来源未更新'), findsOneWidget);
    });

    testWidgets('inbox attention entry labels its separate scope',
        (tester) async {
      const ready = {
        MozeAttentionSource.messages:
            MozeAttentionSourceState(status: MozeAttentionSourceStatus.ready),
        MozeAttentionSource.workbench:
            MozeAttentionSourceState(status: MozeAttentionSourceStatus.ready),
      };
      await tester.pumpWidget(_zhWrap(Scaffold(
        body: MozeAttentionEntry(
          text: (en, zh) => zh,
          counts: const MozeAttentionCounts(
            items: 2,
            conversations: 2,
            unread: 0,
            pending: 1,
            approvals: 1,
            messages: 1,
            tasks: 1,
            snoozed: 0,
          ),
          sourceStates: ready,
          scope: MozeAttentionEntryScope.outsideInbox,
          onOpen: () {},
        ),
      )));
      await tester.pump();
      expect(find.text('工作台与待发消息 · 2 项待确认'), findsOneWidget);
      expect(find.textContaining('不计入下方收件箱筛选'), findsOneWidget);
    });
  });

  group('inbox scope, empty copy and title cleanup', () {
    testWidgets(
        'tabs, scoped attention entry, attachment title and running empty state',
        (tester) async {
      tester.view.devicePixelRatio = 1;
      tester.view.physicalSize = const Size(430, 900);
      addTearDown(tester.view.reset);
      final messenger = tester.binding.defaultBinaryMessenger;
      messenger.setMockMethodCallHandler(_native, (call) async {
        switch (call.method) {
          case 'getHomeSnapshot':
            return {'running': true, 'engines': 1, 'bots': [], 'threads': []};
          case 'getSurfaceSnapshot':
            final surface = (call.arguments as Map)['surface'];
            if (surface == 'inbox') {
              return {
                'unreadCount': 2,
                'needsYou': [
                  {
                    'id': 'need-1',
                    'requestId': 'req-1',
                    'kind': 'approval',
                    'title': '待确认审批',
                    'text': '核对报价单范围',
                    'ownerKind': 'bot',
                    'ownerId': 'b1',
                    'ownerName': 'Bot',
                    'botId': 'b1',
                    'threadId': 't1',
                    'unread': false,
                  }
                ],
                'activity': [],
                'conversations': [
                  {
                    'ownerKind': 'bot',
                    'ownerId': 'b1',
                    'ownerName': 'Bot',
                    'botId': 'b1',
                    'threadId': 't1',
                    'title':
                        '<attached-file path="/Users/x/private/report.pdf" name="report.pdf" />',
                    'unread': true,
                    'working': false,
                    'updatedAt': 1700000000000,
                  },
                  {
                    'ownerKind': 'bot',
                    'ownerId': 'b1',
                    'ownerName': 'Bot',
                    'botId': 'b1',
                    'threadId': 't2',
                    'title': '普通会话',
                    'unread': true,
                    'working': false,
                    'updatedAt': 1700000000001,
                  },
                ],
              };
            }
            if (surface == 'routines') {
              return {'routines': [], 'runs': []};
            }
            return {};
          case 'mozeWorkbench':
            return {
              'tasks': [
                {
                  'botId': 'b1',
                  'threadId': 't1',
                  'title': '待确认任务',
                  'botName': 'Bot',
                  'status': 'failed',
                  'updated': 1700000000000,
                }
              ],
              'notices': [],
              'reviews': [],
            };
          case 'getLanguage':
            return 'zh';
          case 'getAppearance':
            return {'mode': 'light'};
          case 'getActiveWorkspace':
            return {'mode': 'local'};
          case 'getComputerConnections':
            return <Object?>[];
          case 'getWidgetState':
            return <String, Object?>{};
          case 'setWidgetState':
            return null;
          default:
            return null;
        }
      });
      addTearDown(() => messenger.setMockMethodCallHandler(_native, null));
      await tester.pumpWidget(MaterialApp(
        locale: const Locale('zh'),
        supportedLocales: const [Locale('en'), Locale('zh')],
        localizationsDelegates: GlobalMaterialLocalizations.delegates,
        theme: buildMozeTheme(
          Brightness.light,
          amoled: false,
          platform: TargetPlatform.android,
        ),
        home: HomeShell(
          onThemeChanged: (_) {},
          appearanceMode: 'light',
          language: 'zh',
          onLanguageChanged: (_) {},
        ),
      ));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 350));
      final dock = tester.widget<FloatingDock>(find.byType(FloatingDock));
      expect(dock.labels[1], '工作台');
      await tester.tap(find.descendant(
          of: find.byType(FloatingDock), matching: find.text('工作台')));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 350));
      await tester.tap(find.text('收件箱'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 350));
      await tester.pump(const Duration(milliseconds: 350));
      expect(find.text('待处理'), findsWidgets);
      expect(find.text('未读'), findsOneWidget);
      expect(find.text('运行中'), findsOneWidget);
      expect(find.text('(0)'), findsOneWidget);
      expect(find.text('(1)'), findsOneWidget);
      expect(find.text('(2)'), findsOneWidget);
      expect(find.text('工作台与待发消息 · 1 项待确认'), findsOneWidget);
      expect(find.text('文件附件'), findsOneWidget);
      expect(find.textContaining('attached-file'), findsNothing);
      await tester.tap(find.text('运行中'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 350));
      expect(find.text('当前没有运行中的会话。'), findsOneWidget);
      // Tab counts stay absolute when the visible list is filtered.
      expect(find.text('(1)'), findsOneWidget);
      expect(find.text('(2)'), findsOneWidget);
      expect(find.text('(0)'), findsOneWidget);
      await tester.tap(find.text('未读'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 350));
      expect(find.text('普通会话'), findsOneWidget);
      expect(find.text('(1)'), findsOneWidget);
      expect(find.text('(2)'), findsOneWidget);
      expect(find.text('(0)'), findsOneWidget);
    });
  });

  group('file manager localization and duplicate skill names', () {
    testWidgets(
        'workspace header and duplicate SKILL.md rows are readable in Chinese',
        (tester) async {
      tester.view.devicePixelRatio = 1;
      tester.view.physicalSize = const Size(430, 900);
      addTearDown(tester.view.reset);
      final messenger = tester.binding.defaultBinaryMessenger;
      messenger.setMockMethodCallHandler(_native, (call) async {
        switch (call.method) {
          case 'getActiveWorkspace':
            return {'mode': 'local', 'workspaceEpoch': 3};
          case 'getSurfaceSnapshot':
            const root = '/synthetic/alpha';
            Map<String, Object?> item(String rel) => {
                  'name': rel.split('/').last,
                  'path': '$root/$rel',
                  'size': 42,
                  'modified': 201,
                  'origin': 'skills/demo',
                  'originKind': 'workspace',
                  'mime': 'text/markdown',
                  'isText': true,
                };
            return {
              'workspaceRoot': root,
              'workspaceId': 'a',
              'workspaceName': 'This device',
              'files': [
                item('skills/daily-action-brief/SKILL.md'),
                item('skills/release-notes/SKILL.md'),
              ],
              'fileOps': ['copy', 'move', 'rename', 'trash', 'restore'],
              'trashedFiles': <Object?>[],
            };
          default:
            return null;
        }
      });
      addTearDown(() => messenger.setMockMethodCallHandler(_native, null));
      await tester.pumpWidget(_zhWrap(
        FlutterDataPage(
          surface: 'files',
          bots: const [],
          onOpenChat: (_, __) async {},
        ),
        theme: buildMozeTheme(
          Brightness.light,
          amoled: false,
          platform: TargetPlatform.android,
        ),
      ));
      await tester.pumpAndSettle();
      expect(find.text('本机 · 2'), findsOneWidget);
      expect(find.text('This device · 2'), findsNothing);
      expect(find.text('daily-action-brief/SKILL.md'), findsOneWidget);
      expect(find.text('release-notes/SKILL.md'), findsOneWidget);
    });
  });

  group('connected apps localization', () {
    testWidgets('Chinese categories and app descriptions are localized',
        (tester) async {
      final messenger = tester.binding.defaultBinaryMessenger;
      messenger.setMockMethodCallHandler(_native, (call) async {
        if (call.method == 'getActiveWorkspace') return {'mode': 'local'};
        if (call.method == 'getFeatures') return {'features': []};
        if (call.method != 'connectedAppsAction') return null;
        final args = call.arguments as Map;
        final op = args['operation'] as String;
        dynamic data;
        switch (op) {
          case 'catalog':
            data = {
              'configured': true,
              'source': 'api',
              'mode': 'self-hosted',
              'cards': [
                {
                  'slug': 'slack',
                  'label': 'Slack',
                  'blurb': 'Post updates and read channels',
                  'categories': ['Communication', 'Automation'],
                },
                {
                  'slug': 'gmail',
                  'label': 'Gmail',
                  'blurb': 'Read and send email',
                  'categories': ['Analytics'],
                },
              ],
              'pagination': {'complete': true},
            };
          case 'inventory':
            data = {
              'services': <String, Object?>{},
              'inventoryComplete': true,
              'credentialStore': 'ok',
            };
          case 'mcpServers':
            data = {'servers': <Object?>[]};
          case 'keys':
            data = {
              'composio': {'configured': true}
            };
          default:
            data = {'state': 'not-connected', 'accounts': <Object?>[]};
        }
        return jsonEncode({'ok': true, 'data': data});
      });
      addTearDown(() => messenger.setMockMethodCallHandler(_native, null));
      await tester.pumpWidget(_zhWrap(const ConnectedAppsPage()));
      await tester.pumpAndSettle();
      expect(find.text('沟通'), findsWidgets);
      expect(find.text('自动化'), findsWidgets);
      expect(find.text('分析'), findsWidgets);
      expect(find.text('在频道发布动态并读取消息'), findsOneWidget);
      expect(find.text('读取和发送邮件'), findsOneWidget);
      expect(find.text('Post updates and read channels'), findsNothing);
      expect(find.text('Read and send email'), findsNothing);
    });
  });

  group('chat page menus and labels', () {
    Future<void> mountChat(
      WidgetTester tester, {
      required Map<String, Object?> Function() snapshot,
      List<Map<String, Object?>> models = const [],
      Future<Object?> Function()? modelsReader,
      Size size = const Size(390, 844),
    }) async {
      tester.view.devicePixelRatio = 1;
      tester.view.physicalSize = size;
      addTearDown(tester.view.reset);
      final messenger = tester.binding.defaultBinaryMessenger;
      messenger.setMockMethodCallHandler(_events, (_) async => null);
      messenger.setMockMethodCallHandler(_native, (call) async {
        switch (call.method) {
          case 'getChatSnapshot':
            return snapshot();
          case 'getChatModels':
            return modelsReader != null ? await modelsReader() : models;
          case 'getChatDraft':
            return null;
          case 'getChatAttachmentsDraft':
            return <Object?>[];
          case 'getActiveWorkspace':
            return {'mode': 'local'};
          case 'readWidgetState':
            return null;
          default:
            return null;
        }
      });
      addTearDown(() {
        messenger.setMockMethodCallHandler(_native, null);
        messenger.setMockMethodCallHandler(_events, null);
      });
      await tester.pumpWidget(_zhWrap(
        FlutterChatPage(botId: 'b1', threadId: 't1'),
        theme: buildMozeTheme(
          Brightness.light,
          amoled: false,
          platform: TargetPlatform.android,
        ),
        builder: (child) => LiquidGlassScope(
          enabled: true,
          quality: LiquidGlassQuality.ultra,
          child: LiquidGlassHost(enabled: true, child: child),
        ),
      ));
      await tester.pumpAndSettle();
    }

    Map<String, Object?> baseSnapshot({List<Map<String, Object?>>? messages}) =>
        {
          'ownerName': 'eMoze',
          'botId': 'b1',
          'threadId': 't1',
          'botProfile': {'id': 'b1', 'name': 'eMoze', 'color': 'blue'},
          'threads': [
            {'threadId': 't1', 'title': 'Main', 'archived': false},
          ],
          'messages': messages ?? <Object?>[],
          'busy': false,
          'showToolCalls': false,
          'engine': 'deepseek-v4.1-flash',
          'modelInstanceId': 'opencodeGo',
          'modelId': 'opencode-go/deepseek-v4.1-flash',
        };

    testWidgets('model header resolves readable label and model sheet is glass',
        (tester) async {
      await mountChat(
        tester,
        snapshot: baseSnapshot,
        models: const [
          {
            'driverKind': 'opencodeGo',
            'instanceId': 'opencodeGo',
            'instanceLabel': 'Go',
            'modelId': 'opencode-go/deepseek-v4.1-flash',
            'modelLabel': 'Go · DeepSeek V4.1 Flash 1214',
            'variants': <Object?>[],
            'effortLevels': <Object?>[],
          },
        ],
      );
      expect(find.text('Go · DeepSeek V4.1 Flash 1214'), findsWidgets);
      expect(find.text('deepseek-v4.1-flash'), findsNothing);
      await tester.tap(find.byKey(const ValueKey('chat-transcript-model')));
      await tester.pumpAndSettle();
      expect(find.text('选择模型与思考深度'), findsOneWidget);
      expect(find.byType(LiquidGlass), findsWidgets);
      await tester.binding.handlePopRoute();
      await tester.pumpAndSettle();
    });

    testWidgets(
        'super brain sheet opens while catalog is pending and resolves later',
        (tester) async {
      final pending = Completer<Object?>();
      var reads = 0;
      final superBrainMessage = {
        'id': 'm-sb',
        'role': 'bot',
        'kind': 'activity',
        'createdAt': 1700000000100,
        'tool': {
          'name': 'super_brain',
          'summary': 'Super Brain review',
          'ok': true,
          'superBrain': {
            'phase': 'done',
            'triggeredBy': 'high_stakes',
            'mode': 'multi_terminal',
            'roundsUsed': 1,
            'elapsedMs': 900,
            'decision': '**结论**：可以继续。',
            'terminals': [
              {
                'id': 't1',
                'role': 'proposer',
                'modelLabel': 'opencode-go/opencode-go/deepseek-v4.1-flash',
                'ok': true,
                'output': '**建议**：先跑测试。',
                'elapsedMs': 300,
              }
            ],
          },
        },
      };
      await mountChat(
        tester,
        snapshot: () => {
          ...baseSnapshot(messages: [superBrainMessage]),
          'showToolCalls': true,
        },
        modelsReader: () {
          reads++;
          return pending.future;
        },
      );
      expect(reads, 1);
      expect(find.byKey(const ValueKey('super-brain-m-sb')), findsOneWidget);
      await tester.tap(find.byKey(const ValueKey('super-brain-m-sb')));
      await tester.pump();
      // The detail sheet is not blocked by the still-pending catalog request.
      expect(find.byKey(const ValueKey('super-brain-detail')), findsOneWidget);
      expect(find.textContaining('opencode-go/opencode-go'), findsNothing);
      expect(find.text('deepseek-v4.1-flash'), findsWidgets);

      pending.complete(const [
        {
          'driverKind': 'opencodeGo',
          'instanceId': 'opencodeGo',
          'instanceLabel': 'Go',
          'modelId': 'opencode-go/deepseek-v4.1-flash',
          'modelLabel': 'Go · DeepSeek V4.1 Flash 1214',
          'variants': <Object?>[],
          'effortLevels': <Object?>[],
        },
      ]);
      await tester.pumpAndSettle();
      expect(find.text('Go · DeepSeek V4.1 Flash 1214'), findsWidgets);
      expect(find.textContaining('opencode-go/opencode-go'), findsNothing);
      expect(find.text('**建议**：先跑测试。'), findsNothing);
      expect(find.textContaining('先跑测试'), findsOneWidget);
      expect(reads, 1);
      await tester.binding.handlePopRoute();
      await tester.pumpAndSettle();
    });

    testWidgets(
        'thread picker uses the same glass menu and keeps rows on screen',
        (tester) async {
      await mountChat(
        tester,
        snapshot: () => {
          ...baseSnapshot(),
          'threads': [
            {'threadId': 't1', 'title': 'Main', 'archived': false},
            {'threadId': 't2', 'title': 'Second thread', 'archived': false},
            {'threadId': 't3', 'title': 'Old thread', 'archived': true},
          ],
        },
      );
      await tester.tap(find.byKey(const ValueKey('chat-toolbar-threads')));
      await tester.pumpAndSettle();
      expect(find.text('Second thread'), findsOneWidget);
      expect(find.text('已归档会话（1）'), findsOneWidget);
      final menu = find
          .ancestor(
              of: find.text('Second thread'),
              matching: find.byType(SingleChildScrollView))
          .first;
      final rect = tester.getRect(menu);
      expect(rect.left, greaterThanOrEqualTo(8));
      expect(rect.right, lessThanOrEqualTo(390 - 8 + .5));
      expect(tester.takeException(), isNull);
    });

    testWidgets(
        'plus and three-dot menus use glass, align rows and stay on screen',
        (tester) async {
      await mountChat(tester, snapshot: baseSnapshot);
      await tester.tap(find.byTooltip('附件与输入选项'));
      await tester.pumpAndSettle();
      expect(find.text('模型与思考深度'), findsOneWidget);
      expect(find.byType(LiquidGlass), findsWidgets);
      final plusMenu = find
          .ancestor(
              of: find.text('模型与思考深度'),
              matching: find.byType(SingleChildScrollView))
          .first;
      final plusRect = tester.getRect(plusMenu);
      expect(plusRect.left, greaterThanOrEqualTo(8));
      expect(plusRect.right, lessThanOrEqualTo(390 - 8 + .5));
      await tester.tapAt(const Offset(380, 40));
      await tester.pumpAndSettle();

      await tester.tap(find.byKey(const ValueKey('chat-toolbar-tools')));
      await tester.pumpAndSettle();
      for (final label in [
        '远程桌面',
        '助理安排与跟进',
        '显示工具与运行提示',
        '会话活动',
        '在会话中查找',
        '编辑聊天布局',
      ]) {
        expect(find.text(label), findsOneWidget);
      }
      expect(find.byType(CheckedPopupMenuItem<String>), findsNothing);
      final toolsMenu = find
          .ancestor(
              of: find.text('远程桌面'),
              matching: find.byType(SingleChildScrollView))
          .first;
      final toolsRect = tester.getRect(toolsMenu);
      expect(toolsRect.left, greaterThanOrEqualTo(8));
      expect(toolsRect.right, lessThanOrEqualTo(390 - 8 + .5));
      expect(find.byType(LiquidGlass), findsWidgets);
    });

    testWidgets('answered skill card status is localized in Chinese',
        (tester) async {
      await mountChat(
        tester,
        snapshot: () => baseSnapshot(messages: [
          {
            'id': 'm-skill',
            'role': 'bot',
            'kind': 'request',
            'text': '',
            'at': 1700000000000,
            'card': {
              'requestId': 'req-skill',
              'tool': 'stage_skill',
              'title': 'Skill "daily-action-brief" enabled',
              'subtitle': '已启用。',
              'answered': 'allow',
            },
          }
        ]),
      );
      expect(find.text('技能「daily-action-brief」已启用'), findsOneWidget);
      expect(find.text('Skill "daily-action-brief" enabled'), findsNothing);
    });
  });

  group('super brain details', () {
    testWidgets('terminal report renders markdown and hides model path',
        (tester) async {
      await tester.pumpWidget(_zhWrap(Scaffold(
        body: SuperBrainDetailSheet(
          modelLabelFor: (raw) =>
              raw.contains('deepseek') ? 'Go · DeepSeek V4.1 Flash 1214' : raw,
          activity: const {
            'phase': 'done',
            'triggeredBy': 'high_stakes',
            'mode': 'multi_terminal',
            'roundsUsed': 1,
            'elapsedMs': 1200,
            'decision': '**结论**：可以继续。',
            'terminals': [
              {
                'id': 't1',
                'role': 'proposer',
                'modelLabel': 'opencode-go/opencode-go/deepseek-v4.1-flash',
                'ok': true,
                'output': '**建议**：先跑测试。',
                'elapsedMs': 400,
              }
            ],
          },
        ),
      )));
      await tester.pumpAndSettle();
      expect(find.text('Go · DeepSeek V4.1 Flash 1214'), findsOneWidget);
      expect(find.textContaining('opencode-go/opencode-go'), findsNothing);
      expect(find.textContaining('**'), findsNothing);
      expect(find.textContaining('建议', findRichText: true), findsWidgets);
    });
  });

  group('mobile chrome and desktop surfaces', () {
    testWidgets('theme status icons match light and dark page brightness',
        (tester) async {
      final light = buildMozeTheme(Brightness.light, amoled: false);
      final dark = buildMozeTheme(Brightness.dark, amoled: false);
      expect(light.appBarTheme.systemOverlayStyle?.statusBarIconBrightness,
          Brightness.dark);
      expect(dark.appBarTheme.systemOverlayStyle?.statusBarIconBrightness,
          Brightness.light);
    });

    testWidgets('mobile viewport paints top and bottom scrims', (tester) async {
      await tester.pumpWidget(MaterialApp(
        home: MediaQuery(
          data: const MediaQueryData(
            size: Size(390, 844),
            padding: EdgeInsets.only(top: 88, bottom: 96),
          ),
          child: const MozeMobileViewport(
            statusInset: 32,
            child: SizedBox.expand(),
          ),
        ),
      ));
      await tester.pump();
      expect(find.byKey(const ValueKey('mobile-top-scrim')), findsOneWidget);
      expect(find.byKey(const ValueKey('mobile-bottom-scrim')), findsOneWidget);
    });

    testWidgets('desktop sidebar and center share one page surface',
        (tester) async {
      final theme = buildMozeTheme(
        Brightness.light,
        amoled: false,
        platform: TargetPlatform.macOS,
      );
      final page = SurfaceLevel.page.colorOf(theme.colorScheme);
      await tester.pumpWidget(MaterialApp(
        theme: theme,
        home: MozeAppearanceScope(
          appearance: const MozeAppearance(),
          save: (next) async => next,
          child: const Scaffold(
            body: MozeDesktopChatSplit(
              expanded: true,
              sidebar: SizedBox.expand(),
              content: SizedBox.expand(),
            ),
          ),
        ),
      ));
      await tester.pumpAndSettle();
      final center = tester.widget<Material>(find
          .descendant(
              of: find.byKey(const ValueKey('desktop-center-pane')),
              matching: find.byType(Material))
          .first);
      expect(center.color, page);
      expect(
        find.byWidgetPredicate(
            (widget) => widget is ColoredBox && widget.color == page),
        findsWidgets,
      );
    });
  });

  group('schedule sheet', () {
    testWidgets('save and cancel stay visible in a 500x416 window',
        (tester) async {
      tester.view.devicePixelRatio = 1;
      tester.view.physicalSize = const Size(500, 416);
      addTearDown(tester.view.reset);
      final messenger = tester.binding.defaultBinaryMessenger;
      messenger.setMockMethodCallHandler(_native, (call) async {
        if (call.method == 'getActiveWorkspace') return {'mode': 'local'};
        if (call.method == 'v070CalendarStatus') {
          return {'readGranted': false, 'writeGranted': false};
        }
        return null;
      });
      addTearDown(() => messenger.setMockMethodCallHandler(_native, null));
      await tester.pumpWidget(_zhWrap(
        const MozeV070SchedulePage(workspaceScope: 'local'),
        theme: buildMozeTheme(
          Brightness.light,
          amoled: false,
          platform: TargetPlatform.macOS,
        ),
      ));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const ValueKey('v070-schedule-new')));
      await tester.pumpAndSettle();
      final save = find.byKey(const ValueKey('v070-event-save'));
      expect(save, findsOneWidget);
      expect(find.text('取消'), findsWidgets);
      final rect = tester.getRect(save);
      expect(rect.bottom, lessThanOrEqualTo(416));
      expect(rect.top, greaterThanOrEqualTo(0));
      expect(save.hitTestable(), findsOneWidget);
    });
  });
}
