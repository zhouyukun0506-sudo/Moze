import 'dart:async';

import 'package:fl_clash/ui/shape.dart';
import 'package:fl_clash/ui/surface.dart';
import 'package:material_ui/material_ui.dart';

import '../design_system/moze_style.dart';
import 'moze_product_motion.dart';

/// Short, passive feedback only. Undo/retry and other interactive messages
/// stay in the ScaffoldMessenger so they remain keyboard accessible.
void showMozeNotice(BuildContext context, String message) {
  if (!context.mounted || message.trim().isEmpty) return;
  final overlay = Overlay.maybeOf(context);
  if (overlay == null) {
    ScaffoldMessenger.maybeOf(context)?.showSnackBar(
      SnackBar(content: Text(message)),
    );
    return;
  }
  final route = ModalRoute.of(context);
  // Never announce a previous workspace's late response over a new route.
  if (route != null && !route.isCurrent) return;
  // Store geometry rather than an owner context. A queued notice must
  // never retain a defunct chat or workspace.
  final toolbar = Scaffold.maybeOf(context)?.widget.appBar?.preferredSize.height
      ?? (Theme.of(context).platform == TargetPlatform.macOS ? kToolbarHeight : 0.0);
  final previous = _visible[overlay];
  final quiet = MediaQuery.disableAnimationsOf(context);
  final accessible = MediaQuery.accessibleNavigationOf(context);
  final duration = Duration(
    milliseconds:
        accessible ? 7500 : (1900 + message.length * 55).clamp(2400, 6500),
  );
  if (previous != null && identical(previous.route, route)) {
    previous.update(message, quiet, duration, toolbar);
    return;
  }
  previous?.remove();
  final notice = _Notice(overlay, route, message, quiet, duration, toolbar);
  _visible[overlay] = notice;
  overlay.insert(notice.entry);
}

// Separate overlays for separate windows and nested navigators. Repeated
// notices update the same surface instead of stacking or queuing stale text.
final _visible = Expando<_Notice>();

class _Notice {
  _Notice(this.overlay, this.route, this.text, this.quiet, this.duration, this.toolbar);
  double toolbar;

  final OverlayState overlay;
  final ModalRoute<dynamic>? route;
  String text;
  bool quiet;
  Duration duration;
  int serial = 0;
  late final entry = OverlayEntry(
    // Keep the expiry timer alive even if a zero-duration route covers us.
    maintainState: true,
    builder: (_) => _NoticeView(notice: this, revision: serial),
  );

  void update(String message, bool reduced, Duration timeout, double height) {
    toolbar = height;
    text = message;
    quiet = reduced;
    duration = timeout;
    serial++;
    entry.markNeedsBuild();
  }

  void remove() {
    if (!identical(_visible[overlay], this)) return;
    _visible[overlay] = null;
    entry.remove();
    entry.dispose();
  }
}

class _NoticeView extends StatefulWidget {
  const _NoticeView({required this.notice, required this.revision});
  final _Notice notice;
  final int revision;

  @override
  State<_NoticeView> createState() => _NoticeViewState();
}

class _NoticeViewState extends State<_NoticeView>
    with SingleTickerProviderStateMixin {
  late final _phase = AnimationController(
    vsync: this,
    duration: MozeMotion.enter,
    reverseDuration: MozeMotion.exit,
  );
  late final _opacity = _phase.drive(CurveTween(curve: Curves.easeOutCubic));
  Timer? _timeout;
  late final _routeAnimation = widget.notice.route?.animation;
  late final _coverAnimation = widget.notice.route?.secondaryAnimation;

  @override
  void initState() {
    super.initState();
    _routeAnimation?.addStatusListener(_routeChanged);
    _coverAnimation?.addStatusListener(_routeChanged);
    if (widget.notice.route?.isCurrent == false) {
      _routeChanged(AnimationStatus.dismissed);
    } else {
      _start();
    }
  }

  @override
  void didUpdateWidget(_NoticeView oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.revision != widget.revision) _start();
  }

  void _routeChanged(AnimationStatus _) {
    if (widget.notice.route?.isCurrent == false) {
      // Route animations can start while an Overlay is being built.
      final notice = widget.notice;
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted && notice.route?.isCurrent == false) notice.remove();
      });
    }
  }

  void _start() {
    _timeout?.cancel();
    if (widget.notice.quiet) {
      _phase.value = 1;
    } else {
      _phase.forward();
    }
    _timeout = Timer(widget.notice.duration, _finish);
  }

  Future<void> _finish() async {
    final revision = widget.revision;
    if (!widget.notice.quiet) {
      try {
        await _phase.reverse().orCancel;
      } on TickerCanceled {
        return;
      }
    }
    if (mounted && revision == widget.notice.serial) widget.notice.remove();
  }

  @override
  void dispose() {
    _timeout?.cancel();
    _routeAnimation?.removeStatusListener(_routeChanged);
    _coverAnimation?.removeStatusListener(_routeChanged);
    _phase.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final bar = theme.snackBarTheme;
    final style = bar.contentTextStyle ?? theme.textTheme.bodyMedium!;
    final line = MediaQuery.textScalerOf(context).scale(style.fontSize!) *
        (style.height ?? 1.35);
    final size = MediaQuery.sizeOf(context);
    final room = size.height -
        MediaQuery.viewPaddingOf(context).vertical -
        MediaQuery.viewInsetsOf(context).bottom;
    final lines = ((room * .5 - 24) / line).floor().clamp(1, 8);
    // Avoid the title and connection actions, but never push feedback into
    // the IME in short windows. SafeArea already accounts for the status bar.
    final toolbar = widget.notice.toolbar;
    final inset = toolbar > 0 && room - toolbar >= lines * line + 72
        ? toolbar + MozeStyle.gap
        : MozeStyle.gap;
    final level = SurfaceLevel.floatingOf(theme.colorScheme);
    // IgnorePointer covers the transparent margin as well as the pill. No
    // overlay FocusScope, keyboard dismissal, stolen tap or layout shift.
    return Positioned.fill(
      child: IgnorePointer(
        child: SafeArea(
          bottom: false,
          minimum: const EdgeInsets.symmetric(horizontal: MozeStyle.inset),
          child: Align(
            alignment: Alignment.topCenter,
            child: Padding(
              padding: EdgeInsets.only(top: inset),
              child: FadeTransition(
                opacity: _opacity,
                child: Semantics(
                  liveRegion: true,
                  label: widget.notice.text,
                  excludeSemantics: true,
                  child: ConstrainedBox(
                    constraints: const BoxConstraints(maxWidth: 480),
                    child: Material(
                      key: const ValueKey('moze-passive-notice'),
                      color: bar.backgroundColor ?? level.colorOf(theme.colorScheme),
                      shape: bar.shape ?? AppShape.xl,
                      // Use a soft tonal edge instead of a black halo on light surfaces.
                      shadowColor: theme.colorScheme.shadow.withValues(alpha: .24),
                      elevation: bar.elevation ?? 3,
                      surfaceTintColor: Colors.transparent,
                      child: Padding(
                        padding: const EdgeInsets.symmetric(
                            horizontal: MozeStyle.gutter, vertical: 10),
                        child: Text(widget.notice.text,
                            textAlign: TextAlign.center,
                            maxLines: lines,
                            overflow: TextOverflow.ellipsis,
                            style: style),
                      ),
                    ),
                  ),
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}
