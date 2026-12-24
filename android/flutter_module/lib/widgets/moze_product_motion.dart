import 'dart:math' as math;
import 'package:flutter/physics.dart';
import 'package:material_ui/material_ui.dart';
import '../predictive_back.dart';
import 'moze_appearance.dart';

const double kMozeMessageArrivalRise = 28.0;

/// M3 Expressive physics tokens (mass = 1): spatial springs may overshoot,
/// effects springs are critically damped (no overshoot).
class MozeSprings {
  const MozeSprings._(this.zeta, this.stiffness, this.settleMs);

  final double zeta;
  final double stiffness;
  final double settleMs;

  SpringDescription get description => SpringDescription(
        mass: 1,
        stiffness: stiffness,
        damping: 2 * zeta * math.sqrt(stiffness),
      );

  static const fastSpatial = MozeSprings._(0.6, 800, 420);
  static const sheetSpatial = MozeSprings._(0.7, 700, 320);
  static const defaultSpatial = MozeSprings._(0.8, 380, 475);
  static const slowSpatial = MozeSprings._(0.8, 200, 655);
  static const fastEffects = MozeSprings._(1.0, 3800, 149);
  static const defaultEffects = MozeSprings._(1.0, 1600, 230);
}

/// Exact damped-harmonic spring curve sampled once from a SpringSimulation.
class MozeSpringCurve extends Curve {
  const MozeSpringCurve._(this.samples, this.period);

  factory MozeSpringCurve.fromSpring(MozeSprings spec) {
    final spring = SpringDescription(
      mass: 1,
      stiffness: spec.stiffness,
      damping: 2 * spec.zeta * math.sqrt(spec.stiffness),
    );
    final sim = SpringSimulation(spring, 0, 1, 0);
    final seconds = spec.settleMs / 1000.0;
    const n = 128;
    final vals = List<double>.generate(n + 1, (i) {
      if (i == n) return 1.0;
      return sim.x(seconds * i / n);
    }, growable: false);
    return MozeSpringCurve._(vals, seconds);
  }

  final List<double> samples;
  final double period;

  @override
  double transformInternal(double t) {
    if (t <= 0) return samples.first;
    if (t >= 1) return samples.last;
    final pos = t * (samples.length - 1);
    final i = pos.floor();
    final frac = pos - i;
    return samples[i] + (samples[i + 1] - samples[i]) * frac;
  }
}

/// Small, platform-independent transitions. Keep native route gestures and
/// menu positioning: style their clocks, not their navigation behavior.
abstract final class MozeMotion {
  static const press = Duration(milliseconds: 80);
  static const release = Duration(milliseconds: 120);
  static const enter = Duration(milliseconds: 180);
  static const exit = Duration(milliseconds: 140);

  static final Curve spatialCurve =
      MozeSpringCurve.fromSpring(MozeSprings.defaultSpatial);
  static final Curve springySpatialCurve =
      MozeSpringCurve.fromSpring(MozeSprings.fastSpatial);
  static final Curve sheetSpringCurve =
      MozeSpringCurve.fromSpring(MozeSprings.sheetSpatial);
  static final Curve effectsCurve =
      MozeSpringCurve.fromSpring(MozeSprings.defaultEffects);
  static const Curve snapCurve = Cubic(0.16, 1.0, 0.3, 1.0);

  static AnimationStyle style(BuildContext context) =>
      MediaQuery.disableAnimationsOf(context)
          ? AnimationStyle.noAnimation
          : const AnimationStyle(
              duration: enter,
              reverseDuration: exit,
              curve: snapCurve,
              reverseCurve: Curves.easeOutCubic,
            );

  static AnimationStyle sheetStyle(BuildContext context) =>
      MediaQuery.disableAnimationsOf(context)
          ? AnimationStyle.noAnimation
          : AnimationStyle(
              duration: const Duration(milliseconds: 280),
              reverseDuration: const Duration(milliseconds: 180),
              curve: sheetSpringCurve,
              reverseCurve: Curves.easeInCubic,
            );
}

/// A plain dismissal can reverse mid-flight. An explicit command (move,
/// chat, etc.) reserves one result until the caller consumes it with reset().
class MozePanelMotion {
  MozePanelMotion({required TickerProvider vsync})
      : _clock = AnimationController(
          vsync: vsync,
          duration: MozeMotion.enter,
          reverseDuration: MozeMotion.exit,
        );

  final AnimationController _clock;
  int _generation = 0;
  bool _closing = false;
  bool _committing = false;
  bool _shown = false;

  bool get closing => _closing;
  bool get committing => _committing;
  double get value => Curves.easeOutCubic.transform(_clock.value);

  void open({required bool reduced}) {
    if (_committing || (_shown && !reduced)) return;
    _generation++;
    _shown = true;
    _closing = false;
    if (reduced) {
      _clock.value = 1;
    } else {
      // No "from": reversing a dismissal retraces the same curve.
      _clock.forward();
    }
  }

  Future<bool> close({required bool reduced, required bool commit}) async {
    if (!_shown) return false;
    final generation = ++_generation;
    _shown = false;
    _closing = true;
    _committing = commit;
    try {
      if (reduced) {
        _clock.value = 0;
        // Even an instant dismissal can be superseded in this event.
        await Future<void>.value();
      } else {
        await _clock.reverse().orCancel;
      }
    } on TickerCanceled {
      return false;
    }
    return generation == _generation;
  }

  void reset() {
    _generation++;
    _shown = _closing = _committing = false;
    _clock.reset();
  }

  void dispose() {
    _generation++;
    _clock.dispose();
  }
}

/// Keep the expensive detail subtree out of the frame builder. Absorb rather
/// than ignore: when resizing to one pane the list sits directly underneath.
class MozePanelTransition extends StatelessWidget {
  const MozePanelTransition(
      {super.key, required this.motion, required this.child});

  final MozePanelMotion motion;
  final Widget child;

  @override
  Widget build(BuildContext context) {
    final reduced = MediaQuery.disableAnimationsOf(context);
    final sign = Directionality.of(context) == TextDirection.rtl ? -1.0 : 1.0;
    return AnimatedBuilder(
      animation: motion._clock,
      child: child,
      builder: (_, child) {
        final p = reduced ? (motion._shown ? 1.0 : 0.0) : motion.value;
        final blocked = motion.closing || p == 0;
        return AbsorbPointer(
          absorbing: blocked,
          child: ExcludeFocus(
            excluding: blocked,
            child: ExcludeSemantics(
              excluding: blocked,
              child: Transform.translate(
                offset: Offset(sign * (1 - p) * 10, 0),
                child: Opacity(opacity: p, child: child),
              ),
            ),
          ),
        );
      },
    );
  }
}

typedef _Pose = ({double opacity, double dx});
const _rest = (opacity: 1.0, dx: 0.0);

/// Retain page state, including independent scroll positions. Use stable
/// [ids] for a configurable tab order, or positions for a fixed dock.
class MozeTabStack extends StatefulWidget {
  const MozeTabStack({
    super.key,
    required this.index,
    required this.pages,
    this.ids,
    this.onBackToFirst,
    this.backIdentity,
  })  : assert(index >= 0 && index < pages.length),
        assert(ids == null || ids.length == pages.length);

  final int index;
  final List<Widget> pages;
  final List<String>? ids;

  /// Optional mobile tab history. A preview reveals the original tab with
  /// its actual scroll state; it never instantiates a second home page.
  final VoidCallback? onBackToFirst;
  final Object? backIdentity;

  @override
  State<MozeTabStack> createState() => _MozeTabStackState();
}

class _MozeTabStackState extends State<MozeTabStack>
    with SingleTickerProviderStateMixin {
  late final _clock = AnimationController(
    vsync: this,
    duration: MozeMotion.enter,
    value: 1,
  );
  Object _id(int index) => widget.ids?[index] ?? index;
  late Object _target = _id(widget.index);
  bool _backCommitted = false;

  // Paint order matters. Reversing B over A must not put opaque A in
  // front immediately. A→B→C freezes the A+B composite until C covers it.
  Map<Object, _Pose> _from = {};
  Map<Object, _Pose> _to = {};

  _Pose _pose(Object id, double p) {
    if (p == 1) return id == _target ? _rest : (opacity: 0.0, dx: 0.0);
    final a = _from[id]!;
    final b = _to[id]!;
    return (
      opacity: a.opacity + (b.opacity - a.opacity) * p,
      dx: a.dx + (b.dx - a.dx) * p
    );
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (MediaQuery.disableAnimationsOf(context) && _clock.isAnimating) {
      _clock.value = 1;
    }
  }

  @override
  void didUpdateWidget(MozeTabStack oldWidget) {
    super.didUpdateWidget(oldWidget);
    final next = _id(widget.index);
    final ids = {for (var i = 0; i < widget.pages.length; i++) _id(i)};
    assert(ids.length == widget.pages.length);
    final finishedPreview = _backCommitted && widget.index == 0;
    _backCommitted = false;
    if (finishedPreview ||
        MediaQuery.disableAnimationsOf(context) ||
        !ids.contains(_target) ||
        !ids.containsAll(_from.keys)) {
      _target = next;
      _from = _to = {};
      if (!_clock.isCompleted) _clock.value = 1;
      return;
    }
    if (next == _target) return;
    final direction = !MozeAppearanceScope.of(context).slide
        ? 0.0
        : widget.index < oldWidget.index
            ? -1.0
            : 1.0;
    final p = Curves.easeOutCubic.transform(_clock.value);
    final poses = <Object, _Pose>{};
    if (p == 1) {
      poses[_target] = _rest;
    } else {
      for (final id in _from.keys) {
        final pose = _pose(id, p);
        if (pose.opacity > 0) poses[id] = pose;
      }
    }
    poses.putIfAbsent(next, () => (opacity: 0.0, dx: direction * 12));
    _from = poses;
    _to = {};
    var above = false;
    for (final id in poses.keys) {
      if (id == next) {
        _to[id] = _rest;
        above = true;
      } else {
        _to[id] = above ? (opacity: 0.0, dx: -direction * 12) : poses[id]!;
      }
    }
    _target = next;
    // This restarts time only. Every layer begins at its last painted pose.
    _clock.forward(from: 0);
  }

  @override
  void dispose() {
    _clock.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final sign = Directionality.of(context) == TextDirection.rtl ? -1.0 : 1.0;
    // Reuse inert shells for this transition only. Reordering, changing
    // workspace or replacing a page builds a fresh set with the same IDs.
    final inactive = <Object, Widget>{};
    final pages = <Object, Widget>{
      for (var i = 0; i < widget.pages.length; i++)
        _id(i): TickerMode(
          enabled: i == widget.index,
          child: Material(
            color: Theme.of(context).scaffoldBackgroundColor,
            child: PrimaryScrollController.none(child: widget.pages[i]),
          ),
        ),
    };
    final home = _id(0);
    final reduced = MediaQuery.disableAnimationsOf(context);
    final width = MediaQuery.sizeOf(context).width;

    Widget render(BuildContext context, double progress) {
      final owner = widget.onBackToFirst == null
          ? null
          : context.findAncestorStateOfType<PredictiveBackStepState>();
      final drag = reduced ? 0.0 : progress;
      final gestureTracking = owner?.isTrackingGesture ?? false;
      final direction = owner?.edgeSign ?? 1;
      final exit = owner?.departure ?? 0.0;
      final stack = AnimatedBuilder(
        animation: _clock,
        builder: (context, child) {
          final p = Curves.easeOutCubic.transform(_clock.value);
          final visible = p == 1 ? [_target] : _from.keys.toList();
          final poses = {for (final id in visible) id: _pose(id, p)};
          if (drag > 0 && _target != home) {
            // The origin stays mounted, inert and painted underneath. Only
            // departing layers move, including a partly-completed dock switch.
            visible.remove(home);
            visible.insert(0, home);
            poses[home] = _rest;
          }
          // A translucent B behind fading C is less visible than B's own
          // opacity suggests. Gate only the content, never the dock.
          var share = poses[_target]!.opacity;
          for (final id in visible.reversed) {
            if (id == _target) break;
            share *= 1 - poses[id]!.opacity;
          }
          final interactive = share >= .5;
          final children = <Widget>[];
          for (final id in [
            ...pages.keys.where((id) => !poses.containsKey(id)),
            ...visible
          ]) {
            final shown = poses.containsKey(id);
            final cached = inactive[id];
            if (!shown && cached != null) {
              children.add(cached);
              continue;
            }
            final pose = poses[id] ?? _rest;
            final blocked = id != _target || !interactive;
            final d = id == home ? 0.0 : drag;
            final travel = d > 0 ? width * direction * (.04 * d + exit) : 0.0;
            children.add(Offstage(
              key: ValueKey(id),
              offstage: !shown,
              child: IgnorePointer(
                ignoring: blocked,
                child: ExcludeFocus(
                  excluding: blocked,
                  child: ExcludeSemantics(
                    excluding: blocked,
                    child: Transform.translate(
                      offset: Offset(sign * pose.dx + travel, 0),
                      child: Transform.scale(
                        scale: 1 - .095 * d,
                        child: ClipRSuperellipse(
                          clipBehavior: d > 0 ? Clip.antiAlias : Clip.none,
                          borderRadius: BorderRadius.circular(
                              32 * Curves.easeOutCubic.transform(d)),
                          child:
                              Opacity(opacity: pose.opacity, child: pages[id]),
                        ),
                      ),
                    ),
                  ),
                ),
              ),
            ));
            if (!shown) inactive[id] = children.last;
          }
          return AbsorbPointer(
            absorbing: !interactive || gestureTracking,
            child: Stack(fit: StackFit.expand, children: children),
          );
        },
      );
      if (owner == null) return stack;
      return PopScope(
        canPop: widget.index == 0,
        onPopInvokedWithResult: (didPop, _) {
          if (!didPop &&
              owner.canHandle &&
              PredictiveBackStepRegistry.topmost(ModalRoute.of(context)) ==
                  owner) {
            widget.onBackToFirst?.call();
          }
        },
        child: stack,
      );
    }

    if (widget.onBackToFirst == null) return render(context, 0);
    return PredictiveBackStep(
      enabled: widget.index != 0,
      identity: (_target, home, widget.backIdentity),
      onBack: () {
        _backCommitted = true;
        widget.onBackToFirst?.call();
      },
      builder: render,
    );
  }
}

/// Body for an expandable summary (tools, public reasoning summaries, etc.).
/// Reversing while partially open retraces the same curve. Hidden controls leave
/// focus and semantics on the first closing frame, before layout reaches zero.
class MozeDisclosure extends StatefulWidget {
  const MozeDisclosure({
    super.key,
    required this.expanded,
    required this.child,
    this.maintainState = false,
    this.headerBuilder,
  });

  final bool expanded;
  final Widget child;
  final bool maintainState;

  /// Optional, always mounted. Drive only a glyph from this phase instead
  /// of introducing a second clock that drifts on partial reversals.
  final Widget Function(BuildContext, Animation<double>)? headerBuilder;

  @override
  State<MozeDisclosure> createState() => _MozeDisclosureState();
}

class _MozeDisclosureState extends State<MozeDisclosure>
    with SingleTickerProviderStateMixin {
  late final _clock = AnimationController(
    vsync: this,
    duration: MozeMotion.enter,
    reverseDuration: MozeMotion.exit,
    value: widget.expanded ? 1 : 0,
  )..addStatusListener(_status);
  late final _height = _clock.drive(CurveTween(curve: Curves.easeOutCubic));
  bool _reduced = false;

  void _status(AnimationStatus status) {
    if (status == AnimationStatus.dismissed &&
        !widget.maintainState &&
        mounted) {
      setState(() {});
    }
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _reduced = MediaQuery.disableAnimationsOf(context);
    if (_reduced) _clock.value = widget.expanded ? 1 : 0;
  }

  @override
  void didUpdateWidget(MozeDisclosure oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.expanded == oldWidget.expanded) return;
    if (_reduced) {
      _clock.value = widget.expanded ? 1 : 0;
    } else if (widget.expanded) {
      _clock.forward();
    } else {
      _clock.reverse();
    }
  }

  @override
  void dispose() {
    _clock.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final header = widget.headerBuilder;
    if (header == null) return _body();
    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [header(context, _height), _body()],
    );
  }

  Widget _body() {
    if (!widget.maintainState && !widget.expanded && _clock.isDismissed) {
      return const SizedBox.shrink();
    }
    return SizeTransition(
      sizeFactor: _height,
      alignment: Alignment.topCenter,
      child: IgnorePointer(
        ignoring: !widget.expanded,
        child: ExcludeFocus(
          excluding: !widget.expanded,
          child: ExcludeSemantics(
            excluding: !widget.expanded,
            child: TickerMode(enabled: widget.expanded, child: widget.child),
          ),
        ),
      ),
    );
  }
}

/// Only a newly delivered message can move; historic cells use no ticker.
/// Latch eligibility on mount so streaming rebuilds never replay the entrance.
class MozeMessageArrival extends StatefulWidget {
  const MozeMessageArrival({
    super.key,
    required this.animate,
    required this.child,
  });

  final bool animate;
  final Widget child;

  @override
  State<MozeMessageArrival> createState() => _MozeMessageArrivalState();
}

class _MozeMessageArrivalState extends State<MozeMessageArrival>
    with SingleTickerProviderStateMixin {
  AnimationController? _clock;
  bool _initialized = false;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final reduced = MediaQuery.disableAnimationsOf(context);
    if (!_initialized && widget.animate && !reduced) {
      _clock = AnimationController(
          vsync: this, duration: const Duration(milliseconds: 360))
        ..forward();
    } else if (reduced && _clock != null && !_clock!.isCompleted) {
      _clock!.value = 1;
    }
    _initialized = true;
  }

  @override
  void dispose() {
    _clock?.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final animation = _clock;
    if (animation == null) return widget.child;
    const fadeCurve = Interval(0, 0.42, curve: Curves.easeOut);
    return AnimatedBuilder(
      animation: animation,
      child: widget.child,
      builder: (_, child) {
        final p = MozeMotion.springySpatialCurve.transform(animation.value);
        return Opacity(
          opacity: fadeCurve.transform(animation.value).clamp(0.0, 1.0),
          child: Transform.translate(
            offset: Offset(0, kMozeMessageArrivalRise * (1 - p)),
            child: child,
          ),
        );
      },
    );
  }
}
