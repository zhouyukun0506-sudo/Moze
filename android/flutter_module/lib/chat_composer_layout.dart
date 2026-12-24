import 'dart:math' as math;

import 'package:fl_clash/ui/liquid_glass.dart';
import 'package:fl_clash/ui/shape.dart';
import 'package:fl_clash/ui/surface.dart';
import 'package:fl_clash/ui/typography.dart';
import 'package:flutter/foundation.dart' show ValueListenable;
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

import 'app_icon.dart';
import 'widgets/chat_ui_components.dart' show MozeSoftShadow;
import 'widgets/moze_composer_input_island.dart';
import 'widgets/moze_liquid_surface.dart';
import 'widgets/moze_product_motion.dart';

/// A nonempty *valid* IME range belongs to the input method until it commits.
bool mozeIsComposing(TextEditingValue value) =>
    value.isComposingRangeValid && !value.composing.isCollapsed;

/// A soft compact breakpoint follows the viewport the Scaffold already
/// resized. A second timed IME animation here would lag a reversing gesture.
double mozeComposerRoom(double availableHeight) =>
    ((availableHeight - 244) / 112).clamp(0.0, 1.0);

double mozeComposerFieldInset(double availableHeight) =>
    6.0 + 7.0 * mozeComposerRoom(availableHeight);

double mozeComposerOuterVerticalGap(
  double availableHeight, {
  required bool floating,
}) {
  final room = mozeComposerRoom(availableHeight);
  return floating ? (4.0 + 6.0 * room) : (4.0 + 4.0 * room);
}

double mozeComposerFieldLimit(BuildContext context, double availableHeight) {
  final desktop = Theme.of(context).platform == TargetPlatform.macOS;
  return (availableHeight * .30).clamp(48.0, desktop ? 188.0 : 148.0);
}

/// Keep one editable subtree through reply, attachment and send/stop changes.
/// The parent Scaffold already follows the IME: never add its inset a second time.
class ChatComposerLayout extends StatelessWidget {
  const ChatComposerLayout({
    required this.tools,
    required this.field,
    required this.action,
    this.contextRows = const [],
    this.attachmentStrip,
    this.focusNode,
    this.wrapEditor,
    this.availableHeight = double.infinity,
    this.slotOrder = const ['tools', 'field', 'action'],
    this.floating = false,
    this.trailingReserveListenable,
    this.invertTrailingReserve = false,
    this.trailingReserveWidth = 56.0,
    super.key,
  });

  final Widget tools;
  final Widget field;
  final Widget action;
  final List<Widget> contextRows;
  final Widget? attachmentStrip;
  final FocusNode? focusNode;
  final Widget Function(Widget editor)? wrapEditor;
  final double availableHeight;
  final List<String> slotOrder;
  final bool floating;
  final ValueListenable<bool>? trailingReserveListenable;
  final bool invertTrailingReserve;
  final double trailingReserveWidth;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final duration = MediaQuery.disableAnimationsOf(context)
        ? Duration.zero
        : MozeMotion.release;
    final height = availableHeight.isFinite
        ? availableHeight
        : MediaQuery.sizeOf(context).height -
            MediaQuery.viewInsetsOf(context).bottom;
    final room = mozeComposerRoom(height);
    final macChat = floating && Theme.of(context).platform == TargetPlatform.macOS;
    final fieldInset = mozeComposerFieldInset(height);
    final outerVertical =
        mozeComposerOuterVerticalGap(height, floating: floating);
    final outerHorizontal =
        floating && MediaQuery.sizeOf(context).width >= 360 ? 14.0 : 12.0;
    // In short landscape windows put secondary rows in one bounded scroll
    // region, never shrink or remount the focused editable to fit them.
    final fieldType = Theme.of(context).platform == TargetPlatform.macOS
        ? AppTextStyle.subheadline
        : AppTextStyle.body;
    final oneLine = MediaQuery.textScalerOf(context).scale(fieldType.size) *
            (fieldType.leading / fieldType.size) +
        2 * fieldInset;
    final controlsInset =
        ((oneLine.clamp(0.0, mozeComposerFieldLimit(context, height)) - 48) / 2)
            .clamp(0.0, 42.0);
    final maxExtraHeight = (height * 0.56).clamp(264.0, 480.0);
    final extraHeight = (height -
            MediaQuery.paddingOf(context).bottom -
            mozeComposerFieldLimit(context, height) -
            (2 * outerVertical + 3))
        .clamp(0.0, maxExtraHeight);
    final radius = floating
        ? BorderRadius.lerp(AppRadius.xl, BorderRadius.circular(26), room)!
        : BorderRadius.lerp(AppRadius.lg, AppRadius.xxl, room)!;
    final extras = contextRows.isEmpty && attachmentStrip == null
        ? const SizedBox.shrink()
        : SingleChildScrollView(
            primary: false,
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                for (final row in contextRows)
                  row is MozeComposerInputIsland && row.embedded
                      ? row
                      : _NonEmptySlotPadding(
                          padding: const EdgeInsets.fromLTRB(10, 6, 8, 0),
                          child: row,
                        ),
                if (attachmentStrip != null) attachmentStrip!,
              ],
            ),
          );
    final editor = Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        ConstrainedBox(
          constraints: BoxConstraints(maxHeight: extraHeight),
          child: duration == Duration.zero
              ? extras
              : AnimatedSize(
                  duration: duration,
                  alignment: Alignment.bottomLeft,
                  curve: Curves.easeOutCubic,
                  child: extras,
                ),
        ),
        Row(
          crossAxisAlignment: CrossAxisAlignment.end,
          children: [
            for (final slot in slotOrder)
              if (slot == 'tools')
                Padding(
                    key: const ValueKey('tools'),
                    padding: EdgeInsets.only(bottom: controlsInset),
                    child: SizedBox.square(dimension: 48, child: tools))
              else if (slot == 'field')
                Expanded(key: const ValueKey('field'), child: field)
              else if (slot == 'action')
                Padding(
                    key: const ValueKey('action'),
                    padding: EdgeInsets.only(bottom: controlsInset),
                    child: action),
          ],
        ),
      ],
    );
    Widget surround(BuildContext context, Widget? child) {
      final focused = focusNode?.hasFocus ?? false;
      final dark = scheme.brightness == Brightness.dark;
      final highContrast = MediaQuery.highContrastOf(context);
      final glass = floating &&
          LiquidGlassScope.of(context) &&
          !highContrast;
      final focusSideColor = Color.lerp(
        scheme.onSurface.withValues(alpha: dark ? .22 : .18),
        scheme.primary.withValues(alpha: dark ? .34 : .26),
        0.38,
      )!;
      final idleSide = highContrast
          ? BorderSide(color: scheme.onSurface, width: 1.5)
          : floating
              ? (dark
                  ? BorderSide(
                      color: scheme.onSurface.withValues(alpha: .12),
                      width: .75,
                    )
                  : BorderSide(
                      color: scheme.onSurface.withValues(alpha: .065),
                      width: .65,
                    ))
              : BorderSide(
                  color: scheme.onSurface.withValues(alpha: dark ? .12 : .07),
                  width: .75,
                );
      final focusSide = highContrast
          ? BorderSide(color: scheme.onSurface, width: 2.0)
          : BorderSide(color: focusSideColor, width: 1.0);
      final cardFill = floating
          ? (dark
              ? SurfaceLevel.floatingOf(scheme).colorOf(scheme)
              : scheme.surfaceContainerLowest)
          : SurfaceLevel.card.colorOf(scheme);
      final Widget surfaceWidget;
      if (glass) {
        // The clip path is a pure function of the current layout size. When
        // the trailing reserve animates, the glass render object recomputes
        // its outline from the new size instead of stretching an interpolated
        // border. Only the focus edge is painted over time.
        final shape = RoundedSuperellipseBorder(borderRadius: radius);
        surfaceWidget = MozeLiquidSurface(
          shape: shape,
          style: mozeGlassStyle(scheme),
          child: TweenAnimationBuilder<double>(
            tween: Tween(end: focused ? 1 : 0),
            duration: duration,
            curve: Curves.easeOutCubic,
            builder: (context, amount, child) => DecoratedBox(
              position: DecorationPosition.foreground,
              decoration: ShapeDecoration(
                shape: shape.copyWith(
                  side: BorderSide.lerp(idleSide, focusSide, amount),
                ),
              ),
              child: child,
            ),
            child: child,
          ),
        );
      } else {
        surfaceWidget = AnimatedContainer(
          duration: duration,
          curve: Curves.easeOutCubic,
          clipBehavior: Clip.antiAlias,
          decoration: ShapeDecoration(
            color: cardFill,
            shape: RoundedSuperellipseBorder(
              borderRadius: radius,
              side: focused ? focusSide : idleSide,
            ),
          ),
          child: child,
        );
      }
      return MozeSoftShadow(
        borderRadius: radius,
        enabled: floating && !highContrast,
        elevated: focused,
        child: surfaceWidget,
      );
    }

    final insetEditor = macChat ? Padding(
        padding: EdgeInsets.all(4 * room), child: editor) : editor;
    final activeEditor = focusNode != null
        ? ListenableBuilder(
            listenable: focusNode!, builder: surround, child: insetEditor)
        : surround(context, insetEditor);
    final editorSurface = SurfaceScope(
      level: SurfaceLevel.card,
      child: wrapEditor?.call(activeEditor) ?? activeEditor,
    );
    final trailingListenable = trailingReserveListenable;
    final paddedEditor = trailingListenable == null
        ? Padding(
            padding: EdgeInsets.fromLTRB(
                outerHorizontal, outerVertical, outerHorizontal, outerVertical),
            child: editorSurface,
          )
        : ValueListenableBuilder<bool>(
            valueListenable: trailingListenable,
            child: editorSurface,
            builder: (context, value, child) {
              final reserved = invertTrailingReserve ? !value : value;
              return AnimatedPadding(
                duration: duration,
                curve: Curves.easeOutCubic,
                padding: EdgeInsetsDirectional.fromSTEB(
                  outerHorizontal,
                  outerVertical,
                  outerHorizontal + (reserved ? trailingReserveWidth : 0.0),
                  outerVertical,
                ),
                child: child,
              );
            },
          );
    return TextFieldTapRegion(
      child: Material(
        type: floating ? MaterialType.transparency : MaterialType.canvas,
        color: floating ? null : SurfaceLevel.page.colorOf(scheme),
        child: SafeArea(
          top: false,
          child: Align(
            heightFactor: 1,
            alignment: Alignment.bottomCenter,
            child: ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 720),
              child: paddedEditor,
            ),
          ),
        ),
      ),
    );
  }
}

class DraftImageTile extends StatefulWidget {
  const DraftImageTile({
    required this.path,
    required this.name,
    required this.removeLabel,
    required this.onRemove,
    this.onPreview,
    this.dimension = 84,
    super.key,
  });

  final String path;
  final String name;
  final String removeLabel;
  final VoidCallback onRemove;
  final VoidCallback? onPreview;
  final double dimension;

  @override
  State<DraftImageTile> createState() => _DraftImageTileState();
}

class _DraftImageTileState extends State<DraftImageTile> {
  static const _native = MethodChannel('com.openmausbot.android/frontend');
  late Future<Uint8List?> _thumbnail = _loadThumbnail();

  @override
  void didUpdateWidget(covariant DraftImageTile oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.path != widget.path) _thumbnail = _loadThumbnail();
  }

  Future<Uint8List?> _loadThumbnail() async {
    try {
      return await _native.invokeMethod<Uint8List>(
        'getChatDraftThumbnail',
        {'path': widget.path},
      );
    } on PlatformException {
      return null;
    } on MissingPluginException {
      return null;
    }
  }

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    const fallback = Center(child: AppIcon(Icons.image_outlined));
    return SizedBox.square(
      dimension: widget.dimension,
      child: ClipRSuperellipse(
        borderRadius: AppRadius.md,
        child: Stack(
          fit: StackFit.expand,
          children: [
            ColoredBox(
              color: context.raisedSurfaceLevel.colorOf(scheme),
              child: FutureBuilder<Uint8List?>(
                key: ValueKey(widget.path),
                future: _thumbnail,
                builder: (context, snapshot) => snapshot.hasData
                    ? Image.memory(snapshot.data!,
                        cacheWidth: 252,
                        fit: BoxFit.cover,
                        excludeFromSemantics: true,
                        errorBuilder: (_, __, ___) => fallback)
                    : fallback,
              ),
            ),
            Material(
              type: MaterialType.transparency,
              child: Semantics(
                label: widget.name,
                button: widget.onPreview != null,
                child: InkWell(onTap: widget.onPreview),
              ),
            ),
            PositionedDirectional(
              top: 0,
              end: 0,
              child: IconButton(
                tooltip: widget.removeLabel,
                onPressed: widget.onRemove,
                style: IconButton.styleFrom(
                  foregroundColor: Colors.white,
                  backgroundColor: Colors.black.withValues(alpha: .6),
                  fixedSize: const Size.square(28),
                  minimumSize: const Size.square(28),
                  padding: EdgeInsets.zero,
                  visualDensity: VisualDensity.standard,
                  tapTargetSize: MaterialTapTargetSize.padded,
                ),
                icon: const AppIcon(Icons.close, size: 16),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

/// A single tap target owns the current command; the paint alone transitions.
/// Reversing the command reverses each opacity from its current value.
class ComposerRoundAction extends StatelessWidget {
  const ComposerRoundAction({
    required this.icon,
    required this.label,
    required this.onPressed,
    required this.background,
    required this.foreground,
    this.onLongPress,
    this.showTooltip = true,
    super.key,
  });

  final IconData icon;
  final String label;
  final VoidCallback? onPressed;
  final VoidCallback? onLongPress;
  final Color background;
  final Color foreground;
  final bool showTooltip;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final duration = MediaQuery.disableAnimationsOf(context)
        ? Duration.zero
        : MozeMotion.release;
    const glyphs = [Icons.arrow_upward, Icons.stop, Icons.mic_none];
    return SizedBox.square(
      dimension: 48,
      child: Stack(alignment: Alignment.center, children: [
        AnimatedContainer(
          width: 36,
          height: 36,
          duration: duration,
          curve: Curves.easeOutCubic,
          decoration: BoxDecoration(
            shape: BoxShape.circle,
            color: onPressed == null
                ? SurfaceLevel.inset.colorOf(scheme)
                : background,
          ),
          child: Stack(alignment: Alignment.center, children: [
            for (final glyph in glyphs.contains(icon) ? glyphs : [icon])
              AnimatedOpacity(
                key: ValueKey(glyph),
                duration: duration,
                opacity: icon == glyph ? 1 : 0,
                curve: Curves.easeOutCubic,
                child: AppIcon(glyph,
                    size: glyph == Icons.mic_none ? 21 : 20,
                    color: onPressed == null
                        ? scheme.onSurfaceVariant
                        : foreground),
              ),
          ]),
        ),
        // Do not reinterpret a held press after a stream starts or stops.
        // Only the hit target is replaced, so the paint can reverse in place.
        Material(
          type: MaterialType.transparency,
          child: IconButton(
            key: ValueKey((icon, onPressed != null)),
            tooltip: showTooltip ? label : null,
            onPressed: onPressed,
            onLongPress: onLongPress,
            style: IconButton.styleFrom(
              padding: EdgeInsets.zero,
              minimumSize: const Size.square(48),
              visualDensity: VisualDensity.standard,
              shape: const CircleBorder(),
            ),
            icon: const SizedBox.shrink(),
          ),
        ),
      ]),
    );
  }
}

/// Applies [padding] only when [child] lays out with non-zero height so hidden
/// or empty context widgets never leave dead vertical spacing above the input.
class _NonEmptySlotPadding extends SingleChildRenderObjectWidget {
  const _NonEmptySlotPadding({
    required this.padding,
    required super.child,
  });

  final EdgeInsets padding;

  @override
  RenderObject createRenderObject(BuildContext context) =>
      _RenderNonEmptySlotPadding(padding);

  @override
  void updateRenderObject(
    BuildContext context,
    _RenderNonEmptySlotPadding renderObject,
  ) {
    renderObject.padding = padding;
  }
}

class _RenderNonEmptySlotPadding extends RenderShiftedBox {
  _RenderNonEmptySlotPadding(this._padding) : super(null);

  EdgeInsets _padding;
  set padding(EdgeInsets value) {
    if (_padding == value) return;
    _padding = value;
    markNeedsLayout();
  }

  @override
  double computeMinIntrinsicWidth(double height) {
    final child = this.child;
    if (child == null) return 0.0;
    final h = child.getMinIntrinsicHeight(double.infinity);
    return h <= 0.0
        ? 0.0
        : child.getMinIntrinsicWidth(height) + _padding.horizontal;
  }

  @override
  double computeMaxIntrinsicWidth(double height) {
    final child = this.child;
    if (child == null) return 0.0;
    final h = child.getMaxIntrinsicHeight(double.infinity);
    return h <= 0.0
        ? 0.0
        : child.getMaxIntrinsicWidth(height) + _padding.horizontal;
  }

  @override
  double computeMinIntrinsicHeight(double width) {
    final child = this.child;
    if (child == null) return 0.0;
    final h = child
        .getMinIntrinsicHeight(math.max(0.0, width - _padding.horizontal));
    return h <= 0.0 ? 0.0 : h + _padding.vertical;
  }

  @override
  double computeMaxIntrinsicHeight(double width) {
    final child = this.child;
    if (child == null) return 0.0;
    final h = child
        .getMaxIntrinsicHeight(math.max(0.0, width - _padding.horizontal));
    return h <= 0.0 ? 0.0 : h + _padding.vertical;
  }

  @override
  Size computeDryLayout(BoxConstraints constraints) {
    final child = this.child;
    if (child == null) return constraints.smallest;
    final childSize = child.getDryLayout(constraints.deflate(_padding));
    if (childSize.height <= 0.0) {
      return constraints.constrain(Size(childSize.width, 0.0));
    }
    return constraints.constrain(Size(
      childSize.width + _padding.horizontal,
      childSize.height + _padding.vertical,
    ));
  }

  @override
  void performLayout() {
    final child = this.child;
    if (child == null) {
      size = constraints.smallest;
      return;
    }
    child.layout(constraints.deflate(_padding), parentUsesSize: true);
    final childParentData = child.parentData! as BoxParentData;
    if (child.size.height <= 0.0) {
      childParentData.offset = Offset.zero;
      size = constraints.constrain(Size(child.size.width, 0.0));
      return;
    }
    childParentData.offset = Offset(_padding.left, _padding.top);
    size = constraints.constrain(Size(
      child.size.width + _padding.horizontal,
      child.size.height + _padding.vertical,
    ));
  }
}
