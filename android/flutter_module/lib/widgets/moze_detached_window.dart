part of 'moze_desktop_tools.dart';

/// No HomeShell, startup scripts, foreground services or workspace selection
/// in a secondary isolate. The native host supplies a single in-memory route.
Future<void> runMozeDetachedWindow() async {
  WidgetsFlutterBinding.ensureInitialized();
  final key = GlobalKey<_DetachedPageState>();
  _desk.setMethodCallHandler((call) async {
    if (call.method == 'prepareClose') {
      return await key.currentState?.prepareClose() ?? true;
    }
    return false;
  });
  MozeDeskTarget? target;
  var custom = const MozeAppearance();
  var mode = 'system', language = 'system';
  try {
    target = MozeDeskTarget.parse(await _command('target').timeout(_deadline));
    if (target != null && target.kind != 'chat') {
      await MozeDeskRead.lease(target);
    }
  } catch (_) {
    target = null;
  }
  try {
    await MozeAssets.initialize(rootBundle);
    final appearance = await mozeFrontendChannel
        .invokeMapMethod<String, Object?>('getAppearance')
        .timeout(_deadline);
    custom = MozeAppearance.decode(appearance?['custom'],nativeAccent:appearance?['accent']);
    mode = appearance?['mode'] as String? ?? 'system';
    language = await mozeFrontendChannel
            .invokeMethod<String>('getLanguage')
            .timeout(_deadline) ??
        'system';
  } catch (e, st) {
          // Appearance failures never redirect the selected thread.
          mozeLog.warn('moze_detached_window', 'caught exception in moze_detached_window.timeout', e, st);
        }
  runApp(MaterialApp(
    title: 'Moze',
    debugShowCheckedModeBanner: false,
    locale: language == 'system'
        ? null
        : language == 'zh'
            ? const Locale('zh', 'CN')
            : const Locale('en'),
    supportedLocales: const [Locale('en'), Locale('zh', 'CN')],
    localizationsDelegates: const [
      GlobalMaterialLocalizations.delegate,
      GlobalWidgetsLocalizations.delegate,
      cupertino.GlobalCupertinoLocalizations.delegate,
    ],
    builder: (context, child) => MozeAppearanceScope(
      appearance: custom,
      save: (_) async => throw UnsupportedError('Detached window is read only'),
      child: mozeApplyAppearance(context, custom, child!),
    ),
    theme: buildMozeTheme(Brightness.light, amoled: false, appearance:custom),
    darkTheme: buildMozeTheme(Brightness.dark, amoled: mode == 'amoled'||custom.black, appearance:custom),
    themeMode: mode == 'system'
        ? ThemeMode.system
        : mode == 'light'
            ? ThemeMode.light
            : ThemeMode.dark,
    home: _DetachedPage(key: key, target: target),
  ));
}

class _DetachedPage extends StatefulWidget {
  const _DetachedPage({required this.target, super.key});
  final MozeDeskTarget? target;
  @override
  State<_DetachedPage> createState() => _DetachedPageState();
}

class _DetachedPageState extends State<_DetachedPage> {
  final _editor = GlobalKey();
  final _phone = GlobalKey<MozeInlinePhoneWindowState>();
  bool _pinned = false, _closing = false, _changing = false;

  Future<bool> prepareClose() async {
    final target = widget.target;
    if (target == null || target.isTerminal) return true;
    if (_closing) return false;
    setState(() => _closing = true);
    try {
      final saved = target.isPhone
          ? await _phone.currentState?.flushEdits().timeout(_deadline) ?? true
          : await mozeFlushDesktopEditor(_editor.currentContext,
                  botId: target.botId,
                  groupId: target.groupId,
                  threadId: target.threadId)
              .timeout(_deadline);
      if (saved || !mounted) return true;
    } catch (e, st) {
          /* Keep the editor mounted if a readback is not possible. */
          mozeLog.warn('moze_detached_window', 'caught exception in moze_detached_window.timeout', e, st);
        }
    if (mounted) {
      setState(() => _closing = false);
      _notice(context, 'Finish composing or save your draft before closing.',
          '请完成输入并确认草稿已保存后再关闭。');
    }
    return false;
  }

  Future<void> _pin() async {
    if (_changing || _closing) return;
    setState(() => _changing = true);
    try {
      final next = !_pinned;
      final accepted =
          await _command('pin', {'enabled': next}).timeout(_deadline);
      if (accepted != true) throw StateError('Window level was not applied');
      if (mounted) setState(() => _pinned = next);
    } catch (_) {
      if (mounted) {
        _notice(context, 'Could not change window level.', '无法切换置顶状态。');
      }
    } finally {
      if (mounted) setState(() => _changing = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final target = widget.target;
    final caption = target == null
        ? 'Moze'
        : target.isTerminal
            ? mozeT(context, 'Phone terminal', '手机终端')
            : target.isPhone
                ? mozeT(context, 'Phone chat', '手机对话')
                : mozeT(context, 'Local chat', '本机对话');
    final scheme = Theme.of(context).colorScheme;
    final compact = MediaQuery.sizeOf(context).width < 520;
    return Scaffold(
        body: Column(children: [
      Padding(
          padding: EdgeInsetsDirectional.only(
              start: compact ? 12 : 18, end: compact ? 4 : 8),
          child: Row(children: [
            AppIcon(
                target?.isTerminal == true
                    ? Icons.terminal
                    : target?.isPhone == true
                        ? Icons.phone_android
                        : Icons.chat_bubble_outline,
                size: 16,
                color: scheme.onSurfaceVariant),
            const SizedBox(width: 8),
            Expanded(
                child: Text(caption,
                    style: MozeStyle.metadata(context)
                        .copyWith(fontWeight: FontWeight.w600),
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis)),
            if (_closing)
              const SizedBox.square(
                  dimension: 16,
                  child: CircularProgressIndicator(strokeWidth: 2)),
            Semantics(
                toggled: _pinned,
                child: SizedBox.square(
                    dimension: 44,
                    child: IconButton(
                        tooltip: _pinned
                            ? mozeT(context, 'Unpin', '取消置顶')
                            : mozeT(context, 'Pin window', '窗口置顶'),
                        onPressed: _closing || _changing ? null : _pin,
                        isSelected: _pinned,
                        color:
                            _pinned ? scheme.primary : scheme.onSurfaceVariant,
                        icon: AnimatedRotation(
                            duration: MediaQuery.disableAnimationsOf(context)
                                ? Duration.zero
                                : const Duration(milliseconds: 160),
                            curve: Easing.standard,
                            turns: _pinned ? 0 : .085,
                            child: AppIcon(
                                _pinned
                                    ? Icons.push_pin
                                    : Icons.push_pin_outlined,
                                size: 18))))),
          ])),
      MozeStyle.divider(context),
      Expanded(
          child: KeyedSubtree(
              key: _editor,
              child: target == null
                  ? Center(
                      child: Text(mozeT(context, 'This session is unavailable.',
                          '该会话不可用或授权已失效。')))
                  : target.isTerminal
                      ? _Mirror(target: target)
                      : target.isPhone
                          ? MozeInlinePhoneWindow(
                              key: _phone,
                              deviceId: target.deviceId,
                              botId: target.botId,
                              threadId: target.threadId,
                              grantId: target.grantId,
                              onClose: () => unawaited(_command('close')))
                          : FlutterChatPage(
                              embedded: true,
                              botId: target.botId,
                              groupId: target.groupId,
                              threadId: target.threadId))),
    ]));
  }
}
