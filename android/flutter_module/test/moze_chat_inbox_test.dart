import 'dart:async';

import 'package:flutter/gestures.dart'
    show PointerDeviceKind, kSecondaryMouseButton;
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:openmausbot_flutter/widgets/moze_chat_inbox.dart';

String _text(String en, String zh) => en;

Widget _app(Widget child,
        {bool mac = false, double scale = 1, bool reduced = false}) =>
    MaterialApp(
      theme: ThemeData(
        platform: mac ? TargetPlatform.macOS : TargetPlatform.android,
        brightness: mac ? Brightness.dark : Brightness.light,
      ),
      home: Scaffold(
          body: MediaQuery(
        data: MediaQueryData(
            textScaler: TextScaler.linear(scale), disableAnimations: reduced),
        child: child,
      )),
    );

MozeInboxRow _row(
  List<MozeInboxAction> calls, {
  String? scope,
  bool busy = false,
  Object unread = true,
  bool? pinned,
  Future<void> Function()? open,
}) =>
    MozeInboxRow(
      scope: scope,
      text: _text,
      data: {
        'threadId': 't',
        'botId': 'b',
        'unread': unread,
        'updatedAt': DateTime(2024, 1, 1).millisecondsSinceEpoch,
        if (pinned != null) 'pinned': pinned,
      },
      title: 'Itinerary for an extended journey across Japan',
      subtitle: 'Review the timetable',
      activeLabel: busy ? 'Working' : null,
      identity: const Icon(Icons.chat_bubble_outline),
      onOpen: open ??
          () async {
            calls.add(MozeInboxAction.open);
          },
      onAction: (action) async {
        calls.add(action);
      },
      allowArchive: true,
    );

MozeInboxList _list(
  TextEditingController input, {
  ValueChanged<String>? onQuery,
  ValueChanged<String>? onFilter,
  List<MozeInboxEntry> threads = const [],
  MozeInboxRowBuilder? builder,
  bool loading = false,
  String filter = 'recent',
}) =>
    MozeInboxList(
      text: _text,
      onRefresh: () async {},
      header: [if (input.text.isEmpty) const Text('Continue')],
      search: input,
      query: input.text,
      onQuery: onQuery ?? (_) {},
      filter: filter,
      onFilter: onFilter ?? (_) {},
      botsCount: loading ? 0 : 1,
      bots: const [],
      botHeader: const Text('Bots'),
      botBuilder: (_) => const SizedBox(),
      threads: threads,
      threadBuilder: builder ?? (_) => const SizedBox(),
      loading: loading,
    );

void main() {
  final tile = find.byKey(const ValueKey('thread-tile-t'));
  final button = find.byKey(const ValueKey('thread-menu-t'));
  test(
      'timestamps use local calendar boundaries; malformed values remain absent',
      () {
    final now = DateTime(2026, 1, 1, 0, 2);
    String format(Object? x) => mozeInboxTime(x, now, _text);
    expect(format(DateTime(2026, 1, 1, 0, 1).millisecondsSinceEpoch), '00:01');
    expect(format(DateTime(2025, 12, 31, 23, 59).millisecondsSinceEpoch),
        'Yesterday');
    expect(format(DateTime(2025, 12, 30).millisecondsSinceEpoch), '2025/12/30');
    for (final x in [null, 0, -1, '', double.nan, double.infinity, 1e30]) {
      expect(format(x), '');
    }
  });
  testWidgets('lazy slivers retain input order and build only nearby rows',
      (tester) async {
    final input = TextEditingController();
    addTearDown(input.dispose);
    final built = <int>{};
    final rows = List.generate(5000, (i) => <String, Object?>{'id': 4999 - i});
    await tester.pumpWidget(_app(_list(input, threads: rows, builder: (e) {
      final id = e['id'] as int;
      built.add(id);
      return SizedBox(height: 60, child: Text('Row $id'));
    })));
    expect(built.length, lessThan(30));
    expect(tester.getTopLeft(find.text('Row 4999')).dy,
        lessThan(tester.getTopLeft(find.text('Row 4998')).dy));
    await tester.drag(find.byType(CustomScrollView), const Offset(0, -600));
    await tester.pumpAndSettle();
    expect(built.length, lessThan(70));
    expect(built.contains(4989), isTrue);
    expect(built.contains(0), isFalse);
  });
  testWidgets(
      'search keeps Chinese composition while header changes; clear restores filter',
      (tester) async {
    final input = TextEditingController();
    addTearDown(input.dispose);
    String filter = 'recent';
    await tester.pumpWidget(_app(StatefulBuilder(
        builder: (context, update) => _list(
              input,
              filter: filter,
              onQuery: (_) => update(() {}),
              onFilter: (value) => update(() => filter = value),
            ))));
    await tester.tap(find.text('Bots (1)'));
    await tester.pumpAndSettle();
    expect(filter, 'bots');
    await tester.showKeyboard(find.byType(TextField));
    final state = tester.state<EditableTextState>(find.byType(EditableText));
    const typed = TextEditingValue(
        text: 'ni',
        selection: TextSelection.collapsed(offset: 2),
        composing: TextRange(start: 0, end: 2));
    tester.testTextInput.updateEditingValue(typed);
    await tester.pump();
    expect(tester.state<EditableTextState>(find.byType(EditableText)),
        same(state));
    expect(input.value, typed);
    expect(find.text('Continue'), findsNothing);
    expect(find.text('No matching bots or conversations.'), findsOneWidget);
    await tester.tap(find.byTooltip('Clear'));
    await tester.pumpAndSettle();
    expect(input.text, isEmpty);
    expect(filter, 'bots');
    expect(find.text('Continue'), findsOneWidget);
  });
  testWidgets('loading skeleton yields to empty action', (tester) async {
    final input = TextEditingController();
    addTearDown(input.dispose);
    await tester.pumpWidget(_app(_list(input, loading: true)));
    expect(find.bySemanticsLabel('Loading conversations'), findsOneWidget);
    expect(find.text('No recent conversations'), findsNothing);
    String? selected;
    await tester.pumpWidget(_app(_list(input, onFilter: (f) => selected = f)));
    await tester.tap(find.text('Choose a bot'));
    expect(selected, 'bots');
  });
  testWidgets('pending conversation cannot be opened twice', (tester) async {
    int n = 0;
    final completer = Completer<void>();
    await tester.pumpWidget(_app(_row([], open: () async {
      n++;
      await completer.future;
    })));
    await tester.tap(tile);
    await tester.tap(tile);
    expect(n, 1);
    completer.complete();
    await tester.pump();
    await tester.tap(tile);
    expect(n, 2);
  });
  testWidgets(
      'swipe opens actions only at threshold; long press rechecks scope after await',
      (tester) async {
    final calls = <MozeInboxAction>[];
    await tester.pumpWidget(_app(_row(calls)));
    await tester.drag(tile, const Offset(-28, 0));
    await tester.pumpAndSettle();
    expect(find.text('Pin'), findsNothing);
    await tester.drag(tile, const Offset(-100, 0));
    await tester.pumpAndSettle();
    expect(find.text('Pin'), findsOneWidget);
    expect(find.text('Unpin'), findsOneWidget);
    expect(calls, isEmpty);
    await tester.tap(find.text('Pin'));
    await tester.pumpAndSettle();
    expect(calls, [MozeInboxAction.pin]);
    await tester.longPress(tile);
    await tester.pumpAndSettle();
    await tester.pumpWidget(_app(_row(calls, scope: 'different')));
    await tester.tap(find.text('Archive conversation'));
    await tester.pumpAndSettle();
    expect(calls, [MozeInboxAction.pin]);
  });
  testWidgets(
      'secondary click on desktop reflects known flags; suppress archive while busy',
      (tester) async {
    final calls = <MozeInboxAction>[];
    await tester.pumpWidget(
        _app(_row(calls, busy: true, pinned: true), mac: true, reduced: true));
    await tester.tap(tile,
        buttons: kSecondaryMouseButton, kind: PointerDeviceKind.mouse);
    await tester.pumpAndSettle();
    expect(find.text('Pin'), findsNothing);
    expect(find.text('Archive conversation'), findsNothing);
    await tester.tap(find.text('Unpin'));
    await tester.pumpAndSettle();
    expect(calls, [MozeInboxAction.unpin]);
  });
  testWidgets(
      'narrow 200% view preserves count semantics; boolean unread never invents a number',
      (tester) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(320, 650);
    addTearDown(tester.view.resetDevicePixelRatio);
    addTearDown(tester.view.resetPhysicalSize);
    await tester.pumpWidget(
        _app(_row([], pinned: true, unread: 170, busy: true), scale: 2));
    expect(find.bySemanticsLabel(RegExp('170 unread')), findsOneWidget);
    expect(find.text('99+'), findsOneWidget);
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(_app(_row([]), scale: 2));
    expect(find.bySemanticsLabel(RegExp('Unread')), findsOneWidget);
    expect(find.text('1'), findsNothing);
    await tester.tap(button);
    await tester.pumpAndSettle();
    expect(find.text('Archive conversation'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });
}
