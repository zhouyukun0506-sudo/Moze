part of 'main.dart';

class SettingsHubPage extends StatefulWidget {
  const SettingsHubPage({
    required this.running,
    required this.language,
    required this.onLanguageChanged,
    required this.showToolCalls,
    required this.onShowToolCallsChanged,
    this.onPersistShowToolCalls,
    required this.onOpenNativeRoute,
    required this.onOpenAppearance,
    this.onBotsChanged,
    this.onReopenWelcome,
    this.appearanceMode,
    super.key,
  });

  final bool running;
  final String? appearanceMode;
  final String language;
  final ValueChanged<String> onLanguageChanged;
  final bool showToolCalls;
  final ValueChanged<bool> onShowToolCallsChanged;
  final Future<bool> Function(bool)? onPersistShowToolCalls;
  final ValueChanged<String> onOpenNativeRoute;
  final VoidCallback onOpenAppearance;

  /// Re-reads Home after a bot is restored from the hidden list.
  final Future<void> Function()? onBotsChanged;

  /// Replays the first-use guide (set up a model, pair a device, skip).
  final Future<void> Function()? onReopenWelcome;

  @override
  State<SettingsHubPage> createState() => _SettingsHubPageState();
}

class _SettingsHubPageState extends State<SettingsHubPage>
    with WidgetsBindingObserver {
  late bool _showToolCalls = widget.showToolCalls;
  bool _savingShowToolCalls = false;
  String get _language =>
      context.getInheritedWidgetOfExactType<_WindowContent>()?.shell.language ??
      widget.language;
  bool? _allFilesAccess;
  Map<String, Object?>? _activeWorkspace;
  final _search = TextEditingController();
  final _commandFocus =
      FocusNode(debugLabel: 'Settings commands', skipTraversal: true);
  final _focus = FocusNode(debugLabel: 'Find a setting');
  final _results = ScrollController(keepScrollOffset: false);
  final _recent = <String>[];
  final _opened = Stopwatch();
  String? _lastOpened;
  String _activeSection = 'common';
  bool _opening = false;
  bool _advancedOpen = false;
  bool _recentOnly = false;
  bool _featuresStarted = false;
  bool _loadingFeatures = false;
  bool _featuresUnavailable = false;
  int _refreshVersion = 0;
  List<Map<String, Object?>> _features = const [];
  late final Future<void> _historyReady;
  bool _historyCanWrite = false;
  Future<void> _historyWrite = Future<void>.value();

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _historyReady = _loadHistory();
    _refresh();
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _focus.dispose();
    _commandFocus.dispose();
    _search.dispose();
    _results.dispose();
    super.dispose();
  }

  void _refresh() {
    final epoch = ++_refreshVersion;
    unawaited(_refreshFileAccess(epoch));
    unawaited(_refreshWorkspace(epoch));
    if (_featuresStarted) unawaited(_loadFeatures());
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed) {
      _opening = false;
      _refresh();
    }
  }

  Future<void> _refreshFileAccess(int epoch) async {
    if (defaultTargetPlatform != TargetPlatform.android) return;
    bool? granted;
    try {
      granted = await _native.invokeMethod<bool>('getAllFilesAccess');
    } catch (e, st) {
          // Unknown permission is not the same as an explicit denial.
          mozeLog.warn('settings_hub_pages', 'caught exception in settings_hub_pages._refreshFileAccess', e, st);
        }
    if (mounted && epoch == _refreshVersion) {
      setState(() => _allFilesAccess = granted);
    }
  }

  Future<void> _refreshWorkspace(int epoch) async {
    try {
      final ws =
          await _native.invokeMapMethod<String, Object?>('getActiveWorkspace');
      if (mounted && epoch == _refreshVersion) {
        setState(() => _activeWorkspace = ws);
      }
    } catch (e, st) {
          mozeLog.warn('settings_hub_pages', 'caught exception in settings_hub_pages.setState', e, st);
        }
  }

  @override
  void didUpdateWidget(covariant SettingsHubPage oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (!_savingShowToolCalls &&
        oldWidget.showToolCalls != widget.showToolCalls) {
      _showToolCalls = widget.showToolCalls;
    }
  }

  Future<void> _loadHistory() async {
    try {
      final saved = await _native.invokeMapMethod<String, Object?>(
          'getWidgetState',
          {'key': _settingHistoryKey}).timeout(const Duration(seconds: 3));
      if (saved == null ||
          (saved.isNotEmpty && (saved.length != 1 || saved['ids'] is! List))) {
        return;
      }
      // An empty map is the native first-use reply. A failed/malformed read
      // falls back to this window's recents without truncating saved state.
      _historyCanWrite = true;
      final older = (saved['ids'] as List? ?? const [])
          .whereType<String>()
          .where((id) => _settingIds.contains(id));
      final merged =
          {..._recent, ...older}.take(_settingsHistoryLimit).toList();
      _recent
        ..clear()
        ..addAll(merged);
      if (mounted) setState(() {});
    } catch (e, st) {
          // An older bridge can still offer recents for the current window.
          mozeLog.warn('settings_hub_pages', 'caught exception in settings_hub_pages.setState', e, st);
        }
  }

  void _remember(String id) {
    if (!_settingIds.contains(id)) return;
    setState(() {
      _recent
        ..remove(id)
        ..insert(0, id);
      if (_recent.length > _settingsHistoryLimit) _recent.removeLast();
    });
    _historyWrite = _historyWrite.then((_) async {
      await _historyReady;
      if (!_historyCanWrite) return;
      try {
        await _native.invokeMethod<void>('saveWidgetState', {
          'key': _settingHistoryKey,
          'state': {'ids': List<String>.of(_recent)}
        });
      } catch (e, st) {
          // The setting itself is independent of history storage.
          mozeLog.warn('settings_hub_pages', 'caught exception in settings_hub_pages.of', e, st);
        }
    });
  }

  Future<void> _loadFeatures() async {
    if (_loadingFeatures ||
        !_mozeLayoutComponentVisible('settings', 'app') ||
        !_mozeLayoutComponentVisible('features', 'switches')) {
      return;
    }
    setState(() {
      _featuresStarted = true;
      _loadingFeatures = true;
      _featuresUnavailable = false;
    });
    try {
      final data = await _native
          .invokeMapMethod<String, Object?>('getFeatures')
          .timeout(const Duration(seconds: 8));
      if (!mounted) return;
      final rows = data?['features'];
      final seen = <String>{};
      _features = rows is List
          ? [
              for (final item in rows.whereType<Map>())
                if (item['key'] is String && seen.add(item['key'] as String))
                  Map<String, Object?>.from(item)
            ]
          : const [];
      _featuresUnavailable = _features.isEmpty;
    } catch (_) {
      _features = const [];
      _featuresUnavailable = true;
    } finally {
      if (mounted) setState(() => _loadingFeatures = false);
    }
  }

  void _filter(String value) {
    if (_results.hasClients) _results.jumpTo(0);
    setState(() {
      if (value.trim().isNotEmpty) _recentOnly = false;
    });
    if (value.trim().isNotEmpty && !_featuresStarted) {
      unawaited(_loadFeatures());
    }
  }

  void _clear() {
    _search.clear();
    _filter('');
    if (defaultTargetPlatform == TargetPlatform.macOS) {
      _commandFocus.requestFocus();
    } else {
      _focus.unfocus();
    }
  }

  void _feedback(String en, String zh) {
    if (!mounted) return;
    showMozeNotice(context, _l(en, zh));
  }

  Future<void> _toggleShowToolCalls(bool enabled) async {
    if (_savingShowToolCalls) return;
    final previous = _showToolCalls;
    setState(() {
      _showToolCalls = enabled;
      _savingShowToolCalls = true;
    });
    var ok = true;
    try {
      if (widget.onPersistShowToolCalls != null) {
        ok = await widget.onPersistShowToolCalls!(enabled);
      } else {
        widget.onShowToolCallsChanged(enabled);
      }
    } catch (_) {
      ok = false;
    }
    if (!mounted) return;
    setState(() {
      _savingShowToolCalls = false;
      if (!ok) _showToolCalls = previous;
    });
    if (ok) {
      _remember('show-tools');
    } else {
      _feedback('Could not save this setting. Try again.', '设置保存失败，请重试。');
    }
  }

  Future<void> _open(_Setting row, BuildContext anchor) async {
    if (_opening ||
        (_lastOpened == row.id &&
            _opened.isRunning &&
            _opened.elapsed < MozeMotion.enter)) {
      return;
    }
    _opened
      ..reset()
      ..start();
    _opening = true;
    _lastOpened = row.id;
    if (defaultTargetPlatform == TargetPlatform.macOS) {
      _commandFocus.requestFocus();
    } else {
      _focus.unfocus();
    }
    try {
      final id = row.id;
      if (id == 'show-tools') {
        await _toggleShowToolCalls(!_showToolCalls);
        return;
      }
      if (id.startsWith('feature:') || id == 'brain') {
        _remember('features');
        await Navigator.of(context).push<void>(MozePageRoute(
            builder: (_) => FeaturesSettingsPage(initialTarget: id)));
        if (mounted) unawaited(_loadFeatures());
        return;
      }
      if (id.startsWith('advanced:')) {
        _remember('advanced');
        await Navigator.of(context).push<void>(MozePageRoute(
            builder: (_) =>
                AdvancedSettingsPage(initialTarget: id.split(':').last)));
        return;
      }
      if (id == 'welcome-guide') {
        final reopen = widget.onReopenWelcome;
        if (reopen != null) await reopen();
        return;
      }
      _remember(id);
      switch (id) {
        case 'quality-controls':
          await Navigator.of(context).push<void>(MozePageRoute(
            builder: (_) => const MozeQualityControlsPage(),
          ));
        case 'connected-apps':
          await Navigator.of(context).push<void>(MozePageRoute(
            builder: (_) => const ConnectedAppsPage(),
          ));
        case 'hidden-bots':
          await Navigator.of(context).push<bool>(MozePageRoute(
            builder: (_) => HiddenBotsPage(onRestored: widget.onBotsChanged),
          ));
        case 'language':
          await _chooseLanguage(anchor);
        case 'appearance':
          widget.onOpenAppearance();
        default:
          widget.onOpenNativeRoute(id);
      }
    } catch (_) {
      _feedback('This setting could not be opened.', '无法打开此设置。');
    } finally {
      _opening = false;
    }
  }

  Future<void> _chooseLanguage(BuildContext anchor) async {
    final entries = [
      ('system', _l('Follow system', '跟随系统')),
      ('zh', '简体中文'),
      ('en', 'English')
    ];
    final selected = defaultTargetPlatform == TargetPlatform.macOS
        ? await showMozeAnchoredMenu<String>(
            context: anchor,
            semanticLabel: _l('Language', '语言'),
            items: [
                for (final entry in entries)
                  CheckedPopupMenuItem<String>(
                      checked: _language == entry.$1,
                      value: entry.$1,
                      child: Text(entry.$2))
              ])
        : await showModalBottomSheet<String>(
            context: context,
            showDragHandle: true,
            isScrollControlled: true,
            sheetAnimationStyle: MozeMotion.sheetStyle(context),
            builder: (ctx) => ElevatedSurfaceTheme(
              child: SafeArea(
                  child: SingleChildScrollView(
                padding: const EdgeInsets.fromLTRB(12, 0, 12, 12),
                child: Column(
                    mainAxisSize: MainAxisSize.min,
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      MozeSectionHeader(_l('Language', '语言')),
                      for (final entry in entries)
                        MozeSettingRow(
                            title: entry.$2,
                            selected: _language == entry.$1,
                            showChevron: false,
                            trailing: _language == entry.$1
                                ? const AppIcon(Icons.check)
                                : null,
                            onTap: () => Navigator.pop(ctx, entry.$1)),
                    ]),
              )),
            ),
          );
    if (mounted && selected != null && selected != _language) {
      widget.onLanguageChanged(selected);
    }
  }

  Widget _row(_Setting row) => Builder(builder: (anchor) {
        final toggle = row.id == 'show-tools';
        return MozeSettingRow(
          key: ValueKey(
              row.id == 'hidden-bots' ? 'hidden-bots' : 'setting-${row.id}'),
          title: row.title,
          subtitle: row.subtitle,
          icon: row.icon,
          enabled: !toggle || !_savingShowToolCalls,
          onTap: () => unawaited(_open(row, anchor)),
          trailing: toggle
              ? Switch(
                  value: _showToolCalls,
                  onChanged: _savingShowToolCalls
                      ? null
                      : (v) => unawaited(_toggleShowToolCalls(v)))
              : null,
        );
      });

  Widget _listRows(List<_Setting> rows) => SettingsGroup(
        child: Column(children: [
          for (var i = 0; i < rows.length; i++) ...[
            if (i > 0) MozeStyle.divider(context, indent: 44),
            _row(rows[i]),
          ]
        ]),
      );

  Widget _group(_SettingGroup group, List<_Setting> rows,
      {required bool split}) {
    final inside = _listRows(rows.where((e) => e.section == group.id).toList());
    if (group.id == 'advanced' && !split) {
      return MozeDisclosureRow(
        key: const ValueKey('settings-advanced-toggle'),
        title: _l('Advanced and about', '高级与关于'),
        icon: group.icon,
        expanded: _advancedOpen,
        onChanged: (v) => setState(() => _advancedOpen = v),
        child: inside,
      );
    }
    return Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
      Padding(
          padding: const EdgeInsetsDirectional.only(start: 12),
          child: MozeSectionHeader(group.title)),
      inside,
    ]);
  }

  void _find() {
    _focus.requestFocus();
    final value = _search.value;
    if (!value.isComposingRangeValid || value.composing.isCollapsed) {
      _search.selection =
          TextSelection(baseOffset: 0, extentOffset: _search.text.length);
    }
  }

  @override
  Widget build(BuildContext context) {
    final groups = _groups();
    final rows = [
      ..._directory(groups),
      if (widget.onReopenWelcome != null)
        (
          id: 'welcome-guide',
          title: _l('Welcome guide', '新手引导'),
          subtitle:
              _l('Set up a model, pair a device, or skip', '配置模型、连接设备或跳过'),
          icon: Icons.waving_hand_outlined,
          terms:
              'welcome guide onboarding setup model pair device skip 新手引导 欢迎 配置模型 连接设备 跳过',
          section: groups.any((g) => g.id == 'workspace')
              ? 'workspace'
              : (groups.isEmpty ? 'workspace' : groups.first.id),
        ),
      (
        id: 'quality-controls',
        title: _l('Budget, connections & storage', '预算、连接健康与存储'),
        subtitle: _l('Model budgets, read-only checks, cache cleanup and privacy',
            '模型预算、只读自检、缓存清理预览与私密边界'),
        icon: Icons.health_and_safety_outlined,
        terms:
            'budget model cost connection health storage cache privacy upgrade 预算 成本 连接健康 存储 缓存 私密 升级',
        section: groups.isNotEmpty ? groups.first.id : 'common',
      ),
    ];
    // A desktop opens on frequently changed controls rather than a mostly
    // empty two-row detail panel. Hidden sections stay hidden here, too.
    final commonRows = [
      for (final id in const [
        'devices',
        'ai',
        'usage',
        'language',
        'appearance',
        'show-tools',
        'features',
        'hidden-bots'
      ])
        ...rows.where((r) => r.id == id),
    ];
    final sidebar = <_SettingGroup>[
      if (commonRows.isNotEmpty)
        (
          id: 'common',
          title: _l('General', '常用设置'),
          icon: Icons.settings_outlined
        ),
      ...groups,
    ];
    final history = [
      for (final id in _recent) ...rows.where((e) => e.id == id)
    ];
    final available = history.isNotEmpty;
    final recent = _recentOnly && available;
    final query = _search.text.trim();
    final searching = query.isNotEmpty;
    final matches = searching
        ? [...rows, ..._deepResults(rows)]
            .where((r) => _matchesSetting(r, query))
            .toList()
        : <_Setting>[];
    final mac = defaultTargetPlatform == TargetPlatform.macOS;
    final selected = sidebar.where((g) => g.id == _activeSection).firstOrNull ??
        sidebar.firstOrNull;
    final scheme = Theme.of(context).colorScheme;
    final search = MozeSearchField(
      key: const ValueKey('settings-search'),
      controller: _search,
      focusNode: _focus,
      hint: _l('Search settings', '搜索设置'),
      compactHint: _l('Search', '搜索'),
      onChanged: _filter,
    );
    return CallbackShortcuts(
      bindings: {
        SingleActivator(LogicalKeyboardKey.keyF, meta: mac, control: !mac):
            _find,
        if (searching || recent)
          const SingleActivator(LogicalKeyboardKey.escape): () {
            if (recent) setState(() => _recentOnly = false);
            _clear();
          }
      },
      child: Focus(
          autofocus: mac,
          focusNode: _commandFocus,
          child: Scaffold(
            appBar:
                settingsPageBar(context, title: _l('Settings', '设置'), actions: [
              if (available)
                IconButton(
                  key: const ValueKey('settings-recent'),
                  tooltip: recent
                      ? _l('All settings', '全部设置')
                      : _l('Recently used', '最近使用'),
                  isSelected: recent,
                  onPressed: () {
                    _clear();
                    setState(() => _recentOnly = !recent);
                  },
                  icon: const AppIcon(Icons.history),
                  selectedIcon: AppIcon(Icons.history, color: scheme.primary),
                ),
              _mozePageEditAction(context, 'settings', onChanged: () {
                if (mounted) setState(() {});
              }),
            ]),
            body: SafeArea(
                top: false,
                bottom: false,
                child: LayoutBuilder(builder: (context, c) {
                  final split = mac &&
                      c.maxWidth >= 740 &&
                      MediaQuery.textScalerOf(context).scale(14) <= 22;
                  final sections = split
                      ? groups.where((g) => g.id == selected?.id).toList()
                      : groups;
                  final sectionKey =
                      split ? 'desktop-${selected?.id}' : 'phone';
                  final id = searching
                      ? 'search'
                      : recent
                          ? 'recent'
                          : sectionKey;
                  final content = <Widget>[
                    if (_activeWorkspace?['mode'] == 'mac')
                      Padding(
                          padding: const EdgeInsets.fromLTRB(12, 12, 12, 8),
                          child: MozeStatusLabel(
                              _l('Connected to ${_activeWorkspace?['label'] ?? 'Mac'}. Feature switches and server settings apply to this device.',
                                  '已连接 ${_activeWorkspace?['label'] ?? 'Mac'}。功能开关和服务端设置仅修改本机。'),
                              icon: Icons.laptop_mac_outlined)),
                    if (searching || recent) ...[
                      Padding(
                          padding: const EdgeInsetsDirectional.only(start: 12),
                          child: MozeSectionHeader(recent
                              ? _l('Recently used', '最近使用')
                              : _l('Search results', '搜索结果'))),
                      _listRows(recent ? history : matches),
                      if (searching && _loadingFeatures)
                        const LinearProgressIndicator(minHeight: 2),
                      if (searching &&
                          matches.isEmpty &&
                          !_loadingFeatures &&
                          !_featuresUnavailable)
                        MozeFeedback(
                            title: _l('No matching settings', '没有匹配的设置'),
                            icon: Icons.search,
                            actionLabel: _l('Clear search', '清除搜索'),
                            onAction: _clear),
                      if (searching && _featuresUnavailable && matches.isEmpty)
                        MozeFeedback(
                            title: _l(
                                'No matches in local settings', '本地设置中没有匹配项'),
                            message: _l(
                                'Feature switches unavailable', '暂时无法读取功能开关'),
                            icon: Icons.cloud_off_outlined,
                            actionLabel: _l('Retry', '重试'),
                            onAction: _loadFeatures),
                    ] else if (groups.isEmpty)
                      MozeFeedback(
                          title: _l('All sections are hidden', '所有分组均已隐藏'),
                          icon: Icons.tune,
                          message: _l('Use Edit this page to restore them.',
                              '点右上角“编辑此页”恢复分组。'))
                    else if (split && selected?.id == 'common') ...[
                      Padding(
                          padding: const EdgeInsetsDirectional.only(start: 12),
                          child: MozeSectionHeader(_l('General', '常用设置'))),
                      _listRows(commonRows),
                    ] else ...[
                      for (final group in sections)
                        _group(group, rows, split: split),
                    ],
                  ];
                  final list = ListView(
                    key: PageStorageKey('moze-settings-$id'),
                    controller: searching ? _results : null,
                    primary: false,
                    keyboardDismissBehavior:
                        ScrollViewKeyboardDismissBehavior.onDrag,
                    padding: EdgeInsets.only(
                        bottom: 28 + MediaQuery.paddingOf(context).bottom),
                    children: content,
                  );
                  if (!split) {
                    return Align(
                        alignment: Alignment.topCenter,
                        child: ConstrainedBox(
                            constraints: const BoxConstraints(maxWidth: 700),
                            child: Padding(
                              padding:
                                  const EdgeInsets.symmetric(horizontal: 12),
                              child: Column(children: [
                                // Keep the same editable element mounted while the
                                // IME animates, even on a short landscape screen.
                                ConstrainedBox(
                                    constraints: BoxConstraints(
                                        maxHeight: c.maxHeight * .8),
                                    child: SingleChildScrollView(
                                        primary: false,
                                        child: Padding(
                                            padding: const EdgeInsets.fromLTRB(
                                                0, 4, 0, 8),
                                            child: search))),
                                Expanded(child: list),
                              ]),
                            )));
                  }
                  return Row(children: [
                    Container(
                        key: const ValueKey('settings-sidebar'),
                        width: (c.maxWidth * .25).clamp(240, 306).toDouble(),
                        color: SurfaceLevel.card.colorOf(scheme),
                        padding: const EdgeInsets.fromLTRB(12, 8, 12, 0),
                        child: Column(children: [
                          ConstrainedBox(
                              constraints:
                                  BoxConstraints(maxHeight: c.maxHeight * .8),
                              child: SingleChildScrollView(
                                  primary: false,
                                  child: Padding(
                                      padding:
                                          const EdgeInsets.only(bottom: 10),
                                      child: search))),
                          Expanded(
                              child: ListView(
                            key: const PageStorageKey(
                                'moze-settings-navigation'),
                            primary: false,
                            children: [
                              for (final group in sidebar)
                                MozeSettingRow(
                                    key: ValueKey(
                                        'settings-section-${group.id}'),
                                    title: group.title,
                                    icon: group.icon,
                                    showChevron: false,
                                    selected: !searching &&
                                        !recent &&
                                        selected?.id == group.id,
                                    onTap: () {
                                      _clear();
                                      setState(() {
                                        _recentOnly = false;
                                        _activeSection = group.id;
                                      });
                                    })
                            ],
                          ))
                        ])),
                    VerticalDivider(
                        width: 1, thickness: 0, color: scheme.outlineVariant),
                    Expanded(
                        child: Align(
                            alignment: Alignment.topCenter,
                            child: ConstrainedBox(
                                constraints:
                                    const BoxConstraints(maxWidth: 644),
                                child: Padding(
                                    padding:
                                        const EdgeInsets.fromLTRB(20, 6, 20, 0),
                                    child: list)))),
                  ]);
                })),
          )),
    );
  }
}

/// Restores bots that were hidden from Home. This is the only reachable
/// restore path once the default bot's Home row is hidden.
class HiddenBotsPage extends StatefulWidget {
  const HiddenBotsPage({this.onRestored, super.key});

  final Future<void> Function()? onRestored;

  @override
  State<HiddenBotsPage> createState() => _HiddenBotsPageState();
}

class _HiddenBotsPageState extends State<HiddenBotsPage> {
  List<Map<String, Object?>> _bots = const [];
  bool _loading = true;
  String? _error;
  String? _busyId;

  @override
  void initState() {
    super.initState();
    unawaited(_load());
  }

  Future<void> _load() async {
    setState(() {
      _loading = true;
      _error = null;
    });
    try {
      final value = await _native.invokeMethod<Object?>('listHiddenBots');
      if (!mounted) return;
      setState(() {
        _bots = _maps(value);
        _loading = false;
      });
    } on PlatformException catch (error) {
      if (!mounted) return;
      final message = (error.message ?? '').trim();
      setState(() {
        _loading = false;
        _error = message.isEmpty
            ? _text(context, 'Hidden bots could not be loaded.', '无法加载已隐藏的机器人。')
            : message;
      });
    } catch (_) {
      if (!mounted) return;
      setState(() {
        _loading = false;
        _error =
            _text(context, 'Hidden bots could not be loaded.', '无法加载已隐藏的机器人。');
      });
    }
  }

  Future<void> _restore(Map<String, Object?> bot) async {
    if (_busyId != null) return;
    final botId = '${bot['id'] ?? ''}';
    if (botId.isEmpty) return;
    setState(() => _busyId = botId);
    try {
      final saved = await _native.invokeMethod<bool>(
          'setBotSidebarHidden', {'botId': botId, 'hidden': false});
      if (!mounted) return;
      if (saved == false) {
        throw PlatformException(
          code: 'bot_visibility_failed',
          message: _text(
              context, 'This bot could not be shown on Home.', '无法在首页显示此机器人。'),
        );
      }
      await widget.onRestored?.call();
      if (!mounted) return;
      Navigator.of(context).pop(true);
    } on PlatformException catch (error) {
      if (!mounted) return;
      final message = (error.message ?? '').trim();
      showMozeNotice(
          context,
          message.isEmpty
              ? _text(context, 'This bot could not be shown on Home.',
                  '无法在首页显示此机器人。')
              : message);
    } finally {
      if (mounted) setState(() => _busyId = null);
    }
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    return Scaffold(
      appBar: AppBar(title: Text(_text(context, 'Hidden bots', '已隐藏的机器人'))),
      body: SafeArea(
        top: false,
        child: _loading
            ? MozeStatePane(
                child: MozeFeedback(
                  kind: MozeFeedbackKind.loading,
                  title: _text(context, 'Loading hidden bots…', '正在加载已隐藏的机器人…'),
                ),
              )
            : _error != null
                ? MozeStatePane(
                    child: MozeFeedback(
                      kind: MozeFeedbackKind.error,
                      title: _error!,
                      titleKey: const ValueKey('hidden-bots-error'),
                      actionKey: const ValueKey('hidden-bots-retry'),
                      actionLabel: _text(context, 'Retry', '重试'),
                      onAction: _load,
                    ),
                  )
                : _bots.isEmpty
                    ? MozeStatePane(
                        child: MozeFeedback(
                          icon: Icons.visibility_off_outlined,
                          title: _text(context, 'No hidden bots', '没有已隐藏的机器人'),
                          titleKey: const ValueKey('hidden-bots-empty'),
                          message: _text(
                            context,
                            'Bots you hide from Home appear here.',
                            '从首页隐藏的机器人会显示在这里。',
                          ),
                        ),
                      )
                    : ListView.separated(
                        padding: EdgeInsets.fromLTRB(16, 12, 16,
                            24 + MediaQuery.paddingOf(context).bottom),
                        itemCount: _bots.length,
                        separatorBuilder: (_, __) => const SizedBox(height: 10),
                        itemBuilder: (context, index) {
                          final bot = _bots[index];
                          final botId = '${bot['id'] ?? ''}';
                          final name =
                              '${bot['name'] ?? _text(context, 'Assistant', '助手')}';
                          final description = '${bot['description'] ?? ''}';
                          return Material(
                            color: SurfaceLevel.card.colorOf(scheme),
                            shape: AppShape.lg,
                            clipBehavior: Clip.antiAlias,
                            child: Padding(
                              padding: const EdgeInsets.all(MozeStyle.gutter),
                              child: Column(
                                crossAxisAlignment: CrossAxisAlignment.stretch,
                                children: [
                                  Row(
                                    crossAxisAlignment:
                                        CrossAxisAlignment.start,
                                    children: [
                                      BotIdentity(bot: bot, size: 44),
                                      const SizedBox(width: 12),
                                      Expanded(
                                        child: Column(
                                          crossAxisAlignment:
                                              CrossAxisAlignment.start,
                                          children: [
                                            Wrap(
                                              spacing: MozeStyle.gap,
                                              runSpacing: 4,
                                              crossAxisAlignment:
                                                  WrapCrossAlignment.center,
                                              children: [
                                                Text(name,
                                                    style: MozeStyle.title(
                                                        context)),
                                                if (bot['defaultBot'] == true)
                                                  DecoratedBox(
                                                    decoration: ShapeDecoration(
                                                      shape: AppShape.full,
                                                      color: SurfaceLevel.block
                                                          .colorOf(scheme),
                                                    ),
                                                    child: Padding(
                                                      padding: const EdgeInsets
                                                          .symmetric(
                                                          horizontal: 8,
                                                          vertical: 3),
                                                      child: Text(
                                                        _text(
                                                            context,
                                                            'Default bot',
                                                            '默认机器人'),
                                                        style:
                                                            MozeStyle.metadata(
                                                                context),
                                                      ),
                                                    ),
                                                  ),
                                              ],
                                            ),
                                            if (description
                                                .trim()
                                                .isNotEmpty) ...[
                                              const SizedBox(height: 3),
                                              Text(
                                                description,
                                                maxLines: 2,
                                                overflow: TextOverflow.ellipsis,
                                                style: theme.textTheme.bodySmall
                                                    ?.copyWith(
                                                        color: scheme
                                                            .onSurfaceVariant),
                                              ),
                                            ],
                                          ],
                                        ),
                                      ),
                                    ],
                                  ),
                                  const SizedBox(height: 10),
                                  Align(
                                    alignment: AlignmentDirectional.centerEnd,
                                    child: FilledButton.tonal(
                                      key: ValueKey('hidden-bot-show-$botId'),
                                      style: FilledButton.styleFrom(
                                        padding: const EdgeInsets.symmetric(
                                          horizontal: MozeStyle.gutter,
                                          vertical: MozeStyle.gap,
                                        ),
                                      ),
                                      onPressed: _busyId == null
                                          ? () => _restore(bot)
                                          : null,
                                      child: _busyId == botId
                                          ? const SizedBox(
                                              width: 16,
                                              height: 16,
                                              child: CircularProgressIndicator(
                                                  strokeWidth: 2))
                                          : Text(
                                              _text(context, 'Show on Home',
                                                  '在首页显示'),
                                              textAlign: TextAlign.center),
                                    ),
                                  ),
                                ],
                              ),
                            ),
                          );
                        },
                      ),
      ),
    );
  }
}

/// Flutter port of Settings -> Features: the server config's boolean switches.
class FeaturesSettingsPage extends StatefulWidget {
  const FeaturesSettingsPage({this.initialTarget, super.key});
  final String? initialTarget;

  @override
  State<FeaturesSettingsPage> createState() => _FeaturesSettingsPageState();
}

class _FeaturesSettingsPageState extends State<FeaturesSettingsPage> {
  List<Map<String, Object?>> _features = const [];
  Map<String, Object?> _superBrain = const {};
  final Set<String> _savingFeatures = <String>{};
  bool _savingSuperBrain = false;
  bool _loading = true;
  String? _error;
  int _attempts = 0;
  Timer? _retry;
  Map<String, Object?>? _activeWorkspace;

  @override
  void initState() {
    super.initState();
    unawaited(_load());
    unawaited(_loadWorkspace());
  }

  Future<void> _loadWorkspace() async {
    try {
      final ws =
          await _native.invokeMapMethod<String, Object?>('getActiveWorkspace');
      if (mounted && ws != null) {
        setState(() => _activeWorkspace = Map<String, Object?>.from(ws));
      }
    } catch (e, st) {
          mozeLog.warn('settings_hub_pages', 'caught exception in settings_hub_pages.from', e, st);
        }
  }

  @override
  void dispose() {
    _retry?.cancel();
    super.dispose();
  }

  Future<void> _load() async {
    _retry?.cancel();
    setState(() {
      _loading = true;
      _error = null;
    });
    try {
      final payload =
          await _native.invokeMapMethod<String, Object?>('getFeatures');
      if (!mounted) return;
      final rows = (payload?['features'] as List?) ?? const [];
      final features = rows
          .whereType<Map>()
          .map((row) => Map<String, Object?>.from(row))
          .toList(growable: false);
      final target = widget.initialTarget;
      final match =
          features.indexWhere((row) => 'feature:${row['key']}' == target);
      final brain = payload?['superBrain'];
      setState(() {
        _features = match <= 0
            ? features
            : [
                features[match],
                ...features.take(match),
                ...features.skip(match + 1)
              ];
        _superBrain =
            brain is Map ? Map<String, Object?>.from(brain) : const {};
        _loading = false;
      });
      // The local server can still be booting: retry instead of claiming the
      // build has no switches.
      if (features.isEmpty && _attempts < 14) {
        _attempts++;
        _retry?.cancel();
        _retry = Timer(const Duration(seconds: 3), () {
          if (mounted) unawaited(_load());
        });
      }
    } catch (_) {
      if (!mounted) return;
      setState(() {
        _loading = false;
        _error = _text(context, 'Features could not be read.', '无法读取功能开关。');
      });
    }
  }

  void _toast(String message) {
    if (!mounted) return;
    showMozeNotice(context, message);
  }

  Future<void> _toggle(Map<String, Object?> feature, bool enabled) async {
    final key = '${feature['key'] ?? ''}';
    if (key.isEmpty || _savingFeatures.contains(key)) return;
    if (enabled &&
        const {
          'sharedComputers',
          'usbPhoneTakeover',
          'claudeUserMcp',
          'claudeUserSkills'
        }.contains(key)) {
      final label = _featureLabel(context, feature);
      final accepted = await showDialog<bool>(
          context: context,
          builder: (ctx) => AlertDialog(
                scrollable: true,
                title:
                    Text(_text(ctx, 'Enable ${label.$1}?', '开启“${label.$1}”？')),
                content: Text(label.$2 ??
                    _text(ctx, 'Allow this access on this device?',
                        '允许在本机授予此权限？')),
                actions: [
                  TextButton(
                      onPressed: () => Navigator.pop(ctx, false),
                      child: Text(_text(ctx, 'Cancel', '取消'))),
                  FilledButton(
                      onPressed: () => Navigator.pop(ctx, true),
                      child: Text(_text(ctx, 'Enable', '开启'))),
                ],
              ));
      if (!mounted ||
          accepted != true ||
          _savingFeatures.contains(key) ||
          !_features.contains(feature)) {
        return;
      }
    }
    final previous = List<Map<String, Object?>>.from(_features);
    final index = previous.indexWhere((row) => '${row['key'] ?? ''}' == key);
    if (index < 0) return;
    void rollback() {
      // A second switch may have succeeded while this one was pending.
      final current = _features.indexWhere((row) => row['key'] == key);
      if (current < 0) return;
      final restored = List<Map<String, Object?>>.of(_features);
      restored[current] = previous[index];
      setState(() => _features = restored);
    }

    final next = List<Map<String, Object?>>.from(previous);
    next[index] = {...previous[index], 'enabled': enabled};
    setState(() {
      _savingFeatures.add(key);
      _features = next;
    });
    try {
      final reply = await _native.invokeMapMethod<String, Object?>(
          'saveFeature', {'key': feature['key'], 'enabled': enabled});
      if (!mounted) return;
      if (reply?['ok'] != true) {
        rollback();
        _toast(_text(context, 'Could not save the feature.', '无法保存该功能开关。'));
      }
    } on PlatformException catch (error) {
      if (!mounted) return;
      rollback();
      _toast(error.message ??
          _text(context, 'Could not save the feature.', '无法保存该功能开关。'));
    } catch (_) {
      if (!mounted) return;
      rollback();
      _toast(_text(context, 'Could not save the feature.', '无法保存该功能开关。'));
    } finally {
      if (mounted) setState(() => _savingFeatures.remove(key));
    }
  }

  Future<void> _saveSuperBrain(
      {String? triggerMode, bool? openingReply}) async {
    if (_savingSuperBrain) return;
    final previous = _superBrain;
    setState(() {
      _savingSuperBrain = true;
      _superBrain = {
        ..._superBrain,
        if (triggerMode != null) 'triggerMode': triggerMode,
        if (openingReply != null) 'openingReply': openingReply,
      };
    });
    try {
      final reply = await _native
          .invokeMapMethod<String, Object?>('saveSuperBrainSettings', {
        if (triggerMode != null) 'triggerMode': triggerMode,
        if (openingReply != null) 'openingReply': openingReply,
      });
      if (reply?['ok'] != true) throw const FormatException();
    } catch (_) {
      if (!mounted) return;
      setState(() => _superBrain = previous);
      _toast(_text(
          context, 'Could not save Super Brain settings.', '无法保存超级大脑设置。'));
    } finally {
      if (mounted) setState(() => _savingSuperBrain = false);
    }
  }

  Widget _superBrainSettingsCard(BuildContext context) {
    final mode = '${_superBrain['triggerMode'] ?? 'on_stuck'}';
    final opening = _superBrain['openingReply'] == true;
    return Card(
      child: Column(children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(16, 14, 16, 4),
          child: Row(children: [
            const AppIcon(Icons.psychology_outlined),
            const SizedBox(width: 10),
            Expanded(
                child: Text(_text(context, 'Super Brain review', '超级大脑合议'),
                    style: Theme.of(context).textTheme.titleSmall)),
          ]),
        ),
        Padding(
          padding: const EdgeInsets.fromLTRB(16, 4, 16, 10),
          child: DropdownButtonFormField<String>(
            key: const ValueKey('super-brain-trigger-mode'),
            isExpanded: true,
            isDense: false,
            itemHeight: null,
            initialValue:
                const {'on_stuck', 'high_stakes', 'always'}.contains(mode)
                    ? mode
                    : null,
            decoration: InputDecoration(
              labelText: _text(context, 'When to convene', '触发时机'),
              helperText: _text(
                  context,
                  'Checks again during work when triggered, up to twice per turn.',
                  '执行中也会按条件复核，每轮最多追加两次。'),
            ),
            items: [
              DropdownMenuItem(
                  value: 'on_stuck',
                  child:
                      Text(_text(context, 'When stuck or looping', '卡住或循环时'))),
              DropdownMenuItem(
                  value: 'high_stakes',
                  child: Text(_text(context, 'High-stakes turns', '高风险任务'))),
              DropdownMenuItem(
                  value: 'always',
                  child: Text(_text(context, 'Every turn', '每轮都触发'))),
            ],
            onChanged: _savingSuperBrain
                ? null
                : (value) {
                    if (value != null) {
                      unawaited(_saveSuperBrain(triggerMode: value));
                    }
                  },
          ),
        ),
        const Divider(height: 1),
        SwitchListTile(
          secondary: const AppIcon(Icons.quickreply_outlined),
          title: Text(_text(context, 'Opening preview line', '开场预判句')),
          subtitle: Text(_text(
              context,
              'Off by default. It offers at most one clue and never predicts an unverified conclusion.',
              '默认关闭。最多给出一条线索，不会对尚未核实的问题下结论。')),
          value: opening,
          onChanged: _savingSuperBrain
              ? null
              : (value) => unawaited(_saveSuperBrain(openingReply: value)),
        ),
      ]),
    );
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(
        title: Text(_text(context, 'Features', '功能')),
        actions: [
          _mozePageEditAction(context, 'features', onChanged: () {
            if (mounted) setState(() {});
          }),
          IconButton(
            tooltip: _text(context, 'Refresh', '刷新'),
            onPressed:
                _loading || _savingFeatures.isNotEmpty || _savingSuperBrain
                    ? null
                    : () => unawaited(_load()),
            icon: const AppIcon(Icons.refresh),
          ),
        ],
      ),
      body: _loading
          ? MozeStatePane(
              child: MozeFeedback(
                kind: MozeFeedbackKind.loading,
                title: _text(context, 'Loading settings…', '正在加载设置…'),
              ),
            )
          : _error != null
              ? _ErrorRetry(message: _error!, onRetry: () => unawaited(_load()))
              : SettingsPaneList(
                  children: [
                    Padding(
                      padding: const EdgeInsets.only(bottom: 10),
                      child: Row(children: [
                        const AppIcon(Icons.devices_outlined, size: 16),
                        const SizedBox(width: 6),
                        Expanded(
                          child: Text(
                            _activeWorkspace?['mode'] == 'mac'
                                ? _text(
                                    context,
                                    'Editing: This device · Connected Mac "${_activeWorkspace?['label'] ?? 'Mac'}" keeps its own feature switches.',
                                    '当前修改：本机配置（${_activeWorkspace?['label'] ?? 'Mac'} 的功能开关需在 Mac 端修改）',
                                  )
                                : _text(
                                    context,
                                    'Editing: This device',
                                    '当前修改：本机配置',
                                  ),
                            style: Theme.of(context).textTheme.bodySmall,
                          ),
                        ),
                      ]),
                    ),
                    if (_mozeLayoutComponentVisible(
                        'features', 'switches')) ...[
                      if (widget.initialTarget == 'brain' &&
                          _features.isNotEmpty)
                        _superBrainSettingsCard(context),
                      if (widget.initialTarget?.startsWith('feature:') ==
                              true &&
                          _features.isNotEmpty &&
                          !_features.any((row) =>
                              'feature:${row['key']}' == widget.initialTarget))
                        MozeFeedback(
                            title: _text(
                                context,
                                'This switch is no longer available',
                                '此功能开关已不可用'),
                            icon: Icons.info_outline),
                      if (_features.isEmpty)
                        Padding(
                          padding: const EdgeInsets.symmetric(vertical: 40),
                          child: _attempts < 14
                              ? const Center(child: CircularProgressIndicator())
                              : Text(
                                  _text(
                                      context,
                                      'This server build has no optional feature switches.',
                                      '这个服务端版本没有可选的功能开关。'),
                                  textAlign: TextAlign.center,
                                ),
                        )
                      else
                        Card(
                          child: Column(children: [
                            for (var i = 0; i < _features.length; i++) ...[
                              Builder(builder: (context) {
                                final label =
                                    _featureLabel(context, _features[i]);
                                final feature = _features[i];
                                final id = 'feature:${feature['key']}';
                                return SwitchListTile(
                                  key: ValueKey(id),
                                  selected: id == widget.initialTarget,
                                  title: Text(label.$1),
                                  subtitle:
                                      label.$2 == null ? null : Text(label.$2!),
                                  value: _features[i]['enabled'] == true,
                                  onChanged: feature['enabled'] is! bool ||
                                          _savingFeatures.contains(
                                              '${_features[i]['key'] ?? ''}')
                                      ? null
                                      : (value) => unawaited(
                                          _toggle(_features[i], value)),
                                );
                              }),
                              if (i < _features.length - 1)
                                const Divider(height: 1),
                            ],
                          ]),
                        ),
                      const SizedBox(height: 14),
                      if (widget.initialTarget != 'brain' &&
                          _features.isNotEmpty)
                        _superBrainSettingsCard(context),
                      const SizedBox(height: 14),
                      Text(
                        _text(
                            context,
                            'These switches are stored in this server\'s config and apply to every surface.',
                            '这些开关存在服务端配置里，对所有界面生效。'),
                        style: Theme.of(context).textTheme.bodySmall,
                      ),
                    ],
                  ],
                ),
    );
  }
}

/// Flutter port of Settings -> Advanced: advanced mode plus server facts.
class AdvancedSettingsPage extends StatefulWidget {
  const AdvancedSettingsPage({this.initialTarget, super.key});
  final String? initialTarget;

  @override
  State<AdvancedSettingsPage> createState() => _AdvancedSettingsPageState();
}

class _AdvancedSettingsPageState extends State<AdvancedSettingsPage> {
  bool _loading = true;
  bool _advanced = false;
  bool _savingAdvanced = false;
  bool _failed = false;
  late bool _showServer = widget.initialTarget == 'server';
  String _promptMode = 'balanced';
  bool _intentToolGating = true;
  bool _savingContextEngine = false;
  String? _workspace;
  String? _version;
  int _pid = -1;
  int _port = 0;

  @override
  void initState() {
    super.initState();
    unawaited(_load());
  }

  Future<void> _load() async {
    setState(() {
      _loading = true;
      _failed = false;
    });
    try {
      final payload =
          await _native.invokeMapMethod<String, Object?>('getAdvancedSettings');
      if (!mounted) return;
      if (payload?['advanced'] is! bool) throw const FormatException();
      setState(() {
        _loading = false;
        _advanced = payload?['advanced'] == true;
        _workspace = payload?['workspace'] as String?;
        _version = payload?['version'] as String?;
        _pid = (payload?['pid'] as num?)?.toInt() ?? -1;
        _port = (payload?['port'] as num?)?.toInt() ?? 0;
        final contextEngine = payload?['contextEngine'];
        if (contextEngine is Map) {
          _promptMode = '${contextEngine['promptMode'] ?? 'balanced'}';
          _intentToolGating = contextEngine['intentToolGating'] != false;
        }
      });
    } catch (_) {
      if (mounted) {
        setState(() {
          _loading = false;
          _failed = true;
        });
      }
    }
  }

  void _toast(String message) {
    if (!mounted) return;
    showMozeNotice(context, message);
  }

  Future<void> _saveContextEngine(
      {String? promptMode, bool? intentToolGating}) async {
    if (_savingContextEngine) return;
    final previousMode = _promptMode;
    final previousGating = _intentToolGating;
    setState(() {
      _savingContextEngine = true;
      if (promptMode != null) _promptMode = promptMode;
      if (intentToolGating != null) _intentToolGating = intentToolGating;
    });
    try {
      final reply =
          await _native.invokeMapMethod<String, Object?>('saveContextEngine', {
        if (promptMode != null) 'promptMode': promptMode,
        if (intentToolGating != null) 'intentToolGating': intentToolGating,
      });
      if (reply?['ok'] != true) throw const FormatException();
    } catch (_) {
      if (!mounted) return;
      setState(() {
        _promptMode = previousMode;
        _intentToolGating = previousGating;
      });
      _toast(_text(context, 'Could not save context settings.', '无法保存上下文设置。'));
    } finally {
      if (mounted) setState(() => _savingContextEngine = false);
    }
  }

  Widget _contextEngineCard(BuildContext context) {
    final gating = SwitchListTile(
      key: const ValueKey('advanced-intent-gating'),
      selected: widget.initialTarget == 'gating',
      secondary: const AppIcon(Icons.rule_folder_outlined),
      title: Text(_text(context, 'Intent tool gating', '意图工具门控')),
      subtitle: Text(_text(
          context,
          'Keeps lightweight capability indexes instead of hiding tools on short or pronoun-only turns.',
          '短句或代词句不再隐藏工具，只保留轻量能力索引。')),
      value: _intentToolGating,
      onChanged: _savingContextEngine
          ? null
          : (value) => unawaited(_saveContextEngine(intentToolGating: value)),
    );
    return Card(
      child: Column(children: [
        if (widget.initialTarget == 'gating') gating,
        Padding(
          padding: const EdgeInsets.fromLTRB(16, 14, 16, 4),
          child: Row(children: [
            const AppIcon(Icons.memory_outlined),
            const SizedBox(width: 10),
            Expanded(
                child: Text(_text(context, 'Context engine', '上下文引擎'),
                    style: Theme.of(context).textTheme.titleSmall)),
          ]),
        ),
        Padding(
          padding: const EdgeInsets.fromLTRB(MozeStyle.gutter, MozeStyle.inset,
              MozeStyle.gutter, MozeStyle.inset),
          child: DropdownButtonFormField<String>(
            key: const ValueKey('context-prompt-mode'),
            isExpanded: true,
            isDense: false,
            itemHeight: null,
            initialValue:
                const {'balanced', 'standard', 'freehand'}.contains(_promptMode)
                    ? _promptMode
                    : null,
            decoration: InputDecoration(
              labelText: _text(context, 'Prompt mode', '提示词模式'),
              helperText: _text(
                  context,
                  'balanced keeps an index of every capability; standard sends every section whole.',
                  'balanced 保留全部能力索引；standard 发送完整章节。'),
            ),
            items: [
              DropdownMenuItem(
                  value: 'standard',
                  child: Text(_text(context, 'Standard', '标准'))),
              DropdownMenuItem(
                  value: 'balanced',
                  child: Text(_text(context, 'Balanced', '平衡'))),
              DropdownMenuItem(
                  value: 'freehand',
                  child: Text(_text(context, 'Freehand', '自由'))),
            ],
            onChanged: _savingContextEngine
                ? null
                : (value) {
                    if (value != null) {
                      unawaited(_saveContextEngine(promptMode: value));
                    }
                  },
          ),
        ),
        if (widget.initialTarget != 'gating') ...[
          const Divider(height: 1),
          gating
        ],
      ]),
    );
  }

  Future<void> _setAdvanced(bool enabled) async {
    if (_savingAdvanced || _loading) return;
    final previous = _advanced;
    setState(() {
      _savingAdvanced = true;
      _advanced = enabled;
    });
    try {
      final saved = await _native.invokeMapMethod<String, Object?>(
          'setAdvancedMode', {'enabled': enabled});
      if (saved?['ok'] != true || saved?['advanced'] != enabled) {
        throw const FormatException();
      }
    } catch (_) {
      if (!mounted) return;
      setState(() => _advanced = previous);
      _toast(_text(context, 'Could not save advanced mode.', '无法保存高级模式设置。'));
    } finally {
      if (mounted) setState(() => _savingAdvanced = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final rows = <Widget>[
      SwitchListTile(
        secondary: const AppIcon(Icons.settings_suggest_outlined),
        title: Text(_text(context, 'Advanced mode', '高级模式')),
        subtitle: Text(_text(context,
            'Show extra controls and developer tools.', '显示更多控件与开发者工具。')),
        value: _advanced,
        onChanged: _loading || _savingAdvanced
            ? null
            : (value) => unawaited(_setAdvanced(value)),
      ),
    ];
    return Scaffold(
      appBar: AppBar(title: Text(_text(context, 'Advanced', '高级')), actions: [
        _mozePageEditAction(context, 'advanced', onChanged: () {
          if (mounted) setState(() {});
        })
      ]),
      body: _loading
          ? const Center(child: CircularProgressIndicator())
          : _failed
              ? SettingsPaneList(children: [
                  MozeFeedback(
                    title: _text(context, 'Settings unavailable', '暂时无法读取设置'),
                    icon: Icons.cloud_off_outlined,
                    actionLabel: _text(context, 'Retry', '重试'),
                    onAction: _load,
                  ),
                ])
              : SettingsPaneList(
                  children: _mozeLayoutSections('advanced', {
                    'mode': Card(child: Column(children: rows)),
                    'tools': Column(children: [
                      const SizedBox(height: 14),
                      if (widget.initialTarget != 'server')
                        _contextEngineCard(context),
                      const SizedBox(height: 12),
                      MozeDisclosureRow(
                          key: const ValueKey('advanced-server-toggle'),
                          title: _text(context, 'Server diagnostics', '服务端诊断'),
                          subtitle: _text(context,
                              'Version, port and workspace', '版本、端口与工作区'),
                          icon: Icons.dns_outlined,
                          expanded: _showServer,
                          onChanged: (v) => setState(() => _showServer = v),
                          child: Card(
                            child: Column(children: [
                              ListTile(
                                leading: const AppIcon(Icons.dns_outlined),
                                title: Text(_text(context, 'Version', '版本')),
                                subtitle: Text(_version ?? '-'),
                              ),
                              const Divider(height: 1, indent: 68),
                              ListTile(
                                leading: const AppIcon(Icons.settings_ethernet),
                                title: Text(
                                    _text(context, 'Loopback port', '回环端口')),
                                subtitle: Text(_port > 0 ? '$_port' : '-'),
                              ),
                              const Divider(height: 1, indent: 68),
                              ListTile(
                                leading: const AppIcon(Icons.memory),
                                title:
                                    Text(_text(context, 'Process id', '进程 ID')),
                                subtitle: Text(_pid > 0 ? '$_pid' : '-'),
                              ),
                              if (_workspace != null) ...[
                                const Divider(height: 1, indent: 68),
                                ListTile(
                                  leading: const AppIcon(Icons.folder_outlined),
                                  title:
                                      Text(_text(context, 'Workspace', '工作区')),
                                  subtitle: Text(_workspace!,
                                      maxLines: 2,
                                      overflow: TextOverflow.ellipsis),
                                  trailing: IconButton(
                                    tooltip:
                                        _text(context, 'Copy path', '复制路径'),
                                    icon:
                                        const AppIcon(Icons.copy_all_outlined),
                                    onPressed: () {
                                      unawaited(Clipboard.setData(
                                          ClipboardData(text: _workspace!)));
                                      _toast(_text(context, 'Copied', '已复制'));
                                    },
                                  ),
                                ),
                              ],
                            ]),
                          )),
                      if (widget.initialTarget == 'server')
                        _contextEngineCard(context),
                    ]),
                  }),
                ),
    );
  }
}

/// Small shared error state with a retry button.
class _ErrorRetry extends StatelessWidget {
  const _ErrorRetry({required this.message, required this.onRetry});

  final String message;
  final VoidCallback onRetry;

  @override
  Widget build(BuildContext context) {
    return MozeStatePane(
      child: MozeFeedback(
        kind: MozeFeedbackKind.error,
        icon: Icons.cloud_off_outlined,
        title: message,
        actionLabel: _text(context, 'Try again', '重试'),
        onAction: onRetry,
      ),
    );
  }
}

/// Flutter port of the native credential vault: names only, never values.
class VaultSettingsPage extends StatefulWidget {
  const VaultSettingsPage({super.key});

  @override
  State<VaultSettingsPage> createState() => _VaultSettingsPageState();
}

class _VaultSettingsPageState extends State<VaultSettingsPage> {
  List<Map<String, Object?>> _secrets = const [];
  int _linkedCount = 0;
  bool _onePassword = false;
  bool _bitwarden = false;
  bool _loading = true;
  String? _error;
  String? _deleting;

  @override
  void initState() {
    super.initState();
    unawaited(_load());
  }

  Future<void> _load() async {
    setState(() => _loading = true);
    try {
      final value =
          await _native.invokeMapMethod<String, Object?>('getVaultSettings');
      if (!mounted) return;
      setState(() {
        _secrets = _maps(value?['secrets']);
        _linkedCount = (value?['linkedCount'] as num?)?.toInt() ?? 0;
        _onePassword = value?['onePasswordConnected'] == true;
        _bitwarden = value?['bitwardenConnected'] == true;
        _error = value?['error'] as String?;
        _loading = false;
      });
    } on PlatformException catch (error) {
      if (!mounted) return;
      setState(() {
        _error = error.message ?? 'The vault could not be loaded.';
        _loading = false;
      });
    }
  }

  Future<void> _addSecret() async {
    final name = TextEditingController();
    final value = TextEditingController();
    String? formError;
    var saving = false;
    final saved = await showDialog<bool>(
      context: context,
      builder: (dialogContext) => StatefulBuilder(
        builder: (dialogContext, setDialogState) {
          String issueText(MozeFieldIssue issue) =>
              MozeCredentialRules.issueText(
                  issue, (en, zh) => _text(dialogContext, en, zh));
          Future<void> submit() async {
            if (saving) return;
            final nameIssue = MozeCredentialRules.vaultName(name.text);
            final valueIssue = MozeCredentialRules.secretValue(value.text);
            final issue = nameIssue ?? valueIssue;
            if (issue != null) {
              setDialogState(() => formError = issueText(issue));
              return;
            }
            setDialogState(() {
              saving = true;
              formError = null;
            });
            try {
              await _native.invokeMethod<void>('saveVaultSecret', {
                'name': name.text.trim(),
                'value': value.text.trim(),
              });
              if (dialogContext.mounted) Navigator.pop(dialogContext, true);
            } on PlatformException {
              if (dialogContext.mounted) {
                setDialogState(() {
                  saving = false;
                  formError = _text(
                      dialogContext,
                      'The credential was not saved. Your entry was kept; try again.',
                      '凭据保存失败，已保留输入，请重试。');
                });
              }
            } catch (_) {
              if (dialogContext.mounted) {
                setDialogState(() {
                  saving = false;
                  formError = _text(
                      dialogContext,
                      'The credential was not saved. Your entry was kept; try again.',
                      '凭据保存失败，已保留输入，请重试。');
                });
              }
            }
          }

          return AlertDialog(
            scrollable: true,
            title: Text(_text(dialogContext, 'Add credential', '添加凭据')),
            content: Column(mainAxisSize: MainAxisSize.min, children: [
              TextField(
                key: const ValueKey('vault-name-input'),
                controller: name,
                autofocus: true,
                autocorrect: false,
                enableSuggestions: false,
                enableIMEPersonalizedLearning: false,
                smartQuotesType: SmartQuotesType.disabled,
                smartDashesType: SmartDashesType.disabled,
                autofillHints: const [],
                textInputAction: TextInputAction.next,
                decoration: InputDecoration(
                    labelText: _text(dialogContext, 'Name', '名称'),
                    hintText: 'OPENAI_API_KEY'),
              ),
              const SizedBox(height: 12),
              TextField(
                key: const ValueKey('vault-value-input'),
                controller: value,
                obscureText: true,
                autocorrect: false,
                enableSuggestions: false,
                enableIMEPersonalizedLearning: false,
                smartQuotesType: SmartQuotesType.disabled,
                smartDashesType: SmartDashesType.disabled,
                autofillHints: const [],
                keyboardType: TextInputType.visiblePassword,
                textInputAction: TextInputAction.done,
                decoration: InputDecoration(
                    labelText: _text(dialogContext, 'Value', '值'),
                    hintText: '••••••••'),
                onSubmitted: (_) => unawaited(submit()),
              ),
              const SizedBox(height: 10),
              Text(_text(
                  dialogContext,
                  'The value is stored in the encrypted keystore on this phone and never shown again.',
                  '值保存在本机加密存储里，之后不会再显示。')),
              if (formError != null) ...[
                const SizedBox(height: 8),
                Align(
                  alignment: Alignment.centerLeft,
                  child: Text(
                    formError!,
                    key: const ValueKey('vault-error'),
                    style: TextStyle(
                        color: Theme.of(dialogContext).colorScheme.error),
                  ),
                ),
              ],
            ]),
            actions: [
              TextButton(
                  key: const ValueKey('vault-cancel'),
                  onPressed:
                      saving ? null : () => Navigator.pop(dialogContext, false),
                  child: Text(_text(dialogContext, 'Cancel', '取消'))),
              FilledButton(
                  key: const ValueKey('vault-save'),
                  onPressed: saving ? null : () => unawaited(submit()),
                  child: Text(_text(dialogContext, 'Save', '保存'))),
            ],
          );
        },
      ),
    );
    _disposeControllersSoon([name, value]);
    if (saved == true && mounted) await _load();
  }

  Future<void> _delete(Map<String, Object?> secret) async {
    final label = '${secret['name'] ?? ''}';
    final id = '${secret['id'] ?? ''}';
    if (id.isEmpty) return;
    final accepted = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        scrollable: true,
        title: Text(_text(context, 'Delete this credential?', '删除这个凭据？')),
        content: Text(
            _text(context, '"$label" will stop working.', '删除后“$label”将无法使用。')),
        actions: [
          TextButton(
              onPressed: () => Navigator.pop(context, false),
              child: Text(_text(context, 'Cancel', '取消'))),
          FilledButton(
              onPressed: () => Navigator.pop(context, true),
              child: Text(_text(context, 'Delete', '删除'))),
        ],
      ),
    );
    if (accepted != true) return;
    setState(() => _deleting = id);
    try {
      await _native.invokeMethod<void>('deleteVaultSecret', {'id': id});
      await _load();
    } on PlatformException catch (error) {
      if (!mounted) return;
      showMozeNotice(
          context,
          error.message ??
              _text(context, 'The credential was not removed.', '凭据删除失败。'));
    } finally {
      if (mounted) setState(() => _deleting = null);
    }
  }

  String _botsLabel(Object? value) {
    final raw = '${value ?? ''}'.trim();
    if (raw.isEmpty || raw == 'all') return _text(context, 'All bots', '全部机器人');
    return raw;
  }

  String _timeAgo(Object? value) {
    final at = (value as num?)?.toInt() ?? 0;
    if (at <= 0) return '';
    final diff =
        DateTime.now().difference(DateTime.fromMillisecondsSinceEpoch(at));
    if (diff.inMinutes < 1) return _text(context, 'just now', '刚刚');
    if (diff.inHours < 1) {
      return _text(
          context, '${diff.inMinutes} min ago', '${diff.inMinutes} 分钟前');
    }
    if (diff.inDays < 1) {
      return _text(context, '${diff.inHours} h ago', '${diff.inHours} 小时前');
    }
    return _text(context, '${diff.inDays} d ago', '${diff.inDays} 天前');
  }

  /// The native layer reports raw messages such as "timeout"; say what it
  /// means and what to do about it.
  String _friendlyError(String raw) {
    final lower = raw.toLowerCase();
    if (lower.contains('timeout') || lower.contains('timed out')) {
      return _text(
          context,
          'The vault did not answer in time. Tap refresh to try again.',
          '凭据库没有及时响应，点刷新重试。');
    }
    return raw;
  }

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return Scaffold(
      appBar: AppBar(
        title: Text(_text(context, 'Credential vault', '凭据库')),
        actions: [
          _mozePageEditAction(context, 'vault', onChanged: () {
            if (mounted) setState(() {});
          }),
          IconButton(
              tooltip: _text(context, 'Add credential', '添加凭据'),
              onPressed: () => unawaited(_addSecret()),
              icon: const AppIcon(Icons.add)),
        ],
      ),
      body: _loading && _secrets.isEmpty
          ? const Center(child: CircularProgressIndicator())
          : SettingsPaneList(
              children: _mozeLayoutSections('vault', {
                'credentials': Column(children: [
                  if (_mozeLayoutComponentVisible('vault', 'credentials')) ...[
                    if (_error != null)
                      Padding(
                          padding: const EdgeInsets.only(bottom: 12),
                          child: Card(
                              color: scheme.errorContainer,
                              child: ListTile(
                                leading: AppIcon(Icons.error_outline,
                                    color: scheme.onErrorContainer),
                                title: Text(_friendlyError(_error!),
                                    style: TextStyle(
                                        color: scheme.onErrorContainer)),
                                trailing: IconButton(
                                    onPressed: () => unawaited(_load()),
                                    icon: const AppIcon(Icons.refresh)),
                              ))),
                    if (_secrets.isEmpty && _error == null)
                      Card(
                        child: Padding(
                          padding: const EdgeInsets.all(20),
                          child: Column(children: [
                            AppIcon(Icons.lock_outline,
                                size: 34, color: scheme.onSurfaceVariant),
                            const SizedBox(height: 10),
                            Text(_text(
                                context, 'No saved credentials', '还没有保存的凭据')),
                            const SizedBox(height: 4),
                            Text(
                                _text(
                                    context,
                                    'API keys saved here stay on this phone and are used by the bots.',
                                    '保存在这里的密钥只留在这台手机上，供机器人调用。'),
                                textAlign: TextAlign.center),
                            const SizedBox(height: 12),
                            FilledButton.icon(
                                onPressed: () => unawaited(_addSecret()),
                                icon: const AppIcon(Icons.add),
                                label: Text(
                                    _text(context, 'Add credential', '添加凭据'))),
                          ]),
                        ),
                      )
                    else
                      Card(
                        child: Column(children: [
                          for (var i = 0; i < _secrets.length; i++) ...[
                            ListTile(
                              leading: AppIcon(Icons.key_outlined,
                                  color: scheme.primary),
                              title: Text('${_secrets[i]['name'] ?? ''}'),
                              subtitle: Text([
                                _botsLabel(_secrets[i]['bots']),
                                if (_timeAgo(_secrets[i]['updatedAt'] ??
                                        _secrets[i]['createdAt'])
                                    .isNotEmpty)
                                  _timeAgo(_secrets[i]['updatedAt'] ??
                                      _secrets[i]['createdAt']),
                                if (_secrets[i]['refOnly'] == true)
                                  _text(context, 'ref only', '仅引用'),
                              ].join(' · ')),
                              trailing: _deleting == '${_secrets[i]['id']}'
                                  ? const SizedBox(
                                      width: 18,
                                      height: 18,
                                      child: CircularProgressIndicator(
                                          strokeWidth: 2))
                                  : TextButton(
                                      onPressed: () =>
                                          unawaited(_delete(_secrets[i])),
                                      child:
                                          Text(_text(context, 'Delete', '删除'))),
                            ),
                            if (i < _secrets.length - 1)
                              MozeStyle.divider(context, indent: 44),
                          ],
                        ]),
                      ),
                    const SizedBox(height: 16),
                    Card(
                      child: ListTile(
                        leading: AppIcon(Icons.password, color: scheme.primary),
                        title:
                            Text(_text(context, 'Password managers', '密码管理器')),
                        subtitle: Text(
                            '${_text(context, 'linked credentials', '已关联凭据')}: $_linkedCount'
                            '${_onePassword ? ' · 1Password' : ''}'
                            '${_bitwarden ? ' · Bitwarden' : ''}'),
                        trailing:
                            _linkedCount == 0 && !_onePassword && !_bitwarden
                                ? Chip(
                                    label: Text(
                                        _text(context, 'Not connected', '未连接')),
                                    visualDensity: VisualDensity.compact,
                                  )
                                : null,
                      ),
                    ),
                  ],
                ]),
              }),
            ),
    );
  }
}

/// Flutter port of the app's help/about screen. The native build never
/// implemented this page, so it was an empty jump from Settings.
class HelpAboutPage extends StatefulWidget {
  const HelpAboutPage({
    super.key,
    this.onOpenWhatsNewChange,
    this.openTrace,
    this.onOpenAttention,
    this.onOpenWorkspaceSwitch,
    this.onOpenDevices,
    this.onOpenHandoffHistory,
  });

  /// Optional bridge back to the shell so a re-viewed change can open the real
  /// related page (needs me, task center or files).
  final Future<void> Function(MozeWhatsNewTarget target)? onOpenWhatsNewChange;

  /// Process-local trace of the latest open flow. Defaults to the shared trace.
  final MozeOpenTrace? openTrace;

  /// Entry points for recovering from the stage that did not finish.
  final VoidCallback? onOpenAttention;
  final VoidCallback? onOpenWorkspaceSwitch;
  final VoidCallback? onOpenDevices;
  final VoidCallback? onOpenHandoffHistory;

  @override
  State<HelpAboutPage> createState() => _HelpAboutPageState();
}

// Keep long upstream project names together at 320dp and 200% text.
bool _compactAbout(BuildContext context) =>
    MediaQuery.sizeOf(context).width <
    200 * MediaQuery.textScalerOf(context).scale(1);

class _HelpAboutPageState extends State<HelpAboutPage> {
  Map<String, Object?> _data = const {};
  Map<String, Object?>? _nativePreview;
  bool _loading = true;
  String? _error;
  bool _checkingUpdate = false;
  String? _updateStatus;
  String? _updateDetail;
  bool _updateHasNewer = false;

  // Pinned upstream references, never the distribution URL for Moze itself.
  static const _baseSource =
      'https://github.com/milind-soni/OpenMausBot/tree/f750ddc7ab2a3938c017389197335c23b8d82b6c';
  static const _themeSource =
      'https://github.com/concord-net/FlClash/tree/8cd5c451af22fc4293e435b0b262262211f93486';
  static const _baseSite = 'https://www.openmausbot.com';

  @override
  void initState() {
    super.initState();
    unawaited(_load());
  }

  Future<void> _load() async {
    setState(() => _loading = true);
    try {
      final value = await _native.invokeMapMethod<String, Object?>(
        'getAboutInfo',
      );
      Map<String, Object?>? preview;
      try {
        final rawPreview = await _native
            .invokeMapMethod<String, Object?>('getDiagnosticsPreview');
        if (rawPreview != null) {
          preview = Map<String, Object?>.from(rawPreview);
        }
      } catch (e, st) {
          // Older shells do not implement the preview method; use sanitized // allowlisted fallbacks from the about payload.
          mozeLog.warn('settings_hub_pages', 'caught exception in settings_hub_pages.from', e, st);
        }
      if (!mounted) return;
      setState(() {
        _data = value ?? const {};
        _nativePreview = preview;
        _error = null;
        _loading = false;
      });
    } on PlatformException catch (error) {
      if (!mounted) return;
      setState(() {
        _error = error.message ?? 'App information could not be loaded.';
        _loading = false;
      });
    }
  }

  // Build a small allowlist from scratch: native maps can contain local file
  // paths, the device owner's name, LAN addresses and custom server metadata.
  String get _version {
    final name = '${_data['appVersion'] ?? ''}'.trim();
    final build = '${_data['versionCode'] ?? ''}'.trim();
    return [
      if (RegExp(r'^[0-9]+(?:\.[0-9]+){1,3}$').hasMatch(name)) name,
      if (RegExp(r'^[0-9]+$').hasMatch(build)) '($build)',
    ].join(' ');
  }

  String get _clientEditionLabel {
    final raw = '${_nativePreview?['clientType'] ?? _data['clientType'] ?? ''}'
        .trim()
        .toLowerCase();
    return raw == 'community' ? 'community' : 'daily';
  }

  Future<void> _checkUpdatesNow() async {
    if (_checkingUpdate) return;
    setState(() {
      _checkingUpdate = true;
      _updateStatus = null;
      _updateDetail = null;
      _updateHasNewer = false;
    });
    try {
      final reply = await _native
          .invokeMapMethod<String, Object?>('checkAppUpdates', {'fresh': true})
          .timeout(const Duration(seconds: 15));
      if (!mounted) return;
      final latest = '${reply?['latest'] ?? ''}'.trim();
      final current = '${reply?['current'] ?? _data['serverVersion'] ?? ''}'.trim();
      final available = reply?['available'] == true;
      final err = '${reply?['error'] ?? ''}'.trim();
      setState(() {
        _checkingUpdate = false;
        _updateHasNewer = available;
        if (err.isNotEmpty) {
          _updateStatus = _text(context, 'Update check failed', '检查更新失败');
          _updateDetail = err;
        } else if (available && latest.isNotEmpty) {
          _updateStatus = _text(
              context, 'New version available: $latest', '发现新版本：$latest');
          _updateDetail = _text(
              context,
              'Current server: $current · Client: $mozeWhatsNewVersion ($mozeWhatsNewBuild)',
              '当前服务端：$current · 客户端：$mozeWhatsNewVersion ($mozeWhatsNewBuild)');
        } else {
          _updateStatus = _text(context, 'Up to date', '已是最新版本');
          _updateDetail = _text(
              context,
              'Client: $mozeWhatsNewVersion ($mozeWhatsNewBuild)${current.isNotEmpty ? ' · Server: $current' : ''}',
              '客户端：$mozeWhatsNewVersion ($mozeWhatsNewBuild)${current.isNotEmpty ? ' · 服务端：$current' : ''}');
        }
      });
    } on MissingPluginException {
      if (!mounted) return;
      setState(() {
        _checkingUpdate = false;
        _updateStatus =
            _text(context, 'Update channel not bundled', '当前版本未接入远端热更新源');
        _updateDetail = _text(
            context,
            'Current build: $mozeWhatsNewVersion ($mozeWhatsNewBuild). Use local installer or update the server.',
            '当前版本：$mozeWhatsNewVersion ($mozeWhatsNewBuild)，请使用本地安装包更新。');
      });
    } on PlatformException catch (error) {
      if (!mounted) return;
      setState(() {
        _checkingUpdate = false;
        _updateStatus = _text(context, 'Could not check updates', '无法检查更新');
        _updateDetail = error.message ??
            _text(context, 'Check network connection and retry.', '请检查网络后重试。');
      });
    } catch (_) {
      if (!mounted) return;
      setState(() {
        _checkingUpdate = false;
        _updateStatus = _text(context, 'Could not check updates', '无法检查更新');
        _updateDetail = _text(
            context, 'Timed out waiting for update metadata.', '获取更新信息超时。');
      });
    }
  }

  Future<void> _copySummary() async {
    final platform =
        defaultTargetPlatform == TargetPlatform.macOS ? 'macOS' : 'Android';
    await _writeClipboard(formatMozeBuildIdentitySummary(_data, platformLabel: platform));
  }

  Future<void> _copyDiagnostics(MozeDiagnosticsPreview preview) async {
    final text = preview.previewText((en, zh) => _text(context, en, zh));
    await _writeClipboard('$text\n\n${mozeLog.exportText(maxEntries: 80)}');
  }

  Future<void> _copyOpenFailure(MozeOpenFailureReport report) async {
    final text =
        MozeOpenFailureCopy(report).lines((en, zh) => _text(context, en, zh));
    await _writeClipboard(text);
  }

  VoidCallback? _openEntryAction(MozeOpenEntry entry) => switch (entry) {
        MozeOpenEntry.attention => widget.onOpenAttention,
        MozeOpenEntry.workspaceSwitch => widget.onOpenWorkspaceSwitch,
        MozeOpenEntry.devices => widget.onOpenDevices,
        MozeOpenEntry.handoffHistory => widget.onOpenHandoffHistory,
      };

  Future<void> _writeClipboard(String text) async {
    try {
      await Clipboard.setData(ClipboardData(text: text));
      if (mounted) showMozeNotice(context, _text(context, 'Copied', '已复制'));
    } on PlatformException {
      if (mounted) {
        showMozeNotice(context, _text(context, 'Copy failed', '复制失败'));
      }
    }
  }

  Future<void> _openWhatsNew() async {
    final isMac = defaultTargetPlatform == TargetPlatform.macOS;
    var paired = false;
    try {
      final rows =
          await _native.invokeListMethod<Object?>('getComputerConnections');
      paired = rows != null && rows.isNotEmpty;
    } catch (_) {
      paired = false;
    }
    if (!mounted) return;
    final contextInfo = mozeWhatsNewContextFromMaps(
      _data,
      _nativePreview,
      fallbackPlatform: isMac ? 'macos' : 'android',
    );
    final changes = mozeSelectWhatsNewChanges(
      build: contextInfo.build,
      platform: contextInfo.platform,
      edition: contextInfo.edition,
      hasPairedDevice: paired,
    );
    final target = await Navigator.of(context).push<MozeWhatsNewTarget>(
      MozePageRoute(builder: (_) => MozeWhatsNewPage(changes: changes)),
    );
    if (!mounted || target == null) return;
    final open = widget.onOpenWhatsNewChange;
    if (open == null) {
      showMozeNotice(
        context,
        _text(
            context, 'Open this feature from Home to use it.', '请回到首页打开对应功能。'),
      );
      return;
    }
    Navigator.of(context).pop();
    await open(target);
  }

  Widget _openFailureCard(
      BuildContext context, ColorScheme scheme, MozeOpenFailureReport? report) {
    String t(String en, String zh) => _text(context, en, zh);
    final primary = report?.primaryIncomplete;
    final action = primary == null ? null : _openEntryAction(primary.entry);
    return Card(
      key: const ValueKey('open-failure-card'),
      child: Padding(
        padding: const EdgeInsets.all(MozeStyle.gutter),
        child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Text(t('Why this open did not finish', '本次打开为何失败'),
              style: Theme.of(context).textTheme.titleMedium),
          const SizedBox(height: 6),
          if (report == null)
            Text(
              t('No open attempt has been recorded since Moze started. Open a notification, task, workspace or file record and come back here if it does not finish.',
                  '自 Moze 本次启动以来还没有记录打开过程。若通知、任务、工作区或文件记录未能打开，回到这里可查看哪一步没有完成。'),
              key: const ValueKey('open-failure-empty'),
              style: MozeStyle.metadata(context),
            )
          else ...[
            for (final stage in MozeOpenStage.values) ...[
              Padding(
                padding: const EdgeInsets.only(top: 6),
                child: Text(
                  '${MozeOpenFailureCopy.stageLabel(t, stage)} · ${MozeOpenFailureCopy.outcomeLabel(t, report.record(stage).outcome, report.record(stage).issue)}',
                  key: ValueKey('open-failure-stage-${stage.name}'),
                  style: Theme.of(context).textTheme.bodySmall?.copyWith(
                      color: report.record(stage).outcome ==
                              MozeOpenStageOutcome.failed
                          ? scheme.error
                          : scheme.onSurface),
                ),
              ),
            ],
            const SizedBox(height: 8),
            if (primary != null) ...[
              Text(
                '${MozeOpenFailureCopy.stageLabel(t, primary)}: ${MozeOpenFailureCopy.issueLabel(t, report.record(primary).issue)}',
                key: const ValueKey('open-failure-reason'),
                style: Theme.of(context).textTheme.bodyMedium,
              ),
              const SizedBox(height: 8),
              if (action != null)
                OutlinedButton.icon(
                  key: const ValueKey('open-failure-entry'),
                  onPressed: action,
                  icon: const AppIcon(Icons.arrow_forward, size: 18),
                  label: Text(MozeOpenFailureCopy.entryLabel(t, primary.entry)),
                )
              else
                Text(
                  t('Open ${MozeOpenFailureCopy.entryLabel(t, primary.entry)} from the home screen to recover this step.',
                      '请从首页进入“${MozeOpenFailureCopy.entryLabel(t, primary.entry)}”处理这一步。'),
                  key: const ValueKey('open-failure-entry-hint'),
                  style: MozeStyle.metadata(context),
                ),
            ] else
              Text(
                t('This open completed. Nothing needs recovery.',
                    '本次打开已完成，无需恢复。'),
                key: const ValueKey('open-failure-ok'),
                style: MozeStyle.metadata(context),
              ),
            const SizedBox(height: 10),
            SelectableText(
              MozeOpenFailureCopy(report).lines(t),
              key: const ValueKey('open-failure-preview'),
              style:
                  MozeStyle.metadata(context).copyWith(color: scheme.onSurface),
            ),
            const SizedBox(height: 8),
            Text(
              t('Kept in memory on this device only; the redacted preview is shown before copying and never includes message text, titles, absolute paths, real identifiers or keys.',
                  '仅在本机内存中保留最近一次；复制前先展示脱敏预览，不含正文、标题、绝对路径、真实标识或密钥。'),
              style: MozeStyle.metadata(context),
            ),
            const SizedBox(height: 10),
            FilledButton.tonalIcon(
              key: const ValueKey('open-failure-copy'),
              onPressed: () => unawaited(_copyOpenFailure(report)),
              icon: const AppIcon(Icons.copy_all_outlined, size: 18),
              label: Text(t('Copy redacted open summary', '复制脱敏打开摘要')),
            ),
          ],
        ]),
      ),
    );
  }

  Future<void> _open(String url) async {
    try {
      await _native.invokeMethod<void>('openExternalUrl', {'url': url});
    } on PlatformException {
      if (!mounted) return;
      showMozeNotice(
        context,
        _text(context, 'The link could not be opened.', '链接打不开。'),
      );
    }
  }

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    String field(String key) => '${_data[key] ?? ''}'.trim();
    final version = _version;
    final isMac = defaultTargetPlatform == TargetPlatform.macOS;
    final os = isMac
        ? (field('sdk').isEmpty ? 'macOS' : field('sdk'))
        : [
            'Android',
            if (field('android').isNotEmpty) field('android'),
          ].join(' ');
    final server = field('serverVersion');
    final execution = field('harnessPhase');
    final port = field('harnessPort');
    final hasFork = _data['fork'] is Map && (_data['fork'] as Map).isNotEmpty;
    final diagnostics = MozeDiagnosticsPreview.fromMaps(
      _data,
      _nativePreview,
      fallbackPlatform: isMac ? 'macos' : 'android',
    );
    return Scaffold(
      appBar: AppBar(
        title: Text(_text(context,
            _compactAbout(context) ? 'About' : 'Help and about', '帮助与关于')),
        actions: [
          _mozePageEditAction(
            context,
            'help',
            onChanged: () {
              if (mounted) setState(() {});
            },
          ),
        ],
      ),
      body: _loading && _data.isEmpty
          ? const Center(child: CircularProgressIndicator())
          : SettingsPaneList(
              children: _mozeLayoutSections('help', {
                'content': Column(
                  children: [
                    if (_error != null)
                      Padding(
                        padding: const EdgeInsets.only(bottom: 12),
                        child: Card(
                          color: scheme.errorContainer,
                          child: ListTile(
                            title: Text(
                              _error!,
                              style: TextStyle(color: scheme.onErrorContainer),
                            ),
                            trailing: IconButton(
                              onPressed: () => unawaited(_load()),
                              icon: const AppIcon(Icons.refresh),
                            ),
                          ),
                        ),
                      ),
                    Card(
                      child: Padding(
                        padding: const EdgeInsets.all(MozeStyle.gutter),
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Row(
                              children: [
                                const MozeMark(size: 44),
                                const SizedBox(width: MozeStyle.inset),
                                Expanded(
                                  child: Column(
                                    crossAxisAlignment:
                                        CrossAxisAlignment.start,
                                    children: [
                                      Text(
                                        'Moze',
                                        style: Theme.of(context)
                                            .textTheme
                                            .titleLarge,
                                      ),
                                      Text(
                                        [
                                          if (version.isNotEmpty) version,
                                          os,
                                        ].join(' · '),
                                        style: MozeStyle.metadata(context)
                                            .copyWith(
                                          fontFeatures: MozeStyle.figures,
                                        ),
                                      ),
                                      if ("${_data['runtimeEntrySha256'] ?? ''}".length == 64)
                                        Text(
                                          mozeShortBuildIdentityLine(_data),
                                          style: MozeStyle.metadata(context),
                                        ),
                                    ],
                                  ),
                                ),
                              ],
                            ),
                            const SizedBox(height: MozeStyle.inset),
                            Text(
                              _text(
                                context,
                                'Moze is an independent fork of OpenMausBot for Android and macOS.',
                                'Moze 是 OpenMausBot 的独立分支，支持 Android 和 macOS。',
                              ),
                            ),
                            const SizedBox(height: MozeStyle.gap),
                            Text(
                              _clientEditionLabel == 'community'
                                  ? _text(
                                      context,
                                      'Community edition · $mozeWhatsNewVersion ($mozeWhatsNewBuild)',
                                      '社区版 · $mozeWhatsNewVersion ($mozeWhatsNewBuild)',
                                    )
                                  : _text(
                                      context,
                                      'Daily edition · $mozeWhatsNewVersion ($mozeWhatsNewBuild)',
                                      '日用版 · $mozeWhatsNewVersion ($mozeWhatsNewBuild)',
                                    ),
                              style: MozeStyle.metadata(context),
                            ),
                          ],
                        ),
                      ),
                    ),
                    _section(_text(context, 'What’s new & updates', '更新内容与热更新')),
                    Card(
                      child: Column(
                        children: [
                          _entry(
                            _text(
                                context,
                                'What’s new in Moze $mozeWhatsNewVersion',
                                'Moze $mozeWhatsNewVersion 新功能'),
                            _text(
                              context,
                              'Review the upgrade highlights and open each feature',
                              '重新查看本次升级亮点并打开对应功能',
                            ),
                            Icons.campaign_outlined,
                            () => unawaited(_openWhatsNew()),
                          ),
                          const Divider(height: 1),
                          _entry(
                            _updateStatus ??
                                _text(context, 'Check for updates', '检查版本与热更新'),
                            _updateDetail ??
                                _text(
                                  context,
                                  'Client $mozeWhatsNewVersion ($mozeWhatsNewBuild)${server.isNotEmpty ? ' · Server $server' : ''}',
                                  '客户端 $mozeWhatsNewVersion ($mozeWhatsNewBuild)${server.isNotEmpty ? ' · 服务端 $server' : ''}',
                                ),
                            _updateHasNewer
                                ? Icons.system_update_outlined
                                : Icons.update_outlined,
                            () => unawaited(_checkUpdatesNow()),
                            trailing: _checkingUpdate
                                ? const SizedBox(
                                    width: 18,
                                    height: 18,
                                    child: CircularProgressIndicator(
                                        strokeWidth: 2),
                                  )
                                : null,
                          ),
                        ],
                      ),
                    ),
                    _section(
                      _text(
                        context,
                        'Upstream projects and licenses',
                        '上游项目与许可',
                      ),
                    ),
                    Card(
                      child: Column(
                        children: [
                          _entry(
                            _text(
                              context,
                              'OpenMausBot source',
                              'OpenMausBot 上游源码',
                            ),
                            _text(
                              context,
                              'Core by Milind Soni and contributors · Apache 2.0. Enterprise is licensed separately.',
                              '核心来自 Milind Soni 及贡献者，采用 Apache 2.0。Enterprise 单独授权。',
                            ),
                            Icons.open_in_new,
                            () => unawaited(_open(_baseSource)),
                          ),
                          MozeStyle.divider(context, indent: MozeStyle.gutter),
                          _entry(
                            _text(context, 'FlClash source', 'FlClash 上游源码'),
                            _text(
                              context,
                              'Interface components adapted from FlClash and its contributors · GPLv3. Theme: v0.9.6-pre.4.',
                              '感谢 FlClash 贡献者。界面组件按 GPLv3 改编，主题基于 v0.9.6-pre.4。',
                            ),
                            Icons.open_in_new,
                            () => unawaited(_open(_themeSource)),
                          ),
                          MozeStyle.divider(context, indent: MozeStyle.gutter),
                          _entry(
                            _text(context, 'Licenses and notices', '许可与声明'),
                            _text(
                              context,
                              'License texts, credits and modifications',
                              '许可原文、版权归属和改动记录',
                            ),
                            Icons.chevron_right,
                            () => Navigator.of(context).push<void>(
                              MozePageRoute(
                                builder: (_) =>
                                    _MozeLicensesPage(version: version),
                              ),
                            ),
                          ),
                          MozeStyle.divider(context, indent: MozeStyle.gutter),
                          _entry(
                            _text(
                              context,
                              'OpenMausBot website',
                              'OpenMausBot 官网',
                            ),
                            'openmausbot.com',
                            Icons.open_in_new,
                            () => unawaited(_open(_baseSite)),
                          ),
                        ],
                      ),
                    ),
                    _section(_text(context, 'Help and diagnostics', '帮助与诊断')),
                    Card(
                      child: Column(
                        children: [
                          _infoRow(
                            _text(context, 'Server version', '服务版本'),
                            server.isEmpty && _data.containsKey('serverVersion')
                                ? _text(context, 'Not answering', '未响应')
                                : server,
                          ),
                          MozeStyle.divider(context, indent: MozeStyle.gutter),
                          _infoRow(_text(context, 'Harness', '执行器'), execution),
                          if (port == '0') ...[
                            MozeStyle.divider(context,
                                indent: MozeStyle.gutter),
                            _infoRow(
                                _text(context, 'Harness port', '执行器端口'), port),
                          ],
                        ],
                      ),
                    ),
                    const SizedBox(height: 12),
                    Card(
                      key: const ValueKey('diagnostics-preview-card'),
                      child: Padding(
                        padding: const EdgeInsets.all(MozeStyle.gutter),
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text(
                              _text(context, 'Redacted diagnostics preview',
                                  '脱敏诊断预览'),
                              style: Theme.of(context).textTheme.titleMedium,
                            ),
                            const SizedBox(height: 8),
                            SelectableText(
                              diagnostics.previewText(
                                  (en, zh) => _text(context, en, zh)),
                              key: const ValueKey('diagnostics-preview'),
                              style: MozeStyle.metadata(context)
                                  .copyWith(color: scheme.onSurface),
                            ),
                            const SizedBox(height: 6),
                            MozeSelectableText(
                              formatRedactedProcessTrace(
                                MozeOpenProcessTrace.instance.toRedactedMap(),
                                (en, zh) => _text(context, en, zh),
                              ),
                              key: const ValueKey('open-process-trace-preview'),
                              style: MozeStyle.metadata(context),
                            ),
                            const SizedBox(height: 8),
                            Text(
                              _text(
                                context,
                                'Shown locally only. Copying is an explicit action; the preview never includes message text, credentials, device names or paths.',
                                '仅在本机显示。只有主动点击复制才会写入剪贴板；预览不包含正文、凭据、设备名称或路径。',
                              ),
                              style: MozeStyle.metadata(context),
                            ),
                            const SizedBox(height: 10),
                            Wrap(spacing: 8, runSpacing: 8, children: [
                              FilledButton.tonalIcon(
                                key: const ValueKey('diagnostics-copy'),
                                onPressed: () =>
                                    unawaited(_copyDiagnostics(diagnostics)),
                                icon: const AppIcon(Icons.copy_all_outlined,
                                    size: 18),
                                label: Text(_text(context,
                                    'Copy redacted diagnostics', '复制脱敏诊断')),
                              ),
                              OutlinedButton.icon(
                                key: const ValueKey('diagnostics-copy-summary'),
                                onPressed: () => unawaited(_copySummary()),
                                icon: const AppIcon(Icons.copy_all_outlined,
                                    size: 18),
                                label: Text(_text(
                                    context, 'Copy version summary', '复制版本摘要')),
                              ),
                            ]),
                          ],
                        ),
                      ),
                    ),
                    const SizedBox(height: 12),
                    _openFailureCard(
                      context,
                      scheme,
                      (widget.openTrace ?? MozeOpenTrace.instance).report,
                    ),
                    if (hasFork) ...[
                      const SizedBox(height: MozeStyle.gutter),
                      _forkCard(),
                    ],
                    const SizedBox(height: MozeStyle.inset),
                    Padding(
                      padding: const EdgeInsets.symmetric(
                        horizontal: MozeStyle.gap,
                      ),
                      child: Text(
                        _text(
                          context,
                          'The OpenMausBot server and Codex/OpenCode harnesses run locally. Requests go to your selected model provider.',
                          'OpenMausBot 服务与 Codex、OpenCode 执行器在本机运行。模型请求交由你选择的服务商处理。',
                        ),
                        style: MozeStyle.metadata(context),
                      ),
                    ),
                  ],
                ),
              }),
            ),
    );
  }

  Widget _section(String label) => Padding(
        padding: const EdgeInsets.fromLTRB(8, 20, 8, 8),
        child: Align(
          alignment: AlignmentDirectional.centerStart,
          child: Text(label, style: Theme.of(context).textTheme.titleSmall),
        ),
      );

  Widget _entry(
    String title,
    String subtitle,
    IconData icon,
    VoidCallback action, {
    Widget? trailing,
  }) =>
      ListTile(
        contentPadding: _compactAbout(context)
            ? const EdgeInsets.symmetric(horizontal: MozeStyle.gap)
            : null,
        horizontalTitleGap: _compactAbout(context) ? MozeStyle.gap : null,
        title: Text(title),
        subtitle: Text(subtitle),
        trailing: trailing ?? AppIcon(icon),
        onTap: action,
        subtitleTextStyle: MozeStyle.metadata(context),
      );

  /// Moze is a fork: show the product/base and the rollback/update entry points
  /// that live in scripts/moze-*.sh.
  Widget _forkCard() {
    final fork = _data['fork'] is Map
        ? Map<String, Object?>.from(_data['fork'] as Map)
        : const <String, Object?>{};
    if (fork.isEmpty) return const SizedBox.shrink();
    final tag = '${fork['lastGoodTag'] ?? ''}';
    return Card(
      child: Column(
        children: [
          ListTile(
            leading: const AppIcon(Icons.fork_right),
            title: Text(
              _text(context, 'Moze updates and rollback', 'Moze 更新与回滚'),
            ),
            subtitle: Text(
              _text(
                context,
                'Based on OpenMausBot · upstream base: ${fork['upstreamBase'] ?? '-'}',
                '基于 OpenMausBot · 上游基线：${fork['upstreamBase'] ?? '-'}',
              ),
            ),
          ),
          Divider(height: 1, indent: 68, color: Theme.of(context).dividerColor),
          ListTile(
            leading: const AppIcon(Icons.undo),
            title: Text(_text(context, 'Rollback', '回滚')),
            subtitle: Text(
              tag.isEmpty
                  ? _text(
                      context,
                      'Pick a moze-vX tag in scripts/moze-rollback.sh',
                      '在 scripts/moze-rollback.sh 里指定 moze-vX 标签',
                    )
                  : _text(context, 'Last good build: $tag', '上一个好版本：$tag'),
            ),
            trailing: const AppIcon(Icons.copy_all_outlined),
            onTap: () {
              final command =
                  'scripts/moze-rollback.sh ${tag.isEmpty ? 'moze-vX.Y.Z' : tag}';
              unawaited(Clipboard.setData(ClipboardData(text: command)));
              showMozeNotice(
                context,
                _text(context, 'Rollback command copied', '回滚命令已复制'),
              );
            },
          ),
          Divider(height: 1, indent: 68, color: Theme.of(context).dividerColor),
          ListTile(
            leading: const AppIcon(Icons.sync),
            title: Text(_text(context, 'Upstream sync', '同步上游')),
            subtitle: Text(
              _text(
                context,
                'See docs/MOZE_FORK.md for the merge flow',
                '合并流程见 docs/MOZE_FORK.md',
              ),
            ),
            trailing: const AppIcon(Icons.copy_all_outlined),
            onTap: () {
              const note = 'docs/MOZE_FORK.md · scripts/moze-patch-list.sh · '
                  'flutter analyze/test → assembleRelease → tag moze-vX';
              unawaited(Clipboard.setData(ClipboardData(text: note)));
              showMozeNotice(
                context,
                _text(context, 'Sync steps copied', '同步步骤已复制'),
              );
            },
          ),
        ],
      ),
    );
  }

  Widget _infoRow(String label, String value) => Padding(
        padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 10),
        child: SettingsDetail(
          label,
          value.isEmpty
              ? Text(
                  '—',
                  semanticsLabel: _text(context, 'Not reported', '未上报'),
                  style: MozeStyle.metadata(context),
                )
              : Text(
                  value,
                  style: Theme.of(context).textTheme.bodyMedium?.copyWith(
                        fontFeatures: MozeStyle.figures,
                        color: Theme.of(context).colorScheme.onSurface,
                      ),
                ),
        ),
      );
}

/// The Flutter registry alone excludes vendored code, native runtimes and fonts.
/// Keep these texts offline and distinguish their scope from that of Moze.
class _MozeLicensesPage extends StatelessWidget {
  const _MozeLicensesPage({required this.version});

  final String version;

  @override
  Widget build(BuildContext context) {
    final notices = [
      ('OpenMausBot · Apache 2.0', 'notices/OpenMausBot-LICENSE'),
      ('OpenMausBot · NOTICE', 'notices/OpenMausBot-NOTICE'),
      (
        _text(context, 'OpenMausBot · License scope', 'OpenMausBot · 许可范围'),
        'notices/OpenMausBot-LICENSING.md',
      ),
      ('FlClash · GPLv3', 'notices/FlClash-GPL-3.0.txt'),
      (
        _text(context, 'FlClash · Changes in Moze', 'FlClash · Moze 改动记录'),
        'notices/FlClash-Moze-modifications.md',
      ),
      ('Google Sans · OFL', 'fonts/GoogleSans-OFL.txt'),
      ('Noto Sans SC · OFL', 'fonts/NotoSansSC-OFL.txt'),
    ];
    return Scaffold(
      appBar: AppBar(
        title: Text(_text(
            context,
            _compactAbout(context) ? 'Licenses' : 'Licenses and notices',
            '许可与声明')),
      ),
      body: SettingsPaneList(
        children: [
          Text(
            _text(
              context,
              'Each license covers its own component, not all of Moze.',
              '以下许可分别适用于对应组件，不代表 Moze 整体的许可。',
            ),
          ),
          const SizedBox(height: MozeStyle.inset),
          Card(
            child: Column(
              children: [
                for (final (title, file) in notices) ...[
                  ListTile(
                    contentPadding: _compactAbout(context)
                        ? const EdgeInsets.symmetric(horizontal: MozeStyle.gap)
                        : null,
                    horizontalTitleGap:
                        _compactAbout(context) ? MozeStyle.gap : null,
                    title: Text(title),
                    trailing: const AppIcon(Icons.chevron_right),
                    onTap: () {
                      final text = rootBundle.loadString(
                        MozeAssets.key('assets/$file'),
                        cache: false,
                      );
                      Navigator.of(context).push<void>(
                        MozePageRoute(
                          builder: (c) => Scaffold(
                            appBar: AppBar(title: Text(title)),
                            body: FutureBuilder<String>(
                              future: text,
                              builder: (context, snapshot) {
                                if (snapshot.hasError) {
                                  return Center(
                                    child: Text(
                                      _text(
                                        context,
                                        'License text unavailable in this build.',
                                        '本版本未能读取许可原文。',
                                      ),
                                    ),
                                  );
                                }
                                if (!snapshot.hasData) {
                                  return const Center(
                                    child: CircularProgressIndicator(),
                                  );
                                }
                                return SettingsPaneList(
                                  children: [
                                    SelectableText(snapshot.requireData),
                                  ],
                                );
                              },
                            ),
                          ),
                        ),
                      );
                    },
                  ),
                  MozeStyle.divider(context, indent: MozeStyle.gutter),
                ],
                ListTile(
                  title: Text(
                    _text(context, 'Flutter package licenses', 'Flutter 依赖许可'),
                  ),
                  trailing: const AppIcon(Icons.chevron_right),
                  onTap: () => showLicensePage(
                    context: context,
                    applicationName: 'Moze',
                    applicationVersion: version,
                  ),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }
}

class DeviceSettingsPage extends StatefulWidget {
  const DeviceSettingsPage({
    required this.onOpenNativeRoute,
    required this.onOpenProvider,
    super.key,
  });

  final ValueChanged<String> onOpenNativeRoute;
  final ValueChanged<String?> onOpenProvider;

  @override
  State<DeviceSettingsPage> createState() => _DeviceSettingsPageState();
}

class _DeviceSettingsPageState extends State<DeviceSettingsPage> {
  Map<String, Object?> _data = const {};
  bool _loading = true;
  String? _error;
  String? _busySession;
  bool _reconnecting = false;

  @override
  void initState() {
    super.initState();
    unawaited(_load());
  }

  Future<void> _reconnect() async {
    setState(() => _reconnecting = true);
    try {
      final payload =
          await _native.invokeMapMethod<String, Object?>('reconnectBackend');
      if (!mounted) return;
      if (payload?['ok'] != true) {
        throw PlatformException(
            code: 'reconnect_failed',
            message: _text(
                context, 'The connection could not be renewed.', '无法重新连接。'));
      }
      await _load();
      if (!mounted) return;
      showMozeNotice(context, _text(context, 'Connected again', '已重新连接'));
    } on PlatformException catch (error) {
      if (!mounted) return;
      showMozeNotice(
          context,
          error.message ??
              _text(
                  context, 'The connection could not be renewed.', '无法重新连接。'));
    } finally {
      if (mounted) setState(() => _reconnecting = false);
    }
  }

  Future<void> _load() async {
    setState(() => _loading = true);
    try {
      final value =
          await _native.invokeMapMethod<String, Object?>('getDeviceSnapshot');
      if (!mounted) return;
      setState(() {
        _data = value ?? const {};
        _error = null;
        _loading = false;
      });
    } on PlatformException catch (error) {
      if (!mounted) return;
      setState(() {
        _error = error.message ?? 'Device info could not be loaded.';
        _loading = false;
      });
    }
  }

  Future<void> _revoke(Map<String, Object?> session) async {
    final id = '${session['id'] ?? ''}';
    final label = '${session['label'] ?? ''}';
    if (id.isEmpty) return;
    final accepted = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        scrollable: true,
        title: Text(_text(context, 'Revoke this device?', '断开这个设备？')),
        content: Text(_text(context, '"$label" will need to pair again.',
            '“$label”需要重新配对才能再访问。')),
        actions: [
          TextButton(
              onPressed: () => Navigator.pop(context, false),
              child: Text(_text(context, 'Cancel', '取消'))),
          FilledButton(
              onPressed: () => Navigator.pop(context, true),
              child: Text(_text(context, 'Revoke', '断开'))),
        ],
      ),
    );
    if (accepted != true) return;
    setState(() => _busySession = id);
    try {
      await _native.invokeMethod<void>('revokeDeviceSession', {'id': id});
      await _load();
    } on PlatformException catch (error) {
      if (!mounted) return;
      showMozeNotice(
          context,
          error.message ??
              _text(context, 'The device was not revoked.', '设备授权撤销失败。'));
    } finally {
      if (mounted) setState(() => _busySession = null);
    }
  }

  String _timeAgo(Object? value) {
    final at = (value as num?)?.toInt() ?? 0;
    if (at <= 0) return '';
    final diff =
        DateTime.now().difference(DateTime.fromMillisecondsSinceEpoch(at));
    if (diff.inMinutes < 1) return _text(context, 'just now', '刚刚');
    if (diff.inHours < 1) {
      return _text(
          context, '${diff.inMinutes} min ago', '${diff.inMinutes} 分钟前');
    }
    if (diff.inDays < 1) {
      return _text(context, '${diff.inHours} h ago', '${diff.inHours} 小时前');
    }
    return _text(context, '${diff.inDays} d ago', '${diff.inDays} 天前');
  }

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final engines = _sortEnginesReadyFirst(_maps(_data['engines']));
    final sessions = _maps(_data['sessions']);
    final ports = _data['ports'] is Map
        ? Map<String, Object?>.from(_data['ports'] as Map)
        : const <String, Object?>{};
    final deviceName = [
      '${_data['manufacturer'] ?? ''}',
      '${_data['model'] ?? ''}',
    ].where((part) => part.trim().isNotEmpty).join(' ');
    final workspace = '${_data['workspace'] ?? ''}';
    final platform = '${_data['platform'] ?? 'Android'}';
    final isMac = platform == 'macOS';
    final readyCount = engines.where((item) => item['ready'] == true).length;
    return Scaffold(
      appBar: AppBar(
        title: Text(_text(context, 'This device', '本机')),
        actions: [
          _mozePageEditAction(context, 'devices', onChanged: () {
            if (mounted) setState(() {});
          }),
          IconButton(
              tooltip: _text(context, 'Refresh', '刷新'),
              onPressed: _loading ? null : () => unawaited(_load()),
              icon: _loading
                  ? const SizedBox(
                      width: 18,
                      height: 18,
                      child: CircularProgressIndicator(strokeWidth: 2))
                  : const AppIcon(Icons.refresh)),
        ],
      ),
      body: _loading && _data.isEmpty
          ? const Center(child: CircularProgressIndicator())
          : SettingsPaneList(
              children: [
                MozeV070DelegationIsland(
                  workspaceScope: WorkspaceScope.pinnedScope ?? 'local',
                  margin: const EdgeInsets.only(bottom: 12),
                  onOpenPage: () => unawaited(
                    Navigator.of(context).push<void>(
                      MozePageRoute(
                        builder: (_) => MozeV070DelegationPage(
                          workspaceScope: WorkspaceScope.pinnedScope ?? 'local',
                        ),
                      ),
                    ),
                  ),
                ),
                if (_error != null)
                  Padding(
                      padding: const EdgeInsets.only(bottom: 12),
                      child: Card(
                          color: scheme.errorContainer,
                          child: ListTile(
                            leading: AppIcon(Icons.cloud_off_outlined,
                                color: scheme.onErrorContainer),
                            title: Text(_error!,
                                style:
                                    TextStyle(color: scheme.onErrorContainer)),
                            trailing: IconButton(
                                onPressed: () => unawaited(_load()),
                                icon: const AppIcon(Icons.refresh)),
                          ))),
                if (!isMac)
                  Card(
                    child: Padding(
                      padding: const EdgeInsets.symmetric(
                          horizontal: 16, vertical: 12),
                      child: LayoutBuilder(builder: (context, bounds) {
                        final stack = bounds.maxWidth <
                            MediaQuery.textScalerOf(context).scale(222);
                        final description = Text(
                          _text(
                              context,
                              'Pair with a computer that allows phone control.',
                              '请在电脑上开启“允许手机控制”后再配对。'),
                          style: MozeStyle.metadata(context),
                        );
                        return Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Row(children: [
                              AppIcon(Icons.computer,
                                  color: scheme.primary,
                                  size: MozeStyle.iconSize),
                              const SizedBox(width: MozeStyle.inset),
                              Expanded(
                                  child: Column(
                                crossAxisAlignment: CrossAxisAlignment.start,
                                children: [
                                  Text(
                                      _text(
                                          context, 'Connect computer', '连接电脑'),
                                      style: MozeStyle.title(context)),
                                  if (!stack) ...[
                                    const SizedBox(height: 3),
                                    description,
                                  ],
                                ],
                              )),
                              const SizedBox(width: MozeStyle.gap),
                              IconButton.filledTonal(
                                tooltip:
                                    _text(context, 'Connect computer', '连接电脑'),
                                onPressed: () =>
                                    Navigator.of(context).push<void>(
                                  MozePageRoute(
                                      builder: (_) => const DeviceAddPage()),
                                ),
                                icon: AppIcon(Icons.arrow_forward,
                                    color: scheme.onSecondaryContainer),
                              ),
                            ]),
                            if (stack) ...[
                              const SizedBox(height: MozeStyle.gap),
                              description,
                            ],
                          ],
                        );
                      }),
                    ),
                  ),
                if (_mozeLayoutComponentVisible('devices', 'device')) ...[
                  Card(
                    child: Padding(
                      padding: const EdgeInsets.all(18),
                      child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Row(children: [
                              AppIcon(isMac ? Icons.computer : Icons.smartphone,
                                  color: scheme.primary, size: 26),
                              const SizedBox(width: 12),
                              Expanded(
                                  child: Text(
                                      deviceName.isEmpty
                                          ? _text(context, 'This phone', '本机')
                                          : deviceName,
                                      style: Theme.of(context)
                                          .textTheme
                                          .titleMedium)),
                            ]),
                            const SizedBox(height: 8),
                            Text(_text(
                                context,
                                isMac
                                    ? 'macOS ${_data['osVersion'] ?? '?'}${workspace.isEmpty ? '' : ' · $workspace'}'
                                    : 'Android ${_data['android'] ?? '?'} (SDK ${_data['sdk'] ?? '?'})${workspace.isEmpty ? '' : ' · $workspace'}',
                                isMac
                                    ? 'macOS ${_data['osVersion'] ?? '?'}${workspace.isEmpty ? '' : ' · $workspace'}'
                                    : 'Android ${_data['android'] ?? '?'}（SDK ${_data['sdk'] ?? '?'}）${workspace.isEmpty ? '' : ' · $workspace'}')),
                            const Divider(height: 22),
                            _infoRow(_text(context, 'Address', '地址'),
                                '${_data['address'] ?? ''}',
                                mono: true),
                            _infoRow(_text(context, 'Server version', '服务版本'),
                                '${_data['version'] ?? _text(context, 'Not answering', '未响应')}',
                                mono: true),
                          ]),
                    ),
                  ),
                  const SizedBox(height: 16),
                  _groupTitle(_text(context, 'Ports', '端口')),
                  Card(
                    child: Column(children: [
                      _infoRow(_text(context, 'Server', '服务'),
                          '${ports['server'] ?? '-'}',
                          mono: true),
                      _infoRow(_text(context, 'Harness', '执行器'),
                          '${ports['harness'] ?? '-'}',
                          mono: true),
                      _infoRow(_text(context, 'Device bridge', '设备桥'),
                          '${ports['deviceBridge'] ?? '-'}',
                          mono: true),
                      _infoRow(_text(context, 'Web bridge', '网页桥'),
                          '${ports['webBridge'] ?? '-'}',
                          mono: true),
                    ]),
                  ),
                  const SizedBox(height: 16),
                  _groupTitle(_text(context, 'Engines', '引擎'),
                      subtitle: _text(
                          context,
                          '$readyCount of ${engines.length} ready',
                          '${engines.length} 个里 $readyCount 个可用')),
                  Card(
                    child: ExpansionTile(
                      shape: const Border(),
                      collapsedShape: const Border(),
                      leading: AppIcon(Icons.auto_awesome_outlined,
                          color: scheme.primary),
                      title:
                          Text(_text(context, 'Provider instances', '服务商实例')),
                      subtitle: Text(_text(
                          context,
                          '$readyCount of ${engines.length} ready, tap to expand',
                          '${engines.length} 个里 $readyCount 个可用，点击展开')),
                      children: [
                        for (var i = 0; i < engines.length; i++) ...[
                          MozeSettingRow(
                            icon: Icons.auto_awesome_outlined,
                            title: '${engines[i]['name'] ?? ''}',
                            subtitle: _aiProviderStatus(context, engines[i]),
                            trailing: engines[i]['ready'] == true
                                ? const AppIcon(Icons.chevron_right)
                                : MozeStatusLabel(
                                    _text(context, 'Attention', '需要处理'),
                                    tone: MozeTone.attention,
                                  ),
                            onTap: () => widget.onOpenProvider(
                              engines[i]['instanceId'] as String?,
                            ),
                          ),
                          if (i < engines.length - 1)
                            MozeStyle.divider(context, indent: 44),
                        ],
                      ],
                    ),
                  ),
                  if ('${_data['enginesError'] ?? ''}'.isNotEmpty)
                    Padding(
                      padding: const EdgeInsets.only(top: 6, left: 8),
                      child: Text('${_data['enginesError']}',
                          style: TextStyle(color: scheme.error)),
                    ),
                  const SizedBox(height: 16),
                ],
                if (_mozeLayoutComponentVisible('devices', 'connections')) ...[
                  _groupTitle(_text(context, 'Paired devices', '已配对设备')),
                  Card(
                    child: sessions.isEmpty
                        ? ListTile(
                            leading: AppIcon(Icons.devices_other,
                                color: scheme.onSurfaceVariant),
                            title: Text(_text(
                                context,
                                'No paired browsers or phones',
                                '还没有配对的浏览器或手机')),
                            subtitle: Text(_text(
                                context,
                                'Pair a browser or another phone to reach this workspace.',
                                '配对浏览器或另一台手机后就能访问这个工作区。')),
                          )
                        : Column(children: [
                            for (var i = 0; i < sessions.length; i++) ...[
                              MozeSettingRow(
                                icon: sessions[i]['current'] == true
                                    ? Icons.smartphone
                                    : Icons.devices_other,
                                title: '${sessions[i]['label'] ?? ''}',
                                subtitle: [
                                  if (_timeAgo(sessions[i]['lastSeenAt'])
                                      .isNotEmpty)
                                    _timeAgo(sessions[i]['lastSeenAt']),
                                  if ((sessions[i]['scopes'] as List?)
                                          ?.isNotEmpty ==
                                      true)
                                    (sessions[i]['scopes'] as List).join(', '),
                                ].join(' · '),
                                trailing: TextButton(
                                  onPressed: _busySession ==
                                          '${sessions[i]['id']}'
                                      ? null
                                      : () => unawaited(_revoke(sessions[i])),
                                  child: _busySession == '${sessions[i]['id']}'
                                      ? const SizedBox(
                                          width: 16,
                                          height: 16,
                                          child: CircularProgressIndicator(
                                              strokeWidth: 2))
                                      : Text(_text(context, 'Revoke', '断开')),
                                ),
                              ),
                              if (i < sessions.length - 1)
                                MozeStyle.divider(context, indent: 44),
                            ],
                          ]),
                  ),
                  const SizedBox(height: 12),
                  Align(
                    alignment: Alignment.centerLeft,
                    child: Wrap(spacing: 4, children: [
                      TextButton.icon(
                          onPressed: () => Navigator.of(context).push<void>(
                              MozePageRoute(
                                  builder: (_) => const DeviceAddPage())),
                          icon: const AppIcon(Icons.add_link),
                          label: Text(_text(context,
                              'Create phone pairing code', '生成手机配对码'))),
                      TextButton.icon(
                          onPressed: _reconnecting
                              ? null
                              : () => unawaited(_reconnect()),
                          icon: _reconnecting
                              ? const SizedBox(
                                  width: 16,
                                  height: 16,
                                  child:
                                      CircularProgressIndicator(strokeWidth: 2))
                              : const AppIcon(Icons.sync),
                          label: Text(_text(context, 'Reconnect', '重新连接'))),
                    ]),
                  ),
                ],
              ],
            ),
    );
  }

  Widget _groupTitle(String title, {String? subtitle}) => Padding(
        padding: const EdgeInsets.fromLTRB(8, 0, 8, 8),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(title, style: Theme.of(context).textTheme.titleSmall),
            if (subtitle != null && subtitle.isNotEmpty)
              Padding(
                padding: const EdgeInsets.only(top: 2),
                child: Text(subtitle,
                    style: Theme.of(context).textTheme.bodySmall?.copyWith(
                        color: Theme.of(context).colorScheme.onSurfaceVariant)),
              ),
          ],
        ),
      );

  Widget _infoRow(String label, String value, {bool mono = false}) => Padding(
        padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 10),
        child: SettingsDetail(
          label,
          Text(value,
              style: Theme.of(context).textTheme.bodyMedium?.copyWith(
                  fontFamily: mono ? 'monospace' : null,
                  color: Theme.of(context).colorScheme.onSurface)),
        ),
      );
}

class AppearancePage extends StatefulWidget {
  const AppearancePage({
    required this.mode,
    required this.onChanged,
    super.key,
  });

  final String mode;
  final ValueChanged<String> onChanged;

  @override
  State<AppearancePage> createState() => _AppearancePageState();
}

class _AppearancePageState extends State<AppearancePage> {
  @override
  Widget build(BuildContext context) {
    final confirmedMode = context
            .dependOnInheritedWidgetOfExactType<_WindowContent>()
            ?.shell
            .appearanceMode ??
        widget.mode;
    final scope = MozeAppearanceScope.maybeOf(context);
    final visible =
        MozeLayoutStore.shared.config.pages['appearance']?.firstWhere(
              (row) => row['id'] == 'theme',
              orElse: () => <String, Object?>{'visible': true},
            )['visible'] !=
            false;
    return Scaffold(
      appBar: AppBar(title: Text(_text(context, 'Appearance', '主题')), actions: [
        _mozePageEditAction(context, 'appearance', onChanged: () {
          if (mounted) setState(() {});
        }),
      ]),
      body: visible
          ? MozeAppearanceEditor(
              mode: confirmedMode,
              appearance: scope?.appearance ?? const MozeAppearance(),
              onMode: widget.onChanged,
              onSave: (value) async {
                await scope?.save(value);
              },
            )
          : const SizedBox.shrink(),
    );
  }
}

class _SearchPageState extends State<SearchPage> with WidgetsBindingObserver {
  final _controller = TextEditingController();
  final _focusNode = FocusNode();
  final _scroll = ScrollController();
  String _filter = 'all';
  String _origin = 'any';
  MozeSearchSession? _session;
  bool _restoringSession = false;
  bool get _chinese => Localizations.localeOf(context)
      .languageCode
      .toLowerCase()
      .startsWith('zh');

  void _rememberSession() {
    final session = _session;
    if (session == null || _restoringSession) return;
    session
      ..query = _controller.text
      ..filter = _filter
      ..origin = _origin
      ..scrollOffset =
          _scroll.hasClients ? _scroll.offset : session.scrollOffset;
  }

  Future<void> _restoreSession() async {
    try {
      final ticket = await WorkspaceScope.capture();
      if (!mounted) return;
      final workspace = ticket?.scope ?? 'local';
      final session = MozeSearchSessionStore.of(workspace);
      _session = session;
      if (session.query.isEmpty &&
          session.filter == 'all' &&
          session.origin == 'any') {
        return;
      }
      _restoringSession = true;
      setState(() {
        if (_controller.text.isEmpty) {
          _controller.text = session.query;
          _controller.selection =
              TextSelection.collapsed(offset: session.query.length);
        }
        if (const {'all', 'bot', 'thread', 'message', 'task', 'file'}
            .contains(session.filter)) {
          _filter = session.filter;
        }
        if (const {'any', 'local', 'phone'}.contains(session.origin)) {
          _origin = session.origin;
        }
      });
      _restoringSession = false;
      final query = session.query.trim();
      if (query.isNotEmpty) _search(query);
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (!mounted || !_scroll.hasClients) return;
        final max = _scroll.position.maxScrollExtent;
        if (max > 0 && session.scrollOffset > 0) {
          _scroll.jumpTo(session.scrollOffset.clamp(0.0, max));
        }
      });
    } catch (e, st) {
          // Search still works without a saved session.
          mozeLog.warn('settings_hub_pages', 'caught exception in settings_hub_pages.clamp', e, st);
        }
  }

  final _epoch = WorkspaceScope.epoch;
  int _revision = 0;
  bool _loading = false, _remoteBusy = false, _opening = false;
  Timer? _debounce, _expire, _recheck;
  WorkspaceTicket? _ticket;
  MozePhoneQuery? _peer;
  MozeLocalQuery? _page;
  List<MozeDataRow> _phoneRows = const [];
  String? _phoneIssue, _issue;
  bool _remoteDone = false;
  String _t(String en, String zh) => _text(context, en, zh);
  String _label(String kind) => switch (kind) {
        'bot' => _t('Bots', '助手'),
        'thread' => _t('Chats', '会话'),
        'message' => _t('Messages', '消息'),
        'branch' => _t('Branches', '支线'),
        'folder' => _t('Folders', '资料夹'),
        'doc' => _t('Docs', '文稿'),
        'reminder' => _t('Reminders', '提醒'),
        'file' => _t('Files', '文件'),
        'task' => _t('Tasks', '任务'),
        'phone' => _t('Phone', '手机'),
        _ => _t('All', '全部'),
      };

  void _onPrivacyExclusionChanged() {
    if (!mounted) return;
    setState(() {});
  }

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    MozePrivacyExclusions.shared.addListener(_onPrivacyExclusionChanged);
    unawaited(MozePrivacyExclusions.shared.ensureLoaded().then((_) {
      if (mounted) setState(() {});
    }));
    _scroll.addListener(_rememberSession);
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) {
        unawaited(_restoreSession().then((_) {
          if (mounted && _controller.text.trim().isEmpty) _focusNode.requestFocus();
        }));
        unawaited(MozeEditableDocStore.shared.loadWorkspace('local'));
        unawaited(MozeContextFolderStore.shared.ensureLoaded('local'));
        unawaited(MozeFollowUpReminderStore.shared.ensureLoaded());
      }
    });
  }

  @override
  void didUpdateWidget(covariant SearchPage oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.phoneId != widget.phoneId || _peer?.live == false) {
      _forgetRemote();
    }
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state != AppLifecycleState.resumed && mounted) setState(_forgetRemote);
  }

  void _forgetRemote() {
    _expire?.cancel();
    _recheck?.cancel();
    _peer = null;
    _phoneRows = const [];
    _remoteBusy = false;
    _remoteDone = false;
    _phoneIssue = null;
    if (_origin == 'phone') _origin = 'any';
  }

  @override
  void dispose() {
    _rememberSession();
    MozePrivacyExclusions.shared.removeListener(_onPrivacyExclusionChanged);
    WidgetsBinding.instance.removeObserver(this);
    _debounce?.cancel();
    _expire?.cancel();
    _recheck?.cancel();
    _revision++;
    _scroll.removeListener(_rememberSession);
    _scroll.dispose();
    _controller.dispose();
    _focusNode.dispose();
    super.dispose();
  }

  bool _current(int visit) =>
      mounted &&
      visit == _revision &&
      _epoch == WorkspaceScope.epoch &&
      !WorkspaceScope.switching;

  void _search(String raw) {
    final query = raw.trim();
    final visit = ++_revision;
    _debounce?.cancel();
    _rememberSession();
    setState(() {
      _forgetRemote();
      _issue = null;
      _ticket = null;
      _page = null;
      _loading = query.isNotEmpty && query.length <= 256;
      if (query.length > 256) {
        _issue = _t('Use up to 256 characters.', '关键词最长 256 个字符。');
      }
    });
    if (!_loading) return;
    _debounce = Timer(const Duration(milliseconds: 260), () async {
      try {
        final selected = await WorkspaceScope.capture();
        if (!_current(visit)) return;
        if (selected == null) throw const FormatException('workspace');
        final found = await mozeSearchProjectUnified(
          query,
          selected,
          () => _current(visit),
        );
        if (!_current(visit)) return;
        setState(() {
          _ticket = selected;
          _page = found;
          _loading = false;
          final issue = found.permissionRevoked
              ? const MozeSearchIssue(MozeSearchIssueKind.permissionRevoked)
              : found.partialIssue;
          _issue = issue == null
              ? null
              : mozeSearchIssueText(issue, chinese: _chinese);
        });
      } catch (error) {
        if (_current(visit)) {
          setState(() {
            _loading = false;
            _issue = mozeSearchIssueText(mozeSearchIssueFromError(error),
                chinese: _chinese);
          });
        }
      }
    });
  }

  void _stale(MozePhoneQuery request, [Object? error]) {
    if (!mounted || !identical(request, _peer)) return;
    setState(() {
      _forgetRemote();
      _phoneIssue = error == null
          ? _t(
              'Check the phone connection and chat, task and file permissions.',
              '请检查手机连接及会话、任务、文件授权。',
            )
          : mozeSearchIssueText(mozeSearchIssueFromError(error),
              chinese: _chinese);
    });
  }

  void _maintain(MozePhoneQuery request) {
    _recheck = Timer(const Duration(seconds: 5), () async {
      if (!mounted || !identical(_peer, request)) return;
      try {
        await request.verify();
        if (mounted && identical(_peer, request)) _maintain(request);
      } catch (_) {
        _stale(request);
      }
    });
  }

  Future<void> _searchPhone() async {
    final id = widget.phoneId, grant = widget.phoneGrant?.call();
    final query = _controller.text.trim();
    final visit = _revision;
    if (id == null ||
        grant == null ||
        _remoteBusy ||
        query.isEmpty ||
        !_current(visit)) {
      return;
    }
    late final MozePhoneQuery request;
    request = MozePhoneQuery(
      id: id,
      grant: grant,
      label: _t('Phone', '手机'),
      current: () =>
          _current(visit) &&
          identical(_peer, request) &&
          widget.phoneId == id &&
          widget.phoneGrant?.call() == grant,
    );
    setState(() {
      _forgetRemote();
      _peer = request;
      _remoteBusy = true;
    });
    try {
      final found = await request.find(query);
      if (!request.live) {
        _stale(request);
        return;
      }
      setState(() {
        _phoneRows = found;
        _remoteBusy = false;
        _remoteDone = true;
        _origin = 'phone';
        _filter = 'all';
      });
      _expire = Timer(const Duration(seconds: 45), () {
        if (mounted && identical(request, _peer)) setState(_forgetRemote);
      });
      _maintain(request);
    } catch (error) {
      _stale(request, error);
    }
  }

  Future<void> _open(MozeDataRow item) async {
    if (_opening) return;
    final visit = _revision;
    if (!_current(visit)) return;
    _opening = true;
    _rememberSession();
    try {
      final remote = item['deviceId'];
      if (remote != null) {
        final request = _peer;
        if (request == null ||
            !request.live ||
            remote != request.id ||
            item['grantId'] != request.grant ||
            item['kind'] != 'message') {
          return;
        }
        try {
          await request.verify();
        } catch (error) {
          _stale(request, error);
          return;
        }
        if (!mounted || !request.live) return;
        if (widget.openPhoneResult?.call(item) != true) {
          _stale(request);
          return;
        }
        setState(_forgetRemote);
        if (Navigator.canPop(context)) Navigator.pop(context);
        return;
      }
      final ticket = _ticket ?? await WorkspaceScope.capture();
      if (ticket == null ||
          !_current(visit) ||
          !await ticket.verify() ||
          !_current(visit) ||
          !mounted) {
        return;
      }
      if (item['source'] != null && item['source'] != ticket.scope) return;
      switch (item['kind']) {
        case 'file':
          await openMozeSearchFile(item, ticket, () => _current(visit));
          break;
        case 'doc':
          final docId = '${item['docId'] ?? ''}';
          if (docId.isNotEmpty && mounted) {
            await Navigator.of(context).push<void>(MozePageRoute<void>(
              builder: (docCtx) => Scaffold(
                body: SafeArea(
                  child: MozeEditableDocView(
                    store: MozeEditableDocStore.shared,
                    workspaceScope: ticket.scope,
                    docId: docId,
                    onClose: () => Navigator.of(docCtx).pop(),
                  ),
                ),
              ),
            ));
          }
          break;
        case 'branch':
        case 'folder':
        case 'reminder':
        case 'message':
          final owner = '${item['botId'] ?? ''}';
          if (owner.isEmpty) {
            if (Theme.of(context).platform == TargetPlatform.android) {
              await _native.invokeMethod<void>('openMessage', {
                'botId': '',
                'groupId': item['groupId'],
                'threadId': item['threadId'],
                'messageId': item['messageId'],
                'query': _controller.text,
              });
              break;
            }
            throw const FormatException('group');
          }
          final messageId =
              item['messageId'] is String && '${item['messageId']}'.isNotEmpty
                  ? item['messageId'] as String
                  : null;
          await widget.onOpenChat(
            owner,
            item['threadId'] as String?,
            messageId: messageId,
            query: _controller.text,
          );
          break;
        default:
          await widget.onOpenChat(
            '${item['botId'] ?? item['id'] ?? ''}',
            item['threadId'] as String?,
          );
      }
    } catch (error) {
      if (mounted && _current(visit)) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text(
              mozeSearchIssueText(mozeSearchIssueFromError(error),
                  chinese: _chinese),
            ),
          ),
        );
      }
    } finally {
      _opening = false;
    }
  }

  @override
  Widget build(BuildContext context) {
    final query = _controller.text.trim().toLowerCase();
    final queryDeviceHint = mozeParseSearchQuery(_controller.text).deviceHint;
    final hasPhone =
        widget.phoneId != null && widget.phoneGrant?.call() != null;
    final active = _current(_revision);
    final scopeKey = _ticket?.scope ?? 'local';
    final folderItems = MozeContextFolderStore.shared.foldersFor(scopeKey);
    final docsList = MozeEditableDocStore.shared.docsFor(scopeKey);
    final remindersList = MozeFollowUpReminderStore.shared.all
        .where((r) => r.workspace == scopeKey)
        .toList();
    final branchHits = <MozeDataRow>[
      for (final thread in widget.threads)
        if (thread['origin'] is Map &&
            '${thread['title']} ${thread['botName']}'
                .toLowerCase()
                .contains(query))
          {
            ...thread,
            'kind': 'branch',
            'snippet': thread['botName'],
          },
    ];
    final folderHits = <MozeDataRow>[
      for (final folder in folderItems)
        for (final item in folder.items)
          if (item.accessState != MozeSourceAccessState.revoked &&
              '${item.title} ${item.content} ${folder.name}'
                  .toLowerCase()
                  .contains(query))
            {
              'kind': 'folder',
              'id': item.id,
              'folderId': folder.id,
              'title': item.title,
              'snippet': '${folder.name} · ${item.content}',
              'botId': item.source.botId ?? '',
              'threadId': item.source.threadId ?? '',
              'messageId': item.source.messageId ?? '',
              'source': scopeKey,
            },
    ];
    final docHits = <MozeDataRow>[
      for (final doc in docsList)
        if ('${doc.title} ${doc.markdown}'.toLowerCase().contains(query))
          {
            'kind': 'doc',
            'id': doc.id,
            'docId': doc.id,
            'title': doc.title,
            'snippet': mozeSummarizeKeptExcerpt(doc.markdown, maxChars: 120),
            'source': scopeKey,
          },
    ];
    final reminderHits = <MozeDataRow>[
      for (final rem in remindersList)
        if (rem.title.toLowerCase().contains(query))
          {
            'kind': 'reminder',
            'id': rem.reminderId,
            'reminderId': rem.reminderId,
            'title': rem.title,
            'snippet': rem.status.name,
            'botId': rem.source.botId ?? '',
            'threadId': rem.source.threadId ?? '',
            'messageId': rem.source.messageId ?? '',
            'source': scopeKey,
          },
    ];
    final source = <MozeDataRow>[
      for (final bot in widget.bots)
        if ('${bot['name']} ${bot['subtitle']}'.toLowerCase().contains(
              query,
            ))
          {
            ...bot,
            'kind': 'bot',
            'title': bot['name'],
            'snippet': bot['subtitle'],
          },
      if (query.isNotEmpty || _filter == 'thread')
        for (final thread in widget.threads)
          if ('${thread['title']} ${thread['botName']}'
              .toLowerCase()
              .contains(query))
            {...thread, 'kind': 'thread', 'snippet': thread['botName']},
      if (query.isNotEmpty || _filter == 'branch') ...branchHits,
      if (query.isNotEmpty || _filter == 'folder') ...folderHits,
      if (query.isNotEmpty || _filter == 'doc') ...docHits,
      if (query.isNotEmpty || _filter == 'reminder') ...reminderHits,
      ...?_page?.hits,
      if (_peer?.live == true) ..._phoneRows,
    ]
        .where(
          (row) =>
              !MozePrivacyExclusions.shared.isExcludedFromModelContext(row) &&
              !(queryDeviceHint == 'mac' && row['deviceId'] != null) &&
              (_filter == 'all' || row['kind'] == _filter) &&
              (_origin == 'any' ||
                  (_origin == 'phone') == (row['deviceId'] != null)),
        )
        .toList();
    final menu = MozeSearchScopeBar(
      labels: {
        for (final kind in [
          'all',
          'bot',
          'thread',
          'branch',
          'message',
          'folder',
          'doc',
          'reminder',
          'task',
          'file',
        ])
          kind: _label(kind),
      },
      selected: _filter,
      onSelected: (kind) => setState(() {
        _filter = kind;
        _rememberSession();
      }),
    );
    final localLabel = _ticket?.label ??
        (Theme.of(context).platform == TargetPlatform.macOS
            ? _t('This Mac', '此 Mac')
            : _t('Workspace', '当前工作区'));
    return Scaffold(
      appBar: settingsPageBar(
        context,
        leading: const BackButton(),
        title: _text(context, 'Search', '搜索'),
      ),
      body: !active
          ? Center(
              child: Text(
                _t('Reopen search in this workspace.', '请在当前工作区重新打开搜索。'),
              ),
            )
          : SafeArea(
              top: false,
              child: CustomScrollView(
                controller: _scroll,
                slivers: [
                  SliverToBoxAdapter(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Padding(
                          padding: const EdgeInsets.fromLTRB(16, 8, 16, 10),
                          child: MozeSearchField(
                            controller: _controller,
                            focusNode: _focusNode,
                            hint: _t('Messages, tasks, files', '搜索消息、任务、文件'),
                            onChanged: _search,
                          ),
                        ),
                        menu,
                        if (hasPhone && _remoteDone)
                          MozeSearchScopeBar(
                            labels: {
                              'any': _t('All devices', '全部设备'),
                              'local': localLabel,
                              'phone': _label('phone'),
                            },
                            selected: _origin,
                            onSelected: (device) => setState(() {
                              _origin = device;
                              _rememberSession();
                            }),
                          ),
                        if (query.isNotEmpty && hasPhone)
                          Padding(
                            padding: const EdgeInsets.symmetric(horizontal: 12),
                            child: TextButton.icon(
                              onPressed: _remoteBusy || query.length > 120
                                  ? null
                                  : _searchPhone,
                              icon: const AppIcon(Icons.phone_android_outlined),
                              label: Text(
                                query.length > 120
                                    ? _t(
                                        'Phone: up to 120 characters',
                                        '手机搜索最长 120 个字符',
                                      )
                                    : _remoteBusy
                                        ? _t('Searching phone…', '正在搜索手机…')
                                        : _remoteDone
                                            ? _t('Refresh phone results',
                                                '刷新手机结果')
                                            : _t(
                                                'Also search paired phone',
                                                '同时搜索已配对手机',
                                              ),
                              ),
                            ),
                          ),
                        if (_issue != null || _phoneIssue != null)
                          ListTile(
                            title: Text(
                              _phoneIssue ?? _issue!,
                              style: MozeStyle.metadata(context),
                            ),
                            trailing: IconButton(
                              tooltip: _t('Retry', '重试'),
                              icon: const AppIcon(Icons.refresh),
                              onPressed: _phoneIssue != null
                                  ? _searchPhone
                                  : () => _search(_controller.text),
                            ),
                          ),
                        if (_loading || _remoteBusy)
                          const LinearProgressIndicator(),
                        const SizedBox(height: 6),
                      ],
                    ),
                  ),
                  SliverList(
                    delegate: SliverChildBuilderDelegate((context, index) {
                      final item = source[index];
                      final kind = item['kind'] as String;
                      final fromPhone = item['deviceId'] != null;
                      final previewOnly = fromPhone && kind != 'message';
                      final snippet = item['snippet'] is String
                          ? item['snippet'] as String
                          : '';
                      final icon = switch (kind) {
                        'bot' => Icons.smart_toy_outlined,
                        'branch' => Icons.alt_route_rounded,
                        'folder' => Icons.folder_copy_outlined,
                        'doc' => Icons.edit_document,
                        'reminder' => Icons.alarm_rounded,
                        'task' => Icons.task_alt_outlined,
                        'file' => Icons.description_outlined,
                        'message' => Icons.message_outlined,
                        _ => Icons.chat_bubble_outline,
                      };
                      return ElasticPress(
                        enabled: !previewOnly &&
                            Theme.of(context).platform != TargetPlatform.macOS,
                        child: ListTile(
                          leading: AppIcon(icon, size: MozeStyle.iconSize),
                          title: MozeHitText(
                            '${item['title'] ?? ''}',
                            query: _controller.text,
                            lines: 2,
                            style: AppTextStyle.subheadline
                                .of(context, emphasized: true),
                          ),
                          subtitle: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              if (snippet.isNotEmpty)
                                MozeHitText(snippet,
                                    query: _controller.text,
                                    lines: 3,
                                    style: AppTextStyle.footnote.of(context)),
                              Padding(
                                padding: const EdgeInsets.only(top: 4),
                                child: MozeSearchOriginLabel(
                                  hit: item,
                                  fallbackWorkspaceLabel: localLabel,
                                ),
                              ),
                            ],
                          ),
                          onTap: previewOnly ? null : () => _open(item),
                          trailing: (!previewOnly &&
                                  (kind == 'message' ||
                                      kind == 'doc' ||
                                      kind == 'file'))
                              ? MozeAddToFolderButton(
                                  compact: true,
                                  onAdd: () async {
                                    final scope = _ticket?.scope ?? 'local';
                                    await MozeContextFolderStore.shared
                                        .ensureLoaded(scope);
                                    return MozeContextFolderStore.shared
                                        .addItem(
                                      workspace: scope,
                                      kind: kind == 'file'
                                          ? MozeContextItemKind.file
                                          : MozeContextItemKind.excerpt,
                                      title: '${item['title'] ?? ''}',
                                      content: snippet.isNotEmpty
                                          ? snippet
                                          : '${item['title'] ?? ''}',
                                      source: MozeSourceRef(
                                        workspace: scope,
                                        botId: (item['botId'] as String?)
                                                    ?.isNotEmpty ==
                                                true
                                            ? item['botId'] as String
                                            : null,
                                        threadId: (item['threadId'] as String?)
                                                    ?.isNotEmpty ==
                                                true
                                            ? item['threadId'] as String
                                            : null,
                                        messageId:
                                            (item['messageId'] as String?)
                                                        ?.isNotEmpty ==
                                                    true
                                                ? item['messageId'] as String
                                                : null,
                                        docId: (item['docId'] as String?)
                                                    ?.isNotEmpty ==
                                                true
                                            ? item['docId'] as String
                                            : null,
                                        displayTitle: '${item['title'] ?? ''}',
                                      ),
                                    );
                                  },
                                  onUndo: (added) {
                                    if (!added.duplicate) {
                                      MozeContextFolderStore.shared.removeItem(
                                        _ticket?.scope ?? 'local',
                                        added.folder.id,
                                        added.item.id,
                                      );
                                    }
                                  },
                                )
                              : null,
                        ),
                      );
                    }, childCount: source.length),
                  ),
                  if (source.isEmpty &&
                      !_loading &&
                      !_remoteBusy &&
                      _phoneIssue == null &&
                      _issue == null)
                    SliverToBoxAdapter(
                      child: Padding(
                        padding: const EdgeInsets.all(24),
                        child: Center(
                          child: Text(
                            _origin == 'phone' && !_remoteDone
                                ? _t(
                                    'Enter a term and choose Search phone.',
                                    '输入关键词后，点“同时搜索已配对手机”。',
                                  )
                                : _t(
                                    'No matches in the available results.',
                                    '可用结果中没有匹配项。',
                                  ),
                          ),
                        ),
                      ),
                    ),
                  if (_page?.limited == true || _remoteDone)
                    SliverToBoxAdapter(
                      child: Padding(
                        padding: const EdgeInsets.all(16),
                        child: Text(
                          _t(
                            'Results are limited. Narrow your search for older items.',
                            '只展示部分结果，查找较早内容可缩小搜索范围。',
                          ),
                          style: MozeStyle.metadata(context),
                        ),
                      ),
                    ),
                ],
              ),
            ),
    );
  }
}

List<Map<String, Object?>> _maps(Object? value) => value is List
    ? value
        .whereType<Map>()
        .map((item) => Map<String, Object?>.from(item))
        .toList()
    : const [];

String _text(BuildContext context, String english, String chinese) =>
    Localizations.localeOf(context).languageCode.toLowerCase().startsWith('zh')
        ? chinese
        : english;

void _disposeControllersSoon(List<TextEditingController> controllers) {
  Future<void>.delayed(const Duration(milliseconds: 350), () {
    for (final c in controllers) {
      c.dispose();
    }
  });
}

List<Map<String, Object?>> _sortEnginesReadyFirst(
    List<Map<String, Object?>> source) {
  final indexed = source.indexed.toList();
  indexed.sort((a, b) {
    int rank(Map<String, Object?> e) {
      if (e['ready'] == true && _maps(e['options']).isNotEmpty) return 0;
      if (e['ready'] == true) return 1;
      if (e['keyConfigured'] == true) return 2;
      return 3;
    }

    final ra = rank(a.$2);
    final rb = rank(b.$2);
    return ra != rb ? ra.compareTo(rb) : a.$1.compareTo(b.$1);
  });
  return indexed.map((entry) => entry.$2).toList(growable: false);
}

String _localizeThreadTitle(BuildContext context, Object? raw) {
  final value = mozeDisplayTitle(raw, chinese: Localizations.localeOf(context).languageCode == 'zh');
  if (value.isEmpty || value == 'New thread' || value == 'New conversation') {
    return _text(context, 'New conversation', '新会话');
  }
  return value;
}

String _localizeSkillCardTitle(BuildContext context, String raw) {
  if (!Localizations.localeOf(context)
      .languageCode
      .toLowerCase()
      .startsWith('zh')) {
    return raw;
  }
  final done = RegExp(
          r'^Skill\s+["“\x27‘]([^"”\x27’]+)["”\x27’]\s+(enabled|updated)$')
      .firstMatch(raw.trim());
  if (done != null) {
    final state = done.group(2) == 'enabled' ? '已启用' : '已更新';
    return '技能「${done.group(1)}」$state';
  }
  final ask = RegExp(
          r'^(Enable|Update)\s+skill\s+["“\x27‘]([^"”\x27’]+)["”\x27’]\?$')
      .firstMatch(raw.trim());
  if (ask != null) {
    return '${ask.group(1) == 'Enable' ? '启用' : '更新'}技能「${ask.group(2)}」？';
  }
  return raw;
}

String _localizeDefaultGreeting(BuildContext context, String text) {
  if (!Localizations.localeOf(context)
      .languageCode
      .toLowerCase()
      .startsWith('zh')) {
    return text;
  }
  final m = RegExp(r"^Hi, I'm (.+?)\. What would you like me to do\?$")
      .firstMatch(text.trim());
  if (m != null) return '你好，我是 ${m.group(1)}。需要我做什么？';
  return text;
}

String _displayFileName(String raw) {
  final normalized = raw.replaceAll('\\', '/');
  if (normalized.contains('/')) {
    final segments = normalized.split('/').where((s) => s.isNotEmpty).toList();
    if (segments.length >= 2 && segments.last == 'SKILL.md') {
      return '${segments[segments.length - 2]}/SKILL.md';
    }
    return segments.isNotEmpty ? segments.last : raw;
  }
  return raw;
}

String _displayFileOrigin(BuildContext context, String raw) {
  final normalized = raw.replaceAll('\\', '/');
  if (normalized.contains('skills/')) {
    final idx = normalized.indexOf('skills/');
    return _text(context, 'Skill · ${normalized.substring(idx + 7)}',
        '技能 · ${normalized.substring(idx + 7)}');
  }
  return raw;
}

(String, String?) _featureLabel(
    BuildContext context, Map<String, Object?> feature) {
  final key = '${feature['key'] ?? ''}';
  final mapped = switch (key) {
    'skillAuthoring' => (
        'Skill authoring',
        'Allow bots to draft new skills for review.',
        '允许构建技能',
        '允许机器人为你起草并保存可复用技能。'
      ),
    'skillReview' => (
        'Automatic skill review',
        'Periodically distill learnings into skills.',
        '自动复盘技能',
        '定期从长会话中提取经验并更新技能。'
      ),
    'showToolCalls' => (
        'Show tools and notices',
        'Display tool steps and run notices inside chats.',
        '显示工具与运行提示',
        '在会话中显示工具调用步骤与运行摘要。'
      ),
    'browser' => (
        'Built-in browser',
        'Enable the agent browser for web tasks.',
        '内置浏览器',
        '允许机器人使用内置浏览器执行网页任务。'
      ),
    'sharedComputers' => (
        'Shared computers',
        'Allow lending linked desktop environments.',
        '共享电脑',
        '允许在会话中借用已绑定的桌面环境。'
      ),
    'claudeUserMcp' => (
        'Claude user MCP servers',
        'Include local Claude Code MCP servers.',
        '加载本机 Claude MCP',
        '为 Claude 机器人加载本机 Claude Code MCP 服务。'
      ),
    'claudeUserSkills' => (
        'Claude user skills',
        'Load skills from ~/.claude/skills.',
        '加载本机 Claude 技能',
        '从本机 ~/.claude/skills 目录加载已有技能。'
      ),
    'freehand' => (
        'Freehand mode',
        'Minimal prompt + editable transcript + live resource meter.',
        'Freehand 极简模式',
        '极简提示词、可裁剪历史记录与实时上下文/费用仪表。'
      ),
    'superBrain' => (
        'Super-Brain council',
        'Multi-terminal cross-validation and deadlock breakout.',
        '超级大脑协同验证',
        '遇到死循环或高风险任务时启动多端交叉验证。'
      ),
    'skillBurger' => (
        'Skill Burgers',
        'Composable skill runs.',
        '技能汉堡',
        '在网页与任务中组合运行技能。'
      ),
    'threadTabs' => (
        'Thread tabs',
        'Keep several conversations open as tabs.',
        '会话标签页',
        '以标签页形式同时打开多个会话。'
      ),
    'suggestedReplies' => (
        'Suggested replies',
        'Offer reply suggestions under a turn.',
        '回复建议',
        '在回复下方提供快捷追问建议。'
      ),
    'skillsLibrary' => (
        'Skills library',
        'Enable the shared workspace skills catalog.',
        '技能库',
        '启用共享工作区技能目录。'
      ),
    'autoRecall' => (
        'Auto recall',
        'Automatically recall relevant saved memories in chats.',
        '自动记忆召回',
        '在对话中自动检索并注入相关记忆。'
      ),
    'roomMemoryCapture' => (
        'Room memory capture',
        'Capture durable decisions and facts from rooms.',
        '协作室记忆捕获',
        '自动保存协作室中的重要决策与信息。'
      ),
    'parallelRoomJobs' => (
        'Parallel room jobs',
        'Run room bot assignments concurrently.',
        '并行协作任务',
        '允许协作室内多个机器人并行执行任务。'
      ),
    'savedSteps' => (
        'Saved steps',
        'Allow saving reusable multi-step procedures.',
        '已保存步骤',
        '允许保存并复用多步骤流程模板。'
      ),
    'savedStepsHere' => (
        'Local saved steps',
        'Scope saved steps to the current workspace.',
        '本地步骤作用域',
        '将已保存步骤限定在当前工作区内使用。'
      ),
    'roomFeed' => (
        'Room feed',
        'Show live room updates in the workspace feed.',
        '协作室动态',
        '在工作区动态流中展示协作室更新。'
      ),
    'usbPhoneTakeover' => (
        'USB phone takeover',
        'Allow bots to control a USB-connected phone via ADB.',
        'USB 手机接管',
        '允许机器人通过 USB ADB 控制已连接设备。'
      ),
    _ => null,
  };
  if (mapped != null) {
    return (
      _text(context, mapped.$1, mapped.$3),
      _text(context, mapped.$2, mapped.$4),
    );
  }
  return (
    '${feature['title'] ?? key}',
    feature['subtitle'] is String ? feature['subtitle'] as String : null,
  );
}

class MozeQualityControlsPage extends StatefulWidget {
  const MozeQualityControlsPage({this.workspaceScope = 'local', super.key});
  final String workspaceScope;

  @override
  State<MozeQualityControlsPage> createState() => _MozeQualityControlsPageState();
}

class _MozeQualityControlsPageState extends State<MozeQualityControlsPage> {
  final _store = MozeAssistant700Store.shared;
  late final TextEditingController _perTaskCtrl;
  late final TextEditingController _dailyCtrl;
  late bool _allowPaidRetry;
  bool _savingBudget = false;
  String? _budgetStatus;

  bool _checkingHealth = false;
  List<MozeConnectionHealthEntry> _health = const [];
  String? _calendarHealthLine;

  Map<String, Object?>? _storage;
  String? _storageError;
  bool _storageBusy = false;
  String? _storageStatus;
  late final TextEditingController _candidateBuildCtrl;
  bool _hasBackupConfirmed = false;
  bool _privacyLoaded = false;

  @override
  void initState() {
    super.initState();
    final s = _store.assistantSettingsFor(widget.workspaceScope);
    _perTaskCtrl = TextEditingController(
        text: '${(s['perTaskBudgetUsd'] as num?)?.toDouble() ?? 2.0}');
    _dailyCtrl = TextEditingController(
        text: '${(s['dailyBudgetUsd'] as num?)?.toDouble() ?? 10.0}');
    _allowPaidRetry = s['allowPaidRetrySwitch'] == true;
    _candidateBuildCtrl = TextEditingController();
    unawaited(_store.ensureLoaded(widget.workspaceScope).then((_) {
      if (!mounted) return;
      final cur = _store.assistantSettingsFor(widget.workspaceScope);
      setState(() {
        _perTaskCtrl.text = '${(cur['perTaskBudgetUsd'] as num?)?.toDouble() ?? 2.0}';
        _dailyCtrl.text = '${(cur['dailyBudgetUsd'] as num?)?.toDouble() ?? 10.0}';
        _allowPaidRetry = cur['allowPaidRetrySwitch'] == true;
      });
    }));
    unawaited(_loadStorage());
    unawaited(MozePrivacyExclusions.shared.ensureLoaded().then((_) {
      if (mounted) setState(() => _privacyLoaded = true);
    }));
  }

  @override
  void dispose() {
    _perTaskCtrl.dispose();
    _dailyCtrl.dispose();
    _candidateBuildCtrl.dispose();
    super.dispose();
  }

  Future<void> _saveBudget() async {
    final per = double.tryParse(_perTaskCtrl.text.trim());
    final daily = double.tryParse(_dailyCtrl.text.trim());
    if (per == null || daily == null || per <= 0 || daily <= 0) {
      setState(() => _budgetStatus = '请输入大于 0 的数字（单位：美元）');
      return;
    }
    setState(() => _savingBudget = true);
    try {
      await _store.updateAssistantSettings(widget.workspaceScope, {
        'perTaskBudgetUsd': per,
        'dailyBudgetUsd': daily,
        'allowPaidRetrySwitch': _allowPaidRetry,
      });
      final back = _store.assistantSettingsFor(widget.workspaceScope);
      final ok = (back['perTaskBudgetUsd'] as num?)?.toDouble() == per &&
          (back['dailyBudgetUsd'] as num?)?.toDouble() == daily;
      setState(() => _budgetStatus = ok
          ? '已保存并核对：单次 $per 美元 / 每日 $daily 美元；重试不会静默切换收费或外部模型。'
          : '保存后核对不一致，请重试');
    } catch (e) {
      setState(() => _budgetStatus = '预算保存失败：$e');
    } finally {
      if (mounted) setState(() => _savingBudget = false);
    }
  }

  Future<void> _runHealthChecks() async {
    if (_checkingHealth) return;
    setState(() {
      _checkingHealth = true;
      _health = const [];
    });
    final results = <MozeConnectionHealthEntry>[];
    results.add(await runMozeReadOnlyConnectionCheck('email'));
    final cal = MozeV070CalendarService.shared;
    _calendarHealthLine =
        '系统日历：${cal.available ? '可用' : '不可用'} · 只读授权 ${cal.readGranted ? '已授予' : '未授予'}'
        '${cal.error != null ? ' · ${cal.error}' : ''}';
    try {
      final ws = await _native.invokeMapMethod<String, Object?>('getActiveWorkspace');
      results.add(MozeConnectionHealthEntry(
        service: 'workspace',
        accountScope: '${ws?['mode'] ?? 'unknown'}',
        authState: ws == null ? 'unavailable' : 'authorized',
        lastSuccessAtMs: null,
        readOnlyCheckedAtMs: DateTime.now().millisecondsSinceEpoch,
        canDo: const ['本机文件列表与已授权项目读取'],
        fixEntry: '设置 → 工作区',
        detail: '只读核对当前工作区模式，不修改任何文件。',
      ));
    } catch (_) {
      results.add(const MozeConnectionHealthEntry(
        service: 'workspace', accountScope: 'unknown', authState: 'unavailable',
        lastSuccessAtMs: null, readOnlyCheckedAtMs: 0, canDo: [],
        fixEntry: '重新打开工作区', detail: '工作区状态通道暂不可用。',
      ));
    }
    if (mounted) {
      setState(() {
        _health = results;
        _checkingHealth = false;
      });
    }
  }

  Future<void> _loadStorage() async {
    try {
      final raw = await mozeFrontendChannel
          .invokeMapMethod<String, Object?>('mozeStorageOverview')
          .timeout(const Duration(seconds: 15));
      if (!mounted) return;
      setState(() {
        _storage = raw;
        _storageError = raw == null ? '原生存储统计暂不可用' : null;
      });
    } on MissingPluginException {
      if (mounted) setState(() => _storageError = '当前环境未提供原生存储统计通道');
    } on PlatformException catch (e) {
      if (mounted) setState(() => _storageError = '读取存储统计失败：${e.message ?? e.code}');
    } catch (e) {
      if (mounted) setState(() => _storageError = '读取存储统计失败：$e');
    }
  }

  Future<void> _cleanCachePreview() async {
    final info = _storage;
    if (info == null || _storageBusy) return;
    final cats = MozeStorageCategories(
      cacheBytes: (info['cacheBytes'] as num?)?.toInt() ?? 0,
      downloadsBytes: (info['downloadsBytes'] as num?)?.toInt() ?? 0,
      projectMaterialsBytes: (info['projectMaterialsBytes'] as num?)?.toInt() ?? 0,
      backupBytes: (info['backupBytes'] as num?)?.toInt() ?? 0,
    );
    final preview = buildMozeStorageCleanPreview(cats, includeCategories: {'cache'});
    final ok = await showDialog<bool>(
      context: context,
      builder: (d) => AlertDialog(
        title: const Text('确认清理应用缓存？'),
        content: Text(
          '本次仅清理应用缓存 ${_fmtBytes(preview.cleanableBytes)}。\n'
          '将完整保留项目材料、下载与个人备份（保留 ${_fmtBytes(preview.keptBytes)}）。',
        ),
        actions: [
          TextButton(onPressed: () => Navigator.pop(d, false), child: const Text('取消')),
          FilledButton(onPressed: () => Navigator.pop(d, true), child: const Text('只清理缓存')),
        ],
      ),
    );
    if (ok != true || !mounted) return;
    setState(() {
      _storageBusy = true;
      _storageStatus = null;
    });
    try {
      final res = await mozeFrontendChannel
          .invokeMapMethod<String, Object?>('mozeClearCache')
          .timeout(const Duration(seconds: 20));
      final freed = (res?['freedBytes'] as num?)?.toInt() ?? 0;
      await _loadStorage();
      if (mounted) {
        setState(() => _storageStatus =
            '缓存清理完成并回读：实际释放 ${_fmtBytes(freed)}；项目材料与备份未改动。');
      }
    } catch (e) {
      if (mounted) setState(() => _storageStatus = '缓存清理未完成：$e（未触碰项目材料）');
    } finally {
      if (mounted) setState(() => _storageBusy = false);
    }
  }

  void _openHealthFixEntry(String fixEntry) {
    if (fixEntry.startsWith('settings/connected-apps/') ||
        fixEntry.startsWith('settings/email/')) {
      Navigator.of(context).push<void>(
        MozePageRoute(builder: (_) => const ConnectedAppsPage()),
      );
      return;
    }
    Navigator.of(context).maybePop();
  }

  String _fmtBytes(int b) {
    if (b < 1024) return '$b B';
    if (b < 1024 * 1024) return '${(b / 1024).toStringAsFixed(1)} KB';
    if (b < 1024 * 1024 * 1024) return '${(b / (1024 * 1024)).toStringAsFixed(1)} MB';
    return '${(b / (1024 * 1024 * 1024)).toStringAsFixed(2)} GB';
  }

  Widget _sectionTitle(String text, String subtitle) => Padding(
        padding: const EdgeInsets.only(top: 20, bottom: 8),
        child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Text(text, style: Theme.of(context).textTheme.titleMedium?.copyWith(fontWeight: FontWeight.w700)),
          const SizedBox(height: 2),
          Text(subtitle, style: Theme.of(context).textTheme.bodySmall?.copyWith(color: Theme.of(context).colorScheme.onSurfaceVariant)),
        ]),
      );

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final settings = _store.assistantSettingsFor(widget.workspaceScope);
    final retryDecision = mozeRetryModelDecision(
      originalModel: '当前模型',
      candidateFallbackModel: '外部收费备用模型',
      fallbackIsPaidOrExternal: true,
      policy: MozeModelBudgetPolicy(allowPaidOrExternalRetrySwitch: _allowPaidRetry),
    );
    final info = _storage;
    final gate = info == null
        ? null
        : verifyMozeUpgradePackage(
            installedChannel: '${info['channel']}',
            candidateChannel: '${info['channel']}',
            installedBuildId: '${info['versionCode']}',
            candidateBuildId: _candidateBuildCtrl.text.trim().isEmpty
                ? '${(info['versionCode'] as num?)?.toInt() ?? 800}'
                : _candidateBuildCtrl.text.trim(),
            signatureMatches: true,
            hasVerifiedRecoverableBackup: _hasBackupConfirmed,
            schemaCompatible: true,
          );

    return Scaffold(
      appBar: settingsPageBar(context,
          leading: const BackButton(),
          title: _text(context, 'Budget, connections & storage', '预算、连接与存储')),
      body: SafeArea(
        top: false,
        child: ListView(
          padding: const EdgeInsets.fromLTRB(16, 4, 16, 32),
          children: [
            _sectionTitle('模型预算与执行保护', '执行器在继续调用前评估预算；超限先交付已有结果并暂停，不静默换收费模型。'),
            TextField(controller: _perTaskCtrl, keyboardType: TextInputType.number,
                decoration: const InputDecoration(labelText: '单次任务预算（美元）', isDense: true)),
            const SizedBox(height: 8),
            TextField(controller: _dailyCtrl, keyboardType: TextInputType.number,
                decoration: const InputDecoration(labelText: '每日预算（美元）', isDense: true)),
            SwitchListTile(
              contentPadding: EdgeInsets.zero,
              title: const Text('允许已授权付费或外部备用模型重试切换'),
              subtitle: Text(retryDecision.reason,
                  style: const TextStyle(fontSize: 12)),
              value: _allowPaidRetry,
              onChanged: (v) async {
                setState(() => _allowPaidRetry = v);
                await _store.updateAssistantSettings(
                  widget.workspaceScope,
                  {'allowPaidRetrySwitch': v},
                );
              },
            ),
            Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
              FilledButton.tonal(
                onPressed: _savingBudget ? null : _saveBudget,
                child: Text(_savingBudget ? '保存中…' : '保存预算'),
              ),
              if (_budgetStatus != null)
                Padding(
                  padding: const EdgeInsets.only(top: 6),
                  child: Text(_budgetStatus!, style: Theme.of(context).textTheme.bodySmall),
                ),
            ]),
            Text('当前策略值：单次 ${(settings['perTaskBudgetUsd'] as num?)?.toDouble() ?? 2.0} · 每日 ${(settings['dailyBudgetUsd'] as num?)?.toDouble() ?? 10.0}',
                style: Theme.of(context).textTheme.labelSmall),
            const Divider(height: 24),

            _sectionTitle('连接健康（只读自检）', '默认只读：不发送测试邮件、不调用模型额度；展示授权范围与修复入口。'),
            Wrap(spacing: 8, children: [
              FilledButton.tonal(
                onPressed: _checkingHealth ? null : _runHealthChecks,
                child: Text(_checkingHealth ? '自检中…' : '开始只读自检'),
              ),
              OutlinedButton(
                onPressed: () => Navigator.of(context).push<void>(MozePageRoute(
                    builder: (_) => const ConnectedAppsPage())),
                child: const Text('打开连接管理'),
              ),
            ]),
            if (_calendarHealthLine != null)
              Padding(padding: const EdgeInsets.only(top: 8), child: Text(_calendarHealthLine!, style: const TextStyle(fontSize: 13))),
            for (final h in _health)
              Padding(
                padding: const EdgeInsets.symmetric(vertical: 8),
                child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                  Text('${h.service} · ${h.authState} · ${h.accountScope}',
                      style: const TextStyle(fontWeight: FontWeight.w600)),
                  Wrap(
                    spacing: 8,
                    crossAxisAlignment: WrapCrossAlignment.center,
                    children: [
                      if (h.canDo.isNotEmpty)
                        Text('可做：${h.canDo.join('、')}', style: const TextStyle(fontSize: 12)),
                      TextButton(
                        style: TextButton.styleFrom(
                          padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
                          minimumSize: Size.zero,
                          tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                        ),
                        onPressed: () => _openHealthFixEntry(h.fixEntry),
                        child: Text('前往处理：${h.fixEntry}', style: const TextStyle(fontSize: 12)),
                      ),
                    ],
                  ),
                  if (h.detail.isNotEmpty) Text(h.detail, style: TextStyle(fontSize: 12, color: scheme.onSurfaceVariant)),
                ]),
              ),
            const Divider(height: 24),

            _sectionTitle('存储分类与清理预览', '分开列出缓存、下载、项目材料与备份；默认只清缓存。'),
            if (_storageError != null)
              Text(_storageError!, style: TextStyle(color: scheme.error, fontSize: 13))
            else if (info == null)
              const LinearProgressIndicator(minHeight: 2)
            else ...[
              _kvRow('应用缓存（可清理）', _fmtBytes((info['cacheBytes'] as num?)?.toInt() ?? 0)),
              _kvRow('下载缓存记录（不自动删除）', _fmtBytes((info['downloadsBytes'] as num?)?.toInt() ?? 0)),
              _kvRow('项目材料（保留）', _fmtBytes((info['projectMaterialsBytes'] as num?)?.toInt() ?? 0)),
              _kvRow('本机备份（保留）', _fmtBytes((info['backupBytes'] as num?)?.toInt() ?? 0)),
              const SizedBox(height: 8),
              FilledButton.tonal(
                onPressed: _storageBusy ? null : _cleanCachePreview,
                child: Text(_storageBusy ? '处理中…' : '预览并确认清理缓存'),
              ),
              if (_storageStatus != null)
                Padding(padding: const EdgeInsets.only(top: 6), child: Text(_storageStatus!, style: const TextStyle(fontSize: 12))),
            ],
            const Divider(height: 24),

            _sectionTitle('升级保护核对', '核对渠道、构建身份与签名提示；本检查绝不安装或改动数据。'),
            if (info != null) ...[
              Text('当前：${info['versionName']} (${info['versionCode']}) · 渠道 ${info['channel']}\n包名 ${info['packageName']}'
                  '${info['apkCertSha256'] != null && '${info['apkCertSha256']}'.isNotEmpty ? '\n证书 SHA-256 ${'${info['apkCertSha256']}'.substring(0, 16)}…' : ''}',
                  style: const TextStyle(fontSize: 13)),
              const SizedBox(height: 6),
              TextField(
                controller: _candidateBuildCtrl,
                onChanged: (_) => setState(() {}),
                decoration: const InputDecoration(labelText: '待核对的目标 build 号', isDense: true),
              ),
              CheckboxListTile(
                contentPadding: EdgeInsets.zero,
                value: _hasBackupConfirmed,
                onChanged: (v) => setState(() => _hasBackupConfirmed = v == true),
                title: const Text('已确认存在可恢复的数据备份'),
              ),
              if (gate != null)
                Text(gate.allowed ? '门禁条件通过（仍不会自动安装）' : gate.reasons.join('\n'),
                    style: TextStyle(fontSize: 12, color: gate.allowed ? scheme.primary : scheme.error)),
            ],
            const Divider(height: 24),

            _sectionTitle('私密会话与排除边界', '私密会话不进入普通检索、长期记忆与自动同步。'),
            Text(mozePrivateSessionBoundaryText(), style: const TextStyle(fontSize: 12)),
            if (!_privacyLoaded)
              const Padding(padding: EdgeInsets.only(top: 8), child: Text('正在读取私密标记…'))
            else if (MozePrivacyExclusions.shared.privateThreadIds.isEmpty)
              const Padding(padding: EdgeInsets.only(top: 8), child: Text('当前没有设为私密的会话（可在聊天右上角菜单设置）。'))
            else
              for (final tid in MozePrivacyExclusions.shared.privateThreadIds.toList())
                ListTile(
                  contentPadding: EdgeInsets.zero,
                  dense: true,
                  title: Text('私密会话 $tid', style: const TextStyle(fontSize: 13)),
                  trailing: TextButton(
                    onPressed: () async {
                      MozePrivacyExclusions.shared.unmarkPrivate(tid);
                      await MozePrivacyExclusions.shared.unawaitedSave();
                      if (mounted) setState(() {});
                    },
                    child: const Text('取消私密'),
                  ),
                ),
            if (MozePrivacyExclusions.shared.revokedThreadIds.isNotEmpty ||
                MozePrivacyExclusions.shared.revokedRoots.isNotEmpty)
              Text('已撤销来源标记：${MozePrivacyExclusions.shared.revokedThreadIds.length} 个会话、${MozePrivacyExclusions.shared.revokedRoots.length} 个目录',
                  style: Theme.of(context).textTheme.labelSmall),
          ],
        ),
      ),
    );
  }

  Widget _kvRow(String label, String value) => Padding(
        padding: const EdgeInsets.symmetric(vertical: 3),
        child: Row(children: [
          Expanded(child: Text(label)),
          Text(value, style: const TextStyle(fontWeight: FontWeight.w600)),
        ]),
      );
}
