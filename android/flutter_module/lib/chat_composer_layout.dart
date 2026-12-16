import 'package:fl_clash/ui/shape.dart';
import 'package:fl_clash/ui/surface.dart';
import 'package:fl_clash/ui/typography.dart';
import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

import 'app_icon.dart';
import 'widgets/moze_product_motion.dart';

/// A nonempty *valid* IME range belongs to the input method until it commits.
bool mozeIsComposing(TextEditingValue value) =>
    value.isComposingRangeValid && !value.composing.isCollapsed;

/// A soft compact breakpoint follows the viewport the Scaffold already
/// resized. A second timed IME animation here would lag a reversing gesture.
double mozeComposerRoom(double availableHeight) =>
    ((availableHeight - 244) / 112).clamp(0.0, 1.0);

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
    final fieldInset = 5 + 7 * room;
    final topGap = 2 + 4 * room;
    final bottomGap = 2 + 8 * room;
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
    final extraHeight = (height -
            MediaQuery.paddingOf(context).bottom -
            mozeComposerFieldLimit(context, height) -
            (topGap + bottomGap + 2))
        .clamp(0.0, 264.0);
    final radius = BorderRadius.lerp(AppRadius.lg, AppRadius.xxl, room)!;
    final extras = contextRows.isEmpty && attachmentStrip == null
        ? const SizedBox.shrink()
        : SingleChildScrollView(
            primary: false,
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                for (final row in contextRows)
                  Padding(
                      padding: const EdgeInsets.fromLTRB(10, 6, 8, 0),
                      child: row),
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
      return AnimatedContainer(
        duration: duration,
        curve: Curves.easeOutCubic,
        decoration: ShapeDecoration(
          color: SurfaceLevel.card.colorOf(scheme),
          shape: RoundedSuperellipseBorder(
            borderRadius: radius,
            // A transparent idle edge keeps caret and action geometry stable.
            side: BorderSide(
              color: focused
                  ? scheme.primary.withValues(alpha: .7)
                  : Colors.transparent,
            ),
          ),
        ),
        child: child,
      );
    }

    final activeEditor = focusNode != null
        ? ListenableBuilder(
            listenable: focusNode!, builder: surround, child: editor)
        : surround(context, editor);
    return TextFieldTapRegion(
      child: Material(
        color: SurfaceLevel.page.colorOf(scheme),
        child: SafeArea(
          top: false,
          child: Align(
            heightFactor: 1,
            alignment: Alignment.bottomCenter,
            child: ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 784),
              child: Padding(
                padding: EdgeInsets.fromLTRB(12, topGap, 12, bottomGap),
                child: SurfaceScope(
                  level: SurfaceLevel.card,
                  child: wrapEditor?.call(activeEditor) ?? activeEditor,
                ),
              ),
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
    super.key,
  });

  final IconData icon;
  final String label;
  final VoidCallback? onPressed;
  final Color background;
  final Color foreground;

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
                    size: glyph == Icons.mic_none ? 22 : 20,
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
            tooltip: label,
            onPressed: onPressed,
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
