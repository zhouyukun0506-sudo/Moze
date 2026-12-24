import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:openmausbot_flutter/main.dart'
    show
        HomeShell,
        FloatingDock,
        FlutterChatPage,
        SettingsHubPage,
        HelpAboutPage;
import 'package:openmausbot_flutter/workspace_desktop_shell.dart';

const _native = MethodChannel('com.openmausbot.android/frontend');
const _rail = ValueKey('desktop-compact-rail');
const _input = ValueKey('command-palette-input');

void main() {
  test('thread creation accepts only returned thread IDs, never task IDs', () {
    expect(mozeCreatedThreadId('thread-1'), 'thread-1');
    expect(
        mozeCreatedThreadId({
          'task': {'id': 'task', 'threadId': 'thread-2'}
        }),
        'thread-2');
    expect(mozeCreatedThreadId({'threadId': 'thread-3'}), 'thread-3');
    for (final value in [
      null,
      '   ',
      {'id': 'task'},
      {
        'task': {'threadId': 123}
      }
    ]) {
      expect(mozeCreatedThreadId(value), isNull);
    }
  });

  final calls = <MethodCall>[];
  Future<void> init(WidgetTester tester, double width,
      {double height = 780}) async {
    calls.clear();
    debugDefaultTargetPlatformOverride = TargetPlatform.macOS;
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = Size(width, height);
    final messenger = tester.binding.defaultBinaryMessenger;
    messenger.setMockMethodCallHandler(_native, (call) async {
      calls.add(call);
      switch (call.method) {
        case 'getHomeSnapshot':
          return {
            'running': true,
            'bots': [
              {'id': 'a', 'name': 'Iris', 'threadId': 'one'}
            ]
          };
        case 'getChatSnapshot':
          return {
            'threadId': (call.arguments as Map)['threadId'],
            'ownerName': 'Iris',
            'messages': [],
            'threads': []
          };
        case 'createChatThread':
          return {
            'task': {'id': 'not-thread', 'threadId': 'fresh'}
          };
        case 'getAboutInfo':
          return {'sdk': 'macOS 27.0', 'android': 'Version 27'};
        case 'getSurfaceSnapshot':
          return <String, Object?>{};
        default:
          return null;
      }
    });
    addTearDown(() {
      messenger.setMockMethodCallHandler(_native, null);
      tester.view.resetPhysicalSize();
      tester.view.resetDevicePixelRatio();
      debugDefaultTargetPlatformOverride = null;
    });
  }

  Widget home() => MaterialApp(
          home: HomeShell(
        onThemeChanged: (_) {},
        appearanceMode: 'light',
        language: 'en',
        onLanguageChanged: (_) {},
      ));
  Future<void> chord(WidgetTester tester, LogicalKeyboardKey key,
      {bool shift = false}) async {
    await tester.sendKeyDownEvent(LogicalKeyboardKey.metaLeft,
        platform: 'macos');
    if (shift) {
      await tester.sendKeyDownEvent(LogicalKeyboardKey.shiftLeft,
          platform: 'macos');
    }
    await tester.sendKeyEvent(key, platform: 'macos');
    if (shift) {
      await tester.sendKeyUpEvent(LogicalKeyboardKey.shiftLeft,
          platform: 'macos');
    }
    await tester.sendKeyUpEvent(LogicalKeyboardKey.metaLeft, platform: 'macos');
    await tester.pumpAndSettle();
  }

  testWidgets(
      'Mac stays desktop at 1024/840/839/800/620 with chat focus and draft intact',
      (tester) async {
    await init(tester, 1024);
    await tester.pumpWidget(home());
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('sidebar-bot-a')));
    await tester.pumpAndSettle();
    final page = find.byType(FlutterChatPage);
    final original = tester.state(page);
    final field =
        find.descendant(of: page, matching: find.byType(EditableText)).first;
    await chord(tester, LogicalKeyboardKey.keyL);
    await tester.pump();
    expect(tester.widget<EditableText>(field).focusNode.hasFocus, isTrue);
    await tester.enterText(field, 'Keep my draft');
    await tester.pump();
    final focus = FocusManager.instance.primaryFocus;
    expect(focus, isNotNull);
    for (final w in [840, 839, 800, 620, 800, 840, 1024]) {
      tester.view.physicalSize = Size(w.toDouble(), 780);
      await tester.pumpAndSettle();
      expect(find.byType(FloatingDock), findsNothing);
      expect(find.byKey(_rail), w < 840 ? findsOneWidget : findsNothing);
      expect(tester.state(page), same(original));
      expect(tester.widget<FlutterChatPage>(page).threadId, 'one');
      expect(find.text('Keep my draft'), findsOneWidget);
      expect(FocusManager.instance.primaryFocus, same(focus));
      expect(tester.takeException(), isNull);
    }
    await chord(tester, LogicalKeyboardKey.keyK);
    expect(find.byKey(_input), findsOneWidget);
    await tester.sendKeyEvent(LogicalKeyboardKey.escape);
    await tester.pumpAndSettle();
    expect(FocusManager.instance.primaryFocus, same(focus));
    await chord(tester, LogicalKeyboardKey.backslash);
    expect(find.byKey(_rail), findsOneWidget);
    expect(tester.state(page), same(original));
    expect(FocusManager.instance.primaryFocus, same(focus));
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets(
      'Mac compact sidebar preserves surface and independent collapse choice',
      (tester) async {
    await init(tester, 800);
    await tester.pumpWidget(home());
    await tester.pumpAndSettle();
    const inbox = ValueKey('desktop-rail-inbox');
    await tester.tap(find.byKey(inbox));
    await tester.pumpAndSettle();
    expect(tester.widget<IconButton>(find.byKey(inbox)).isSelected, isTrue);
    await tester.tap(find.byKey(const ValueKey('desktop-sidebar-expand')));
    await tester.pumpAndSettle();
    expect(find.byKey(_rail), findsNothing);
    expect(
        tester
            .widget<MozeDesktopSidebar>(find.byType(MozeDesktopSidebar))
            .selectedNavId,
        'inbox');
    await tester.tap(find.byKey(const ValueKey('desktop-sidebar-toggle')));
    await tester.pumpAndSettle();
    for (final w in [840, 1024, 839, 800]) {
      tester.view.physicalSize = Size(w.toDouble(), 780);
      await tester.pumpAndSettle();
      expect(
          tester
              .widget<MozeDesktopSidebar>(find.byType(MozeDesktopSidebar))
              .selectedNavId,
          'inbox');
      expect(find.byKey(_rail), w < 840 ? findsOneWidget : findsNothing);
      expect(tester.takeException(), isNull);
    }
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('Mac chat and assistant shortcuts invoke different flows',
      (tester) async {
    await init(tester, 800);
    await tester.pumpWidget(home());
    await tester.pumpAndSettle();
    await chord(tester, LogicalKeyboardKey.keyN);
    expect(calls.where((c) => c.method == 'createChatThread').single.arguments,
        {'botId': 'a', 'groupId': ''});
    expect(
        tester.widget<FlutterChatPage>(find.byType(FlutterChatPage)).threadId,
        'fresh');
    await chord(tester, LogicalKeyboardKey.keyN, shift: true);
    expect(find.text('New bot'), findsOneWidget);
    expect(calls.where((c) => c.method == 'createBot'), isEmpty);
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets(
      'palette navigates all entries, filters, runs once and dismisses on Escape',
      (tester) async {
    await init(tester, 839);
    final ran = <int>[];
    await tester.pumpWidget(MaterialApp(
        home: Builder(
            builder: (context) => Scaffold(
                body: TextButton(
                    onPressed: () => showDialog<void>(
                        context: context,
                        builder: (_) => MozeCommandPaletteDialog(
                            entries: List.generate(
                                24,
                                (i) => MozeCommandEntry(
                                    title: 'Action $i',
                                    subtitle: 'Item',
                                    icon: Icons.folder,
                                    onSelect: () => ran.add(i))))),
                    child: const Text('Open'))))));
    Future<void> open() async {
      await tester.tap(find.text('Open'));
      await tester.pumpAndSettle();
    }

    await open();
    await tester.sendKeyEvent(LogicalKeyboardKey.arrowUp);
    await tester.pumpAndSettle();
    expect(find.text('Action 23').hitTestable(), findsOneWidget);
    await tester.sendKeyEvent(LogicalKeyboardKey.enter);
    await tester.pumpAndSettle();
    expect(ran, [23]);
    await open();
    await tester.enterText(find.byKey(_input), 'Action 1');
    await tester.sendKeyEvent(LogicalKeyboardKey.arrowDown);
    await tester.sendKeyEvent(LogicalKeyboardKey.enter);
    await tester.pumpAndSettle();
    expect(ran, [23, 10]);
    await open();
    await tester.enterText(find.byKey(_input), 'not-found');
    await tester.sendKeyEvent(LogicalKeyboardKey.enter);
    await tester.pumpAndSettle();
    expect(find.text('No matching command.'), findsOneWidget);
    await tester.sendKeyEvent(LogicalKeyboardKey.escape);
    await tester.pumpAndSettle();
    expect(find.byKey(_input), findsNothing);
    expect(ran, [23, 10]);
  });

  testWidgets('palette scrolls the selected item into view at 200 percent',(tester) async {
    await init(tester, 840, height:700);
    await tester.pumpWidget(MaterialApp(
      builder:(context,child)=> MediaQuery(data:MediaQuery.of(context).copyWith(textScaler:const TextScaler.linear(2)),child:child!),
      home:Builder(builder:(context)=>Scaffold(body:TextButton(onPressed:()=> showDialog<void>(context:context,builder:(_)=>MozeCommandPaletteDialog(
        entries:List.generate(40,(i)=>MozeCommandEntry(title:'Act $i',subtitle:'Item',icon:Icons.folder,onSelect:(){}))
      )),child:const Text('Open'))))));
    await tester.tap(find.text('Open'));
    await tester.pumpAndSettle();
    for (var i=1;i<=30;i++) {
      await tester.sendKeyEvent(LogicalKeyboardKey.arrowDown);
      await tester.pumpAndSettle();
      expect(find.text('Act $i').hitTestable(),findsOneWidget);
      expect(tester.takeException(),isNull);
    }
    await tester.sendKeyEvent(LogicalKeyboardKey.escape);
    await tester.pumpAndSettle();
    expect(find.byType(MozeCommandPaletteDialog),findsNothing);
  });

  testWidgets(
      'Mac settings filter Android-only capabilities; Android keeps its own controls',
      (tester) async {
    await init(tester, 800, height: 3200);
    Widget settings() => MaterialApp(
        home: SettingsHubPage(
            running: true,
            language: 'en',
            onLanguageChanged: (_) {},
            showToolCalls: true,
            onShowToolCallsChanged: (_) {},
            onOpenNativeRoute: (_) {},
            onOpenAppearance: () {}));
    await tester.pumpWidget(settings());
    await tester.pumpAndSettle();
    for (final title in [
      'App permissions',
      'All files access',
      'Terminal & CLI',
      'Plan and billing'
    ]) {
      expect(find.text(title), findsNothing);
    }
    expect(find.text('Advanced'), findsOneWidget);
    expect(calls.any((call) => call.method == 'getAllFilesAccess'), isFalse);
    await tester.pumpWidget(const MaterialApp(home: HelpAboutPage()));
    await tester.pumpAndSettle();
    expect(find.textContaining('macOS 27.0'), findsOneWidget);
    expect(find.textContaining('Android Version'), findsNothing);
    debugDefaultTargetPlatformOverride = TargetPlatform.android;
    await tester.pumpWidget(settings());
    await tester.pumpAndSettle();
    for (final title in [
      'App permissions',
      'All files access',
      'Terminal & CLI',
      'Plan and billing'
    ]) {
      expect(find.text(title), findsOneWidget);
    }
    expect(calls.any((call) => call.method == 'getAllFilesAccess'), isTrue);
    expect(usesMozeDesktop(800), isFalse);
  });
}
