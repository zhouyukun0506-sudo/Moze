import 'package:fl_clash/ui/color.dart';
import 'package:fl_clash/ui/shape.dart';
import 'package:fl_clash/ui/surface.dart';
import 'package:fl_clash/ui/segmented_control.dart';
import 'package:fl_clash/ui/typography.dart';
import 'dart:async';
import 'dart:collection';
import 'dart:convert';
import 'dart:math' as math;

import 'package:material_ui/material_ui.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter/rendering.dart' show RenderProxyBox, SliverMultiBoxAdaptorParentData;
import 'package:flutter/scheduler.dart'
    show FrameTiming, SchedulerBinding, Ticker;
import 'app_icon.dart';
import 'avatar_editor_panel.dart';
import 'bot_avatar_paint.dart';
import 'bot_edit_page.dart';
import 'chat_camera_sheet.dart';
import 'widgets/mobile_chrome.dart';
import 'widgets/mobile_file_line.dart';
import 'widgets/mobile_workspace_pill.dart';
import 'widgets/task_notices.dart';
import 'workspace_settings.dart';
import 'chat_composer_layout.dart';
import 'widgets/moze_chat_composer.dart';
import 'chat_virtual_split.dart';
import 'usage_traces_page.dart';
import 'computer_workspace_page.dart';
import 'fusion_tile.dart';
import 'android_window.dart';
import 'predictive_back.dart';
import 'devices_add_page.dart';
import 'remote_desktop_page.dart';
import 'workspace_desktop_shell.dart';
import 'app_message_card.dart';
import 'webhook_tasks_page.dart';
import 'moze_assets.dart';
import 'widgets/moze_startup.dart';
import 'moze_boards_page.dart';
import 'moze_layout.dart';
import 'vps_sites_page.dart';
import 'cli_terminal_page.dart';
import 'engine_setup_page.dart';
import 'local_llm_page.dart';
import 'package:flutter_localizations/flutter_localizations.dart'
    hide GlobalMaterialLocalizations, GlobalCupertinoLocalizations;
import 'package:cupertino_ui/cupertino_ui.dart' as cupertino;
import 'package:flutter_svg/flutter_svg.dart';
import 'moze_selectable_text.dart';
import 'core/moze_bridge.dart';
import 'core/moze_model_settings.dart';
import 'core/moze_turn_cache.dart';
import 'features/iui/iui_card.dart';
import 'widgets/active_brain_banner.dart';
import 'widgets/chat_markdown.dart';
import 'widgets/task_outputs.dart';
import 'widgets/chat_ui_components.dart';
import 'widgets/moze_product_components.dart';
import 'widgets/moze_chat_inbox.dart';
import 'widgets/moze_product_motion.dart';
import 'widgets/moze_anchored_menu.dart';
import 'widgets/moze_desktop_tools.dart';
import 'widgets/workbench_compact_header.dart';
import 'widgets/workbench_desktop_layout.dart';
import 'dart:io' show Platform;
import 'widgets/moze_primitives.dart';
import 'widgets/moze_theme.dart';
import 'widgets/moze_appearance.dart';
import 'widgets/moze_appearance_editor.dart';
import 'widgets/moze_remote_theme_guard.dart';
import 'widgets/moze_settings_layout.dart';
import 'widgets/moze_skeleton.dart';

export 'core/moze_bridge.dart';
export 'features/iui/iui_card.dart';
export 'widgets/active_brain_banner.dart';
export 'widgets/chat_markdown.dart';
export 'widgets/chat_ui_components.dart';
export 'widgets/moze_primitives.dart';
export 'widgets/moze_skeleton.dart';

import 'workspace_scope.dart';
import 'productivity_501.dart';
import 'widgets/phone_delivery_queue.dart';
import 'primary_core.dart';
import 'widgets/core_mode_controls.dart';
import 'widgets/assistant_compute_route.dart';
import 'widgets/paired_phone_workspace.dart';
import 'widgets/phone_relay_page.dart';

part 'chat_page.dart';
part 'chat_delivery.dart';
part 'chat_composer_actions.dart';
part 'widgets/moze_chat_transcript.dart';
part 'data_pages.dart';
part 'file_manager.dart';
part 'workbench.dart';
part 'widgets/workbench_task.dart';
part 'settings_hub_pages.dart';
part 'settings_ai_pages.dart';
part 'settings_directory.dart';
part 'connected_apps.dart';
part 'widgets/moze_desktop_flush.dart';

const _native = MethodChannel('com.openmausbot.android/frontend');
const _mozeBoardChannel = MethodChannel('com.openmausbot.android/moze-board');
const _collectFrameTiming = bool.fromEnvironment('MOZE_FRAME_TIMING');
final List<FrameTiming> _frameTimingBatch = <FrameTiming>[];

void _installFrameTimingProbe() {
  if (!_collectFrameTiming) return;
  SchedulerBinding.instance.addTimingsCallback((frames) {
    _frameTimingBatch.addAll(frames);
    if (_frameTimingBatch.length < 120) return;
    final batch = List<FrameTiming>.from(_frameTimingBatch);
    _frameTimingBatch.clear();
    int micros(Duration value) => value.inMicroseconds;
    List<int> sorted(List<int> values) => values..sort();
    final build = sorted(batch.map((f) => micros(f.buildDuration)).toList());
    final raster = sorted(batch.map((f) => micros(f.rasterDuration)).toList());
    final span = sorted(batch.map((f) => micros(f.totalSpan)).toList());
    final p95 = (build.length * .95).ceil().clamp(1, build.length) - 1;
    unawaited(_native.invokeMethod<void>('recordFrameTimings', {
      'frames': batch.length,
      'buildAvgUs': build.reduce((a, b) => a + b) ~/ build.length,
      'buildP95Us': build[p95],
      'rasterAvgUs': raster.reduce((a, b) => a + b) ~/ raster.length,
      'rasterP95Us': raster[p95],
      'spanP95Us': span[p95],
      'over16ms': batch
          .where((f) => f.totalSpan > const Duration(milliseconds: 16))
          .length,
    }).catchError((_) {}));
  });
}

Widget _mozePageEditAction(BuildContext context, String pageId,
        {VoidCallback? onChanged}) =>
    IconButton(
      tooltip: _text(context, 'Edit this page', '编辑此页'),
      onPressed: () async {
        await Navigator.of(context).push<void>(MaterialPageRoute(
            builder: (_) => MozeLayoutEditorPage(pageId: pageId)));
        onChanged?.call();
      },
      icon: const AppIcon(Icons.tune),
    );

List<Widget> _mozeLayoutSections(String pageId, Map<String, Widget> sections) {
  final rows = MozeLayoutStore.shared.config.pages[pageId] ?? const [];
  final result = <Widget>[];
  final seen = <String>{};
  for (final row in rows) {
    final id = '${row['id']}';
    if (row['visible'] != false && sections.containsKey(id) && seen.add(id)) {
      result.add(sections[id]!);
    }
  }
  for (final entry in sections.entries) {
    if (seen.add(entry.key) &&
        !rows.any((row) => row['id'] == entry.key && row['visible'] == false)) {
      result.add(entry.value);
    }
  }
  return result;
}

bool _mozeLayoutComponentVisible(String pageId, String id) =>
    MozeLayoutStore.shared.config.pages[pageId]?.firstWhere(
        (row) => row['id'] == id,
        orElse: () => <String, Object?>{'visible': true})['visible'] !=
    false;

/// Native and agent requests to show something on a virtual screen, e.g. the
/// agent's `browser_open {target:"split"}` landing in the chat's Browser screen.
final StreamController<Map<String, Object?>> _virtualScreenRequests =
    StreamController<Map<String, Object?>>.broadcast();
const _chatEvents =
    EventChannel('com.openmausbot.android/frontend/chat-events');
var _chatTurnsByThread = _newTurnCache();
MozeTurnCache<ChatStreamBuffer> _newTurnCache() => MozeTurnCache<ChatStreamBuffer>(
    retainIdle: 64, isBusy: (turn) => turn.busy);
void _retainChatTurn(String id) => _chatTurnsByThread.retain(id);
void _releaseChatTurn(String id) => _chatTurnsByThread.release(id);
final _ChatEventHub _chatEventHub = _ChatEventHub();

Widget _boardInteractivePreview(BoardData data) => FlutterIuiCard(
      messageId: 'board-preview-${data.hashCode}',
      root: normalizeIuiSpec(data),
      rev: (data['rev'] as num?)?.toInt() ?? 0,
      onPress: (_, __) async {},
      onPrompt: (_) {},
    );

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();
  _installFrameTimingProbe();
  _native.setMethodCallHandler((call) async {
    if (call.method == 'openVirtualScreen') {
      final args = call.arguments;
      final request =
          args is Map ? Map<String, Object?>.from(args) : <String, Object?>{};
      _virtualScreenRequests.add(request);
    }
    return null;
  });
  FlutterError.onError = (details) {
    FlutterError.presentError(details);
    if (kDebugMode && details.stack != null)
      debugPrintStack(stackTrace: details.stack);
  };
  final home = Completer<void>();
  void reveal() {
    if (!home.isCompleted) home.complete();
  }
  runApp(MozeStartup(homeReady: home.future, load: () async {
    final (_, page) = await (
      MozeAssets.initialize(rootBundle),
      Platform.isAndroid
          ? _native.invokeMethod<String>('getFlutterWindow')
          : Future<String?>.value(),
    ).wait.timeout(const Duration(seconds: 8));
    if (page != null) {
      reveal();
      return OpenMausBotApp(window: jsonDecode(page) as Map<String, Object?>);
    }
    return OpenMausBotApp(onHomeReady: reveal);
  }));
}

// Android acknowledges the persisted bool (including false); macOS returns
// the sanitized config object. An absent field isn't an acknowledgment.
bool? _confirmedToolCalls(Object? value) => switch (value) {
      bool actual => actual,
      {'features': {'showToolCalls': bool actual}} => actual,
      _ => null,
    };

class OpenMausBotApp extends StatefulWidget {
  const OpenMausBotApp({this.window, this.onHomeReady, super.key});
  final VoidCallback? onHomeReady;
  final Map<String, Object?>? window;

  @override
  State<OpenMausBotApp> createState() => _OpenMausBotAppState();
}

class _OpenMausBotAppState extends State<OpenMausBotApp>
    with WidgetsBindingObserver {
  String _mode = 'dark';
  MozeAppearance _appearance = const MozeAppearance();
  String _language = 'system';
  final _appMessenger = GlobalKey<ScaffoldMessengerState>();
  Future<void> _preferenceWrite = Future<void>.value();
  int _preferenceRevision = 0;
  final PredictiveBackRouter _predictiveBack = PredictiveBackRouter();

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    unawaited(MozeLayoutStore.shared.load().then((_) {
      if (mounted) setState(() {});
    }));
    unawaited(_readPreferences());
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    super.dispose();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed) unawaited(_readPreferences());
  }

  Future<void> _readPreferences() async {
    final revision = _preferenceRevision;
    await _preferenceWrite;
    if (!mounted || revision != _preferenceRevision) return;
    try {
      final (value, language) = await (
        _native.invokeMapMethod<String, Object?>('getAppearance'),
        _native.invokeMethod<String>('getLanguage'),
      ).wait;
      if (mounted && revision == _preferenceRevision && value != null) {
        setState(() {
          _mode = '${value['mode'] ?? 'dark'}';
          _appearance = MozeAppearance.decode(value['custom'],nativeAccent:value['accent']);
          _language = language ?? 'system';
        });
      }
    } catch (_) {}
  }

  Future<void> _writePreference(String method, String key, String Function() value,
      VoidCallback commit) {
    _preferenceRevision++;
    _preferenceWrite = _preferenceWrite.then((_) async {
      if (!mounted) return;
      try {
        final answer = await _native.invokeMethod<Object?>(method, {key: value()});
        if (answer != null && answer != true) {
          throw StateError('Preference save was declined');
        }
        if (mounted) setState(commit);
      } catch (_) {
        if (!mounted) return;
        _appMessenger.currentState?.showSnackBar(SnackBar(
          content: Text(_language == 'zh'
              ? '设置保存失败，请重试。'
              : 'Could not save the preference. Try again.'),
        ));
      }
    });
    return _preferenceWrite;
  }

  Future<void> _setAppearance(String mode) => _writePreference(
      'setAppearance', 'mode', () => mode, () => _mode = mode);

  Future<void> _setLanguage(String language) => _writePreference(
      'setLanguage', 'language', () => language, () => _language = language);

  // Calculate the delta in the shared preference queue, after the previous
  // native acknowledgment. Rapid edits never overwrite a pending choice.
  Future<void> _setCustomAppearance(MozeAppearanceEdit edit) {
    late MozeAppearance next;
    return _writePreference('setAppearance', 'custom', () {
      next = edit(_appearance);
      return next.encode();
    }, () => _appearance = next);
  }

  ThemeData _theme(Brightness brightness, {required bool amoled}) =>
      buildMozeTheme(brightness, amoled: amoled, appearance: _appearance);

  @override
  Widget build(BuildContext context) {
    final shell = HomeShell(
        onHomeReady: widget.onHomeReady,
        window: widget.window,
        onThemeChanged: _setAppearance,
        appearanceMode: _mode,
        language: _language,
        onLanguageChanged: _setLanguage,
      );
    return MaterialApp(
      scrollBehavior: const MozeScrollBehavior(),
      scaffoldMessengerKey: _appMessenger,
      debugShowCheckedModeBanner: false,
      // Predictive back for every popup surface (sheets, dialogs, menus): page
      // routes follow the finger through PredictiveBackPageTransitionsBuilder,
      // popups need this router because they build their own transitions.
      navigatorObservers: [_predictiveBack],
      builder: (context, child) => MozeAppearanceScope(
          appearance: _appearance,
          save: _setCustomAppearance,
          child: mozeApplyAppearance(context, _appearance, _WindowContent(
            shell: shell,
            child: PredictiveBackPopups(router: _predictiveBack, child: child!),
          )),
      ),
      title: 'Moze',
      locale: _language == 'system'
          ? null
          : _language == 'zh'
              ? const Locale('zh', 'CN')
              : const Locale('en'),
      supportedLocales: const [Locale('en'), Locale('zh', 'CN')],
      localizationsDelegates: const [
        GlobalMaterialLocalizations.delegate,
        GlobalWidgetsLocalizations.delegate,
        cupertino.GlobalCupertinoLocalizations.delegate,
      ],
      theme: _theme(Brightness.light, amoled: false),
      darkTheme: _theme(Brightness.dark, amoled: _mode == 'amoled' || _appearance.black),
      themeAnimationDuration: (MediaQuery.maybeOf(context)?.disableAnimations ??
              WidgetsBinding.instance.platformDispatcher.accessibilityFeatures.disableAnimations)
          ? Duration.zero
          : const Duration(milliseconds: 180),
      themeAnimationCurve: Curves.easeOutCubic,
      themeMode: _mode == 'system'
          ? ThemeMode.system
          : _mode == 'light'
              ? ThemeMode.light
              : ThemeMode.dark,
      home: widget.window == null ? shell : null,
      onGenerateRoute: widget.window == null ? null : (_) => _ActivityRoot(),
    );
  }
}

class _WindowContent extends InheritedWidget {
  const _WindowContent({required this.shell, required super.child});
  final HomeShell shell;

  @override
  bool updateShouldNotify(_WindowContent oldWidget) => shell != oldWidget.shell;
}

class _ActivityRoot extends MaterialPageRoute<Object?> {
  _ActivityRoot() : super(builder: (context) =>
      context.dependOnInheritedWidgetOfExactType<_WindowContent>()!.shell);

  @override
  bool get impliesAppBarDismissal => true;

  @override
  RoutePopDisposition get popDisposition => super.popDisposition == RoutePopDisposition.bubble
      ? RoutePopDisposition.pop : super.popDisposition;

  @override
  bool didPop(Object? result) {
    if (willHandlePopInternally) return super.didPop(result);
    unawaited(SystemNavigator.pop());
    return false;
  }
}

Future<void> _openRemoteWindow(BuildContext context, Map<String, Object?> computer,
    {VoidCallback? onOpenDevices}) async {
  if (await openAndroidWindow('remote', {'computer': {
    for (final key in ['id', 'label', 'serverName']) key: computer[key],
  }}) || !context.mounted) return;
  await Navigator.of(context).push<void>(MaterialPageRoute(
      builder: (_) => MozeProtectedRemote(child:
          RemoteDesktopPage(computer: computer, onOpenDevices: onOpenDevices))));
}

class _HomePinnedBoard extends StatefulWidget {
  const _HomePinnedBoard({required this.onOpen});

  final Future<void> Function(String boardId) onOpen;

  @override
  State<_HomePinnedBoard> createState() => _HomePinnedBoardState();
}

class _HomePinnedBoardState extends State<_HomePinnedBoard>
    with WidgetsBindingObserver {
  Map<String, Object?>? _pin;
  Map<String, Object?>? _board;
  Map<String, Object?>? _block;
  bool _loading = true;
  bool _unavailable = false;
  int _loads = 0;
  int _retries = 0;
  Timer? _retryTimer;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    mozeBoardsRevision.addListener(_reload);
    unawaited(_load());
  }

  @override
  void dispose() {
    mozeBoardsRevision.removeListener(_reload);
    WidgetsBinding.instance.removeObserver(this);
    _retryTimer?.cancel();
    super.dispose();
  }

  void _reload() => unawaited(_load());

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed) {
      _retries = 0;
      unawaited(_load());
    }
  }

  List<Map<String, Object?>> _maps(Object? value) => value is List
      ? value.whereType<Map>().map(Map<String, Object?>.from).toList()
      : <Map<String, Object?>>[];

  Map<String, Object?> _map(Object? value) =>
      value is Map ? Map<String, Object?>.from(value) : <String, Object?>{};

  Future<void> _load() async {
    final load = ++_loads;
    _retryTimer?.cancel();
    try {
      final pin =
          await _native.invokeMapMethod<String, Object?>('getHomeBoardPin');
      final boardId = '${pin?['boardId'] ?? ''}';
      if (!mounted || load != _loads) return;
      if (boardId.isEmpty) {
        setState(() {
          _pin = null;
          _board = null;
          _block = null;
          _loading = false;
          _unavailable = false;
          _retries = 0;
        });
        return;
      }
      Map<String, Object?>? data;
      try {
        data = await _mozeBoardChannel
            .invokeMapMethod<String, Object?>('get', {'boardId': boardId});
      } on PlatformException catch (error) {
        if (!_missingBoard(error)) rethrow;
        await _native.invokeMethod<void>('setHomeBoardPin', {'pin': null});
        if (!mounted || load != _loads) return;
        setState(() {
          _pin = null;
          _board = null;
          _block = null;
          _loading = false;
          _unavailable = false;
          _retries = 0;
        });
        return;
      }
      if (!mounted || load != _loads) return;
      final board = _map(data?['board']);
      final blockId = '${pin?['blockId'] ?? ''}';
      final block = _maps(board['blocks'])
          .where((item) => '${item['id'] ?? ''}' == blockId)
          .firstOrNull;
      setState(() {
        _pin = pin;
        _board = board;
        _block = block;
        _loading = false;
        _unavailable = false;
        _retries = 0;
      });
    } catch (_) {
      if (!mounted || load != _loads) return;
      // The local server can still be starting when Home first draws: retry
      // before claiming the saved pin is unavailable.
      if (_retries < 12) {
        _retries++;
        setState(() => _loading = true);
        _retryTimer = Timer(Duration(milliseconds: 1000 + _retries * 300), () {
          if (mounted) unawaited(_load());
        });
      } else {
        setState(() {
          _loading = false;
          _unavailable = true;
        });
      }
    }
  }

  bool _missingBoard(PlatformException error) {
    if (error.code != 'moze_board') return false;
    final details = error.details;
    final status = details is Map ? details['status'] : null;
    return status == 404 || (error.message ?? '').contains('No such board');
  }

  Future<void> _choose() async {
    try {
      final listing =
          await _mozeBoardChannel.invokeMapMethod<String, Object?>('list');
      if (!mounted) return;
      final boards = _maps(listing?['boards']);
      if (boards.isEmpty) {
        ScaffoldMessenger.of(context).showSnackBar(SnackBar(
            content: Text(_text(context, 'Create a board first.', '请先创建画板。'))));
        return;
      }
      final selected = await showModalBottomSheet<Map<String, Object?>>(
        context: context,
        showDragHandle: true,
        builder: (context) => SafeArea(
          child: ListView(shrinkWrap: true, children: [
            Padding(
              padding: const EdgeInsets.fromLTRB(20, 8, 20, 12),
              child: Text(_text(context, 'Pin a board or block', '固定画板或区块'),
                  style: Theme.of(context).textTheme.titleLarge),
            ),
            for (final board in boards)
              ListTile(
                leading: const AppIcon(Icons.dashboard_outlined),
                title: Text('${board['title'] ?? 'Board'}'),
                subtitle: Text(_text(context, 'Pin the whole board', '固定整张画板')),
                onTap: () => Navigator.pop(context, {
                  'boardId': board['id'],
                  'title': board['title'],
                }),
                trailing: IconButton(
                  tooltip: _text(context, 'Choose a block', '选择区块'),
                  icon: const AppIcon(Icons.view_agenda_outlined),
                  onPressed: () async {
                    final data = await _mozeBoardChannel
                        .invokeMapMethod<String, Object?>(
                            'get', {'boardId': board['id']});
                    if (!context.mounted) return;
                    final blocks = _maps(_map(data?['board'])['blocks']);
                    final block =
                        await showModalBottomSheet<Map<String, Object?>>(
                      context: context,
                      showDragHandle: true,
                      builder: (context) => SafeArea(
                        child: ListView(shrinkWrap: true, children: [
                          for (final item in blocks)
                            ListTile(
                              title: Text('${item['title'] ?? item['type']}'),
                              subtitle: Text('${item['type'] ?? ''}'),
                              onTap: () => Navigator.pop(context, item),
                            ),
                        ]),
                      ),
                    );
                    if (!context.mounted || block == null) return;
                    Navigator.pop(context, {
                      'boardId': board['id'],
                      'blockId': block['id'],
                      'title': board['title'],
                    });
                  },
                ),
              ),
            if (_pin != null)
              ListTile(
                leading: const AppIcon(Icons.push_pin_outlined),
                title: Text(_text(context, 'Clear Home pin', '取消首页固定')),
                onTap: () => Navigator.pop(context, <String, Object?>{}),
              ),
          ]),
        ),
      );
      if (!mounted || selected == null) return;
      final pin = '${selected['boardId'] ?? ''}'.isEmpty ? null : selected;
      await _native.invokeMethod<void>('setHomeBoardPin', {'pin': pin});
      await _load();
    } catch (error) {
      final message = error is PlatformException ? error.message : null;
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(SnackBar(
            content: Text(message ??
                _text(context, 'Home pin could not be saved.', '首页固定项保存失败。'))));
      }
    }
  }

  Widget _pinnedContent(BuildContext context) {
    final block = _block;
    if (block == null) {
      return Text(_text(
          context,
          'Pinned board · ${_maps(_board?['blocks']).length} blocks',
          '已固定画板 · ${_maps(_board?['blocks']).length} 个区块'));
    }
    final content = _map(block['content']);
    final kind = '${block['type'] ?? ''}';
    if (kind == 'note' || kind == 'markdown') {
      return ChatMarkdown(
          data: '${content['markdown'] ?? ''}', selectable: false);
    }
    if (kind == 'metric') {
      return Text('${content['value'] ?? ''} ${content['unit'] ?? ''}'.trim(),
          style: Theme.of(context).textTheme.titleMedium);
    }
    if (kind == 'task') {
      return Text('${content['output'] ?? content['status'] ?? ''}',
          maxLines: 3, overflow: TextOverflow.ellipsis);
    }
    return Text('${block['title'] ?? kind}');
  }

  @override
  Widget build(BuildContext context) => Card(
        child: Padding(
          padding: const EdgeInsets.fromLTRB(16, 8, 8, 8),
          child:
              Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            Row(children: [
              const AppIcon(Icons.push_pin_outlined),
              const SizedBox(width: 8),
              Expanded(
                  child: Text(
                      '${_board?['title'] ?? _text(context, 'Pinned to Home', '固定到首页')}',
                      style: Theme.of(context).textTheme.titleSmall,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis)),
              IconButton(
                  tooltip: _text(context, 'Choose pinned content', '选择首页固定内容'),
                  onPressed: _loading ? null : _choose,
                  icon: const AppIcon(Icons.edit_outlined)),
            ]),
            if (_loading)
              const LinearProgressIndicator(value: .35)
            else if (_unavailable)
              Align(
                alignment: Alignment.centerLeft,
                child: TextButton.icon(
                  onPressed: () {
                    _retries = 0;
                    setState(() {
                      _unavailable = false;
                      _loading = true;
                    });
                    unawaited(_load());
                  },
                  icon: const AppIcon(Icons.refresh),
                  label: Text(_text(context, 'Home pin is unavailable. Retry',
                      '首页固定项暂时不可用，重试')),
                ),
              )
            else if (_board == null)
              TextButton.icon(
                  onPressed: _choose,
                  icon: const AppIcon(Icons.add),
                  label:
                      Text(_text(context, 'Pin a board or block', '固定画板或区块')))
            else ...[
              if (_block != null)
                Padding(
                  padding: const EdgeInsets.fromLTRB(8, 0, 8, 6),
                  child: _pinnedContent(context),
                ),
              Align(
                alignment: Alignment.centerRight,
                child: TextButton.icon(
                  onPressed: () async {
                    await widget.onOpen('${_pin?['boardId'] ?? ''}');
                    if (mounted) await _load();
                  },
                  icon: const AppIcon(Icons.open_in_new),
                  label: Text(_text(context, 'Open board', '打开画板')),
                ),
              ),
            ],
          ]),
        ),
      );
}

class HomeShell extends StatefulWidget {
  final VoidCallback? onHomeReady;
  const HomeShell(
      {this.window, this.onHomeReady, required this.onThemeChanged,
      required this.appearanceMode,
      required this.language,
      required this.onLanguageChanged,
      super.key});
  final Map<String, Object?>? window;
  final ValueChanged<String> onThemeChanged;
  final String appearanceMode;
  final String language;
  final ValueChanged<String> onLanguageChanged;

  @override
  State<HomeShell> createState() => _HomeShellState();
}

class _HomeSurfaceState {
  _HomeSurfaceState(this.route);

  final String route;
  Map<String, Object?> snapshot = const {};
  String filter = 'all';
  bool loading = false;
  String? error;
  int requestId = 0;
}

class _HomeShellState extends State<HomeShell> with WidgetsBindingObserver {
  Map<String, Object?> _snapshot = const {};
  final _inbox = _HomeSurfaceState('inbox');
  final _tasks = _HomeSurfaceState('routines');
  bool _loading = true;
  String? _error;
  int _selected = 0;
  bool _showAllBots = false;
  bool _newBotBusy = false;
  bool _botDeleteBusy = false;
  StreamSubscription<Map<String, Object?>>? _chatActivitySubscription;
  Timer? _homeActivityPoll;
  Timer? _taskActivityPoll;
  Timer? _botFrameRefresh;
  bool _activityRefreshInFlight = false;
  final Set<String> _homeLiveThreads = <String>{};
  final Set<String> _homeThinkingThreads = <String>{};
  List<Map<String, Object?>> _pairedComputers = const [];
  String? _activeComputerId;
  String? _brainId;
  String? _lastSharedPhoneId;
  final _inlinePhone = MozeInlinePhoneController();
  final _phoneSharedIndex = <String, ({List<String> titles, DateTime expiresAt})>{};

  void _selectSharedPhone(String? id) {
    if (_lastSharedPhoneId != id) _phoneSharedIndex.clear();
    _lastSharedPhoneId = id;
    _inlinePhone.selectDevice(id);
  }

  void _storeSharedPhoneIndex(String id, String section, List<String> titles) {
    if (!mounted || !_foreground || _lastSharedPhoneId != id ||
        (section != 'files' && section != 'tasks')) return;
    if (titles.isEmpty) {
      _phoneSharedIndex.remove(section);
      return;
    }
    _phoneSharedIndex[section] = (
      titles: List.unmodifiable(titles.where((t) => t.isNotEmpty && t.length <= 180).take(40)),
      expiresAt: DateTime.now().add(const Duration(seconds: 60)),
    );
  }
  bool _brainSwitching = false;
  int _homeRequest = 0;
  int _connectionRequest = 0;
  int _manualWorkspaceRevision = 0;
  bool _workspaceConflict = false;
  String? _pinnedLabel;
  Object? _workspaceOwner;
  final _positions = <String?, WorkspacePosition>{};

  // macOS 405 only emits activeWorkspace on getActiveWorkspace. An unlabelled
  // home reply is never admissible for an already selected remote computer.
  bool _acceptWorkspace(Map<String, Object?> snapshot, {bool home = false}) {
    final payload = snapshot.containsKey('activeWorkspace')
        ? snapshot['activeWorkspace'] : const {'mode': 'local'};
    final target = WorkspaceScope.parse(payload);
    if (target == null || !WorkspaceScope.accepts(target) ||
        (_brainId != null && target.computerId != _brainId)) {
      _blockWorkspace();
      return false;
    }
    if (home) {
      WorkspaceScope.pin(_workspaceOwner, target);
      _pinnedLabel = target.label;
    } else if (target.computerId != _brainId) {
      return false;
    }
    return true;
  }

  void _blockWorkspace() {
    if (!mounted || _workspaceConflict) return;
    _homeRequest++;
    _coldRetryTimer?.cancel();
    _warmupRetry?.cancel();
    setState(() {
      _workspaceConflict = true;
      _loading = false;
      _snapshot = const {};
      _desktopChat = null;
      _clearWorkspaceSurfaces();
    });
    _revealHomeIfReady(direct: true);
  }

  void _clearWorkspaceSurfaces() {
    for (final page in [_inbox, _tasks]) {
      page.requestId++;
      page.loading = false;
      page.snapshot = const {};
      page.error = null;
    }
    _homeLiveThreads.clear();
    _homeThinkingThreads.clear();
    _recentChatRoute = null;
    _chatTurnsByThread = _newTurnCache();
  }

  void _commitWorkspace(WorkspaceTicket target) {
    _positions[_brainId] = WorkspacePosition(
      tab: _mobileTab, navId: _currentNavId, section: _mobileWorkspaceSegment,
      query: _mobileChatsQuery, filter: _mobileChatsFilter,
      inboxFilter: _inbox.filter, tasksFilter: _tasks.filter,
      expanded: _showAllBots, projects: _startWithProjects,
    );
    _clearWorkspaceSurfaces();
    WorkspaceScope.pin(_workspaceOwner, target);
    _pinnedLabel = target.label;
    _brainId = target.computerId;
    _workspaceConflict = false;
    final saved = _positions[_brainId] ?? const WorkspacePosition();
    _mobileTab = saved.tab;
    _selected = _navIds.indexOf(saved.navId).clamp(0, _navIds.length - 1);
    _mobileWorkspaceSegment = saved.section;
    _mobileChatsQuery = saved.query;
    _mobileChatsSearch.value = TextEditingValue(
      text: saved.query, selection: TextSelection.collapsed(offset: saved.query.length),
    );
    _mobileChatsFilter = saved.filter;
    _inbox.filter = saved.inboxFilter;
    _tasks.filter = saved.tasksFilter;
    _showAllBots = saved.expanded;
    _startWithProjects = saved.projects;
    _desktopChat = null;
    _activeComputerId = null;
    _snapshot = const {};
    _coldRetries = 0;
    _loading = true;
    _error = null;
  }


  Map<String, Object?>? get _brainComputer {
    final id = _brainId;
    if (id == null) return null;
    for (final c in _pairedComputers) {
      if ('${c['id'] ?? ''}' == id) return c;
    }
    return null;
  }

  Future<void> _switchBrain(String? id, {bool startup = false}) async {
    if (!startup) _manualWorkspaceRevision++;
    if (!WorkspaceScope.owns(_workspaceOwner) || _brainSwitching ||
        (id == _brainId && !_workspaceConflict)) return;
    final transition = WorkspaceScope.beginSwitch();
    _homeRequest++;
    _coldRetryTimer?.cancel();
    _botFrameRefresh?.cancel();
    setState(() => _brainSwitching = true);
    try {
      final state = await mozeFrontendChannel
          .invokeMapMethod<String, Object?>('setActiveWorkspace', {'id': id})
          .timeout(const Duration(seconds: 12), onTimeout: () => null);
      if (!mounted || transition != WorkspaceScope.epoch) return;
      final target = WorkspaceScope.parse(state);
      if (target == null || target.computerId != id) {
        _blockWorkspace();
        return;
      }
      setState(() => _commitWorkspace(target));
    } on PlatformException {
      _blockWorkspace();
      return;
    } on MissingPluginException {
      _blockWorkspace();
      return;
    } finally {
      WorkspaceScope.endSwitch(transition);
      if (mounted) setState(() => _brainSwitching = false);
    }
    if (!mounted || _workspaceConflict) return;
    final section = _isWideViewport
        ? _currentNavId : (_mobileTab == 1 ? _mobileWorkspaceSegment : '');
    if (section == 'tasks') unawaited(_refreshSurface(_tasks));
    if (section == 'inbox') unawaited(_refreshSurface(_inbox));
    await _refresh(force: true);
  }
  int _mobileTab = 0;
  bool _foreground = true;
  bool _startWithProjects = false;
  int _workVisit = 0;
  String _mobileWorkspaceSegment = 'boards';
  final TextEditingController _mobileChatsSearch = TextEditingController();
  String _mobileChatsQuery = '';
  String _mobileChatsFilter = 'all';
  ({String botId, String groupId, String? threadId, String? initialTool, String? initialUrl})?
      _desktopChat;
  bool _desktopSidebarOpen = true;
  bool _compactSidebarExpanded = false;
  bool _creatingDesktopChat = false;
  final Stopwatch _chatRouteClock = Stopwatch()..start();
  (String, String, String?, String?, String?)? _recentChatRoute;
  int _chatRouteOpenedAt = -1000;
  bool _openingChatWindow = false;
  Timer? _warmupRetry;
  Timer? _coldRetryTimer;
  int _warmupAttempts = 0;
  int _coldRetries = 0;
  // Retry early refusals promptly, keeping the same total 7.5 s retry budget.
  static const _retryMs = [300, 700, 1500, 2000, 3000];

  List<Map<String, Object?>> get _bots => _maps(_snapshot['bots']);
  List<Map<String, Object?>> get _threads => _maps(_snapshot['threads']);
  List<String> get _navIds {
    final rows = MozeLayoutStore.shared.config.pages['navigation'] ?? const [];
    final ids = rows
        .where((row) => row['visible'] != false)
        .map((row) => '${row['id']}')
        .where(const {'home', 'inbox', 'tasks', 'boards', 'more'}.contains)
        .toList();
    if (!ids.contains('home')) ids.insert(0, 'home');
    return ids;
  }

  String get _currentNavId => _navIds[_selected.clamp(0, _navIds.length - 1)];

  StreamSubscription<Map<String, Object?>>? _virtualScreens;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    final window = widget.window;
    if (window != null) {
      _snapshot = {'running': window['running'], 'showToolCalls': window['showToolCalls']};
      _virtualScreens = _virtualScreenRequests.stream.listen(_onAgentScreen);
      if (const {'files','rooms','usage','search','boards-detail'}.contains(window['route'])) {
        unawaited(_refresh());
      }
      return;
    }
    _workspaceOwner = WorkspaceScope.acquire();
    _chatActivitySubscription =
        _chatEventHub.stream.listen(_onChatActivityFrame);
    _homeActivityPoll = Timer.periodic(const Duration(seconds: 1), (_) {
      _tickLiveHome();
    });
    _taskActivityPoll = Timer.periodic(const Duration(seconds: 15), (_) {
      if (!_foreground) return;
      final tasksVisible = _isWideViewport
          ? _currentNavId == 'tasks'
          : (_mobileTab == 1 && _mobileWorkspaceSegment == 'tasks');
      if (mounted && tasksVisible && !_tasks.loading) {
        unawaited(_refreshSurface(_tasks, showLoading: false));
      }
    });
    _virtualScreens = _virtualScreenRequests.stream.listen(_onAgentScreen);
    unawaited(_refresh());
    unawaited(_loadPairedComputers());
    _warmupRetry = Timer.periodic(const Duration(seconds: 10), (timer) {
      if (!mounted || ++_warmupAttempts > 6) {
        timer.cancel();
        _warmupRetry = null;
        return;
      }
      if (_error == null && _snapshot['running'] == true) {
        timer.cancel();
        _warmupRetry = null;
        return;
      }
      unawaited(_refresh());
    });
    unawaited(_applyLaunchRoute().whenComplete(() {
      _routeResolved = true;
      _revealHomeIfReady();
    }));
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _chatActivitySubscription?.cancel();
    _homeActivityPoll?.cancel();
    _taskActivityPoll?.cancel();
    _botFrameRefresh?.cancel();
    _virtualScreens?.cancel();
    _warmupRetry?.cancel();
    _coldRetryTimer?.cancel();
    final owner = _workspaceOwner;
    if (owner != null) WorkspaceScope.release(owner);
    _inlinePhone.dispose();
    _mobileChatsSearch.dispose();
    super.dispose();
  }

  /// The agent opened a page: if that chat is not on screen, open it with the
  /// Browser virtual screen already showing, so the page appears in the split
  /// window next to the conversation (never as a full-screen browser window).
  // While Android is in Workbench, a rotation must not dispose its list
  // beneath a pushed detail route. Other surfaces retain their layout rules.
  bool _usesHomeDesktop(double width) {
    // A phone can cross the desktop width threshold just by rotating.
    // Keep the same four mobile destinations unless the short side is
    // genuinely tablet-sized. macOS keeps its existing adaptive sidebar.
    if (defaultTargetPlatform == TargetPlatform.android &&
        (_mobileTab == 2 ||
            (MediaQuery.maybeSizeOf(context)?.shortestSide ?? width) < 600)) {
      return false;
    }
    return usesMozeDesktop(width);
  }

  bool get _isWideViewport =>
      mounted && _usesHomeDesktop(MediaQuery.sizeOf(context).width);

  void _onAgentScreen(Map<String, Object?> request) {
    final botId = '${request['botId'] ?? ''}';
    if (!mounted || botId.isEmpty) return;
    final threadId = request['threadId'] as String?;
    final active = FlutterChatPage.activeChat;
    final sameChat = active != null &&
        active.botId == botId &&
        (threadId == null ||
            active.threadId == null ||
            active.threadId == threadId);
    if (sameChat) return;
    final url = '${request['url'] ?? ''}';
    if (_isWideViewport) {
      setState(() {
        _activeComputerId = null;
        _desktopChat = (
          botId: botId,
          groupId: '',
          threadId: threadId,
          initialTool: 'browser',
          initialUrl: url,
        );
      });
      return;
    }
    unawaited(_showChatWindow(botId: botId, threadId: threadId, initialTool: 'browser', initialUrl: url));
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    final wasForeground = _foreground;
    _foreground = state == AppLifecycleState.resumed;
    if (_foreground && !wasForeground) _recentChatRoute = null;
    if (!_foreground) _phoneSharedIndex.clear();
    if (_foreground && widget.window == null) {
      unawaited(_refresh());
      unawaited(_loadPairedComputers());
      if (_currentNavId == 'inbox') unawaited(_refreshSurface(_inbox));
      if (_currentNavId == 'tasks') unawaited(_refreshSurface(_tasks));
    }
  }

  Future<void> _restorePreferredCore() async {
    final isMac = defaultTargetPlatform == TargetPlatform.macOS;
    if ((!isMac && defaultTargetPlatform != TargetPlatform.android) || _brainId != null ||
        _workspaceConflict || _brainSwitching || _manualWorkspaceRevision != 0) return;
    final epoch = WorkspaceScope.epoch;
    final manual = _manualWorkspaceRevision;
    bool current() => mounted && epoch == WorkspaceScope.epoch &&
        manual == _manualWorkspaceRevision &&
        _brainId == null && !_brainSwitching && !_workspaceConflict &&
        _desktopChat == null && _workspaceRoute.isCurrent;
    final core = await PrimaryCore.load();
    if (!current()) return;
    if (isMac) {
      if (core.hasPreference && core.mode != PrimaryMode.phoneFirst) return;
      final result = await _native.invokeMapMethod<String, Object?>('getPhoneAccessState');
      if (!current() || result?['tls'] != true) return;
      final phones = _maps(result?['pairedPhones']).where((phone) => phone['pending'] != true).toList();
      final targetId = core.peerId ?? (phones.length == 1 ? phones.first['id'] as String? : null);
      if (targetId != null && phones.where((phone) => phone['id'] == targetId).length == 1) {
        _selectSharedPhone(targetId);
      }
      return;
    }
    if (!core.hasPreference || core.mode != PrimaryMode.computerFirst) return;
    final checked = _maps(await _native.invokeListMethod<Object?>('getComputerConnections'));
    if (!current()) return;
    final route = core.resolve(isMac: false, peers: checked);
    if (route.canOpen && route.isRemote && route.peerId != null) {
      await _switchBrain(route.peerId, startup: true);
    }
  }

  bool _routeResolved = false;
  bool _revealed = false;

  void _revealHomeIfReady({bool direct = false}) {
    if (!mounted || _revealed || widget.onHomeReady == null) return;
    if (!direct && (!_routeResolved || _loading || _brainSwitching)) return;
    final request = _homeRequest;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted || _revealed) return;
      if (!direct && (request != _homeRequest || _loading || _brainSwitching)) return;
      _revealed = true;
      widget.onHomeReady?.call();
    });
    WidgetsBinding.instance.ensureVisualUpdate();
  }

  Future<void> _applyLaunchRoute() async {
    try {
      final launch =
          await _native.invokeMapMethod<String, Object?>('getLaunchTarget');
      if (!mounted) return;
      if (launch == null) {
        await _restorePreferredCore();
        return;
      }
      final surface = launch['surface'] as String?;
      final page = launch['page'] as String?;
      final settingsPage = launch['settingsPage'] as String?;
      final botId = launch['botId'] as String?;
      final groupId = launch['groupId'] as String?;
      final threadId = launch['threadId'] as String?;
      // A welcome dialog or notification must remain usable even offline.
      if (launch['showWelcome'] == true || launch['newBot'] == true ||
          [botId, groupId, surface, page, settingsPage].any((v) => v?.isNotEmpty == true)) {
        _revealHomeIfReady(direct: true);
      }
      if (botId != null && botId.isNotEmpty) {
        await _openChat(botId, threadId);
      } else if (groupId != null && groupId.isNotEmpty) {
        await _openGroup(groupId, threadId);
      } else if (surface == 'inbox' ||
          surface == 'routines' ||
          surface == 'tasks') {
        await _selectSurface(surface == 'tasks' ? 'routines' : surface!);
      } else if (surface != null && surface.isNotEmpty) {
        await _openRoute(surface);
      } else if (settingsPage != null && settingsPage.isNotEmpty) {
        await _openRoute(settingsPage);
      } else if (page == 'inbox' || page == 'routines' || page == 'tasks') {
        await _selectSurface(page == 'tasks' ? 'routines' : page!);
      } else if (page != null && page.isNotEmpty) {
        await _openRoute(page);
      } else if (launch['newBot'] == true) {
        await _createBot();
      } else if (launch['showWelcome'] == true) {
        await WidgetsBinding.instance.endOfFrame;
        if (!mounted || ModalRoute.of(context)?.isCurrent != true ||
            _manualWorkspaceRevision != 0) {
          return;
        }
        final action = await showDialog<WelcomeAction>(
          context: context,
          barrierDismissible: false,
          builder: (_) => const MozeWelcome(),
        );
        if (!mounted) return;
        try {
          await _native.invokeMethod<bool>('completeWelcome');
        } on PlatformException {
          // Local preference failure must not block the chosen destination.
        }
        if (!mounted) return;
        if (action == WelcomeAction.models) {
          await _openAiSettings();
        } else if (action == WelcomeAction.devices) {
          await _openRoute('devices-add');
        } else {
          await _restorePreferredCore();
        }
      } else {
        await _restorePreferredCore();
      }
    } catch (_) {}
  }

  Future<void> _refresh({bool force = false}) async {
    if (_brainSwitching || _workspaceConflict) return;
    final request = ++_homeRequest;
    final visit = WorkspaceScope.epoch;
    bool current() => mounted && request == _homeRequest && visit == WorkspaceScope.epoch;
    _coldRetryTimer?.cancel();
    _coldRetryTimer = null;
    if (_bots.isEmpty || force) {
      setState(() {
        _loading = true;
        _error = null;
      });
    }
    try {
      final value = await _native.invokeMapMethod<String, Object?>(
        'getHomeSnapshot',
        force ? const {'force': true} : null,
      );
      if (!current()) return;
      if (value == null && _brainId != null) {
        _blockWorkspace();
        return;
      }
      if (value != null && !_acceptWorkspace(value, home: true)) return;
      final bots = _maps(value?['bots']);
      final error = value?['error'] as String?;
      final running = value?['running'] == true;
      final awRaw = value?['activeWorkspace'];
      final isMacMode =
          (awRaw is Map && awRaw['mode'] == 'mac') || _brainId != null;
      if (isMacMode && bots.isEmpty && error != null) {
        _coldRetries = 0;
        _coldRetryTimer?.cancel();
        _coldRetryTimer = null;
        _warmupRetry?.cancel();
        _warmupRetry = null;
        setState(() {
          _loading = false;
          if (awRaw is Map && awRaw['mode'] == 'mac') {
            _brainId = awRaw['id']?.toString() ?? _brainId;
          }
          _error = error;
        });
        return;
      }
      if (!isMacMode && bots.isEmpty &&
          (!running || error != null || value?['loading'] == true) &&
          _coldRetries < _retryMs.length) {
        _coldRetries++;
        setState(() {
          _snapshot = value ?? _snapshot;
          _loading = true;
          _error = null;
        });
        _coldRetryTimer = Timer(Duration(milliseconds: _retryMs[_coldRetries - 1]), () {
          if (mounted) unawaited(_refresh());
        });
        return;
      }
      _coldRetries = 0;
      final homeSnapshot = Map<String, Object?>.from(value ?? const {});
      _reconcileHomeRunState(_maps(homeSnapshot['threads']));
      final liveThreads =
          _threadsWithLiveActivity(_maps(homeSnapshot['threads']));
      _homeLiveThreads
        ..clear()
        ..addAll(liveThreads
            .where((thread) => thread['busy'] == true)
            .map((thread) => '${thread['threadId'] ?? ''}'));
      _homeThinkingThreads.removeWhere((id) => !_homeLiveThreads.contains(id));
      homeSnapshot['threads'] = liveThreads;
      final aw = homeSnapshot['activeWorkspace'];
      final awId = aw is Map && aw['mode'] == 'mac' ? '${aw['id'] ?? ''}' : null;
      MozeSnapshotCache.shared.writeHome(awId, homeSnapshot);
      setState(() {
        _snapshot = homeSnapshot;
        _brainId = (awId == null || awId.isEmpty) ? null : awId;
        _loading = false;
        _error = error;
      });
      if (_error == null && _snapshot['running'] == true) {
        _warmupRetry?.cancel();
        _warmupRetry = null;
      }
    } on PlatformException catch (error) {
      if (!current()) return;
      if (_brainId != null) {
        _coldRetries = 0;
        _coldRetryTimer?.cancel();
        _coldRetryTimer = null;
        setState(() {
          _loading = false;
          _error = error.message ?? _text(context, 'Mac unavailable', 'Mac 暂不可用');
        });
        return;
      }
      if (_bots.isEmpty && _coldRetries < _retryMs.length) {
        _coldRetries++;
        setState(() {
          _loading = true;
          _error = null;
        });
        _coldRetryTimer = Timer(Duration(milliseconds: _retryMs[_coldRetries - 1]), () {
          if (mounted) unawaited(_refresh());
        });
        return;
      }
      setState(() {
        _loading = false;
        _error = error.message ?? 'Home could not be loaded.';
      });
    } finally {
      if (current()) _revealHomeIfReady();
    }
  }

  List<Map<String, Object?>> _threadsWithLiveActivity(
          List<Map<String, Object?>> threads) =>
      threads.map((thread) {
        final id = '${thread['threadId'] ?? ''}';
        final turn = _chatTurnsByThread[id];
        if (turn?.runStateKnown != true) return thread;
        return <String, Object?>{...thread, 'busy': turn!.busy};
      }).toList(growable: false);

  void _reconcileHomeRunState(List<Map<String, Object?>> threads) {
    for (final thread in threads) {
      final id = '${thread['threadId'] ?? ''}';
      final turn = _chatTurnsByThread[id];
      if (id.isNotEmpty &&
          turn?.runStateKnown == true &&
          turn!.busy &&
          thread['busy'] != true) {
        turn.finishFromSnapshot();
      }
    }
  }

  /// Coalesces the host's own bot frames into one home reload. The remote phone
  /// page creates a temporary conversation, so without this the Mac window
  /// would keep showing a stale list until the person switched pages.
  void _scheduleBotFrameRefresh() {
    _botFrameRefresh?.cancel();
    _botFrameRefresh = Timer(const Duration(milliseconds: 900), () {
      if (mounted) unawaited(_refresh());
    });
  }

  void _onChatActivityFrame(Map<String, Object?> frame) {    if (!mounted) return;
    if (frame['kind'] == 'connection' && frame['connected'] == true) {
      unawaited(_refreshHomeActivitySnapshot());
      return;
    }
    if (frame['kind'] == 'routine' || frame['kind'] == 'routine.run') {
      if (_currentNavId == 'tasks' && !_tasks.loading) {
        unawaited(_refreshSurface(_tasks, showLoading: false));
      }
      return;
    }
    if (defaultTargetPlatform == TargetPlatform.macOS &&
        (frame['kind'] == 'bot' ||
            frame['kind'] == 'bot.deleted' ||
            frame['kind'] == 'bots.order')) {
      // A paired phone can add or remove a conversation through the Companion.
      // The host's own event stream is how that change reaches this window, so
      // the home list stays truthful without copying any data to the phone.
      _scheduleBotFrameRefresh();
      return;
    }
    if (frame['kind'] != 'runtime') return;
    final event = frame['event'];
    if (event is! Map) return;
    final threadId = '${event['threadId'] ?? ''}';
    if (threadId.isEmpty) return;
    final turn = _chatTurnsByThread[threadId];
    if (turn == null || !turn.runStateKnown) return;
    final type = '${event['type'] ?? ''}';
    var thinkingBegan = false;
    if (turn.busy) {
      _homeLiveThreads.add(threadId);
      if (turn.phase == 'thinking') {
        thinkingBegan = !_homeThinkingThreads.contains(threadId);
        _homeThinkingThreads.add(threadId);
      } else {
        _homeThinkingThreads.remove(threadId);
      }
    } else {
      _homeLiveThreads.remove(threadId);
      _homeThinkingThreads.remove(threadId);
    }
    final shouldPublish = type == 'turn.started' ||
        type == 'turn.completed' ||
        type == 'session.exited' ||
        type == 'runtime.error' ||
        (type == 'content.delta' &&
            '${event['streamKind'] ?? ''}' == 'reasoning_text' &&
            thinkingBegan);
    if (!shouldPublish) return;
    setState(() {
      _snapshot = <String, Object?>{
        ..._snapshot,
        'threads': _threadsWithLiveActivity(_threads),
      };
    });
  }

  DateTime _lastActivitySyncAt = DateTime.fromMillisecondsSinceEpoch(0);

  void _tickLiveHome() {
    if (!mounted || !_foreground) return;
    final hasBusy = _homeLiveThreads.isNotEmpty ||
        _threads.any((thread) => thread['busy'] == true);
    if (!hasBusy) return;
    if (_homeThinkingThreads.isNotEmpty) {
      for (final id in _homeThinkingThreads) {
        _chatTurnsByThread[id]?.tickThinkingClock();
      }
      setState(() {});
    }
    final now = DateTime.now();
    if (now.difference(_lastActivitySyncAt) >= const Duration(seconds: 4)) {
      _lastActivitySyncAt = now;
      unawaited(_refreshHomeActivitySnapshot());
    }
  }

  Future<void> _refreshHomeActivitySnapshot() async {
    if (_activityRefreshInFlight || !mounted || _brainSwitching || _workspaceConflict) return;
    final visit = WorkspaceScope.epoch;
    final request = _homeRequest;
    _activityRefreshInFlight = true;
    try {
      final value =
          await _native.invokeMapMethod<String, Object?>('getHomeSnapshot');
      if (!mounted || value == null || visit != WorkspaceScope.epoch ||
          request != _homeRequest || !_acceptWorkspace(value)) {
        return;
      }
      final snapshot = Map<String, Object?>.from(value);
      final serverThreads = _maps(snapshot['threads']);
      _reconcileHomeRunState(serverThreads);
      final threads = _threadsWithLiveActivity(serverThreads);
      final nextLive = threads
          .where((thread) => thread['busy'] == true)
          .map((thread) => '${thread['threadId'] ?? ''}')
          .toSet();
      final changed = !_sameThreadSet(nextLive, _homeLiveThreads);
      _homeLiveThreads
        ..clear()
        ..addAll(nextLive);
      _homeThinkingThreads.removeWhere((id) => !_homeLiveThreads.contains(id));
      snapshot['threads'] = threads;
      if (changed) setState(() => _snapshot = snapshot);
    } on PlatformException {
      // Keep the last snapshot while the chat event stream reconnects.
    } finally {
      _activityRefreshInFlight = false;
    }
  }

  bool _sameThreadSet(Set<String> a, Set<String> b) =>
      a.length == b.length && a.containsAll(b);

  Future<void> _showChatWindow({String botId = '', String groupId = '', String? threadId,
      String? initialTool, String? initialUrl}) async {
    if (!mounted || _openingChatWindow || _brainSwitching || _workspaceConflict) return;
    final visit = WorkspaceScope.epoch;
    final request = (botId, groupId, threadId, initialTool, initialUrl);
    if (_recentChatRoute == request &&
        _chatRouteClock.elapsedMilliseconds - _chatRouteOpenedAt < 300) {
      return;
    }
    _openingChatWindow = true;
    try {
      final opened = await openAndroidWindow('chat', {'botId': botId, 'groupId': groupId,
        'threadId': threadId, 'initialTool': initialTool, 'initialUrl': initialUrl});
      if (!mounted || visit != WorkspaceScope.epoch || _workspaceConflict) return;
      if (opened) {
        // The native reply can arrive before its window receives input.
        // Only coalesce a rapid request for the exact same destination.
        _recentChatRoute = request;
        _chatRouteOpenedAt = _chatRouteClock.elapsedMilliseconds;
        return;
      }
      await Navigator.of(context).push<void>(MaterialPageRoute(builder: (_) =>
          FlutterChatPage(botId: botId, groupId: groupId, threadId: threadId,
            initialTool: initialTool, initialUrl: initialUrl)));
    } finally {
      _openingChatWindow = false;
    }
  }

  Future<void> _openChat(String botId, String? threadId) async {
    if (!mounted || botId.isEmpty) return;
    _inlinePhone.closeChat();
    if (_isWideViewport) {
      setState(() {
        _activeComputerId = null;
        _desktopChat = (
          botId: botId,
          groupId: '',
          threadId: threadId,
          initialTool: null,
          initialUrl: null,
        );
      });
      return;
    }
    await _showChatWindow(botId: botId, threadId: threadId);
    if (!mounted) return;
    unawaited(_refresh());
    final inboxVisible = _isWideViewport
        ? _currentNavId == 'inbox'
        : (_mobileTab == 1 && _mobileWorkspaceSegment == 'inbox');
    if (mounted && inboxVisible) unawaited(_refreshSurface(_inbox));
  }

  Future<void> _openGroup(String groupId, String? threadId) async {
    if (!mounted || groupId.isEmpty) return;
    _inlinePhone.closeChat();
    if (_isWideViewport) {
      setState(() {
        _activeComputerId = null;
        _desktopChat = (
          botId: '',
          groupId: groupId,
          threadId: threadId,
          initialTool: null,
          initialUrl: null,
        );
      });
      return;
    }
    await _showChatWindow(groupId: groupId, threadId: threadId);
    if (!mounted) return;
    unawaited(_refresh());
    final inboxVisible = _isWideViewport
        ? _currentNavId == 'inbox'
        : (_mobileTab == 1 && _mobileWorkspaceSegment == 'inbox');
    if (mounted && inboxVisible) unawaited(_refreshSurface(_inbox));
  }

  Future<void> _openBoardThread(String? botId, String threadId) async {
    if (!mounted || threadId.isEmpty || _brainSwitching || _workspaceConflict) return;
    final visit = WorkspaceScope.epoch;
    final thread = _threads
        .where((item) => '${item['threadId'] ?? ''}' == threadId)
        .firstOrNull;
    final targetBot =
        botId?.isNotEmpty == true ? botId! : '${thread?['botId'] ?? ''}';
    var groupId = '${thread?['groupId'] ?? ''}';
    if (targetBot.isEmpty && groupId.isEmpty) {
      try {
        final data = await _native.invokeMapMethod<String, Object?>(
            'getSurfaceSnapshot', {'surface': 'rooms'});
        final room = _maps(data?['rooms'])
            .where((item) => _maps(item['threads'])
                .any((row) => '${row['threadId'] ?? ''}' == threadId))
            .firstOrNull;
        groupId = '${room?['id'] ?? ''}';
      } on PlatformException {
        // Use the normal inbox fallback when room metadata is unavailable.
      }
    }
    if (!mounted || visit != WorkspaceScope.epoch || _workspaceConflict) return;
    if (targetBot.isNotEmpty) {
      await _openChat(targetBot, threadId);
    } else if (groupId.isNotEmpty) {
      await _openGroup(groupId, threadId);
    } else {
      await _openLegacyRoute('inbox');
    }
  }

  Future<void> _sendBoardPrompt(String threadId, String prompt) {
    final brain = _brainId;
    final visit = WorkspaceScope.epoch;
    return _sendHomeBoardPrompt(
      context: context,
      threadId: threadId,
      prompt: prompt,
      workspace: brain == null ? 'local' : 'mac:$brain',
      current: () => mounted && !_brainSwitching && !_workspaceConflict &&
          _brainId == brain && visit == WorkspaceScope.epoch,
      threads: _threads,
      bots: _bots,
    );
  }

  Future<void> _openConversation(Map<String, Object?> item) async {
    final groupId = '${item['groupId'] ?? ''}';
    if (groupId.isNotEmpty) {
      await _openGroup(groupId, item['threadId'] as String?);
    } else {
      await _openChat('${item['botId'] ?? ''}', item['threadId'] as String?);
    }
  }

  void _selectTab(int index, {bool userInitiated = false}) {
    if (_selected == index) return;
    if (userInitiated) unawaited(HapticFeedback.selectionClick());
    setState(() => _selected = index);
  }

  String get _layoutPageId => _currentNavId;

  bool _layoutVisible(String id) =>
      MozeLayoutStore.shared.config.pages[_layoutPageId]?.firstWhere(
          (row) => row['id'] == id,
          orElse: () => <String, Object?>{'visible': true})['visible'] !=
      false;

  Future<void> _editCurrentLayout() async {
    final previousRoute = _currentNavId;
    await Navigator.of(context).push<bool>(MaterialPageRoute(
      builder: (_) => MozeLayoutEditorPage(
        pageId: _layoutPageId,
        onSaved: () {
          if (mounted) setState(() {});
        },
      ),
    ));
    if (mounted) {
      setState(() => _selected =
          _navIds.indexOf(previousRoute).clamp(0, _navIds.length - 1));
    }
  }

  Future<void> _selectSurface(String route,
      {bool userInitiated = false}) async {
    _inlinePhone.closeChat();
    final page = route == 'inbox' ? _inbox : _tasks;
    final segment = route == 'inbox' ? 'inbox' : 'tasks';
    if (userInitiated) unawaited(HapticFeedback.selectionClick());
    setState(() {
      _activeComputerId = null;
      _desktopChat = null;
      _selected = _navIds
          .indexOf(page == _inbox ? 'inbox' : 'tasks')
          .clamp(0, _navIds.length - 1);
      _mobileTab = 1;
      _mobileWorkspaceSegment = segment;
    });
    if (page.snapshot.isEmpty && !page.loading) await _refreshSurface(page);
  }

  Future<void> _refreshSurface(_HomeSurfaceState page,
      {bool showLoading = true}) async {
    if (!mounted) return;
    if (_brainSwitching || _workspaceConflict) return;
    final visit = WorkspaceScope.epoch;
    final requestId = ++page.requestId;
    if (showLoading) {
      setState(() {
        page.loading = true;
        page.error = null;
      });
    }
    try {
      final result = await _native.invokeMapMethod<String, Object?>(
          'getSurfaceSnapshot', {'surface': page.route});
      if (!mounted || requestId != page.requestId || visit != WorkspaceScope.epoch) return;
      if (result != null && !_acceptWorkspace(result)) return;
      setState(() {
        if (result != null) page.snapshot = result;
        page.loading = false;
        page.error = result?['error'] as String?;
      });
    } on PlatformException catch (error) {
      if (!mounted || requestId != page.requestId || visit != WorkspaceScope.epoch) return;
      setState(() {
        page.loading = false;
        page.error = error.message ??
            _text(context, 'This page could not be loaded.', '暂时无法加载此页面。');
      });
    }
  }

  Map<String, Object?>? get _activeComputer {
    final target = _activeComputerId;
    if (target == null) return null;
    for (final computer in _pairedComputers) {
      if ('${computer['id'] ?? ''}' == target) return computer;
    }
    return null;
  }

  Future<void> _loadPairedComputers() async {
    if (defaultTargetPlatform != TargetPlatform.android) return;
    try {
      final revision = ++_connectionRequest;
      final rows =
          await _native.invokeListMethod<Object?>('getComputerConnections');
      if (!mounted || revision != _connectionRequest) return;
      final list = _maps(rows);
      setState(() {
        _pairedComputers = list;
        if (_activeComputerId != null &&
            !list.any((row) => '${row['id'] ?? ''}' == _activeComputerId)) {
          _activeComputerId = null;
        }
      });
    } catch (_) {
      // Paired computers stay empty in environments without Companion support.
    }
  }

  void _focusInlinePhoneChat() {
    if (!mounted) return;
    setState(() {
      _desktopChat = null;
      _activeComputerId = null;
    });
  }

  void _openInlinePhoneRail() {
    if (!mounted || _inlinePhone.deviceId == null) return;
    unawaited(showDialog<void>(context: context, builder: (sheet) => Dialog(
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 412, maxHeight: 500),
        child: SingleChildScrollView(
          padding: const EdgeInsets.all(16),
          child: MozeInlinePhoneSidebar(
            controller: _inlinePhone,
            onOpen: () {
              Navigator.of(sheet).pop();
              _focusInlinePhoneChat();
            },
            onManage: () {
              Navigator.of(sheet).pop();
              unawaited(_openRoute('paired-phone-workspace'));
            },
          ),
        ),
      ),
    )));
  }

  Future<void> _choosePrimaryCore() async {
    final isMac = defaultTargetPlatform == TargetPlatform.macOS;
    final chooserEpoch = WorkspaceScope.epoch;
    final manual = ++_manualWorkspaceRevision;
    bool currentChoice() => mounted && chooserEpoch == WorkspaceScope.epoch &&
        manual == _manualWorkspaceRevision;
    final current = await PrimaryCore.load();
    if (!currentChoice()) return;
    final peers = <String, String>{};
    final health = <String, PrimaryHealth>{};
    if (isMac) {
      try {
        final result = await _native.invokeMapMethod<String, Object?>('getPhoneAccessState');
        if (!mounted) return;
        final labels = <String, String>{};
        final duplicates = <String>{};
        for (final row in _maps(result?['pairedPhones'])) {
          final id = row['id'];
          if (row['pending'] == true || id is! String || !PrimaryCore.validPeerId(id)) continue;
          if (labels.containsKey(id)) duplicates.add(id);
          labels[id] = '${row['name'] ?? 'Phone'}';
        }
        for (final id in duplicates) {
          labels.remove(id);
        }
        peers.addAll(labels);
        // Credential existence is not presence. Each displayed phone gets a
        // fresh scoped relay check, independent of the saved primary device.
        final checked = await Future.wait(peers.keys.map(
          (id) async => MapEntry(id, await _probePhoneRelay(id)),
        ));
        if (!currentChoice()) return;
        health.addEntries(checked);
      } catch (_) {
        // An unavailable pairing list must never grant a remote route.
      }
    } else {
      await _loadPairedComputers();
      if (!mounted) return;
      for (final row in _pairedComputers) {
        final id = row['id'];
        if (id is String) {
          peers[id] = '${row['label'] ?? 'Mac'}';
          health[id] = PrimaryCore(mode: PrimaryMode.computerFirst, peerId: id)
              .resolve(isMac: false, peers: _pairedComputers).health;
        }
      }
    }
    if (!currentChoice()) return;
    final next = await showCoreModeChooser(context, value: current, isMac: isMac,
        peers: peers, peerHealth: health, onPair: () => unawaited(_openRoute('devices-add')),
        onReconnect: (id) async {
          if (!currentChoice() || !peers.containsKey(id)) return PrimaryHealth.unpaired;
          if (isMac) {
            final state = await _probePhoneRelay(id);
            return currentChoice() ? state : PrimaryHealth.offline;
          }
          try {
            final rows = _maps(await _native.invokeListMethod<Object?>('getComputerConnections')
                .timeout(const Duration(seconds: 5)));
            return currentChoice()
                ? PrimaryCore(mode: PrimaryMode.computerFirst, peerId: id)
                    .resolve(isMac: false, peers: rows).health
                : PrimaryHealth.offline;
          } catch (_) {
            return PrimaryHealth.offline;
          }
        });
    if (next == null || !currentChoice()) return;
    if (!await next.save()) {
      if (mounted) ScaffoldMessenger.of(context).showSnackBar(SnackBar(
        content: Text(_text(context, 'Could not save primary device', '主核设备保存失败')),
      ));
      return;
    }
    if (!currentChoice()) return;
    if (isMac) {
      final preferredPhone = next.mode == PrimaryMode.phoneFirst ? next.peerId : null;
      _selectSharedPhone(preferredPhone);
      return;
    }
    if (next.mode == PrimaryMode.phoneFirst) {
      await _switchBrain(null);
    } else {
      List<Map<String, Object?>> checked = const [];
      final visit = WorkspaceScope.epoch;
      try {
        checked = _maps(await _native.invokeListMethod<Object?>('getComputerConnections'));
      } catch (_) {
        // Never reuse a previous health result.
      }
      if (!currentChoice() || visit != WorkspaceScope.epoch) return;
      final route = next.resolve(isMac: false, peers: checked);
      if (route.canOpen && route.peerId != null) {
        await _switchBrain(route.peerId);
      } else {
        ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(_text(
          context, 'Saved. The selected Mac is unavailable.', '主核偏好已保存，所选 Mac 暂不可用。',
        ))));
      }
    }
  }

  Future<void> _sharePhoneWorkspace(Map<String, Object?> computer) async {
    final id = computer['id'];
    if (!mounted || id is! String || _brainId != null || _workspaceConflict) return;
    final visit = WorkspaceScope.epoch;
    String? ticket;
    try {
      final preview = await _native.invokeMapMethod<String, Object?>(
          'previewPhoneWorkspaceShare', {'id': id});
      ticket = preview?['ticket'] as String?;
      if (!mounted || visit != WorkspaceScope.epoch || ticket == null || preview?['macId'] != id) return;
      final rows = _maps(preview?['rows']);
      final send = await showDialog<bool>(context: context, builder: (ctx) => AlertDialog(
        title: Text(_text(ctx, 'Share phone workspace with ${preview?['macName'] ?? 'Mac'}',
            '分享到 ${preview?['macName'] ?? 'Mac'}')),
        content: SingleChildScrollView(child: Column(
          crossAxisAlignment: CrossAxisAlignment.start, mainAxisSize: MainAxisSize.min,
          children: [
            Text(_text(ctx, 'Shares these titles and activity indicators for up to 5 minutes.',
                '仅分享下列标题和活动状态，最长保留 5 分钟。')),
            if (preview?['truncated'] == true)
              Text(_text(ctx, 'Only the first 100 entries are shared.', '仅分享当前列表中的前 100 项。')),
            const SizedBox(height: 8),
            for (final row in rows) Text('• ${row['title'] ?? ''}'),
          ],
        )),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx, false),
              child: Text(_text(ctx, 'Cancel', '取消'))),
          FilledButton(onPressed: () => Navigator.pop(ctx, true),
              child: Text(_text(ctx, 'Share once', '分享一次'))),
        ],
      ));
      if (!mounted || send != true || visit != WorkspaceScope.epoch || _brainId != null) return;
      final response = await _native.invokeMapMethod<String, Object?>(
          'publishPhoneWorkspaceShare', {'id': id, 'ticket': ticket});
      if (mounted && visit == WorkspaceScope.epoch && response?['accepted'] == true) {
        ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(_text(
            context, 'Shared with selected Mac', '已分享至选定的 Mac'))));
      }
    } catch (_) {
      if (mounted && visit == WorkspaceScope.epoch) {
        ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(_text(
            context, 'Could not share with the selected Mac', '无法向选定的 Mac 分享'))));
      }
    } finally {
      if (ticket != null) {
        try { await _native.invokeMethod<bool>('cancelPhoneWorkspaceShare', {'ticket': ticket}); } catch (_) {}
      }
    }
  }

  Future<void> _openPhoneRelay(Map<String, Object?> computer) async {
    if (!mounted || _brainId != null || _workspaceConflict ||
        defaultTargetPlatform != TargetPlatform.android) return;
    await Navigator.of(context).push<void>(MaterialPageRoute(builder: (_) => PhoneRelayPage(
      computer: computer,
      onApprove: (macId, requestId, kind, _) async {
        final result = await _native.invokeMapMethod<String, Object?>('executePhoneRelay', {
          'id': macId, 'requestId': requestId, 'kind': kind,
        });
        if (result == null) throw StateError('Unconfirmed relay result');
        return result;
      },
    )));
  }

  Future<void> _openScopedPhoneAction(String action, {String? query}) async {
    if (!mounted || defaultTargetPlatform != TargetPlatform.macOS) return;
    await Navigator.of(context).push<void>(MaterialPageRoute(builder: (_) =>
      PairedPhoneWorkspace(initialDeviceId: _lastSharedPhoneId, initialAction: action,
        initialQuery: query, onIndexShared: _storeSharedPhoneIndex,
        onManageDevices: () => _openRoute('devices-add'),
        onSelectedDevice: _selectSharedPhone)));
  }

  Future<void> _openWorkspaceSwitcher() async {
    await _loadPairedComputers();
    if (!mounted) return;
    await showModalBottomSheet<void>(
      context: context,
      showDragHandle: true,
      builder: (sheetContext) {
        final scheme = Theme.of(sheetContext).colorScheme;
        return SafeArea(
          child: ListView(
            shrinkWrap: true,
            padding: const EdgeInsets.fromLTRB(16, 4, 16, 20),
            children: [
              Padding(
                padding: const EdgeInsets.only(bottom: 8),
                child: Text(
                  _text(sheetContext, 'Switch workspace', '切换工作区'),
                  style: Theme.of(sheetContext).textTheme.titleMedium,
                ),
              ),
              if(defaultTargetPlatform==TargetPlatform.macOS)
                ListTile(key:const ValueKey('desktop-workspace-phone'),
                  leading:const AppIcon(Icons.smartphone_outlined),
                  title:Text(_text(sheetContext,'Paired phone','已配对手机')),
                  onTap:(){Navigator.pop(sheetContext);unawaited(_openRoute('paired-phone-workspace'));}),
              ListTile(
                shape: AppShape.md,
                leading: const AppIcon(Icons.swap_horiz),
                title: Text(_text(sheetContext, 'Primary device', '主核设备')),
                onTap: () {
                  Navigator.pop(sheetContext);
                  unawaited(_choosePrimaryCore());
                },
              ),
              ListTile(
                shape: AppShape.md,
                selectedTileColor: scheme.surfaceContainerHighest,
                selected: _brainId == null,
                leading: const AppIcon(Icons.smartphone_outlined),
                title: Text(_text(sheetContext, 'This device', '本机工作区')),
                subtitle: Text(_text(sheetContext, 'Local bots, boards and inbox',
                    '本机机器人、画板与收件箱')),
                trailing: _brainId == null
                    ? AppIcon(Icons.check_circle, color: scheme.primary)
                    : null,
                onTap: () {
                  Navigator.pop(sheetContext);
                  unawaited(_switchBrain(null));
                },
              ),
              for (final computer in _pairedComputers)
                ListTile(
                  shape: AppShape.md,
                  selectedTileColor: scheme.surfaceContainerHighest,
                  selected: '${computer['id'] ?? ''}' == _brainId,
                  leading: AppIcon(
                    computer['online'] == true
                        ? Icons.laptop_mac
                        : Icons.computer_outlined,
                    color: computer['online'] == true
                        ? scheme.primary
                        : scheme.onSurfaceVariant,
                  ),
                  title: Text('${computer['label'] ?? 'Mac'}'),
                  subtitle: Text(
                    computer['online'] == true
                        ? _text(sheetContext, 'Switch to this workspace', '切换到这台电脑的工作区')
                        : _text(sheetContext, 'Offline · tap to inspect', '离线 · 点按检查'),
                  ),
                  trailing: '${computer['id'] ?? ''}' == _brainId
                      ? AppIcon(Icons.check_circle, color: scheme.primary)
                      : Container(
                          width: 8,
                          height: 8,
                          decoration: BoxDecoration(
                            shape: BoxShape.circle,
                            color: computer['online'] == true
                                ? scheme.primary
                                : scheme.outline,
                          ),
                        ),
                  onTap: () {
                    Navigator.pop(sheetContext);
                    if (computer['online'] != true) {
                      unawaited(Navigator.of(context).push<void>(MaterialPageRoute(
                        builder: (_) => ComputerWorkspacePage(computer: computer))));
                      return;
                    }
                    unawaited(_switchBrain('${computer['id'] ?? ''}'));
                  },
                ),
              if (_brainId == null && !_workspaceConflict)
                for (final mac in _pairedComputers.where((row) => row['online'] == true))
                  ListTile(
                    key: ValueKey('open-phone-relay-${mac['id']}'),
                    shape: AppShape.md,
                    leading: const AppIcon(Icons.phonelink),
                    title: Text(_text(sheetContext, 'Allow live phone workspace', '联机使用手机工作区')),
                    subtitle: Text(_text(sheetContext, 'Connect to ${mac['label'] ?? 'Mac'}',
                        '连接到 ${mac['label'] ?? 'Mac'}')),
                    onTap: () {
                      Navigator.pop(sheetContext);
                      unawaited(_openPhoneRelay(mac));
                    },
                  ),
              if (_brainId == null && !_workspaceConflict)
                for (final mac in _pairedComputers.where((row) => row['online'] == true))
                  ListTile(
                    shape: AppShape.md,
                    leading: const AppIcon(Icons.ios_share),
                    title: Text(_text(sheetContext, 'Share phone workspace', '分享手机工作区')),
                    subtitle: Text(_text(sheetContext, 'To ${mac['label'] ?? 'Mac'}', '接收设备：${mac['label'] ?? 'Mac'}')),
                    onTap: () {
                      Navigator.pop(sheetContext);
                      unawaited(_sharePhoneWorkspace(mac));
                    },
                  ),
              const Divider(height: 20),
              ListTile(
                shape: AppShape.md,
                selectedTileColor: scheme.surfaceContainerHighest,
                leading: const AppIcon(Icons.add_link),
                title: Text(
                    _text(sheetContext, 'Connect or manage computers', '连接或管理电脑')),
                trailing: const AppIcon(Icons.chevron_right),
                onTap: () async {
                  Navigator.pop(sheetContext);
                  await _openRoute('devices-add');
                },
              ),
            ],
          ),
        );
      },
    );
  }

  Future<void> _newBrief(_WorkRow template) async {
    if (_tasks.snapshot.isEmpty) await _refreshSurface(_tasks);
    if (mounted) await _editRoutine(template);
  }

  Future<void> _workCenter({bool projects = false}) async {
    if (!_isWideViewport) {
      setState(() { _mobileTab = 2; _startWithProjects = projects; _workVisit++; });
      return;
    }
    await Navigator.of(context).push<void>(MaterialPageRoute(builder: (ctx) =>
      Scaffold(appBar: AppBar(title: Text(_text(context,'Activity','任务中心'))),
        body: Center(child: ConstrainedBox(
          constraints: BoxConstraints(maxWidth:
            defaultTargetPlatform == TargetPlatform.macOS ? 1320 : 820),
          child: WorkbenchPage(active:true, initialProject: projects, onTemplate:_newBrief,
            onChat:(bot,id) async { Navigator.pop(ctx); await _openChat(bot,id); },
            onRoute:(route) async { Navigator.pop(ctx); await _openRoute(route); }))))));
  }

  Widget _workSummary() {
    final busy = _threads.where((item) => item['busy'] == true).length;
    final recent = _threads.where((item) => item['routineRunId'] == null).firstOrNull;
    final scheme = Theme.of(context).colorScheme;
    final task = TextButton.icon(
      key: const ValueKey('open-work-center'),
      onPressed: () => _workCenter(),
      icon: const AppIcon(Icons.pending_actions_outlined, size: 18),
      label: Text(busy > 0
          ? _text(context, 'Active · $busy', '活跃任务 · $busy')
          : _text(context, 'Task center', '任务中心')),
    );
    final projects = TextButton.icon(
      key: const ValueKey('open-projects'),
      onPressed: () => _workCenter(projects: true),
      icon: const AppIcon(Icons.folder_outlined, size: 18),
      label: Text(_text(context, 'Projects', '项目')),
    );
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 8),
      child: Material(
        color: SurfaceLevel.card.colorOf(scheme),
        shape: AppShape.lg,
        clipBehavior: Clip.antiAlias,
        child: Column(children: [
          if (recent != null)
            ListTile(
              dense: true,
              leading: AppIcon(Icons.history_rounded, color: scheme.primary),
              title: Text(
                _text(context, 'Continue', '继续上次工作'),
                style: Theme.of(context).textTheme.labelMedium,
              ),
              subtitle: Text(
                _localizeThreadTitle(context, recent['title']),
                maxLines: 2,
                overflow: TextOverflow.ellipsis,
                style: Theme.of(context).textTheme.titleSmall,
              ),
              trailing: const AppIcon(Icons.chevron_right),
              onTap: () => _openConversation(recent),
            ),
          LayoutBuilder(builder: (context, bounds) {
            final stacked = bounds.maxWidth < 390 &&
                MediaQuery.textScalerOf(context).scale(14) > 22;
            return stacked
                ? Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [task, projects],
                  )
                : Row(children: [
                    Expanded(child: task),
                    Expanded(child: projects),
                  ]);
          }),
        ]),
      ),
    );
  }

  Future<void> _openRoute(String route) async {
    if (route == 'primary-core') {
      await _choosePrimaryCore();
      return;
    }

    if (route == 'inbox' || route == 'routines' || route == 'tasks') {
      await _selectSurface(route == 'tasks' ? 'routines' : route);
      return;
    }
    if (route == 'home') {
      _inlinePhone.closeChat();
      setState(() {
        _activeComputerId = null;
        _desktopChat = null;
        _mobileTab = 0;
        _selected = _navIds.indexOf('home').clamp(0, _navIds.length - 1);
      });
      return;
    }
    if (route == 'boards') {
      _inlinePhone.closeChat();
      setState(() {
        _activeComputerId = null;
        _desktopChat = null;
        _mobileTab = 1;
        _mobileWorkspaceSegment = 'boards';
        _selected = _navIds.indexOf('boards').clamp(0, _navIds.length - 1);
      });
      return;
    }
    if (route == 'usage-settings') {
      await _openRoute('usage');
      return;
    }
    if (route == 'provider-signin') {
      await _openAiSettings();
      return;
    }
    if (route == 'more') {
      _inlinePhone.closeChat();
      setState(() {
        _activeComputerId = null;
        _desktopChat = null;
        _mobileTab = 3;
        _selected = _navIds.indexOf('more').clamp(0, _navIds.length - 1);
      });
      return;
    }
    final page = _windowPage(route, const {});
    if (page == null) return _openNativeRoute(route);
    // Keep the interactive shell in the home engine. Closing Settings or the
    // terminal route now leaves the PTY owner alive instead of destroying a
    // dedicated Android Activity when returning to Home.
    if (route == 'settings' || route == 'terminal-cli' || route == 'assistant-compute') {
      await Navigator.of(context).push<void>(MaterialPageRoute(builder: (_) => page));
      return;
    }
    if (!await openAndroidWindow(route, {
      'running': _snapshot['running'] == true,
      'showToolCalls': _snapshot['showToolCalls'] == true,
    }) && mounted) {
      await Navigator.of(context).push<void>(MaterialPageRoute(builder: (_) => page));
    }
    if (mounted && (route == 'devices' || route == 'devices-add')) {
      unawaited(_loadPairedComputers());
    }
  }

  Widget? _windowPage(String route, Map<String, Object?> args) {
    switch (route) {
      case 'assistant-compute':
        return AssistantComputeRoutePage(onManageDevices: () => _openRoute('devices-add'));
      case 'paired-phone-workspace':
        return PairedPhoneWorkspace(onManageDevices: () => _openRoute('devices-add'),
          initialDeviceId: _lastSharedPhoneId, onIndexShared: _storeSharedPhoneIndex,
          onSelectedDevice: _selectSharedPhone);
      case 'chat':
        return FlutterChatPage(botId: args['botId'] as String? ?? '',
          groupId: args['groupId'] as String? ?? '', threadId: args['threadId'] as String?,
          initialTool: args['initialTool'] as String?, initialUrl: args['initialUrl'] as String?);
      case 'mac-thread':
        return RemoteMacThreadPage(computer: Map<String,Object?>.from(args['computer'] as Map),
          botId: args['botId'] as String, botName: args['botName'] as String,
          threadId: args['threadId'] as String, title: args['title'] as String,
          renderMarkdown: (text) => ChatMarkdown(data: text));
      case 'mac-workspace':
        return ComputerWorkspacePage(computer: Map<String,Object?>.from(args['computer'] as Map),
          renderMarkdown: (text) => ChatMarkdown(data: text));
      case 'remote':
        return MozeProtectedRemote(child:
            RemoteDesktopPage(computer: Map<String,Object?>.from(args['computer'] as Map),
                onOpenDevices: () => _openRoute('devices')));
      case 'usage-traces': return const UsageTracesPage();
      case 'vault-managers': case 'vault': case 'credentials': return const VaultSettingsPage();
      case 'transfer': case 'transfer-move': return const WorkspaceTransferPage();
      case 'rooms': case 'files': case 'usage':
        return FlutterDataPage(surface: route, bots: _bots, onOpenChat: _openChat);
      case 'search': return SearchPage(bots: _bots, threads: _threads,
          onOpenChat: _openChat,
          phoneId: _inlinePhone.grantId != null ? _inlinePhone.deviceId : null,
          phoneGrant: () => mounted ? _inlinePhone.grantId : null,
          openPhoneResult: (item) {
            if (!mounted || !_inlinePhone.openSearchResult(item)) return false;
            setState(() {
              _desktopChat = null;
              _activeComputerId = null;
            });
            return true;
          });
      case 'vps-sites': return const VpsSitesPage();
      case 'terminal-cli': return const TerminalCliPage();
      case 'local-llm':
        return LocalLlmPage(onOpenBotChat: (botId) async {
          if (mounted && Navigator.of(context).canPop()) {
            Navigator.of(context).pop();
          }
          await _openChat(botId, null);
        });
      case 'devices-add': return DeviceAddPage(
          onOpenRoute: _openRoute,
          onPhoneRegistryChanged: () async {
            if (defaultTargetPlatform == TargetPlatform.macOS) {
              await _inlinePhone.refresh();
            } else {
              await _loadPairedComputers();
            }
          });
      case 'devices': return DeviceSettingsPage(onOpenNativeRoute: _openNativeRoute,
          onOpenProvider: (id) => _openAiSettings(providerId: id));
      case 'ai': return AiSettingsPage(initialProviderId: args['providerId'] as String?);
      case 'help': case 'about': return const HelpAboutPage();
      case 'account': case 'plan': case 'account-plan':
        return WorkspaceAccountPage(showPlan: route != 'account', onOpenRoute: _openRoute);
      case 'features': return const FeaturesSettingsPage();
      case 'advanced': return const AdvancedSettingsPage();
      case 'appearance':
        return AppearancePage(mode: widget.appearanceMode, onChanged: widget.onThemeChanged);
      case 'boards-detail':
        return MozeBoardsPage(boardId: args['boardId'] as String?,
          renderMarkdown: (text) => ChatMarkdown(data: text),
          renderInteractive: _boardInteractivePreview,
          onOpenThread: _openBoardThread, onSendPrompt: _sendBoardPrompt);
      case 'settings':
      return SettingsHubPage(
          appearanceMode: widget.appearanceMode,
          running: _snapshot['running'] == true,
          language: widget.language,
          onLanguageChanged: widget.onLanguageChanged,
          showToolCalls: _snapshot['showToolCalls'] == true,
          onShowToolCallsChanged: (enabled) {},
          onPersistShowToolCalls: (enabled) async {
            final workspace = _brainId;
            final visit = WorkspaceScope.epoch;
            try {
              final saved = await _native.invokeMethod<Object?>(
                  'setShowToolCalls', {'enabled': enabled});
              final actual = _confirmedToolCalls(saved);
              if (!mounted ||
                  _brainSwitching ||
                  visit != WorkspaceScope.epoch || _brainId != workspace ||
                  actual != enabled) {
                return false;
              }
              setState(
                  () => _snapshot = {..._snapshot, 'showToolCalls': enabled});
              return true;
            } catch (_) {
              return false;
            }
          },
          onOpenNativeRoute: (route) => [
            'primary-core',
            'assistant-compute',
            'usage',
            'files',
            'vps-sites',
            'terminal-cli',
            'local-llm',
            'rooms',
            'devices',
            'devices-add',
            'ai',
            'vault',
            'help',
            'about',
            'features',
            'advanced',
            'account',
            'plan',
            'account-plan',
            'transfer',
            'transfer-move',
            'usage-traces',
            'usage-settings',
            'provider-signin',
            'vault-managers',
            'app-permissions',
            'all-files-access'
          ].contains(route)
              ? _openRoute(route)
              : _openLegacyRoute(route),
          onOpenAppearance: () => _openRoute('appearance'),
          onBotsChanged: _refresh,
        );
      default: return null;
    }
  }

  Future<void> _openPinnedBoard(String boardId) async {
    if (boardId.isEmpty || !mounted) return;
    final args = {'boardId': boardId};
    if (await openAndroidWindow('boards-detail', args) || !mounted) return;
    await Navigator.of(context).push<void>(MaterialPageRoute(
      builder: (_) => _windowPage('boards-detail', args)!));
  }

  Future<void> _openAiSettings({String? providerId}) async {
    if (await openAndroidWindow('ai', {'providerId': providerId}) || !mounted) return;
    await Navigator.of(context).push<void>(MaterialPageRoute(
      builder: (_) => AiSettingsPage(initialProviderId: providerId)));
  }

  Future<void> _openNativeRoute(String route) async {
    try {
      await _native.invokeMethod<void>('openRoute', {'route': route});
      unawaited(_refresh());
    } on PlatformException catch (error) {
      _notice(error.message ??
          _text(context, 'That page could not be opened.', '无法打开此页面。'));
    }
  }

  /// A settings row this Flutter shell does not have yet. Ask before handing
  /// the person to the older native page, so no tap ever changes the app's
  /// look without their consent; system-level intents keep using
  /// [_openNativeRoute] directly.
  Future<void> _openLegacyRoute(String route) async {
    final legacy = await showDialog<bool>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: Text(
            _text(dialogContext, 'Not in this view yet', '这个页面还没有 Flutter 版本')),
        content: Text(_text(
            dialogContext,
            'This setting still opens the older native page. Continue?',
            '这个设置目前仍会打开旧版原生页面，要继续吗？')),
        actions: [
          TextButton(
              onPressed: () => Navigator.pop(dialogContext, false),
              child: Text(_text(dialogContext, 'Cancel', '取消'))),
          FilledButton(
              onPressed: () => Navigator.pop(dialogContext, true),
              child: Text(_text(dialogContext, 'Open legacy page', '打开旧版页面'))),
        ],
      ),
    );
    if (legacy == true) await _openNativeRoute(route);
  }

  Future<void> _createBot() async {
    final controller = TextEditingController();
    final name = await showDialog<String>(
      context: context,
      builder: (context) => AlertDialog(
        title: Text(_text(context, 'New bot', '新建机器人')),
        content: TextField(
          controller: controller,
          autofocus: true,
          textCapitalization: TextCapitalization.sentences,
          decoration: InputDecoration(
            labelText: _text(context, 'Name', '名称'),
            hintText: _text(context, 'e.g. Research assistant', '例如：研究助理'),
            border: OutlineInputBorder(),
          ),
          onSubmitted: (value) => Navigator.pop(context, value.trim()),
        ),
        actions: [
          ElasticPress(
              child: TextButton(
                  onPressed: () => Navigator.pop(context),
                  child: Text(_text(context, 'Cancel', '取消')))),
          ElasticPress(
              child: FilledButton(
                  onPressed: () =>
                      Navigator.pop(context, controller.text.trim()),
                  child: Text(_text(context, 'Create', '创建')))),
        ],
      ),
    );
    _disposeControllersSoon([controller]);
    if (name == null || name.isEmpty || !mounted) return;
    setState(() => _newBotBusy = true);
    try {
      final id =
          await _native.invokeMethod<String>('createBot', {'name': name});
      await _refresh();
      if (id != null && id.isNotEmpty) {
        if (mounted) {
          final created = _bots.firstWhere(
            (bot) => '${bot['id'] ?? ''}' == id,
            orElse: () => <String, Object?>{'id': id, 'name': name},
          );
          ScaffoldMessenger.of(context).showSnackBar(SnackBar(
            content: Text(_text(context, 'Bot created.', '机器人已创建。')),
            action: SnackBarAction(
              label: _text(context, 'Edit', '编辑'),
              onPressed: () => unawaited(_openBotEdit(id, created)),
            ),
          ));
        }
        await _openChat(id, null);
      }
    } on PlatformException catch (error) {
      _notice(error.message ??
          _text(context, 'Bot could not be created.', '机器人创建失败。'));
    } finally {
      if (mounted) setState(() => _newBotBusy = false);
    }
  }

  Future<void> _editRoutine([Map<String, Object?>? routine]) async {
    final payload = await Navigator.of(context).push<Map<String, Object?>>(
      MaterialPageRoute(
          builder: (_) => RoutineEditorPage(
              bots: _bots,
              routine: routine,
              timeZone: '${_tasks.snapshot['deviceTimeZone'] ?? 'UTC'}')),
    );
    if (payload == null || !mounted) return;
    try {
      await _native.invokeMethod<void>('saveRoutine', {
        if (routine?['id'] != null) 'id': routine!['id'],
        'payload': payload,
      });
      await _refreshSurface(_tasks);
    } on PlatformException catch (error) {
      _notice(error.message ?? 'Task could not be saved.');
    }
  }

  Future<void> _newDesktopChat() async {
    if (!mounted || _creatingDesktopChat || _brainSwitching) return;
    final origin = _desktopChat;
    final visit = WorkspaceScope.epoch;
    final workspace = _brainId;
    final selected = _currentNavId;
    final computer = _activeComputerId;
    final groupId = origin?.groupId ?? '';
    var botId = origin?.botId ?? '';
    if (botId.isEmpty && groupId.isEmpty) {
      final bots = _bots.where((bot) => '${bot['id'] ?? ''}'.isNotEmpty).toList();
      if (bots.isEmpty) {
        _notice(_text(context, 'Create an assistant before starting a chat.', '请先新建助手，再开始对话。'));
        return;
      }
      if (bots.length == 1) {
        botId = '${bots.single['id']}';
      } else {
        final chosen = await showDialog<String>(
          context: context,
          builder: (context) => SimpleDialog(
            title: Text(_text(context, 'Choose an assistant', '选择助手')),
            children: [
              for (final bot in bots)
                SimpleDialogOption(
                  onPressed: () => Navigator.pop(context, '${bot['id']}'),
                  child: Text('${bot['name'] ?? bot['id']}'),
                ),
            ],
          ),
        );
        if (!mounted || chosen == null || visit != WorkspaceScope.epoch || workspace != _brainId) return;
        botId = chosen;
      }
    }
    if (!mounted || _creatingDesktopChat || _brainSwitching) return;
    setState(() => _creatingDesktopChat = true);
    try {
      final result = await _native.invokeMethod<Object?>('createChatThread',
          {'botId': botId, 'groupId': groupId});
      if (!mounted || visit != WorkspaceScope.epoch || workspace != _brainId || _brainSwitching) return;
      final thread = mozeCreatedThreadId(result);
      if (thread == null) {
        _notice(_text(context, 'No conversation ID was returned.', '创建结果缺少对话编号。'));
        return;
      }
      if (origin == _desktopChat && selected == _currentNavId && computer == _activeComputerId) {
        if (groupId.isNotEmpty) {
          await _openGroup(groupId, thread);
        } else {
          await _openChat(botId, thread);
        }
      }
      if (mounted) unawaited(_refresh());
    } on PlatformException catch (e) {
      if (mounted) _notice(e.message ?? _text(context, 'Could not start a chat.', '无法新建对话。'));
    } finally {
      if (mounted) setState(() => _creatingDesktopChat = false);
    }
  }

  final _workspaceRoute = MozeWorkspaceRouteGuard();
  Future<PrimaryHealth> _probePhoneRelay(String peer) async {
    if (!mounted || defaultTargetPlatform != TargetPlatform.macOS ||
        !_foreground || !PrimaryCore.validPeerId(peer)) return PrimaryHealth.offline;
    try {
      final state = await _native.invokeMapMethod<String, Object?>(
          'getPhoneRelayState', {'id': peer})
          .timeout(const Duration(milliseconds: 650));
      if (!mounted || !_foreground) return PrimaryHealth.offline;
      return primaryPhoneRelayHealth(peer, state);
    } catch (_) {
      return PrimaryHealth.offline;
    }
  }

  Future<bool> _phoneRelayAlive(String peer) async =>
      await _probePhoneRelay(peer) == PrimaryHealth.connected;

  bool _paletteOpen = false;

  Future<void> _openCommandPalette() async {
    if (!mounted || _paletteOpen || !_workspaceRoute.isCurrent) return;
    _paletteOpen = true;
    try {
    final paletteEpoch = WorkspaceScope.epoch;
    final selectedPhone = _lastSharedPhoneId;
    // These independent checks used to add their waits together on Cmd+K.
    // Still use live authorization, never cached permissions, for each source.
    final (phoneSnapshot, relayAlive) = await (
      defaultTargetPlatform == TargetPlatform.macOS && selectedPhone != null
          ? readPairedPhoneSnapshot(selectedPhone).timeout(
              const Duration(milliseconds: 450), onTimeout: () => null)
          : Future<PairedPhoneSnapshot?>.value(),
      selectedPhone != null && _phoneSharedIndex.isNotEmpty
          ? _phoneRelayAlive(selectedPhone)
          : Future<bool>.value(false),
    ).wait;
    final indexed = relayAlive ? Map.of(_phoneSharedIndex)
        : const <String, ({List<String> titles, DateTime expiresAt})>{};
    if (!mounted || !_workspaceRoute.isCurrent || !_foreground ||
        paletteEpoch != WorkspaceScope.epoch || selectedPhone != _lastSharedPhoneId) return;
    final entries = <MozeCommandEntry>[
      MozeCommandEntry(
        title: _text(context, 'Primary device', '主核设备'),
        subtitle: _text(context, 'Choose phone or computer', '选择手机或电脑为主核'),
        icon: Icons.swap_horiz,
        onSelect: () => unawaited(_choosePrimaryCore()),
      ),
      if (defaultTargetPlatform == TargetPlatform.macOS) ...[
        for (final action in const [
          ('files', 'Phone files', '手机文件', Icons.folder_outlined),
          ('tasks', 'Phone tasks', '手机任务', Icons.task_alt),
          ('terminal', 'Phone terminal', '手机终端', Icons.terminal),
          ('clipboard', 'Phone clipboard', '手机剪贴板', Icons.content_paste),
          ('notices', 'Phone notifications', '手机通知与审批', Icons.notifications_none),
        ])
          MozeCommandEntry(
            title: _text(context, action.$2, action.$3),
            fromPhone: true,
            subtitle: _text(context, 'Open scoped phone workspace', '打开已选手机的工作区'),
            icon: action.$4,
            onSelect: () => unawaited(_openScopedPhoneAction(action.$1)),
          ),
        MozeCommandEntry(
          title: _text(context, 'Phone workspace', '手机工作区'),
          fromPhone: true,
          subtitle: _text(context, 'Open explicitly shared phone activity', '查看已授权分享的手机动态'),
          icon: Icons.phone_android,
          onSelect: () => unawaited(_openRoute('paired-phone-workspace')),
        ),
        MozeCommandEntry(
          title: _text(context, 'Toggle compact window', '切换伴随小窗'),
          subtitle: '⇧⌘M',
          icon: Icons.picture_in_picture_alt_outlined,
          onSelect: () async {
            try {
              await const MethodChannel('app.moze.macos/window')
                  .invokeMethod<Object?>('toggleCompact');
            } catch (_) {
              if (mounted) ScaffoldMessenger.of(context).showSnackBar(SnackBar(
                content: Text(_text(context, 'Compact window unavailable', '伴随小窗暂不可用')),
              ));
            }
          },
        ),
      ],
      MozeCommandEntry(
        title: _text(context, 'New chat', '新建对话'),
        subtitle: _text(context, 'Start a conversation · ⌘N', '与已有助手对话 · ⌘N'),
        icon: Icons.add_comment_outlined,
        onSelect: () => unawaited(_newDesktopChat()),
      ),
      MozeCommandEntry(
        title: _text(context, 'New assistant', '新建助手'),
        subtitle: _text(context, 'Create an assistant · ⇧⌘N', '创建独立助手 · ⇧⌘N'),
        icon: Icons.person_add_alt_1_outlined,
        onSelect: () => unawaited(_createBot()),
      ),
      MozeCommandEntry(
        title: _text(context, 'Task center', '任务中心'),
        subtitle: _text(context, 'Activity, projects and notes', '执行记录、项目和记忆'),
        icon: Icons.task_alt, onSelect: () => unawaited(_workCenter())),
      MozeCommandEntry(
        title: _text(context, 'Boards', '成果画板'),
        subtitle: _text(context, 'Open live notes and artifacts', '查看实时画板与成果'),
        icon: Icons.dashboard_customize_outlined,
        onSelect: () => unawaited(_openRoute('boards')),
      ),
      MozeCommandEntry(
        title: _text(context, 'Files', '文件'),
        subtitle: _text(context, 'Browse workspace documents', '浏览工作区文件'),
        icon: Icons.folder_outlined,
        onSelect: () => unawaited(_openRoute('files')),
      ),
      MozeCommandEntry(
        title: _text(context, 'Tasks & routines', '任务与自动化'),
        subtitle: _text(context, 'Scheduled automations', '定时任务与自动化'),
        icon: Icons.schedule_outlined,
        onSelect: () => unawaited(_openRoute('tasks')),
      ),
      MozeCommandEntry(
        title: _text(context, 'Inbox', '收件箱'),
        subtitle: _text(context, 'Needs attention', '待处理通知与消息'),
        icon: Icons.inbox_outlined,
        onSelect: () => unawaited(_openRoute('inbox')),
      ),
      MozeCommandEntry(
        title: _text(context, 'VPS Web Hosting', 'VPS 网站托管'),
        subtitle: _text(context, 'Manage sites and view logs', '管理网站和查看日志'),
        icon: Icons.public_outlined,
        onSelect: () => unawaited(_openRoute('vps-sites')),
      ),
      MozeCommandEntry(
        title: _text(context, 'Local Model & Humanizer', '本地模型 · 说人话助手'),
        subtitle: _text(context, 'Run GGUF offline or rewrite AI replies',
            '本地微调模型聊天 / 一键把回复说成人话'),
        icon: Icons.auto_awesome_outlined,
        onSelect: () => unawaited(_openRoute('local-llm')),
      ),
      MozeCommandEntry(
        title: _text(context, 'Devices & Pairing', '设备与配对'),
        subtitle: _text(context, 'Connect phone and Mac over TLS', '连接手机与 Mac / 查看配对二维码'),
        icon: Icons.devices_outlined,
        onSelect: () => unawaited(_openRoute('devices-add')),
      ),
      MozeCommandEntry(
        title: _text(context, 'Settings', '设置'),
        subtitle: _text(context, 'Models, Intelligence UI and appearance', '模型、Intelligence UI 与外观设置'),
        icon: Icons.settings_outlined,
        onSelect: () => unawaited(_openRoute('settings')),
      ),
      for (final section in indexed.entries)
        if (section.value.expiresAt.isAfter(DateTime.now()))
          for (final name in section.value.titles)
            MozeCommandEntry(
              title: name,
              subtitle: section.key == 'files'
                  ? _text(context, 'Phone file · shared index', '手机文件 · 已分享索引')
                  : _text(context, 'Phone task · shared index', '手机任务 · 已分享索引'),
              icon: section.key == 'files' ? Icons.insert_drive_file_outlined : Icons.task_alt,
              expiresAt: section.value.expiresAt,
              onSelect: () {
                if (selectedPhone != _lastSharedPhoneId ||
                    !section.value.expiresAt.isAfter(DateTime.now())) return;
                unawaited(_openScopedPhoneAction(section.key, query: name));
              },
            ),
      if (phoneSnapshot != null)
        for (final row in phoneSnapshot.rows)
          MozeCommandEntry(
            title: row.title,
            subtitle: _text(context, 'Shared phone workspace', '手机工作区 · 临时分享'),
            icon: row.kind == 'thread' ? Icons.chat_bubble_outline : Icons.smart_toy_outlined,
            expiresAt: phoneSnapshot.expiresAt,
            onSelect: () {
              if (!mounted || _lastSharedPhoneId != row.deviceId ||
                  !phoneSnapshot.expiresAt.isAfter(DateTime.now())) return;
              if (_inlinePhone.openRow(row)) {
                setState(() {
                  _activeComputerId = null;
                  _desktopChat = null;
                });
                return;
              }
              unawaited(Navigator.of(context).push<void>(MaterialPageRoute(builder: (_) =>
                PairedPhoneWorkspace(initialDeviceId: row.deviceId, initialRow: row,
                  onManageDevices: () => _openRoute('devices-add'),
                  onIndexShared: _storeSharedPhoneIndex,
                  onSelectedDevice: _selectSharedPhone))));
            },
          ),
      for (final bot in _bots)
        MozeCommandEntry(
          title: '${bot['name'] ?? 'Assistant'}',
          subtitle: _text(context, 'Open assistant chat', '打开助手对话'),
          icon: Icons.smart_toy_outlined,
          onSelect: () => unawaited(
              _openChat('${bot['id'] ?? ''}', bot['threadId'] as String?)),
        ),
      for (final thread
          in _threads.where((t) => '${t['routineRunId'] ?? ''}'.isEmpty).take(12))
        MozeCommandEntry(
          title: _localizeThreadTitle(context, thread['title']),
          subtitle: '${thread['botName'] ?? ''}',
          icon: Icons.chat_bubble_outline,
          onSelect: () => unawaited(_openConversation(thread)),
        ),
    ];
      await showDialog<void>(
        context: context,
        builder: (_) => MozeCommandPaletteDialog(
          entries: entries,
          verifyTemporaryEntries: phoneSnapshot == null && indexed.isEmpty ? null : () async {
            if (selectedPhone == null || selectedPhone != _lastSharedPhoneId) return false;
            final (relayStillAlive, currentSnapshot) = await (
              indexed.isEmpty ? Future<bool>.value(true)
                  : _phoneRelayAlive(selectedPhone),
              phoneSnapshot == null ? Future<PairedPhoneSnapshot?>.value()
                  : readPairedPhoneSnapshot(selectedPhone).timeout(
                      const Duration(milliseconds: 600), onTimeout: () => null),
            ).wait;
            if (!relayStillAlive ||
                currentSnapshot?.snapshotId != phoneSnapshot?.snapshotId) {
              return false;
            }
            return mounted && _foreground &&
                paletteEpoch == WorkspaceScope.epoch && _lastSharedPhoneId == selectedPhone;
          },
        ),
      );
    } finally {
      _paletteOpen = false;
    }
  }

  /// Full output for one work-log line; the row itself stays a single line.
  void _notice(String text) {
    if (mounted) showMozeNotice(context, text);
  }

  @override
  Widget build(BuildContext context) => _workspaceRoute.bind(_buildShell(context));

  Widget _buildShell(BuildContext context) {
    final window = widget.window;
    if (window != null) {
      return _windowPage(window['route'] as String, window)!;
    }
    if (_workspaceConflict) {
      final label = _brainId == null ? _text(context, 'This device', '本机工作区')
          : _brainComputer?['label'] ?? _pinnedLabel ?? 'Mac';
      return Scaffold(
        body: SafeArea(child: Center(child: SingleChildScrollView(
          padding: const EdgeInsets.all(24),
          child: Column(mainAxisSize: MainAxisSize.min, children: [
            const AppIcon(Icons.wifi_off),
            const SizedBox(height: 12),
            Text(_text(context, '$label unavailable', '$label 暂不可用'),
                style: Theme.of(context).textTheme.titleMedium),
            const SizedBox(height: 8),
            Text(_text(context,
                'The active workspace could not be verified. Check the device or choose a workspace.',
                '无法核实当前工作区，请检查设备连接或重新选择工作区。'),
                textAlign: TextAlign.center),
            const SizedBox(height: 12),
            FilledButton(key: const ValueKey('workspace-reselect'),
                onPressed: _brainSwitching ? null : _openWorkspaceSwitcher,
                child: Text(_text(context, 'Choose workspace', '选择工作区'))),
          ]),
        ))),
      );
    }
    if (_brainSwitching) {
      return const Scaffold(body: Center(child: CircularProgressIndicator()));
    }
    final pageBuilders = <String, Widget Function()>{
      'home': _homePage,
      'inbox': _inboxPage,
      'tasks': _routinesPage,
      'boards': _boardsPage,
      'more': _morePage,
    };
    final labelsById = <String, String>{
      'home': _text(context, 'Home', '首页'),
      'inbox': _text(context, 'Inbox', '收件箱'),
      'tasks': _text(context, 'Tasks', '任务'),
      'boards': _text(context, 'Board', '画板'),
      'more': _text(context, 'More', '更多'),
    };
    const iconsById = <String, (IconData, IconData)>{
      'home': (Icons.home_outlined, Icons.home),
      'inbox': (Icons.inbox_outlined, Icons.inbox),
      'tasks': (Icons.schedule_outlined, Icons.schedule),
      'boards': (Icons.dashboard_customize_outlined, Icons.dashboard_customize),
      'more': (Icons.grid_view_outlined, Icons.grid_view),
    };
    final navIds = _navIds;
    final pages = navIds.map((id) => pageBuilders[id]!()).toList();
    final activeComputer = _activeComputer;
    final density = MozeLayoutStore.shared.config.density;
    final visualDensity = switch (density) {
      'compact' => VisualDensity.compact,
      'spacious' => VisualDensity.comfortable,
      _ => VisualDensity.standard,
    };
    final scheme = Theme.of(context).colorScheme;
    final showSwitcher = defaultTargetPlatform == TargetPlatform.macOS || defaultTargetPlatform == TargetPlatform.android ||
        _pairedComputers.isNotEmpty;

    void handleNavSelect(int index) {
      _inlinePhone.closeChat();
      if (_activeComputerId != null || _desktopChat != null) {
        setState(() {
          _activeComputerId = null;
          _desktopChat = null;
        });
      }
      final id = navIds[index];
      if (id == 'inbox') {
        unawaited(_selectSurface('inbox', userInitiated: true));
      } else if (id == 'tasks') {
        unawaited(_selectSurface('routines', userInitiated: true));
      } else {
        _selectTab(index, userInitiated: true);
      }
    }

    final desktopChat = _desktopChat;
    final currentNavId = _currentNavId;
    final workspaceContent = activeComputer != null
        ? ComputerWorkspacePage(
            key: ValueKey('embedded-mac-${activeComputer['id']}'),
            computer: activeComputer,
            embedded: true,
            renderMarkdown: (text) => ChatMarkdown(data: text),
          )
        : MozeTabStack(index: _selected, pages: pages, ids: navIds);

    return Theme(
      data: Theme.of(context).copyWith(visualDensity: visualDensity),
      child: LayoutBuilder(builder: (context, constraints) {
        if (_usesHomeDesktop(constraints.maxWidth)) {
          final compact = constraints.maxWidth < 840;
          final canExpand = constraints.maxWidth >= 640;
          final expanded = compact
              ? canExpand && _compactSidebarExpanded
              : _desktopSidebarOpen;
          void toggleSidebar() {
            if (!canExpand) {
              unawaited(_openCommandPalette());
              return;
            }
            setState(() {
              if (compact) {
                _compactSidebarExpanded = !_compactSidebarExpanded;
              } else {
                _desktopSidebarOpen = !_desktopSidebarOpen;
              }
            });
          }
          Widget centerPane;
          if (activeComputer != null) {
            centerPane = Column(
              children: [
                _desktopTopStrip(
                  context,
                  scheme: scheme,
                  title: '${activeComputer['label'] ?? 'Mac'}',
                  showSwitcher: showSwitcher,
                  showLayoutEdit: false,
                ),
                Expanded(child: workspaceContent),
              ],
            );
          } else if (desktopChat != null) {
            centerPane = FlutterChatPage(
              key: ValueKey(
                  'desktop-chat-${desktopChat.botId}-${desktopChat.groupId}-${desktopChat.threadId ?? ''}'),
              botId: desktopChat.botId,
              groupId: desktopChat.groupId,
              threadId: desktopChat.threadId,
              initialTool: desktopChat.initialTool,
              initialUrl: desktopChat.initialUrl,
              embedded: true,
            );
          } else {
            centerPane = Column(
              children: [
                _desktopTopStrip(
                  context,
                  scheme: scheme,
                  title: _brainId == null
                      ? labelsById[currentNavId] ?? 'Moze'
                      : '${_brainComputer?['label'] ?? _pinnedLabel ?? 'Mac'} · ${labelsById[currentNavId] ?? 'Moze'}',
                  showSwitcher: showSwitcher,
                  showLayoutEdit: true,
                ),
                Expanded(
                  child: currentNavId == 'boards'
                      ? pages[_selected]
                      : Align(
                          alignment: Alignment.topCenter,
                          child: ConstrainedBox(
                            constraints: const BoxConstraints(maxWidth: 920),
                            child: pages[_selected],
                          ),
                        ),
                ),
              ],
            );
          }
          return CallbackShortcuts(
            bindings: <ShortcutActivator, VoidCallback>{
              const SingleActivator(LogicalKeyboardKey.keyK, meta: true, includeRepeats: false):
                  () => unawaited(_openCommandPalette()),
              const SingleActivator(LogicalKeyboardKey.keyK, control: true, includeRepeats: false):
                  () => unawaited(_openCommandPalette()),
              for (final meta in [true, false]) ...{
                SingleActivator(LogicalKeyboardKey.keyN, meta: meta, control: !meta, includeRepeats: false):
                    () => unawaited(_newDesktopChat()),
                SingleActivator(LogicalKeyboardKey.keyN, meta: meta, control: !meta, shift: true, includeRepeats: false):
                    () => unawaited(_createBot()),
                SingleActivator(LogicalKeyboardKey.backslash, meta: meta, control: !meta, includeRepeats: false):
                    toggleSidebar,
              },
            },
            child: Focus(
              autofocus: true,
              child: Scaffold(
              backgroundColor: MozeAppearanceScope.blurSidebar(context) ? Colors.transparent : null,
              body: MozeDesktopChatSplit(
                expanded: expanded,
                sidebar: MozeDesktopSidebar(
                      phoneController: _inlinePhone,
                      compact: !expanded,
                      phoneSection: expanded && defaultTargetPlatform == TargetPlatform.macOS
                          ? MozeInlinePhoneSidebar(
                              controller: _inlinePhone,
                              onOpen: _focusInlinePhoneChat,
                              onManage: () => unawaited(_openRoute('paired-phone-workspace')),
                            )
                          : null,
                      phoneRailSection: !expanded && defaultTargetPlatform == TargetPlatform.macOS
                          ? ListenableBuilder(
                              listenable: _inlinePhone,
                              builder: (context, _) => _inlinePhone.deviceId == null
                                ? const SizedBox.shrink()
                                : IconButton(
                                    key: const ValueKey('desktop-phone-rail-501'),
                                    tooltip: _text(context, 'Phone workspace', '手机工作区'),
                                    onPressed: _openInlinePhoneRail,
                                    icon: const AppIcon(Icons.smartphone_outlined, size: 19),
                                  ),
                            )
                          : null,
                      canExpand: canExpand,
                      onNewChat: _creatingDesktopChat ? null : () => unawaited(_newDesktopChat()),
                      navIds: navIds,
                      labelsById: labelsById,
                      iconsById: iconsById,
                      selectedNavId: currentNavId,
                      activeChatBotId: desktopChat?.botId,
                      activeChatThreadId: desktopChat?.threadId,
                      activeChatGroupId: desktopChat?.groupId,
                      bots: _bots,
                      threads: _threads,
                      running: _snapshot['running'] == true,
                      engineCount: (_snapshot['engines'] as num?)?.toInt() ?? 0,
                      unreadCount:
                          (_snapshot['unreadCount'] as num?)?.toInt() ?? 0,
                      busyNewBot: _newBotBusy,
                      pairedComputers: _pairedComputers,
                      activeComputerId: _brainId ?? _activeComputerId,
                      showWorkspaceSwitcher: showSwitcher,
                      logoBuilder: (size) => MozeMark(size: size),
                      botAvatarBuilder: (bot, size) =>
                          BotIdentity(bot: bot, size: size),
                      onSelectNav: (id) {
                        final idx = navIds.indexOf(id);
                        if (idx >= 0) handleNavSelect(idx);
                      },
                      onSelectBot: (bot) => unawaited(_openChat(
                          '${bot['id'] ?? ''}', bot['threadId'] as String?)),
                      onSelectThread: (thread) =>
                          unawaited(_openConversation(thread)),
                      onNewBot: () => unawaited(_createBot()),
                      onOpenWorkspaceSwitcher: () =>
                          unawaited(_openWorkspaceSwitcher()),
                      onOpenCommandPalette: () =>
                          unawaited(_openCommandPalette()),
                      onToggleSidebar: toggleSidebar,
                      onOpenRoute: (route) => unawaited(_openRoute(route)),
                      onEditLayout: () => unawaited(_editCurrentLayout()),
                    ),
                content: KeyedSubtree(
                  key: ValueKey(('desktop-workspace', _brainId)),
                  child: defaultTargetPlatform == TargetPlatform.macOS
                      ? ListenableBuilder(
                          listenable: _inlinePhone,
                          builder: (context, _) {
                            final grant = _inlinePhone.grantId;
                            final phone = _inlinePhone.deviceId;
                            final target = MozeDeskTarget.phone(
                              row: _inlinePhone.selectedThread,
                              grantId: grant,
                            ) ?? (_brainId == null && activeComputer == null
                                ? MozeDeskTarget.local(
                                    botId: desktopChat?.botId,
                                    groupId: desktopChat?.groupId,
                                    threadId: desktopChat?.threadId,
                                    threads: _threads,
                                  )
                                : null);
                            return MozeDesktopDeck(
                              phoneController: _inlinePhone,
                              localWorkspace: _brainId == null && activeComputer == null,
                              active: target,
                              threads: _threads,
                              phoneId: phone,
                              phoneGrantId: grant,
                              flushPhone: _inlinePhone.flushEdits,
                              ready: _error == null && _snapshot['running'] == true,
                              onSelect: (target) {
                                if (target == null) {
                                  _inlinePhone.closeChat();
                                  setState(() => _desktopChat = null);
                                } else if (target.isPhone) {
                                  if (target.grantId == _inlinePhone.grantId &&
                                      _inlinePhone.openThread(
                                        deviceId: target.deviceId,
                                        botId: target.botId,
                                        threadId: target.threadId,
                                      )) _focusInlinePhoneChat();
                                } else if (target.groupId.isNotEmpty) {
                                  unawaited(_openGroup(target.groupId, target.threadId));
                                } else {
                                  unawaited(_openChat(target.botId, target.threadId));
                                }
                              },
                              onNewChat: () => unawaited(_newDesktopChat()),
                              child: MozeInlinePhonePane(
                                controller: _inlinePhone, fallback: centerPane),
                            );
                          },
                        )
                      : centerPane,
                ),
              ),
            )),
          );
        }

        final selectedComputer = _brainId == null ? activeComputer : _brainComputer;
        final hasTarget = _brainId != null || activeComputer != null;
        final online = selectedComputer?['online'] == true && _error == null;
        final mobileLabels = <String>[
          _text(context, 'Chats', '对话'),
          _text(context, 'Workspace', '工作台'),
          _text(context, 'Activity', '任务'),
          _text(context, 'Devices', '设备'),
        ];
        final mobileIcons = <(IconData, IconData)>[
          (Icons.chat_bubble_outline, Icons.chat_bubble),
          (Icons.workspaces_outlined, Icons.workspaces),
          (Icons.task_alt_outlined, Icons.task_alt),
          (Icons.devices_outlined, Icons.devices),
        ];

        void handleMobileNavSelect(int index) {
          setState(() {
            if (index != 0) _activeComputerId = null;
            _mobileTab = index;
          });
          if (index == 1) {
            if (_mobileWorkspaceSegment == 'inbox' &&
                _inbox.snapshot.isEmpty &&
                !_inbox.loading) {
              unawaited(_refreshSurface(_inbox));
            } else if (_mobileWorkspaceSegment == 'tasks' &&
                _tasks.snapshot.isEmpty &&
                !_tasks.loading) {
              unawaited(_refreshSurface(_tasks));
            }
          } else if (index == 3) {
            unawaited(_loadPairedComputers());
          }
        }

        final mobilePages = <Widget>[
          activeComputer != null
              ? SafeArea(
                  child: ComputerWorkspacePage(
                    key: ValueKey('embedded-mac-${activeComputer['id']}'),
                    computer: activeComputer,
                    embedded: true,
                    renderMarkdown: (text) => ChatMarkdown(data: text),
                  ),
                )
              : _mobileChatsTab(),
          // Fixed segment bars and embedded workspace pages must stay
          // completely clear of both overlays, including on a tab preview.
          SafeArea(child: _mobileWorkspaceTab()),
          SafeArea(
            child: WorkbenchPage(
              key: ValueKey(('work', _workVisit, _brainId)),
              active: _mobileTab == 2,
              initialProject: _startWithProjects,
              onChat: _openChat,
              onRoute: _openRoute,
              onTemplate: _newBrief,
            ),
          ),
          Builder(builder: _mobileDevicesTab),
        ];

        final workspaceName = hasTarget
            ? '${selectedComputer?['label'] ?? selectedComputer?['serverName'] ?? _pinnedLabel ?? 'Mac'}'
            : _text(context, 'This device', '本机工作区');
        final narrowHeader = MediaQuery.sizeOf(context).width <= 360;
        final tallHeader = MediaQuery.sizeOf(context).width < 410 &&
            MediaQuery.textScalerOf(context).scale(16) >= 25;
        return Scaffold(
          extendBody: MozeAppearanceScope.of(context).floating && MozeAppearanceScope.of(context).glass != MozeGlass.none && !MediaQuery.highContrastOf(context),
          extendBodyBehindAppBar: true,
          appBar: AppBar(
            forceMaterialTransparency: true,
            backgroundColor: Colors.transparent,
            scrolledUnderElevation: 0,
            elevation: 0,
            actionsPadding: EdgeInsets.zero,
            titleSpacing: narrowHeader ? 8 : 16,
            toolbarHeight: tallHeader ? 92 : null,
            title: MozeMobileWorkspacePill(
              label: workspaceName,
              hasTarget: hasTarget,
              online: online,
              onTap: showSwitcher ? _openWorkspaceSwitcher : null,
            ),
            actions: [
              MozeMobileAction(
                tooltip: _text(context, 'Search', '搜索'),
                onPressed: () => unawaited(_openRoute('search')),
                icon: Icons.search,
              ),
              const SizedBox(width: 6),
              MozeMobileAction(
                buttonKey: const ValueKey('home-settings-button'),
                tooltip: _text(context, 'Settings', '设置'),
                onPressed: () => unawaited(_openRoute('settings')),
                icon: Icons.settings_outlined,
              ),
              const SizedBox(width: 6),
              MozeMobileAction(
                primary: true,
                tooltip: _text(context, 'New bot', '新建助手'),
                onPressed: _newBotBusy ? null : _createBot,
                icon: Icons.add_comment_outlined,
              ),
              SizedBox(width: narrowHeader ? 8 : 16),
            ],
          ),
          body: MozeMobileViewport(
            statusInset: MediaQuery.paddingOf(context).top,
            child: MozeTabStack(
              key: ValueKey(('workspace', _brainId)),
              index: _mobileTab,
              pages: mobilePages,
              backIdentity: (_mobileTab, _brainId, _mobileWorkspaceSegment),
              onBackToFirst: () => setState(() => _mobileTab = 0),
            ),
          ),
          bottomNavigationBar: MediaQuery.viewInsetsOf(context).bottom > 0
              ? const SizedBox.shrink()
              : FloatingDock(
                  selectedIndex: _mobileTab,
                  labels: mobileLabels,
                  icons: mobileIcons,
                  onSelected: handleMobileNavSelect,
                ),
        );
      }),
    );
  }

  Widget _desktopTopStrip(
    BuildContext context, {
    required ColorScheme scheme,
    required String title,
    required bool showSwitcher,
    required bool showLayoutEdit,
  }) {
    return Container(
      height: 50,
      padding: const EdgeInsets.symmetric(horizontal: 14),
      decoration: BoxDecoration(
        color: SurfaceLevel.page.colorOf(scheme),
        border: Border(
          bottom: BorderSide(
              color: scheme.outlineVariant.withValues(alpha: 0.42)),
        ),
      ),
      child: Row(
        children: [
          Expanded(child: Align(alignment: Alignment.centerLeft, child: InkWell(
            key: const ValueKey('workspace-switcher'),
            borderRadius: BorderRadius.circular(14),
            onTap: showSwitcher ? _openWorkspaceSwitcher : null,
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
              child: Row(mainAxisSize: MainAxisSize.min, children: [
                Flexible(child: Text(
                  title,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: Theme.of(context)
                      .textTheme
                      .titleMedium
                      ?.copyWith(fontWeight: FontWeight.w600),
                )),
                if (showSwitcher) ...[
                  const SizedBox(width: 4),
                  AppIcon(Icons.unfold_more,
                      size: 16, color: scheme.onSurfaceVariant),
                ],
              ]),
            ),
          ))),
          if (MediaQuery.sizeOf(context).width < 640 ||
              MediaQuery.textScalerOf(context).scale(12) > 16)
            IconButton(
              onPressed: () => unawaited(_openCommandPalette()),
              tooltip: _text(context, 'Search · Cmd+K', '搜索 · Cmd+K'),
              icon: const AppIcon(Icons.search, size: 18),
            )
          else OutlinedButton.icon(
            onPressed: () => unawaited(_openCommandPalette()),
            style: OutlinedButton.styleFrom(
              visualDensity: VisualDensity.compact,
              side: BorderSide(
                  color: scheme.outlineVariant.withValues(alpha: 0.5)),
              padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
            ),
            icon: const AppIcon(Icons.search, size: 16),
            label: Text(_text(context, 'Search · Cmd+K', '搜索 · Cmd+K'),
                style: Theme.of(context).textTheme.labelMedium),
          ),
          if (!showLayoutEdit) const SizedBox(width: 4),
        ],
      ),
    );
  }

  bool _openingDesktop = false;
  Future<void> _openHomeDesktop(String? displayedId) async {
    if (_openingDesktop || _brainSwitching) return;
    _openingDesktop = true;
    try {
      final workspace = await _native.invokeMapMethod<String, Object?>('getActiveWorkspace');
      final computers = _maps(await _native.invokeListMethod<Object?>('getComputerConnections'));
      if (!mounted || _brainSwitching) return;
      final target = await chooseDesktopTarget(context, workspace, computers, displayedId: displayedId);
      if (!mounted || target == null || _brainSwitching) return;
      await _openRemoteWindow(context, target);
    } on PlatformException {
      if (mounted) _notice(_text(context, 'Check the connection in Devices.', '请在设备页检查连接。'));
    } on MissingPluginException {
      if (mounted) _notice(_text(context, 'Remote desktop unavailable.', '当前宿主无法打开远控。'));
    } finally {
      _openingDesktop = false;
    }
  }

  Widget _mobileChatsTab() {
    final shown = _brainId != null ? _brainComputer :
        _pairedComputers.length == 1 ? _pairedComputers.single : null;
    final shownId = _brainId ?? shown?['id']?.toString();
    final bots = _bots;
    final recentThreads = _threads
        .where((thread) => '${thread['routineRunId'] ?? ''}'.isEmpty)
        .toList();
    final recentBotRank = <String, int>{};
    for (var i = 0; i < recentThreads.length; i++) {
      final bid = '${recentThreads[i]['botId'] ?? ''}';
      if (bid.isNotEmpty) recentBotRank.putIfAbsent(bid, () => i);
    }
    final originalIndex = <String, int>{};
    for (var i = 0; i < bots.length; i++) {
      originalIndex['${bots[i]['id'] ?? i}'] = i;
    }
    final sortedBots = List<Map<String, Object?>>.from(bots)
      ..sort((a, b) {
        final aWork = a['working'] == true ? 0 : 1;
        final bWork = b['working'] == true ? 0 : 1;
        if (aWork != bWork) return aWork.compareTo(bWork);
        final aRank = recentBotRank['${a['id'] ?? ''}'] ?? 1 << 20;
        final bRank = recentBotRank['${b['id'] ?? ''}'] ?? 1 << 20;
        if (aRank != bRank) return aRank.compareTo(bRank);
        return (originalIndex['${a['id'] ?? ''}'] ?? 0)
            .compareTo(originalIndex['${b['id'] ?? ''}'] ?? 0);
      });

    final query = _mobileChatsQuery.trim().toLowerCase();
    final searching = query.isNotEmpty;
    final filteredBots = searching
        ? sortedBots.where((bot) {
            final name = '${bot['name'] ?? ''}'.toLowerCase();
            final sub = '${bot['subtitle'] ?? ''}'.toLowerCase();
            return name.contains(query) || sub.contains(query);
          }).toList()
        : sortedBots;

    final filteredConversations = (searching
            ? recentThreads.where((thread) {
                final title =
                    _localizeThreadTitle(context, thread['title']).toLowerCase();
                final botName = '${thread['botName'] ?? ''}'.toLowerCase();
                return title.contains(query) || botName.contains(query);
              })
            : recentThreads)
        .take(searching || _mobileChatsFilter == 'recent' ? 30 : 12)
        .toList();

    final automationRuns = searching
        ? const <Map<String, Object?>>[]
        : _threads
            .where((thread) => '${thread['routineRunId'] ?? ''}'.isNotEmpty)
            .take(5)
            .toList();

    const collapsedBotLimit = 6;
    final showAllBotsNow =
        searching || _mobileChatsFilter == 'bots' || _showAllBots;
    final shownBots = showAllBotsNow
        ? filteredBots
        : filteredBots.take(collapsedBotLimit).toList();

    final profiles = {for (final bot in bots) if (bot['id'] is String) bot['id'] as String: bot};
    return MozeInboxList(
      key: PageStorageKey(('workspace-inbox', _brainId)),
      text: (en, zh) => _text(context, en, zh),
      onRefresh: _refresh,
      loading: _loading,
      header: [
          if (_brainId != null)
            ActiveBrainBanner(
              computer: _brainComputer ?? {'label': _pinnedLabel ?? 'Mac'},
              hasError: _brainComputer?['online'] != true ||
                  _error != null || (_snapshot['error'] != null && bots.isEmpty),
              onRetry: () {
                unawaited(_loadPairedComputers());
                unawaited(_refresh());
              },
              onSwitchLocal: () => unawaited(_switchBrain(null)),
            ),
          if (!searching && (_pairedComputers.isNotEmpty || _brainId != null))
            Align(alignment: Alignment.centerLeft, child: TextButton.icon(
              key: const ValueKey('home-remote-control'),
              style: TextButton.styleFrom(minimumSize: const Size(48, 48)),
              icon: const Icon(Icons.desktop_mac_outlined, size: 20),
              onPressed: _brainSwitching ? null : () => unawaited(_openHomeDesktop(shownId)),
              label: Text(shownId == null ? _text(context, 'Choose a Mac to control', '选择要控制的电脑')
                : _text(context, 'Control', '控制') + ' · ' + (shown?['label'] ?? shown?['serverName'] ?? 'Mac').toString(),
                maxLines: MediaQuery.textScalerOf(context).scale(14) > 22 ? 2 : 1,
                overflow: TextOverflow.ellipsis),
            )),
          if (!searching && bots.isNotEmpty) _workSummary(),
      ],
      search: _mobileChatsSearch,
      query: _mobileChatsQuery,
      onQuery: (v) => setState(() => _mobileChatsQuery = v),
      filter: _mobileChatsFilter,
      onFilter: (v) => setState(() => _mobileChatsFilter = v),
      botsCount: bots.length,
      bots: shownBots,
      botHeader: MozeSectionHeader(_text(context, 'Bots', '机器人'),
        trailing: TextButton.icon(
          icon: const AppIcon(Icons.add, size: 18),
          onPressed: _newBotBusy ? null : _createBot,
          label: Text(_text(context, 'New', '新建')))),
      botState: bots.isNotEmpty || _loading ? null :
          _error != null ? _inlineFailure(_error!, _refresh) : _emptyBots(),
      botBuilder: _mobileBotRow,
      botFooter: !searching && _mobileChatsFilter == 'all' &&
              filteredBots.length > collapsedBotLimit
          ? TextButton.icon(
              key: const ValueKey('mobile-toggle-all-bots'),
              onPressed: () => setState(() => _showAllBots = !_showAllBots),
              icon: AppIcon(_showAllBots ? Icons.expand_less : Icons.expand_more),
              label: Text(_showAllBots
                  ? _text(context, 'Show fewer', '收起')
                  : _text(context, 'View all ${filteredBots.length} bots',
                      '展开全部 ${filteredBots.length} 个助手')))
          : null,
      threads: filteredConversations,
      threadBuilder: (thread) => _threadTile(thread, profile: profiles[thread['botId']]),
      footer: automationRuns.isNotEmpty && _mobileChatsFilter != 'bots'
          ? _automationRunsSection(automationRuns) : null,
    );
  }

  Widget _mobileBotRow(Map<String, Object?> bot) {
    final id = '${bot['id'] ?? ''}';
    final working = bot['working'] == true;
    return MozeInboxRow(
      key: ValueKey(('bot', _brainId, id)),
      data: bot,
      isBot: true,
      scope: _brainId,
      text: (en, zh) => _text(context, en, zh),
      title: '${bot['name'] ?? _text(context, 'Assistant', '助手')}',
      subtitle: '${bot['subtitle'] ?? (working ? '' : _text(context, 'Ready', '就绪'))}',
      activeLabel: working ? _text(context, 'Working', '运行中') : null,
      identity: BotIdentity(bot: bot, size: 38),
      onOpen: () => _openChat(id, bot['threadId'] as String?),
      onAction: _brainSwitching ? null : (action) async {
        if (action == MozeInboxAction.edit) await _openBotEdit(id, bot);
        if (action == MozeInboxAction.avatar) await _editBotAvatar(bot);
        if (action == MozeInboxAction.deleteBot) await _deleteBot(bot);
      },
    );
  }

  Widget _mobileWorkspaceTab() {
    final segment = _mobileWorkspaceSegment;
    return Column(
      children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(16, 6, 16, 6),
          child: SegmentedControl<String>(
            key: const ValueKey('mobile-workspace-facets'),
            scrollbarKey: const ValueKey('mobile-workspace-facets-scroll'),
            keyFor: (value) => ValueKey('workspace-facet-$value'),
            segments: [
              ('boards', _text(context, 'Boards', '画板')),
              ('files', _text(context, 'Files', '文件')),
              ('tasks', _text(context, 'Tasks', '任务')),
              ('inbox', _text(context, 'Inbox', '收件箱')),
              ('vps', _text(context, 'Sites', '网站')),
            ],
            value: segment,
            onChanged: (next) {
              unawaited(HapticFeedback.selectionClick());
              setState(() => _mobileWorkspaceSegment = next);
              if (next == 'inbox' &&
                  _inbox.snapshot.isEmpty &&
                  !_inbox.loading) {
                unawaited(_refreshSurface(_inbox));
              } else if (next == 'tasks' &&
                  _tasks.snapshot.isEmpty &&
                  !_tasks.loading) {
                unawaited(_refreshSurface(_tasks));
              }
            },
          ),
        ),
        Expanded(
          child: switch (segment) {
            'files' => FlutterDataPage(
                surface: 'files',
                bots: _bots,
                onOpenChat: _openChat,
                embedded: true,
              ),
            'tasks' => _routinesPage(),
            'inbox' => _inboxPage(),
            'vps' => const VpsSitesPage(embedded: true),
            _ => _boardsPage(),
          },
        ),
      ],
    );
  }

  Widget _mobileDevicesTab(BuildContext bodyContext) {
    final insets = MediaQuery.paddingOf(bodyContext);

    Widget destination(
            String title, String route, IconData icon, String subtitle) =>
        MozeSettingRow(
          title: title,
          icon: icon,
          subtitle: subtitle,
          onTap: () => _openRoute(route),
        );
    return RefreshIndicator(
      edgeOffset: insets.top,
      onRefresh: () async {
        await _refresh();
        await _loadPairedComputers();
      },
      child: ListView(
        padding: EdgeInsets.fromLTRB(16, insets.top + 6, 16, insets.bottom + 28),
        children: [
          MozeSectionHeader(_text(context, 'Paired computers', '已配对电脑')),
          if (_pairedComputers.isEmpty)
            MozeFeedback(
              title: _text(context, 'No computers paired', '暂无配对电脑'),
              message: _text(
                  context,
                  'Pair your Mac to browse its bots, files and desktop over TLS.',
                  '配对 Mac 后，即可访问工作区、文件与远程桌面。'),
              icon: Icons.laptop_mac,
            )
          else
            for (final computer in _pairedComputers)
              Padding(
                padding: const EdgeInsets.only(bottom: MozeStyle.gap),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    MozeSettingRow(
                      icon: computer['online'] == true
                          ? Icons.laptop_mac
                          : Icons.computer_outlined,
                      title: '${computer['label'] ?? 'Mac'}',
                      subtitle: [
                        if ('${computer['address'] ?? ''}'.isNotEmpty)
                          '${computer['address']}',
                        if (computer['tls'] == true) 'TLS',
                        if (_brainId == '${computer['id'] ?? ''}')
                          _text(context, 'Active', '当前主脑'),
                      ].join(' · '),
                      trailing: MozeStatusLabel(
                        computer['online'] == true
                            ? _text(context, 'Online', '在线')
                            : _text(context, 'Offline', '离线'),
                        tone: computer['online'] == true
                            ? MozeTone.active
                            : MozeTone.neutral,
                      ),
                    ),
                    MozeActionRow(
                      children: [
                        OutlinedButton.icon(
                          onPressed: () {
                            if (computer['online'] != true) {
                              unawaited(Navigator.of(context).push<void>(
                                  MaterialPageRoute(
                                      builder: (_) => ComputerWorkspacePage(
                                          computer: computer))));
                              return;
                            }
                            setState(() => _mobileTab = 0);
                            unawaited(_switchBrain('${computer['id'] ?? ''}'));
                          },
                          icon: const AppIcon(Icons.workspaces_outlined,
                              size: 16),
                          label: Text(
                            _brainId == '${computer['id'] ?? ''}'
                                ? _text(context, 'Active brain', '主脑使用中')
                                : computer['online'] == true
                                    ? _text(context, 'Workspace', '切换主脑')
                                    : _text(context, 'Inspect', '检查连接'),
                          ),
                        ),
                        FilledButton.tonalIcon(
                          onPressed: () => _openRemoteWindow(context, computer),
                          icon: const AppIcon(Icons.screen_share_outlined,
                              size: 16),
                          label: Text(
                            _text(context, 'Desktop', '桌面'),
                          ),
                        ),
                        IconButton(
                          tooltip: _text(context, 'Remote endpoint', '配置远程地址'),
                          onPressed: () async {
                            final url = await showRemoteEndpointDialog(
                              context,
                              computer: computer,
                            );
                            if (url == null || !mounted) return;
                            try {
                              await MozeWorkspaceApi.updateComputerEndpoint(
                                '${computer['id'] ?? ''}',
                                url,
                              );
                              await _loadPairedComputers();
                              if (mounted) {
                                _notice(_text(
                                    context, 'Endpoint saved.', '已保存远程地址。'));
                              }
                            } on PlatformException catch (error) {
                              _notice(error.message ??
                                  _text(context, 'Invalid URL.', '地址无效。'));
                            }
                          },
                          icon: const AppIcon(Icons.link, size: 18),
                        ),
                        IconButton(
                          tooltip: _text(context, 'Diagnostics', '工作区诊断'),
                          onPressed: () async {
                            if (await openAndroidWindow('mac-workspace',
                                    {'computer': windowComputer(computer)}) ||
                                !context.mounted) return;
                            await Navigator.of(context).push(
                                MaterialPageRoute<void>(
                                    builder: (_) => ComputerWorkspacePage(
                                        computer: computer,
                                        renderMarkdown: (text) =>
                                            ChatMarkdown(data: text))));
                          },
                          icon: const AppIcon(Icons.terminal, size: 18),
                        ),
                      ],
                    ),
                    const SizedBox(height: MozeStyle.gap),
                    MozeStyle.divider(context),
                  ],
                ),
              ),
          const SizedBox(height: 6),
          SizedBox(
            width: double.infinity,
            child: FilledButton.tonalIcon(
              key: const ValueKey('devices-scan-pair'),
              onPressed: () => _openRoute('devices-add'),
              icon: const AppIcon(Icons.qr_code_scanner, size: 18),
              label: Text(
                _text(context, 'Scan QR or find Mac on Wi-Fi', '扫码或局域网配对 Mac'),
              ),
            ),
          ),
          const SizedBox(height: 12),
          MozeSectionHeader(_text(context, 'This device', '本机运行状态')),
          _healthLine(),
          const Padding(
            padding: EdgeInsets.only(top: 10),
            child: MozeGoUsageCard(),
          ),
          const SizedBox(height: 8),
          MozeSectionHeader(_text(context, 'Workspace & tools', '工作区与工具')),
          destination(
            _text(context, 'VPS Web Hosting', 'VPS 网站托管'),
            'vps-sites',
            Icons.public_outlined,
            _text(context, 'Deploy & monitor static/dynamic sites',
                '部署与监控静态/动态网站'),
          ),
          destination(
            _text(context, 'Local Model & Humanizer', '本地模型 · 说人话助手'),
            'local-llm',
            Icons.auto_awesome_outlined,
            _text(context, 'Offline Qwen3.5-4B chat & human-tone rewriter',
                '端侧微调模型直接聊天 / 自动或一键说人话'),
          ),
          destination(
            _text(context, 'Models & Intelligence UI', '模型与 Intelligence UI'),
            'ai',
            Icons.auto_awesome_outlined,
            _text(context, 'Providers, models and interactive UI',
                '模型提供商与 Intelligence UI 交互卡片'),
          ),
          destination(
            _text(context, 'Rooms', '房间'),
            'rooms',
            Icons.forum_outlined,
            _text(context, 'Shared conversations and members', '共享会话和成员'),
          ),
          destination(
            _text(context, 'Usage', '用量'),
            'usage',
            Icons.bar_chart,
            _text(context, 'Tokens, turns and spending', 'Token、对话轮次和费用'),
          ),
          const SizedBox(height: 6),
          MozeSectionHeader(_text(context, 'Settings', '设置')),
          MozeSettingRow(
            key: const ValueKey('home-edit-layout'),
            icon: Icons.tune,
            title: _text(context, 'Customize layout', '自定义布局'),
            subtitle:
                _text(context, 'Desktop cards & visibility', '调整桌面卡片顺序与显示项'),
            onTap: _editCurrentLayout,
          ),
          destination(
            _text(context, 'Device & runtime settings', '设备与运行设置'),
            'devices',
            Icons.devices_outlined,
            _text(context, 'Local runtime, TLS and diagnostics',
                '本机运行服务、TLS 与诊断'),
          ),
          destination(
            _text(context, 'App settings', '应用设置'),
            'settings',
            Icons.settings_outlined,
            _text(
                context, 'Appearance, density and preferences', '外观风格、紧凑度与偏好'),
          ),
          destination(
            _text(context, 'Help', '帮助'),
            'help',
            Icons.help_outline,
            _text(context, 'Guides and diagnostics', '使用指南和诊断'),
          ),
          destination(
            _text(context, 'About', '关于'),
            'about',
            Icons.info_outline,
            _text(context, 'Version, device and source', '版本、设备与源代码'),
          ),
        ],
      ),
    );
  }

  Widget _homePage() {
    final bots = _bots;
    // Routine runs create server-side threads too; they are activity, not the
    // person's conversations, so they get their own collapsed group instead of
    // flooding "Recent conversations".
    final conversations = _threads
        .where((thread) => '${thread['routineRunId'] ?? ''}'.isEmpty)
        .take(5)
        .toList();
    final automationRuns = _threads
        .where((thread) => '${thread['routineRunId'] ?? ''}'.isNotEmpty)
        .take(5)
        .toList();
    final shownBots = _showAllBots ? bots : bots.take(4).toList();
    final elements = <String, Widget Function()>{
      'status': () => Column(children:[_healthLine(),if(bots.isNotEmpty)_workSummary()]),
      'usage': () => const Padding(
          padding: EdgeInsets.only(top: 12), child: MozeGoUsageCard()),
      'pinned': () => Padding(
          padding: const EdgeInsets.only(top: 8),
          child: _HomePinnedBoard(onOpen: _openPinnedBoard)),
      'bots': () => Column(mainAxisSize: MainAxisSize.min, children: [
            const SizedBox(height: 8),
            _sectionHeader(_text(context, 'Bots', '机器人'),
                action: _text(context, 'New', '新建'),
                icon: Icons.add,
                onPressed: _newBotBusy ? null : _createBot),
            if (_loading && bots.isEmpty)
              const MozeBotListSkeleton()
            else if (_error != null && bots.isEmpty)
              _inlineFailure(_error!, _refresh)
            else if (bots.isEmpty)
              _emptyBots()
            else ...[
              ...shownBots.map((bot) => _botTile(bot)),
              if (bots.length > 4)
                Align(
                  alignment: Alignment.centerLeft,
                  child: ElasticPress(
                      child: TextButton.icon(
                    onPressed: () =>
                        setState(() => _showAllBots = !_showAllBots),
                    icon: AppIcon(
                        _showAllBots ? Icons.expand_less : Icons.expand_more),
                    label: Text(_showAllBots
                        ? _text(context, 'Show fewer', '收起')
                        : _text(context, 'View all ${bots.length} bots',
                            '查看全部 ${bots.length} 个机器人')),
                  )),
                ),
            ],
          ]),
      'recent': () => Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.start, children: [
            if (conversations.isNotEmpty) ...[
              const SizedBox(height: 12),
              _sectionHeader(_text(context, 'Recent conversations', '最近会话')),
              ...conversations.map((thread) => _threadTile(thread)),
            ] else if (!_loading && bots.isNotEmpty) ...[
              const SizedBox(height: 12),
              _sectionHeader(_text(context, 'Recent conversations', '最近会话')),
              Padding(
                padding: const EdgeInsets.fromLTRB(16, 8, 16, 12),
                child: Text(
                    _text(
                        context,
                        'Your latest conversations will appear here.',
                        '最近会话会显示在这里。'),
                    style: TextStyle(
                        color: Theme.of(context).colorScheme.onSurfaceVariant)),
              ),
            ],
          ]),
      'runs': () => automationRuns.isEmpty
          ? const SizedBox.shrink()
          : _automationRunsSection(automationRuns),
      'quick': () => !_loading
          ? Padding(
              padding: const EdgeInsets.only(top: 16),
              child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                _sectionHeader(_text(context, 'Quick access', '快捷入口')),
                Row(children: [
                  Expanded(
                      child: _quickLink(
                          _text(context, 'Needs attention', '待处理'),
                          Icons.inbox_outlined,
                          '${_snapshot['unreadCount'] ?? 0}',
                          () => _openRoute('inbox'))),
                  const SizedBox(width: 10),
                  Expanded(
                      child: _quickLink(
                          _text(context, 'Today', '今日用量'),
                          Icons.bolt_outlined,
                          _snapshot['todayTokens'] is num
                              ? '${_snapshot['todayTokens']}'
                              : _text(context, 'Unavailable', '暂不可用'),
                          () => _openRoute('usage'))),
                ]),
              ]),
            )
          : const SizedBox.shrink(),
    };
    final rows = MozeLayoutStore.shared.config.pages['home'] ?? const [];
    final children = rows
        .where(
            (row) => row['visible'] != false && elements.containsKey(row['id']))
        .map((row) => elements['${row['id']}']!())
        .toList();
    return RefreshIndicator(
      onRefresh: _refresh,
      child: ListView(
          padding: const EdgeInsets.fromLTRB(16, 4, 16, 28),
          children: children),
    );
  }

  Widget _healthLine() {
    final scheme = Theme.of(context).colorScheme;
    final running = _snapshot['running'] == true;
    return Semantics(
      button: true,
      child: ElasticPress(
          child: InkWell(
        borderRadius: BorderRadius.circular(12),
        onTap: () => _openRoute('devices'),
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 4, vertical: 9),
          child: Row(children: [
            AppIcon(Icons.circle,
                size: 9,
                color: running ? scheme.success : scheme.error),
            const SizedBox(width: 10),
            Expanded(
                child: Text(
                    running
                        ? _text(context, 'This device · Running', '本机 · 运行中')
                        : _text(context, 'This device · Offline', '本机 · 离线'),
                    style: TextStyle(color: scheme.onSurfaceVariant))),
            Text(
                _text(context, '${_snapshot['engines'] ?? 0} engines',
                    '${_snapshot['engines'] ?? 0} 个引擎'),
                style: Theme.of(context)
                    .textTheme
                    .labelMedium
                    ?.copyWith(color: scheme.onSurfaceVariant)),
            const SizedBox(width: 4),
            AppIcon(Icons.chevron_right,
                size: 18, color: scheme.onSurfaceVariant),
          ]),
        ),
      )),
    );
  }

  Widget _sectionHeader(String title,
          {String? action, IconData? icon, VoidCallback? onPressed}) =>
      Padding(
        padding: const EdgeInsets.fromLTRB(4, 12, 0, 6),
        child: MozeSectionHeader(
          title,
          trailing: action == null ? null : ElasticPress(
            child: TextButton.icon(
              onPressed: onPressed,
              icon: AppIcon(icon, size: MozeStyle.iconSize.toDouble()),
              label: Text(action),
            ),
          ),
        ),
      );

  Widget _botTile(Map<String, Object?> bot) {
    final name = '${bot['name'] ?? 'Assistant'}';
    final subtitle =
        '${bot['subtitle'] ?? (bot['working'] == true ? 'Working' : 'Ready')}';
    final threadId = bot['threadId'] as String?;
    final botId = '${bot['id'] ?? ''}';
    final scheme = Theme.of(context).colorScheme;
    return ElasticPress(
        child: ListTile(
      key: ValueKey('bot-tile-$botId'),
      leading: BotIdentity(bot: bot, size: 42),
      title: Text(name, maxLines: 1, overflow: TextOverflow.ellipsis),
      subtitle: Text(subtitle, maxLines: 1, overflow: TextOverflow.ellipsis),
      trailing: PopupMenuButton<String>(
        key: ValueKey('bot-menu-$botId'),
        tooltip: _text(context, 'Bot settings', '机器人设置'),
        icon: const AppIcon(Icons.more_vert),
        onSelected: (value) {
          if (value == 'edit') unawaited(_openBotEdit(botId, bot));
          if (value == 'avatar') unawaited(_editBotAvatar(bot));
          if (value == 'delete') unawaited(_deleteBot(bot));
        },
        itemBuilder: (menuContext) => [
          PopupMenuItem<String>(
            value: 'edit',
            child: Row(children: [
              const AppIcon(Icons.edit_outlined, size: 20),
              const SizedBox(width: 12),
              Flexible(
                  child: Text(_text(menuContext, 'Edit bot', '编辑机器人'),
                      maxLines: 1, overflow: TextOverflow.ellipsis)),
            ]),
          ),
          PopupMenuItem<String>(
            value: 'avatar',
            child: Row(children: [
              const AppIcon(Icons.tune_rounded, size: 20),
              const SizedBox(width: 12),
              Flexible(
                  child: Text(_text(menuContext, 'Avatar settings', '头像设置'),
                      maxLines: 1, overflow: TextOverflow.ellipsis)),
            ]),
          ),
          PopupMenuItem<String>(
            value: 'delete',
            child: Row(children: [
              AppIcon(Icons.delete_outline, size: 20, color: scheme.error),
              const SizedBox(width: 12),
              Flexible(
                  child: Text(_text(menuContext, 'Delete bot', '删除机器人'),
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(color: scheme.error))),
            ]),
          ),
        ],
      ),
      onTap: () => _openChat(botId, threadId),
    ));
  }

  Future<void> _openBotEdit(String botId,
      [Map<String, Object?>? initialBot]) async {
    if (!mounted || botId.isEmpty) return;
    await Navigator.of(context).push<bool>(MaterialPageRoute(
      builder: (_) => BotEditPage(
        botId: botId,
        initialBot: initialBot,
        onChanged: _refresh,
        featuresBuilder: _mozeLayoutComponentVisible('settings', 'app') &&
                _mozeLayoutComponentVisible('features', 'switches')
            ? (_) => const FeaturesSettingsPage()
            : null,
        toolsBuilder: _mozeLayoutComponentVisible('settings', 'app') &&
                _mozeLayoutComponentVisible('advanced', 'tools')
            ? (_) => const AdvancedSettingsPage(initialTarget: 'gating')
            : null,
        onEditAppearance: (fullBot) =>
            Navigator.of(context).push<void>(MaterialPageRoute(
          builder: (_) => BotAvatarEditorPage(bot: fullBot),
        )),
      ),
    ));
    if (mounted) {
      await _refresh();
    }
  }

  Future<void> _editBotAvatar(Map<String, Object?> bot) async {
    await Navigator.of(context).push<void>(MaterialPageRoute(
      builder: (_) => BotAvatarEditorPage(bot: bot),
    ));
    await _refresh();
  }

  Future<void> _deleteBot(Map<String, Object?> bot) async {
    if (_botDeleteBusy || !mounted) return;
    final botId = '${bot['id'] ?? ''}';
    if (botId.isEmpty) return;
    final name = '${bot['name'] ?? _text(context, 'this bot', '这个机器人')}';
    final threadCount = (bot['taskCount'] as num?)?.toInt() ??
        _threads.where((thread) => '${thread['botId'] ?? ''}' == botId).length;
    final routineCount = (bot['routineCount'] as num?)?.toInt();
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (dialogContext) {
        final scheme = Theme.of(dialogContext).colorScheme;
        final conversations = threadCount == 1
            ? _text(dialogContext, 'Its 1 conversation', '它的 1 个对话')
            : _text(dialogContext, 'Its $threadCount conversations',
                '它的 $threadCount 个对话');
        final routines = switch (routineCount) {
          null => _text(
              dialogContext, 'its scheduled tasks and routines', '已安排的任务和自动化'),
          1 => _text(
              dialogContext, 'its 1 scheduled task/routine', '它的 1 个已安排任务/自动化'),
          final count => _text(dialogContext,
              'its $count scheduled tasks/routines', '它的 $count 个已安排任务/自动化'),
        };
        return AlertDialog(
          title: Text(_text(dialogContext, 'Delete bot?', '删除机器人？')),
          content: SingleChildScrollView(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(_text(
                    dialogContext,
                    'Delete “$name” and everything it holds?',
                    '要删除“$name”及其全部内容吗？')),
                const SizedBox(height: 12),
                Text(_text(
                  dialogContext,
                  '$conversations, $routines and its memory are deleted with it and cannot be recovered.',
                  '$conversations、$routines以及它的记忆都会随之删除，无法恢复。',
                )),
                const SizedBox(height: 12),
                Text(
                  _text(dialogContext, 'This cannot be undone.', '此操作无法撤销。'),
                  style: TextStyle(
                      color: scheme.error, fontWeight: FontWeight.w600),
                ),
              ],
            ),
          ),
          actions: [
            TextButton(
              key: const ValueKey('bot-delete-cancel'),
              onPressed: () => Navigator.pop(dialogContext, false),
              child: Text(_text(dialogContext, 'Cancel', '取消')),
            ),
            FilledButton(
              key: const ValueKey('bot-delete-confirm'),
              style: FilledButton.styleFrom(
                  backgroundColor: scheme.error,
                  foregroundColor: scheme.onError),
              onPressed: () => Navigator.pop(dialogContext, true),
              child: Text(_text(dialogContext, 'Delete bot', '删除机器人')),
            ),
          ],
        );
      },
    );
    if (confirmed != true || !mounted) return;
    _botDeleteBusy = true;
    try {
      await _native.invokeMethod<Object?>('deleteBot', {'botId': botId});
      if (!mounted) return;
      setState(() {
        _snapshot = <String, Object?>{
          ..._snapshot,
          'bots': _bots
              .where((row) => '${row['id'] ?? ''}' != botId)
              .toList(growable: false),
          'threads': _threads
              .where((row) => '${row['botId'] ?? ''}' != botId)
              .toList(growable: false),
        };
      });
      _notice(_text(context, 'Deleted “$name”.', '已删除“$name”。'));
      await _refresh();
      if (!mounted) return;
      if (_inbox.snapshot.isNotEmpty) {
        unawaited(_refreshSurface(_inbox, showLoading: false));
      }
      if (_tasks.snapshot.isNotEmpty) {
        unawaited(_refreshSurface(_tasks, showLoading: false));
      }
    } on PlatformException catch (error) {
      if (mounted) await _showBotDeleteError(error, name);
    } finally {
      _botDeleteBusy = false;
    }
  }

  Future<void> _showBotDeleteError(PlatformException error, String name) async {
    final details = error.details;
    final status = details is Map ? (details['status'] as num?)?.toInt() : null;
    final server = (error.message ?? '').trim();
    final reply = _botDeleteReply(status, server, name);
    if (!mounted) return;
    await showDialog<void>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: Text(_text(dialogContext, "Bot wasn't deleted", '机器人未删除')),
        content: Text(reply),
        actions: [
          TextButton(
            key: const ValueKey('bot-delete-error-ok'),
            onPressed: () => Navigator.pop(dialogContext),
            child: Text(_text(dialogContext, 'OK', '知道了')),
          ),
        ],
      ),
    );
    if (status == 404 && mounted) unawaited(_refresh());
  }

  String _botDeleteReply(int? status, String server, String name) {
    final reason = server.toLowerCase();
    if (status == -1) {
      return _text(
          context,
          "The app's local server couldn't be reached. Try again.",
          '无法连接应用本地服务，请重试。');
    }
    if (reason.contains("can't be deleted or archived")) {
      return _text(
          context,
          '“$name” is the default bot and can’t be deleted. Hide it in Settings → General instead.',
          '“$name” 是默认机器人，不能删除；在设置 → 通用里隐藏它。');
    }
    const busyMarkers = [
      'stop this bot',
      'active routine before deleting',
      'work in channel',
      'cloud computer action',
      'local vm',
      'computer provider settings are being updated',
      'securely saving a credential',
      'hand back control of this bot',
      'finish reconciling',
    ];
    if (busyMarkers.any(reason.contains)) {
      return _text(
          context,
          'Stop what this bot is running first, then delete it.',
          '先停止这个机器人正在运行的任务或自动化，再删除。');
    }
    if (status == 404 || reason.contains('no such bot')) {
      return _text(context, 'This bot no longer exists. The list will refresh.',
          '这个机器人已不存在，列表即将刷新。');
    }
    if (reason.contains('lacks the admin scope') ||
        reason.contains('only an admin can delete')) {
      return _text(
          context,
          'This session isn’t allowed to delete that bot. Use the bot owner’s account or an admin.',
          '当前登录方式无权删除这个机器人；请用机器人所有者或管理员账号重试。');
    }
    if (server.isNotEmpty) return server;
    return _text(
        context, 'The bot could not be deleted. Try again.', '机器人删除失败，请重试。');
  }

  Widget _threadTile(Map<String, Object?> thread,
      {Map<String, Object?>? profile}) {
    final threadId = '${thread['threadId'] ?? ''}';
    final turn = _chatTurnsByThread[threadId];
    final active = turn?.runStateKnown == true ? turn!.busy : thread['busy'] == true;
    final elapsed = turn?.thinkingElapsedMs;
    final botName = '${thread['botName'] ?? ''}'.trim();
    final preview = '${thread['preview'] ?? thread['summary'] ?? ''}'.trim();
    final workspace = _brainId;
    final canEdit = !_brainSwitching && workspace == null && threadId.isNotEmpty &&
        ('${thread['botId'] ?? ''}'.isNotEmpty || '${thread['groupId'] ?? ''}'.isNotEmpty);
    return MozeInboxRow(
      key: ValueKey(('thread', workspace, threadId)),
      scope: workspace,
      text: (en, zh) => _text(context, en, zh),
      data: thread,
      title: _localizeThreadTitle(context, thread['title']),
      subtitle: active
          ? (elapsed != null && elapsed > 0 ? _superBrainDuration(elapsed) : botName)
          : [botName, if (preview != botName) preview].where((s) => s.isNotEmpty).join(' · '),
      identity: profile == null
          ? const AppIcon(Icons.chat_bubble_outline, size: 22)
          : BotIdentity(bot: profile, size: 34),
      activeLabel: active ? _threadActivityLabel(thread) : null,
      selected: _desktopChat?.threadId == threadId && threadId.isNotEmpty,
      onOpen: () => _openConversation(thread),
      allowArchive: true,
      onAction: canEdit ? (action) => _inboxAction(thread, action, workspace) : null,
    );
  }

  Future<void> _inboxAction(Map<String, Object?> thread,
      MozeInboxAction action, String? workspace) async {
    final visit = WorkspaceScope.epoch;
    bool current() => mounted && !_brainSwitching && !_workspaceConflict &&
        visit == WorkspaceScope.epoch && workspace == _brainId && workspace == null;
    if (!current()) return;
    final id = '${thread['threadId'] ?? ''}';
    final botId = '${thread['botId'] ?? ''}';
    final groupId = '${thread['groupId'] ?? ''}';
    if (id.isEmpty || (botId.isEmpty && groupId.isEmpty)) return;
    final command = switch (action) {
      MozeInboxAction.pin || MozeInboxAction.unpin => 'pin',
      MozeInboxAction.archive => 'archive',
      MozeInboxAction.restore => 'unarchive',
      _ => null,
    };
    if (command == null) return;
    try {
      await _native.invokeMapMethod<String, Object?>('chatThreadAction', {
        'threadId': id, 'botId': botId, 'groupId': groupId,
        'action': command,
        if (command == 'pin') 'pinned': action == MozeInboxAction.pin,
      });
      if (!current()) return;
      if (action == MozeInboxAction.archive) {
        ScaffoldMessenger.of(context)
          ..hideCurrentSnackBar()
          ..showSnackBar(SnackBar(
            content: Text(_text(context, 'Conversation archived', '会话已归档')),
            duration: const Duration(seconds: 8),
            action: SnackBarAction(
              label: _text(context, 'Undo', '撤销'),
              onPressed: () { if (current()) unawaited(_inboxAction(thread, MozeInboxAction.restore, workspace)); },
            ),
          ));
      } else if (action == MozeInboxAction.restore) {
        _notice(_text(context, 'Conversation restored', '会话已恢复'));
      } else {
        final pin = action == MozeInboxAction.pin;
        _notice(_text(context, pin ? 'Conversation pinned' : 'Conversation unpinned',
            pin ? '会话已置顶' : '已取消置顶'));
      }
      unawaited(_refresh(force: true));
    } on PlatformException catch (e) {
      if (current()) _notice(e.message ?? _text(context, 'Could not update conversation.', '会话更新失败。'));
    } on MissingPluginException {
      if (current()) _notice(_text(context, 'Conversation action unavailable.', '当前不可操作会话。'));
    }
  }

  String _threadActivityLabel(Map<String, Object?> thread) {
    final threadId = '${thread['threadId'] ?? ''}';
    final turn = _chatTurnsByThread[threadId];
    return turn?.phase == 'thinking'
        ? _text(context, 'Thinking', '思考中')
        : _text(context, 'Executing', '执行中');
  }

  /// Routine runs keep their server-side threads, but they are automation
  /// activity rather than the person's conversations. Collapsed by default so
  /// "Recent conversations" stays readable.
  Widget _automationRunsSection(List<Map<String, Object?>> runs) {
    final scheme = Theme.of(context).colorScheme;
    return Card(
      margin: const EdgeInsets.only(top: 8),
      color: SurfaceLevel.card.colorOf(scheme),
      shape: const RoundedSuperellipseBorder(
          borderRadius: BorderRadius.all(Radius.circular(22))),
      child: ExpansionTile(
        shape: const Border(),
        collapsedShape: const Border(),
        leading: AppIcon(Icons.schedule_outlined, color: scheme.primary),
        title: Text(_text(context, 'Automation runs', '自动化运行')),
        subtitle: Text(_text(
            context,
            '${runs.length} routine threads, kept out of your conversations',
            '${runs.length} 个任务运行会话，不混进最近会话')),
        children: [
          for (final run in runs)
            ListTile(
              dense: true,
              contentPadding: const EdgeInsets.symmetric(horizontal: 16),
              leading: const AppIcon(Icons.play_circle_outline, size: 20),
              title: Text('${run['title'] ?? ''}',
                  maxLines: 1, overflow: TextOverflow.ellipsis),
              subtitle: Text('${run['botName'] ?? ''}'),
              trailing: const AppIcon(Icons.chevron_right),
              onTap: () => _openChat(
                  '${run['botId'] ?? ''}', '${run['threadId'] ?? ''}'),
            ),
        ],
      ),
    );
  }

  Widget _quickLink(
          String label, IconData icon, String value, VoidCallback action) =>
      Card(
        child: ElasticPress(
            child: InkWell(
          borderRadius: BorderRadius.circular(20),
          onTap: action,
          child: Padding(
            padding: const EdgeInsets.all(14),
            child: Row(children: [
              AppIcon(icon, color: Theme.of(context).colorScheme.primary),
              const SizedBox(width: 10),
              Expanded(
                  child: Text(label,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: Theme.of(context).textTheme.labelLarge)),
              Tooltip(
                message: value == _text(context, 'Unavailable', '暂不可用')
                    ? _text(
                        context,
                        'Today’s usage is temporarily unavailable.',
                        '今日用量暂不可用。')
                    : value,
                child: ConstrainedBox(
                  constraints: const BoxConstraints(maxWidth: 64),
                  child: Text(value,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: Theme.of(context)
                          .textTheme
                          .labelLarge
                          ?.copyWith(fontWeight: FontWeight.w600)),
                ),
              ),
            ]),
          ),
        )),
      );

  Widget _emptyBots() => Padding(
        padding: const EdgeInsets.fromLTRB(16, 18, 16, 18),
        child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Text(_text(context, 'Start with a bot', '创建第一个机器人'),
              style: Theme.of(context).textTheme.titleMedium),
          const SizedBox(height: 4),
          Text(
              _text(
                  context,
                  'Create a bot and its conversations will show up here.',
                  '创建机器人后，它的会话和状态会显示在这里。'),
              style: TextStyle(
                  color: Theme.of(context).colorScheme.onSurfaceVariant)),
          const SizedBox(height: 12),
          ElasticPress(
              child: FilledButton.icon(
                  onPressed: _createBot,
                  icon: const AppIcon(Icons.add),
                  label: Text(_text(context, 'Create bot', '创建机器人')))),
        ]),
      );

  Widget _inlineFailure(String message, Future<void> Function() retry) =>
      Padding(
        padding: const EdgeInsets.fromLTRB(16, 10, 16, 12),
        child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
            AppIcon(Icons.cloud_off_outlined,
                color: Theme.of(context).colorScheme.error),
            const SizedBox(width: 12),
            Expanded(
              child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(_text(context, 'Couldn’t load bots', '暂时无法加载机器人'),
                        style: Theme.of(context).textTheme.titleSmall),
                    const SizedBox(height: 3),
                    Text(_text(context, 'Check your connection and try again.',
                        '请检查连接后重试。')),
                  ]),
            ),
          ]),
          Padding(
            padding: const EdgeInsets.only(left: 32, top: 2),
            child: Row(children: [
              ElasticPress(
                  child: TextButton.icon(
                onPressed: () => unawaited(retry()),
                icon: const AppIcon(Icons.refresh),
                label: Text(_text(context, 'Try again', '重试')),
              )),
              const SizedBox(width: 8),
              ElasticPress(
                  child: ElasticPress(
                      child: TextButton(
                onPressed: () => showModalBottomSheet<void>(
                  context: context,
                  showDragHandle: true,
                  builder: (context) => Padding(
                    padding: const EdgeInsets.fromLTRB(24, 8, 24, 32),
                    child: SingleChildScrollView(
                      child: MozeSelectableText(
                        message,
                        style: const TextStyle(fontFamily: 'monospace'),
                      ),
                    ),
                  ),
                ),
                child: Text(_text(context, 'Details', '详情')),
              ))),
            ]),
          ),
        ]),
      );

  Widget _morePage() {
    final groups = <String, Widget Function()>{
      'workspace': () => Column(mainAxisSize: MainAxisSize.min, children: [
            _sectionHeader(_text(context, 'Workspace', '工作区')),
            _routeTile(
                _text(context, 'Rooms', '房间'),
                'rooms',
                Icons.forum_outlined,
                _text(context, 'Shared conversations and members', '共享会话和成员')),
            _routeTile(
                _text(context, 'Files', '文件'),
                'files',
                Icons.folder_outlined,
                _text(context, 'Your workspace documents', '工作区中的文件')),
            _routeTile(
                _text(context, 'Boards', '成果画板'),
                'boards',
                Icons.dashboard_customize_outlined,
                _text(context, 'Live notes, results and references',
                    '实时笔记、成果与参考资料')),
          ]),
      'tools': () => Column(mainAxisSize: MainAxisSize.min, children: [
            _sectionHeader(_text(context, 'Tools', '工具')),
            _routeTile(_text(context, 'Usage', '用量'), 'usage', Icons.bar_chart,
                _text(context, 'Tokens, turns and spending', 'Token、对话轮次和费用')),
          ]),
      'app': () => Column(mainAxisSize: MainAxisSize.min, children: [
            _sectionHeader(_text(context, 'App', '应用')),
            _routeTile(
                _text(context, 'Settings', '设置'),
                'settings',
                Icons.settings_outlined,
                _text(context, 'Devices, models and appearance', '设备、模型和外观')),
            _routeTile(_text(context, 'Help', '帮助'), 'help', Icons.help_outline,
                _text(context, 'Guides and diagnostics', '使用指南和诊断')),
            _routeTile(
                _text(context, 'About', '关于'),
                'about',
                Icons.info_outline,
                _text(context, 'Version, device and source', '版本、设备与源代码')),
          ]),
    };
    final rows = MozeLayoutStore.shared.config.pages['more'] ?? const [];
    return ListView(
      padding: const EdgeInsets.fromLTRB(16, 8, 16, 28),
      children: [
        for (final row in rows)
          if (row['visible'] != false && groups.containsKey(row['id']))
            groups['${row['id']}']!(),
        const SizedBox(height: 18),
      ],
    );
  }

  Widget _boardsPage() => MozeBoardsPage(
        embedded: true,
        renderMarkdown: (text) => ChatMarkdown(data: text),
        renderInteractive: _boardInteractivePreview,
        onOpenThread: _openBoardThread,
        onSendPrompt: _sendBoardPrompt,
      );

  Widget _routeTile(
          String title, String route, IconData icon, String subtitle) =>
      ElasticPress(
          child: ListTile(
        leading: AppIcon(icon),
        title: Text(title),
        subtitle: Text(subtitle),
        trailing: const AppIcon(Icons.chevron_right),
        onTap: () => _openRoute(route),
      ));

  Widget _surfaceHeader(
          _HomeSurfaceState page, List<(String, String)> filters) =>
      Padding(
        padding: const EdgeInsets.fromLTRB(16, 10, 16, 8),
        child: SegmentedButton<String>(
          showSelectedIcon: false,
          segments: filters
              .map((filter) =>
                  ButtonSegment(value: filter.$1, label: Text(filter.$2)))
              .toList(),
          selected: {page.filter},
          onSelectionChanged: (selection) =>
              setState(() => page.filter = selection.first),
        ),
      );

  Widget? _surfaceLoadingBody(_HomeSurfaceState page) {
    if (page.loading && page.snapshot.isEmpty) {
      return const Center(child: CircularProgressIndicator());
    }
    if (page.error != null && page.snapshot.isEmpty) {
      return Center(
          child: Padding(
        padding: const EdgeInsets.all(28),
        child: Column(mainAxisSize: MainAxisSize.min, children: [
          AppIcon(Icons.cloud_off_outlined,
              size: 38, color: Theme.of(context).colorScheme.error),
          const SizedBox(height: 12),
          Text(page.error!, textAlign: TextAlign.center),
          const SizedBox(height: 8),
          ElasticPress(
              child: TextButton.icon(
                  onPressed: () => unawaited(_refreshSurface(page)),
                  icon: const AppIcon(Icons.refresh),
                  label: Text(_text(context, 'Try again', '重试')))),
        ]),
      ));
    }
    return null;
  }

  Widget _inboxPage() {
    final needs = _maps(_inbox.snapshot['needsYou']);
    final activity = _maps(_inbox.snapshot['activity']);
    final allConversations = _maps(_inbox.snapshot['conversations']);
    // Routine runs are activity, not conversations: keep them out of the
    // conversation list and unread counts, and park them under their own card.
    final conversations = allConversations
        .where((item) => '${item['routineRunId'] ?? ''}'.isEmpty)
        .toList();
    final routineThreads = allConversations
        .where((item) => '${item['routineRunId'] ?? ''}'.isNotEmpty)
        .toList();
    final unreadThreads =
        conversations.where((item) => item['unread'] == true).toList();
    final workingThreads =
        conversations.where((item) => item['working'] == true).toList();
    final showNeeds = _inbox.filter == 'all' || _inbox.filter == 'needs';
    final showActivity = _inbox.filter == 'all';
    final visibleThreads = switch (_inbox.filter) {
      'unread' => unreadThreads,
      'working' => workingThreads,
      'needs' => const <Map<String, Object?>>[],
      _ => conversations,
    };
    final visibleNeeds = showNeeds ? needs : const <Map<String, Object?>>[];
    final visibleActivity =
        showActivity ? activity : const <Map<String, Object?>>[];
    final empty = !_layoutVisible('messages') ||
        (visibleNeeds.isEmpty &&
            visibleActivity.isEmpty &&
            visibleThreads.isEmpty);
    return Column(children: [
      AppBar(
        primary: false,
        automaticallyImplyLeading: false,
        title: Text(_text(context, 'Inbox', '收件箱')),
        actions: [
          _mozePageEditAction(context, 'inbox', onChanged: () {
            if (mounted) setState(() {});
          }),
          ElasticPress(
              child: ElasticPress(
                  child: IconButton(
                      tooltip: _text(context, 'Refresh', '刷新'),
                      onPressed: () => unawaited(_refreshSurface(_inbox)),
                      icon: const AppIcon(Icons.refresh)))),
          if ((_inbox.snapshot['unreadCount'] as num? ?? 0) > 0)
            ElasticPress(
                child: ElasticPress(
                    child: IconButton(
                        tooltip: _text(context, 'Mark all read', '全部标为已读'),
                        onPressed: () async {
                          try {
                            await _native
                                .invokeMethod<void>('markAllInboxRead');
                            await _refreshSurface(_inbox);
                          } catch (_) {
                            if (!mounted) return;
                            _notice(_text(context,
                                'Could not update the inbox.', '收件箱更新失败。'));
                          }
                        },
                        icon: const AppIcon(Icons.done_all)))),
        ],
      ),
      if (_layoutVisible('filters'))
        _surfaceHeader(_inbox, [
          ('all', _text(context, 'All', '全部')),
          ('needs', _text(context, 'Needs you', '待处理')),
          ('unread', _text(context, 'Unread', '未读')),
          ('working', _text(context, 'Running', '运行中')),
        ]),
      Expanded(
          child: _surfaceLoadingBody(_inbox) ??
              (empty
                  ? Center(
                      child: Padding(
                      padding: const EdgeInsets.all(28),
                      child: Text(
                          _text(
                              context,
                              'Nothing needs your attention right now.',
                              '目前没有需要处理的事项。'),
                          textAlign: TextAlign.center,
                          style: TextStyle(
                              color: Theme.of(context)
                                  .colorScheme
                                  .onSurfaceVariant)),
                    ))
                  : RefreshIndicator(
                      onRefresh: () => _refreshSurface(_inbox),
                      child: ListView(
                          padding: const EdgeInsets.fromLTRB(16, 0, 16, 24),
                          children: [
                            if (_layoutVisible('messages') &&
                                visibleNeeds.isNotEmpty) ...[
                              _sectionHeader(
                                  _text(context, 'Needs you', '待处理')),
                              for (final (index, row) in visibleNeeds.indexed)
                                WorkbenchGroupRow(
                                  index: index,
                                  count: visibleNeeds.length,
                                  indent: 72,
                                  child: _inboxRow(row),
                                ),
                            ],
                            if (_layoutVisible('messages') &&
                                visibleActivity.isNotEmpty) ...[
                              _sectionHeader(_text(context, 'Activity', '动态')),
                              for (final (index, row) in visibleActivity.indexed)
                                WorkbenchGroupRow(
                                  index: index,
                                  count: visibleActivity.length,
                                  indent: 72,
                                  child: _inboxRow(row),
                                ),
                            ],
                            if (_layoutVisible('messages') &&
                                visibleThreads.isNotEmpty) ...[
                              _sectionHeader(
                                  _text(context, 'Conversations', '会话')),
                              for (final (index, row) in visibleThreads.indexed)
                                WorkbenchGroupRow(
                                  index: index,
                                  count: visibleThreads.length,
                                  indent: 72,
                                  child: _inboxRow(row),
                                ),
                            ],
                            if (_layoutVisible('messages') &&
                                routineThreads.isNotEmpty &&
                                _inbox.filter == 'all')
                              _routineRunsCard(routineThreads),
                          ]),
                    ))),
    ]);
  }

  /// Routine-run threads share the inbox feed but are not conversations the
  /// person is having; collapse them so the list stays about real threads.
  Widget _routineRunsCard(List<Map<String, Object?>> runs) {
    final scheme = Theme.of(context).colorScheme;
    return Card(
      margin: const EdgeInsets.only(top: 12),
      color: SurfaceLevel.card.colorOf(scheme),
      shape: const RoundedSuperellipseBorder(
          borderRadius: BorderRadius.all(Radius.circular(22))),
      child: ExpansionTile(
        shape: const Border(),
        collapsedShape: const Border(),
        leading: AppIcon(Icons.schedule_outlined, color: scheme.primary),
        title: Text(_text(context, 'Automation runs', '自动化运行')),
        subtitle: Text(_text(
            context,
            '${runs.length} routine threads, kept out of your conversations',
            '${runs.length} 个任务运行会话，不混进会话列表')),
        children: [
          for (final run in runs)
            _inboxRow({
              ...run,
              'kind': 'conversation',
            }),
        ],
      ),
    );
  }

  Widget _inboxRow(Map<String, Object?> item) {
    final isActivity =
        item.containsKey('kind') && !item.containsKey('ownerKind');
    final ownerName = '${item['fromName'] ?? item['ownerName'] ?? ''}';
    final unread = item['unread'] == true;
    final botId = '${item['botId'] ?? ''}';
    final bot = _bots.where((entry) => entry['id'] == botId).firstOrNull;
    return ElasticPress(
        child: ListTile(
      leading: bot != null
          ? BotIdentity(bot: bot, size: 40)
          : AppIcon(
              isActivity ? Icons.notifications_none : Icons.chat_bubble_outline,
              color: unread ? Theme.of(context).colorScheme.primary : null),
      title: Text('${item['title'] ?? _text(context, 'Conversation', '会话')}',
          maxLines: 1, overflow: TextOverflow.ellipsis),
      subtitle: Text('${item['text'] ?? ownerName}',
          maxLines: 2, overflow: TextOverflow.ellipsis),
      trailing: isActivity && unread
          ? IconButton(
              tooltip: _text(context, 'Mark read', '标为已读'),
              icon: const AppIcon(Icons.done),
              onPressed: () async {
                try {
                  await _native.invokeMethod<void>(
                      'markInboxRowRead', {'id': item['id']});
                  await _refreshSurface(_inbox);
                } catch (_) {
                  if (!mounted) return;
                  _notice(_text(context, 'Could not mark read.', '标记已读失败。'));
                }
              })
          : const AppIcon(Icons.chevron_right),
      onTap: () {
        if (isActivity) {
          final botId = '${item['botId'] ?? ''}';
          if (botId.isNotEmpty) {
            unawaited(_openChat(botId, item['threadId'] as String?));
          }
        } else {
          unawaited(_openConversation(item));
        }
      },
    ));
  }

  Widget _routinesPage() {
    final routines = _maps(_tasks.snapshot['routines']).toList()
      ..sort((left, right) {
        final leftAt = (left['nextAt'] as num?)?.toInt() ?? 0;
        final rightAt = (right['nextAt'] as num?)?.toInt() ?? 0;
        if (leftAt == 0 && rightAt != 0) return 1;
        if (rightAt == 0 && leftAt != 0) return -1;
        return leftAt.compareTo(rightAt);
      });
    final visible = switch (_tasks.filter) {
      'enabled' => routines.where((item) => item['enabled'] == true).toList(),
      'paused' => routines.where((item) => item['enabled'] != true).toList(),
      _ => routines,
    };
    final runs = _maps(_tasks.snapshot['runs']).take(8).toList();
    final sections = <String, List<Widget>>{
      'routines': visible.map(_routineRow).toList(),
      'runs': [
        if (runs.isNotEmpty) ...[
          _sectionHeader(_text(context, 'Recent runs', '最近运行')),
          ...runs.map((run) => ElasticPress(
                  child: ElasticPress(
                      child: ListTile(
                leading: AppIcon(run['status'] == 'failed'
                    ? Icons.error_outline
                    : Icons.history),
                title: Text('${run['routineName'] ?? 'Task'}',
                    maxLines: 1, overflow: TextOverflow.ellipsis),
                subtitle: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(_routineRunStatus(context, run['status'])),
                      if ('${run['error'] ?? ''}'.isNotEmpty)
                        MozeSelectableText('${run['error']}',
                            style: Theme.of(context).textTheme.bodySmall),
                    ]),
                trailing: _runCanStop(run)
                    ? IconButton(
                        tooltip: _text(context, 'Stop run', '停止运行'),
                        onPressed: () => unawaited(_stopRoutineRun(run)),
                        icon: const AppIcon(Icons.stop_circle_outlined))
                    : const AppIcon(Icons.chevron_right),
                onTap: () => _openRunThread(run),
              )))),
        ],
      ],
    };
    final taskRows = MozeLayoutStore.shared.config.pages['tasks'] ?? const [];
    final hasContent = (_layoutVisible('routines') && visible.isNotEmpty) ||
        (_layoutVisible('runs') && runs.isNotEmpty);
    return Column(children: [
      AppBar(
        primary: false,
        automaticallyImplyLeading: false,
        title: Text(_text(context, 'Tasks', '任务')),
        actions: [
          IconButton(
            tooltip: _text(context, 'Run calendar', '运行日历'),
            icon: const AppIcon(Icons.calendar_month_outlined),
            onPressed: () => openMozeRunCalendar(context, _tasks.snapshot, _openRunThread),
          ),
          _mozePageEditAction(context, 'tasks', onChanged: () {
            if (mounted) setState(() {});
          }),
          ElasticPress(
              child: ElasticPress(
                  child: IconButton(
                      tooltip:
                          _text(context, 'Webhook triggers', 'Webhook 触发器'),
                      onPressed: () => Navigator.of(context).push<void>(
                          MaterialPageRoute(
                              builder: (_) => WebhookTasksPage(
                                  bots: _bots,
                                  onOpenThread: (botId, threadId) =>
                                      _openChat(botId, threadId)))),
                      icon: const AppIcon(Icons.bolt_outlined)))),
          ElasticPress(
              child: ElasticPress(
                  child: IconButton(
                      tooltip: _text(context, 'Refresh', '刷新'),
                      onPressed: () => unawaited(_refreshSurface(_tasks)),
                      icon: const AppIcon(Icons.refresh)))),
          ElasticPress(
              child: ElasticPress(
                  child: IconButton(
                      tooltip: _text(context, 'New routine', '新建任务'),
                      onPressed: () => _editRoutine(),
                      icon: const AppIcon(Icons.add)))),
        ],
      ),
      if (_layoutVisible('filters'))
        _surfaceHeader(_tasks, [
          ('all', _text(context, 'All', '全部')),
          ('enabled', _text(context, 'Enabled', '已启用')),
          ('paused', _text(context, 'Paused', '已暂停')),
        ]),
      Expanded(
          child: _surfaceLoadingBody(_tasks) ??
              (!hasContent
                  ? Center(
                      child: Padding(
                      padding: const EdgeInsets.all(28),
                      child: Column(mainAxisSize: MainAxisSize.min, children: [
                        Text(
                            _text(
                                context,
                                routines.isEmpty
                                    ? 'No routines yet.'
                                    : 'No tasks in this filter.',
                                routines.isEmpty ? '还没有自动任务。' : '此筛选下没有任务。'),
                            textAlign: TextAlign.center),
                        const SizedBox(height: 12),
                        ElasticPress(
                            child: FilledButton.icon(
                                onPressed: () => _editRoutine(),
                                icon: const AppIcon(Icons.add),
                                label: Text(
                                    _text(context, 'Create task', '创建任务')))),
                      ]),
                    ))
                  : RefreshIndicator(
                      onRefresh: () => _refreshSurface(_tasks),
                      child: ListView(
                          padding: const EdgeInsets.fromLTRB(16, 0, 16, 24),
                          children: [
                            for (final row in taskRows)
                              if (row['visible'] != false &&
                                  sections.containsKey(row['id']))
                                ...sections['${row['id']}']!,
                          ]),
                    ))),
    ]);
  }

  /// Open the conversation a routine run wrote into. Runs in a room have no
  /// Flutter room chat route yet, so those still hand off to the native page.
  Future<void> _openRunThread(Map<String, Object?> run) async {
    final threadId = '${run['threadId'] ?? ''}';
    if (threadId.isEmpty) return;
    final routineId = '${run['routineId'] ?? ''}';
    final routine = _maps(_tasks.snapshot['routines'])
        .where((item) => '${item['id'] ?? ''}' == routineId)
        .firstOrNull;
    final botId = '${routine?['botId'] ?? ''}';
    final groupId = '${routine?['groupId'] ?? run['groupId'] ?? ''}';
    if (botId.isEmpty && groupId.isEmpty) {
      await _openLegacyRoute('routines');
      return;
    }
    if (botId.isEmpty && groupId.isNotEmpty) {
      await Navigator.of(context).push<void>(MaterialPageRoute(
        builder: (_) => FlutterChatPage(groupId: groupId, threadId: threadId),
      ));
      return;
    }
    await _openChat(botId, threadId);
  }

  bool _runCanStop(Map<String, Object?> run) =>
      run['status'] == 'queued' || run['status'] == 'running';

  Future<void> _stopRoutineRun(Map<String, Object?> run) async {
    final id = '${run['id'] ?? ''}';
    if (id.isEmpty) return;
    try {
      await _native.invokeMethod<void>('cancelRoutineRun', {'id': id});
      await _refreshSurface(_tasks);
    } on PlatformException catch (error) {
      if (mounted) {
        _notice(error.message ??
            _text(context, 'Task could not be stopped.', '任务无法停止。'));
      }
    }
  }

  Future<void> _showRoutineHistory(Map<String, Object?> routine) async {
    final routineId = '${routine['id'] ?? ''}';
    final runs = _maps(_tasks.snapshot['runs'])
        .where((run) => '${run['routineId'] ?? ''}' == routineId)
        .toList();
    await showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      showDragHandle: true,
      builder: (sheetContext) => SafeArea(
        child: DraggableScrollableSheet(
          expand: false,
          initialChildSize: .62,
          maxChildSize: .92,
          builder: (context, controller) => ListView(
            controller: controller,
            padding: const EdgeInsets.fromLTRB(20, 0, 20, 24),
            children: [
              Text('${routine['name'] ?? _text(context, 'Task', '任务')}',
                  style: Theme.of(context).textTheme.titleLarge),
              const SizedBox(height: 6),
              Text(
                  '${routine['target'] ?? ''} · ${routine['enabled'] == true ? _text(context, 'Enabled', '已启用') : _text(context, 'Paused', '已暂停')}',
                  style: Theme.of(context).textTheme.bodySmall?.copyWith(
                      color: Theme.of(context).colorScheme.onSurfaceVariant)),
              if ('${routine['prompt'] ?? ''}'.trim().isNotEmpty) ...[
                const SizedBox(height: 12),
                Text('${routine['prompt']}',
                    maxLines: 4,
                    overflow: TextOverflow.ellipsis,
                    style: Theme.of(context).textTheme.bodyMedium),
              ],
              const SizedBox(height: 8),
              Row(children: [
                FilledButton.tonalIcon(
                    onPressed: () async {
                      Navigator.pop(sheetContext);
                      try {
                        await _native.invokeMethod<void>(
                            'runRoutine', {'id': routineId});
                        await _refreshSurface(_tasks);
                      } catch (_) {
                        if (!mounted) return;
                        _notice(_text(
                            context, 'Task could not be started.', '任务启动失败。'));
                      }
                    },
                    icon: const AppIcon(Icons.play_arrow),
                    label: Text(_text(context, 'Run now', '立即运行'))),
                const SizedBox(width: 8),
                TextButton.icon(
                    onPressed: () {
                      Navigator.pop(sheetContext);
                      unawaited(
                          Navigator.of(context).push<void>(MaterialPageRoute(
                        builder: (_) => MozeBoardsPage(
                          routineId: routineId,
                          renderMarkdown: (text) => ChatMarkdown(data: text),
                          renderInteractive: _boardInteractivePreview,
                          onOpenThread: _openBoardThread,
                          onSendPrompt: _sendBoardPrompt,
                        ),
                      )));
                    },
                    icon: const AppIcon(Icons.dashboard_customize_outlined),
                    label: Text(_text(context, 'Boards', '成果画板'))),
                const SizedBox(width: 8),
                TextButton.icon(
                    onPressed: () {
                      Navigator.pop(sheetContext);
                      unawaited(_editRoutine(routine));
                    },
                    icon: const AppIcon(Icons.edit_outlined),
                    label: Text(_text(context, 'Edit', '编辑'))),
              ]),
              const SizedBox(height: 12),
              _sectionHeader(_text(context, 'Run history', '运行历史'),
                  action: _text(context, 'Refresh', '刷新'),
                  icon: Icons.refresh,
                  onPressed: () => unawaited(_refreshSurface(_tasks))),
              if (runs.isEmpty)
                Padding(
                    padding: const EdgeInsets.symmetric(vertical: 16),
                    child: Text(
                        _text(context, 'No runs recorded yet.', '还没有运行记录。'),
                        style: TextStyle(
                            color: Theme.of(context)
                                .colorScheme
                                .onSurfaceVariant)))
              else
                for (final run in runs)
                  ListTile(
                    dense: true,
                    contentPadding: EdgeInsets.zero,
                    leading: AppIcon(run['status'] == 'failed'
                        ? Icons.error_outline
                        : run['status'] == 'missed'
                            ? Icons.schedule_outlined
                            : Icons.check_circle_outline),
                    title: Text(_routineRunStatus(context, run['status'])),
                    subtitle: MozeSelectableText([
                      if (_formatRunTime(run['startedAt']).isNotEmpty)
                        _formatRunTime(run['startedAt']),
                      if ('${run['error'] ?? ''}'.isNotEmpty) '${run['error']}',
                    ].join(' · ')),
                    trailing: Row(mainAxisSize: MainAxisSize.min, children: [
                      IconButton(
                        tooltip: _text(context, 'Open result board', '打开成果画板'),
                        onPressed: () {
                          Navigator.pop(sheetContext);
                          unawaited(Navigator.of(context)
                              .push<void>(MaterialPageRoute(
                            builder: (_) => MozeBoardsPage(
                              routineId: routineId,
                              renderMarkdown: (text) =>
                                  ChatMarkdown(data: text),
                              renderInteractive: _boardInteractivePreview,
                              onOpenThread: _openBoardThread,
                              onSendPrompt: _sendBoardPrompt,
                            ),
                          )));
                        },
                        icon: const AppIcon(Icons.dashboard_outlined),
                      ),
                      if (_runCanStop(run))
                        IconButton(
                          tooltip: _text(context, 'Stop run', '停止运行'),
                          onPressed: () => unawaited(_stopRoutineRun(run)),
                          icon: const AppIcon(Icons.stop_circle_outlined),
                        )
                      else
                        const AppIcon(Icons.chevron_right),
                    ]),
                    onTap: () async {
                      Navigator.pop(sheetContext);
                      await _openRunThread(run);
                    },
                  ),
            ],
          ),
        ),
      ),
    );
  }

  String _formatRunTime(Object? value) {
    final at = (value as num?)?.toInt() ?? 0;
    if (at <= 0) return '';
    final time = DateTime.fromMillisecondsSinceEpoch(at).toLocal();
    return '${time.month}/${time.day} ${time.hour.toString().padLeft(2, '0')}:${time.minute.toString().padLeft(2, '0')}';
  }

  String _routineRunStatus(BuildContext context, Object? raw) {
    final status = '${raw ?? ''}'.toLowerCase();
    return switch (status) {
      'queued' => _text(context, 'Queued', '排队中'),
      'running' => _text(context, 'Running', '运行中'),
      'completed' ||
      'complete' ||
      'succeeded' =>
        _text(context, 'Completed', '已完成'),
      'failed' => _text(context, 'Failed', '失败'),
      'missed' => _text(context, 'Missed', '错过'),
      'waiting' => _text(context, 'Needs attention', '等待处理'),
      'stopped' ||
      'cancelled' ||
      'canceled' =>
        _text(context, 'Stopped', '已停止'),
      _ => status,
    };
  }

  Widget _routineRow(Map<String, Object?> item) {
    final nextAt = (item['nextAt'] as num?)?.toInt() ?? 0;
    final nextRun = nextAt > 0
        ? DateTime.fromMillisecondsSinceEpoch(nextAt).toLocal()
        : null;
    final type = '${item['scheduleType'] ?? 'once'}';
    const daysEn = ['Su', 'Mo', 'Tu', 'We', 'Th', 'Fr', 'Sa'];
    const daysZh = ['日', '一', '二', '三', '四', '五', '六'];
    final weekdays = item['weekdays'] is List
        ? (item['weekdays'] as List)
            .whereType<num>()
            .map((day) => day.toInt())
            .toList()
        : const <int>[];
    final days = weekdays.length < 7 && weekdays.isNotEmpty
        ? weekdays
            .map((day) => _text(context, daysEn[day % 7], daysZh[day % 7]))
            .join(', ')
        : '';
    final trigger = switch (type) {
      'daily' => days.isEmpty
          ? _text(context, 'Daily at ${item['scheduleTime'] ?? ''}',
              '每天 ${item['scheduleTime'] ?? ''}')
          : _text(context, '$days at ${item['scheduleTime'] ?? ''}',
              '每周 $days ${item['scheduleTime'] ?? ''}'),
      'interval' => _text(context, 'Every ${item['everyMinutes'] ?? 0} minutes',
          '每 ${item['everyMinutes'] ?? 0} 分钟'),
      'once' => _text(context, 'One time', '单次'),
      'cron' =>
        'Cron · ${item['cronExpression'] ?? ''} · ${item['cronTimeZone'] ?? ''}',
      'limit_reset' => _text(
          context,
          'On ${item['limitEngine'] ?? 'engine'} reset',
          '引擎 ${item['limitEngine'] ?? ''} 重置时'),
      _ => type,
    };
    final nextLabel = nextRun == null
        ? _text(context, 'No next run', '无下次运行时间')
        : _text(
            context,
            'Next ${nextRun.month}/${nextRun.day} ${nextRun.hour.toString().padLeft(2, '0')}:${nextRun.minute.toString().padLeft(2, '0')}',
            '下次 ${nextRun.month}/${nextRun.day} ${nextRun.hour.toString().padLeft(2, '0')}:${nextRun.minute.toString().padLeft(2, '0')}');
    return ElasticPress(
        child: ListTile(
      contentPadding: const EdgeInsets.symmetric(horizontal: 8),
      leading: AppIcon(item['needsYou'] == true
          ? Icons.error_outline
          : Icons.schedule_outlined),
      title: Text('${item['name'] ?? _text(context, 'Routine', '任务')}',
          maxLines: 1, overflow: TextOverflow.ellipsis),
      subtitle: Text(
          '${item['target'] ?? ''} · $trigger · $nextLabel${item['lastStatus'] == null ? '' : ' · ${_routineRunStatus(context, item['lastStatus'])}'}',
          maxLines: 2,
          overflow: TextOverflow.ellipsis),
      trailing: Row(mainAxisSize: MainAxisSize.min, children: [
        IconButton(
            tooltip: _text(context, 'Run history', '运行历史'),
            visualDensity: VisualDensity.compact,
            onPressed: () => _showRoutineHistory(item),
            icon: const AppIcon(Icons.history)),
        Switch.adaptive(
            value: item['enabled'] == true,
            onChanged: (enabled) async {
              try {
                await _native.invokeMethod<void>('setRoutineEnabled',
                    {'id': item['id'], 'enabled': enabled});
                await _refreshSurface(_tasks);
              } catch (_) {
                if (!mounted) return;
                _notice(
                    _text(context, 'Task could not be updated.', '任务更新失败。'));
              }
            }),
      ]),
      onTap: () => _editRoutine(item),
    ));
  }
}

class RoutineEditorPage extends StatefulWidget {
  const RoutineEditorPage(
      {required this.bots, required this.timeZone, this.routine, super.key});
  final List<Map<String, Object?>> bots;
  final String timeZone;
  final Map<String, Object?>? routine;

  @override
  State<RoutineEditorPage> createState() => _RoutineEditorPageState();
}

class _RoutineEditorPageState extends State<RoutineEditorPage> {
  late final TextEditingController _name;
  late final TextEditingController _prompt;
  late final TextEditingController _time;
  late final TextEditingController _interval;
  late final TextEditingController _cron;
  late final TextEditingController _limitEngine;
  late final TextEditingController _duration;
  late final TextEditingController _timeout;
  String _botId = '';
  String _runOn = 'maus';
  String _scheduleType = 'daily';
  String _overlap = 'skip';
  String _limitRepeat = 'once';
  String _cronTimeZone = 'UTC';
  bool _continuity = false;
  bool _sameConversation = false;
  bool _runOnStartup = false;
  bool _showAdvanced = false;
  DateTime _onceAt = DateTime.now().add(const Duration(hours: 1));
  final Set<int> _weekdays = {0, 1, 2, 3, 4, 5, 6};
  late final List<Map<String, Object?>> _attachments;
  bool _attachmentsBusy = false;
  String? _attachmentError;
  static const _dayNamesEn = ['Su', 'Mo', 'Tu', 'We', 'Th', 'Fr', 'Sa'];
  static const _dayNamesZh = ['日', '一', '二', '三', '四', '五', '六'];

  @override
  void initState() {
    super.initState();
    final source = widget.routine ?? const <String, Object?>{};
    _attachments = _maps(source['attachments'])
        .map((item) => Map<String, Object?>.from(item))
        .toList();
    _name = TextEditingController(text: '${source['name'] ?? ''}');
    _prompt = TextEditingController(text: '${source['prompt'] ?? ''}');
    _time = TextEditingController(text: '${source['scheduleTime'] ?? '09:00'}');
    _interval = TextEditingController(text: '${source['everyMinutes'] ?? 60}');
    _cron = TextEditingController(
        text: '${source['cronExpression'] ?? '0 9 * * *'}');
    _limitEngine =
        TextEditingController(text: '${source['limitEngine'] ?? 'opencode'}');
    _duration =
        TextEditingController(text: '${source['durationMinutes'] ?? 30}');
    _timeout =
        TextEditingController(text: '${source['timeoutMinutes'] ?? 120}');
    _botId =
        '${source['botId'] ?? (widget.bots.isEmpty ? '' : widget.bots.first['id'])}';
    _runOn = '${source['runOn'] ?? 'maus'}';
    final schedule = '${source['scheduleType'] ?? 'daily'}';
    _scheduleType =
        ['daily', 'interval', 'cron', 'once', 'limit_reset'].contains(schedule)
            ? schedule
            : 'daily';
    _overlap = '${source['overlap'] ?? 'skip'}';
    _limitRepeat = '${source['limitRepeat'] ?? 'once'}';
    _cronTimeZone = '${source['cronTimeZone'] ?? widget.timeZone}';
    _continuity = source['continuity'] == true;
    _sameConversation = source['sameConversation'] == true;
    _runOnStartup = source['runOnStartup'] == true;
    final weekdays = source['weekdays'];
    if (weekdays is List && weekdays.isNotEmpty) {
      _weekdays
        ..clear()
        ..addAll(weekdays.whereType<num>().map((day) => day.toInt()));
    }
    final at = source['scheduleAt'] as num? ?? 0;
    if (at > 0) _onceAt = DateTime.fromMillisecondsSinceEpoch(at.toInt());
  }

  @override
  void dispose() {
    _name.dispose();
    _prompt.dispose();
    _time.dispose();
    _interval.dispose();
    _cron.dispose();
    _limitEngine.dispose();
    _duration.dispose();
    _timeout.dispose();
    super.dispose();
  }

  Future<void> _chooseOnce() async {
    final date = await showDatePicker(
        context: context,
        firstDate: DateTime.now(),
        lastDate: DateTime.now().add(const Duration(days: 3650)),
        initialDate: _onceAt);
    if (date == null || !mounted) return;
    final time = await showTimePicker(
        context: context, initialTime: TimeOfDay.fromDateTime(_onceAt));
    if (time == null || !mounted) return;
    setState(() => _onceAt =
        DateTime(date.year, date.month, date.day, time.hour, time.minute));
  }

  Future<void> _addAttachments() async {
    if (_attachmentsBusy) return;
    setState(() {
      _attachmentsBusy = true;
      _attachmentError = null;
    });
    try {
      final added =
          await _native.invokeListMethod<Object?>('pickRoutineAttachments');
      if (!mounted) return;
      setState(() {
        _attachments.addAll(
            _maps(added).map((item) => Map<String, Object?>.from(item)));
        _attachmentsBusy = false;
      });
    } on PlatformException catch (error) {
      if (mounted)
        setState(() {
          _attachmentsBusy = false;
          _attachmentError = error.message ?? 'Files could not be attached.';
        });
    }
  }

  void _save() {
    if (_name.text.trim().isEmpty ||
        _prompt.text.trim().isEmpty ||
        _botId.isEmpty) {
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(
          content: Text(_text(context, 'Add a name, instructions, and a bot.',
              '请填写名称、任务说明并选择机器人。'))));
      return;
    }
    final minutes = int.tryParse(_interval.text) ?? 60;
    final schedule = switch (_scheduleType) {
      'once' => <String, Object?>{
          'type': 'once',
          'at': _onceAt.millisecondsSinceEpoch
        },
      'interval' => <String, Object?>{
          'type': 'interval',
          'everyMinutes': minutes.clamp(5, 10080),
          'anchorAt': DateTime.now().millisecondsSinceEpoch
        },
      'cron' => <String, Object?>{
          'type': 'cron',
          'expression': _cron.text.trim(),
          'timeZone': _cronTimeZone
        },
      'limit_reset' => <String, Object?>{
          'type': 'limit_reset',
          'engine': _limitEngine.text.trim(),
          'repeat': _limitRepeat,
        },
      _ => <String, Object?>{
          'type': 'daily',
          'time': _time.text.trim(),
          'weekdays': _weekdays.toList()..sort()
        },
    };
    final isRoomGoal = widget.routine?['targetType'] == 'room-goal';
    Navigator.pop<Map<String, Object?>>(context, {
      'name': _name.text.trim(),
      'prompt': _prompt.text.trim(),
      if (!isRoomGoal) 'botId': _botId,
      if (isRoomGoal) 'target': 'room-goal',
      if (isRoomGoal && widget.routine?['groupId'] != null)
        'groupId': widget.routine!['groupId'],
      'runOn': _runOn,
      'durationMinutes': (int.tryParse(_duration.text) ?? 30).clamp(1, 1440),
      if (_timeout.text.trim().isNotEmpty)
        'timeoutMinutes': (int.tryParse(_timeout.text) ?? 120).clamp(5, 1440),
      'schedule': schedule,
      'attachments': _attachments,
      'overlap': _overlap,
      'continuity': _continuity,
      'sameConversation': _sameConversation,
      'runOnStartup': _runOnStartup,
    });
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(
          leading: const BackButton(),
          title: Text(_text(
              context,
              widget.routine == null ? 'New task' : 'Edit task',
              widget.routine == null ? '新建任务' : '编辑任务')),
          actions: [
            ElasticPress(
                child: ElasticPress(
                    child: TextButton(
                        onPressed: _save,
                        child: Text(_text(context, 'Save', '保存')))))
          ]),
      body: ListView(
          padding: EdgeInsets.fromLTRB(
              16, 8, 16, 28 + MediaQuery.paddingOf(context).bottom),
          children: [
            TextField(
                controller: _name,
                textCapitalization: TextCapitalization.sentences,
                decoration: InputDecoration(
                    labelText: _text(context, 'Name', '名称'),
                    border: const OutlineInputBorder())),
            const SizedBox(height: 14),
            TextField(
                controller: _prompt,
                minLines: 4,
                maxLines: 10,
                textCapitalization: TextCapitalization.sentences,
                decoration: InputDecoration(
                    labelText: _text(context, 'Instructions', '任务提示词'),
                    helperText: _text(context,
                        'What should the bot do each time?', '说明机器人每次运行要做什么。'),
                    alignLabelWithHint: true,
                    border: const OutlineInputBorder())),
            const SizedBox(height: 22),
            Text(_text(context, 'Run target', '执行目标'),
                style: Theme.of(context).textTheme.titleMedium),
            const SizedBox(height: 8),
            if (widget.routine?['targetType'] == 'room-goal')
              ElasticPress(
                  child: ElasticPress(
                      child: ListTile(
                leading: const AppIcon(Icons.forum_outlined),
                title: Text(_text(context, 'Room goal', '房间目标')),
                subtitle: Text(
                    '${widget.routine?['target'] ?? _text(context, 'Room', '房间')}'),
              )))
            else
              DropdownButtonFormField<String>(
                  initialValue: widget.bots.any((bot) => bot['id'] == _botId)
                      ? _botId
                      : null,
                  decoration: InputDecoration(
                      labelText: _text(context, 'Bot', '机器人'),
                      border: const OutlineInputBorder()),
                  items: [
                    for (final bot in widget.bots)
                      DropdownMenuItem(
                          value: '${bot['id']}', child: Text('${bot['name']}'))
                  ],
                  onChanged: (value) {
                    if (value != null) setState(() => _botId = value);
                  }),
            const SizedBox(height: 10),
            SegmentedButton<String>(
                showSelectedIcon: false,
                segments: [
                  ButtonSegment(
                      value: 'maus',
                      label: Text(_text(context, 'This device', '本机'))),
                  ButtonSegment(
                      value: 'cloud',
                      label: Text(_text(context, 'Cloud', '云端')))
                ],
                selected: {_runOn},
                onSelectionChanged: (value) =>
                    setState(() => _runOn = value.first)),
            const SizedBox(height: 22),
            Text(_text(context, 'Trigger', '触发条件'),
                style: Theme.of(context).textTheme.titleMedium),
            const SizedBox(height: 8),
            DropdownButtonFormField<String>(
                initialValue: _scheduleType,
                decoration: InputDecoration(
                    labelText: _text(context, 'Schedule type', '计划类型'),
                    border: const OutlineInputBorder()),
                items: [
                  DropdownMenuItem(
                      value: 'daily',
                      child: Text(
                          _text(context, 'Daily or selected days', '每天或指定日期'))),
                  DropdownMenuItem(
                      value: 'interval',
                      child: Text(_text(context, 'Every interval', '按间隔运行'))),
                  DropdownMenuItem(
                      value: 'once',
                      child: Text(_text(context, 'Once', '单次运行'))),
                  DropdownMenuItem(value: 'cron', child: const Text('Cron')),
                  DropdownMenuItem(
                      value: 'limit_reset',
                      child: Text(_text(context, 'On engine reset', '引擎重置时'))),
                ],
                onChanged: (value) {
                  if (value != null) setState(() => _scheduleType = value);
                }),
            const SizedBox(height: 12),
            if (_scheduleType == 'daily') ...[
              TextField(
                  controller: _time,
                  keyboardType: TextInputType.datetime,
                  decoration: InputDecoration(
                      labelText:
                          _text(context, 'Local time (HH:MM)', '本地时间（HH:MM）'),
                      border: const OutlineInputBorder())),
              const SizedBox(height: 8),
              Wrap(spacing: 6, children: [
                for (var day = 0; day < 7; day++)
                  ElasticPress(
                      child: ElasticPress(
                          child: FilterChip(
                              label: Text(_text(
                                  context, _dayNamesEn[day], _dayNamesZh[day])),
                              selected: _weekdays.contains(day),
                              onSelected: (selected) => setState(() {
                                    if (selected) {
                                      _weekdays.add(day);
                                    } else if (_weekdays.length > 1) {
                                      _weekdays.remove(day);
                                    }
                                  }))))
              ]),
            ],
            if (_scheduleType == 'interval')
              TextField(
                  controller: _interval,
                  keyboardType: TextInputType.number,
                  decoration: InputDecoration(
                      labelText:
                          _text(context, 'Minutes between runs', '运行间隔（分钟）'),
                      border: const OutlineInputBorder())),
            if (_scheduleType == 'once')
              ElasticPress(
                  child: OutlinedButton.icon(
                      onPressed: _chooseOnce,
                      icon: const AppIcon(Icons.calendar_month_outlined),
                      label:
                          Text(_onceAt.toLocal().toString().substring(0, 16)))),
            if (_scheduleType == 'cron')
              TextField(
                  controller: _cron,
                  decoration: InputDecoration(
                      labelText: _text(context, 'Cron expression', 'Cron 表达式'),
                      helperText: _text(
                          context, 'Uses the device time zone.', '使用本机时区。'),
                      border: const OutlineInputBorder())),
            if (_scheduleType == 'limit_reset') ...[
              TextField(
                  controller: _limitEngine,
                  decoration: InputDecoration(
                      labelText: _text(context, 'Engine', '引擎'),
                      border: const OutlineInputBorder())),
              const SizedBox(height: 10),
              SegmentedButton<String>(
                  showSelectedIcon: false,
                  segments: [
                    ButtonSegment(
                        value: 'once',
                        label: Text(_text(context, 'Once', '一次'))),
                    ButtonSegment(
                        value: 'every_reset',
                        label: Text(_text(context, 'Every reset', '每次重置'))),
                  ],
                  selected: {_limitRepeat},
                  onSelectionChanged: (value) =>
                      setState(() => _limitRepeat = value.first)),
            ],
            const SizedBox(height: 16),
            Text(_text(context, 'Attachments', '附件'),
                style: Theme.of(context).textTheme.titleMedium),
            const SizedBox(height: 4),
            Text(
                _text(
                    context, 'Files are uploaded to this task.', '文件会上传到此任务。'),
                style: Theme.of(context).textTheme.bodySmall),
            if (_attachmentsBusy)
              const Padding(
                  padding: EdgeInsets.symmetric(vertical: 12),
                  child: LinearProgressIndicator()),
            if (_attachmentError != null)
              Text(_attachmentError!,
                  style: TextStyle(color: Theme.of(context).colorScheme.error)),
            ElasticPress(
              child: OutlinedButton.icon(
                onPressed: _attachmentsBusy ? null : _addAttachments,
                icon: const AppIcon(Icons.attach_file),
                label: Text(_text(context, 'Add files', '添加文件')),
              ),
            ),
            if (_attachments.isNotEmpty) ...[
              const SizedBox(height: 18),
              for (final attachment in _attachments)
                ElasticPress(
                  child: ListTile(
                    contentPadding: EdgeInsets.zero,
                    leading: const AppIcon(Icons.attach_file),
                    title: Text('${attachment['name'] ?? 'Attachment'}'),
                    subtitle: Text(_formatBytes(
                        (attachment['size'] as num?)?.toInt() ?? 0)),
                    trailing: IconButton(
                      tooltip: _text(context, 'Remove', '移除'),
                      icon: const AppIcon(Icons.close),
                      onPressed: () =>
                          setState(() => _attachments.remove(attachment)),
                    ),
                  ),
                ),
            ],
            const SizedBox(height: 6),
            ElasticPress(
                child: ElasticPress(
                    child: ListTile(
                        contentPadding: EdgeInsets.zero,
                        leading: const AppIcon(Icons.schedule_outlined),
                        title: Text(
                            _text(context, 'Scheduled work length', '预计工作时长')),
                        subtitle: Text(_text(
                            context,
                            'Display estimate; it does not stop a running task.',
                            '仅用于显示估时，不会停止运行中的任务。')),
                        trailing: SizedBox(
                            width: 88,
                            child: TextField(
                                controller: _duration,
                                keyboardType: TextInputType.number,
                                decoration: const InputDecoration(
                                    suffixText: 'min')))))),
            const SizedBox(height: 16),
            Card(
                child: Column(children: [
              ElasticPress(
                  child: ElasticPress(
                      child: ListTile(
                          title: Text(_text(context, 'Advanced', '高级设置')),
                          trailing: IconButton(
                              onPressed: () => setState(
                                  () => _showAdvanced = !_showAdvanced),
                              icon: AppIcon(_showAdvanced
                                  ? Icons.expand_less
                                  : Icons.expand_more))))),
              if (_showAdvanced) ...[
                ElasticPress(
                    child: ElasticPress(
                        child: ListTile(
                            contentPadding:
                                const EdgeInsets.symmetric(horizontal: 16),
                            title: Text(_text(context, 'Run timeout', '运行超时')),
                            subtitle: Text(_text(context,
                                'Safety limit in minutes', '安全时限（分钟）')),
                            trailing: SizedBox(
                                width: 88,
                                child: TextField(
                                    controller: _timeout,
                                    keyboardType: TextInputType.number,
                                    decoration: const InputDecoration(
                                        suffixText: 'min')))))),
                ElasticPress(
                    child: ElasticPress(
                        child: SwitchListTile(
                            title: Text(_text(context,
                                'Continue previous conversation', '沿用上次会话')),
                            value: _sameConversation,
                            onChanged: (value) =>
                                setState(() => _sameConversation = value)))),
                ElasticPress(
                    child: ElasticPress(
                        child: SwitchListTile(
                            title: Text(_text(context,
                                'Carry previous report forward', '传递上次结果')),
                            value: _continuity,
                            onChanged: (value) =>
                                setState(() => _continuity = value)))),
                if (_scheduleType != 'once')
                  ElasticPress(
                      child: ElasticPress(
                          child: SwitchListTile(
                              title: Text(_text(
                                  context, 'Run when app starts', '应用启动时运行')),
                              value: _runOnStartup,
                              onChanged: (value) =>
                                  setState(() => _runOnStartup = value)))),
                Padding(
                    padding: const EdgeInsets.fromLTRB(16, 0, 16, 14),
                    child: DropdownButtonFormField<String>(
                        initialValue: _overlap,
                        decoration: InputDecoration(
                            labelText: _text(context,
                                'When a run is still active', '任务仍在运行时')),
                        items: [
                          DropdownMenuItem(
                              value: 'skip',
                              child: Text(
                                  _text(context, 'Skip this run', '跳过本次'))),
                          DropdownMenuItem(
                              value: 'queue',
                              child:
                                  Text(_text(context, 'Queue one run', '排队一次')))
                        ],
                        onChanged: (value) {
                          if (value != null) setState(() => _overlap = value);
                        })),
              ],
            ])),
          ]),
    );
  }
}

class BotIdentity extends StatelessWidget {
  const BotIdentity({required this.bot, this.size = 44, super.key});
  final Map<String, Object?> bot;
  final double size;
  static const _tones = <String, Color>{
    'green': Color(0xFF009957),
    'blue': Color(0xFF377FE6),
    'red': Color(0xFFD94B52),
    'orange': Color(0xFFE78531),
    'purple': Color(0xFF8057C8),
    'cyan': Color(0xFF0EA5C6),
    'pink': Color(0xFFD84F8B),
    'yellow': Color(0xFFD8A729),
    'teal': Color(0xFF01A492),
    'coral': Color(0xFFE5634E),
    'silver': Color(0xFFA8ADB4),
    'chrome': Color(0xFFB3BAC4),
  };
  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final custom = '${bot['mascotBodyColor'] ?? ''}';
    final tint = _hexColor(custom) ??
        _tones['${bot['color'] ?? 'green'}'] ??
        const Color(0xFF8092A0);
    final rawUrl = bot['avatarUrl']?.toString();
    final url = rawUrl == null || rawUrl.trim().isEmpty || rawUrl == 'null'
        ? null
        : rawUrl;
    final crop = '${bot['avatarCrop'] ?? 'mascot'}';
    if (url != null && url.isNotEmpty && crop != 'mascot') {
      final radius = crop == 'circle'
          ? size / 2
          : crop == 'rounded'
              ? size * .22
              : 0.0;
      return ClipRRect(
        borderRadius: BorderRadius.circular(radius),
        child: SizedBox.square(
            dimension: size,
            child: FutureBuilder<String>(
              future: _native.invokeMethod<String>('resolveBackendUrl',
                  {'path': url}).then((value) => value ?? ''),
              builder: (context, snapshot) => snapshot.hasData
                  ? ClipRect(
                      child: Transform.scale(
                        scale: ((bot['avatarZoom'] as num?)?.toDouble() ?? 1)
                            .clamp(1, 3),
                        alignment: Alignment(
                          (((bot['avatarFocusX'] as num?)?.toDouble() ?? .5) -
                                  .5) *
                              2,
                          (((bot['avatarFocusY'] as num?)?.toDouble() ?? .5) -
                                  .5) *
                              2,
                        ),
                        child: Image.network(snapshot.data!,
                            fit: BoxFit.cover,
                            alignment: Alignment(
                              (((bot['avatarFocusX'] as num?)?.toDouble() ??
                                          .5) -
                                      .5) *
                                  2,
                              (((bot['avatarFocusY'] as num?)?.toDouble() ??
                                          .5) -
                                      .5) *
                                  2,
                            ),
                            errorBuilder: (_, __, ___) =>
                                _mascot(context, tint, scheme)),
                      ),
                    )
                  : _mascot(context, tint, scheme),
            )),
      );
    }
    return SizedBox.square(
        dimension: size, child: _mascot(context, tint, scheme));
  }

  Widget _mascot(BuildContext context, Color tint, ColorScheme scheme) =>
      FutureBuilder<Map<String, Object?>>(
        future: _loadMascotCatalog(),
        builder: (context, snapshot) {
          final catalog = snapshot.data;
          if (catalog == null) return Center(child: MozeMark(size: size * .74));
          return SvgPicture.string(
            _mascotSvg(bot, catalog, tint, scheme.surface),
            width: size,
            height: size,
            fit: BoxFit.contain,
            semanticsLabel: '${bot['name'] ?? 'Bot'} avatar',
          );
        },
      );
}

Future<Map<String, Object?>>? _mascotCatalogFuture;
Future<Map<String, Object?>> _loadMascotCatalog() => _mascotCatalogFuture ??=
    rootBundle.loadString(MozeAssets.key('assets/data/mascots.json')).then(
          (raw) => Map<String, Object?>.from(jsonDecode(raw) as Map),
        );

String _svgColor(Color color) =>
    '#${color.toARGB32().toRadixString(16).substring(2)}';

String _mascotSvg(Map<String, Object?> bot, Map<String, Object?> catalog,
        Color tint, Color surface) =>
    MascotSvgCache.shared.svg(bot: bot, catalog: catalog, surface: surface);

Color? _hexColor(String value) {
  final match = RegExp(r'^#?([0-9a-fA-F]{6})$').firstMatch(value.trim());
  if (match == null) return null;
  return Color(int.parse('FF${match.group(1)}', radix: 16));
}

String _bodyLabel(BuildContext context, String body) {
  const en = {
    'cursor': 'Cursor',
    'blob': 'Blob',
    'circle': 'Circle',
    'squircle': 'Squircle',
    'capsule': 'Capsule',
    'drop': 'Drop',
    'shield': 'Shield',
    'hexagon': 'Hexagon',
    'diamond': 'Diamond',
    'star': 'Star'
  };
  const zh = {
    'cursor': '光标',
    'blob': '团块',
    'circle': '圆形',
    'squircle': '圆角方形',
    'capsule': '胶囊',
    'drop': '水滴',
    'shield': '盾牌',
    'hexagon': '六边形',
    'diamond': '菱形',
    'star': '星星'
  };
  return Localizations.localeOf(context).languageCode == 'zh'
      ? zh[body] ?? body
      : en[body] ?? body;
}

String _expressionLabel(BuildContext context, String value) {
  const en = {
    'idle': 'Idle',
    'happy': 'Happy',
    'curious': 'Curious',
    'drowsy': 'Drowsy',
    'working': 'Working',
    'thinking': 'Thinking',
    'listening': 'Listening',
    'sleeping': 'Sleeping',
    'suspicious': 'Suspicious',
    'proud': 'Proud'
  };
  const zh = {
    'idle': '空闲',
    'happy': '开心',
    'curious': '好奇',
    'drowsy': '困倦',
    'working': '工作中',
    'thinking': '思考',
    'listening': '聆听',
    'sleeping': '睡眠',
    'suspicious': '怀疑',
    'proud': '自豪'
  };
  return Localizations.localeOf(context).languageCode == 'zh'
      ? zh[value] ?? value
      : en[value] ?? value;
}

String _colorLabel(BuildContext context, String value) {
  const en = {
    'green': 'Green',
    'blue': 'Blue',
    'red': 'Red',
    'orange': 'Orange',
    'purple': 'Purple',
    'cyan': 'Cyan',
    'pink': 'Pink',
    'yellow': 'Yellow',
    'teal': 'Teal',
    'coral': 'Coral',
    'silver': 'Silver',
    'chrome': 'Chrome'
  };
  const zh = {
    'green': '绿色',
    'blue': '蓝色',
    'red': '红色',
    'orange': '橙色',
    'purple': '紫色',
    'cyan': '青色',
    'pink': '粉色',
    'yellow': '黄色',
    'teal': '蓝绿色',
    'coral': '珊瑚色',
    'silver': '银色',
    'chrome': '铬色'
  };
  return Localizations.localeOf(context).languageCode == 'zh'
      ? zh[value] ?? value
      : en[value] ?? value;
}

class BotAvatarEditorPage extends StatefulWidget {
  const BotAvatarEditorPage({required this.bot, super.key});
  final Map<String, Object?> bot;
  @override
  State<BotAvatarEditorPage> createState() => _BotAvatarEditorPageState();
}

class _BotAvatarEditorPageState extends State<BotAvatarEditorPage> {
  late String _body = '${widget.bot['mascotBody'] ?? 'cursor'}',
      _color = '${widget.bot['color'] ?? 'green'}',
      _face = '${widget.bot['mascotFaceColor'] ?? 'white'}',
      _expression = '${widget.bot['mascotExpression'] ?? 'idle'}',
      _material = mascotMaterialOf(widget.bot['mascotMaterial']),
      _crop = '${widget.bot['avatarCrop'] ?? 'mascot'}';
  String? _bodyColor;
  late double _zoom, _focusX, _focusY;
  Uint8List? _image;
  String? _mime, _filename;
  bool _saving = false;
  bool _removeImage = false;
  bool _saved = false;
  late bool _photoMode =
      _savedAvatarUrl != null && widget.bot['avatarCrop'] != 'mascot';
  String? get _savedAvatarUrl {
    final value = widget.bot['avatarUrl']?.toString();
    return value == null || value.trim().isEmpty || value == 'null'
        ? null
        : value;
  }

  final _bodies = [
    'cursor',
    'blob',
    'circle',
    'squircle',
    'capsule',
    'drop',
    'shield',
    'hexagon',
    'diamond',
    'star'
  ];
  final _colors = [
    'green',
    'blue',
    'red',
    'orange',
    'purple',
    'cyan',
    'pink',
    'yellow',
    'teal',
    'coral',
    'silver',
    'chrome'
  ];
  @override
  void initState() {
    super.initState();
    const expressions = {
      'idle',
      'happy',
      'curious',
      'drowsy',
      'working',
      'thinking',
      'listening',
      'sleeping',
      'suspicious',
      'proud'
    };
    if (!expressions.contains(_expression)) _expression = 'idle';
    _zoom = (widget.bot['avatarZoom'] as num?)?.toDouble() ?? 1;
    _focusX = (widget.bot['avatarFocusX'] as num?)?.toDouble() ?? .5;
    _focusY = (widget.bot['avatarFocusY'] as num?)?.toDouble() ?? .5;
    final savedBodyColor = widget.bot['mascotBodyColor']?.toString();
    _bodyColor = savedBodyColor != null && _hexColor(savedBodyColor) != null
        ? savedBodyColor
        : null;
    if (_savedAvatarUrl == null) _crop = 'mascot';
  }

  Future<void> _pick() async {
    final value =
        await _native.invokeMapMethod<String, Object?>('pickBotAvatar');
    if (value == null) return;
    setState(() {
      _image = value['bytes'] as Uint8List?;
      _mime = '${value['mime'] ?? 'image/png'}';
      _filename = '${value['name'] ?? 'avatar.png'}';
      _crop = 'circle';
      _photoMode = true;
      _removeImage = false;
    });
  }

  Future<void> _editBodyColor() async {
    final input = TextEditingController(text: _bodyColor ?? '#8092A0');
    final value = await showDialog<String>(
      context: context,
      builder: (context) => AlertDialog(
        title: Text(_text(context, 'Custom mascot color', '自定义形象颜色')),
        content: TextField(
          controller: input,
          autofocus: true,
          decoration: const InputDecoration(hintText: '#8092A0'),
        ),
        actions: [
          TextButton(
              onPressed: () => Navigator.pop(context),
              child: Text(_text(context, 'Cancel', '取消'))),
          TextButton(
              onPressed: () => Navigator.pop(context, input.text.trim()),
              child: Text(_text(context, 'Apply', '应用'))),
        ],
      ),
    );
    _disposeControllersSoon([input]);
    if (value == null) return;
    if (_hexColor(value) == null) {
      if (mounted)
        ScaffoldMessenger.of(context).showSnackBar(SnackBar(
            content: Text(_text(
                context, 'Enter a six-digit hex color.', '请输入六位十六进制颜色。'))));
      return;
    }
    setState(() => _bodyColor = value.startsWith('#') ? value : '#$value');
  }

  Future<void> _save() async {
    setState(() => _saving = true);
    try {
      await _native.invokeMethod<void>('patchBotAvatar', {
        'botId': widget.bot['id'],
        'fields': {
          'color': _color,
          'mascotBody': _body,
          'mascotExpression': _expression,
          'mascotFaceColor': _face,
          'mascotBodyColor': _bodyColor,
          'mascotMaterial': _material == 'flat' ? null : _material,
          'avatarCrop': _crop,
          'avatarZoom': _zoom,
          'avatarFocusX': _focusX,
          'avatarFocusY': _focusY
        },
        if (_image != null) 'imageBytes': _image,
        'removeImage': _removeImage,
        'imageMime': _mime,
        'imageName': _filename
      });
      setState(() => _saved = true);
      if (mounted) Navigator.pop(context);
    } on PlatformException catch (e) {
      if (mounted)
        ScaffoldMessenger.of(context).showSnackBar(
            SnackBar(content: Text(e.message ?? 'Could not save avatar')));
    } finally {
      if (mounted) setState(() => _saving = false);
    }
  }

  void _reset() => setState(() {
        _photoMode = false;
        _body = 'cursor';
        _color = 'green';
        _face = 'white';
        _expression = 'idle';
        _material = 'flat';
        _bodyColor = null;
        _crop = 'mascot';
        _zoom = 1;
        _focusX = .5;
        _focusY = .5;
        _image = null;
        _removeImage = widget.bot['avatarUrl'] != null;
      });

  Widget _shapePreview(String shape, Color color) {
    return FutureBuilder<Map<String, Object?>>(
      future: _loadMascotCatalog(),
      builder: (context, snapshot) {
        final catalog = snapshot.data;
        if (catalog == null) return const SizedBox.square(dimension: 34);
        final bodies = catalog['bodies'] as Map;
        final body = bodies[shape] as Map? ?? bodies['cursor'] as Map;
        final markup = (body['body'] as String)
            .replaceAll('{{GRADIENT}}', _svgColor(color));
        return SvgPicture.string(
          '<svg xmlns="http://www.w3.org/2000/svg" viewBox="-15 -15 258.541 258.541">'
          '<g transform="${body['fit'] ?? ''}">$markup</g></svg>',
          width: 37,
          height: 37,
          excludeFromSemantics: true,
        );
      },
    );
  }

  Widget _facePreview(String expression, ColorScheme scheme) {
    return DecoratedBox(
      decoration: ShapeDecoration(
        color: scheme.surfaceContainer,
        shape: const CircleBorder(),
      ),
      child: SizedBox.square(
        dimension: 38,
        child: Center(
          child: FutureBuilder<Map<String, Object?>>(
            future: _loadMascotCatalog(),
            builder: (context, snapshot) {
              final catalog = snapshot.data;
              if (catalog == null) return const SizedBox.shrink();
              final faces = catalog['faces'] as Map;
              final face = faces[expression] as Map? ?? faces['idle'] as Map;
              final ink = _svgColor(scheme.onSurface);
              final eyes = (face['rings'] as List)
                  .map((path) => '<path d="$path" fill="$ink"/>')
                  .join();
              return SvgPicture.string(
                '<svg xmlns="http://www.w3.org/2000/svg" viewBox="46 60 150 144">'
                '$eyes<path d="${face['mouth']}" fill="none" stroke="$ink" '
                'stroke-width="7.5" stroke-linecap="round"/></svg>',
                width: 33,
                height: 33,
                excludeFromSemantics: true,
              );
            },
          ),
        ),
      ),
    );
  }

  Widget _swatch(Color color, bool selected) => DecoratedBox(
        decoration: ShapeDecoration(
          color: color,
          shape: const CircleBorder(),
        ),
        child: SizedBox.square(
          dimension: 27,
          child: selected
              ? Center(
                  child: AppIcon(
                    Icons.check,
                    color: color.computeLuminance() > .40
                        ? Colors.black
                        : Colors.white,
                    size: 15,
                  ),
                )
              : null,
        ),
      );

  void _selectMode(bool photo, bool hasPhoto) {
    setState(() {
      _photoMode = photo;
      if (!photo) {
        _crop = 'mascot';
      } else if (hasPhoto && _crop == 'mascot') {
        final oldCrop = widget.bot['avatarCrop'];
        _crop = const {'circle', 'rounded', 'square'}.contains(oldCrop)
            ? oldCrop as String
            : 'circle';
      }
    });
  }

  Widget _photoPanel(BuildContext context, bool hasPhoto) {
    final scheme = Theme.of(context).colorScheme;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Align(
          alignment: AlignmentDirectional.centerStart,
          child: ElasticPress(
            child: FilledButton.tonalIcon(
              onPressed: _saving ? null : _pick,
              icon: const AppIcon(Icons.image_outlined, size: 18),
              label: Text(_text(context, 'Choose photo', '选择图片')),
            ),
          ),
        ),
        if (hasPhoto) ...[
          const SizedBox(height: 12),
          SegmentedButton<String>(
            showSelectedIcon: false,
            segments: [
              ButtonSegment(
                  value: 'circle', label: Text(_text(context, 'Circle', '圆形'))),
              ButtonSegment(
                  value: 'rounded',
                  label: Text(_text(context, 'Rounded', '圆角'))),
              ButtonSegment(
                  value: 'square', label: Text(_text(context, 'Square', '方形'))),
            ],
            selected: {
              const {'circle', 'rounded', 'square'}.contains(_crop)
                  ? _crop
                  : 'circle'
            },
            onSelectionChanged: (value) => setState(() => _crop = value.single),
          ),
          const SizedBox(height: 12),
          Text(_text(context, 'Zoom', '缩放'),
              style: Theme.of(context).textTheme.labelLarge),
          Slider(
            value: _zoom.clamp(1, 3),
            min: 1,
            max: 3,
            semanticFormatterCallback: (value) => value.toStringAsFixed(1),
            onChanged: (value) => setState(() => _zoom = value),
          ),
          if (_zoom > 1)
            ExpansionTile(
              tilePadding: EdgeInsets.zero,
              title: Text(_text(context, 'Position', '调整取景')),
              children: [
                Text(_text(context, 'Horizontal', '左右')),
                Slider(
                    value: _focusX.clamp(0, 1),
                    onChanged: (value) => setState(() => _focusX = value)),
                Text(_text(context, 'Vertical', '上下')),
                Slider(
                    value: _focusY.clamp(0, 1),
                    onChanged: (value) => setState(() => _focusY = value)),
              ],
            ),
          Align(
            alignment: AlignmentDirectional.centerStart,
            child: ElasticPress(
              child: TextButton.icon(
                onPressed: _saving
                    ? null
                    : () => setState(() {
                          _removeImage = true;
                          _image = null;
                          _crop = 'mascot';
                        }),
                style: TextButton.styleFrom(foregroundColor: scheme.error),
                icon: const AppIcon(Icons.delete_outline, size: 18),
                label: Text(_text(context, 'Remove photo', '移除图片')),
              ),
            ),
          ),
        ],
      ],
    );
  }

  String _materialLabel(BuildContext context, String material) =>
      switch (material) {
        'matte' => _text(context, 'Matte', '哑光'),
        'metallic' => _text(context, 'Metallic', '金属'),
        'fluffy' => _text(context, 'Soft', '柔软'),
        _ => _text(context, 'Original color', '平面原色'),
      };

  Widget _materialSwatch(
      BuildContext context, String material, Map<String, Object?>? catalog) {
    final scheme = Theme.of(context).colorScheme;
    if (catalog == null) {
      return SizedBox.square(
          dimension: 34,
          child: DecoratedBox(
              decoration: BoxDecoration(
                  color: scheme.surfaceContainerHigh, shape: BoxShape.circle)));
    }
    final svg = MascotSvgCache.shared.svg(
      bot: {
        'mascotBody': 'circle',
        'color': _color,
        'mascotBodyColor': _bodyColor,
        'mascotMaterial': material,
        'mascotExpression': 'idle',
      },
      catalog: catalog,
      surface: scheme.surface,
      showFace: false,
    );
    return SizedBox.square(
        dimension: 34,
        child: SvgPicture.string(svg,
            width: 34, height: 34, excludeFromSemantics: true));
  }

  Widget _materialTile(BuildContext context, String material,
      Map<String, Object?>? catalog, bool enabled) {
    final scheme = Theme.of(context).colorScheme;
    final selected = _material == material;
    final shape = RoundedSuperellipseBorder(
      borderRadius: const BorderRadius.all(Radius.circular(14)),
      side: BorderSide(
        color: selected ? scheme.outline : scheme.outlineVariant,
        width: selected ? 1.3 : .7,
      ),
    );
    final label = _materialLabel(context, material);
    return Semantics(
      key: ValueKey('material-$material'),
      selected: selected,
      button: true,
      enabled: enabled,
      label: label,
      child: Opacity(
        opacity: enabled ? 1 : .55,
        child: Material(
          color:
              selected ? scheme.surfaceContainerHigh : scheme.surfaceContainer,
          shape: shape,
          clipBehavior: Clip.antiAlias,
          child: InkWell(
            customBorder: shape,
            onTap: enabled ? () => setState(() => _material = material) : null,
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: 9, vertical: 7),
              child: Row(children: [
                _materialSwatch(context, material, catalog),
                const SizedBox(width: 9),
                Expanded(
                  child: Text(label,
                      maxLines: 2,
                      overflow: TextOverflow.ellipsis,
                      style: Theme.of(context).textTheme.labelLarge),
                ),
                if (selected)
                  AppIcon(Icons.check_rounded,
                      size: 18, color: scheme.onSurfaceVariant),
              ]),
            ),
          ),
        ),
      ),
    );
  }

  Widget _finishPanel(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final supported = mascotBodySupportsMaterial(_body);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Row(children: [
          Text(_text(context, 'Finish', '材质'),
              style: Theme.of(context).textTheme.titleSmall),
          const SizedBox(width: 8),
          Expanded(
            child: Text(
              _materialLabel(context, _material),
              textAlign: TextAlign.end,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: Theme.of(context)
                  .textTheme
                  .labelMedium
                  ?.copyWith(color: scheme.onSurfaceVariant),
            ),
          ),
        ]),
        const SizedBox(height: 8),
        FutureBuilder<Map<String, Object?>>(
          future: _loadMascotCatalog(),
          builder: (context, snapshot) {
            final catalog = snapshot.data;
            return LayoutBuilder(builder: (context, constraints) {
              final width = (constraints.maxWidth - 8) / 2;
              return Wrap(
                spacing: 8,
                runSpacing: 8,
                children: [
                  for (final material in mascotMaterialFinishes)
                    SizedBox(
                      width: width,
                      child: _materialTile(
                          context, material, catalog, supported && !_saving),
                    ),
                ],
              );
            });
          },
        ),
        if (!supported) ...[
          const SizedBox(height: 8),
          Text(
            _text(
              context,
              'The cursor keeps its flat art. Pick another shape to use a finish; your finish is kept for when you switch back.',
              '光标轮廓保持平面原色。切换到其他轮廓即可使用材质，当前材质会保留以便切回。',
            ),
            style: Theme.of(context)
                .textTheme
                .bodySmall
                ?.copyWith(color: scheme.onSurfaceVariant),
          ),
        ],
        const SizedBox(height: 14),
        Divider(height: 1, color: scheme.outlineVariant),
        const SizedBox(height: 12),
        Text(_text(context, 'Face color', '脸色'),
            style: Theme.of(context).textTheme.titleSmall),
        const SizedBox(height: 6),
        Align(
          alignment: AlignmentDirectional.centerStart,
          child: SegmentedButton<String>(
            showSelectedIcon: false,
            segments: [
              ButtonSegment(
                  value: 'white', label: Text(_text(context, 'Light', '浅色'))),
              ButtonSegment(
                  value: 'black', label: Text(_text(context, 'Dark', '深色'))),
            ],
            selected: {_face == 'black' ? 'black' : 'white'},
            onSelectionChanged: _saving
                ? null
                : (value) => setState(() => _face = value.single),
          ),
        ),
      ],
    );
  }

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final bot = {
      ...widget.bot,
      'mascotBody': _body,
      'color': _color,
      'mascotFaceColor': _face,
      'mascotExpression': _expression,
      'mascotMaterial': _material,
      'mascotBodyColor': _bodyColor,
      'avatarUrl': _removeImage ? null : _savedAvatarUrl,
      'avatarCrop': _crop,
      'avatarZoom': _zoom,
      'avatarFocusX': _focusX,
      'avatarFocusY': _focusY,
    };
    final image = _image;
    final hasPhoto =
        image != null || (!_removeImage && _savedAvatarUrl != null);
    final photoRadius = switch (_crop) {
      'circle' => 36.0,
      'rounded' => 16.0,
      _ => 0.0,
    };
    final alignment = Alignment((_focusX - .5) * 2, (_focusY - .5) * 2);
    final preview = image != null && _photoMode && _crop != 'mascot'
        ? ClipRRect(
            borderRadius: BorderRadius.circular(photoRadius),
            child: SizedBox.square(
              dimension: 72,
              child: Transform.scale(
                scale: _zoom.clamp(1, 3),
                alignment: alignment,
                child: Image.memory(image,
                    fit: BoxFit.cover, alignment: alignment),
              ),
            ),
          )
        : BotIdentity(bot: bot, size: 72);
    final selectedTint = _hexColor(_bodyColor ?? '') ??
        BotIdentity._tones[_color] ??
        scheme.primary;
    final dirty = !_saved &&
        (_image != null ||
            _removeImage ||
            _body != '${widget.bot['mascotBody'] ?? 'cursor'}' ||
            _color != '${widget.bot['color'] ?? 'green'}' ||
            _face != '${widget.bot['mascotFaceColor'] ?? 'white'}' ||
            _expression != '${widget.bot['mascotExpression'] ?? 'idle'}' ||
            _material != mascotMaterialOf(widget.bot['mascotMaterial']) ||
            _bodyColor != (widget.bot['mascotBodyColor']?.toString()) ||
            _crop != '${widget.bot['avatarCrop'] ?? 'mascot'}' ||
            _zoom != ((widget.bot['avatarZoom'] as num?)?.toDouble() ?? 1) ||
            _focusX !=
                ((widget.bot['avatarFocusX'] as num?)?.toDouble() ?? .5) ||
            _focusY !=
                ((widget.bot['avatarFocusY'] as num?)?.toDouble() ?? .5));
    return PopScope(
      canPop: !dirty,
      onPopInvokedWithResult: (didPop, _) async {
        if (didPop || !mounted) return;
        final discard = await showDialog<bool>(
          context: context,
          builder: (dialogContext) => AlertDialog(
            key: const ValueKey('avatar-discard-dialog'),
            title: Text(_text(dialogContext, 'Discard changes?', '放弃修改？')),
            content: Text(_text(dialogContext,
                'Your avatar changes have not been saved.', '你的头像修改还没有保存。')),
            actions: [
              TextButton(
                  onPressed: () => Navigator.pop(dialogContext, false),
                  child: Text(_text(dialogContext, 'Keep editing', '继续编辑'))),
              FilledButton(
                  key: const ValueKey('avatar-discard-confirm'),
                  onPressed: () => Navigator.pop(dialogContext, true),
                  child: Text(_text(dialogContext, 'Discard', '放弃'))),
            ],
          ),
        );
        if (discard == true && mounted) {
          setState(() => _saved = true);
          if (mounted) Navigator.of(context).pop();
        }
      },
      child: AvatarEditorPanel(
        botName: widget.bot['name']?.toString() ?? '',
        preview:
            KeyedSubtree(key: const ValueKey('avatar-preview'), child: preview),
        photoMode: _photoMode,
        onModeChanged: (photo) => _selectMode(photo, hasPhoto),
        onReset: _reset,
        onSave: _save,
        onCustomColor: _editBodyColor,
        saving: _saving,
        press: (child) => ElasticPress(child: child),
        expressions: [
          for (final expression in const [
            'idle',
            'happy',
            'curious',
            'drowsy',
            'working',
            'thinking',
            'listening',
            'sleeping',
            'suspicious',
            'proud',
          ])
            AvatarChoice(
              label: _expressionLabel(context, expression),
              art: _facePreview(expression, scheme),
              selected: _expression == expression,
              onSelected: () => setState(() => _expression = expression),
            ),
        ],
        shapes: [
          for (final shape in _bodies)
            AvatarChoice(
              label: _bodyLabel(context, shape),
              art: _shapePreview(shape,
                  _body == shape ? selectedTint : scheme.onSurfaceVariant),
              selected: _body == shape,
              onSelected: () => setState(() {
                _body = shape;
                _crop = 'mascot';
              }),
            ),
        ],
        colors: [
          for (final color in _colors)
            AvatarChoice(
              label: _colorLabel(context, color),
              art: _swatch(BotIdentity._tones[color]!,
                  _bodyColor == null && _color == color),
              selected: _bodyColor == null && _color == color,
              onSelected: () => setState(() {
                _color = color;
                _bodyColor = null;
              }),
            ),
          if (_bodyColor != null)
            AvatarChoice(
              label: _text(context, 'Custom', '自定义'),
              art: _swatch(selectedTint, true),
              selected: true,
              onSelected: _editBodyColor,
            ),
        ],
        finishes: _finishPanel(context),
        photoControls: _photoPanel(context, hasPhoto),
      ),
    );
  }
}


enum _ChatScreen {
  chat(Icons.chat_bubble_outline, 'Chat', '对话'),
  browser(Icons.language, 'Browser', '浏览器'),
  activity(Icons.bolt_outlined, 'Activity', '活动'),
  find(Icons.search, 'Find', '查找'),
  files(Icons.folder_outlined, 'Files', '文件'),
  tasks(Icons.schedule_outlined, 'Tasks', '任务'),
  board(Icons.dashboard_customize_outlined, 'Board', '画板');

  const _ChatScreen(this.icon, this.en, this.zh);

  final IconData icon;
  final String en;
  final String zh;

  String label(BuildContext context) => _text(context, en, zh);

  static _ChatScreen? fromName(Object? name) {
    if (name == 'web') return browser;
    return values.where((screen) => screen.name == name).firstOrNull;
  }
}

extension _UnusedStringExt on String {
  // ignore: unused_element
  String ifEmpty(String fallback) => isEmpty ? fallback : this;
}

/// Internal instructions the app feeds back into a bot (incident reports,
/// retry prompts) are persisted as user messages. They must never read as if
/// the person typed them, regardless of the tools-and-notices switch.
bool isOrchestrationPrompt(String role, String text) {
  final normalizedRole = role.toLowerCase();
  if (normalizedRole != 'user' &&
      normalizedRole != 'assistant' &&
      normalizedRole != 'bot') {
    return false;
  }
  final trimmed = text.trimLeft();
  if (trimmed.isEmpty) return false;
  if (normalizedRole == 'user') {
    if (RegExp(r'^\[From (?:Moze|OpenMausBot)\b', caseSensitive: false)
        .hasMatch(trimmed)) {
      return true;
    }
    if (isInternalRoutineTranscriptMarker(trimmed)) return true;
    if (RegExp(r'^\[(?:Moze|OpenMausBot):\s', caseSensitive: false)
            .hasMatch(trimmed) &&
        RegExp(
          r"(this run['’]s first start|retry|restarted|incident report|information only|routine)",
          caseSensitive: false,
        ).hasMatch(trimmed)) {
      return true;
    }
  }
  return false;
}

bool isInternalBotNotice(String role, String text, {String kind = ''}) {
  final normalizedRole = role.toLowerCase();
  if (normalizedRole != 'bot' && normalizedRole != 'assistant') return false;
  if (kind == 'routine.run') return true;
  final trimmed = text.trim();
  if (trimmed.isEmpty) return false;
  if (RegExp(r'^\[(?:Moze|OpenMausBot):\s', caseSensitive: false)
          .hasMatch(trimmed) &&
      RegExp(
        r"this run['’]s first start (?:failed|stopped|was cut off|was stopped|was refused)",
        caseSensitive: false,
      ).hasMatch(trimmed)) {
    return true;
  }
  if (RegExp(
    r'^\[From (?:Moze|OpenMausBot)\s*·\s*(?:retry|incident report|routine|restart)',
    caseSensitive: false,
  ).hasMatch(trimmed)) {
    return true;
  }
  return RegExp(
              r'^Not run at \d+ starts because (?:Moze|OpenMausBot) started again soon after the start that last ran it\.?$',
              caseSensitive: false)
          .hasMatch(trimmed) ||
      RegExp(
              r'^(?:Moze|OpenMausBot) restarted while this routine was running\.?$',
              caseSensitive: false)
          .hasMatch(trimmed) ||
      RegExp(
              r'^Starting again shortly after (?:Moze|OpenMausBot) restarted while it ran\.?$',
              caseSensitive: false)
          .hasMatch(trimmed) ||
      RegExp(
              r'^Not started again:\s*(?:Moze|OpenMausBot) restarted while this part ran \d+ times\.?$',
              caseSensitive: false)
          .hasMatch(trimmed) ||
      RegExp(r'^Routine “[^”]+” was missed\.?$', caseSensitive: false)
          .hasMatch(trimmed) ||
      RegExp(r'^Routine "[^"]+" was missed\.?$', caseSensitive: false)
          .hasMatch(trimmed);
}

/// High-confidence runtime routine prompts/retry notes that older harnesses
/// sometimes persisted as transcript prose. Keep the exact source text in the
/// activity inspector; never hide ordinary user messages by broad keywords.
bool isInternalRoutineTranscriptMarker(String text) {
  final trimmed = text.trimLeft();
  final prompt = RegExp(
    r'^\[(?:Scheduled\s+)?Routine\s+["“][^"”\n]+["”]\s*[—–-]\s*do this now:\]\s*\r?\n+Trigger id:\s*[0-9a-f]{8}-(?:[0-9a-f]{4}-){3}[0-9a-f]{12}(?:\s|$)',
    caseSensitive: false,
  ).hasMatch(trimmed);
  if (prompt) return true;
  return RegExp(r'^\[(?:Moze|OpenMausBot):\s', caseSensitive: false)
          .hasMatch(trimmed) &&
      RegExp(
        r"this run['’]s first start (?:failed|stopped|was cut off|was stopped|was refused)",
        caseSensitive: false,
      ).hasMatch(trimmed) &&
      RegExp(r"routine['’]s instructions are in the message above",
              caseSensitive: false)
          .hasMatch(trimmed) &&
      trimmed.contains('Check what the first start already did');
}

/// Small frame reducer shared by the production EventChannel and offline turn
/// checks. It isolates a buffer to one thread and exposes each delta directly.
class ChatStreamBuffer {
  String threadId = '';
  String text = '';
  String reasoning = '';
  int? reasoningStartedAt;
  int? reasoningMs;
  int _completedThinkingMs = 0;

  /// When the server says the running turn began. Null while it is running but
  /// the server no longer knows the anchor (it keeps turnStartedAt in memory,
  /// so a server restart loses it); chat then shows progress without a clock.
  int? busySince;
  bool busy = false;
  bool runStateKnown = false;
  String phase = 'idle';
  int revision = 0;
  bool lastEventFinished = false;
  bool changed = false;
  ({String messageId, String text})? opening;
  final Set<String> _seenEventIds = <String>{};
  final Queue<String> _seenEventOrder = Queue<String>();

  int get thinkingElapsedMs {
    final anchor = reasoningStartedAt;
    if (phase == 'thinking' && anchor != null) {
      return _completedThinkingMs +
          (DateTime.now().millisecondsSinceEpoch - anchor).clamp(0, 1 << 30);
    }
    return reasoningMs ?? _completedThinkingMs;
  }

  void _freezeThinkingSegment() {
    if (phase == 'thinking' && reasoningStartedAt != null) {
      _completedThinkingMs = thinkingElapsedMs;
      reasoningMs = _completedThinkingMs;
      reasoningStartedAt = null;
    }
  }

  /// Advances the one shared clock from the HomeShell's 1s heartbeat. The
  /// wall delta handles delayed frames; the minimum tick also keeps widget
  /// tests and suspended routes deterministic. Chat only reads this value.
  void tickThinkingClock() {
    if (phase != 'thinking' || reasoningStartedAt == null) return;
    final now = DateTime.now().millisecondsSinceEpoch;
    final wallDelta = (now - reasoningStartedAt!).clamp(0, 1 << 30);
    _completedThinkingMs += math.max(1000, wallDelta);
    reasoningMs = _completedThinkingMs;
    reasoningStartedAt = now;
  }

  void reset(String thread) {
    threadId = thread;
    text = '';
    reasoning = '';
    reasoningStartedAt = null;
    reasoningMs = null;
    _completedThinkingMs = 0;
    busySince = null;
    busy = false;
    runStateKnown = false;
    phase = 'idle';
    revision++;
    lastEventFinished = false;
    opening = null;
    _seenEventIds.clear();
    _seenEventOrder.clear();
    changed = true;
  }

  void finishFromSnapshot() {
    _freezeThinkingSegment();
    busy = false;
    runStateKnown = true;
    phase = 'idle';
    text = '';
    reasoning = '';
    reasoningStartedAt = null;
    busySince = null;
    opening = null;
    lastEventFinished = true;
    changed = true;
    revision++;
  }

  /// Rebuilds a turn from a fresh page load or a process restart. A live
  /// runtime event is authoritative and never overwritten; only an unknown
  /// buffer (phase idle, no run state) takes the snapshot.
  void rehydrateFromSnapshot({
    required bool busy,
    int? busySince,
    String? activity,
  }) {
    if (busy && runStateKnown && phase != 'idle') return;
    runStateKnown = true;
    this.busy = busy;
    this.busySince = busy ? busySince : null;
    if (!busy) {
      phase = 'idle';
      reasoningStartedAt = null;
      changed = true;
      revision++;
      return;
    }
    phase = 'thinking';
    if (busySince != null && busySince > 0) {
      final elapsed =
          (DateTime.now().millisecondsSinceEpoch - busySince).clamp(0, 1 << 30);
      _completedThinkingMs = elapsed;
      reasoningMs = elapsed;
      reasoningStartedAt = DateTime.now().millisecondsSinceEpoch;
    }
    changed = true;
    revision++;
  }

  /// Returns true when a turn completed or was stopped.
  bool consume(Map<String, Object?> event, {required String activeThread}) {
    changed = false;
    lastEventFinished = false;
    if (activeThread != threadId || '${event['threadId'] ?? ''}' != threadId)
      return false;
    final eventId = event['eventId'];
    if (eventId is String && eventId.isNotEmpty) {
      if (!_seenEventIds.add(eventId)) return false;
      _seenEventOrder.addLast(eventId);
      if (_seenEventOrder.length > 2048) {
        _seenEventIds.remove(_seenEventOrder.removeFirst());
      }
    }
    switch ('${event['type'] ?? ''}') {
      case 'turn.opening':
        final id = event['messageId'];
        final line = event['text'];
        if (text.isEmpty &&
            reasoning.isEmpty &&
            id is String &&
            line is String &&
            line.isNotEmpty) {
          opening = (messageId: id, text: line);
          changed = true;
        }
        return false;
      case 'content.delta':
        final streamKind = '${event['streamKind'] ?? ''}';
        final delta = '${event['delta'] ?? ''}';
        if (delta.isEmpty) return false;
        if (streamKind == 'reasoning_text') {
          opening = null;
          final now = DateTime.now().millisecondsSinceEpoch;
          final createdAt = event['createdAt'];
          final eventTime = createdAt is String
              ? DateTime.tryParse(createdAt)?.millisecondsSinceEpoch
              : null;
          if (phase != 'thinking' || reasoningStartedAt == null) {
            reasoningStartedAt = _completedThinkingMs == 0
                ? (eventTime ?? (event['observedAt'] as num?)?.toInt() ?? now)
                : now;
          }
          final combined = reasoning + delta;
          reasoning = combined.length > 12000
              ? combined.substring(combined.length - 12000)
              : combined;
          busy = true;
          runStateKnown = true;
          phase = 'thinking';
          reasoningMs = thinkingElapsedMs;
          changed = true;
          revision++;
          return false;
        }
        if (streamKind != 'assistant_text') {
          if (streamKind == 'tool_call' || streamKind == 'tool_result') {
            _freezeThinkingSegment();
            busy = true;
            runStateKnown = true;
            phase = 'executing';
            changed = true;
            revision++;
          }
          return false;
        }
        if (reasoningStartedAt != null && reasoningMs == null) {
          reasoningMs = thinkingElapsedMs;
        }
        _freezeThinkingSegment();
        opening = null;
        text += delta;
        busy = true;
        runStateKnown = true;
        phase = 'executing';
        changed = true;
        revision++;
        return false;
      case 'turn.started':
        _freezeThinkingSegment();
        busy = true;
        runStateKnown = true;
        phase = 'thinking';
        reasoning = '';
        reasoningStartedAt = null;
        reasoningMs = null;
        _completedThinkingMs = 0;
        changed = true;
        revision++;
        return false;
      case 'item.started':
        if (event['itemType'] == 'tool_call' || event['itemType'] == 'tool') {
          _freezeThinkingSegment();
          busy = true;
          runStateKnown = true;
          phase = 'executing';
          changed = true;
          revision++;
        }
        return false;
      case 'item.completed':
        if (event['itemType'] == 'tool_call' || event['itemType'] == 'tool') {
          _freezeThinkingSegment();
          busy = true;
          runStateKnown = true;
          phase = 'executing';
          changed = true;
          revision++;
        }
        if (event['itemType'] == 'assistant_text') {
          _freezeThinkingSegment();
          if (text.isNotEmpty || reasoning.isNotEmpty || opening != null) {
            text = '';
            reasoning = '';
            opening = null;
            changed = true;
            revision++;
          }
        }
        return false;
      case 'runtime.error' when event['terminal'] != true:
        return false;
      case 'runtime.error':
      case 'turn.completed':
      case 'session.exited':
        _freezeThinkingSegment();
        busy = false;
        runStateKnown = true;
        phase = 'idle';
        text = '';
        reasoning = '';
        reasoningStartedAt = null;
        opening = null;
        changed = true;
        revision++;
        lastEventFinished = true;
        return true;
      default:
        return false;
    }
  }
}

/// Owns the one native EventChannel subscription for the app. Home and chat
/// listen to this broadcast stream, while this hub reduces each runtime event
/// exactly once into a cross-route buffer keyed by thread ID.
class _ChatEventHub {
  final StreamController<Map<String, Object?>> _controller =
      StreamController<Map<String, Object?>>.broadcast();
  StreamSubscription<dynamic>? _nativeSubscription;
  bool _started = false;

  Stream<Map<String, Object?>> get stream {
    if (!_started) {
      _started = true;
      _nativeSubscription = _chatEvents.receiveBroadcastStream().listen(
        (dynamic raw) {
          if (raw is! Map) return;
          final frame = Map<String, Object?>.from(raw);
          if (WorkspaceScope.switching) return;
          if (frame['kind'] == 'runtime' && frame['event'] is Map) {
            final event = Map<String, Object?>.from(frame['event'] as Map);
            final threadId = '${event['threadId'] ?? ''}';
            if (threadId.isNotEmpty) {
              final turn = _chatTurnsByThread.putIfAbsent(
                  threadId, () => ChatStreamBuffer()..reset(threadId));
              final wasBusy = turn.busy;
              turn.consume(event, activeThread: threadId);
              if (wasBusy && !turn.busy) {
                _chatTurnsByThread.trim(except: threadId);
              }
            }
          }
          _controller.add(frame);
        },
        onError: (Object error, StackTrace stack) {
          // Native reconnects from its persisted cursor; keep subscribers alive.
        },
      );
    }
    return _controller.stream;
  }
}


/// True when an activity row carries a Super-Brain review. These rows stay in
/// the transcript even while "Show tools and notices" is off, because the
/// council's state and result are part of the conversation, not a tool log.
bool messageCarriesSuperBrain(Map<String, Object?> tool) =>
    tool['superBrain'] is Map;

String _superBrainDuration(int ms) {
  if (ms <= 0) return '—';
  if (ms < 1000) return '${ms}ms';
  return '${(ms / 1000).toStringAsFixed(1)}s';
}

String? _liveReviewLabel(BuildContext context, Map<String, Object?> activity) {
  final reason = switch (activity['checkpoint']) {
    'tool_progress' => _text(context, 'Tool results', '工具结果'),
    'long_running' => _text(context, 'Long task', '长任务'),
    'follow_up' => _text(context, 'Follow-up', '追加要求'),
    'loop' => _text(context, 'Loop detected', '检测到循环'),
    _ => null,
  };
  if (reason == null) return null;
  final state = switch (activity['delivery']) {
    'steered' => _text(context, 'Sent to running task', '已送达当前任务'),
    'refused' => _text(context, 'Advice only', '仅供参考，未送达'),
    'expired' => _text(context, 'No longer current', '本次建议已失效'),
    'indeterminate' => _text(context, 'Delivery unconfirmed', '未确认送达'),
    'failed' => _text(context, 'Review failed', '复核失败'),
    _ => _text(context, 'Reviewing', '正在复核'),
  };
  return '$reason · $state';
}

String _superBrainTriggerLabel(BuildContext context, String raw) =>
    switch (raw) {
      'watchdog_stuck' => _text(context, 'Stuck or looping', '检测到卡住或循环'),
      'high_stakes' => _text(context, 'High-stakes task', '高风险任务'),
      'manual_always' => _text(context, 'Always-on trigger', '始终触发'),
      'on_demand' => _text(context, 'Requested manually', '手动触发'),
      _ => raw.isEmpty ? _text(context, 'Council review', '合议复核') : raw,
    };

String _superBrainModeLabel(
    BuildContext context, Map<String, Object?> activity) {
  final mode = '${activity['mode'] ?? ''}';
  if (mode == 'clean_slate_structured') {
    return _text(context, 'Structured check', '结构化复核');
  }
  if (activity['fastPass'] == true) {
    return _text(context, 'Fast pass', '快速通道');
  }
  return _text(context, 'Multi-terminal', '多端协同');
}

String _superBrainRoleLabel(BuildContext context, String raw) => switch (raw) {
      'proposer' => _text(context, 'Proposer', '提议者'),
      'skeptic' => _text(context, 'Skeptic', '质疑者'),
      'verifier' => _text(context, 'Verifier', '验证者'),
      _ => raw.isEmpty ? _text(context, 'Terminal', '终端') : raw,
    };

IconData _superBrainRoleIcon(String raw) => switch (raw) {
      'proposer' => Icons.lightbulb_outline,
      'skeptic' => Icons.troubleshoot,
      'verifier' => Icons.fact_check_outlined,
      _ => Icons.psychology_outlined,
    };

class ThinkingBrainCapsule extends StatefulWidget {
  const ThinkingBrainCapsule({
    required this.reasoning,
    this.elapsedMs,
    this.elapsedProvider,
    this.startedAtMs,
    this.opening,
    this.running = true,
    this.showElapsed = true,
    super.key,
  });

  final String reasoning;
  final int? elapsedMs;
  final int Function()? elapsedProvider;
  final int? startedAtMs;
  final String? opening;
  final bool running;
  final bool showElapsed;

  @override
  State<ThinkingBrainCapsule> createState() => _ThinkingBrainCapsuleState();
}

class _ThinkingBrainCapsuleState extends State<ThinkingBrainCapsule>
    with SingleTickerProviderStateMixin {
  bool _expanded = false;
  Ticker? _clockTicker;
  late int _elapsedBaseMs;
  int _elapsedMs = 0;
  int _clockElapsedMs = 0;

  @override
  void initState() {
    super.initState();
    _resetClockAnchor();
    _syncClock();
  }

  void _resetClockAnchor() {
    final now = DateTime.now().millisecondsSinceEpoch;
    _elapsedBaseMs = widget.elapsedMs ??
        (widget.startedAtMs == null
            ? 0
            : (now - widget.startedAtMs!).clamp(0, 1 << 30));
    _elapsedMs = _elapsedBaseMs;
  }

  void _syncClock() {
    if (!widget.running || !widget.showElapsed) {
      _clockTicker?.stop(canceled: false);
      return;
    }
    _clockTicker ??= createTicker((elapsed) {
      if (!mounted || !widget.running || !widget.showElapsed) return;
      final sharedElapsed = widget.elapsedProvider?.call();
      final anchor = widget.startedAtMs;
      _clockElapsedMs = elapsed.inMilliseconds;
      final next = sharedElapsed ?? (anchor == null
          ? _elapsedBaseMs + _clockElapsedMs
          : (DateTime.now().millisecondsSinceEpoch - anchor).clamp(0, 1 << 30));
      int bucket(int ms) => ms < 1000 ? ms ~/ 16 : 64 + (ms + 50) ~/ 100;
      if (bucket(next) != bucket(_elapsedMs)) {
        setState(() => _elapsedMs = next);
      }
    });
    if (!_clockTicker!.isActive) _clockTicker!.start();
  }

  @override
  void didUpdateWidget(covariant ThinkingBrainCapsule oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.elapsedProvider != null) {
      _elapsedMs = widget.elapsedProvider!.call();
    } else if (widget.elapsedMs != oldWidget.elapsedMs &&
        widget.elapsedMs != null) {
      _elapsedBaseMs = widget.elapsedMs!;
      _clockElapsedMs = 0;
    } else if (widget.startedAtMs != oldWidget.startedAtMs &&
        widget.startedAtMs != null) {
      _elapsedBaseMs =
          (DateTime.now().millisecondsSinceEpoch - widget.startedAtMs!)
              .clamp(0, 1 << 30);
    } else if (widget.startedAtMs == null &&
        widget.elapsedMs != oldWidget.elapsedMs) {
      _elapsedBaseMs = widget.elapsedMs ?? 0;
    }
    if ((!widget.running || !widget.showElapsed) &&
        (oldWidget.running && oldWidget.showElapsed)) {
      _elapsedMs = widget.elapsedProvider?.call() ??
          (widget.startedAtMs == null
              ? _elapsedBaseMs + _clockElapsedMs
              : DateTime.now().millisecondsSinceEpoch - widget.startedAtMs!);
    } else if (!widget.running) {
      _elapsedMs = widget.elapsedMs ?? _elapsedMs;
    }
    _syncClock();
  }

  @override
  void dispose() {
    _clockTicker?.dispose();
    super.dispose();
  }

  String? _lastSnippetSource;
  String _snippet = '';
  String _tailSnippet(String clean) {
    if (_lastSnippetSource != clean) {
      _lastSnippetSource = clean;
      _snippet = clean.substring(clean.lastIndexOf('\n') + 1).trim();
    }
    return _snippet;
  }

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final clean = widget.reasoning.trim();
    final ms = widget.running ? _elapsedMs : (widget.elapsedMs ?? _elapsedMs);
    final durationText =
        widget.showElapsed && ms > 0 ? _superBrainDuration(ms) : '';
    final header = widget.running
        ? '${_text(context, 'Thinking', '正在思考')}${durationText.isNotEmpty ? ' · $durationText' : ''}'
        : _text(context, 'Thought process', '已思考');
    final snippet =
        clean.isNotEmpty ? _tailSnippet(clean) : (widget.opening?.trim() ?? '');
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 4),
      child: SizedBox(
        width: double.infinity,
        child: Material(
          color: widget.running
              ? scheme.primaryContainer.withValues(alpha: 0.28)
              : SurfaceLevel.card.colorOf(scheme),
          shape: RoundedSuperellipseBorder(
            side: BorderSide(
              color: widget.running
                  ? scheme.primary.withValues(alpha: 0.28)
                  : scheme.outlineVariant.withValues(alpha: 0.45),
            ),
            borderRadius: const BorderRadius.all(Radius.circular(16)),
          ),
          clipBehavior: Clip.antiAlias,
          child: InkWell(
            key: const ValueKey('thinking-capsule-toggle'),
            onTap: clean.isEmpty
                ? null
                : () => setState(() => _expanded = !_expanded),
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  Row(children: [
                    Container(
                      width: 24,
                      height: 24,
                      alignment: Alignment.center,
                      decoration: BoxDecoration(
                        color: widget.running
                            ? scheme.primary.withValues(alpha: 0.14)
                            : SurfaceLevel.inset.colorOf(scheme),
                        shape: BoxShape.circle,
                      ),
                      child: widget.running
                          ? SizedBox(
                              width: 13,
                              height: 13,
                              child: CircularProgressIndicator(
                                strokeWidth: 2,
                                color: scheme.primary,
                              ),
                            )
                          : AppIcon(Icons.psychology_outlined,
                              size: 14, color: scheme.primary),
                    ),
                    const SizedBox(width: 10),
                    Expanded(
                      child: Text(
                        header,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: Theme.of(context).textTheme.labelMedium?.copyWith(
                              fontWeight: FontWeight.w600,
                              fontFeatures: const [
                                FontFeature.tabularFigures()
                              ],
                              color: widget.running
                                  ? scheme.onSurface
                                  : scheme.onSurfaceVariant,
                            ),
                      ),
                    ),
                    if (!widget.running && durationText.isNotEmpty) ...[
                      const SizedBox(width: 8),
                      Container(
                        padding: const EdgeInsets.symmetric(
                            horizontal: 8, vertical: 2),
                        decoration: BoxDecoration(
                          color: SurfaceLevel.inset.colorOf(scheme),
                          borderRadius: BorderRadius.circular(999),
                        ),
                        child: Text(
                          durationText,
                          style: Theme.of(context).textTheme.labelSmall?.copyWith(
                                fontWeight: FontWeight.w600,
                                fontFeatures: const [
                                  FontFeature.tabularFigures()
                                ],
                                color: scheme.onSurfaceVariant,
                              ),
                        ),
                      ),
                    ],
                    if (clean.isNotEmpty) ...[
                      const SizedBox(width: 4),
                      AnimatedRotation(
                        turns: _expanded ? 0.5 : 0.0,
                        duration: const Duration(milliseconds: 200),
                        curve: Curves.easeOutCubic,
                        child: AppIcon(
                          Icons.expand_more,
                          size: 18,
                          color: scheme.onSurfaceVariant,
                        ),
                      ),
                    ],
                  ]),
                  AnimatedSize(
                    duration: const Duration(milliseconds: 220),
                    curve: Curves.easeOutCubic,
                    alignment: Alignment.topCenter,
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: [
                        if (!_expanded && widget.running && snippet.isNotEmpty)
                          Padding(
                            padding: const EdgeInsets.only(top: 6),
                            child: Text(
                              snippet,
                              maxLines: 2,
                              overflow: TextOverflow.ellipsis,
                              style: Theme.of(context)
                                  .textTheme
                                  .bodySmall
                                  ?.copyWith(
                                    height: 1.45,
                                    color: scheme.onSurfaceVariant,
                                  ),
                            ),
                          ),
                        if (_expanded && clean.isNotEmpty) ...[
                          const SizedBox(height: 8),
                          Divider(
                            height: 1,
                            color: scheme.outlineVariant.withValues(alpha: 0.45),
                          ),
                          const SizedBox(height: 8),
                          Container(
                            padding: const EdgeInsets.only(left: 10),
                            decoration: BoxDecoration(
                              border: Border(
                                left: BorderSide(
                                  color: scheme.primary.withValues(alpha: 0.38),
                                  width: 2.2,
                                ),
                              ),
                            ),
                            child: ConstrainedBox(
                              constraints: const BoxConstraints(maxHeight: 260),
                              child: SingleChildScrollView(
                                child: MozeSelectableText(
                                  clean,
                                  style: Theme.of(context)
                                      .textTheme
                                      .bodySmall
                                      ?.copyWith(
                                        color: scheme.onSurfaceVariant,
                                        height: 1.5,
                                      ),
                                ),
                              ),
                            ),
                          ),
                          const SizedBox(height: 4),
                          Align(
                            alignment: Alignment.centerRight,
                            child: TextButton.icon(
                              style: TextButton.styleFrom(
                                visualDensity: VisualDensity.compact,
                                padding: const EdgeInsets.symmetric(
                                    horizontal: 10, vertical: 4),
                              ),
                              onPressed: () {
                                unawaited(
                                    Clipboard.setData(ClipboardData(text: clean)));
                                ScaffoldMessenger.maybeOf(context)?.showSnackBar(
                                  SnackBar(
                                    content: Text(_text(context,
                                        'Thoughts copied', '已复制思考过程')),
                                    duration: const Duration(seconds: 2),
                                  ),
                                );
                              },
                              icon: const AppIcon(Icons.copy_outlined, size: 14),
                              label: Text(_text(context, 'Copy', '复制思考')),
                            ),
                          ),
                        ],
                      ],
                    ),
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}

class SuperBrainStatusCapsule extends StatelessWidget {
  const SuperBrainStatusCapsule(
      {required this.activity, required this.onTap, super.key});

  final Map<String, Object?> activity;
  final VoidCallback onTap;

  bool get _running => '${activity['phase'] ?? 'done'}' == 'running';

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final mode = _superBrainModeLabel(context, activity);
    final rounds = (activity['roundsUsed'] as num?)?.toInt() ?? 0;
    final elapsed = (activity['elapsedMs'] as num?)?.toInt() ?? 0;
    final terminals = activity['terminals'] is List
        ? (activity['terminals'] as List)
        : const [];
    final liveLabel = _liveReviewLabel(context, activity);
    final title = liveLabel != null
        ? _text(context, 'Super Brain · Mid-task review', '超级大脑 · 执行中复核')
        : _running
        ? _text(context, 'Super Brain · reviewing', '超级大脑 · 合议中')
        : '${_text(context, 'Super Brain', '超级大脑')} · $mode';
    final triggerText =
        _superBrainTriggerLabel(context, '${activity['triggeredBy'] ?? ''}');
    final subtitle = _running
        ? (terminals.isEmpty
            ? '$triggerText · ${_text(context, '3 terminals cross-checking', '3 个终端正在交叉验证')}'
            : '$triggerText · ${_text(context, '${terminals.length} terminals reported', '已完成 ${terminals.length} 个终端')}${elapsed > 0 ? ' · ${_superBrainDuration(elapsed)}' : ''}')
        : [
            '$rounds ${_text(context, rounds == 1 ? 'round' : 'rounds', '轮')}',
            _superBrainDuration(elapsed),
            '${terminals.length} ${_text(context, 'terminals', '端')}',
          ].join(' · ');
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 4),
      child: Material(
        color: SurfaceLevel.card.colorOf(scheme),
        shape: const RoundedSuperellipseBorder(
            borderRadius: BorderRadius.all(Radius.circular(16))),
        clipBehavior: Clip.antiAlias,
        child: InkWell(
          key: const ValueKey('super-brain-status-tap'),
          borderRadius: const BorderRadius.all(Radius.circular(16)),
          onTap: onTap,
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 9),
            child: Row(children: [
              _running
                  ? SizedBox(
                      width: 18,
                      height: 18,
                      child: CircularProgressIndicator(
                          strokeWidth: 2, color: scheme.primary))
                  : AppIcon(Icons.psychology_outlined,
                      size: 20, color: scheme.primary),
              const SizedBox(width: 10),
              Expanded(
                child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(title,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: Theme.of(context)
                              .textTheme
                              .labelLarge
                              ?.copyWith(fontWeight: FontWeight.w600)),
                      const SizedBox(height: 1),
                      Text(liveLabel ?? subtitle,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: Theme.of(context)
                              .textTheme
                              .labelSmall
                              ?.copyWith(color: scheme.onSurfaceVariant)),
                    ]),
              ),
              const SizedBox(width: 4),
              AppIcon(Icons.chevron_right,
                  size: 18, color: scheme.onSurfaceVariant),
            ]),
          ),
        ),
      ),
    );
  }
}

class SuperBrainDetailSheet extends StatefulWidget {
  const SuperBrainDetailSheet({required this.activity, super.key});

  final Map<String, Object?> activity;

  @override
  State<SuperBrainDetailSheet> createState() => _SuperBrainDetailSheetState();
}

class _SuperBrainDetailSheetState extends State<SuperBrainDetailSheet> {
  int _page = 0;

  @override
  Widget build(BuildContext context) {
    final activity = widget.activity;
    final scheme = Theme.of(context).colorScheme;
    final running = '${activity['phase'] ?? 'done'}' == 'running';
    final terminals = activity['terminals'] is List
        ? (activity['terminals'] as List)
            .whereType<Map>()
            .map((item) => Map<String, Object?>.from(item))
            .toList()
        : <Map<String, Object?>>[];
    final rounds = (activity['roundsUsed'] as num?)?.toInt() ?? 0;
    final elapsed = (activity['elapsedMs'] as num?)?.toInt() ?? 0;
    final decision = '${activity['decision'] ?? ''}'.trim();
    final antiPattern = '${activity['antiPatternNote'] ?? ''}'.trim();
    return DraggableScrollableSheet(
      expand: false,
      initialChildSize: .78,
      minChildSize: .45,
      maxChildSize: .96,
      builder: (context, controller) => ListView(
        key: const ValueKey('super-brain-detail'),
        controller: controller,
        padding: const EdgeInsets.fromLTRB(18, 0, 18, 24),
        children: [
          Row(children: [
            AppIcon(
                running ? Icons.psychology_outlined : Icons.verified_outlined,
                color: scheme.primary),
            const SizedBox(width: 10),
            Expanded(
              child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(_text(context, 'Super Brain review', '超级大脑合议'),
                        style: Theme.of(context).textTheme.titleMedium),
                    if (_liveReviewLabel(context, activity) case final label?)
                      Text(label, style: Theme.of(context).textTheme.bodySmall),
                    const SizedBox(height: 2),
                    Text(
                        '${_superBrainModeLabel(context, activity)} · '
                        '${_superBrainTriggerLabel(context, '${activity['triggeredBy'] ?? ''}')}',
                        style: Theme.of(context)
                            .textTheme
                            .labelSmall
                            ?.copyWith(color: scheme.onSurfaceVariant)),
                  ]),
            ),
            Chip(
              visualDensity: VisualDensity.compact,
              label: Text(running
                  ? _text(context, 'Reviewing', '合议中')
                  : _text(context, 'Done', '已完成')),
            ),
          ]),
          const SizedBox(height: 8),
          Wrap(spacing: 8, runSpacing: 6, children: [
            _superBrainMetaChip(context, Icons.repeat,
                '$rounds ${_text(context, rounds == 1 ? 'round' : 'rounds', '轮')}'),
            _superBrainMetaChip(
                context, Icons.timer_outlined, _superBrainDuration(elapsed)),
            _superBrainMetaChip(context, Icons.hub_outlined,
                '${terminals.length} ${_text(context, 'terminals', '端')}'),
          ]),
          if (running) ...[
            const SizedBox(height: 14),
            const LinearProgressIndicator(minHeight: 3),
            const SizedBox(height: 8),
            Text(
                _text(
                    context,
                    'Each terminal is reviewing independently. Results will appear here and in the transcript.',
                    '各终端正在独立审阅，结论会同步到这里和聊天记录。'),
                style: Theme.of(context)
                    .textTheme
                    .bodySmall
                    ?.copyWith(color: scheme.onSurfaceVariant)),
          ],
          if (terminals.isNotEmpty) ...[
            const SizedBox(height: 16),
            Text(_text(context, 'Terminal findings', '各终端结论'),
                style: Theme.of(context).textTheme.titleSmall),
            const SizedBox(height: 8),
            SizedBox(
              height: 300,
              child: PageView.builder(
                key: const ValueKey('super-brain-terminals-pageview'),
                itemCount: terminals.length,
                onPageChanged: (page) => setState(() => _page = page),
                itemBuilder: (context, index) =>
                    _terminalCard(context, terminals[index]),
              ),
            ),
            const SizedBox(height: 8),
            Row(mainAxisAlignment: MainAxisAlignment.center, children: [
              for (var i = 0; i < terminals.length; i++)
                GestureDetector(
                  onTap: () => setState(() => _page = i),
                  child: Container(
                    width: i == _page ? 18 : 7,
                    height: 7,
                    margin: const EdgeInsets.symmetric(horizontal: 3),
                    decoration: BoxDecoration(
                        color:
                            i == _page ? scheme.primary : scheme.outlineVariant,
                        borderRadius:
                            const BorderRadius.all(Radius.circular(4))),
                  ),
                ),
            ]),
          ],
          if (decision.isNotEmpty) ...[
            const SizedBox(height: 16),
            Text(_text(context, 'Final decision', '最终结论'),
                style: Theme.of(context).textTheme.titleSmall),
            const SizedBox(height: 8),
            Card(
              margin: EdgeInsets.zero,
              color: scheme.surfaceContainerHigh,
              child: Padding(
                  padding: const EdgeInsets.all(14),
                  child: ChatMarkdown(data: decision)),
            ),
          ],
          if (antiPattern.isNotEmpty) ...[
            const SizedBox(height: 12),
            Card(
              margin: EdgeInsets.zero,
              color: scheme.errorContainer.withValues(alpha: .3),
              child: Padding(
                padding: const EdgeInsets.all(12),
                child: Row(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      AppIcon(Icons.warning_amber_outlined,
                          size: 18, color: scheme.error),
                      const SizedBox(width: 8),
                      Expanded(
                          child: Text(antiPattern,
                              style: Theme.of(context).textTheme.bodySmall)),
                    ]),
              ),
            ),
          ],
          if (!running && terminals.isEmpty && decision.isEmpty) ...[
            const SizedBox(height: 12),
            Text(_text(
                context,
                'The fast pass finished without separate terminal reports.',
                '快速通道已完成，没有单独保存的终端结论。')),
          ],
        ],
      ),
    );
  }

  Widget _superBrainMetaChip(
          BuildContext context, IconData icon, String label) =>
      Container(
        padding: const EdgeInsets.symmetric(horizontal: 9, vertical: 4),
        decoration: BoxDecoration(
            color: Theme.of(context).colorScheme.surfaceContainerHighest,
            borderRadius: const BorderRadius.all(Radius.circular(999))),
        child: Row(mainAxisSize: MainAxisSize.min, children: [
          AppIcon(icon, size: 13),
          const SizedBox(width: 4),
          Text(label, style: Theme.of(context).textTheme.labelSmall),
        ]),
      );

  Widget _terminalCard(BuildContext context, Map<String, Object?> terminal) {
    final scheme = Theme.of(context).colorScheme;
    final role = '${terminal['role'] ?? ''}';
    final ok = terminal['ok'] != false;
    final elapsed = (terminal['elapsedMs'] as num?)?.toInt() ?? 0;
    final output = '${terminal['output'] ?? ''}'.trim();
    return Card(
      margin: const EdgeInsets.only(right: 8),
      color: SurfaceLevel.card.colorOf(scheme),
      shape: const RoundedSuperellipseBorder(
          borderRadius: BorderRadius.all(Radius.circular(20))),
      child: Padding(
        padding: const EdgeInsets.all(14),
        child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Row(children: [
            AppIcon(_superBrainRoleIcon(role),
                size: 20, color: ok ? scheme.primary : scheme.error),
            const SizedBox(width: 8),
            Expanded(
                child: Text(_superBrainRoleLabel(context, role),
                    style: Theme.of(context).textTheme.titleSmall)),
            Text(_superBrainDuration(elapsed),
                style: Theme.of(context)
                    .textTheme
                    .labelSmall
                    ?.copyWith(color: scheme.onSurfaceVariant)),
          ]),
          const SizedBox(height: 2),
          Text('${terminal['modelLabel'] ?? ''}',
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: Theme.of(context)
                  .textTheme
                  .labelSmall
                  ?.copyWith(color: scheme.onSurfaceVariant)),
          const SizedBox(height: 8),
          Expanded(
            child: SingleChildScrollView(
              child: MozeSelectableText(
                  output.isEmpty
                      ? _text(context, 'No report', '没有返回结论')
                      : output,
                  style: Theme.of(context).textTheme.bodySmall),
            ),
          ),
        ]),
      ),
    );
  }
}

class _ChatOpeningStatus extends StatefulWidget {
  const _ChatOpeningStatus({this.text});

  final String? text;

  @override
  State<_ChatOpeningStatus> createState() => _ChatOpeningStatusState();
}

class _ChatOpeningStatusState extends State<_ChatOpeningStatus>
    with SingleTickerProviderStateMixin {
  late final _pulse = AnimationController(
    vsync: this,
    duration: const Duration(milliseconds: 1050),
  );

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _updateAnimation();
  }

  @override
  void didUpdateWidget(covariant _ChatOpeningStatus oldWidget) {
    super.didUpdateWidget(oldWidget);
    _updateAnimation();
  }

  void _updateAnimation() {
    if (widget.text != null || MediaQuery.disableAnimationsOf(context)) {
      _pulse.stop();
    } else if (!_pulse.isAnimating) {
      _pulse.repeat();
    }
  }

  @override
  void dispose() {
    _pulse.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final muted = theme.colorScheme.onSurfaceVariant;
    final line = widget.text;
    return Padding(
      padding: const EdgeInsetsDirectional.only(start: 4, top: 7, bottom: 4),
      child: Semantics(
        liveRegion: true,
        label: line ?? _text(context, 'Preparing a reply', '正在准备回复'),
        child: ExcludeSemantics(
          child: line != null
              ? Text(line,
                  style: theme.textTheme.bodyMedium?.copyWith(color: muted))
              : SizedBox(
                  height: 24,
                  child: AnimatedBuilder(
                    animation: _pulse,
                    builder: (context, _) => Row(children: [
                      for (var index = 0; index < 3; index++)
                        Container(
                          width: 5,
                          height: 5,
                          margin: const EdgeInsetsDirectional.only(end: 5),
                          decoration: BoxDecoration(
                            color: muted.withValues(
                                alpha: _pulse.isAnimating
                                    ? .42 +
                                        .38 *
                                            (1 +
                                                math.sin(2 *
                                                    math.pi *
                                                    (_pulse.value -
                                                        index / 6))) /
                                            2
                                    : .64),
                            shape: BoxShape.circle,
                          ),
                        ),
                    ]),
                  ),
                ),
        ),
      ),
    );
  }
}


class SearchPage extends StatefulWidget {
  const SearchPage(
      {required this.bots,
      required this.threads,
      required this.onOpenChat,
      this.phoneId,
      this.phoneGrant,
      this.openPhoneResult,
      super.key});
  final String? phoneId;
  final String? Function()? phoneGrant;
  final bool Function(Map<String, Object?>)? openPhoneResult;
  final List<Map<String, Object?>> bots;
  final List<Map<String, Object?>> threads;
  final Future<void> Function(String botId, String? threadId) onOpenChat;

  @override
  State<SearchPage> createState() => _SearchPageState();
}

bool _isImageAttachment(Map<String, Object?> attachment) {
  final kind = '${attachment['kind'] ?? ''}'.toLowerCase();
  final mime = '${attachment['mime'] ?? ''}'.toLowerCase();
  final name =
      '${attachment['name'] ?? attachment['path'] ?? ''}'.toLowerCase();
  return kind == 'image' ||
      mime.startsWith('image/') ||
      name.endsWith('.jpg') ||
      name.endsWith('.jpeg') ||
      name.endsWith('.png') ||
      name.endsWith('.webp') ||
      name.endsWith('.gif');
}

class _ChatMessageImageThumb extends StatefulWidget {
  const _ChatMessageImageThumb({required this.attachment});

  final Map<String, Object?> attachment;

  @override
  State<_ChatMessageImageThumb> createState() => _ChatMessageImageThumbState();
}

class _ChatMessageImageThumbState extends State<_ChatMessageImageThumb> {
  late final Future<Uint8List?> _thumb = _load();

  Future<Uint8List?> _load() async {
    final path = '${widget.attachment['path'] ?? ''}'.trim();
    if (path.isEmpty) return null;
    try {
      return await _native
          .invokeMethod<Uint8List>('getChatDraftThumbnail', {'path': path});
    } on PlatformException {
      return null;
    }
  }

  @override
  Widget build(BuildContext context) {
    final name = '${widget.attachment['name'] ?? 'Image'}';
    return FutureBuilder<Uint8List?>(
      future: _thumb,
      builder: (context, snapshot) {
        final bytes = snapshot.data;
        if (bytes == null) {
          return Chip(
              avatar: const AppIcon(Icons.image_outlined, size: 16),
              label: Text(name));
        }
        return ClipRRect(
          borderRadius: BorderRadius.circular(14),
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 220, maxHeight: 180),
            child: Image.memory(bytes, fit: BoxFit.cover),
          ),
        );
      },
    );
  }
}

// ---------------------------------------------------------------------------
// Chat side-dock panes (Moze split view). One pane shows at a time; the chat
// column stays visible on the left and the person swipes the pane strip.
// ---------------------------------------------------------------------------

class _ChatFindPane extends StatefulWidget {
  const _ChatFindPane({required this.messages, required this.onJump});

  final List<Map<String, Object?>> messages;
  final ValueChanged<String> onJump;

  @override
  State<_ChatFindPane> createState() => _ChatFindPaneState();
}

class _ChatFindPaneState extends State<_ChatFindPane> {
  final _search = TextEditingController();

  @override
  void dispose() {
    _search.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final query = _search.text.trim().toLowerCase();
    final results = query.isEmpty
        ? const <Map<String, Object?>>[]
        : widget.messages
            .where(
                (item) => '${item['text'] ?? ''}'.toLowerCase().contains(query))
            .toList()
            .reversed
            .toList();
    return Column(children: [
      Padding(
        padding: const EdgeInsets.fromLTRB(10, 10, 10, 6),
        child: TextField(
          controller: _search,
          decoration: InputDecoration(
              isDense: true,
              prefixIcon: const AppIcon(Icons.search, size: 18),
              hintText: _text(context, 'Find in conversation', '在会话中查找')),
          onChanged: (_) => setState(() {}),
        ),
      ),
      Expanded(
        child: results.isEmpty
            ? Center(
                child: Padding(
                padding: const EdgeInsets.all(12),
                child: Text(
                    query.isEmpty
                        ? _text(context, 'Search this conversation', '搜索此会话')
                        : _text(context, 'No matches', '没有匹配项'),
                    style: Theme.of(context).textTheme.bodySmall),
              ))
            : ListView.builder(
                padding: const EdgeInsets.only(bottom: 12),
                itemCount: results.length,
                itemBuilder: (context, index) {
                  final item = results[index];
                  return ListTile(
                    dense: true,
                    visualDensity: VisualDensity.compact,
                    title: Text('${item['text'] ?? ''}',
                        maxLines: 3, overflow: TextOverflow.ellipsis),
                    subtitle: Text('${item['role'] ?? ''}',
                        style: Theme.of(context).textTheme.labelSmall),
                    onTap: () => widget.onJump('${item['id'] ?? ''}'),
                  );
                },
              ),
      ),
    ]);
  }
}

class _ChatFilesPane extends StatefulWidget {
  const _ChatFilesPane();

  @override
  State<_ChatFilesPane> createState() => _ChatFilesPaneState();
}

class _ChatFilesPaneState extends State<_ChatFilesPane> {
  List<Map<String, Object?>> _files = const [];
  bool _loading = true;
  String? _error;

  @override
  void initState() {
    super.initState();
    unawaited(_load());
  }

  Future<void> _load() async {
    setState(() => _loading = true);
    try {
      final value =
          await _native.invokeMapMethod<String, Object?>('getSurfaceSnapshot', {
        'surface': 'files',
      });
      if (!mounted) return;
      setState(() {
        _files = _maps(value?['files']);
        _error = value?['error'] as String?;
        _loading = false;
      });
    } on PlatformException catch (error) {
      if (!mounted) return;
      setState(() {
        _error = error.message;
        _loading = false;
      });
    }
  }

  Future<void> _preview(Map<String, Object?> file) async {
    String? preview;
    try {
      preview = await _native
          .invokeMethod<String>('readFilePreview', {'path': file['path']});
    } catch (_) {}
    if (!mounted) return;
    await showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      showDragHandle: true,
      builder: (sheetContext) => SizedBox(
        height: MediaQuery.sizeOf(sheetContext).height * .7,
        child: Column(children: [
          ListTile(
            title: Text('${file['name'] ?? ''}',
                maxLines: 1, overflow: TextOverflow.ellipsis),
            subtitle: Text('${file['origin'] ?? ''}'),
            trailing: IconButton(
                onPressed: () {
                  Navigator.pop(sheetContext);
                  unawaited(_native
                      .invokeMethod<void>('openFile', {'path': file['path']}));
                },
                icon: const AppIcon(Icons.open_in_new)),
          ),
          const Divider(height: 1),
          Expanded(
            child: preview == null
                ? Center(
                    child: Text(_text(context, 'No inline preview', '无法内联预览')))
                : SingleChildScrollView(
                    padding: const EdgeInsets.all(14),
                    child: MozeSelectableText(preview),
                  ),
          ),
        ]),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    if (_loading && _files.isEmpty) {
      return const Center(child: CircularProgressIndicator());
    }
    if (_error != null && _files.isEmpty) {
      return Center(
        child: Padding(
          padding: const EdgeInsets.all(12),
          child: Column(mainAxisSize: MainAxisSize.min, children: [
            Text(_error!, textAlign: TextAlign.center),
            const SizedBox(height: 8),
            TextButton(
                onPressed: () => unawaited(_load()),
                child: Text(_text(context, 'Try again', '重试'))),
          ]),
        ),
      );
    }
    if (_files.isEmpty) {
      return Center(
          child: Text(_text(context, 'No files yet', '还没有文件'),
              style: Theme.of(context).textTheme.bodySmall));
    }
    return ListView.builder(
      padding: const EdgeInsets.only(bottom: 12),
      itemCount: _files.length,
      itemBuilder: (context, index) {
        final file = _files[index];
        final name = '${file['name'] ?? ''}';
        return ListTile(
          dense: true,
          visualDensity: VisualDensity.compact,
          leading: MozeFileGlyph(name, image: file['isImage'] == true),
          title: MozeFileNameLine(name),
          subtitle: MozeFileMetadata(
            size: file['size'] is num
                ? _formatBytes((file['size'] as num).toInt())
                : '',
            origin: '${file['origin'] ?? ''}',
            modified: (file['modified'] as num?)?.toInt(),
          ),
          onTap: () => unawaited(_preview(file)),
        );
      },
    );
  }
}

class _ChatTasksPane extends StatefulWidget {
  const _ChatTasksPane({required this.onOpenChat});

  final void Function(String botId, String threadId) onOpenChat;

  @override
  State<_ChatTasksPane> createState() => _ChatTasksPaneState();
}

class _ChatTasksPaneState extends State<_ChatTasksPane> {
  List<Map<String, Object?>> _routines = const [];
  bool _loading = true;
  String? _error;

  @override
  void initState() {
    super.initState();
    unawaited(_load());
  }

  Future<void> _load() async {
    setState(() => _loading = true);
    try {
      final value =
          await _native.invokeMapMethod<String, Object?>('getSurfaceSnapshot', {
        'surface': 'routines',
      });
      if (!mounted) return;
      setState(() {
        _routines = _maps(value?['routines']);
        _error = value?['error'] as String?;
        _loading = false;
      });
    } on PlatformException catch (error) {
      if (!mounted) return;
      setState(() {
        _error = error.message;
        _loading = false;
      });
    }
  }

  Future<void> _toggle(Map<String, Object?> routine, bool enabled) async {
    try {
      await _native.invokeMethod<void>(
          'setRoutineEnabled', {'id': routine['id'], 'enabled': enabled});
      await _load();
    } on PlatformException catch (error) {
      if (!mounted) return;
      ScaffoldMessenger.maybeOf(context)?.showSnackBar(SnackBar(
          content: Text(error.message ?? 'The task could not be updated.')));
    }
  }

  @override
  Widget build(BuildContext context) {
    if (_loading && _routines.isEmpty) {
      return const Center(child: CircularProgressIndicator());
    }
    if (_error != null && _routines.isEmpty) {
      return Center(
          child: Padding(
              padding: const EdgeInsets.all(12),
              child: Text(_error!, textAlign: TextAlign.center)));
    }
    if (_routines.isEmpty) {
      return Center(
          child: Text(_text(context, 'No tasks yet', '还没有任务'),
              style: Theme.of(context).textTheme.bodySmall));
    }
    return ListView.builder(
      padding: const EdgeInsets.only(bottom: 12),
      itemCount: _routines.length,
      itemBuilder: (context, index) {
        final routine = _routines[index];
        return ListTile(
          dense: true,
          visualDensity: VisualDensity.compact,
          leading: AppIcon(
              routine['needsYou'] == true
                  ? Icons.error_outline
                  : Icons.schedule_outlined,
              size: 20),
          title: Text('${routine['name'] ?? ''}',
              maxLines: 1, overflow: TextOverflow.ellipsis),
          subtitle: Text(
              '${routine['target'] ?? ''}${routine['lastStatus'] == null ? '' : ' · ${routine['lastStatus']}'}',
              maxLines: 1,
              overflow: TextOverflow.ellipsis),
          trailing: Switch(
            value: routine['enabled'] == true,
            onChanged: (enabled) => unawaited(_toggle(routine, enabled)),
          ),
        );
      },
    );
  }
}

/// The virtual screen's Browser: the app's real in-app browser (per-bot
/// profile, tabs, find, downloads) embedded through the `moze/browser`
/// platform view. Flutter draws only the chrome pieces it needs.
class _ChatWebPane extends StatefulWidget {
  const _ChatWebPane({
    required this.url,
    required this.active,
    required this.onOpenUrl,
    required this.botId,
    required this.threadId,
  });

  final String url;
  final bool active;
  final ValueChanged<String> onOpenUrl;
  final String botId;
  final String? threadId;

  @override
  State<_ChatWebPane> createState() => _ChatWebPaneState();
}

class _ChatWebPaneState extends State<_ChatWebPane> {
  late final String _initialUrl = widget.url;
  late final TextEditingController _address =
      TextEditingController(text: widget.url);
  int? _paneId;

  @override
  void didUpdateWidget(covariant _ChatWebPane oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.active != widget.active) {
      unawaited(_paneAction('setActive', widget.active.toString()));
    }
    if (oldWidget.url != widget.url) {
      _address.text = widget.url;
      // A bot or the person navigated this pane: load it in the real browser.
      if (widget.url.isNotEmpty) _paneAction('load', widget.url);
    }
  }

  @override
  void dispose() {
    _address.dispose();
    super.dispose();
  }

  Future<void> _paneAction(String action, [String? value]) async {
    if (defaultTargetPlatform != TargetPlatform.android) return;
    final id = _paneId;
    if (id == null) return;
    try {
      await _native.invokeMethod<String>('browserPaneAction', {
        'id': id,
        'action': action,
        if (value != null) 'value': value,
      });
    } on PlatformException {
      // The pane went away mid-action; the next frame recreates it.
    } on MissingPluginException {
      // Non-Android host.
    }
  }

  void _go() {
    final value = _address.text.trim();
    if (value.isEmpty) return;
    if (value == widget.url) {
      unawaited(_paneAction('reload'));
    } else {
      widget.onOpenUrl(value);
    }
  }

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return Column(children: [
      Padding(
        padding: const EdgeInsets.fromLTRB(8, 6, 4, 4),
        child: Row(children: [
          IconButton(
              tooltip: _text(context, 'Back', '后退'),
              visualDensity: VisualDensity.compact,
              onPressed: () => unawaited(_paneAction('back')),
              icon: const AppIcon(Icons.arrow_back, size: 17)),
          Expanded(
            child: TextField(
              controller: _address,
              textInputAction: TextInputAction.go,
              style: Theme.of(context).textTheme.bodySmall,
              decoration: InputDecoration(
                isDense: true,
                contentPadding:
                    const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
                border:
                    OutlineInputBorder(borderRadius: BorderRadius.circular(14)),
                hintText: _text(context, 'Enter a web address', '输入网址'),
              ),
              onSubmitted: (_) => _go(),
            ),
          ),
          IconButton(
              tooltip: _text(context, 'Open', '打开'),
              visualDensity: VisualDensity.compact,
              onPressed: _go,
              icon: const AppIcon(Icons.arrow_forward, size: 18)),
          IconButton(
              tooltip: _text(context, 'Reload', '刷新'),
              visualDensity: VisualDensity.compact,
              onPressed: () => unawaited(_paneAction('reload')),
              icon: const AppIcon(Icons.refresh, size: 18)),
        ]),
      ),
      Divider(height: 1, color: scheme.outlineVariant.withValues(alpha: .3)),
      Expanded(
        child: defaultTargetPlatform == TargetPlatform.android
            ? AndroidView(
                viewType: 'moze/browser',
                creationParams: {
                  'url': _initialUrl,
                  'active': widget.active,
                  'botId': widget.botId,
                  if (widget.threadId != null) 'threadId': widget.threadId,
                },
                creationParamsCodec: const StandardMessageCodec(),
                onPlatformViewCreated: (id) {
                  _paneId = id;
                  unawaited(_paneAction('setActive', widget.active.toString()));
                  if (widget.url != _initialUrl && widget.url.isNotEmpty) {
                    unawaited(_paneAction('load', widget.url));
                  }
                },
              )
            : Center(
                child: Padding(
                  padding: const EdgeInsets.all(24),
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      const AppIcon(Icons.public_outlined, size: 36),
                      const SizedBox(height: 12),
                      Text(
                        _text(
                          context,
                          'Open this link in your default browser.',
                          '在默认浏览器中打开此链接。',
                        ),
                        textAlign: TextAlign.center,
                      ),
                      if (_address.text.trim().isNotEmpty) ...[
                        const SizedBox(height: 12),
                        FilledButton.tonalIcon(
                          onPressed: () => unawaited(_native.invokeMethod<void>(
                            'openExternalUrl',
                            {'url': _address.text.trim()},
                          )),
                          icon: const AppIcon(Icons.open_in_new, size: 18),
                          label: Text(_text(context, 'Open link', '打开链接')),
                        ),
                      ],
                    ],
                  ),
                ),
              ),
      ),
    ]);
  }
}
