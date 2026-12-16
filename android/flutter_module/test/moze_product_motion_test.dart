import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:openmausbot_flutter/widgets/moze_product_motion.dart';

Duration _ms(int value) => Duration(milliseconds: value);

void main() {
  for (final percent in [20, 50, 80]) {
    testWidgets('panel retraces at $percent% without stale dismissals',
        (t) async {
      final motion = MozePanelMotion(vsync: t);
      addTearDown(motion.dispose);
      motion.open(reduced: false);
      await t.pump();
      await t.pump(_ms(180 * percent ~/ 100));
      final before = motion.value;
      expect(
          before, closeTo(Curves.easeOutCubic.transform(percent / 100), .001));
      final canceled = motion.close(reduced: false, commit: false);
      expect(motion.value, before);
      await t.pump();
      await t.pump(_ms(14));
      final midway = motion.value;
      expect(midway, inExclusiveRange(0, before));
      motion.open(reduced: false);
      expect(motion.value, midway);
      expect(await canceled, isFalse);
      await t.pump();
      await t.pump(_ms(185));
      expect(motion.value, 1);

      final reverse = motion.close(reduced: false, commit: false);
      await t.pump();
      await t.pump(_ms(140 * percent ~/ 100));
      final reversed = motion.value;
      expect(reversed,
          closeTo(Curves.easeOutCubic.transform(1 - percent / 100), .001));
      motion.open(reduced: false);
      expect(motion.value, reversed);
      expect(await reverse, isFalse);
      await t.pumpAndSettle();
      expect(motion.value, 1);
    });
  }

  testWidgets(
      'explicit actions reserve one result; reset/dispose cancel stale tickets',
      (t) async {
    final motion = MozePanelMotion(vsync: t);
    motion.open(reduced: true);
    final confirmed = motion.close(reduced: false, commit: true);
    expect(motion.committing, isTrue);
    await t.pump();
    await t.pump(_ms(31));
    final p = motion.value;
    expect(await motion.close(reduced: true, commit: true), isFalse);
    motion.open(reduced: true);
    expect(motion.value, p);
    await t.pumpAndSettle();
    expect(await confirmed, isTrue);
    expect(await motion.close(reduced: true, commit: true), isFalse);
    motion.reset();
    expect(motion.committing, isFalse);

    motion.open(reduced: true);
    final removed = motion.close(reduced: false, commit: true);
    motion.reset();
    expect(await removed, isFalse);

    motion.open(reduced: true);
    final interrupted = motion.close(reduced: true, commit: false);
    motion.open(reduced: true);
    expect(motion.value, 1);
    expect(await interrupted, isFalse);
    final gone = motion.close(reduced: false, commit: false);
    motion.dispose();
    expect(await gone, isFalse);
  });

  testWidgets(
      'outgoing details accept neither input nor focus and never hit the list underneath',
      (t) async {
    final motion = MozePanelMotion(vsync: t);
    final focus = FocusNode();
    final semantics = t.ensureSemantics();
    addTearDown(focus.dispose);
    addTearDown(motion.dispose);
    var list = 0;
    var actions = 0;
    var builds = 0;
    Widget pane() => MaterialApp(
          home: Stack(fit: StackFit.expand, children: [
            GestureDetector(
                onTap: () => list++, behavior: HitTestBehavior.opaque),
            MozePanelTransition(
              motion: motion,
              child: Builder(builder: (context) {
                builds++;
                return Focus(
                  focusNode: focus,
                  child: GestureDetector(
                    behavior: HitTestBehavior.opaque,
                    onTap: () => actions++,
                    child: const Center(child: Text('Open result')),
                  ),
                );
              }),
            ),
          ]),
        );
    motion.open(reduced: true);
    await t.pumpWidget(pane());
    final center = t.getCenter(find.text('Open result'));
    await t.tapAt(center);
    expect(actions, 1);
    expect(focus.canRequestFocus, isTrue);
    expect(find.semantics.byLabel('Open result'), findsOneWidget);
    final result = motion.close(reduced: false, commit: false);
    await t.pumpWidget(pane());
    final initialBuilds = builds;
    await t.pump(_ms(64));
    await t.tapAt(center);
    expect(actions, 1);
    expect(list, 0);
    expect(focus.canRequestFocus, isFalse);
    expect(find.semantics.byLabel('Open result'), findsNothing);
    expect(builds, initialBuilds, reason: 'Detail subtree rebuilt on a tick');
    motion.open(reduced: false);
    await t.pumpWidget(pane());
    expect(await result, isFalse);
    await t.pumpAndSettle();
    await t.tapAt(center);
    expect(actions, 2);
    expect(list, 0);
    await t.pumpWidget(const SizedBox.shrink());
    semantics.dispose();
  });

  testWidgets(
      'A→B→C→B→A preserves alpha, offset, z-order and the active action',
      (t) async {
    final actions = <String>[];
    final builds = <String, int>{};
    final pages = [
      for (final id in ['A', 'B', 'C'])
        Builder(builder: (context) {
          builds[id] = (builds[id] ?? 0) + 1;
          return GestureDetector(
            behavior: HitTestBehavior.opaque,
            onTap: () => actions.add(id),
            child: Center(child: Text(id)),
          );
        }),
    ];
    Future<void> select(int index, {bool reduce = false}) async {
      await t.pumpWidget(MaterialApp(
        home: MediaQuery(
          data: MediaQueryData(disableAnimations: reduce),
          child: MozeTabStack(index: index, pages: pages),
        ),
      ));
    }

    (double, double) pose(String id) {
      final label = find.text(id);
      final opacity = t.widget<Opacity>(
          find.ancestor(of: label, matching: find.byType(Opacity)).first);
      return (opacity.opacity, t.getCenter(label).dx);
    }

    await select(0);
    await select(1);
    await t.pump(_ms(36));
    final a = pose('A');
    final b = pose('B');
    expect(b.$1, inExclusiveRange(0, 1));
    expect(b.$2, greaterThan(a.$2));
    await select(2);
    expect(pose('A'), a);
    expect(pose('B'), b);
    await t.pump(_ms(90));
    final c = pose('C');
    expect(c.$1, inExclusiveRange(0, 1));
    await select(1);
    expect(pose('B'), b);
    expect(pose('C'), c);
    await t.tapAt(const Offset(400, 300));
    expect(actions, isEmpty, reason: 'C still covers B');
    await t.pump(_ms(65));
    final b2 = pose('B');
    final c2 = pose('C');
    expect(b2.$1, greaterThan(b.$1));
    expect(c2.$1, lessThan(c.$1));
    expect(b2.$1 * (1 - c2.$1), greaterThanOrEqualTo(.5));
    await t.tapAt(const Offset(400, 300));
    expect(actions, ['B']);
    final snapshot = Map.of(builds);
    await select(0);
    expect(pose('B'), b2);
    expect(pose('C'), c2);
    await t.pump(_ms(50));
    await t.pump(_ms(50));
    await t.pumpAndSettle();
    expect(builds, snapshot);
    expect(pose('A'), a);
    expect(find.text('B'), findsNothing);
    expect(find.text('C'), findsNothing);
    await t.tapAt(const Offset(400, 300));
    expect(actions, ['B', 'A']);
    await select(1);
    await t.pump(_ms(30));
    await select(1, reduce: true);
    expect(pose('B'), a);
    expect(find.text('A'), findsNothing);
    await select(2, reduce: true);
    expect(pose('C'), a);
    expect(find.text('B'), findsNothing);
  });

  testWidgets(
      'configured reorder retains page state, removal releases stale layers',
      (t) async {
    Future<void> select(int index, List<String> ids) async {
      await t.pumpWidget(MaterialApp(
          home: MozeTabStack(
        index: index,
        ids: ids,
        pages: [for (final id in ids) TextField(key: ValueKey(id))],
      )));
    }

    await select(0, ['a', 'b']);
    await t.enterText(find.byType(TextField), 'keep this');
    await select(1, ['a', 'b']);
    await t.pump(_ms(48));
    await select(1, ['b', 'a']);
    await t.pumpAndSettle();
    expect(find.text('keep this'), findsOneWidget);
    await select(0, ['b', 'a']);
    await t.pump(_ms(20));
    await select(0, ['a']);
    expect(find.text('keep this'), findsOneWidget);
    expect(find.byKey(const ValueKey('b'), skipOffstage: false), findsNothing);
  });

  testWidgets(
      'system animation preference is honored by popup and sheet styles',
      (t) async {
    for (final reduced in [false, true]) {
      late AnimationStyle style;
      await t.pumpWidget(MediaQuery(
          data: MediaQueryData(disableAnimations: reduced),
          child: Builder(builder: (context) {
            style = MozeMotion.style(context);
            return const SizedBox.shrink();
          })));
      expect(style.duration, reduced ? Duration.zero : MozeMotion.enter);
      expect(style.reverseDuration, reduced ? Duration.zero : MozeMotion.exit);
    }
  });

  testWidgets(
      'menu and modal sheet reverse during entry and reopen for one result',
      (t) async {
    final results = <String>[];
    await t.pumpWidget(MaterialApp(home: Scaffold(
      body: Center(child: Builder(builder: (context) {
        final style = MozeMotion.style(context);
        return Column(mainAxisSize: MainAxisSize.min, children: [
          PopupMenuButton<String>(
            popUpAnimationStyle: style,
            itemBuilder: (_) =>
                const [PopupMenuItem(value: 'menu', child: Text('Choose'))],
            onSelected: results.add,
            child: const Text('Menu'),
          ),
          TextButton(
              onPressed: () async {
                final result = await showModalBottomSheet<String>(
                  context: context,
                  sheetAnimationStyle: style,
                  builder: (context) => TextButton(
                    onPressed: () => Navigator.pop(context, 'sheet'),
                    child: const Text('Choose'),
                  ),
                );
                if (result != null) results.add(result);
              },
              child: const Text('Sheet')),
        ]);
      })),
    )));
    for (final trigger in ['Menu', 'Sheet']) {
      await t.tap(find.text(trigger));
      await t.pump();
      await t.pump(_ms(63));
      expect(find.text('Choose'), findsOneWidget);
      await t.binding.handlePopRoute();
      await t.pumpAndSettle();
      expect(find.text('Choose'), findsNothing);
      expect(results, isNot(contains(trigger.toLowerCase())));
      await t.tap(find.text(trigger));
      await t.pumpAndSettle();
      await t.tap(find.text('Choose'));
      await t.pumpAndSettle();
      expect(find.text('Choose'), findsNothing);
    }
    expect(results, ['menu', 'sheet']);
  });

  testWidgets('obscured tab is inert below 50%; dock can reverse immediately',
      (t) async {
    final semantics = t.ensureSemantics();
    final focus = FocusNode();
    addTearDown(focus.dispose);
    final selected = ValueNotifier(0);
    addTearDown(selected.dispose);
    final hits = <int>[];
    final pages = [
      for (var i = 0; i < 3; ++i)
        Focus(
          focusNode: i == 1 ? focus : null,
          child: GestureDetector(
            behavior: HitTestBehavior.opaque,
            onTap: () => hits.add(i),
            child: Center(child: Text('Page $i')),
          ),
        ),
    ];
    await t.pumpWidget(MaterialApp(
        home: Scaffold(
            body: Column(children: [
      Expanded(
          child: ValueListenableBuilder<int>(
        valueListenable: selected,
        builder: (context, index, child) =>
            MozeTabStack(index: index, pages: pages),
      )),
      Row(children: [
        for (var i = 0; i < 3; ++i)
          TextButton(
              onPressed: () => selected.value = i, child: Text('Tab $i')),
      ]),
    ]))));
    Future<void> switchTo(int i) async {
      await t.tap(find.text('Tab $i'));
      await t.pump();
      expect(selected.value, i);
    }

    double opacity(int index) => t
        .widget<Opacity>(find
            .ancestor(
                of: find.text('Page $index'), matching: find.byType(Opacity))
            .first)
        .opacity;
    final center = t.getCenter(find.text('Page 0'));
    await switchTo(1);
    await t.pump(_ms(16));
    expect(opacity(1), inExclusiveRange(0, .5));
    await t.tapAt(center);
    expect(hits, isEmpty);
    expect(focus.canRequestFocus, isFalse);
    expect(find.semantics.byLabel('Page 1'), findsNothing);

    // While the body is blocked, the dock remains responsive.
    await switchTo(2);
    await t.pump(_ms(126));
    await switchTo(1);
    await t.pump(_ms(24));
    double share() => opacity(1) * (1 - opacity(2));
    expect(share(), lessThan(.5));
    await t.tapAt(center);
    expect(hits, isEmpty);
    expect(focus.canRequestFocus, isFalse);
    expect(find.semantics.byLabel('Page 1'), findsNothing);
    await t.pump(_ms(60));
    expect(share(), greaterThanOrEqualTo(.5));
    expect(focus.canRequestFocus, isTrue);
    expect(find.semantics.byLabel('Page 1'), findsOne);
    await t.tapAt(center);
    expect(hits, [1]);
    await t.pumpAndSettle();
    await t.pumpWidget(const SizedBox.shrink());
    semantics.dispose();
  });
}
