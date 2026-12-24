import 'dart:async';
import 'dart:math' as math;
import 'package:flutter/foundation.dart' show ValueListenable;
import 'package:material_ui/material_ui.dart';
import '../core/moze_model_settings.dart';

/// Real startup phases reported by the host while the cover is still visible.
/// Only shown after waiting longer than [_MozeStartupState._slowAfter]; no
/// fake percentages or invented stages.
enum MozeStartupStage { preparing, connectingMac, loadingAssistants }

String mozeStartupStageLabel(MozeStartupStage stage, {required bool zh}) =>
    switch (stage) {
      MozeStartupStage.preparing => zh ? '正在准备界面' : 'Preparing the workspace',
      MozeStartupStage.connectingMac => zh ? '正在连接 Mac' : 'Connecting to Mac',
      MozeStartupStage.loadingAssistants =>
        zh ? '正在加载助手' : 'Loading assistants',
    };

/// Whether the active model catalog has a usable default or ready provider.
/// Returns null when the host could not be read; never calls a paid model test.
bool? mozeModelConfigured(Object? data) {
  if (data is! Map) return null;
  if (MozeModelRef.from(data, appDefault: true) != null) return true;
  if (data['enginesError'] != null) return null;
  final engines = data['engines'];
  if (engines is! List) return null;
  for (final engine in engines.whereType<Map>()) {
    if (engine['ready'] == true &&
        engine['authenticated'] != false &&
        engine['keyConfigured'] != false) {
      return true;
    }
  }
  return false;
}

/// What the Android host reported before Flutter mounts its first frame.
class MozeLaunchWindow {
  const MozeLaunchWindow({
    this.page,
    this.placeholderColor = const Color(0xfff4f4f6),
  });

  /// JSON route for a secondary page window; null for the launcher window.
  final String? page;
  final Color placeholderColor;
}

Future<T?> _bestEffortLaunchRead<T>(Future<T?> future, Duration timeout) async {
  try {
    return await future.timeout(timeout);
  } catch (_) {
    return null;
  }
}

/// Resolve the optional Android route and appearance without letting a slow or
/// missing appearance lookup erase a route that was already read. Both host
/// calls run concurrently, so the first frame waits at most [timeout].
Future<MozeLaunchWindow> resolveMozeLaunchWindow({
  required Future<String?> page,
  required Future<Map<String, Object?>?> appearance,
  required Brightness platformBrightness,
  Duration timeout = const Duration(seconds: 2),
}) async {
  final pageLookup = _bestEffortLaunchRead<String>(page, timeout);
  final appearanceLookup =
      _bestEffortLaunchRead<Map<String, Object?>>(appearance, timeout);
  final pageJson = await pageLookup;
  if (pageJson == null || pageJson.trim().isEmpty) {
    return const MozeLaunchWindow();
  }
  final data = await appearanceLookup;
  final mode = '${data?['mode'] ?? ''}';
  final dark = mode == 'dark' ||
      mode == 'amoled' ||
      (mode != 'light' && platformBrightness == Brightness.dark);
  return MozeLaunchWindow(
    page: pageJson,
    placeholderColor: dark ? const Color(0xff101012) : const Color(0xfff4f4f6),
  );
}

/// Mount a frame before the asset manifest and optional Android route arrive.
/// The app mounts as soon as it is ready. The outgoing mark cannot eat taps.
class MozeStartup extends StatefulWidget {
  const MozeStartup(
      {super.key,
      required this.load,
      this.homeReady,
      this.stage,
      this.showCover = true,
      this.placeholderColor = const Color(0xfff4f4f6)});

  /// Completed after the first accepted assistant list has been laid out.
  final Future<void>? homeReady;
  final Future<Widget> Function() load;

  /// Real phase reported by the host; shown only if startup is still waiting
  /// after 1.5 seconds.
  final ValueListenable<MozeStartupStage>? stage;

  /// Cold launcher windows show the startup mark; secondary route windows and
  /// internal route changes are already inside the running app and skip it.
  final bool showCover;
  final Color placeholderColor;

  @override
  State<MozeStartup> createState() => _MozeStartupState();
}

class _MozeStartupState extends State<MozeStartup> {
  static const _introDelay = Duration(milliseconds: 460);
  static const _slowAfter = Duration(milliseconds: 1500);
  static const _deadlineAfter = Duration(seconds: 12);

  late Future<Widget> _ready;
  int _generation = 0;
  bool _hidden = false;
  bool _homeReady = false;
  bool _introPlayed = false;
  bool _slow = false;
  Timer? _intro;
  Timer? _slowTimer;
  Timer? _deadline;

  @override
  void initState() {
    super.initState();
    _begin();
  }

  void _cancelTimers() {
    _intro?.cancel();
    _intro = null;
    _slowTimer?.cancel();
    _slowTimer = null;
    _deadline?.cancel();
    _deadline = null;
  }

  /// Start (or restart) one load attempt. Every callback is fenced by
  /// [_generation], so a previous attempt's timers or completion signals can
  /// never reveal or navigate the new attempt.
  void _begin() {
    _cancelTimers();
    final generation = ++_generation;
    _hidden = false;
    _homeReady = false;
    _introPlayed = false;
    _slow = false;
    _ready = widget.load();
    widget.homeReady?.then((_) {
      if (mounted && generation == _generation) _reveal();
    }).catchError((Object _) {});
    final needsTimers = widget.homeReady != null || widget.stage != null;
    if (needsTimers) {
      // The logo starts on the first painted frame, alongside service startup.
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (!mounted || generation != _generation) return;
        if (widget.showCover) {
          _intro = Timer(_introDelay, () {
            if (mounted && generation == _generation) {
              setState(() => _introPlayed = true);
            }
          });
        } else {
          _introPlayed = true;
        }
        _slowTimer = Timer(_slowAfter, () {
          if (mounted && generation == _generation && !_homeReady) {
            setState(() => _slow = true);
          }
        });
        if (widget.homeReady != null) {
          _deadline = Timer(_deadlineAfter, () {
            if (mounted && generation == _generation) _reveal();
          });
        }
      });
    }
  }

  void _reveal() {
    if (!mounted || _homeReady) return;
    _deadline?.cancel();
    _slowTimer?.cancel();
    setState(() {
      _homeReady = true;
      _slow = false;
    });
  }

  @override
  void dispose() {
    _generation++;
    _cancelTimers();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final still = MediaQuery.disableAnimationsOf(context);
    final zh = View.of(context).platformDispatcher.locale.languageCode == 'zh';
    return Directionality(
      textDirection: TextDirection.ltr,
      child: FutureBuilder<Widget>(
        future: _ready,
        builder: (context, snapshot) {
          if (snapshot.hasError &&
              snapshot.connectionState == ConnectionState.done) {
            return MaterialApp(
              debugShowCheckedModeBanner: false,
              home: Scaffold(
                  body: Center(
                      child: FilledButton(
                key: const ValueKey('moze-startup-retry'),
                onPressed: () => setState(_begin),
                child: Text(zh ? '启动未完成，点此重试' : 'Startup failed. Retry'),
              ))),
            );
          }
          final ready = snapshot.hasData &&
              (widget.homeReady == null ||
                  !widget.showCover ||
                  (_homeReady && (still || _introPlayed)));
          return Stack(fit: StackFit.expand, children: [
            if (!ready && !widget.showCover)
              ColoredBox(
                key: const ValueKey('moze-startup-placeholder'),
                color: widget.placeholderColor,
              )
            else
              ExcludeSemantics(
                excluding: !ready,
                child: IgnorePointer(
                  ignoring: !ready,
                  child: snapshot.data ?? const SizedBox.shrink(),
                ),
              ),
            if (widget.showCover && !_hidden && (!still || !ready))
              IgnorePointer(
                child: AnimatedOpacity(
                  duration:
                      still ? Duration.zero : const Duration(milliseconds: 180),
                  curve: Curves.easeOutCubic,
                  opacity: ready ? 0 : 1,
                  onEnd: () {
                    if (mounted && ready) setState(() => _hidden = true);
                  },
                  child: ColoredBox(
                    key: const ValueKey('moze-startup-cover'),
                    color: const Color(0xff141414),
                    child: Center(
                      child: Padding(
                        padding: const EdgeInsets.symmetric(
                            horizontal: 32, vertical: 24),
                        child: Column(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            const _Mark(size: 84, loop: true),
                            if (_slow && !ready && widget.stage != null)
                              Padding(
                                padding: const EdgeInsets.only(top: 18),
                                child: ValueListenableBuilder<MozeStartupStage>(
                                  valueListenable: widget.stage!,
                                  builder: (context, stage, _) => Semantics(
                                    liveRegion: true,
                                    child: Text(
                                      mozeStartupStageLabel(stage, zh: zh),
                                      key: const ValueKey('moze-startup-stage'),
                                      textAlign: TextAlign.center,
                                      style: const TextStyle(
                                        color: Color(0xffcbd3df),
                                        fontSize: 14,
                                        height: 1.4,
                                        fontWeight: FontWeight.w500,
                                        decoration: TextDecoration.none,
                                      ),
                                    ),
                                  ),
                                ),
                              ),
                          ],
                        ),
                      ),
                    ),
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
                  key: const ValueKey('welcome-skip'),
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
                key: const ValueKey('welcome-models'),
                onPressed: () => finish(WelcomeAction.models),
                child: Text(zh ? '设置模型' : 'Set up a model')),
            const SizedBox(height: 10),
            TextButton(
                key: const ValueKey('welcome-devices'),
                onPressed: () => finish(WelcomeAction.devices),
                child: Text(zh ? '已有另一台设备？去配对' : 'Pair another device')),
          ]),
        ),
      ),
    );
  }
}

enum WelcomeNextAction { models, createBot, startChat, close }

/// Follow-up shown after the model setup page returns (or when the guide is
/// reopened from Settings). It only reflects state read back from the host:
/// a configured default model with/without an assistant, a clear missing-model
/// explanation, or an honest "couldn't check" message. It never starts a paid
/// model test on its own.
class MozeWelcomeNextStep extends StatelessWidget {
  const MozeWelcomeNextStep(
      {super.key,
      this.modelConfigured,
      this.botId,
      this.botName});

  /// true: default/ready model found; false: nothing usable configured;
  /// null: the host could not be read.
  final bool? modelConfigured;
  final String? botId;
  final String? botName;

  @override
  Widget build(BuildContext context) {
    final zh = Localizations.localeOf(context).languageCode == 'zh';
    final theme = Theme.of(context);
    final hasBot = botId != null && botId!.isNotEmpty;
    final name = (botName ?? '').trim().isNotEmpty
        ? botName!.trim()
        : (zh ? '助手' : 'assistant');
    void finish(WelcomeNextAction action) => Navigator.of(context).pop(action);

    late final String title;
    late final String body;
    late final String primaryLabel;
    late final WelcomeNextAction primaryAction;
    late final String secondaryLabel;
    WelcomeNextAction secondaryAction = WelcomeNextAction.close;

    if (modelConfigured == true && hasBot) {
      title = zh ? '可以开始对话了' : 'Ready to chat';
      body = zh
          ? '模型已配置，已有助手「$name」。现在可以打开它开始对话。'
          : 'A model is configured and “$name” is ready. Open it to start chatting.';
      primaryLabel = zh ? '开始对话' : 'Start chat';
      primaryAction = WelcomeNextAction.startChat;
      secondaryLabel = zh ? '稍后' : 'Not now';
    } else if (modelConfigured == true && !hasBot) {
      title = zh ? '创建第一个助手' : 'Create your first assistant';
      body = zh
          ? '模型已配置。创建一个助手，就可以开始第一次对话。'
          : 'Your model is configured. Create an assistant to start your first chat.';
      primaryLabel = zh ? '创建助手' : 'Create assistant';
      primaryAction = WelcomeNextAction.createBot;
      secondaryLabel = zh ? '稍后' : 'Not now';
    } else if (modelConfigured == false && hasBot) {
      title = zh ? '还缺默认模型' : 'Still missing a model';
      body = zh
          ? '还没有可用的默认模型。请先在「模型与 AI」登录服务商、填入 API 密钥或启动本地模型，再打开「$name」对话。'
          : 'No usable default model yet. In Models and AI, sign in to a provider, add an API key or start a local model before opening “$name”.';
      primaryLabel = zh ? '配置模型' : 'Set up a model';
      primaryAction = WelcomeNextAction.models;
      secondaryLabel = zh ? '关闭' : 'Close';
    } else if (modelConfigured == false && !hasBot) {
      title = zh ? '还缺默认模型' : 'Still missing a model';
      body = zh
          ? '还没有可用的默认模型。请先在「模型与 AI」登录服务商、填入 API 密钥或启动本地模型。配置好后再创建助手。'
          : 'No usable default model yet. In Models and AI, sign in to a provider, add an API key or start a local model before creating an assistant.';
      primaryLabel = zh ? '配置模型' : 'Set up a model';
      primaryAction = WelcomeNextAction.models;
      secondaryLabel = zh ? '关闭' : 'Close';
    } else if (hasBot) {
      title = zh ? '打开已有助手' : 'Open your assistant';
      body = zh
          ? '暂时无法确认默认模型状态，但已有助手「$name」。可以先打开它，或到「模型与 AI」检查模型配置。'
          : 'The default model status could not be confirmed, but “$name” already exists. You can open it or check Models and AI.';
      primaryLabel = zh ? '开始对话' : 'Start chat';
      primaryAction = WelcomeNextAction.startChat;
      secondaryLabel = zh ? '配置模型' : 'Set up a model';
      secondaryAction = WelcomeNextAction.models;
    } else {
      title = zh ? '暂时无法确认模型配置' : 'Couldn’t confirm model setup';
      body = zh
          ? '没能读到当前模型状态。请打开「模型与 AI」检查是否已有可用的默认模型。'
          : 'The current model state could not be read. Open Models and AI to check for a usable default model.';
      primaryLabel = zh ? '打开模型与 AI' : 'Open Models and AI';
      primaryAction = WelcomeNextAction.models;
      secondaryLabel = zh ? '关闭' : 'Close';
    }

    return Dialog(
      key: const ValueKey('welcome-next-step'),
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
                  key: const ValueKey('welcome-next-close'),
                  onPressed: () => finish(WelcomeNextAction.close),
                  child: Text(zh ? '关闭' : 'Close')),
            ]),
            const SizedBox(height: 22),
            Text(title,
                style: theme.textTheme.headlineSmall
                    ?.copyWith(fontWeight: FontWeight.w700)),
            const SizedBox(height: 12),
            Text(body,
                style: theme.textTheme.bodyLarge?.copyWith(height: 1.55)),
            const SizedBox(height: 24),
            FilledButton(
                key: const ValueKey('welcome-next-primary'),
                onPressed: () => finish(primaryAction),
                child: Text(primaryLabel)),
            const SizedBox(height: 10),
            TextButton(
                key: const ValueKey('welcome-next-secondary'),
                onPressed: () => finish(secondaryAction),
                child: Text(secondaryLabel)),
          ]),
        ),
      ),
    );
  }
}

