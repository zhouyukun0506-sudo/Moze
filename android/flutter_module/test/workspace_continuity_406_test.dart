import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:openmausbot_flutter/workspace_desktop_shell.dart';

import 'chat_draft_race_test.dart' show Harness, newFile;

void main() {
  const switcher = ValueKey('desktop-workspace-switcher');
  final actions = <String>[];
  Future<void> mount(WidgetTester t,
      {String? device, bool compact = false, bool dark = false}) async {
    t.view.devicePixelRatio = 1;
    t.view.physicalSize = Size(compact ? 620 : 980, 440);
    addTearDown(t.view.resetPhysicalSize);
    addTearDown(t.view.resetDevicePixelRatio);
    await t.pumpWidget(MaterialApp(
        theme: dark ? ThemeData.dark() : ThemeData.light(),
        builder: (ctx, child) => MediaQuery(
            data: MediaQuery.of(ctx).copyWith(
              textScaler: const TextScaler.linear(2),
              disableAnimations: true,
            ),
            child: child!),
        home: Scaffold(
            body: SizedBox(
                width: compact ? 60 : 224,
                child: MozeDesktopSidebar(
                  compact: compact,
                  canExpand: false,
                  navIds: const ['home', 'inbox'],
                  labelsById: const {},
                  iconsById: const {},
                  selectedNavId: 'home',
                  activeChatBotId: 'a',
                  activeChatThreadId: 'one',
                  activeChatGroupId: null,
                  bots: List.generate(8, (i) => {'id': '$i', 'name': 'Bot $i'}),
                  threads: const [],
                  running: true,
                  engineCount: 1,
                  unreadCount: 0,
                  busyNewBot: false,
                  pairedComputers: const [
                    {'id': 'office', 'label': 'Studio', 'online': true}
                  ],
                  activeComputerId: device,
                  showWorkspaceSwitcher: true,
                  logoBuilder: (_) => const SizedBox.square(dimension: 24),
                  botAvatarBuilder: (_, __) =>
                      const SizedBox.square(dimension: 22),
                  onSelectNav: actions.add,
                  onSelectBot: (_) {},
                  onSelectThread: (_) {},
                  onNewBot: () {},
                  onNewChat: () {},
                  onOpenWorkspaceSwitcher: () => actions.add('switch'),
                  onOpenCommandPalette: () {},
                  onToggleSidebar: () {},
                  onOpenRoute: actions.add,
                  onEditLayout: () {},
                )))));
    await t.pumpAndSettle();
  }

  setUp(actions.clear);
  testWidgets(
      'narrow chat rail keeps the device, files and model actions reachable',
      (t) async {
    await mount(t, device: 'office', compact: true, dark: true);
    expect(find.byKey(switcher), findsOneWidget);
    expect(
        t.widget<IconButton>(find.byKey(switcher)).tooltip, contains('Studio'));
    for (final key in [
      switcher,
      const ValueKey('desktop-rail-files'),
      const ValueKey('desktop-rail-local-llm')
    ]) {
      await t.ensureVisible(find.byKey(key));
      await t.pumpAndSettle();
      await t.tap(find.byKey(key));
    }
    expect(actions, ['switch', 'files', 'local-llm']);
    expect(t.takeException(), isNull);
  });
  testWidgets('missing pinned device must never be presented as this device',
      (t) async {
    await mount(t, device: 'missing');
    expect(find.text('This device'), findsNothing);
    expect(find.text('Mac unavailable'), findsOneWidget);
    await t.tap(find.byKey(switcher));
    expect(actions, ['switch']);
  });
  testWidgets(
      'sidebar keeps each workspace scroll apart on switch, resize and return',
      (t) async {
    await mount(t);
    double offset() =>
        t.state<ScrollableState>(find.byType(Scrollable)).position.pixels;
    await t.drag(find.byType(ListView), const Offset(0, -225));
    await t.pumpAndSettle();
    final local = offset();
    expect(local, greaterThan(100));
    await mount(t, device: 'office', dark: true);
    expect(offset(), 0);
    await mount(t, device: 'office', compact: true);
    await mount(t);
    expect(offset(), closeTo(local, .5));
    expect(t.takeException(), isNull);
  });

  testWidgets(
      'return from Android file picker restores original text, caret and focus without sending',
      (t) async {
    final h = Harness();
    await h.mount(t);
    await h.type(t, '草稿 before');
    await h.flush(t);
    final field = find.byType(TextField).first;
    final original = t.widget<TextField>(field);
    original.controller!.selection = const TextSelection.collapsed(offset: 2);
    final before = original.controller!.value;
    await t.tap(find.byTooltip('Attachments and options'));
    await h.flush(t);
    await t.tap(find.text('Files'));
    await h.flush(t);
    await h.flush(t);
    await t.tap(find.text('Choose files'));
    await h.flush(t);
    expect(t.widget<TextField>(field).controller, same(original.controller));
    expect(t.widget<TextField>(field).controller!.value, before);
    expect(t.widget<TextField>(field).focusNode!.hasFocus, isTrue);
    expect(h.texts, {'local/a': '草稿 before'});
    expect(h.files, {
      'local/a': [newFile]
    });
    expect(h.sends, 0);
    await t.pumpWidget(const SizedBox());
    expect(t.takeException(), isNull);
  });
}
