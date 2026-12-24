import 'package:fl_clash/ui/motion.dart' show SpringCurve;
import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';
import 'widgets/moze_remote_visual_scope.dart';

/// Android predictive back for every surface that is not the activity itself.
///
/// Android hands the gesture to Flutter whenever the current navigator can pop,
/// so the framework has to draw the preview. Two things need to follow the
/// finger:
///
///  * **Popup routes** (modal bottom sheets, dialogs, menus) build their own
///    transitions and have no back-gesture detector of their own; without help
///    the sheet or dialog only disappears when the gesture is released and the
///    screen underneath never shows through.
///  * **Page routes** normally animate through
///    [PredictiveBackPageTransitionsBuilder], but its progress comes straight
///    from `BackEvent.progress`.
///
/// Some ColorOS/OPPO builds (including the phone this app targets) report every
/// [PredictiveBackEvent] with `progress == 0` while still moving `touchOffset`.
/// The app's native sheets handle that the same way (see `BackPreviewProgress`
/// in the Android code): derive the progress from the horizontal drag. The
/// sole router drives both page and popup animation through that fallback,
/// so one sweep can never be claimed by a page and a step at the same time.
///
/// Activity-level backs are untouched: when the navigator cannot pop, Flutter
/// leaves the gesture to the platform and Android animates the window itself.

/// Converts platform back events into 0..1 progress.
///
/// Uses the platform's normalized progress when it reports one and falls back to
/// the horizontal touch displacement from the gesture's start edge otherwise.
class BackGestureProgress {
  Offset? _startTouch;
  double _last = 0;
  bool _freezeReversal = false;
  bool _normalized = false;

  void start(PredictiveBackEvent event) {
    _startTouch = event.touchOffset;
    _normalized = false;
    _last = 0;
    _freezeReversal = MozeRemoteVisualActivity.isMounted;
  }

  double read(PredictiveBackEvent event) {
    final reported = event.progress;
    if (reported.isFinite && reported > 0) _normalized = true;
    // The last event of a real reversal can be zero before the platform
    // updates touchOffset. Never mistake that for an OPPO fallback.
    final derived = _normalized ? reported : _derived(event);
    if (_freezeReversal) {
      // Remote shell, keyboard and connection overlays keep 406 visuals.
      final progress = derived ?? 0.0;
      if (progress > _last) _last = progress;
    } else if (derived != null &&
        derived.isFinite &&
        reported.isFinite &&
        reported >= 0) {
      // Position follows the same finger in both directions. Commit/cancel
      // ownership is still decided solely by the existing Android router.
      _last = derived.clamp(0.0, 1.0);
    }
    return _last.clamp(0.0, 1.0);
  }

  void reset() {
    _startTouch = null;
    _last = 0;
    _freezeReversal = false;
  }

  double? _derived(PredictiveBackEvent event) {
    final start = _startTouch;
    final current = event.touchOffset;
    if (start == null || current == null) return null;
    final view = WidgetsBinding.instance.platformDispatcher.views.firstOrNull;
    if (view == null) return null;
    // Flutter Android's BackGestureChannel forwards raw BackEvent.getTouchX
    // pixels. Dividing the width by DPR saturates after a short drag.
    final width = _freezeReversal
        ? view.physicalSize.width / view.devicePixelRatio
        : view.physicalSize.width;
    if (!width.isFinite || width <= 0) return null;
    final direction = event.swipeEdge == SwipeEdge.left ? 1.0 : -1.0;
    final distance = direction * (current.dx - start.dx);
    if (!distance.isFinite) return null;
    return (distance / (width * 0.5)).clamp(0.0, 1.0);
  }
}

/// Android sends a sweep to *all* accepting WidgetsBindingObservers. A
/// single owner per Navigator is essential: an inner step must not also pop
/// its host, and a modal must never dispatch into the page below it.
class PredictiveBackRouter extends NavigatorObserver
    with WidgetsBindingObserver {
  static const _edge = 1e-6;
  final _progress = BackGestureProgress();
  final _covered = Expando<bool>();
  Route<dynamic>? _top;
  ModalRoute<dynamic>? _route;
  PredictiveBackStepState? _step;
  AnimationController? _return;
  bool _dragging = false;
  bool _sentStart = false;
  double _grab = 0;
  int _epoch = 0;

  void _attach(TickerProvider vsync) {
    _return = AnimationController(vsync: vsync)..addListener(_tick);
    WidgetsBinding.instance.addObserver(this);
  }

  void _detach() {
    WidgetsBinding.instance.removeObserver(this);
    _interrupt();
    _return?.dispose();
    _return = null;
    _top = null;
  }

  @override
  void didChangeTop(Route<dynamic> topRoute, Route<dynamic>? previousTopRoute) {
    _top = topRoute;
    if ((_route != null && _route != topRoute) ||
        (_step != null && _step?._route != topRoute)) {
      _interrupt();
    }
    if (topRoute is ModalRoute && _covered[topRoute] == true) {
      // A sheet arrived during a drag. TransitionRoute does not seek a route
      // while it is covered: restore as soon as it becomes current again.
      _covered[topRoute] = null;
      if (topRoute.isCurrent) {
        topRoute.handleUpdateBackGestureProgress(progress: 1);
      }
    }
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state != AppLifecycleState.resumed) _interrupt();
  }

  void _interrupt() {
    final step = _step;
    _step = null;
    if (step != null && step.mounted) step._invalidatePreview();
    final route = _route;
    if (route == null) return;
    if (route.isActive && !route.isCurrent) _covered[route] = true;
    _finish(route, restore: true);
  }

  void _finish(ModalRoute<dynamic> route, {required bool restore}) {
    if (_route != route) return;
    _route = null;
    _epoch++;
    _dragging = false;
    _return?.stop();
    _grab = 0;
    _progress.reset();
    final nav = route.navigator;
    _previews[route]?.tracking = false;
    if (restore) {
      _previews[route]?.reset();
      if (route.isCurrent) {
        route.handleUpdateBackGestureProgress(progress: 1);
      }
    }
    if (_sentStart && nav != null && nav.mounted && nav.userGestureInProgress) {
      nav.didStopUserGesture();
    }
    _sentStart = false;
  }

  // The animation's exact end points mark a route as dismissed or opaque.
  // As in FlClash ui/drag_back.dart, reserve both for the final release.
  double _position(PredictiveBackEvent event) {
    final progress = _progress.read(event);
    return ((1 - _grab) * (1 - progress)).clamp(_edge, 1 - _edge);
  }

  bool _canFinish(ModalRoute<dynamic> route) =>
      route.isCurrent &&
      route == _top &&
      !route.willHandlePopInternally &&
      route.popDisposition == RoutePopDisposition.pop;

  @override
  bool handleStartBackGesture(PredictiveBackEvent backEvent) {
    final top = _top;
    if (backEvent.isButtonEvent || top is! ModalRoute || !top.isCurrent) {
      _interrupt();
      return false;
    }
    final step = PredictiveBackStepRegistry.topmost(top);
    if (step != null) {
      if (_route != null) _interrupt();
      _step = step;
      _progress.start(backEvent);
      step.startGesture(backEvent.swipeEdge);
      step.updateGesture(_progress.read(backEvent));
      return true;
    }
    if (top is! PopupRoute && _previews[top] == null) return false;
    if (!_canFinish(top)) {
      _interrupt();
      return false;
    }
    // A second grab while the first swipe springs back takes the current
    // pose, rather than resetting to full screen or incrementing gesture depth.
    final regrab = _route == top;
    if (!regrab && (!top.popGestureEnabled || top.popGestureInProgress)) {
      return false;
    }
    _return?.stop();
    _epoch++;
    _step = null;
    _route = top;
    _grab = regrab ? 1 - (top.animation?.value ?? 1) : 0;
    _dragging = true;
    _progress.start(backEvent);
    final preview = _previews[top];
    if (preview != null) {
      if (!regrab) preview.edge = backEvent.swipeEdge;
      preview.dragging = true;
      preview.tracking = true;
      preview.release = null;
    }
    final position = _position(backEvent);
    // Flutter's _ModalScope marks its entire FocusScope as unable to
    // request focus during didStartUserGesture. Doing this to a live IME
    // disconnects its input client and irreversibly drops composing text,
    // even on cancel. Android normally consumes the first IME back itself;
    // if a sweep does reach the app, scrub the same transition controller
    // without toggling that focus gate. The page still ignores pointer input.
    final editor = FocusManager.instance.primaryFocus?.context
        ?.findAncestorStateOfType<EditableTextState>();
    if (regrab ||
        (editor != null &&
            editor.mounted &&
            ModalRoute.of(editor.context) == top)) {
      top.handleUpdateBackGestureProgress(progress: position);
    } else {
      _sentStart = true;
      top.handleStartBackGesture(progress: position);
    }
    return true;
  }

  @override
  void handleUpdateBackGestureProgress(PredictiveBackEvent backEvent) {
    final step = _step;
    if (step != null) {
      step.updateGesture(_progress.read(backEvent));
      return;
    }
    final route = _route;
    if (!_dragging || route == null) return;
    if (!_canFinish(route)) {
      handleCancelBackGesture();
      return;
    }
    route.handleUpdateBackGestureProgress(progress: _position(backEvent));
  }

  void _tick() {
    final route = _route;
    if (route == null || _dragging || !route.isCurrent) return;
    route.handleUpdateBackGestureProgress(progress: _return!.value);
  }

  @override
  void handleCancelBackGesture() {
    final previewRoute = _route ?? _top;
    if (previewRoute != null) _previews[previewRoute]?.tracking = false;
    final step = _step;
    _step = null;
    step?.cancelGesture();
    final route = _route;
    if (!_dragging || route == null) return;
    _dragging = false;
    final start = route.animation?.value ?? 1;
    final clock = _return;
    final epoch = ++_epoch;
    final reduced = route.subtreeContext != null &&
        MediaQuery.disableAnimationsOf(route.subtreeContext!);
    if (route.isCurrent && !reduced && clock != null && start < .999) {
      clock.value = start;
      clock
          .animateTo(
        1,
        curve: _settleBack,
        duration: Duration(milliseconds: (110 + (1 - start) * 140).round()),
      )
          .whenComplete(() {
        if (_epoch == epoch) _finish(route, restore: true);
      });
    } else {
      _finish(route, restore: true);
    }
  }

  @override
  void handleCommitBackGesture() {
    final step = _step;
    if (step != null) {
      _step = null;
      if (step == PredictiveBackStepRegistry.topmost(_top)) {
        step.commitGesture();
      } else if (step.mounted) {
        step._invalidatePreview();
      }
      return;
    }
    final route = _route;
    if (route == null || !_dragging) return;
    if (!_canFinish(route)) {
      handleCancelBackGesture();
      return;
    }
    // Flutter TransitionRoute.handleCommitBackGesture() calls reverse(from:
    // upperBound) *after* pop. That reopens a half-dismissed sheet for a frame.
    // Navigator.pop already reverses the live controller from its exact value.
    final nav = route.navigator!;
    _previews[route]?.release = route.animation!.value;
    _finish(route, restore: false);
    nav.pop();
    if (route.isCurrent) {
      // LocalHistoryEntry or a custom route consumed the pop synchronously.
      _previews[route]?.reset();
      route.handleUpdateBackGestureProgress(progress: 1);
    }
  }
}

/// Mounts [router] for as long as the app is running.
///
/// Register the same instance in `MaterialApp.navigatorObservers` and wrap the
/// navigator with this widget through `MaterialApp.builder`, so one router sees
/// both the route stack and the platform's back gestures.
class PredictiveBackPopups extends StatefulWidget {
  const PredictiveBackPopups(
      {required this.router, required this.child, super.key});

  final PredictiveBackRouter router;
  final Widget child;

  @override
  State<PredictiveBackPopups> createState() => _PredictiveBackPopupsState();
}

class _PredictiveBackPopupsState extends State<PredictiveBackPopups>
    with TickerProviderStateMixin {
  @override
  void initState() {
    super.initState();
    widget.router._attach(this);
  }

  @override
  void didUpdateWidget(covariant PredictiveBackPopups oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.router != oldWidget.router) {
      oldWidget.router._detach();
      widget.router._attach(this);
    }
  }

  @override
  void dispose() {
    widget.router._detach();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => widget.child;
}

// Same residual-corrected SpringCurve as FlClash's ui/motion.dart. The
// end point is exact so an interrupted return never leaves a subpixel seam.
final _settleBack = SpringCurve(
  const SpringDescription(mass: 1, stiffness: 420, damping: 40),
  seconds: .28,
);

/// A route-local back step (directory, board, or home tab). Keep its PopScope
/// for keys/IME; only the system back *gesture* is taken over here. No raw
/// horizontal recognizer competes with terminal selection or page swipes.
class MozePredictiveBackLevel extends StatelessWidget {
  const MozePredictiveBackLevel({
    required this.enabled,
    required this.onBack,
    required this.child,
    this.identity,
    super.key,
  });

  final bool enabled;
  final VoidCallback onBack;
  final Widget child;
  final Object? identity;

  @override
  Widget build(BuildContext context) {
    final reduced = MediaQuery.disableAnimationsOf(context);
    return PredictiveBackStep(
      enabled: enabled,
      identity: identity,
      onBack: onBack,
      builder: (context, drag) {
        final fraction = reduced ? 0.0 : drag;
        final step = context.findAncestorStateOfType<PredictiveBackStepState>();
        final sign = step?._edge == SwipeEdge.right ? -1.0 : 1.0;
        return Transform.translate(
          offset: Offset(sign * 12 * fraction, 0),
          child: Transform.scale(
            scale: 1 - .075 * fraction,
            child: ClipRSuperellipse(
              clipBehavior: fraction > 0 ? Clip.antiAlias : Clip.none,
              borderRadius: BorderRadius.circular(24 * fraction),
              child: child,
            ),
          ),
        );
      },
    );
  }
}

/// A back level *inside* one route: a panel, overlay or split view that back
/// should leave before the route itself is popped.
///
/// [PopScope] can only veto a pop when the gesture is over, so levels built with
/// it cannot follow the finger. This widget registers the level with the
/// gesture router instead: [builder] gets the drag amount (0 = the level is
/// fully shown, 1 = the view underneath is fully revealed) and the owner draws
/// its own transition from it. Releasing past the edge calls [onBack]; a
/// cancelled gesture springs back to 0.
class PredictiveBackStep extends StatefulWidget {
  const PredictiveBackStep({
    required this.enabled,
    required this.onBack,
    required this.builder,
    this.identity,
    super.key,
  });

  /// Whether there is an inner level to leave right now.
  final bool enabled;

  /// Optional logical target protects against a late commit after a tab,
  /// directory, or selection changed in the same still-mounted widget.
  final Object? identity;

  /// Called when the user commits the gesture: leave the inner level.
  final VoidCallback onBack;

  final Widget Function(BuildContext context, double drag) builder;

  @override
  State<PredictiveBackStep> createState() => PredictiveBackStepState();
}

class PredictiveBackStepState extends State<PredictiveBackStep>
    with SingleTickerProviderStateMixin {
  late final AnimationController _drag = AnimationController(
    vsync: this,
    duration: const Duration(milliseconds: 160),
  );
  ModalRoute<dynamic>? _route;
  bool _visible = true;
  SwipeEdge _edge = SwipeEdge.left;
  bool _tracking = false;
  int _epoch = 0;
  double _grab = 0;
  double? _release;

  /// Projection for layers that can render their actual predecessor.
  double get edgeSign => _edge == SwipeEdge.right ? -1 : 1;
  double get departure {
    final release = _release;
    if (release == null || release >= 1) return 0;
    return ((_drag.value - release) / (1 - release)).clamp(0.0, 1.0);
  }

  bool get isTrackingGesture => _tracking;

  // The system can keep delivering the original gesture after an attachment
  // sheet goes away or a split closes/reopens. Invalidate that preview only;
  // a stale completion must never dismiss the next panel.
  void _invalidatePreview() {
    _tracking = false;
    _release = null;
    _grab = 0;
    _epoch++;
    if (_drag.isAnimating || _drag.value != 0) _drag.value = 0;
  }

  /// Whether this level should take the next back gesture.
  bool get canHandle {
    if (!mounted || !_visible || !widget.enabled) return false;
    return _route?.isCurrent ?? false;
  }

  @override
  void initState() {
    super.initState();
    PredictiveBackStepRegistry.register(this);
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _route = ModalRoute.of(context);
  }

  @override
  void didUpdateWidget(covariant PredictiveBackStep oldWidget) {
    super.didUpdateWidget(oldWidget);
    if ((oldWidget.enabled && !widget.enabled) ||
        oldWidget.identity != widget.identity) {
      _invalidatePreview();
    }
    PredictiveBackStepRegistry.register(this);
  }

  @override
  void dispose() {
    PredictiveBackStepRegistry.unregister(this);
    _drag.dispose();
    super.dispose();
  }

  void startGesture([SwipeEdge edge = SwipeEdge.left]) {
    if (!canHandle) return;
    _grab = _drag.value;
    if (_grab == 0) _edge = edge;
    _release = null;
    _tracking = true;
    _epoch++;
    _drag.stop();
  }

  void updateGesture(double progress) {
    if (!_tracking || !canHandle) return;
    _drag.value = _grab + (1 - _grab) * progress.clamp(0.0, 1.0);
  }
  void commitGesture(){
    if(!_tracking || !canHandle)return;
    _tracking = false;
    final epoch = _epoch;
    final onBack = widget.onBack;
    if (MediaQuery.disableAnimationsOf(context)) {
      onBack();
      return;
    }
    _release = _drag.value;
    _drag.animateTo(1, curve: Curves.easeOutCubic).whenComplete(() {
      if (epoch == _epoch && canHandle) {
        onBack();
        // Directory changes may resolve asynchronously, or fail. Never
        // leave the current view stranded in its shrunken preview pose.
        if (mounted && epoch == _epoch) _invalidatePreview();
      }
    });
  }

  void cancelGesture() {
    if (!_tracking || !canHandle) return;
    _tracking = false;
    if (MediaQuery.disableAnimationsOf(context)) {
      _drag.value = 0;
      return;
    }
    _drag.animateTo(0, curve: _settleBack);
  }

  @override
  Widget build(BuildContext context) {
    return AnimatedBuilder(
      animation: _drag,
      builder: (context, _) => widget.builder(context, _drag.value),
    );
  }
}

/// The mounted [PredictiveBackStep]s, top-most last.
abstract final class PredictiveBackStepRegistry {
  static final List<PredictiveBackStepState> _steps =
      <PredictiveBackStepState>[];

  static void register(PredictiveBackStepState step) {
    _steps.remove(step);
    _steps.add(step);
  }

  static void unregister(PredictiveBackStepState step) {
    _steps.remove(step);
  }

  /// The level the gesture should act on, if any.
  static PredictiveBackStepState? topmost([Route<dynamic>? route]) {
    PredictiveBackStepState? winner;
    var depth = -1;
    for (final step in _steps) {
      if (!step.canHandle || (route != null && step._route != route)) continue;
      // A parent rebuild must not give it priority over a nested board.
      final candidate = (step.context as Element).depth;
      if (candidate >= depth) {
        depth = candidate;
        winner = step;
      }
    }
    return winner;
  }
}

// Weak route keys: no widget, PageState, or Navigator is kept alive here.
// The router owns the gesture; this builder only paints its existing page.
final _previews = Expando<_Preview>();

class _Preview {
  SwipeEdge edge = SwipeEdge.left;
  bool dragging = false;
  bool tracking = false;
  double? release;

  void reset() {
    dragging = false;
    tracking = false;
    release = null;
  }
}

/// One stable hierarchy for push, swipe, reversal, commit and cancellation.
/// Do not swap transition builders around an active TextField, platform view,
/// or PTY. The subtree is passed through AnimatedBuilder.child on every tick.
class MozePredictiveBackPageTransitionsBuilder extends PageTransitionsBuilder {
  const MozePredictiveBackPageTransitionsBuilder();

  @override
  Duration get transitionDuration => const Duration(milliseconds: 260);

  @override
  Duration get reverseTransitionDuration => const Duration(milliseconds: 220);

  @override
  Widget buildTransitions<T>(
    PageRoute<T> route,
    BuildContext context,
    Animation<double> animation,
    Animation<double> secondaryAnimation,
    Widget child,
  ) {
    final preview = _previews[route] ??= _Preview();
    final reduced = MediaQuery.disableAnimationsOf(context);
    final width = MediaQuery.sizeOf(context).width;
    final surface = Theme.of(context).scaffoldBackgroundColor;
    final fromStart = Directionality.of(context) == TextDirection.rtl ? -1 : 1;
    return AnimatedBuilder(
      animation: Listenable.merge([animation, secondaryAnimation]),
      child: child,
      builder: (context, child) {
        final value = animation.value.clamp(0.0, 1.0);
        final cover = reduced ? 0.0 : secondaryAnimation.value;
        final release = preview.release;
        double shift = 0, radius = 0, veil = 0, scale = 1;
        if (!reduced && preview.dragging) {
          final progress = (1 - (release ?? value)).clamp(0.0, 1.0);
          final exit = release == null || release <= 0
              ? 0.0
              : Curves.easeOutCubic
                  .transform((1 - value / release).clamp(0.0, 1.0));
          final sign = preview.edge == SwipeEdge.left ? 1 : -1;
          shift = sign * (progress * width * .041 + exit * width);
          scale = 1 - progress * .095 - exit * .016;
          radius = 32 * Curves.easeOutCubic.transform(progress);
        } else if (!reduced &&
            value < 1 &&
            route.isActive &&
            !route.isCurrent) {
          // Pushing a new surface mid-sweep must not leave a partly-open
          // page behind the popup while its animation is being restored.
          shift = 0;
        } else if (!reduced && value < 1) {
          final reveal = Curves.easeOutCubic.transform(value);
          shift = fromStart * width * .14 * (1 - reveal);
          veil = (1 - reveal).clamp(0.0, 1.0);
        }
        // Never fade the page away at an arbitrary finger position. A gentle
        // stationary scrim reveals the actual route below; a surface veil
        // replaces a page-sized opacity/saveLayer for ordinary transitions.
        return Transform.translate(
          offset: Offset(shift, 0),
          child: Transform.scale(
            scale: scale,
            child: ClipRSuperellipse(
              borderRadius: BorderRadius.circular(radius),
              clipBehavior: radius > 0 ? Clip.antiAlias : Clip.none,
              child: CustomPaint(
                foregroundPainter: veil > 0 || cover > 0
                    ? _BackVeil(surface, veil, cover)
                    : null,
                child: IgnorePointer(
                    ignoring: preview.tracking && value < 1, child: child),
              ),
            ),
          ),
        );
      },
    );
  }
}

class _BackVeil extends CustomPainter {
  const _BackVeil(this.surface, this.veil, this.cover);
  final Color surface;
  final double veil;
  final double cover;

  @override
  void paint(Canvas canvas, Size size) {
    if (veil > 0) {
      canvas.drawRect(
          Offset.zero & size, Paint()..color = surface.withValues(alpha: veil));
    }
    if (cover > 0) {
      canvas.drawRect(Offset.zero & size,
          Paint()..color = Colors.black.withValues(alpha: .09 * cover));
    }
  }

  @override
  bool shouldRepaint(_BackVeil oldDelegate) =>
      oldDelegate.surface != surface ||
      oldDelegate.veil != veil ||
      oldDelegate.cover != cover;
}
