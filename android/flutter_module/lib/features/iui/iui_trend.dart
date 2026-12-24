import 'dart:math' as math;
import 'package:material_ui/material_ui.dart';
import 'package:flutter/services.dart';

/// No network or model round trip. Pointer previews do not write the store.
class IuiTrend extends StatelessWidget {
  const IuiTrend(
      {super.key,
      required this.points,
      required this.label,
      required this.index,
      required this.change,
      required this.unit});
  final List<(String, double)> points;
  final String label, unit;
  final int index;
  final void Function(int, bool)? change;
  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    String describe(int i) {
      final selected = points[i];
      return '${selected.$1}   ${selected.$2.toStringAsFixed(2).replaceFirst(RegExp(r'\.?0+$'), '')}$unit';
    }

    final value = describe(index);
    final last = points.length - 1;
    void move(int delta) => change?.call((index + delta).clamp(0, last), true);
    return Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
      Wrap(
          alignment: WrapAlignment.spaceBetween,
          spacing: 12,
          runSpacing: 4,
          children: [
            Text(label, style: theme.textTheme.bodyLarge),
            Text(value,
                style: theme.textTheme.titleMedium
                    ?.copyWith(fontWeight: FontWeight.w600))
          ]),
      Semantics(
          slider: true,
          label: label,
          value: value,
          increasedValue: index < last ? describe(index + 1) : null,
          decreasedValue: index > 0 ? describe(index - 1) : null,
          onIncrease: change == null || index == last ? null : () => move(1),
          onDecrease: change == null || index == 0 ? null : () => move(-1),
          child: CallbackShortcuts(
              bindings: {
                if (change != null) ...{
                  const SingleActivator(LogicalKeyboardKey.arrowLeft): () =>
                      move(-1),
                  const SingleActivator(LogicalKeyboardKey.arrowRight): () =>
                      move(1),
                }
              },
              child: FocusableActionDetector(
                  enabled: change != null,
                  child: LayoutBuilder(builder: (context, c) {
                    void seek(double x, bool save) {
                      final at =
                          ((x - 10) / math.max(1, c.maxWidth - 20) * last)
                              .round()
                              .clamp(0, last);
                      if (save) Focus.of(context).requestFocus();
                      if (save || at != index) change?.call(at, save);
                    }

                    return MouseRegion(
                        cursor: change == null
                            ? MouseCursor.defer
                            : SystemMouseCursors.precise,
                        onHover: change == null
                            ? null
                            : (e) => seek(e.localPosition.dx, false),
                        child: GestureDetector(
                            behavior: HitTestBehavior.opaque,
                            onTapUp: change == null
                                ? null
                                : (e) => seek(e.localPosition.dx, true),
                            onHorizontalDragUpdate: change == null
                                ? null
                                : (e) => seek(e.localPosition.dx, false),
                            onHorizontalDragEnd: change == null
                                ? null
                                : (e) => seek(e.localPosition.dx, true),
                            child: CustomPaint(
                                size: const Size(double.infinity, 144),
                                painter: _Line(
                                    points,
                                    index,
                                    theme.colorScheme.primary,
                                    Focus.of(context).hasFocus))));
                  })))),
      LayoutBuilder(builder: (context, c) {
        final font = MediaQuery.textScalerOf(context)
            .scale(theme.textTheme.bodySmall?.fontSize ?? 12);
        final room = (c.maxWidth - 20) / last;
        final all = points.length <= 14 &&
            points.every((p) => (p.$1.length + 1) * font <= room);
        if (!all) {
          return Row(children: [
            Expanded(
                child: Text(points.first.$1, style: theme.textTheme.bodySmall)),
            Expanded(
                child: Text(points.last.$1,
                    textAlign: TextAlign.end, style: theme.textTheme.bodySmall))
          ]);
        }
        return SizedBox(
            height: font * 1.8,
            child: Stack(children: [
              for (int i = 0; i <= last; i++)
                Positioned(
                    left: i == 0
                        ? 0
                        : i == last
                            ? null
                            : 10 + room * i - room / 2,
                    right: i == last ? 0 : null,
                    width: room,
                    child: Text(points[i].$1,
                        textAlign: i == 0
                            ? TextAlign.left
                            : i == last
                                ? TextAlign.right
                                : TextAlign.center,
                        style: theme.textTheme.bodySmall?.copyWith(
                            color: i == index
                                ? theme.colorScheme.primary
                                : theme.colorScheme.onSurfaceVariant,
                            fontWeight: i == index
                                ? FontWeight.bold
                                : FontWeight.normal)))
            ]));
      }),
    ]);
  }
}

class _Line extends CustomPainter {
  const _Line(this.points, this.index, this.color, this.focused);
  final bool focused;
  final List<(String, double)> points;
  final int index;
  final Color color;
  @override
  void paint(Canvas canvas, Size size) {
    final ys = points.map((e) => e.$2);
    final low = ys.reduce(math.min), high = ys.reduce(math.max);
    Offset at(int i) => Offset(
        10 + (size.width - 20) * i / (points.length - 1),
        high == low
            ? size.height / 2
            : 14 + (size.height - 28) * (high - points[i].$2) / (high - low));
    final path = Path()..moveTo(at(0).dx, at(0).dy);
    for (int i = 1; i < points.length; i++) {
      path.lineTo(at(i).dx, at(i).dy);
    }
    final current = at(index);
    canvas.drawLine(Offset(current.dx, 6), Offset(current.dx, size.height - 4),
        Paint()..color = color.withValues(alpha: 0.35));
    canvas.drawPath(
        path,
        Paint()
          ..style = PaintingStyle.stroke
          ..strokeJoin = StrokeJoin.round
          ..strokeWidth = 2.5
          ..color = color);
    if (points.length <= 14) {
      for (int i = 0; i < points.length; i++) {
        if (i != index) canvas.drawCircle(at(i), 3, Paint()..color = color);
      }
    }
    canvas.drawCircle(
        current, 9, Paint()..color = color.withValues(alpha: 0.18));
    if (focused) {
      canvas.drawCircle(
          current,
          10,
          Paint()
            ..style = PaintingStyle.stroke
            ..color = color);
    }
    canvas.drawCircle(current, 5, Paint()..color = color);
  }

  @override
  bool shouldRepaint(_Line old) =>
      old.focused != focused ||
      old.index != index ||
      old.color != color ||
      old.points != points;
}
