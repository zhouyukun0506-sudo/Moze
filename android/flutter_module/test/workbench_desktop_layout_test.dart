import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:openmausbot_flutter/widgets/workbench_desktop_layout.dart';

const _open = ValueKey('work-overview-open');
const _search = ValueKey('work-overview-search');
const _primary = ValueKey('work-detail-primary');
const _inspector = ValueKey('work-detail-inspector');

Future<void> _show(
  WidgetTester t, {
  required Widget body,
  Widget? footer,
  double width = 759,
  double height = 550,
  double scale = 1,
}) async {
  t.view.devicePixelRatio = 1;
  t.view.physicalSize = Size(width, height);
  addTearDown(() {
    t.view.resetPhysicalSize();
    t.view.resetDevicePixelRatio();
  });
  await t.pumpWidget(MaterialApp(
    theme: ThemeData(platform: TargetPlatform.macOS),
    home: MediaQuery(
      data: MediaQueryData(
          size: Size(width, height), textScaler: TextScaler.linear(scale)),
      child: Scaffold(body: body, bottomNavigationBar: footer),
    ),
  ));
  await t.pumpAndSettle();
}

void main() {
  testWidgets('overview waits for activation and removes stale targets',
      (t) async {
    var opens = 0;
    var searches = 0;
    await _show(t,
        body: WorkbenchDesktopOverview(
          title: 'Needs you',
          hint: 'Select a task',
          taskTitle: 'Atlas job 0',
          taskMeta: 'Needs you · Atlas',
          onOpen: () => opens++,
          onSearch: () => searches++,
        ));
    expect(opens, 0);
    expect(find.textContaining('Atlas job 0'), findsOneWidget);
    expect(find.text('Atlas job 0'), findsNothing);
    Focus.of(t.element(find.textContaining('Atlas job 0'))).requestFocus();
    await t.pump();
    await t.sendKeyEvent(LogicalKeyboardKey.enter);
    await t.pumpAndSettle();
    expect(opens, 1);
    await t.tap(find.byKey(_search));
    await t.pumpAndSettle();
    expect(searches, 1);
    await _show(t,
        body: const WorkbenchDesktopOverview(
          title: 'No results',
          hint: 'Try another filter',
          taskTitle: 'Stale title',
        ));
    expect(find.byKey(_open), findsNothing);
    expect(find.byKey(_search), findsNothing);
    expect(find.textContaining('Stale title'), findsNothing);
    expect(opens, 1);
  });

  testWidgets(
      'desktop action keeps its right inset without filling either pane',
      (t) async {
    var primary = 0;
    var secondary = 0;
    await _show(t,
        body: const SizedBox(),
        footer: WorkbenchDesktopFooter(
          label: '去原对话确认',
          onPressed: () => primary++,
          secondary: TextButton(
              onPressed: () => secondary++, child: const Text('Stop')),
        ));
    for (final width in [759.0, 471.0]) {
      t.view.physicalSize = Size(width, 550);
      await t.pumpAndSettle();
      final rect = t.getRect(find.byKey(_primary));
      expect(rect.width, inInclusiveRange(112, 180));
      expect(rect.height, inInclusiveRange(32, 40));
      expect(rect.right, closeTo(width - 18, .5));
      expect(rect.left, greaterThan(t.getRect(find.text('Stop')).right));
      await t.tap(find.byKey(_primary));
      await t.tap(find.text('Stop'));
      await t.pumpAndSettle();
    }
    expect(primary, 2);
    expect(secondary, 2);
  });

  testWidgets('compact 2x footer wraps without enabling a blocked action',
      (t) async {
    await _show(t,
        width: 270,
        scale: 2,
        body: const SizedBox(),
        footer: const WorkbenchDesktopFooter(
          label: 'Review in chat',
          onPressed: null,
          secondary: TextButton(onPressed: null, child: Text('Continue')),
        ));
    expect(t.takeException(), isNull);
    final button = t.getRect(find.byKey(_primary));
    expect(button.right, lessThanOrEqualTo(252));
    expect(button.top, greaterThan(t.getRect(find.text('Continue')).bottom));
    expect(t.widget<FilledButton>(find.byKey(_primary)).onPressed, isNull);
    expect(t.widget<TextButton>(find.byType(TextButton)).onPressed, isNull);
  });

  testWidgets(
      'detail splits below the full header, preserves scroll on resize, builds lazily',
      (t) async {
    var built = 0;
    await _show(t,
        body: WorkbenchDesktopBody(
          header: const [SizedBox(height: 60, key: ValueKey('heading'))],
          content: [
            for (var i = 0; i < 100; i++)
              Builder(builder: (_) {
                built++;
                return SizedBox(height: 60, key: ValueKey('row-$i'));
              }),
          ],
          tools: const [SizedBox(height: 120, key: ValueKey('model'))],
        ));
    final header = t.getRect(find.byKey(const ValueKey('heading')));
    final row = t.getRect(find.byKey(const ValueKey('row-0')));
    final inspector = t.getRect(find.byKey(_inspector));
    expect(inspector.width, inInclusiveRange(210, 240));
    expect(row.right, lessThan(inspector.left));
    expect(row.top, inspector.top);
    expect(row.top, header.bottom);
    expect(header.right, inspector.right);
    expect(built, lessThan(25));
    await t.drag(find.byType(CustomScrollView), const Offset(0, -400));
    await t.pumpAndSettle();
    final scroll = t.state<ScrollableState>(find.byType(Scrollable)).position;
    final offset = scroll.pixels;
    expect(offset, greaterThan(300));
    t.view.physicalSize = const Size(471, 550);
    await t.pumpAndSettle();
    expect(t.takeException(), isNull);
    expect(find.byKey(_inspector), findsNothing);
    expect(t.state<ScrollableState>(find.byType(Scrollable)).position,
        same(scroll));
    expect(scroll.pixels, closeTo(offset, .5));
    scroll.jumpTo(scroll.maxScrollExtent);
    await t.pumpAndSettle();
    expect(find.byKey(const ValueKey('model')), findsOneWidget);
    expect(t.getTopLeft(find.byKey(const ValueKey('model'))).dy,
        greaterThan(t.getBottomLeft(find.byKey(const ValueKey('row-99'))).dy));
    t.view.physicalSize = const Size(759, 550);
    await t.pumpAndSettle();
    expect(t.takeException(), isNull);
    expect(find.byKey(const ValueKey('row-99')), findsOneWidget);
  });

  testWidgets('enlarged type and missing tools do not reserve an empty rail',
      (t) async {
    await _show(t,
        scale: 1.6,
        body: const WorkbenchDesktopBody(
          content: [Text('Activity')],
          tools: [Text('Local model')],
        ));
    expect(find.byKey(_inspector), findsNothing);
    expect(t.getRect(find.text('Local model')).top,
        greaterThan(t.getRect(find.text('Activity')).bottom));
    await _show(t,
        body: const WorkbenchDesktopBody(
          content: [Text('Activity')],
          tools: [],
        ));
    expect(find.byKey(_inspector), findsNothing);
    expect(t.getSize(find.text('Activity')).width, 719);
  });

  testWidgets('pull to refresh is reachable even when no detail is loaded',
      (t) async {
    var refreshed = 0;
    await _show(t,
        body: RefreshIndicator(
          onRefresh: () async {
            refreshed++;
          },
          child: const WorkbenchDesktopBody(
              header: [Text('Retry')], content: [], tools: []),
        ));
    await t.drag(find.byType(CustomScrollView), const Offset(0, 400));
    await t.pumpAndSettle();
    expect(refreshed, 1);
  });
}
