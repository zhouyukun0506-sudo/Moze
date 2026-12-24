import 'package:fl_clash/ui/liquid_glass.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:openmausbot_flutter/chat_composer_layout.dart';
import 'package:openmausbot_flutter/core/moze_bridge.dart';
import 'package:openmausbot_flutter/features/v070/v070.dart';
import 'package:openmausbot_flutter/main.dart' show FlutterChatPage, HomeShell;
import 'package:openmausbot_flutter/remote_desktop_page.dart';
import 'package:openmausbot_flutter/widgets/moze_appearance.dart';
import 'package:openmausbot_flutter/widgets/moze_chat_composer.dart';
import 'package:openmausbot_flutter/widgets/moze_theme.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  final messenger =
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;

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
    for (final suffix in ['chat-events', 'v070-events']) {
      messenger.setMockMethodCallHandler(
        MethodChannel('com.openmausbot.android/frontend/$suffix'),
        (_) async => null,
      );
    }
    messenger.setMockMethodCallHandler(mozeFrontendChannel, (call) async {
      final nowMs = DateTime.now().millisecondsSinceEpoch;
      switch (call.method) {
        case 'getActiveWorkspace':
          return {'mode': 'local'};
        case 'getHomeSnapshot':
          return {
            'activeWorkspace': {'mode': 'local'},
            'running': true,
            'engines': 2,
            'unreadCount': 2,
            'threads': [
              {
                'threadId': 't1',
                'botId': 'b1',
                'botName': '个人助理',
                'title': '周五下午会议与最新报价单核对',
                'preview': '已找到 2 份报价单，等待确认接收版本。',
                'updatedAt': nowMs - 60000,
                'unreadCount': 2,
                'pinned': true,
                'busy': true,
              },
              {
                'threadId': 't2',
                'botId': 'b1',
                'botName': '个人助理',
                'title': '<attached-file path="/local/quote.pdf" name="quote.pdf" />',
                'preview': '附带 1 份 PDF',
                'updatedAt': nowMs - 3600000,
              },
            ],
            'bots': [
              {
                'id': 'b1',
                'name': '个人助理',
                'subtitle': '处理安排中',
                'working': true,
                'online': true,
                'lastActivityAt': nowMs - 60000,
                'threadId': 't1',
              },
            ],
          };
        case 'getChatSnapshot':
          return {
            'threadId': 't1',
            'botId': 'b1',
            'ownerName': '个人助理',
            'model': '默认模型',
            'threads': [
              {'threadId': 't1', 'title': '周五下午会议'}
            ],
            'messages': [
              {
                'id': 'm1',
                'role': 'user',
                'text': '请带上最新报价单。',
                'createdAt': nowMs - 120000,
              },
            ],
            'busy': false,
          };
        case 'getChatDraft':
          return '保持草稿与拼音状态';
        case 'getChatAttachmentsDraft':
          return <Object?>[];
        case 'pickChatAttachments':
          return [
            {
              'id': 'att_quote',
              'kind': 'file',
              'name': '报价单.pdf',
              'path': '/tmp/quote.pdf',
              'mime': 'application/pdf',
              'size': 2048,
            },
          ];
        case 'getComputerConnections':
          return [
            {
              'mode': 'mac',
              'id': 'mac',
              'label': 'MacBook Air',
              'online': true,
              'tls': true,
            }
          ];
        case 'getComputerDesktopInfo':
          return {
            'running': true,
            'screenRecording': false,
            'accessibility': false,
            'controlAvailable': false,
          };
        case 'v070ReminderPermission':
          return {'granted': true};
        case 'v070TakePendingShare':
          return {'events': <Object?>[]};
        default:
          return null;
      }
    });
  });

  tearDown(() async {
    await clearIntakes();
    MozeAssistant700Store.shared.resetForTest();
    MozeV070CalendarService.shared.resetForTest();
    MozeV070IslandCoordinator.shared.resetForTest();
    MozeV070VoiceService.shared.clearCandidate();
    await MozeV070Native.disposeForTest();
    messenger.setMockMethodCallHandler(mozeFrontendChannel, null);
    for (final suffix in ['chat-events', 'v070-events']) {
      messenger.setMockMethodCallHandler(
        MethodChannel('com.openmausbot.android/frontend/$suffix'),
        null,
      );
    }
  });

  testWidgets(
      'anchored composer menu never overlaps trigger or overflows at 280dp and preserves draft & IME',
      (tester) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(280, 560);
    addTearDown(tester.view.reset);

    await tester.pumpWidget(MaterialApp(
      locale: const Locale('zh'),
      supportedLocales: const [Locale('en'), Locale('zh')],
      localizationsDelegates: GlobalMaterialLocalizations.delegates,
      theme: buildMozeTheme(Brightness.light, amoled: false),
      home: const FlutterChatPage(botId: 'b1', threadId: 't1'),
    ));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 300));

    final fieldFinder = find.byType(TextField);
    expect(fieldFinder, findsOneWidget);
    await tester.showKeyboard(fieldFinder);
    const composing = TextEditingValue(
      text: '改到四点ni',
      selection: TextSelection.collapsed(offset: 6),
      composing: TextRange(start: 4, end: 6),
    );
    tester.testTextInput.updateEditingValue(composing);
    await tester.pump();

    final trigger = find.byTooltip('附件与输入选项');
    final triggerRect = tester.getRect(trigger);
    await tester.tap(trigger);
    await tester.pumpAndSettle();

    final menuItem = find.text('照片');
    expect(menuItem, findsOneWidget);
    final menuBox = find.ancestor(
      of: menuItem,
      matching: find.byType(SingleChildScrollView),
    );
    final menuRect = tester.getRect(menuBox);
    expect(menuRect.left, greaterThanOrEqualTo(0));
    expect(menuRect.right, lessThanOrEqualTo(280));
    expect(menuRect.top, greaterThanOrEqualTo(0));
    expect(menuRect.bottom, lessThanOrEqualTo(triggerRect.top + 0.5));
    expect(menuRect.overlaps(triggerRect), isFalse);

    // Toggle Goal mode so embedded MozeComposerInputIsland mounts inside ChatComposerLayout.
    await tester.ensureVisible(find.text('目标模式'));
    await tester.tap(find.text('目标模式'));
    await tester.pumpAndSettle();

    expect(find.byKey(const ValueKey('v070-composer-input-island')),
        findsOneWidget);
    final composerLayout = find.byType(ChatComposerLayout);
    expect(
      find.descendant(
        of: composerLayout,
        matching: find.byType(MozeV070IslandSurface),
      ),
      findsNothing,
      reason: 'embedded input island avoids concentric card borders',
    );
    expect(
      tester.widget<TextField>(fieldFinder).controller!.value,
      composing,
    );

    // Picked attachment stays immediately visible and never duplicates
    // across collapsed/expanded summary states.
    await tester.tap(trigger);
    await tester.pumpAndSettle();
    await tester.tap(find.text('照片'));
    await tester.pumpAndSettle();
    expect(find.text('报价单.pdf'), findsOneWidget);

    await tester.tap(find.byKey(const ValueKey('v070-composer-summary-toggle')));
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('v070-composer-summary-body')),
        findsOneWidget);
    expect(find.text('报价单.pdf'), findsOneWidget);
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(const SizedBox());
    await tester.pump(const Duration(seconds: 3));
  });

  testWidgets(
      'Home embedded Now island, large text scaling and Mac split view work without overflow',
      (tester) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(390, 844);
    addTearDown(tester.view.reset);

    final store = MozeAssistant700Store.shared;
    await store.ensureLoaded('local');
    final start =
        DateTime.now().add(const Duration(hours: 3)).millisecondsSinceEpoch;
    await store.addEvent(
      'local',
      MozeScheduleEvent(
        id: 'meet',
        workspace: 'local',
        title: '项目讨论会',
        location: 'A 楼 302',
        startAtMs: start,
        endAtMs: start + 3600000,
        travelMinutes: 35,
        earlyArrivalMinutes: 10,
        tzOffsetMinutes: DateTime.now().timeZoneOffset.inMinutes,
      ),
    );

    await tester.pumpWidget(MediaQuery(
      data: const MediaQueryData(textScaler: TextScaler.linear(2.0)),
      child: MaterialApp(
        locale: const Locale('zh'),
        supportedLocales: const [Locale('en'), Locale('zh')],
        localizationsDelegates: GlobalMaterialLocalizations.delegates,
        theme: buildMozeTheme(Brightness.dark, amoled: true),
        home: HomeShell(
          onThemeChanged: (_) {},
          appearanceMode: 'amoled',
          language: 'zh',
          onLanguageChanged: (_) {},
        ),
      ),
    ));
    for (var i = 0; i < 6; i++) {
      await tester.pump(const Duration(milliseconds: 120));
    }

    expect(find.byKey(const ValueKey('v070-now-island')), findsOneWidget);
    expect(find.byKey(const ValueKey('open-work-center')), findsOneWidget);
    await tester.tap(find.byKey(const ValueKey('v070-now-island')));
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('v070-now-handle')), findsOneWidget);
    await tester.tap(find.byKey(const ValueKey('v070-now-collapse')));
    await tester.pumpAndSettle();

    await tester.scrollUntilVisible(
      find.text('文件附件'),
      200,
      scrollable: find.byType(Scrollable).first,
    );
    expect(find.text('文件附件'), findsOneWidget);
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(const SizedBox());
    await tester.pump(const Duration(seconds: 3));
  });

  testWidgets(
      'V070 assistant, schedule, empty pages and glass mode keep static cards solid and clipped on emphasis',
      (tester) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(390, 844);
    addTearDown(tester.view.reset);

    final store = MozeAssistant700Store.shared;
    await store.ensureLoaded('local');
    final start =
        DateTime.now().add(const Duration(hours: 3)).millisecondsSinceEpoch;
    await store.addEvent(
      'local',
      MozeScheduleEvent(
        id: 'meet',
        workspace: 'local',
        title: '项目讨论会',
        location: 'A 楼 302',
        startAtMs: start,
        endAtMs: start + 3600000,
        travelMinutes: 35,
        earlyArrivalMinutes: 10,
        tzOffsetMinutes: DateTime.now().timeZoneOffset.inMinutes,
      ),
    );

    const appearance = MozeAppearance(glass: MozeGlass.standard, black: true);
    await tester.pumpWidget(MozeAppearanceScope(
      appearance: appearance,
      save: (_) async {},
      child: LiquidGlassScope(
        enabled: true,
        quality: LiquidGlassQuality.standard,
        child: MaterialApp(
          locale: const Locale('zh'),
          supportedLocales: const [Locale('en'), Locale('zh')],
          localizationsDelegates: GlobalMaterialLocalizations.delegates,
          theme: buildMozeTheme(
            Brightness.dark,
            amoled: true,
            appearance: appearance,
          ),
          home: const MozeV070AssistantPage(workspaceScope: 'local'),
        ),
      ),
    ));
    await tester.pumpAndSettle();

    // Only the emphasized Today overlay uses LiquidGlass (with ShapeBorderClipper);
    // lower cards stay solid without full-screen glass.
    expect(find.byType(LiquidGlass), findsOneWidget);
    final glass = tester.widget<LiquidGlass>(find.byType(LiquidGlass));
    expect(glass.clipper, isA<ShapeBorderClipper>());
    expect(find.textContaining('来源状态'), findsOneWidget);
    expect(find.textContaining('A 楼 302'), findsOneWidget);
    expect(tester.takeException(), isNull);

    await tester.pumpWidget(MaterialApp(
      locale: const Locale('zh'),
      supportedLocales: const [Locale('en'), Locale('zh')],
      localizationsDelegates: GlobalMaterialLocalizations.delegates,
      theme: buildMozeTheme(Brightness.light, amoled: false),
      home: const MozeV070SchedulePage(workspaceScope: 'local'),
    ));
    await tester.pumpAndSettle();
    expect(find.textContaining('A 楼 302 · 固定'), findsOneWidget);
    expect(tester.takeException(), isNull);

    await tester.pumpWidget(MaterialApp(
      locale: const Locale('zh'),
      supportedLocales: const [Locale('en'), Locale('zh')],
      localizationsDelegates: GlobalMaterialLocalizations.delegates,
      theme: buildMozeTheme(Brightness.light, amoled: false),
      home: const RemoteDesktopPage(
        computer: {'id': 'mac', 'label': 'MacBook Air', 'online': true},
      ),
    ));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 200));
    await tester.tap(find.byKey(const ValueKey('remote-status-expand'))); await tester.pump();
    final statusText = tester
        .widget<Text>(find.byKey(const ValueKey('remote-device-status')))
        .data!;
    expect(statusText, contains('2.5K'));
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(const SizedBox());
    await tester.pump(const Duration(seconds: 3));
  });

  testWidgets(
      'Mac split view aligns Now island with composer, and empty/delegation views stay clean in high contrast',
      (tester) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(1120, 844);
    addTearDown(tester.view.reset);

    final store = MozeAssistant700Store.shared;
    await store.ensureLoaded('local');
    final start =
        DateTime.now().add(const Duration(hours: 3)).millisecondsSinceEpoch;
    await store.addEvent(
      'local',
      MozeScheduleEvent(
        id: 'meet',
        workspace: 'local',
        title: '项目讨论会',
        location: 'A 楼 302',
        startAtMs: start,
        endAtMs: start + 3600000,
        travelMinutes: 35,
        earlyArrivalMinutes: 10,
        tzOffsetMinutes: DateTime.now().timeZoneOffset.inMinutes,
      ),
    );

    await tester.pumpWidget(MaterialApp(
      locale: const Locale('zh'),
      supportedLocales: const [Locale('en'), Locale('zh')],
      localizationsDelegates: GlobalMaterialLocalizations.delegates,
      theme: buildMozeTheme(
        Brightness.light,
        amoled: false,
        platform: TargetPlatform.macOS,
      ),
      home: HomeShell(
        onThemeChanged: (_) {},
        appearanceMode: 'light',
        language: 'zh',
        onLanguageChanged: (_) {},
      ),
    ));
    for (var i = 0; i < 6; i++) {
      await tester.pump(const Duration(milliseconds: 120));
    }

    await tester.tap(find.byKey(const ValueKey('sidebar-thread-t1')));
    for (var i = 0; i < 6; i++) {
      await tester.pump(const Duration(milliseconds: 120));
    }

    final nowRect =
        tester.getRect(find.byKey(const ValueKey('v070-now-island-surface')));
    final composerRect = tester.getRect(find.byType(MozeComposerField));
    expect(nowRect.width, lessThanOrEqualTo(784));
    expect(nowRect.left, greaterThan(200));
    expect(composerRect.left, greaterThan(nowRect.left));
    expect(tester.takeException(), isNull);

    // High-contrast empty Follow-ups, Preferences, and Delegation at 280dp.
    tester.view.physicalSize = const Size(280, 620);
    for (final widget in const [
      MozeV070FollowUpsPage(workspaceScope: 'local'),
      MozeV070PreferencesPage(workspaceScope: 'local'),
      MozeV070DelegationPage(workspaceScope: 'local'),
    ]) {
      await tester.pumpWidget(MediaQuery(
        data: const MediaQueryData(highContrast: true),
        child: MaterialApp(
          locale: const Locale('zh'),
          supportedLocales: const [Locale('en'), Locale('zh')],
          localizationsDelegates: GlobalMaterialLocalizations.delegates,
          theme: buildMozeTheme(Brightness.dark, amoled: true),
          home: widget,
        ),
      ));
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);
    }
    await tester.pumpWidget(const SizedBox());
    await tester.pump(const Duration(seconds: 3));
  });

  testWidgets(
      'real file pick and system camera restore 700 intake with correct workspace/source, deduplicated filename, intact independent share and preserved drafts',
      (tester) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(412, 860);
    addTearDown(tester.view.reset);

    var workspaceMode = 'mac';
    var workspaceId = 'studio';
    var pickCalls = 0;
    var v070PickCalls = 0;
    var sendCalls = 0;
    var pendingShareEvents = <Object?>[];
    final savedAttachments = <String, List<Map<String, Object?>>>{};
    final savedDrafts = <String, String>{};
    List<Map<String, Object?>> nextPicked = [
      {
        'id': 'att_quote',
        'kind': 'file',
        'name': '报价单.pdf',
        'path': '/workspace/studio/报价单.pdf',
        'mime': 'application/pdf',
        'size': 2048,
        'sha256': 'aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa',
      },
    ];

    messenger.setMockMethodCallHandler(mozeFrontendChannel, (call) async {
      final args = call.arguments is Map
          ? Map<String, Object?>.from(call.arguments as Map)
          : <String, Object?>{};
      switch (call.method) {
        case 'getActiveWorkspace':
          return workspaceMode == 'local'
              ? {'mode': 'local'}
              : {'mode': 'mac', 'id': workspaceId};
        case 'getChatSnapshot':
          return {
            'threadId': 't1',
            'botId': 'b1',
            'ownerName': '个人助理',
            'model': '默认模型',
            'threads': [
              {'threadId': 't1', 'title': '报价核对'}
            ],
            'messages': <Object?>[],
            'busy': false,
          };
        case 'getChatDraft':
          return savedDrafts['${args['draftWorkspace']}'] ?? '保留草稿正文';
        case 'saveChatDraft':
          savedDrafts['${args['draftWorkspace']}'] = '${args['text'] ?? ''}';
          return null;
        case 'getChatAttachmentsDraft':
          return savedAttachments['${args['draftWorkspace']}'] ?? <Object?>[];
        case 'saveChatAttachmentsDraft':
          savedAttachments['${args['draftWorkspace']}'] = [
            for (final row in (args['attachments'] as List? ?? const []))
              Map<String, Object?>.from(row as Map),
          ];
          return null;
        case 'getAllFilesAccess':
          return true;
        case 'requestChatCamera':
          return true;
        case 'pickChatAttachments':
          pickCalls++;
          return nextPicked;
        case 'v070PickFiles':
          v070PickCalls++;
          return {'ok': false, 'cancelled': true};
        case 'v070ContentAnalyze':
          final path = '${args['path'] ?? ''}';
          if (path.endsWith('shot.jpg')) {
            return {
              'ok': true,
              'kind': 'image_ocr',
              'text': '拍照识别出的会议时间',
              'bytes': 4096,
            };
          }
          if (path.contains('/share/')) {
            return {
              'ok': true,
              'kind': 'pdf',
              'text': '独立系统分享内容',
              'pages': [
                {'page': 1, 'text': '独立系统分享内容'}
              ],
            };
          }
          return {
            'ok': true,
            'kind': 'pdf',
            'text': '周四上午十点客户对账',
            'pages': [
              {'page': 1, 'text': '周四上午十点客户对账'}
            ],
          };
        case 'v070TakePendingShare':
          final out = List<Object?>.from(pendingShareEvents);
          pendingShareEvents = [];
          return {'events': out};
        case 'sendChatMessage':
          sendCalls++;
          return {'ok': true};
        default:
          return null;
      }
    });

    await tester.pumpWidget(MaterialApp(
      locale: const Locale('zh'),
      supportedLocales: const [Locale('en'), Locale('zh')],
      localizationsDelegates: GlobalMaterialLocalizations.delegates,
      theme: buildMozeTheme(Brightness.light, amoled: false),
      home: const FlutterChatPage(botId: 'b1', threadId: 't1'),
    ));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 400));

    // Trigger real file pick via composer menu -> Files sheet -> Choose files.
    await tester.tap(find.byTooltip('附件与输入选项'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('文件'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('选择本次附件'));
    await tester.pumpAndSettle();

    final controller = MozeV070IntakeController.shared;
    final macIntakes = controller.intakesFor('mac:studio');
    expect(macIntakes, hasLength(1));
    final pickedIntake = macIntakes.single;
    expect(pickedIntake.source, 'attachment');
    expect(pickedIntake.workspace, 'mac:studio');
    expect(pickCalls, 1);
    expect(v070PickCalls, 0);
    expect(sendCalls, 0);

    // Local analysis ran automatically while intake card starts compactly
    // collapsed without repeating attachment counts or clipping input.
    expect(pickedIntake.analyzing, isFalse);
    expect(pickedIntake.files.single.hasText, isTrue);
    expect(find.text('聊天附件'), findsOneWidget);
    expect(find.text('查看解析结果'), findsOneWidget);
    expect(find.textContaining('周四上午十点客户对账'), findsNothing);
    expect(find.textContaining('已附 1 个文件'), findsNothing);
    expect(find.textContaining('本机文件'), findsNothing);
    expect(find.text('报价单.pdf'), findsOneWidget);
    expect(find.byTooltip('移除附件'), findsOneWidget);

    // Tap compact bar to enter preview flow; collapse & expand preserves single filename.
    await tester
        .tap(find.byKey(ValueKey('v070-intake-toggle-${pickedIntake.eventId}')));
    await tester.pumpAndSettle();
    expect(find.textContaining('周四上午十点客户对账'), findsOneWidget);
    expect(find.text('报价单.pdf'), findsOneWidget);
    await tester.tap(find.byKey(const ValueKey('v070-composer-summary-toggle')));
    await tester.pumpAndSettle();
    expect(find.text('报价单.pdf'), findsOneWidget);
    await tester
        .tap(find.byKey(ValueKey('v070-intake-toggle-${pickedIntake.eventId}')));
    await tester.pumpAndSettle();
    expect(find.text('报价单.pdf'), findsOneWidget);

    // Independent system share with the same filename (different path & sha256)
    // STILL auto-expands immediately and is NOT deduplicated or hidden by filename.
    pendingShareEvents = [
      {
        'eventId': 'share_same_name',
        'receivedAtMs': DateTime.now().millisecondsSinceEpoch,
        'text': '',
        'subject': '',
        'source': 'share',
        'files': [
          {
            'path': '/share/other/报价单.pdf',
            'name': '报价单.pdf',
            'mime': 'application/pdf',
            'bytes': 1024,
            'sha256':
                'bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb',
          },
        ],
      },
    ];
    await controller.refreshPending();
    await tester.pumpAndSettle();
    expect(find.text('系统分享'), findsOneWidget);
    expect(find.textContaining('独立系统分享内容'), findsOneWidget);
    expect(find.text('报价单.pdf'), findsNWidgets(2));

    await tester.ensureVisible(
        find.byKey(const ValueKey('v070-intake-dismiss-share_same_name')));
    await tester
        .tap(find.byKey(const ValueKey('v070-intake-dismiss-share_same_name')));
    await tester.pumpAndSettle();
    expect(find.text('报价单.pdf'), findsOneWidget);

    // Re-expand the attachment intake card and close/dismiss it; drafts stay intact.
    await tester.ensureVisible(
        find.byKey(ValueKey('v070-intake-toggle-${pickedIntake.eventId}')));
    await tester
        .tap(find.byKey(ValueKey('v070-intake-toggle-${pickedIntake.eventId}')));
    await tester.pumpAndSettle();
    await tester.ensureVisible(
        find.byKey(ValueKey('v070-intake-dismiss-${pickedIntake.eventId}')));
    await tester
        .tap(find.byKey(ValueKey('v070-intake-dismiss-${pickedIntake.eventId}')));
    await tester.pumpAndSettle();
    expect(find.byKey(ValueKey('v070-intake-card-${pickedIntake.eventId}')),
        findsNothing);
    expect(find.text('报价单.pdf'), findsOneWidget);
    expect(
      tester
          .widget<TextField>(find.descendant(
            of: find.byType(MozeComposerField),
            matching: find.byType(TextField),
          ))
          .controller!
          .text,
      '保留草稿正文',
    );
    expect(
      savedAttachments['mac:studio']?.map((e) => e['name']).toList(),
      ['报价单.pdf'],
    );
    expect(sendCalls, 0);

    // Also verify real camera entry ('系统相机' -> source: 'camera') in local scope.
    await tester.pumpWidget(const SizedBox());
    await tester.pump(const Duration(seconds: 3));
    await clearIntakes();

    workspaceMode = 'local';
    nextPicked = [
      {
        'id': 'cam_shot',
        'kind': 'image',
        'name': 'shot.jpg',
        'path': '/tmp/shot.jpg',
        'mime': 'image/jpeg',
        'size': 4096,
      },
    ];
    await tester.pumpWidget(MaterialApp(
      locale: const Locale('zh'),
      supportedLocales: const [Locale('en'), Locale('zh')],
      localizationsDelegates: GlobalMaterialLocalizations.delegates,
      theme: buildMozeTheme(Brightness.light, amoled: false),
      home: const FlutterChatPage(botId: 'b1', threadId: 't1'),
    ));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 400));

    await tester.tap(find.byTooltip('附件与输入选项'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('系统相机'));
    await tester.pumpAndSettle();

    final camIntakes = controller.intakesFor('local');
    expect(camIntakes, hasLength(1));
    expect(camIntakes.single.source, 'camera');
    expect(camIntakes.single.analyzing, isFalse);
    expect(camIntakes.single.files.single.hasText, isTrue);
    expect(find.text('拍照'), findsOneWidget);
    expect(find.text('查看解析结果'), findsOneWidget);
    expect(find.textContaining('拍照识别出的会议时间'), findsNothing);
    expect(find.textContaining('已附 1 个文件'), findsNothing);

    await tester.tap(
        find.byKey(ValueKey('v070-intake-toggle-${camIntakes.single.eventId}')));
    await tester.pumpAndSettle();
    expect(find.textContaining('拍照识别出的会议时间'), findsOneWidget);
    expect(find.text('shot.jpg'), findsOneWidget);
    expect(sendCalls, 0);
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(const SizedBox());
    await tester.pump(const Duration(seconds: 3));
  });

  testWidgets(
      'Mac drag-and-drop restores 700 drop intake with preview, unique filename, removable strip and preserved drafts',
      (tester) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(860, 820);
    addTearDown(tester.view.reset);

    const dropChannel = MethodChannel('app.moze.macos/chat-attachment-drop');
    final dropRequests = <MethodCall>[];
    messenger.setMockMethodCallHandler(dropChannel, (call) async {
      dropRequests.add(call);
      return null;
    });
    addTearDown(() => messenger.setMockMethodCallHandler(dropChannel, null));

    var pickCalls = 0;
    var v070PickCalls = 0;
    var sendCalls = 0;
    final savedAttachments = <String, List<Map<String, Object?>>>{};
    final savedDrafts = <String, String>{};
    messenger.setMockMethodCallHandler(mozeFrontendChannel, (call) async {
      final args = call.arguments is Map
          ? Map<String, Object?>.from(call.arguments as Map)
          : <String, Object?>{};
      switch (call.method) {
        case 'getActiveWorkspace':
          return {'mode': 'local'};
        case 'getChatSnapshot':
          return {
            'threadId': 't1',
            'botId': 'b1',
            'ownerName': '个人助理',
            'model': '默认模型',
            'threads': [
              {'threadId': 't1', 'title': '合同处理'}
            ],
            'messages': <Object?>[],
            'busy': false,
          };
        case 'getChatDraft':
          return savedDrafts['${args['draftWorkspace']}'] ?? '拖拽前草稿';
        case 'saveChatDraft':
          savedDrafts['${args['draftWorkspace']}'] = '${args['text'] ?? ''}';
          return null;
        case 'getChatAttachmentsDraft':
          return savedAttachments['${args['draftWorkspace']}'] ?? <Object?>[];
        case 'saveChatAttachmentsDraft':
          savedAttachments['${args['draftWorkspace']}'] = [
            for (final row in (args['attachments'] as List? ?? const []))
              Map<String, Object?>.from(row as Map),
          ];
          return null;
        case 'pickChatAttachments':
          pickCalls++;
          return const <Object?>[];
        case 'v070PickFiles':
          v070PickCalls++;
          return {'ok': false, 'cancelled': true};
        case 'v070ContentAnalyze':
          return {
            'ok': true,
            'kind': 'text',
            'text': '周五下午提交合同签章',
          };
        case 'v070TakePendingShare':
          return {'events': <Object?>[]};
        case 'sendChatMessage':
          sendCalls++;
          return {'ok': true};
        default:
          return null;
      }
    });

    await tester.pumpWidget(MaterialApp(
      locale: const Locale('zh'),
      supportedLocales: const [Locale('en'), Locale('zh')],
      localizationsDelegates: GlobalMaterialLocalizations.delegates,
      theme: buildMozeTheme(
        Brightness.light,
        amoled: false,
        platform: TargetPlatform.macOS,
      ),
      home: const FlutterChatPage(botId: 'b1', threadId: 't1'),
    ));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 400));

    final arm = dropRequests.lastWhere((e) => e.method == 'arm').arguments as Map;
    final token = arm['token'];
    final target = tester.getCenter(find.byType(MozeComposerField));
    const droppedFixture = {
      'id': 'drop_1',
      'kind': 'file',
      'path': '/Users/demo/合同.txt',
      'name': '合同.txt',
      'size': 256,
    };

    Future<bool> sendDrop(String method) async {
      bool? accepted;
      await messenger.handlePlatformMessage(
        dropChannel.name,
        dropChannel.codec.encodeMethodCall(MethodCall(method, {
          'token': token,
          'request': 'req-1',
          'x': target.dx,
          'y': target.dy,
          if (method == 'deliver') 'files': [droppedFixture],
        })),
        (bytes) {
          if (bytes != null) {
            accepted = dropChannel.codec.decodeEnvelope(bytes) == true;
          }
        },
      );
      await tester.pump();
      return accepted == true;
    }

    expect(await sendDrop('authorize'), isTrue);
    expect(await sendDrop('recheck'), isTrue);
    expect(await sendDrop('deliver'), isTrue);
    await tester.pumpAndSettle();

    final controller = MozeV070IntakeController.shared;
    final dropIntakes = controller.intakesFor('local');
    expect(dropIntakes, hasLength(1));
    final dropIntake = dropIntakes.single;
    expect(dropIntake.source, 'drop');
    expect(dropIntake.workspace, 'local');
    expect(pickCalls, 0);
    expect(v070PickCalls, 0);
    expect(sendCalls, 0);

    expect(find.text('拖入文件'), findsOneWidget);
    expect(dropIntake.analyzing, isFalse);
    expect(dropIntake.files.single.hasText, isTrue);
    expect(find.text('查看解析结果'), findsOneWidget);
    expect(find.textContaining('周五下午提交合同签章'), findsNothing);
    expect(find.textContaining('已附 1 个文件'), findsNothing);
    expect(find.text('合同.txt'), findsOneWidget);
    expect(find.byTooltip('移除附件'), findsOneWidget);

    // Tap compact drop bar to expand preview, then collapse & expand summary: filename never duplicates.
    await tester
        .tap(find.byKey(ValueKey('v070-intake-toggle-${dropIntake.eventId}')));
    await tester.pumpAndSettle();
    expect(find.textContaining('周五下午提交合同签章'), findsOneWidget);
    expect(find.text('合同.txt'), findsOneWidget);
    await tester
        .tap(find.byKey(ValueKey('v070-intake-toggle-${dropIntake.eventId}')));
    await tester.pumpAndSettle();
    expect(find.text('合同.txt'), findsOneWidget);
    await tester.tap(find.byKey(const ValueKey('v070-composer-summary-toggle')));
    await tester.pumpAndSettle();
    expect(find.text('合同.txt'), findsOneWidget);
    await tester
        .tap(find.byKey(ValueKey('v070-intake-toggle-${dropIntake.eventId}')));
    await tester.pumpAndSettle();

    // Closing intake preview preserves both attachment draft and text draft.
    await tester.ensureVisible(
        find.byKey(ValueKey('v070-intake-dismiss-${dropIntake.eventId}')));
    await tester
        .tap(find.byKey(ValueKey('v070-intake-dismiss-${dropIntake.eventId}')));
    await tester.pumpAndSettle();
    expect(find.byKey(ValueKey('v070-intake-card-${dropIntake.eventId}')),
        findsNothing);
    expect(find.text('合同.txt'), findsOneWidget);
    expect(savedAttachments['local']?.map((e) => e['name']).toList(), ['合同.txt']);
    expect(
      tester
          .widget<TextField>(find.descendant(
            of: find.byType(MozeComposerField),
            matching: find.byType(TextField),
          ))
          .controller!
          .text,
      '拖拽前草稿',
    );
    expect(sendCalls, 0);

    // The attachment remains removable from the composer strip without losing text draft.
    await tester.tap(find.byTooltip('移除附件'));
    await tester.pumpAndSettle();
    expect(find.text('合同.txt'), findsNothing);
    expect(savedAttachments['local'], isEmpty);
    expect(
      tester
          .widget<TextField>(find.descendant(
            of: find.byType(MozeComposerField),
            matching: find.byType(TextField),
          ))
          .controller!
          .text,
      '拖拽前草稿',
    );
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(const SizedBox());
    await tester.pump(const Duration(seconds: 3));
  }, variant: TargetPlatformVariant.only(TargetPlatform.macOS));

  testWidgets(
      'schedule Up next scrolls off-screen unbuilt event into view and expands, skips unreachable arrow, and preserves repeat tap, reduced motion and focusEventId',
      (tester) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(390, 640);
    addTearDown(tester.view.reset);

    final store = MozeAssistant700Store.shared;
    await store.ensureLoaded('local');
    final now = DateTime.now();
    final tz = now.timeZoneOffset.inMinutes;

    // 14 todos push the Agenda section beyond ListView's viewport + cacheExtent,
    // ensuring ev_far is genuinely unbuilt in the lazy SliverList before tap.
    for (var i = 0; i < 14; i++) {
      await store.upsertTodo(
        'local',
        MozeLocalTodo(
          id: 'todo_fill_$i',
          workspace: 'local',
          title: '待处理事项 $i',
          createdAtMs: now.millisecondsSinceEpoch,
          dueAtMs: now.add(const Duration(hours: 72)).millisecondsSinceEpoch,
        ),
      );
    }
    // 14 earlier filler events push ev_far far below Agenda top;
    // 6 later filler events push ev_21 past upcoming's .take(20) limit.
    for (var i = 0; i < 14; i++) {
      final s = now.add(Duration(minutes: 40 + i * 30)).millisecondsSinceEpoch;
      await store.addEvent(
        'local',
        MozeScheduleEvent(
          id: 'ev_fill_$i',
          workspace: 'local',
          title: '占位会议 $i',
          startAtMs: s,
          endAtMs: s + 1500000,
          tzOffsetMinutes: tz,
        ),
      );
    }
    final farStart = now.add(const Duration(hours: 12)).millisecondsSinceEpoch;
    await store.addEvent(
      'local',
      MozeScheduleEvent(
        id: 'ev_far',
        workspace: 'local',
        title: '远端客户汇报',
        location: 'B 座 808',
        startAtMs: farStart,
        endAtMs: farStart + 3600000,
        travelMinutes: 25,
        earlyArrivalMinutes: 10,
        tzOffsetMinutes: tz,
      ),
    );
    for (var i = 0; i < 6; i++) {
      final s =
          now.add(Duration(hours: 13, minutes: i * 30)).millisecondsSinceEpoch;
      await store.addEvent(
        'local',
        MozeScheduleEvent(
          id: 'ev_tail_$i',
          workspace: 'local',
          title: '晚间安排 $i',
          startAtMs: s,
          endAtMs: s + 1500000,
          tzOffsetMinutes: tz,
        ),
      );
    }
    final beyondStart =
        now.add(const Duration(hours: 20)).millisecondsSinceEpoch;
    await store.addEvent(
      'local',
      MozeScheduleEvent(
        id: 'ev_21',
        workspace: 'local',
        title: '超出列表的日程',
        startAtMs: beyondStart,
        endAtMs: beyondStart + 3600000,
        travelMinutes: 20,
        tzOffsetMinutes: tz,
      ),
    );
    // Unreachable follow-up case in Up next.
    await store.upsertCase(
      'local',
      MozeFollowUpCase(
        id: 'case_unreach',
        workspace: 'local',
        title: '不可直达跟进项',
        deliverable: '等待供应商回传',
        category: MozeFollowUpCategory.waitingThem,
        createdAtMs: now.millisecondsSinceEpoch,
        dueAtMs: now.add(const Duration(hours: 1)).millisecondsSinceEpoch,
      ),
    );

    await tester.pumpWidget(MaterialApp(
      locale: const Locale('zh'),
      supportedLocales: const [Locale('en'), Locale('zh')],
      localizationsDelegates: GlobalMaterialLocalizations.delegates,
      theme: buildMozeTheme(Brightness.light, amoled: false),
      home: const MozeV070SchedulePage(workspaceScope: 'local'),
    ));
    await tester.pumpAndSettle();

    // Unreachable Up next cards render without chevron arrows and do not jump.
    final unreachableCase =
        find.byKey(const ValueKey('v070-schedule-upnext-case:case_unreach'));
    final unreachableEvent =
        find.byKey(const ValueKey('v070-schedule-upnext-event:ev_21:depart'));
    expect(unreachableCase, findsOneWidget);
    expect(unreachableEvent, findsOneWidget);
    expect(
      find.descendant(
        of: unreachableCase,
        matching: find.byIcon(Icons.chevron_right_rounded),
      ),
      findsNothing,
    );
    expect(
      find.descendant(
        of: unreachableEvent,
        matching: find.byIcon(Icons.chevron_right_rounded),
      ),
      findsNothing,
    );
    await tester.tap(unreachableCase);
    await tester.tap(unreachableEvent);
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('v070-schedule-event-ev_far')),
        findsNothing);

    // Target is initially off-screen and not built yet.
    final upNextTarget =
        find.byKey(const ValueKey('v070-schedule-upnext-event:ev_far:depart'));
    expect(upNextTarget, findsOneWidget);
    expect(
      find.descendant(
        of: upNextTarget,
        matching: find.byIcon(Icons.chevron_right_rounded),
      ),
      findsOneWidget,
    );
    expect(find.byKey(const ValueKey('v070-schedule-event-ev_far')),
        findsNothing);
    expect(find.byKey(const ValueKey('v070-event-reschedule-ev_far')),
        findsNothing);

    // Tap Up next item: genuinely scrolls to ev_far and expands it into view.
    await tester.tap(upNextTarget);
    await tester.pumpAndSettle();

    final farCard = find.byKey(const ValueKey('v070-schedule-event-ev_far'));
    final farAction =
        find.byKey(const ValueKey('v070-event-reschedule-ev_far'));
    expect(farCard, findsOneWidget);
    expect(farAction, findsOneWidget);
    final farRect = tester.getRect(farCard);
    final actionRect = tester.getRect(farAction);
    expect(farRect.top, greaterThanOrEqualTo(0));
    expect(farRect.top, lessThan(640));
    expect(actionRect.bottom, lessThanOrEqualTo(640));

    // Scroll back to top and tap again: repeat tap keeps it expanded and scrolls back.
    final scrollable =
        tester.state<ScrollableState>(find.byType(Scrollable).first);
    scrollable.position.jumpTo(0);
    await tester.pumpAndSettle();
    await tester.tap(upNextTarget);
    await tester.pumpAndSettle();
    expect(farAction, findsOneWidget);
    expect(tester.getRect(farCard).top, lessThan(640));
    expect(tester.getRect(farAction).bottom, lessThanOrEqualTo(640));

    // Reduced motion + existing focusEventId path for off-screen unbuilt target.
    await tester.pumpWidget(MediaQuery(
      data: const MediaQueryData(disableAnimations: true),
      child: MaterialApp(
        locale: const Locale('zh'),
        supportedLocales: const [Locale('en'), Locale('zh')],
        localizationsDelegates: GlobalMaterialLocalizations.delegates,
        theme: buildMozeTheme(Brightness.light, amoled: false),
        home: const MozeV070SchedulePage(
          workspaceScope: 'local',
          focusEventId: 'ev_far',
        ),
      ),
    ));
    await tester.pumpAndSettle();
    expect(farCard, findsOneWidget);
    expect(farAction, findsOneWidget);
    expect(tester.getRect(farCard).top, lessThan(640));
    expect(tester.getRect(farAction).bottom, lessThanOrEqualTo(640));
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(const SizedBox());
    await tester.pump(const Duration(seconds: 3));
  });

  testWidgets(
      'composer attachment intake stays compact across summary expansion, scrolls to all fields/confirm/collapse, and keeps standalone preview expanded',
      (tester) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(390, 844);
    addTearDown(tester.view.reset);

    var sendCalls = 0;
    var analyzeMode = 'unknown';
    final savedAttachments = <Map<String, Object?>>[];
    messenger.setMockMethodCallHandler(mozeFrontendChannel, (call) async {
      final args = call.arguments is Map
          ? Map<String, Object?>.from(call.arguments as Map)
          : <String, Object?>{};
      switch (call.method) {
        case 'getActiveWorkspace':
          return {'mode': 'local'};
        case 'getChatSnapshot':
          return {
            'threadId': 't1',
            'botId': 'b1',
            'ownerName': '个人助理',
            'model': '默认模型',
            'threads': [
              {'threadId': 't1', 'title': '报价核对'}
            ],
            'messages': <Object?>[],
            'busy': false,
          };
        case 'getChatDraft':
          return '保持草稿与拼音状态';
        case 'saveChatDraft':
          return null;
        case 'getChatAttachmentsDraft':
          return savedAttachments;
        case 'saveChatAttachmentsDraft':
          savedAttachments
            ..clear()
            ..addAll([
              for (final row in (args['attachments'] as List? ?? const []))
                Map<String, Object?>.from(row as Map),
            ]);
          return null;
        case 'getAllFilesAccess':
          return true;
        case 'pickChatAttachments':
          return [
            {
              'id': 'att_quote',
              'kind': 'file',
              'name': '报价单.pdf',
              'path': '/local/报价单.pdf',
              'mime': 'application/pdf',
              'size': 2048,
              'sha256':
                  'cccccccccccccccccccccccccccccccccccccccccccccccccccccccccccccccc',
            },
          ];
        case 'v070ContentAnalyze':
          if (analyzeMode == 'unknown') {
            return {
              'ok': true,
              'kind': 'unknown',
              'bytes': 2048,
            };
          }
          return {
            'ok': true,
            'kind': 'pdf',
            'text': '明天下午三点去 B 座 808 开会，带最新报价单，路程 25 分钟',
            'pages': [
              {
                'page': 1,
                'text': '明天下午三点去 B 座 808 开会，带最新报价单，路程 25 分钟',
              }
            ],
          };
        case 'v070TakePendingShare':
          return {'events': <Object?>[]};
        case 'sendChatMessage':
          sendCalls++;
          return {'ok': true};
        default:
          return null;
      }
    });

    await tester.pumpWidget(MaterialApp(
      locale: const Locale('zh'),
      supportedLocales: const [Locale('en'), Locale('zh')],
      localizationsDelegates: GlobalMaterialLocalizations.delegates,
      theme: buildMozeTheme(Brightness.light, amoled: false),
      home: const FlutterChatPage(botId: 'b1', threadId: 't1'),
    ));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 400));

    // Pick unknown-content file via real file picker path.
    await tester.tap(find.byTooltip('附件与输入选项'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('文件'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('选择本次附件'));
    await tester.pumpAndSettle();

    final controller = MozeV070IntakeController.shared;
    final firstIntake = controller.intakesFor('local').single;
    expect(find.text('1 个附件'), findsOneWidget);
    expect(find.text('报价单.pdf'), findsOneWidget);
    expect(find.text('聊天附件'), findsOneWidget);
    expect(find.text('从附件提取安排'), findsOneWidget);
    expect(find.textContaining('已附 1 个文件'), findsNothing);
    expect(find.textContaining('本机文件'), findsNothing);
    expect(find.byKey(ValueKey('v070-intake-parse-${firstIntake.eventId}')),
        findsNothing);

    // Expanding composer summary keeps attachment strip + compact intake bar visible without clipping.
    await tester.tap(find.byKey(const ValueKey('v070-composer-summary-toggle')));
    await tester.pumpAndSettle();
    final fieldTop = tester.getRect(find.byType(MozeComposerField)).top;
    final compactBarRect = tester.getRect(
        find.byKey(ValueKey('v070-intake-toggle-${firstIntake.eventId}')));
    expect(find.text('去向: 本机 · 个人助理'), findsOneWidget);
    expect(find.text('报价单.pdf'), findsOneWidget);
    expect(find.text('从附件提取安排'), findsOneWidget);
    expect(compactBarRect.bottom, lessThanOrEqualTo(fieldTop));

    // Expand intake card for unknown file: no repeated "本机文件".
    await tester.tap(
        find.byKey(ValueKey('v070-intake-toggle-${firstIntake.eventId}')));
    await tester.pumpAndSettle();
    expect(find.textContaining('本机文件'), findsNothing);
    expect(find.textContaining('已保留附件原件'), findsOneWidget);

    // Switch to schedulable file, pick via real entry, keep compact first, then expand and scroll through all fields & buttons.
    await tester.pumpWidget(const SizedBox());
    await tester.pump(const Duration(seconds: 3));
    await clearIntakes();
    savedAttachments.clear();
    analyzeMode = 'schedulable';

    await tester.pumpWidget(MaterialApp(
      locale: const Locale('zh'),
      supportedLocales: const [Locale('en'), Locale('zh')],
      localizationsDelegates: GlobalMaterialLocalizations.delegates,
      theme: buildMozeTheme(Brightness.light, amoled: false),
      home: const FlutterChatPage(botId: 'b1', threadId: 't1'),
    ));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 400));

    await tester.tap(find.byTooltip('附件与输入选项'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('文件'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('选择本次附件'));
    await tester.pumpAndSettle();

    final intake = controller.intakesFor('local').single;
    expect(intake.analyzing, isFalse);
    expect(intake.files.single.hasText, isTrue);
    expect(find.text('查看解析结果'), findsOneWidget);
    expect(find.byKey(ValueKey('v070-intake-parse-${intake.eventId}')),
        findsNothing);

    // Expand summary AND intake card together, parse drafts, and verify every field & action is scrollable into view.
    await tester.tap(find.byKey(const ValueKey('v070-composer-summary-toggle')));
    await tester.pumpAndSettle();
    await tester
        .tap(find.byKey(ValueKey('v070-intake-toggle-${intake.eventId}')));
    await tester.pumpAndSettle();

    await tester.ensureVisible(
        find.byKey(ValueKey('v070-intake-parse-${intake.eventId}')));
    await tester
        .tap(find.byKey(ValueKey('v070-intake-parse-${intake.eventId}')));
    await tester.pumpAndSettle();

    final draftId = '${intake.eventId}_0';
    final composerFieldTop = tester.getRect(find.byType(MozeComposerField)).top;
    for (final key in [
      ValueKey('v070-intake-title-$draftId'),
      ValueKey('v070-intake-location-$draftId'),
      ValueKey('v070-intake-travel-$draftId'),
      ValueKey('v070-intake-todo-${intake.eventId}'),
      ValueKey('v070-intake-schedule-${intake.eventId}'),
      ValueKey('v070-intake-followup-${intake.eventId}'),
      ValueKey('v070-intake-delegate-${intake.eventId}'),
      ValueKey('v070-intake-collapse-${intake.eventId}'),
      ValueKey('v070-intake-dismiss-${intake.eventId}'),
    ]) {
      final target = find.byKey(key);
      await tester.ensureVisible(target);
      await tester.pump();
      final rect = tester.getRect(target);
      expect(rect.top, greaterThanOrEqualTo(0),
          reason: '$key should scroll cleanly inside viewport');
      expect(rect.bottom, lessThanOrEqualTo(composerFieldTop + 1),
          reason: '$key must not be truncated behind input row');
    }

    // Collapsing via bottom Collapse button preserves draft, attachment and parsed drafts.
    await tester.ensureVisible(
        find.byKey(ValueKey('v070-intake-collapse-${intake.eventId}')));
    await tester
        .tap(find.byKey(ValueKey('v070-intake-collapse-${intake.eventId}')));
    await tester.pumpAndSettle();
    expect(find.textContaining('查看解析结果（1 项）'), findsOneWidget);
    expect(find.text('报价单.pdf'), findsOneWidget);
    expect(
      tester
          .widget<TextField>(find.descendant(
            of: find.byType(MozeComposerField),
            matching: find.byType(TextField),
          ))
          .controller!
          .text,
      '保持草稿与拼音状态',
    );
    expect(sendCalls, 0);

    // Standalone preview page MUST still auto-expand by default (both for
    // attachments/picks and system shares).
    await tester.pumpWidget(const SizedBox());
    await tester.pump(const Duration(seconds: 3));
    await clearIntakes();

    final standalone = await controller.ingestAttachmentRows(
      'local',
      [
        {
          'id': 'att_standalone',
          'kind': 'file',
          'name': '独立预览附件.pdf',
          'path': '/local/独立预览附件.pdf',
          'mime': 'application/pdf',
          'size': 2048,
        },
      ],
      source: 'attachment',
    );
    expect(standalone, isNotNull);
    await tester.pumpWidget(MaterialApp(
      locale: const Locale('zh'),
      supportedLocales: const [Locale('en'), Locale('zh')],
      localizationsDelegates: GlobalMaterialLocalizations.delegates,
      theme: buildMozeTheme(Brightness.light, amoled: false),
      home: const MozeV070IntakeStandalonePage(workspaceScope: 'local'),
    ));
    await tester.pumpAndSettle();
    expect(find.byKey(ValueKey('v070-intake-parse-${standalone!.eventId}')),
        findsOneWidget);
    expect(find.textContaining('明天下午三点去 B 座 808 开会'), findsOneWidget);
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(const SizedBox());
    await tester.pump(const Duration(seconds: 3));
  });

  testWidgets(
      'FlutterChatPage message action row stays overflow-free at 280dp 1.8x and keeps Reply/Retry/Humanize reachable via More',
      (tester) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(280, 620);
    addTearDown(tester.view.reset);

    messenger.setMockMethodCallHandler(mozeFrontendChannel, (call) async {
      switch (call.method) {
        case 'getActiveWorkspace':
          return {'mode': 'local'};
        case 'getChatSnapshot':
          return {
            'threadId': 't1',
            'botId': 'b1',
            'ownerName': '个人助理',
            'model': '默认模型',
            'threads': [
              {'threadId': 't1', 'title': '窄屏操作测试'}
            ],
            'messages': [
              {
                'id': 'u1',
                'role': 'user',
                'kind': 'text',
                'text': '帮我总结报价单重点',
              },
              {
                'id': 'm1',
                'role': 'bot',
                'kind': 'text',
                'text': '这是窄屏测试回复正文。',
              },
            ],
            'busy': false,
          };
        case 'getChatDraft':
          return '';
        case 'getChatAttachmentsDraft':
          return const <Object?>[];
        case 'v070TakePendingShare':
          return {'events': <Object?>[]};
        default:
          return null;
      }
    });

    await tester.pumpWidget(MediaQuery(
      data: const MediaQueryData(textScaler: TextScaler.linear(1.8)),
      child: MaterialApp(
        locale: const Locale('zh'),
        supportedLocales: const [Locale('en'), Locale('zh')],
        localizationsDelegates: GlobalMaterialLocalizations.delegates,
        theme: buildMozeTheme(Brightness.light, amoled: false),
        home: const FlutterChatPage(botId: 'b1', threadId: 't1'),
      ),
    ));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 400));

    expect(tester.takeException(), isNull);
    expect(find.text('复制'), findsOneWidget);
    final more = find.text('更多');
    expect(more, findsOneWidget);
    await tester.tap(more);
    await tester.pumpAndSettle();

    expect(find.text('引用回复'), findsOneWidget);
    expect(find.text('说人话'), findsOneWidget);
    expect(find.text('重新编辑提问'), findsOneWidget);

    await tester.tap(find.text('引用回复'));
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('v070-composer-summary-label')),
        findsOneWidget);
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(const SizedBox());
    await tester.pump(const Duration(seconds: 3));
  });
}
