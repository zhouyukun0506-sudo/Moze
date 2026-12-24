import 'dart:math' as math;
import 'dart:ui' show SemanticsRole;

import 'package:fl_clash/ui/surface.dart';
import 'package:fl_clash/ui/shape.dart';
import 'package:flutter/physics.dart'
    show Simulation, SpringSimulation, Tolerance;
import 'package:flutter/rendering.dart' show RenderTransform;
import 'package:flutter/scheduler.dart' show SchedulerPhase, timeDilation;
import 'package:material_ui/material_ui.dart';

import 'moze_liquid_surface.dart';

final _menus = Expando<_MozeMenuRoute<dynamic>>('Moze menu per navigator');

/// A short command menu; use a full route for long selectors. Pass the actual
/// button's context, or a secondary-click position in global coordinates.
/// The caller still owns checking its thread identity before acting on a result.
Future<T?> showMozeAnchoredMenu<T>({
  required BuildContext context,
  required List<PopupMenuEntry<T>> items,
  Offset? globalPosition,
  bool? requestFocus,
  String? semanticLabel,
}) async {
  if (!context.mounted || items.isEmpty) return null;
  final navigator = Navigator.of(context);
  final anchor = context.findRenderObject();
  final overlay = navigator.overlay?.context.findRenderObject();
  if (anchor is! RenderBox ||
      overlay is! RenderBox ||
      !anchor.attached ||
      !anchor.hasSize ||
      !overlay.attached ||
      !overlay.hasSize ||
      globalPosition?.isFinite == false) {
    return null;
  }
  final old = _menus[navigator];
  if (old != null && old.isActive) return null;
  final resume = old != null &&
      identical(old.anchor, anchor) &&
      old.pointer == globalPosition;
  final route = _MozeMenuRoute<T>(
    anchor: anchor,
    overlay: overlay,
    pointer: globalPosition,
    items: List.unmodifiable(items),
    themes: InheritedTheme.capture(from: context, to: navigator.context),
    barrierLabel: MaterialLocalizations.of(context).modalBarrierDismissLabel,
    label: semanticLabel ?? MaterialLocalizations.of(context).popupMenuLabel,
    reduced: MediaQuery.disableAnimationsOf(context),
    requestFocus: requestFocus,
    initial: resume ? old.extent : 0,
    initialVelocity: resume ? old.velocity : 0,
  );
  _menus[navigator] = route;
  // Keep the old pose available until the closing frame is actually gone.
  // A dismissed command may synchronously push its next sheet.
  final result = navigator.push<T>(route);
  route.completed.whenComplete(() {
    if (identical(_menus[navigator], route)) _menus[navigator] = null;
  });
  return result;
}

// FlClash lib/ui/popup.dart: unfold/fold spring pair. Drive the route itself
// so Android predictive back scrubs the same 0…1 geometry linearly.
const _openTime = Duration(milliseconds: 420);
const _closeTime = Duration(milliseconds: 340);
final _unfold =
    SpringDescription.withDurationAndBounce(duration: _openTime, bounce: .15);
final _fold = SpringDescription.withDurationAndBounce(duration: _closeTime);

/// A Ticker started by a pointer event normally considers its *first* vsync
/// time zero. Account for time already spent waiting for that frame, e.g. a
/// busy raster thread: commands should be ready, not hidden at zero size.
class _MenuSpring extends Simulation {
  _MenuSpring(this.spring) {
    final binding = WidgetsBinding.instance;
    if (binding.schedulerPhase == SchedulerPhase.idle ||
        binding.schedulerPhase == SchedulerPhase.postFrameCallbacks) {
      final clock = binding.samplingClock.stopwatch()..start();
      binding.scheduleFrameCallback((_) {
        clock.stop();
        _delay = clock.elapsedMicroseconds /
            Duration.microsecondsPerSecond /
            timeDilation;
      });
    }
  }

  final SpringSimulation spring;
  double _delay = 0;

  @override
  double x(double time) => spring.x(time + _delay);
  @override
  double dx(double time) => spring.dx(time + _delay);
  @override
  bool isDone(double time) => spring.isDone(time + _delay);
}

class _MozeMenuRoute<T> extends PopupRoute<T> {
  _MozeMenuRoute({
    required this.anchor,
    required this.overlay,
    required this.pointer,
    required this.items,
    required this.themes,
    required this.reduced,
    required this.initial,
    required this.initialVelocity,
    required this.label,
    required this.barrierLabel,
    required super.requestFocus,
  }) : super(traversalEdgeBehavior: TraversalEdgeBehavior.closedLoop);

  final RenderBox anchor;
  final RenderBox overlay;
  final Offset? pointer;
  final List<PopupMenuEntry<T>> items;
  final CapturedThemes themes;
  final bool reduced;
  final double initial;
  final double initialVelocity;
  double _commitScale = 1;
  double get extent => (animation?.value ?? 0) * _commitScale;
  double get velocity => (controller?.velocity ?? 0) * _commitScale;

  @override
  bool didPop(T? result) {
    // TransitionRoute restarts its reverse clock at 1 on predictive commit.
    // Only traverse the remaining portion, not the whole platter again.
    if (popGestureInProgress) _commitScale = animation!.value;
    return super.didPop(result);
  }

  final String label;

  @override
  final String barrierLabel;
  @override
  bool get barrierDismissible => true;
  @override
  Color? get barrierColor => null;
  @override
  Duration get transitionDuration => reduced ? Duration.zero : _openTime;
  @override
  Duration get reverseTransitionDuration =>
      reduced ? Duration.zero : _closeTime;

  @override
  AnimationController createAnimationController() {
    final clock = super.createAnimationController();
    if (!reduced && initial > 0) clock.value = initial;
    return clock;
  }

  @override
  Simulation? createSimulation({required bool forward}) {
    if (reduced) return null;
    // Do not replay the complete opening curve backwards: a tap on the
    // barrier mid-flight inherits both the painted extent and its velocity.
    return _MenuSpring(SpringSimulation(
      forward ? _unfold : _fold,
      controller!.value,
      forward ? 1 : 0,
      forward ? initialVelocity : velocity,
      snapToEnd: true,
      tolerance: const Tolerance(distance: .001, velocity: .06),
    ));
  }

  Rect? readAnchor() {
    if (!anchor.attached ||
        !overlay.attached ||
        !anchor.hasSize ||
        !overlay.hasSize) {
      return null;
    }
    final point = pointer;
    if (point != null) {
      final p = overlay.globalToLocal(point);
      return p.isFinite ? p & Size.zero : null;
    }
    final start = anchor.localToGlobal(Offset.zero);
    final end = anchor.localToGlobal(anchor.size.bottomRight(Offset.zero));
    final r = Rect.fromPoints(
        overlay.globalToLocal(start), overlay.globalToLocal(end));
    return r.isFinite ? r : null;
  }

  @override
  Widget buildPage(BuildContext context, Animation<double> animation,
      Animation<double> secondaryAnimation) {
    return themes.wrap(
      _AnchoredSurface(
        readAnchor: readAnchor,
        progress: animation,
        extent: () => extent,
        isVisible: () =>
            navigator != null && identical(_menus[navigator!], this),
        label: label,
        items: items,
      ),
    );
  }
}

class _AnchoredSurface extends StatefulWidget {
  const _AnchoredSurface({
    required this.readAnchor,
    required this.progress,
    required this.extent,
    required this.isVisible,
    required this.label,
    required this.items,
  });

  final Rect? Function() readAnchor;
  final Animation<double> progress;
  final double Function() extent;
  final bool Function() isVisible;
  final String label;
  final List<Widget> items;

  @override
  State<_AnchoredSurface> createState() => _AnchoredSurfaceState();
}

class _AnchoredSurfaceState extends State<_AnchoredSurface> {
  Rect? _rect;
  bool _scheduled = false;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _rect ??= widget.readAnchor();
    if (_scheduled) return;
    _scheduled = true;
    // On rotation/keyboard/layout updates the trigger has not laid out yet.
    WidgetsBinding.instance.addPostFrameCallback((_) {
      _scheduled = false;
      if (!mounted) return;
      final next = widget.readAnchor();
      if (next == null) {
        if (ModalRoute.of(context)?.isCurrent == true) {
          Navigator.of(context).pop();
        }
      } else if (next != _rect) {
        setState(() => _rect = next);
      }
    });
  }

  @override
  Widget build(BuildContext context) {
    final media = MediaQuery.of(context);
    // Match the reference popup on desktop; small screens retain an
    // 8-point escape rail for the keyboard and system gesture edge.
    final gap = media.size.width >= 600 ? 16.0 : 8.0;
    final insets = media.padding + media.viewInsets + EdgeInsets.all(gap);
    final rtl = Directionality.of(context) == TextDirection.rtl;
    final anchor = _rect;
    if (anchor == null) return const SizedBox.shrink();
    final scheme = Theme.of(context).colorScheme;
    // A separate shadow layer keeps the superellipse antialiasing out
    // of the unfolding transform. Avoid Material's dark elevation tint.
    final density = scheme.brightness == Brightness.dark ? 3.0 : 1.0;
    final body = RepaintBoundary(
      child: MozeLiquidSurface(
        shape: AppShape.xl,
        color: SurfaceLevel.floatingOf(scheme).colorOf(scheme),
        style: mozeGlassStyle(scheme, menu: true),
        shadows: [
          BoxShadow(
              color: scheme.shadow.withValues(alpha: .05 * density),
              blurRadius: 10,
              offset: const Offset(0, 2)),
          BoxShadow(
              color: scheme.shadow.withValues(alpha: .04 * density),
              blurRadius: 30,
              offset: const Offset(0, 4)),
        ],
        child: Semantics(
          role: SemanticsRole.menu,
          scopesRoute: true,
          namesRoute: true,
          explicitChildNodes: true,
          label: widget.label,
          child: SingleChildScrollView(
            primary: false,
            padding: const EdgeInsets.symmetric(vertical: 6),
            child: ListBody(children: widget.items),
          ),
        ),
      ),
    );
    return LayoutBuilder(builder: (context, constraints) {
      final width = constraints.maxWidth;
      final height = constraints.maxHeight;
      final usableWidth = math.max(0.0, width - insets.horizontal);
      final usableHeight = math.max(0.0, height - insets.vertical);
      if (usableWidth == 0 || usableHeight == 0) return const SizedBox.shrink();
      final menuWidth = math.min(
          usableWidth,
          (244 + (media.textScaler.scale(14) - 14) * 6)
              .clamp(216, 336)
              .toDouble());
      final right = width - insets.right;
      final bottom = height - insets.bottom;
      final above = anchor.top - insets.top - 6;
      final below = bottom - anchor.bottom - 6;
      final up = above >= below;
      final space = up ? above : below;
      // Only allow overlap when a giant trigger covers the viewport or there
      // is literally not enough room on either side for even one menu item.
      final compactTrigger = anchor.height <= 64;
      final overlap = compactTrigger
          ? space < math.min(56.0, usableHeight)
          : space < math.min(112, usableHeight);
      final maxHeight =
          overlap ? usableHeight : math.max(56.0, math.min(space, usableHeight));
      final roomRight = right - anchor.left;
      final roomLeft = anchor.right - insets.left;
      final alignRight = roomRight < menuWidth && roomLeft >= menuWidth
          ? true
          : roomLeft < menuWidth && roomRight >= menuWidth
              ? false
              : roomLeft > roomRight || (roomLeft == roomRight && rtl);
      final left = (alignRight ? anchor.right - menuWidth : anchor.left)
          .clamp(insets.left, math.max(insets.left, right - menuWidth))
          .toDouble();
      final edge = overlap
          ? (up ? bottom : insets.top)
          : (up ? anchor.top - 6 : anchor.bottom + 6)
              .clamp(insets.top, bottom)
              .toDouble();
      // Convert the trigger into the menu's edge-relative space. The actual
      // laid-out height, not a guessed number of rows, resolves its top.
      final localAnchor = anchor.shift(Offset(-left, -edge));
      return Stack(children: [
        Positioned(
          left: left,
          top: up ? null : edge,
          bottom: up ? height - edge : null,
          width: menuWidth,
          child: ConstrainedBox(
            constraints: BoxConstraints(maxHeight: maxHeight),
            child: AnimatedBuilder(
              animation: widget.progress,
              child: body,
              builder: (_, child) {
                if (!widget.isVisible()) return const SizedBox.shrink();
                final closing =
                    widget.progress.status == AnimationStatus.reverse ||
                        widget.progress.status == AnimationStatus.dismissed;
                final p = media.disableAnimations ? 1.0 : widget.extent();
                return AbsorbPointer(
                  absorbing: closing || p == 0,
                  child: ExcludeFocus(
                    excluding: closing,
                    child: ExcludeSemantics(
                      excluding: closing,
                      child: _AnchorMorph(
                        anchor: localAnchor,
                        above: up,
                        progress: p,
                        child: Opacity(
                            opacity:
                                const Interval(.1, .76, curve: Curves.easeOut)
                                    .transform(p),
                            child: child),
                      ),
                    ),
                  ),
                );
              },
            ),
          ),
        ),
      ]);
    });
  }
}

/// Paint-only geometry keeps the scroll view and all focus nodes laid out once.
/// RenderTransform also applies the matrix to hits and accessibility bounds.
class _AnchorMorph extends SingleChildRenderObjectWidget {
  const _AnchorMorph(
      {required this.anchor,
      required this.above,
      required this.progress,
      required super.child});
  final Rect anchor;
  final bool above;
  final double progress;

  @override
  _RenderAnchorMorph createRenderObject(BuildContext context) =>
      _RenderAnchorMorph()..update(anchor, above, progress);

  @override
  void updateRenderObject(
          BuildContext context, _RenderAnchorMorph renderObject) =>
      renderObject.update(anchor, above, progress);
}

class _RenderAnchorMorph extends RenderTransform {
  _RenderAnchorMorph() : super(transform: Matrix4.identity());
  late Rect _anchor;
  late bool _above;
  late double _progress;

  void update(Rect anchor, bool above, double progress) {
    _anchor = anchor;
    _above = above;
    _progress = progress;
    if (hasSize) _transformForSize();
  }

  @override
  void performLayout() {
    super.performLayout();
    _transformForSize();
  }

  void _transformForSize() {
    if (_progress == 1 || size.isEmpty) {
      transform = Matrix4.identity();
      return;
    }
    final source = _above ? _anchor.shift(Offset(0, size.height)) : _anchor;
    final frame = Rect.lerp(source, Offset.zero & size, _progress)!;
    // A right click has no area. Keep its inverse hit transform finite.
    transform = Matrix4.diagonal3Values(
      math.max(.001, frame.width / size.width),
      math.max(.001, frame.height / size.height),
      1,
    )..setTranslationRaw(frame.left, frame.top, 0);
  }
}
