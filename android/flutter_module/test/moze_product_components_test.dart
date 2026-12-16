import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:openmausbot_flutter/widgets/moze_product_components.dart';

const _pane = ValueKey('pane');

Widget _host(
  Widget child, {
  TargetPlatform platform = TargetPlatform.android,
  double width = 320,
  double scale = 1,
  Brightness brightness = Brightness.light,
}) {
  final dark = brightness == Brightness.dark;
  return MaterialApp(
    theme: ThemeData(
      platform: platform,
      colorScheme: ColorScheme.fromSeed(
        seedColor: const Color(0xFF4386D5),
        brightness: brightness,
      ).copyWith(
        surface: dark ? const Color(0xFF121419) : const Color(0xFFF3F5F8),
        secondaryContainer:
            dark ? const Color(0xFF27384D) : const Color(0xFFDCE8F8),
        primary: dark ? const Color(0xFF9BC4FF) : const Color(0xFF285D9F),
        onSurfaceVariant:
            dark ? const Color(0xFFC2C8D1) : const Color(0xFF4D5662),
      ),
    ),
    home: Scaffold(
      body: MediaQuery(
        data: MediaQueryData(textScaler: TextScaler.linear(scale)),
        child: SizedBox(
          key: _pane,
          width: width,
          child: SingleChildScrollView(child: child),
        ),
      ),
    ),
  );
}

double _contrast(Color foreground, Color background) =>
    (foreground.computeLuminance() + .05) /
    (background.computeLuminance() + .05);

void main() {
  for (final brightness in Brightness.values) {
    testWidgets('all tones readable on $brightness plain and selected surfaces',
        (t) async {
      await t.pumpWidget(
          _host(const MozeStatusLabel('Ready'), brightness: brightness));
      final context = t.element(find.byType(MozeStatusLabel));
      final scheme = Theme.of(context).colorScheme;
      final colors =
          MozeTone.values.map((tone) => MozeStyle.color(context, tone)).toSet();
      expect(colors, hasLength(MozeTone.values.length));
      for (final tone in MozeTone.values) {
        final foreground = MozeStyle.color(context, tone);
        for (final background in [
          scheme.surface,
          scheme.secondaryContainer,
          if (brightness == Brightness.dark) Colors.black,
        ]) {
          final ratio = _contrast(foreground, background);
          expect(ratio > 1 ? ratio : 1 / ratio, greaterThanOrEqualTo(4.5),
              reason: '$tone on $background');
        }
      }
      expect(MozeStyle.time(context).fontFeatures,
          contains(const FontFeature.tabularFigures()));
      expect(MozeStyle.divider(context, indent: 28).indent, 28);
    });
  }

  testWidgets('headings, status and trailing action reflow at large type',
      (t) async {
    await t.pumpWidget(_host(
        Column(children: [
          const MozeSectionHeader('Activity',
              divider: true,
              trailing: TextButton(onPressed: null, child: Text('History'))),
          const MozeStatusLabel('Needs you',
              tone: MozeTone.attention,
              detail: 'Waiting for input',
              icon: Icons.schedule),
          MozeActionRow(children: [
            OutlinedButton(onPressed: () {}, child: const Text('Continue')),
            FilledButton(onPressed: () {}, child: const Text('Review')),
          ]),
        ]),
        width: 244,
        scale: 2));
    await t.pumpAndSettle();
    expect(t.takeException(), isNull);
    expect(t.getSemantics(find.text('Activity')),
        isSemantics(isHeader: true, label: 'Activity'));
    expect(
        find.bySemanticsLabel('Needs you, Waiting for input'), findsOneWidget);
    expect(t.getTopLeft(find.text('History')).dy,
        greaterThan(t.getTopLeft(find.text('Activity')).dy));
    expect(t.getTopLeft(find.byType(FilledButton)).dy,
        greaterThanOrEqualTo(t.getBottomLeft(find.byType(OutlinedButton)).dy));
    for (final finder in [
      find.byType(OutlinedButton),
      find.byType(FilledButton)
    ]) {
      expect(t.getSize(finder).height, greaterThanOrEqualTo(48));
      expect(t.getSize(finder).width, inInclusiveRange(48, 244));
    }
  });

  testWidgets('compact label keeps the full spoken status and detail',
      (t) async {
    await t.pumpWidget(_host(
      const MozeStatusLabel(
        '待确认',
        tone: MozeTone.attention,
        detail: '检查上传的文档并确认发送',
        icon: Icons.schedule,
        maxLines: 1,
      ),
      width: 220,
      scale: 2,
      brightness: Brightness.dark,
    ));
    await t.pumpAndSettle();
    expect(find.bySemanticsLabel('待确认, 检查上传的文档并确认发送'), findsOneWidget);
    final text = t.widget<Text>(find.descendant(
        of: find.byType(MozeStatusLabel), matching: find.byType(Text)));
    expect(text.maxLines, 1);
    expect(text.overflow, TextOverflow.ellipsis);
    expect(t.takeException(), isNull);
  });

  testWidgets('mobile recovery is announced, tappable at edge and invokes once',
      (t) async {
    var attempts = 0;
    await t.pumpWidget(_host(MozeFeedback(
      title: 'Could not load',
      message: 'Offline',
      error: true,
      actionLabel: 'Retry',
      onAction: () => attempts++,
    )));
    await t.pumpAndSettle();
    expect(
        find.byWidgetPredicate(
            (w) => w is Semantics && w.properties.liveRegion == true),
        findsOneWidget);
    final rect = t.getRect(find.byType(TextButton));
    expect(rect.height, greaterThanOrEqualTo(48));
    await t.tapAt(Offset(rect.center.dx, rect.top + 1));
    await t.pumpAndSettle();
    expect(attempts, 1);
    await t.pumpWidget(_host(const MozeFeedback(title: 'No matches')));
    await t.pumpAndSettle();
    expect(find.byType(TextButton), findsNothing);
    expect(find.text('No matches'), findsOneWidget);
    expect(t.takeException(), isNull);
  });

  testWidgets(
      'macOS end alignment, cap, keyboard and disabled controls survive relayout',
      (t) async {
    var calls = 0;
    Widget content(double width, [double? cap]) => _host(
        MozeActionRow(
          alignment: WrapAlignment.end,
          maxButtonWidth: cap,
          children: [
            const TextButton(onPressed: null, child: Text('Skip')),
            FilledButton(
                autofocus: true,
                onPressed: () => calls++,
                child: const Text('Review in original conversation')),
          ],
        ),
        width: width,
        platform: TargetPlatform.macOS);
    await t.pumpWidget(content(750));
    await t.pumpAndSettle();
    final enabled = find.byType(FilledButton);
    expect(t.getTopRight(enabled).dx, t.getTopRight(find.byKey(_pane)).dx);
    expect(t.getSize(enabled).width, 240);
    await t.tap(find.text('Skip'));
    expect(calls, 0);
    await t.pumpWidget(content(230, 156));
    await t.pumpAndSettle();
    expect(t.getTopRight(enabled).dx, t.getTopRight(find.byKey(_pane)).dx);
    expect(t.getSize(enabled).width, 156);
    await t.sendKeyEvent(LogicalKeyboardKey.enter);
    await t.pumpAndSettle();
    expect(calls, 1);
    expect(t.takeException(), isNull);
  });
}
