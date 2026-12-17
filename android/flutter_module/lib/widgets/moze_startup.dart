import 'dart:async';
import 'dart:math' as math;
import 'package:material_ui/material_ui.dart';

/// Mount a frame before the asset manifest and optional Android route arrive.
/// The app mounts as soon as it is ready. The outgoing mark cannot eat taps.
class MozeStartup extends StatefulWidget {
  const MozeStartup({super.key, required this.load, this.homeReady});

  /// Completed after the first accepted assistant list has been laid out.
  final Future<void>? homeReady;
  final Future<Widget> Function() load;

  @override
  State<MozeStartup> createState() => _MozeStartupState();
}

class _MozeStartupState extends State<MozeStartup> {
  late Future<Widget> _ready;
  bool _hidden = false;
  bool _homeReady = false;
  bool _introPlayed = false;
  Timer? _intro;
  Timer? _deadline;

  @override
  void initState() {
    super.initState();
    _ready = widget.load();
    if (widget.homeReady != null) {
      widget.homeReady!.then((_) => _reveal());
      // The logo starts on the first painted frame, alongside service startup.
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (!mounted) return;
        _intro = Timer(const Duration(milliseconds: 460), () {
          if (mounted) setState(() => _introPlayed = true);
        });
        _deadline = Timer(const Duration(seconds: 12), _reveal);
      });
    }
  }

  void _reveal() {
    if (!mounted || _homeReady) return;
    _deadline?.cancel();
    setState(() => _homeReady = true);
  }

  @override
  void dispose() {
    _intro?.cancel();
    _deadline?.cancel();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final still = MediaQuery.disableAnimationsOf(context);
    return Directionality(
      textDirection: TextDirection.ltr,
      child: FutureBuilder<Widget>(
        future: _ready,
        builder: (context, snapshot) {
          if (snapshot.hasError &&
              snapshot.connectionState == ConnectionState.done) {
            final zh =
                View.of(context).platformDispatcher.locale.languageCode == 'zh';
            return MaterialApp(
              debugShowCheckedModeBanner: false,
              home: Scaffold(
                  body: Center(
                      child: FilledButton(
                onPressed: () {
                  final retry = widget.load();
                  setState(() {
                    _ready = retry;
                  });
                },
                child: Text(zh ? '启动未完成，点此重试' : 'Startup failed. Retry'),
              ))),
            );
          }
          final ready = snapshot.hasData &&
              (widget.homeReady == null ||
                  (_homeReady && (still || _introPlayed)));
          return Stack(fit: StackFit.expand, children: [
            ExcludeSemantics(
              excluding: !ready,
              child: IgnorePointer(
                ignoring: !ready,
                child: snapshot.data ?? const SizedBox.shrink(),
              ),
            ),
            if (!_hidden && (!still || !ready))
              IgnorePointer(
                child: AnimatedOpacity(
                  duration: const Duration(milliseconds: 180),
                  curve: Curves.easeOutCubic,
                  opacity: ready ? 0 : 1,
                  onEnd: () {
                    if (mounted && ready) setState(() => _hidden = true);
                  },
                  child: const ColoredBox(
                    key: ValueKey('moze-startup-cover'),
                    color: Color(0xff141414),
                    child: Center(child: _Mark(size: 84, loop: true)),
                  ),
                ),
              ),
          ]);
        },
      ),
    );
  }
}

/// Draw the bundled Moze mark directly, without waiting for SVG decoding.
class _Mark extends StatefulWidget {
  const _Mark({required this.size, this.loop = false});
  final bool loop;
  final double size;
  @override
  State<_Mark> createState() => _MarkState();
}

class _MarkState extends State<_Mark> with SingleTickerProviderStateMixin {
  late final _clock = AnimationController(
    vsync: this,
    duration: const Duration(milliseconds: 1800),
  );

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (MediaQuery.disableAnimationsOf(context)) {
      _clock.stop();
      _clock.value = 0;
    } else if (!_clock.isAnimating) {
      if (widget.loop) {
        _clock.repeat();
      } else {
        _clock.forward();
      }
    }
  }

  @override
  void dispose() {
    _clock.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => Semantics(
        label: 'Moze',
        image: true,
        child: RepaintBoundary(
            child: CustomPaint(
          size: Size.square(widget.size),
          painter: _Logo(_clock),
        )),
      );
}

class _Logo extends CustomPainter {
  _Logo(this.clock) : super(repaint: clock);
  final Animation<double> clock;

  static final _shell = Path()
    ..moveTo(25, 54.5)
    ..cubicTo(25, 44.3, 30.7, 36.8, 39.5, 34.1)
    ..lineTo(53.3, 29.9)
    ..cubicTo(59.8, 27.9, 66.7, 29.9, 71, 35.1)
    ..lineTo(77.7, 43.2)
    ..cubicTo(81.2, 47.4, 82.7, 51.9, 82.7, 57.7)
    ..lineTo(82.7, 60.8)
    ..cubicTo(82.7, 71, 75.7, 77.8, 65.5, 77.8)
    ..lineTo(42.5, 77.8)
    ..cubicTo(31.9, 77.8, 25, 71, 25, 60.8)
    ..close();

  @override
  void paint(Canvas canvas, Size size) {
    final phase = clock.value;
    final lift = 1.5 * (1 - math.cos(phase * 2 * math.pi));
    final blink = (1 - (phase - .16).abs() * 18).clamp(0.0, 1.0);
    final paint = Paint()..color = const Color(0xff142131);
    canvas.save();
    canvas.scale(size.width / 68);
    canvas.translate(-20, -20);
    canvas.drawRRect(
        RRect.fromRectAndRadius(
            const Rect.fromLTWH(20, 20, 68, 68), const Radius.circular(16)),
        paint);
    canvas.translate(0, -lift);
    canvas.drawPath(_shell, paint..color = const Color(0xfff3f7ff));
    canvas.drawRRect(
        RRect.fromLTRBAndCorners(72.6, 44.4, 85.8, 68.7,
            topLeft: Radius.circular(4),
            bottomLeft: Radius.circular(4),
            topRight: Radius.circular(8),
            bottomRight: Radius.circular(8)),
        paint..color = const Color(0xff42a5ff));
    paint
      ..color = const Color(0xff142131)
      ..strokeCap = StrokeCap.round
      ..strokeWidth = 6.2 - 2.8 * blink;
    final d = Offset(.6 + 2.2 * blink, 4.25 * (1 - blink));
    for (final eye in const [Offset(42.4, 56.45), Offset(58.3, 54.65)]) {
      canvas.drawLine(eye - d, eye + d, paint);
    }
    canvas.restore();
  }

  @override
  bool shouldRepaint(_Logo oldDelegate) => oldDelegate.clock != clock;
}

enum WelcomeAction { models, devices, skip }

class MozeWelcome extends StatelessWidget {
  const MozeWelcome({super.key});

  @override
  Widget build(BuildContext context) {
    final zh = Localizations.localeOf(context).languageCode == 'zh';
    final theme = Theme.of(context);
    void finish(WelcomeAction action) => Navigator.of(context).pop(action);
    return Dialog(
      insetPadding: const EdgeInsets.symmetric(horizontal: 16, vertical: 24),
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 410),
        child: SingleChildScrollView(
          padding: const EdgeInsets.all(24),
          child:
              Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
            Row(children: [
              const _Mark(size: 48),
              const Spacer(),
              TextButton(
                  onPressed: () => finish(WelcomeAction.skip),
                  child: Text(zh ? '跳过' : 'Skip')),
            ]),
            const SizedBox(height: 22),
            Text(zh ? '欢迎使用 Moze' : 'Welcome to Moze',
                style: theme.textTheme.headlineSmall
                    ?.copyWith(fontWeight: FontWeight.w700)),
            const SizedBox(height: 12),
            Text(
                zh
                    ? '先在「模型与 AI」登录服务商或填入 API 密钥，选好默认模型。回到首页，打开或新建一个助手，就能开始对话。'
                    : 'In Models and AI, sign in to a provider or add an API key. Choose a default model, then open or create an assistant on Home to start a chat.',
                style: theme.textTheme.bodyLarge?.copyWith(height: 1.55)),
            const SizedBox(height: 24),
            FilledButton(
                onPressed: () => finish(WelcomeAction.models),
                child: Text(zh ? '设置模型' : 'Set up a model')),
            const SizedBox(height: 10),
            TextButton(
                onPressed: () => finish(WelcomeAction.devices),
                child: Text(zh ? '已有另一台设备？去配对' : 'Pair another device')),
          ]),
        ),
      ),
    );
  }
}
