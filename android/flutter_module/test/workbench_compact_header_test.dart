import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:openmausbot_flutter/predictive_back.dart';
import 'package:openmausbot_flutter/widgets/workbench_compact_header.dart';

import 'predictive_back_test.dart' show sendBackGesture;

Finder _find(String key) => find.byKey(ValueKey('work-$key'));

Future<void> _tap(WidgetTester t, String key) async {
  await t.ensureVisible(_find(key));
  await t.pumpAndSettle();
  await t.tap(_find(key));
  await t.pumpAndSettle();
}

Future<List<String>> _start(
  WidgetTester t, {
  Size size = const Size(390, 844),
  double scale = 1,
  bool available = true,
  bool compact = false,
  bool reduce = false,
}) async {
  t.view.devicePixelRatio = 1;
  t.view.physicalSize = size;
  addTearDown(() {
    t.view.resetViewInsets();
    t.view.resetPhysicalSize();
    t.view.resetDevicePixelRatio();
  });
  await t.runAsync(() async {
    final loader = FontLoader('GoogleSans')
      ..addFont(rootBundle.load('assets/fonts/GoogleSans-Variable.ttf'));
    await loader.load();
  });
  final calls = <String>[];
  final router = PredictiveBackRouter();
  var projects = false;
  var selected = 'all';
  await t.pumpWidget(MaterialApp(
    theme: ThemeData(
      platform: TargetPlatform.android,
      fontFamily: 'GoogleSans',
      visualDensity: compact ? VisualDensity.compact : VisualDensity.standard,
    ),
    navigatorObservers: [router],
    builder: (context, child) => MediaQuery(
      data: MediaQuery.of(context).copyWith(
          textScaler: TextScaler.linear(scale), disableAnimations: reduce),
      child: PredictiveBackPopups(router: router, child: child!),
    ),
    home: StatefulBuilder(
        builder: (_, update) => Scaffold(
              appBar: AppBar(),
              body: ListView(
                padding:
                    const EdgeInsets.symmetric(horizontal: 16, vertical: 8),
                keyboardDismissBehavior:
                    ScrollViewKeyboardDismissBehavior.onDrag,
                children: [
                  WorkbenchCompactHeader(
                    search: const TextField(
                      key: ValueKey('work-search'),
                      decoration: InputDecoration(
                        prefixIcon: Icon(Icons.search),
                        suffixIcon: Icon(Icons.history),
                        isDense: true,
                        hintText: 'Search',
                      ),
                    ),
                    projects: projects,
                    onScope: (v) {
                      calls.add('project:$v');
                      update(() => projects = v);
                    },
                    filterBar: const SizedBox(
                        height: 48, key: ValueKey('work-normal')),
                    filters: const [
                      (id: 'all', label: 'All', count: 12),
                      (id: 'waiting', label: 'Needs you', count: 2),
                      (id: 'running', label: 'Running', count: 2),
                      (id: 'issues', label: 'Review', count: 2),
                      (id: 'done', label: 'Done', count: 6),
                    ],
                    selected: selected,
                    onFilter: (v) {
                      calls.add('filter:$v');
                      update(() => selected = v);
                    },
                    onRefresh: () => calls.add('refresh'),
                    onBrief: available ? () => calls.add('brief') : null,
                    onSchedules: () => calls.add('schedules'),
                    onInbox: () => calls.add('inbox'),
                  ),
                  const Divider(height: 1),
                  for (var i = 0; i < 18; i++)
                    SizedBox(key: ValueKey('work-row$i'), height: 64),
                ],
              ),
            )),
  ));
  await t.pumpAndSettle();
  return calls;
}

void _targets(WidgetTester t) {
  for (final key in ['scope', 'more', 'filter-picker']) {
    if (_find(key).evaluate().isEmpty) continue;
    final size = t.getSize(_find(key));
    expect(size.width, greaterThanOrEqualTo(48), reason: key);
    expect(size.height, greaterThanOrEqualTo(48), reason: key);
  }
}

void main() {
  testWidgets(
      'rotation keeps focused search, composition, first rows and IME room',
      (t) async {
    await _start(t);
    expect(t.getTopLeft(_find('row0')).dy, lessThanOrEqualTo(168));
    expect(_find('normal'), findsOneWidget);
    _targets(t);
    await t.showKeyboard(_find('search'));
    const composing = TextEditingValue(
      text: 'Bei',
      selection: TextSelection.collapsed(offset: 3),
      composing: TextRange(start: 0, end: 3),
    );
    t.testTextInput.updateEditingValue(composing);
    await t.pumpAndSettle();
    final before = t.state<EditableTextState>(find.byType(EditableText));
    t.view.viewInsets = const FakeViewPadding(bottom: 182);
    t.view.physicalSize = const Size(844, 390);
    await t.pumpAndSettle();
    _targets(t);
    expect(_find('normal'), findsNothing);
    expect(t.getTopLeft(_find('row0')).dy, lessThanOrEqualTo(120));
    final after = t.state<EditableTextState>(find.byType(EditableText));
    expect(after, same(before));
    expect(after.widget.controller.value, composing);
    expect(after.widget.focusNode.hasFocus, isTrue);
    t.view.resetViewInsets();
    t.view.physicalSize = const Size(320, 640);
    await t.pumpAndSettle();
    expect(t.state<EditableTextState>(find.byType(EditableText)), same(before));
    expect(before.widget.controller.value, composing);
    expect(t.takeException(), isNull);
  });

  testWidgets(
      'large text: scope and status accessible without horizontal clipping',
      (t) async {
    final calls =
        await _start(t, size: const Size(320, 640), scale: 2, compact: true);
    _targets(t);
    expect(_find('normal'), findsNothing);
    expect(t.getTopLeft(_find('row0')).dy, lessThan(300));
    await _tap(t, 'scope');
    await _tap(t, 'projects');
    await _tap(t, 'filter-picker');
    await _tap(t, 'waiting');
    expect(calls, ['project:true', 'filter:waiting']);
    expect(find.text('Needs you  2').hitTestable(), findsOneWidget);
    await _tap(t, 'more');
    await _tap(t, 'inbox');
    expect(calls.last, 'inbox');
    expect(t.takeException(), isNull);
  });

  testWidgets('narrow menu exposes scope; no duplicate sheet or action',
      (t) async {
    final calls = await _start(t, size: const Size(360, 780));
    final show = t.widget<IconButton>(_find('more')).onPressed!;
    show();
    show();
    await t.pumpAndSettle();
    expect(_find('projects'), findsOneWidget);
    await _tap(t, 'projects');
    expect(_find('projects'), findsNothing);
    for (final id in ['templates', 'schedules', 'refresh']) {
      await _tap(t, 'more');
      await _tap(t, id);
    }
    expect(calls, ['project:true', 'brief', 'schedules', 'refresh']);
    expect(t.takeException(), isNull);
  });

  testWidgets(
      'predictive cancel stays on the menu; commit only closes that menu',
      (t) async {
    final calls = await _start(t, available: false);
    await _tap(t, 'more');
    expect(t.widget<ListTile>(_find('templates')).enabled, isFalse);
    for (final cancel in [true, false]) {
      await sendBackGesture(t, 'startBackGesture');
      await sendBackGesture(t, 'updateBackGestureProgress', touchX: 146);
      await sendBackGesture(
          t, cancel ? 'cancelBackGesture' : 'commitBackGesture');
      await t.pumpAndSettle();
      expect(_find('templates'), cancel ? findsOneWidget : findsNothing);
    }
    expect(calls, isEmpty);
    expect(_find('search'), findsOneWidget);
    expect(t.takeException(), isNull);
  });

  testWidgets('disabled motion and an interrupted menu preserve the query',
      (t) async {
    final calls = await _start(t, reduce: true);
    await t.enterText(_find('search'), 'rail');
    await t.pumpAndSettle();
    await t.tap(_find('more'));
    await t.pump();
    await t.pump();
    expect(_find('inbox').hitTestable(), findsOneWidget);
    await t.binding.handlePopRoute();
    await t.pumpAndSettle();
    expect(_find('inbox'), findsNothing);
    final field = t.state<EditableTextState>(find.byType(EditableText));
    expect(field.widget.controller.text, 'rail');
    expect(field.widget.focusNode.hasFocus, isFalse);
    expect(calls, isEmpty);
    expect(t.takeException(), isNull);
  });
}
