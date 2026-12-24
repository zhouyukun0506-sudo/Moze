part of 'main.dart';

/// The same catalog drives provider setup, app defaults, and scoped bot
/// defaults. A proposal is never promoted to a confirmed selection locally.
class AiSettingsPage extends StatefulWidget {
  const AiSettingsPage({this.initialProviderId, super.key});
  final String? initialProviderId;
  @override
  State<AiSettingsPage> createState() => _AiSettingsPageState();
}

enum _ModelFilter { all, ready, saved, recent, accounts, cli }

enum _ModelAction { import, export, local, cards, layout }

bool _cliProvider(ModelRow engine) =>
    engine['isCli'] == true ||
    [engine['cli'], engine['cliDefault']]
        .whereType<String>()
        .any((e) => e.trim().isNotEmpty);

String _providerSource(BuildContext context, ModelRow engine) {
  final fields = [
    if (_cliProvider(engine)) 'CLI',
    if (engine['keyLabel'] != null || engine['keyConfigured'] != null) 'API',
    if (engine['authenticated'] == true) _text(context, 'Signed in', '已登录'),
  ];
  return fields.isEmpty
      ? _aiProviderStatus(context, engine)
      : fields.join(' · ');
}

Future<String?> _modelWorkspace() async {
  final info = await MozeWorkspaceApi.getActiveWorkspace()
      .timeout(const Duration(seconds: 6));
  if (info?['mode'] == 'local') return 'local';
  final id = info?['id'];
  if (info?['mode'] == 'mac' &&
      id is String &&
      id.isNotEmpty &&
      info?['connected'] != false) {
    return 'mac:$id';
  }
  return null;
}

class _AiSettingsPageState extends State<AiSettingsPage> {
  final _search = TextEditingController();
  final _focus = FocusNode();
  final _scroll = ScrollController();
  var _filter = _ModelFilter.all;
  List<ModelRow> _engines = const [];
  List<MozeModelOffer> _offers = const [];
  MozeModelRef? _workspaceDefault, _botSelection, _pending;
  String? _scope, _botId, _botName, _thread;
  String? _frequency;
  bool _loading = true, _saving = false, _error = false, _writingShelf = false;
  bool _tracking = false, _choosing = false;
  var _generation = 0;
  List<String> _favorites = [], _recent = [];
  late String? _pendingProviderId = widget.initialProviderId;
  bool get _busy => _loading || _saving || _choosing;
  // Paired Android proxies /api/instances but not /api/config or /api/keys.
  // Companion cannot PATCH bot model settings either (host chat scope).
  bool get _local => _scope == 'local';
  String get _readOnly => _scope == null
      ? t('Workspace unavailable. Viewing only.', '工作区暂时不可用，仅可查看。')
      : t('Edit Mac settings on your Mac. Switch to the local workspace for phone settings.',
          '请在 Mac 上修改其配置。管理手机设置请切回本地工作区。');

  Future<bool> _confirmLocal() async {
    if (!_local || !mounted) return false;
    try {
      if (await _modelWorkspace() == 'local' && mounted) return true;
    } catch (e, st) {
          // Workspace lookup failed. Never infer local ownership from a timeout.
          mozeLog.warn('settings_ai_pages', 'caught exception in settings_ai_pages._modelWorkspace', e, st);
        }
    if (mounted) {
      _notice('Workspace changed. Refreshing the catalog.', '工作区已变化，正在刷新目录。');
      await _load();
    }
    return false;
  }

  MozeModelRef? get _current =>
      _botId == null ? _workspaceDefault : _botSelection;
  String get _target => _botName ?? t('Workspace default', '工作区默认');
  String t(String en, String zh) => _text(context, en, zh);

  @override
  void initState() {
    super.initState();
    unawaited(_load());
  }

  @override
  void dispose() {
    ++_generation;
    _search.dispose();
    _focus.dispose();
    _scroll.dispose();
    super.dispose();
  }

  void _notice(String en, String zh) {
    if (!mounted) return;
    ScaffoldMessenger.maybeOf(context)
      ?..hideCurrentSnackBar()
      ..showSnackBar(SnackBar(content: Text(t(en, zh))));
  }

  void _top() {
    if (_scroll.hasClients) _scroll.jumpTo(0);
  }

  MozeModelOffer? _lookup(MozeModelRef? model) => model == null
      ? null
      : _offers.where((v) => v.ref.key == model.key).firstOrNull;
  String _describe(MozeModelRef model) {
    final entry = _lookup(model);
    return [
      entry?.name ?? MozeProviderPreset.display(model.model),
      entry?.providerName ?? MozeProviderPreset.display(model.instanceId),
      if (model.depth.isNotEmpty) MozeProviderPreset.display(model.depth)
    ].join(' · ');
  }

  // Favorites and recents store only approved model IDs. Never persist
  // provider response objects, remote addresses, account labels or credentials.
  String? _shelfKey(String? scope) {
    if (scope == null) return null;
    final encoded = base64Url.encode(utf8.encode(scope)).replaceAll('=', '');
    return encoded.length <= 58 ? 'moze_model_shelf_v1_$encoded' : null;
  }

  Future<void> _readShelf(String? scope, int generation) async {
    final key = _shelfKey(scope);
    if (key == null) return;
    try {
      final data = await _native.invokeMapMethod<String, Object?>(
          'getWidgetState', {'key': key}).timeout(const Duration(seconds: 5));
      if (!mounted || generation != _generation || data == null) return;
      const allowed = {'schema', 'favorites', 'recent'};
      if (data.isNotEmpty &&
          (data['schema'] != 'moze.models.v1' ||
              !data.keys.every(allowed.contains))) {
        return;
      }
      List<String> list(String name, int max) {
        if (data.isEmpty) return [];
        final value = data[name];
        if (value is! List || value.length > max) throw const FormatException();
        final validated = <String>{};
        for (final key in value) {
          if (key is! String || key.length > 350) throw const FormatException();
          final ids = jsonDecode(key);
          if (ids is! List ||
              ids.length != 2 ||
              !ids.every(
                  (id) => id is String && MozeProviderPreset.portable(id))) {
            throw const FormatException();
          }
          validated.add(jsonEncode(ids));
        }
        return validated.toList();
      }

      final favorites = list('favorites', 120);
      final recent = list('recent', 20);
      setState(() {
        _favorites = favorites;
        _recent = recent;
        _tracking = true;
      });
    } catch (e, st) {
          /* Read-only catalogs remain usable. */
          mozeLog.warn('settings_ai_pages', 'caught exception in settings_ai_pages.setState', e, st);
        }
  }

  Future<void> _remember(MozeModelRef model, {bool star = false}) async {
    if (_writingShelf) return;
    final key = _shelfKey(_scope);
    if (key == null ||
        !_tracking ||
        !MozeProviderPreset.portable(model.model) ||
        !MozeProviderPreset.portable(model.instanceId)) {
      if (star) _notice('Favorites are unavailable here.', '此处暂时无法保存收藏。');
      return;
    }
    if (star && !_favorites.contains(model.key) && _favorites.length >= 120) {
      _notice('Remove a favorite before adding another.', '收藏已满，请先移除一项。');
      return;
    }
    final generation = _generation;
    final favorites = star
        ? [
            if (!_favorites.contains(model.key)) model.key,
            ..._favorites.where((e) => e != model.key)
          ]
        : _favorites;
    final recent = star
        ? _recent
        : [model.key, ..._recent.where((e) => e != model.key).take(19)];
    setState(() => _writingShelf = true);
    try {
      await _native.invokeMethod<void>('saveWidgetState', {
        'key': key,
        'state': {
          'schema': 'moze.models.v1',
          'favorites': favorites,
          'recent': recent
        },
      }).timeout(const Duration(seconds: 6));
      if (!mounted || generation != _generation) return;
      final result = await _native.invokeMapMethod<String, Object?>(
          'getWidgetState', {'key': key}).timeout(const Duration(seconds: 5));
      if (!mounted || generation != _generation) return;
      if (result?['schema'] != 'moze.models.v1' ||
          !listEquals(
              (result?['favorites'] as List?)?.cast<String>(), favorites) ||
          !listEquals((result?['recent'] as List?)?.cast<String>(), recent)) {
        throw const FormatException();
      }
      setState(() {
        _favorites = favorites;
        _recent = recent;
      });
    } catch (_) {
      if (star && mounted && generation == _generation) {
        _notice('Could not save favorites.', '收藏保存失败。');
      }
    } finally {
      if (mounted) setState(() => _writingShelf = false);
    }
  }

  Future<ModelRow> _catalog({bool fresh = false}) async {
    final raw = await _native.invokeMapMethod<String, Object?>('getAiSettings',
        {'refresh': fresh}).timeout(const Duration(seconds: 25));
    if (raw == null || raw['engines'] is! List || raw['enginesError'] != null) {
      throw const FormatException();
    }
    return raw;
  }

  Future<ModelRow> _readBot(String id) async {
    final bot = await _native.invokeMapMethod<String, Object?>(
        'getBotEditData', {'botId': id}).timeout(const Duration(seconds: 15));
    if (bot == null || bot['id'] != id) throw const FormatException();
    return bot;
  }

  String? _mainThread(ModelRow bot) {
    for (final candidate in [bot['mainThreadId'], bot['threadId']]) {
      if (candidate is String && candidate.isNotEmpty) return candidate;
    }
    return null;
  }

  void _applyCatalog(ModelRow data, String? scope) {
    _engines = _sortEnginesReadyFirst(_maps(data['engines']));
    _offers = MozeModelOffer.list(_engines);
    // Android getAiSettings projects the local config even when the active
    // catalog belongs to a paired Mac. Never attribute that choice to the Mac.
    _workspaceDefault =
        scope == 'local' ? MozeModelRef.from(data, appDefault: true) : null;
    _frequency = scope == 'local' ? data['iuiFrequency'] as String? : null;
  }

  Future<void> _load({bool fresh = false}) async {
    final generation = ++_generation;
    setState(() {
      _loading = true;
      _tracking = false;
    });
    try {
      final scope = await _modelWorkspace();
      final data = await _catalog(fresh: fresh);
      final id = scope == _scope ? _botId : null;
      final bot = id == null ? null : await _readBot(id);
      if (scope != await _modelWorkspace() ||
          (scope == 'local' &&
              _maps(data['engines']).any((e) => e['localSetup'] == false))) {
        throw const FormatException();
      }
      if (!mounted || generation != _generation) return;
      setState(() {
        if (scope != _scope) {
          _botId = null;
          _botName = null;
          _thread = null;
          _pending = null;
          _favorites = [];
          _recent = [];
          _tracking = false;
        }
        _scope = scope;
        _applyCatalog(data, scope);
        _botSelection = MozeModelRef.from(bot?['modelSelection']);
        if (bot != null) _thread = _mainThread(bot);
        if (_current == _pending) _pending = null;
        _error = false;
        _loading = false;
      });
      unawaited(_readShelf(scope, generation));
      final idToOpen = _pendingProviderId;
      _pendingProviderId = null;
      if (idToOpen != null) {
        final engine =
            _engines.where((e) => e['instanceId'] == idToOpen).firstOrNull;
        if (engine != null) {
          WidgetsBinding.instance.addPostFrameCallback((_) {
            if (mounted &&
                generation == _generation &&
                ModalRoute.of(context)?.isCurrent == true) {
              unawaited(_openProvider(engine));
            }
          });
        }
      }
    } catch (_) {
      if (mounted && generation == _generation) {
        setState(() {
          _loading = false;
          _error = true;
          _workspaceDefault = null;
          _botSelection = null;
          _tracking = false;
          _favorites = [];
          _recent = [];
          _pending = null;
          _scope = null;
          _botId = _botName = _thread = null;
          _offers = const [];
          _engines = const [];
        });
      }
    }
  }

  Future<void> _pickTarget() async {
    if (_busy || !_local || _error) return;
    final scope = _scope;
    setState(() => _choosing = true);
    try {
      if (!await _confirmLocal() || !mounted) return;
      final picked = await showDialog<ModelRow>(
          context: context,
          builder: (_) => _ModelTargetPicker(selectedId: _botId));
      if (!mounted || picked == null) return;
      final id = picked['id'] as String?;
      if (scope != await _modelWorkspace()) throw const FormatException();
      final bot = id == null ? null : await _readBot(id);
      if (!await _confirmLocal() || !mounted) return;
      setState(() {
        _botId = id;
        _botName =
            bot == null ? null : '${bot['name'] ?? picked['name'] ?? id}';
        _thread = bot == null ? null : _mainThread(bot);
        _botSelection = MozeModelRef.from(bot?['modelSelection']);
        _pending = null;
      });
      _top();
    } catch (_) {
      _notice('Could not verify this workspace or agent. Refresh to retry.',
          '无法核实当前工作区或智能体，请刷新。');
    } finally {
      if (mounted) setState(() => _choosing = false);
    }
  }

  Future<void> _save(MozeModelRef choice) async {
    if (_busy || _error || !_local) return;
    final id = _botId, scope = _scope, before = _current, thread = _thread;
    final oldOffer = _lookup(choice);
    if (oldOffer?.supports(choice) != true) return;
    setState(() {
      _saving = true;
      _pending = choice;
    });
    var sent = false;
    try {
      if (!await _confirmLocal()) return;
      final latest = await _catalog();
      final now = MozeModelOffer.list(_maps(latest['engines']))
          .where((e) => e.ref.key == choice.key)
          .firstOrNull;
      final bot = id == null ? null : await _readBot(id);
      final prior = bot != null
          ? MozeModelRef.from(bot['modelSelection'])
          : (scope == 'local'
              ? MozeModelRef.from(latest, appDefault: true)
              : null);
      if (now?.supports(choice) != true ||
          now?.provider['localSetup'] == false ||
          now?.provider['driverKind'] != oldOffer?.provider['driverKind'] ||
          before != prior ||
          (bot != null && (_mainThread(bot) != thread || thread == null)) ||
          scope != await _modelWorkspace()) {
        if (!mounted) return;
        _notice('The workspace or catalog changed. Check your selection again.',
            '工作区或模型目录已变化，请重新确认。');
        setState(() => _pending = null);
        await _load();
        return;
      }
      if (!mounted) return;
      if (ModalRoute.of(context)?.isCurrent != true) {
        setState(() => _pending = null);
        return;
      }
      sent = true;
      if (id == null) {
        final reply = await _native
            .invokeMethod<Object?>('saveDefaultModel', choice.toMap())
            .timeout(const Duration(seconds: 25));
        if (reply != null && reply != true) throw const FormatException();
      } else {
        final ok = await _native.invokeMethod<bool>('patchBotDetails', {
          'botId': id,
          'modelWorkspace': 'local',
          'fields': {
            'modelSelection': choice.toMap(),
            'threadId': thread,
            'keepThreadModels': true,
            'requireAvailableModel': true
          }
        }).timeout(const Duration(seconds: 25));
        if (ok != true) throw const FormatException();
      }
      if (!await _confirmLocal()) return;
      final checked = await _catalog();
      final read = id == null ? null : await _readBot(id);
      if (!await _confirmLocal() || !mounted) return;
      setState(() {
        _applyCatalog(checked, scope);
        _botSelection = MozeModelRef.from(read?['modelSelection']);
      });
      if (_current != choice || _lookup(choice)?.supports(choice) != true) {
        _notice('Submitted, but the workspace did not confirm this selection.',
            '已提交，工作区未确认该选择。');
        return;
      }
      setState(() => _pending = null);
      _notice('Model saved and verified', '已保存并核对模型配置');
      await _remember(choice);
    } catch (_) {
      if (!mounted) return;
      if (!sent) setState(() => _pending = null);
      _notice(
          sent
              ? 'Save unconfirmed. Refresh before retrying.'
              : 'Could not verify this model. Refresh to retry.',
          sent ? '保存结果未确认，请刷新核对。' : '无法核实模型，请刷新。');
    } finally {
      if (mounted) setState(() => _saving = false);
    }
  }

  Future<bool> _copyPreset(MozeModelRef ref) async {
    if (_busy || _error || !_local) return false;
    try {
      if (await _modelWorkspace() != 'local' || !mounted) return false;
      final text = MozeProviderPreset.export(_lookup(ref)!, ref);
      await Clipboard.setData(ClipboardData(text: text));
      return true;
    } catch (_) {
      // Do not report Clipboard exceptions or echo untrusted preset text.
      return false;
    }
  }

  Future<void> _review(MozeModelOffer entry, {MozeModelRef? imported}) async {
    if (_busy || _error || ModalRoute.of(context)?.isCurrent != true) return;
    final saved = _current?.key == entry.ref.key ? _current : null;
    final initial = imported ?? saved ?? entry.ref;
    var selected = initial;
    MozeModelRef? copied;
    var copyFailed = false, closed = false;
    void close(BuildContext dialog, [MozeModelRef? ref]) {
      if (closed || !dialog.mounted || ModalRoute.of(dialog)?.isCurrent != true)
        return;
      closed = true;
      Navigator.pop(dialog, ref);
    }

    final result = await showDialog<MozeModelRef>(
      context: context,
      builder: (dialogContext) => StatefulBuilder(
        builder: (ctx, update) {
          final modes = <({String title, MozeModelRef choice})>[
            for (final e in entry.variants.entries)
              (
                title: e.value,
                choice: MozeModelRef(entry.ref.instanceId, entry.ref.model,
                    variant: e.key)
              ),
            for (final e in entry.efforts.entries)
              (
                title: e.value,
                choice: MozeModelRef(entry.ref.instanceId, entry.ref.model,
                    effort: e.key)
              ),
          ];
          final valid = entry.supports(selected);
          return AlertDialog(
            scrollable: true,
            title: Row(children: [
              Expanded(child: Text(entry.name)),
              if (_local && valid)
                IconButton(
                  tooltip: t('Copy model preset', '复制模型预设'),
                  icon: AppIcon(
                      copied == selected ? Icons.check : Icons.copy_outlined),
                  onPressed: () async {
                    final ref = selected;
                    final ok = await _copyPreset(ref);
                    if (!ctx.mounted) return;
                    update(() {
                      copied = ok ? ref : null;
                      copyFailed = !ok;
                    });
                  },
                ),
            ]),
            content: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                      '${entry.providerName} · ${MozeProviderPreset.display(entry.ref.model)}'),
                  const SizedBox(height: 8),
                  if (_local)
                    Text(_botId == null
                        ? t('Default for new agents only', '仅用于新建智能体')
                        : t('Apply to: $_target', '应用于：$_target')),
                  Text(entry.contextWindow == null
                      ? t('Context size not reported', '未提供上下文长度')
                      : t('Context: ${entry.contextLabel} tokens',
                          '上下文：${entry.contextLabel} tokens')),
                  if (copyFailed)
                    Text(t('This preset cannot be exported.', '此预设无法导出。')),
                  if (_local && saved != null)
                    Text(t('Saved configuration · running model not reported',
                        '已保存的配置 · 运行中模型未回报')),
                  if (imported != null)
                    Text(t('Only this provider and model preset will change.',
                        '只应用此服务商和模型预设。')),
                  if (_botId != null)
                    Text(t('Conversation overrides stay in place.',
                        '保留单独设置过模型的会话。')),
                  if (!entry.ready || !_local || !valid)
                    Padding(
                        padding: const EdgeInsets.only(top: 10),
                        child: Text(
                            !_local
                                ? _readOnly
                                : !entry.ready
                                    ? t('Check provider availability and sign-in.',
                                        '请检查服务商状态与登录情况。')
                                    : t('This depth is no longer offered. Choose another.',
                                        '原推理档位已下架，请重新选择。'),
                            style: TextStyle(
                                color: Theme.of(context).colorScheme.error))),
                  if (modes.isNotEmpty || initial.depth.isNotEmpty) ...[
                    MozeSectionHeader(t('Reasoning', '推理档位')),
                    Wrap(spacing: 6, runSpacing: 4, children: [
                      for (final item in [
                        (
                          title: t('Provider default', '服务商默认'),
                          choice: entry.ref
                        ),
                        ...modes
                      ])
                        ChoiceChip(
                            label: Text(item.title),
                            selected: selected == item.choice,
                            onSelected: _local && entry.ready
                                ? (_) => update(() => selected = item.choice)
                                : null),
                    ]),
                  ],
                ]),
            actions: [
              TextButton(
                  onPressed: () => close(dialogContext),
                  child: Text(t('Cancel', '取消'))),
              FilledButton(
                  key: const ValueKey('model-apply'),
                  onPressed: !valid ||
                          !_local ||
                          (_botId != null && _thread == null) ||
                          (saved == selected &&
                              imported == null &&
                              _pending == null)
                      ? null
                      : () => close(dialogContext, selected),
                  child: Text(t('Apply', '应用'))),
            ],
          );
        },
      ),
    );
    if (mounted && result != null) await _save(result);
  }

  Future<void> _openProvider(ModelRow engine) async {
    if (_busy || _error) return;
    // Older Android hosts may omit getActiveWorkspace during bootstrap. Only
    // expose their explicitly local, non-credential CLI setup deep link.
    final bootstrap = _scope == null &&
        defaultTargetPlatform == TargetPlatform.android &&
        widget.initialProviderId == engine['instanceId'] &&
        engine['localSetup'] == true &&
        engine['keyLabel'] == null &&
        _cliProvider(engine);
    if (bootstrap) {
      if (await MozeWorkspaceApi.getActiveWorkspace() != null) return;
    } else if (engine['localSetup'] == false || !await _confirmLocal()) {
      return;
    }
    if (!mounted || ModalRoute.of(context)?.isCurrent != true) return;
    final target = await Navigator.of(context).push<String>(MozePageRoute(
        builder: (_) => _AiProviderPage(engine: engine, scope: _scope)));
    if (!mounted) return;
    await _load();
    if (!mounted || target == null || _error || !_local) return;
    final id = engine['instanceId'];
    if (target.isNotEmpty) {
      final entry = _offers
          .where((o) => o.ref.instanceId == id && o.ref.model == target)
          .firstOrNull;
      if (entry == null) {
        _notice('That model is no longer listed.', '此模型已从目录移除。');
        return;
      }
      await _review(entry);
    } else {
      setState(() {
        _filter = _ModelFilter.all;
        _search.text = MozeProviderPreset.display('${engine['name'] ?? id}');
      });
      _top();
    }
  }

  Future<void> _cards() async {
    final modes = {
      'always': t('Always', '总是显示'),
      'often': t('Often', '经常'),
      'auto': t('Auto', '自动'),
      'off': t('Off', '不显示')
    };
    final selected = await showDialog<String>(
        context: context,
        builder: (ctx) => SimpleDialog(
              title: Text(t('Intelligence UI', '智能卡片')),
              children: [
                for (final e in modes.entries)
                  _choiceRow(e.value, e.key == _frequency,
                      () => Navigator.pop(ctx, e.key)),
                const Divider(height: 16),
                SimpleDialogOption(
                  key: const ValueKey('iui-preview-examples'),
                  onPressed: () => Navigator.pop(ctx, '__preview__'),
                  child: Row(children: [
                    const AppIcon(Icons.visibility_outlined, size: 20),
                    const SizedBox(width: 12),
                    Expanded(child: Text(t('Preview examples', '查看示例'))),
                  ]),
                ),
              ],
            ));
    if (!mounted || selected == null || _busy) return;
    if (selected == '__preview__') {
      await showIuiExamplesSheet(context);
      return;
    }
    setState(() => _saving = true);
    try {
      if (_scope != 'local' || _scope != await _modelWorkspace()) {
        throw const FormatException();
      }
      if (!mounted) return;
      final ok = await _native.invokeMethod<bool>('saveIuiFrequency',
          {'value': selected}).timeout(const Duration(seconds: 25));
      if (ok != true) throw const FormatException();
      if (await _confirmLocal() && mounted)
        setState(() => _frequency = selected);
    } catch (_) {
      _notice('Could not save this setting.', '未能保存智能卡片设置。');
    } finally {
      if (mounted) setState(() => _saving = false);
    }
  }

  Future<void> _action(_ModelAction action) async {
    if (_busy) return;
    if (action != _ModelAction.layout && (_error || !await _confirmLocal())) {
      return;
    }
    if (!mounted || _busy) return;
    switch (action) {
      case _ModelAction.local:
        await Navigator.of(context).push<void>(
            MozePageRoute(builder: (_) => const LocalLlmPage()));
        if (mounted) await _load();
      case _ModelAction.cards:
        await _cards();
      case _ModelAction.layout:
        await Navigator.of(context).push<void>(MozePageRoute(
            builder: (_) => MozeLayoutEditorPage(pageId: 'models')));
        if (mounted) setState(() {});
      case _ModelAction.export:
        final ref = _current;
        if (ref != null && await _copyPreset(ref)) {
          _notice('Copied provider ID, model and reasoning preset only.',
              '已复制服务商、模型及推理预设，不含密钥。');
        } else {
          _notice('This preset cannot be exported.', '此预设无法导出。');
        }
      case _ModelAction.import:
        try {
          final input = await Clipboard.getData(Clipboard.kTextPlain);
          if (!mounted) return;
          final selected = MozeProviderPreset.parse(input?.text ?? '', _offers);
          await _review(_lookup(selected)!, imported: selected);
        } catch (_) {
          _notice('Preset invalid, unavailable or from a different provider.',
              '预设无效，或本机缺少对应的可用服务商与模型。');
        }
    }
  }

  Widget _header() {
    final saved = _current;
    final noReport = _botId == null
        ? t('No default reported', '工作区未回报默认模型')
        : t('No agent override reported', '未回报独立模型');
    final inactive =
        saved != null && !_error && _lookup(saved)?.supports(saved) != true;
    return Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
      SettingsGroup(child: MozeSettingRow(
          key: const ValueKey('model-target'),
          title: _local
              ? _target
              : (_scope == null
                  ? t('Read only', '仅查看')
                  : t('Mac catalog · read only', 'Mac 模型目录 · 仅查看')),
          subtitle: !_local
              ? _readOnly
              : (saved == null ? noReport : _describe(saved)),
          icon: _botId == null
              ? Icons.auto_awesome_outlined
              : Icons.person_outline,
          onTap: _busy || !_local || _error ? null : _pickTarget,
          trailing: _local ? const AppIcon(Icons.expand_more) : null)),
      if (_loading || _saving)
        const Padding(
          padding: EdgeInsets.only(top: MozeStyle.gap),
          child: LinearProgressIndicator(minHeight: 3, borderRadius: BorderRadius.all(Radius.circular(2)))),
      if (inactive)
        _warning(t(
            'Saved model or reasoning level unavailable. Choose a replacement.',
            '当前配置的模型或档位不可用，请重新选择。')),
      if (_pending case final proposal?)
        _warning(t('Awaiting confirmation: ${_describe(proposal)}',
            '待确认：${_describe(proposal)}')),
      if (_error)
        _warning(t(
            'Catalog unavailable. Refresh to reconnect.', '暂时无法读取模型目录，请刷新重连。')),
      const SizedBox(height: 8),
      MozeSearchField(
          key: const ValueKey('model-query'),
          controller: _search,
          focusNode: _focus,
          hint: t('Search models or providers', '搜索模型或服务商'),
          onChanged: (_) {
            setState(() {});
            _top();
          }),
      Padding(
          padding: const EdgeInsets.symmetric(vertical: 6),
          child: Wrap(children: [
            for (final item in <_ModelFilter, String>{
              _ModelFilter.all: t('All', '全部'),
              _ModelFilter.ready: t('Available', '可用'),
              _ModelFilter.saved: t('Favorites', '收藏'),
              _ModelFilter.recent: t('Recent', '最近选择'),
              _ModelFilter.accounts: t('Signed in', '已登录'),
              _ModelFilter.cli: 'CLI',
            }.entries)
              Padding(
                  padding: const EdgeInsets.only(right: 6),
                  child: ChoiceChip(
                      key: ValueKey('models-${item.key.name}'),
                      label: Text(item.value),
                      selected: _filter == item.key,
                      showCheckmark: false,
                      side: BorderSide.none,
                      shape: AppShape.full,
                      materialTapTargetSize: MaterialTapTargetSize.padded,
                      selectedColor: Theme.of(context).colorScheme.primaryContainer,
                      backgroundColor: Theme.of(context).colorScheme.surfaceContainerHigh,
                      onSelected: (_) {
                        setState(() => _filter = item.key);
                        _top();
                      })),
          ])),
    ]);
  }

  Widget _warning(String text) => Padding(
      padding: const EdgeInsets.symmetric(vertical: 4, horizontal: 12),
      child: Semantics(
          liveRegion: true,
          child: Text(text,
              style: Theme.of(context).textTheme.bodySmall?.copyWith(
                  color: MozeStyle.color(context, MozeTone.attention)))));

  bool _include(MozeModelOffer offer) {
    return switch (_filter) {
      _ModelFilter.all => true,
      _ModelFilter.ready => offer.ready,
      _ModelFilter.saved => _favorites.contains(offer.key),
      _ModelFilter.recent => _recent.contains(offer.key),
      _ModelFilter.accounts => offer.provider['authenticated'] == true,
      _ModelFilter.cli => _cliProvider(offer.provider),
    };
  }

  Widget _offer(MozeModelOffer offer) {
    final active = _current?.key == offer.key;
    final star = _favorites.contains(offer.key);
    final caption = [
      if (active) t('Saved', '当前配置'),
      if (!offer.ready) t('Unavailable', '不可用'),
      if (offer.contextWindow != null) '${offer.contextLabel} tokens',
      if (offer.variants.isNotEmpty || offer.efforts.isNotEmpty)
        t('Reasoning', '可调推理'),
      if (_filter == _ModelFilter.recent) offer.providerName,
    ].join(' · ');
    return Row(
        key: ValueKey('model-${offer.ref.instanceId}-${offer.ref.model}'),
        children: [
          // Align child model names with their provider rather than its icon.
          if (_filter != _ModelFilter.recent &&
              MediaQuery.sizeOf(context).width >= 360 &&
              MediaQuery.textScalerOf(context).scale(14) <= 18)
            SizedBox(
                width: MozeStyle.inset +
                    (Theme.of(context).platform == TargetPlatform.macOS
                        ? MozeStyle.iconSize
                        : 20)),
          Expanded(
              child: MozeSettingRow(
                  title: offer.name,
                  subtitle: caption.isEmpty ? null : caption,
                  selected: active,
                  showChevron: false,
                  onTap: _busy || _error
                      ? null
                      : () => unawaited(_review(offer)))),
          IconButton(
              tooltip:
                  star ? t('Remove favorite', '取消收藏') : t('Favorite', '收藏模型'),
              onPressed: _busy || _writingShelf || _error
                  ? null
                  : () => unawaited(_remember(offer.ref, star: true)),
              icon: AppIcon(star ? Icons.star : Icons.star_border,
                  size: 20,
                  color: star
                      ? Theme.of(context).colorScheme.primary
                      : Theme.of(context).colorScheme.onSurfaceVariant)),
        ]);
  }

  Widget _catalogView() {
    final query = _search.text.trim().toLowerCase();
    final terms = MozeModelOffer.terms(query);
    final visible =
        _offers.where((offer) => _include(offer) && offer.matchesTerms(terms));
    final rows = <Object>[];
    if (_filter == _ModelFilter.recent) {
      rows.addAll(visible.toList()
        ..sort((a, b) =>
            _recent.indexOf(a.key).compareTo(_recent.indexOf(b.key))));
    } else {
      final groups = <String, List<MozeModelOffer>>{};
      for (final offer in visible) {
        (groups[offer.ref.instanceId] ??= []).add(offer);
      }
      for (final e in _engines) {
        final matching = groups[e['instanceId']];
        final providerMatch = _filter == _ModelFilter.all &&
            (query.isEmpty ||
                '${e['name']} ${e['instanceId']} ${e['driverKind']}'
                    .toLowerCase()
                    .contains(query));
        if (matching != null || providerMatch) {
          rows.add(e);
          if (matching != null) rows.addAll(matching);
        }
      }
    }
    return ListView.builder(
        controller: _scroll,
        keyboardDismissBehavior: ScrollViewKeyboardDismissBehavior.onDrag,
        padding: EdgeInsets.fromLTRB(
            16, 4, 16, 24 + MediaQuery.paddingOf(context).bottom),
        itemCount: 1 + math.max(rows.length, 1),
        itemBuilder: (context, index) {
          if (index == 0) return _header();
          if (rows.isEmpty) {
            return Padding(
                padding: const EdgeInsets.symmetric(vertical: 20),
                child: Text(
                    _filter == _ModelFilter.saved && query.isEmpty
                        ? t('Star a model to find it here.', '点模型旁的星标即可收藏。')
                        : _filter == _ModelFilter.recent && query.isEmpty
                            ? t('Your confirmed choices appear here.',
                                '这里显示最近确认过的模型。')
                            : t('No matching models', '没有匹配的模型'),
                    textAlign: TextAlign.center));
          }
          final row = rows[index - 1];
          final last = index == rows.length || rows[index] is! MozeModelOffer;
          // Keep the list virtualized; only the first and last cells of a
          // provider group paint rounded outer corners.
          if (row is MozeModelOffer) {
            return SettingsGroup(
              first: index == 1,
              last: last,
              child: Column(children: [
                if (index > 1)
                  MozeStyle.divider(context,
                      indent: _filter == _ModelFilter.recent ? 12 : 44),
                _offer(row),
              ]),
            );
          }
          final provider = row as ModelRow;
          final source = _providerSource(context, provider);
          final status = _aiProviderStatus(context, provider);
          final ready = provider['ready'] == true && provider['authenticated'] != false;
          final canOpen = !_busy && !_error && _local && provider['localSetup'] != false;
          final compact = MediaQuery.sizeOf(context).width < 520 ||
              MediaQuery.textScalerOf(context).scale(14) > 18;
          return Padding(
            padding: EdgeInsets.only(top: index == 1 ? 0 : MozeStyle.inset),
            child: SettingsGroup(
              last: last,
              child: MozeSettingRow(
                    key: ValueKey('provider-${provider['instanceId']}'),
                    title: MozeProviderPreset.display(
                        '${provider['name'] ?? provider['instanceId']}'),
                    subtitle: compact
                        ? (source == status ? status : '$source · $status')
                        : (source == status ? null : source),
                    trailing: compact ? null : Row(mainAxisSize: MainAxisSize.min, children: [
                      Flexible(child: MozeStatusLabel(status,
                          icon: ready ? Icons.check_circle_outline : Icons.info_outline,
                          tone: ready ? MozeTone.active : MozeTone.attention)),
                      if (canOpen) ...[
                        const SizedBox(width: MozeStyle.gap),
                        const AppIcon(Icons.chevron_right, size: 18),
                      ],
                    ]),
                    onTap: !canOpen ? null : () => unawaited(_openProvider(provider)),
                    icon: _cliProvider(provider)
                        ? Icons.terminal
                        : Icons.dns_outlined),
            ),
          );
        });
  }

  void _find() {
    _top();
    if (_focus.context != null) {
      _focus.requestFocus();
      return;
    }
    // Reattach the lazy header before focusing an offscreen search field.
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted && _focus.context != null && _focus.canRequestFocus) {
        _focus.requestFocus();
      }
    });
    WidgetsBinding.instance.ensureVisualUpdate();
  }

  @override
  Widget build(BuildContext context) {
    return CallbackShortcuts(
        bindings: {
          const SingleActivator(LogicalKeyboardKey.keyF,
              meta: true, includeRepeats: false): _find,
          const SingleActivator(LogicalKeyboardKey.keyF,
              control: true, includeRepeats: false): _find,
        },
        child: Focus(
            autofocus: Theme.of(context).platform == TargetPlatform.macOS,
            skipTraversal: true,
            child: Scaffold(
              appBar: AppBar(
                  title: Text(t('Models and AI', '模型与 AI'),
                      maxLines: 1, overflow: TextOverflow.ellipsis),
                  actions: [
                    IconButton(
                        tooltip: t('Refresh', '刷新'),
                        onPressed:
                            _busy ? null : () => unawaited(_load(fresh: true)),
                        icon: _loading || _saving
                            ? const SizedBox.square(
                                dimension: 16,
                                child:
                                    CircularProgressIndicator(strokeWidth: 2))
                            : const AppIcon(Icons.refresh)),
                    PopupMenuButton<_ModelAction>(
                      key: const ValueKey('model-more'),
                      onSelected: (action) => unawaited(_action(action)),
                      itemBuilder: (_) => [
                        PopupMenuItem(
                            value: _ModelAction.local,
                            enabled: _local && !_error,
                            child: Text(t('Local models', '本地模型'))),
                        PopupMenuItem(
                            value: _ModelAction.cards,
                            enabled: _local && !_error,
                            child: Text(t('Intelligence UI', '智能卡片'))),
                        const PopupMenuDivider(),
                        PopupMenuItem(
                            value: _ModelAction.import,
                            enabled: !_error && _local,
                            child: Text(
                                t('Preview clipboard preset', '从剪贴板预览服务商预设'))),
                        PopupMenuItem(
                            value: _ModelAction.export,
                            enabled: !_error && _local && _current != null,
                            child: Text(t('Copy provider preset', '复制服务商预设'))),
                        const PopupMenuDivider(),
                        PopupMenuItem(
                            value: _ModelAction.layout,
                            child: Text(t('Edit this page', '编辑此页'))),
                      ],
                    ),
                  ]),
              body: SafeArea(
                  top: false,
                  bottom: false,
                  child: Align(
                      alignment: Alignment.topCenter,
                      child: ConstrainedBox(
                          constraints: const BoxConstraints(maxWidth: 840),
                          child: _loading && _engines.isEmpty
                              ? const Center(child: CircularProgressIndicator())
                              : !_mozeLayoutComponentVisible(
                                      'models', 'content')
                                  ? const SizedBox.shrink()
                                  : _catalogView()))),
            )));
  }
}

class _ModelTargetPicker extends StatefulWidget {
  const _ModelTargetPicker({required this.selectedId});
  final String? selectedId;
  @override
  State<_ModelTargetPicker> createState() => _ModelTargetPickerState();
}

class _ModelTargetPickerState extends State<_ModelTargetPicker> {
  late final Future<List<ModelRow>> _targets = _fetch();
  Future<List<ModelRow>> _fetch() async {
    final home = await _native
        .invokeMapMethod<String, Object?>('getHomeSnapshot')
        .timeout(const Duration(seconds: 15));
    if (home?['bots'] is! List) throw const FormatException();
    return [
      for (final b in _maps(home?['bots']))
        if (b['id'] is String &&
            RegExp(r'^[a-zA-Z0-9_-]{1,128}$').hasMatch(b['id'] as String))
          {'id': b['id'], 'name': b['name']}
    ];
  }

  @override
  Widget build(BuildContext context) => SimpleDialog(
          title: Text(_text(context, 'Apply settings to', '选择配置范围')),
          children: [
            _choiceRow(
                _text(context, 'Workspace default', '工作区默认'),
                widget.selectedId == null,
                () => Navigator.pop(context, <String, Object?>{})),
            FutureBuilder<List<ModelRow>>(
                future: _targets,
                builder: (context, snapshot) {
                  if (snapshot.hasError) {
                    return Padding(
                        padding: const EdgeInsets.all(16),
                        child: Text(_text(
                            context,
                            'Agents unavailable. Reopen to retry.',
                            '无法读取智能体，重新打开可重试。')));
                  }
                  if (!snapshot.hasData) {
                    return const Center(child: CircularProgressIndicator());
                  }
                  return Column(mainAxisSize: MainAxisSize.min, children: [
                    for (final bot in snapshot.data!)
                      _choiceRow(
                          '${bot['name'] ?? bot['id']}',
                          widget.selectedId == bot['id'],
                          () => Navigator.pop(context, bot)),
                  ]);
                }),
          ]);
}

// SimpleDialog measures intrinsic width. LayoutBuilder-based settings tiles
// cannot be laid out there; use the dialog's keyboard-accessible option.
Widget _choiceRow(String title, bool selected, VoidCallback onPressed) =>
    SimpleDialogOption(
      onPressed: onPressed,
      child: Semantics(
          selected: selected,
          child: Row(children: [
            Expanded(child: Text(title)),
            if (selected) const AppIcon(Icons.check),
          ])),
    );
String _aiProviderStatus(BuildContext context, Map<String, Object?> engine) {
  if (engine['authenticated'] == false) {
    return _text(context, 'Sign-in required', '需要登录');
  }
  if (engine['ready'] != true) return _text(context, 'Needs setup', '需要配置');
  return _text(context, 'Available', '可用');
}

class _AiProviderPage extends StatefulWidget {
  const _AiProviderPage({required this.engine, required this.scope});
  final String? scope;

  final Map<String, Object?> engine;

  @override
  State<_AiProviderPage> createState() => _AiProviderPageState();
}

class _AiProviderPageState extends State<_AiProviderPage> {
  late Map<String, Object?> _engine = widget.engine;
  bool _saving = false;
  Map<String, Object?>? _keyPool;
  String? _poolSection;
  bool _poolLoading = false, _providerMissing = false, _poolFailed = false;
  String t(String en, String zh) => _text(context, en, zh);

  @override
  void initState() {
    super.initState();
    unawaited(_loadKeyPool());
  }

  Future<bool> _checkScope() async {
    try {
      if (widget.scope == 'local' &&
          _engine['localSetup'] != false &&
          await _modelWorkspace() == 'local' &&
          mounted) {
        return true;
      }
    } catch (e, st) {
          /* Fail closed if the active workspace cannot be verified. */
          mozeLog.warn('settings_ai_pages', 'caught exception in settings_ai_pages._modelWorkspace', e, st);
        }
    if (mounted) {
      setState(() {
        _providerMissing = true;
        _keyPool = null;
        _poolSection = null;
      });
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(
          content: Text(_text(context,
              'Workspace changed. Reopen the provider.', '工作区已变化，请重新打开服务商。'))));
    }
    return false;
  }

  Future<void> _loadKeyPool() async {
    if (_engine['keyLabel'] == null || !await _checkScope()) return;
    if (mounted) setState(() => _poolLoading = true);
    try {
      final res = await _native.invokeMapMethod<String, Object?>(
        'getProviderKeyPool',
        {'instanceId': _engine['instanceId']},
      );
      if (!mounted || !await _checkScope()) return;
      setState(() {
        _poolFailed = false;
        _poolSection = res?['section'] as String?;
        _keyPool = res?['provider'] is Map
            ? Map<String, Object?>.from(res!['provider'] as Map)
            : null;
      });
    } catch (_) {
      if (mounted) {
        setState(() {
          _poolFailed = true;
          _poolSection = null;
          _keyPool = null;
        });
      }
    } finally {
      if (mounted) setState(() => _poolLoading = false);
    }
  }

  Future<void> _addPoolKey() async {
    final labelCtl = TextEditingController();
    final keyCtl = TextEditingController();
    final baseUrlCtl = TextEditingController();
    String? formError;
    var saving = false;
    Map<String, Object?>? added;
    final submitted = await showDialog<bool>(
      context: context,
      builder: (dialogContext) => StatefulBuilder(
        builder: (dialogContext, setDialogState) {
          Future<void> submit() async {
            if (saving) return;
            final labelIssue = MozeCredentialRules.keyLabel(labelCtl.text,
                optional: true);
            final keyIssue = MozeCredentialRules.apiKey(keyCtl.text);
            final urlIssue = MozeCredentialRules.serviceUrl(
              baseUrlCtl.text,
              optional: true,
              maxLength: MozeCredentialRules.maxPoolBaseUrlLength,
            );
            final issue = labelIssue ?? keyIssue ?? urlIssue;
            if (issue != null) {
              setDialogState(() => formError =
                  MozeCredentialRules.issueText(issue, t));
              return;
            }
            setDialogState(() {
              saving = true;
              formError = null;
            });
            if (!await _checkScope()) {
              if (dialogContext.mounted) {
                setDialogState(() {
                  saving = false;
                  formError = t('Workspace changed. Reopen the provider.',
                      '工作区已变化，请重新打开服务商。');
                });
              }
              return;
            }
            final labelText = labelCtl.text.trim();
            final key = keyCtl.text.trim();
            final baseUrl = baseUrlCtl.text.trim();
            try {
              final res = await _native.invokeMapMethod<String, Object?>(
                'addProviderKey',
                {
                  'instanceId': _engine['instanceId'],
                  if (_poolSection != null) 'section': _poolSection,
                  'label': labelText.isEmpty ? 'Backup key' : labelText,
                  'key': key,
                  if (baseUrl.isNotEmpty) 'baseUrl': baseUrl,
                  'activate': false,
                },
              );
              if (!mounted) return;
              if (!await _checkScope()) {
                if (dialogContext.mounted) {
                  setDialogState(() {
                    saving = false;
                    formError = t('Workspace changed. Reopen the provider.',
                        '工作区已变化，请重新打开服务商。');
                  });
                }
                return;
              }
              added = res;
              if (dialogContext.mounted) Navigator.pop(dialogContext, true);
            } catch (_) {
              if (dialogContext.mounted) {
                setDialogState(() {
                  saving = false;
                  formError = t(
                    'Could not add this key. Your entry was kept; check it and try again.',
                    '密钥添加失败，已保留输入，请检查后重试。',
                  );
                });
              }
            }
          }

          return AlertDialog(
            scrollable: true,
            title: Text(_text(dialogContext, 'Add backup API key', '添加备用 API 密钥')),
            content: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                TextField(
                  key: const ValueKey('pool-key-label'),
                  controller: labelCtl,
                  autofocus: true,
                  autocorrect: false,
                  enableSuggestions: false,
                  enableIMEPersonalizedLearning: false,
                  smartQuotesType: SmartQuotesType.disabled,
                  smartDashesType: SmartDashesType.disabled,
                  maxLength: MozeCredentialRules.maxKeyLabelLength,
                  decoration: InputDecoration(
                      labelText:
                          _text(dialogContext, 'Label', '备注名称（如 备用号 1）')),
                ),
                const SizedBox(height: 8),
                TextField(
                  key: const ValueKey('pool-key-value'),
                  controller: keyCtl,
                  obscureText: true,
                  autocorrect: false,
                  enableSuggestions: false,
                  enableIMEPersonalizedLearning: false,
                  smartQuotesType: SmartQuotesType.disabled,
                  smartDashesType: SmartDashesType.disabled,
                  autofillHints: const [],
                  keyboardType: TextInputType.visiblePassword,
                  textInputAction: TextInputAction.done,
                  maxLength: MozeCredentialRules.maxApiKeyLength,
                  decoration: InputDecoration(
                    labelText: _text(dialogContext, 'API key', 'API 密钥'),
                    errorText: formError,
                    errorMaxLines: 3,
                  ),
                ),
                const SizedBox(height: 8),
                TextField(
                  key: const ValueKey('pool-key-base-url'),
                  controller: baseUrlCtl,
                  autocorrect: false,
                  enableSuggestions: false,
                  enableIMEPersonalizedLearning: false,
                  smartQuotesType: SmartQuotesType.disabled,
                  smartDashesType: SmartDashesType.disabled,
                  autofillHints: const [],
                  keyboardType: TextInputType.url,
                  decoration: InputDecoration(
                      labelText: _text(dialogContext, 'Base URL (optional)',
                          '自定义接口地址（可选）')),
                ),
              ],
            ),
            actions: [
              TextButton(
                key: const ValueKey('pool-key-cancel'),
                onPressed: saving ? null : () => Navigator.pop(dialogContext),
                child: Text(_text(dialogContext, 'Cancel', '取消')),
              ),
              FilledButton(
                key: const ValueKey('pool-key-submit'),
                onPressed: saving ? null : () => unawaited(submit()),
                child: Text(_text(dialogContext, 'Add', '添加')),
              ),
            ],
          );
        },
      ),
    );
    _disposeControllersSoon([labelCtl, keyCtl, baseUrlCtl]);
    if (submitted != true || !mounted) return;
    setState(() => _saving = true);
    try {
      final provider = added?['provider'];
      if (provider is Map) {
        setState(() => _keyPool = Map<String, Object?>.from(provider));
      } else {
        await _loadKeyPool();
      }
      if (mounted) await _refreshProvider(fresh: true);
    } finally {
      if (mounted) setState(() => _saving = false);
    }
  }

  Future<void> _setPoolStrategy(String strategy) async {
    if (_saving || !await _checkScope() || _saving) return;
    setState(() => _saving = true);
    try {
      final res = await _native.invokeMapMethod<String, Object?>(
        'setProviderKeyStrategy',
        {
          'instanceId': _engine['instanceId'],
          if (_poolSection != null) 'section': _poolSection,
          'strategy': strategy,
        },
      );
      if (!mounted || !await _checkScope()) return;
      if (res?['provider'] is Map) {
        setState(() =>
            _keyPool = Map<String, Object?>.from(res!['provider'] as Map));
      }
    } on PlatformException {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(SnackBar(
            content: Text(
                _text(context, 'Could not save this strategy.', '保存策略失败。'))));
      }
    } finally {
      if (mounted) setState(() => _saving = false);
    }
  }

  Future<void> _poolKeyAction(String action, String keyId) async {
    if (_saving) return;
    if (action == 'delete') {
      final confirmed = await showDialog<bool>(
          context: context,
          builder: (ctx) => AlertDialog(
                scrollable: true,
                title: Text(_text(ctx, 'Delete this backup key?', '删除此备用密钥？')),
                actions: [
                  TextButton(
                      onPressed: () => Navigator.pop(ctx),
                      child: Text(_text(ctx, 'Cancel', '取消'))),
                  TextButton(
                      onPressed: () => Navigator.pop(ctx, true),
                      child: Text(_text(ctx, 'Delete', '删除'))),
                ],
              ));
      if (confirmed != true || !mounted) return;
    }
    if (!await _checkScope() || _saving) return;
    setState(() => _saving = true);
    try {
      final method = switch (action) {
        'activate' => 'updateProviderKey',
        'delete' => 'deleteProviderKey',
        'test' => 'testProviderKey',
        _ => '',
      };
      if (method.isEmpty) return;
      final res = await _native.invokeMapMethod<String, Object?>(method, {
        'instanceId': _engine['instanceId'],
        if (_poolSection != null) 'section': _poolSection,
        'id': keyId,
        if (action == 'activate') 'activate': true,
      });
      if (!mounted || !await _checkScope()) return;
      if (res?['provider'] is Map) {
        setState(() =>
            _keyPool = Map<String, Object?>.from(res!['provider'] as Map));
      } else {
        await _loadKeyPool();
      }
      if (!mounted) return;
      if (action == 'test') {
        final ok = res?['ok'] == true;
        ScaffoldMessenger.of(context).showSnackBar(SnackBar(
          content: Text(ok
              ? _text(context, 'Key check passed', '密钥校验通过')
              : _text(context, 'Key check failed', '密钥校验失败')),
        ));
      } else if (action == 'activate') {
        if (mounted) await _refreshProvider(fresh: true);
      }
    } on PlatformException {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text(_text(context, 'Operation failed.', '操作失败。'))),
        );
      }
    } finally {
      if (mounted) setState(() => _saving = false);
    }
  }

  Future<void> _editKey() async {
    final controller = TextEditingController();
    String? formError;
    var saving = false;
    final saved = await showDialog<bool>(
      context: context,
      builder: (dialogContext) => StatefulBuilder(
        builder: (dialogContext, setDialogState) {
          Future<void> submit() async {
            if (saving) return;
            final issue = MozeCredentialRules.apiKey(controller.text);
            if (issue != null) {
              setDialogState(() =>
                  formError = MozeCredentialRules.issueText(issue, t));
              return;
            }
            setDialogState(() {
              saving = true;
              formError = null;
            });
            final error = await _persistKey(controller.text.trim());
            if (!dialogContext.mounted) return;
            if (error == null) {
              Navigator.pop(dialogContext, true);
            } else {
              setDialogState(() {
                saving = false;
                formError = error;
              });
            }
          }

          return AlertDialog(
            scrollable: true,
            title: Text(_text(dialogContext, 'API key', 'API 密钥')),
            content: TextField(
              key: const ValueKey('provider-key-input'),
              controller: controller,
              autofocus: true,
              obscureText: true,
              autocorrect: false,
              enableSuggestions: false,
              enableIMEPersonalizedLearning: false,
              smartQuotesType: SmartQuotesType.disabled,
              smartDashesType: SmartDashesType.disabled,
              autofillHints: const [],
              keyboardType: TextInputType.visiblePassword,
              textInputAction: TextInputAction.done,
              maxLength: MozeCredentialRules.maxApiKeyLength,
              decoration: InputDecoration(
                labelText: '${_engine['keyLabel']}',
                errorText: formError,
                errorMaxLines: 3,
              ),
              onSubmitted: (_) => unawaited(submit()),
            ),
            actions: [
              TextButton(
                key: const ValueKey('provider-key-cancel'),
                onPressed:
                    saving ? null : () => Navigator.pop(dialogContext),
                child: Text(_text(dialogContext, 'Cancel', '取消')),
              ),
              FilledButton(
                key: const ValueKey('provider-key-save'),
                onPressed: saving ? null : () => unawaited(submit()),
                child: Text(_text(dialogContext, 'Save', '保存')),
              ),
            ],
          );
        },
      ),
    );
    _disposeControllersSoon([controller]);
    if (saved == true && mounted) {
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(
        content: Text(t('API key configured', 'API 密钥已配置')),
      ));
      await _loadKeyPool();
    }
  }

  Future<void> _removeKey() async {
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        scrollable: true,
        title:
            Text(_text(context, 'Remove the saved API key?', '移除已保存的 API 密钥？')),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context),
            child: Text(_text(context, 'Cancel', '取消')),
          ),
          TextButton(
            key: const ValueKey('provider-key-remove-confirm'),
            onPressed: () => Navigator.pop(context, true),
            child: Text(_text(context, 'Remove', '移除')),
          ),
        ],
      ),
    );
    if (confirmed != true || !mounted) return;
    setState(() => _saving = true);
    try {
      final error = await _persistKey(null);
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(
        content: Text(error ?? t('API key removed', 'API 密钥已移除')),
      ));
    } finally {
      if (mounted) setState(() => _saving = false);
    }
  }

  Future<ModelRow?> _readProvider({required bool fresh}) async {
    final updated = await _native.invokeMapMethod<String, Object?>(
        'getAiSettings',
        {'refresh': fresh}).timeout(const Duration(seconds: 25));
    if (!mounted || !await _checkScope()) return null;
    if (updated?['enginesError'] != null || updated?['engines'] is! List) {
      throw const FormatException();
    }
    final provider = _maps(updated?['engines'])
        .where((entry) =>
            entry['instanceId'] == _engine['instanceId'] &&
            entry['driverKind'] == _engine['driverKind'] &&
            entry['localSetup'] != false)
        .firstOrNull;
    setState(() {
      _providerMissing = provider == null;
      if (provider != null) _engine = provider;
    });
    return provider;
  }

  Future<void> _refreshProvider({bool fresh = true}) async {
    if (!await _checkScope()) return;
    setState(() => _saving = true);
    try {
      final provider = await _readProvider(fresh: fresh);
      if (provider != null && mounted) await _loadKeyPool();
    } catch (_) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(SnackBar(
            content: Text(t('Could not refresh the provider.', '无法刷新服务商。'))));
      }
    } finally {
      if (mounted) setState(() => _saving = false);
    }
  }

  /// Saves or clears one provider key. Returns a localized failure message
  /// without echoing the key, or null when the provider state was confirmed.
  Future<String?> _persistKey(String? key) async {
    if (!await _checkScope()) {
      return t('Workspace changed. Reopen the provider.', '工作区已变化，请重新打开服务商。');
    }
    setState(() => _saving = true);
    try {
      await _native.invokeMethod<void>(
        key == null ? 'clearAiProviderKey' : 'saveAiProviderKey',
        {'instanceId': _engine['instanceId'], if (key != null) 'value': key},
      ).timeout(const Duration(seconds: 25));
      if (!await _checkScope()) {
        return t('Workspace changed. Reopen the provider.', '工作区已变化，请重新打开服务商。');
      }
      // Never claim success from a local toggle or echo a key for comparison.
      var confirmed = false;
      for (var attempt = 0; attempt < 3; attempt++) {
        if (attempt > 0) {
          await Future<void>.delayed(const Duration(milliseconds: 800));
        }
        if (!mounted) {
          return t('Key update unconfirmed. Refresh to check.',
              '密钥更新未确认，请刷新核对。');
        }
        try {
          final matched = await _readProvider(fresh: attempt == 0);
          if (!mounted || matched == null) {
            return t('Key update unconfirmed. Refresh to check.',
                '密钥更新未确认，请刷新核对。');
          }
          confirmed = matched['keyConfigured'] == (key != null);
          if (confirmed && (key == null || _maps(matched['options']).isNotEmpty)) {
            break;
          }
        } catch (e, st) {
          // Keep retrying a short confirmation window; never surface raw errors.
          mozeLog.warn('settings_ai_pages', 'caught exception in settings_ai_pages._maps', e, st);
        }
      }
      if (!mounted) return null;
      if (!confirmed) {
        return t('Key update unconfirmed. Refresh to check.',
            '密钥更新未确认，请刷新核对。');
      }
      return null;
    } on PlatformException {
      return t('Key update failed. Your entry was kept.',
          '密钥保存失败，已保留输入。');
    } catch (_) {
      return t('Key update failed. Your entry was kept.',
          '密钥保存失败，已保留输入。');
    } finally {
      if (mounted) setState(() => _saving = false);
    }
  }

  Future<void> _openAdvancedSetup() async {
    // A local CLI setup route is available even during workspace bootstrap.
    // This only pushes the form; it does not submit credentials or a command.
    final localSetup = defaultTargetPlatform == TargetPlatform.android &&
        widget.scope == null &&
        _engine['localSetup'] == true;
    if (localSetup) {
      if (await MozeWorkspaceApi.getActiveWorkspace() != null) return;
    } else if (!await _checkScope()) {
      return;
    }
    if (!mounted) return;
    if (defaultTargetPlatform == TargetPlatform.android) {
      await Navigator.of(context).push<void>(
          MozePageRoute(builder: (_) => EngineSetupPage(engine: _engine)));
      if (mounted && !localSetup) await _refreshProvider();
      return;
    }
    try {
      await _native.invokeMethod<void>('openAiProviderSetup', {
        'instanceId': _engine['instanceId'],
      });
    } on PlatformException {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(
        content: Text(_text(context, 'Could not open setup', '无法打开配置页')),
      ));
    }
  }

  @override
  Widget build(BuildContext context) {
    final options = _maps(_engine['options']);
    // Keep the legacy shortcut only when it is actually in this catalog.
    // Tapping it still opens the review flow and rechecks the latest model.
    final goFlash = options
        .where((option) => option['id'] == 'opencode-go/deepseek-v4.1-flash')
        .firstOrNull;
    final configured = _engine['keyConfigured'] == true;
    final needsAdvancedSetup = _engine['ready'] != true ||
        (defaultTargetPlatform == TargetPlatform.android &&
            (_engine['cliDefault'] != null ||
                _engine['driverKind'] == 'piAgent')) ||
        _engine['hasAuth'] == true &&
            (_engine['authenticated'] == false ||
                _engine['canSignOut'] == true);
    return Scaffold(
      appBar: AppBar(
        title: Text(MozeProviderPreset.display('${_engine['name']}'),
            maxLines: 1, overflow: TextOverflow.ellipsis),
        actions: [
          _mozePageEditAction(context, 'models', onChanged: () {
            if (mounted) setState(() {});
          }),
          IconButton(
            tooltip: _text(context, 'Refresh', '刷新'),
            onPressed: _saving ? null : () => unawaited(_refreshProvider()),
            icon: _saving
                ? const SizedBox(
                    width: 18,
                    height: 18,
                    child: CircularProgressIndicator(strokeWidth: 2))
                : const AppIcon(Icons.refresh),
          ),
        ],
      ),
      body: Align(
          alignment: Alignment.topCenter,
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 780),
            child: ListView(
              padding: EdgeInsets.fromLTRB(
                  16, 8, 16, 28 + MediaQuery.paddingOf(context).bottom),
              children: [
                if (_providerMissing)
                  SettingsGroup(child: MozeSettingRow(
                    title: t('Provider no longer listed', '服务商已从目录移除'),
                    subtitle: t(
                        'Refresh or return to the model list.', '请刷新或返回模型列表。'),
                    icon: Icons.info_outline,
                  ))
                else ...[
                  SettingsGroup(child: Column(children: [
                  MozeSettingRow(
                    icon: Icons.info_outline,
                    title: _aiProviderStatus(context, _engine),
                    subtitle: [
                      if (_providerSource(context, _engine) !=
                          _aiProviderStatus(context, _engine))
                        _providerSource(context, _engine),
                      if (options.isNotEmpty)
                        t('${options.length} models', '${options.length} 个模型'),
                    ].join(' · '),
                  ),
                  if (needsAdvancedSetup)
                    MozeSettingRow(
                      icon: Icons.settings_outlined,
                      title: t('Account and CLI setup', '账户登录与 CLI 配置'),
                      onTap: _saving ? null : _openAdvancedSetup,
                    ),
                  if (options.isNotEmpty) ...[
                    MozeStyle.divider(context, indent: 44),
                    if (goFlash != null)
                      MozeSettingRow(
                        icon: Icons.auto_awesome_outlined,
                        title: MozeProviderPreset.display(
                            '${goFlash['label'] ?? goFlash['id']}'),
                        subtitle: t(
                            'Review OpenCode Go preset', '查看 OpenCode Go 模型预设'),
                        onTap: _saving
                            ? null
                            : () => Navigator.pop(context, '${goFlash['id']}'),
                      ),
                    MozeSettingRow(
                      icon: Icons.list_alt_outlined,
                      title: t('Choose a default model', '选择默认模型'),
                      onTap: _saving ? null : () => Navigator.pop(context, ''),
                    ),
                  ],
                  ])),
                  if (_engine['keyLabel'] != null) ...[
                    const SizedBox(height: MozeStyle.inset),
                    SettingsGroup(child: Column(children: [
                    MozeSettingRow(
                      icon: Icons.key_outlined,
                      title: configured
                          ? t('Replace API key', '更换 API 密钥')
                          : t('Add API key', '添加 API 密钥'),
                      subtitle: configured
                          ? t('Key saved', '已保存密钥')
                          : _engine['keyConfigured'] == false
                              ? t('No key saved', '未保存密钥')
                              : t('Key status unavailable', '密钥状态未知'),
                      onTap: _saving ? null : _editKey,
                    ),
                    if (configured)
                      MozeSettingRow(
                        icon: Icons.delete_outline,
                        title: t('Remove API key', '移除 API 密钥'),
                        onTap: _saving ? null : _removeKey,
                      ),
                    MozeStyle.divider(context, indent: 44),
                    _backupKeys(),
                    ])),
                  ],
                ],
              ],
            ),
          )),
    );
  }

  Widget _backupKeys() {
    if (_poolFailed) {
      return MozeSettingRow(
        title: t('Could not load backup keys', '备用密钥读取失败'),
        icon: Icons.refresh,
        subtitle: t('Tap to retry', '点击重试'),
        onTap: _poolLoading || _saving ? null : _loadKeyPool,
      );
    }
    final poolKeys = _maps(_keyPool?['keys']);
    final strategy = _keyPool?['strategy'];
    final activeId = _keyPool?['activeId'];
    final disabled = _saving || _poolLoading;
    return Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
      MozeSettingRow(
        icon: Icons.vpn_key_outlined,
        title: t('Backup keys', '备用密钥'),
        subtitle: poolKeys.isEmpty
            ? t('Use a backup when a key hits its limit.', '主密钥限流时可使用备用密钥。')
            : t('${poolKeys.length} keys', '${poolKeys.length} 个密钥'),
        trailing: _poolLoading
            ? const SizedBox.square(
                dimension: 16, child: CircularProgressIndicator(strokeWidth: 2))
            : IconButton(
                tooltip: t('Add backup key', '添加备用密钥'),
                onPressed: disabled ? null : _addPoolKey,
                icon: const AppIcon(Icons.add),
              ),
      ),
      Padding(
        padding: const EdgeInsets.symmetric(horizontal: 12),
        child: Wrap(spacing: 6, children: [
          for (final policy in {
            'failover': t('Failover', '故障转移'),
            'round_robin': t('Round-robin', '循环轮询')
          }.entries)
            ChoiceChip(
                label: Text(policy.value),
                selected: policy.key == strategy,
                onSelected: disabled
                    ? null
                    : (on) {
                        if (on) unawaited(_setPoolStrategy(policy.key));
                      }),
        ]),
      ),
      for (final (index, item) in poolKeys.indexed)
        MozeSettingRow(
          icon: item['id'] != null && item['id'] == activeId
              ? Icons.radio_button_checked
              : Icons.radio_button_unchecked,
          selected: item['id'] != null && item['id'] == activeId,
          title: t('Key #${index + 1}', '密钥 #${index + 1}'),
          subtitle: switch (item['health'] is Map
              ? (item['health'] as Map)['status']
              : null) {
            'healthy' => t('Healthy', '正常'),
            'failed' => t('Failed', '异常'),
            _ => t('Not verified', '未核实')
          },
          trailing: PopupMenuButton<String>(
            enabled: !disabled &&
                item['id'] is String &&
                (item['id'] as String).isNotEmpty,
            onSelected: (action) =>
                unawaited(_poolKeyAction(action, item['id'] as String)),
            itemBuilder: (_) => [
              if (item['id'] != activeId)
                PopupMenuItem(
                    value: 'activate', child: Text(t('Set active', '设为当前'))),
              PopupMenuItem(value: 'test', child: Text(t('Test key', '验证密钥'))),
              PopupMenuItem(
                  value: 'delete', child: Text(t('Delete key', '删除'))),
            ],
          ),
        ),
    ]);
  }
}
