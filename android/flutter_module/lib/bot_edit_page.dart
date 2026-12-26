import 'dart:async';
import 'dart:convert';

import 'package:fl_clash/ui/shape.dart';
import 'package:fl_clash/ui/surface.dart';
import 'package:fl_clash/ui/typography.dart';
import 'package:flutter/services.dart';
import 'package:flutter_svg/flutter_svg.dart';
import 'package:material_ui/material_ui.dart';

import 'app_icon.dart';
import 'bot_avatar_paint.dart';
import 'design_system/moze_style.dart';
import 'moze_assets.dart';
import 'core/moze_diagnostics_log.dart';
import 'app/moze_error_boundary.dart';

const _native = MethodChannel('com.openmausbot.android/frontend');

/// Opens the existing avatar editor for [bot]. The page passes the freshest
/// bot map it has loaded, so the editor sees the mascot/photo fields.
typedef BotEditAppearanceCallback = Future<void> Function(
    Map<String, Object?> bot);

String _t(BuildContext context, String english, String chinese) =>
    Localizations.localeOf(context).languageCode.toLowerCase().startsWith('zh')
        ? chinese
        : english;

String _textOf(Object? value) => value?.toString() ?? '';

/// 统一解析宿主模型目录中的 `models`（支持 List 或按模型 ID 索引的 Map）。
/// 每项保证非空 `id` 与 `label`，绝不因类型强转抛异常。
List<Map<String, Object?>> parseBotModels(Object? raw) {
  final out = <Map<String, Object?>>[];
  void addItem(Object? entry, String keyId) {
    if (entry is Map) {
      final map = Map<String, Object?>.from(entry);
      final id = _textOf(map['id'] ??
              map['modelId'] ??
              (keyId.trim().isNotEmpty ? keyId : ''))
          .trim();
      if (id.isEmpty) return;
      final label = _textOf(map['label'] ?? map['displayName']).trim();
      out.add({...map, 'id': id, 'label': label.isEmpty ? id : label});
      return;
    }
    if (entry is String || entry is num) {
      final s = _textOf(entry).trim();
      final id = (keyId.trim().isNotEmpty ? keyId.trim() : s);
      if (id.isEmpty) return;
      final label = entry is String && keyId.trim().isNotEmpty && s.isNotEmpty ? s : id;
      out.add({'id': id, 'label': label});
    }
  }

  if (raw is List) {
    for (final entry in raw) {
      addItem(entry, '');
    }
  } else if (raw is Map) {
    for (final entry in raw.entries) {
      addItem(entry.value, '${entry.key}');
    }
  }
  return List.unmodifiable(out);
}

/// 原始 `models` 非空但结构既非 List/Map，或解析不出任何有效模型时视为异常。
bool isBotModelsMalformed(Object? raw) {
  if (raw == null) return false;
  if (raw is List) return raw.isNotEmpty && parseBotModels(raw).isEmpty;
  if (raw is Map) return raw.isNotEmpty && parseBotModels(raw).isEmpty;
  // 非空标量（int/String/Bool 等未知类型）也属于异常目录结构。
  return true;
}

/// 把实例目录中的 `models` 规范化为 List，并附带 `_modelsMalformed` 标记供 UI 展示恢复入口。
List<Map<String, Object?>> normalizeBotModelInstances(Object? raw, {void Function()? onRootMalformed}) {
  if (raw == null) return const [];
  if (raw is! List && raw is! Map) {
    onRootMalformed?.call();
    return const [];
  }
  final entries = <MapEntry<String, Object?>>[
    if (raw is List)
      for (final e in raw) MapEntry('', e)
    else
      for (final e in (raw as Map).entries) MapEntry('${e.key}', e.value),
  ];
  final out = <Map<String, Object?>>[];
  for (final entry in entries) {
    if (entry.value is! Map) continue;
    final inst = Map<String, Object?>.from(entry.value as Map);
    final id = _textOf(inst['instanceId'] ?? inst['id'] ?? entry.key).trim();
    if (id.isEmpty) continue;
    inst['instanceId'] = id;
    final malformed = isBotModelsMalformed(inst['models']);
    inst['models'] = parseBotModels(inst['models']);
    inst['_modelsMalformed'] = malformed;
    out.add(inst);
  }
  return out;
}

Map<String, Object?>? _normalizeModelSelection(Object? raw) {
  if (raw is! Map) return null;
  final map = Map<String, Object?>.from(raw);
  final instance =
      _textOf(map['instanceId'] ?? map['instance'] ?? map['provider']).trim();
  final model =
      _textOf(map['model'] ?? map['modelId'] ?? map['id']).trim();
  if (instance.isEmpty || model.isEmpty) return null;
  final effort = _textOf(map['effort'] ?? map['reasoningEffort']).trim();
  return <String, Object?>{
    'instanceId': instance,
    'model': model,
    if (effort.isNotEmpty) 'effort': effort,
  };
}

bool _sameModelSelection(Map<String, Object?>? a, Map<String, Object?>? b) {
  final left = _normalizeModelSelection(a);
  final right = _normalizeModelSelection(b);
  if (left == null || right == null) return left == null && right == null;
  return left['instanceId'] == right['instanceId'] &&
      left['model'] == right['model'] &&
      (left['effort'] ?? '') == (right['effort'] ?? '');
}

class VolatileBotConflict {
  VolatileBotConflict(this.fields);
  final List<String> fields;
}

/// Full bot details editor. Loads `getBotEditData` and patches only fields the
/// person actually changed.
class BotEditPage extends StatefulWidget {
  const BotEditPage({
    required this.botId,
    this.initialBot,
    this.onEditAppearance,
    this.onChanged,
    this.featuresBuilder,
    this.toolsBuilder,
    super.key,
  });

  final String botId;

  /// Tool switches belong to this workspace, not to the edited bot. The
  /// shell omits these builders if their original settings pages are hidden.
  final WidgetBuilder? featuresBuilder, toolsBuilder;

  /// Partial data already on screen (the Home row) so the header can render
  /// before the full read completes.
  final Map<String, Object?>? initialBot;

  /// Opens the existing [BotAvatarEditorPage] owned by main.dart.
  final BotEditAppearanceCallback? onEditAppearance;

  /// The bot changed outside a draft (Home visibility today); refresh the
  /// caller's list so a hidden bot leaves Home immediately.
  final Future<void> Function()? onChanged;

  @override
  State<BotEditPage> createState() => _BotEditPageState();
}

class _BotEditPageState extends State<BotEditPage> {
  final _name = TextEditingController();
  final _title = TextEditingController();
  final _description = TextEditingController();
  final _soul = TextEditingController();

  Map<String, Object?> _bot = <String, Object?>{};
  Map<String, Object?> _original = <String, Object?>{};
  Map<String, Object?>? _selection;
  Map<String, Object?>? _originalSelection;

  List<Map<String, Object?>> _instances = const [];
  bool _catalogLoading = false;
  String? _catalogError;
  String? _catalogStructureNotice;

  bool _loading = true;
  bool _loaded = false;
  bool _saving = false;
  String? _loadError;
  String? _error;

  bool _sidebarHidden = false;
  bool _visibilityBusy = false;
  String? _visibilityError;
  bool _allowPop = false;

  @override
  void initState() {
    super.initState();
    final initial = widget.initialBot ?? const <String, Object?>{};
    _bot = <String, Object?>{
      ...initial,
      'id': _textOf(initial['id']).isEmpty
          ? widget.botId
          : _textOf(initial['id']),
    };
    _name.text = _textOf(initial['name']);
    _title.text = _textOf(initial['title']);
    _description.text = _textOf(initial['description']);
    _soul.text = _textOf(initial['soul']);
    _selection = _normalizeModelSelection(initial['modelSelection']);
    _originalSelection = _selection;
    _sidebarHidden = initial['sidebarHidden'] == true;
    unawaited(_load());
  }

  @override
  void dispose() {
    _name.dispose();
    _title.dispose();
    _description.dispose();
    _soul.dispose();
    super.dispose();
  }

  Future<void> _load() async {
    if (mounted) {
      setState(() {
        _loading = true;
        _loadError = null;
      });
    }
    try {
      final data = await _native.invokeMapMethod<String, Object?>(
          'getBotEditData', {'botId': widget.botId});
      if (!mounted) return;
      if (data == null) {
        throw PlatformException(
          code: 'bot_edit_data_missing',
          message: _t(context, 'Bot details could not be loaded.',
              '无法加载机器人详情。'),
        );
      }
      _applyServerData(data);
      unawaited(_loadCatalog());
    } on PlatformException catch (error) {
      if (!mounted) return;
      setState(() {
        _loading = false;
        _loadError = _readable(error,
            en: 'Bot details could not be loaded.',
            zh: '无法加载机器人详情。');
      });
    } catch (_) {
      if (!mounted) return;
      setState(() {
        _loading = false;
        _loadError =
            _t(context, 'Bot details could not be loaded.', '无法加载机器人详情。');
      });
    }
  }

  void _applyServerData(Map<String, Object?> data) {
    final id = _textOf(data['id']).isEmpty
        ? (_textOf(_bot['id']).isEmpty ? widget.botId : _textOf(_bot['id']))
        : _textOf(data['id']);
    final merged = <String, Object?>{
      ..._bot,
      ...data,
      'id': id,
    };
    _bot = merged;
    _original = Map<String, Object?>.from(merged);
    _name.text = _textOf(merged['name']);
    _title.text = _textOf(merged['title']);
    _description.text = _textOf(merged['description']);
    _soul.text = _textOf(merged['soul']);
    _selection = _normalizeModelSelection(merged['modelSelection']);
    _originalSelection = _normalizeModelSelection(merged['modelSelection']);
    _sidebarHidden = merged['sidebarHidden'] == true;
    _loading = false;
    _loaded = true;
    _loadError = null;
    _error = null;
    _visibilityError = null;
    if (mounted) setState(() {});
  }

  Future<void> _loadCatalog() async {
    if (_catalogLoading) return;
    if (mounted) {
      setState(() {
        _catalogLoading = true;
        _catalogError = null;
      });
    }
    try {
      final raw = await _native.invokeMethod<Object?>('getBotModelCatalog');
      if (!mounted) return;
      final map = raw is Map
          ? Map<String, Object?>.from(raw)
          : <String, Object?>{};
      var rootMalformed = false;
      final instances = normalizeBotModelInstances(map['instances'], onRootMalformed: () {
        rootMalformed = true;
      });
      final malformedIds = {
        for (final inst in instances)
          if (inst['_modelsMalformed'] == true) _textOf(inst['instanceId']),
      }..remove('');
      setState(() {
        _instances = instances;
        _catalogStructureNotice = malformedIds.isNotEmpty
            ? _t(context,
                'Some model lists came back in an unexpected format. Your current model is kept; retry loading or pick from a working provider.',
                '部分实例的模型目录格式异常，已保留你当前的模型选择，可重试加载或改用其它实例。')
            : (rootMalformed
                ? _t(context,
                    'Model catalog format was not recognized. Your current model was kept.',
                    '模型目录格式无法识别，已保留你当前的模型配置。')
                : null);
        _catalogLoading = false;
      });
    } on PlatformException catch (error) {
      if (!mounted) return;
      setState(() {
        _catalogLoading = false;
        _catalogError = _readable(error,
            en: 'Models could not be loaded.', zh: '无法加载模型列表。');
      });
    } catch (_) {
      if (!mounted) return;
      setState(() {
        _catalogLoading = false;
        _catalogError = _t(context, 'Models could not be loaded.', '无法加载模型列表。');
      });
    }
  }

  String _readable(PlatformException error,
      {required String en, required String zh}) {
    final message = (error.message ?? '').trim();
    return message.isEmpty ? _t(context, en, zh) : message;
  }

  String get _nameValue => _name.text.trim();
  String get _titleValue => _title.text.trim();

  bool get _nameInvalid => _nameValue.isEmpty || _nameValue.runes.length > 100;
  bool get _titleInvalid => _titleValue.runes.length > 200;
  bool get _descriptionInvalid => _description.text.runes.length > 4000;
  int get _soulBytes => utf8.encode(_soul.text).length;
  bool get _soulInvalid => _soulBytes > 24000;

  Map<String, Object?> _changes() {
    final changes = <String, Object?>{};
    if (_nameValue != _textOf(_original['name']).trim()) {
      changes['name'] = _nameValue;
    }
    if (_titleValue != _textOf(_original['title']).trim()) {
      changes['title'] = _titleValue;
    }
    if (_description.text != _textOf(_original['description'])) {
      changes['description'] = _description.text;
    }
    if (_soul.text != _textOf(_original['soul'])) {
      changes['soul'] = _soul.text;
    }
    if (_selection != null &&
        !_sameModelSelection(_selection, _originalSelection)) {
      changes['modelSelection'] = _selection;
    }
    return changes;
  }

  bool get _canSave =>
      _loaded &&
      !_loading &&
      !_saving &&
      !_nameInvalid &&
      !_titleInvalid &&
      !_descriptionInvalid &&
      !_soulInvalid &&
      _changes().isNotEmpty;

  String _normalizedServerText(String key, Object? value) {
    if (key == 'name' || key == 'title') return _textOf(value).trim();
    return _textOf(value);
  }

  Future<bool> _resolveConflicts(
      Map<String, Object?> fresh, Map<String, Object?> changes) async {
    final conflicts = <String>[];
    for (final entry in changes.entries) {
      if (entry.key == 'modelSelection') {
        final server = _normalizeModelSelection(fresh['modelSelection']);
        final mine = _normalizeModelSelection(entry.value);
        if (!_sameModelSelection(server, _originalSelection) &&
            !_sameModelSelection(server, mine)) {
          conflicts.add(entry.key);
        }
      } else {
        final server =
            _normalizedServerText(entry.key, fresh[entry.key]);
        final original =
            _normalizedServerText(entry.key, _original[entry.key]);
        final mine = _textOf(entry.value);
        if (server != original && server != mine) conflicts.add(entry.key);
      }
    }
    if (conflicts.isEmpty) return true;
    if (!mounted) return false;
    final choice = await showDialog<_ConflictChoice>(
      context: context,
      barrierDismissible: true,
      builder: (dialogContext) => AlertDialog(
        title: Text(
          _t(dialogContext, 'This bot changed elsewhere',
              '此机器人已在别处被修改'),
        ),
        content: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(_t(
              dialogContext,
              'Another device or window changed this bot while you were editing. Choose how to continue.',
              '在你编辑期间，此机器人已在其他设备或窗口被修改。请选择如何处理。',
            )),
            const SizedBox(height: MozeStyle.inset),
            Text(
              _t(
                dialogContext,
                'Changed elsewhere: ${conflicts.map((key) => _fieldLabel(dialogContext, key)).join(', ')}',
                '在别处已修改：${conflicts.map((key) => _fieldLabel(dialogContext, key)).join('、')}',
              ),
              style: TextStyle(
                color: Theme.of(dialogContext).colorScheme.onSurfaceVariant,
              ),
            ),
          ],
        ),
        actions: [
          TextButton(
            key: const ValueKey('bot-edit-conflict-cancel'),
            onPressed: () =>
                Navigator.pop(dialogContext, _ConflictChoice.cancel),
            child: Text(_t(dialogContext, 'Cancel', '取消')),
          ),
          TextButton(
            key: const ValueKey('bot-edit-conflict-reload'),
            onPressed: () =>
                Navigator.pop(dialogContext, _ConflictChoice.reload),
            child: Text(_t(dialogContext, 'Reload', '重新加载')),
          ),
          FilledButton(
            key: const ValueKey('bot-edit-conflict-keep'),
            onPressed: () =>
                Navigator.pop(dialogContext, _ConflictChoice.keepMine),
            child: Text(_t(dialogContext, 'Keep mine', '保留我的修改')),
          ),
        ],
      ),
    );
    if (!mounted) return false;
    switch (choice) {
      case _ConflictChoice.reload:
        _applyServerData(fresh);
        ScaffoldMessenger.of(context).showSnackBar(SnackBar(
          content: Text(_t(context, 'Reloaded the latest version.',
              '已重新加载最新版本。')),
        ));
        return false;
      case _ConflictChoice.keepMine:
        return true;
      case _ConflictChoice.cancel:
      case null:
        return false;
    }
  }

  Future<void> _save() async {
    if (!_canSave) return;
    final changes = _changes();
    setState(() {
      _saving = true;
      _error = null;
    });
    try {
      final fresh = await _native.invokeMapMethod<String, Object?>(
          'getBotEditData', {'botId': widget.botId});
      if (!mounted) return;
      if (fresh == null) {
        throw PlatformException(
          code: 'bot_edit_data_missing',
          message: _t(context, 'Changes could not be saved. Try again.',
              '无法保存更改，请重试。'),
        );
      }
      if (!await _resolveConflicts(fresh, changes)) return;
      if (!mounted) return;
      final saved = await _native.invokeMethod<bool>('patchBotDetails', {
        'botId': widget.botId,
        'fields': changes,
      });
      if (!mounted) return;
      if (saved != true) {
        throw PlatformException(
          code: 'bot_patch_failed',
          message: _t(context, 'Changes could not be saved. Try again.',
              '无法保存更改，请重试。'),
        );
      }
      setState(() => _allowPop = true);
      ScaffoldMessenger.maybeOf(context)?.showSnackBar(SnackBar(
        duration: const Duration(seconds: 2),
        content: Text(_t(context, 'Bot saved', '机器人已保存')),
      ));
      if (mounted) Navigator.of(context).pop(true);
    } on PlatformException catch (error) {
      if (!mounted) return;
      final message = _readable(error,
          en: 'Changes could not be saved. Try again.',
          zh: '无法保存更改，请重试。');
      setState(() {
        _saving = false;
        _error = message;
      });
      ScaffoldMessenger.of(context)
          .showSnackBar(SnackBar(content: Text(message)));
    } catch (_) {
      if (!mounted) return;
      final message =
          _t(context, 'Changes could not be saved. Try again.', '无法保存更改，请重试。');
      setState(() {
        _saving = false;
        _error = message;
      });
      ScaffoldMessenger.of(context)
          .showSnackBar(SnackBar(content: Text(message)));
    } finally {
      if (mounted) setState(() => _saving = false);
    }
  }

  Future<void> _setVisibility(bool show) async {
    if (_visibilityBusy || !_loaded) return;
    final previous = _sidebarHidden;
    final next = !show;
    setState(() {
      _sidebarHidden = next;
      _visibilityBusy = true;
      _visibilityError = null;
    });
    try {
      final saved = await _native.invokeMethod<bool>(
          'setBotSidebarHidden', {'botId': widget.botId, 'hidden': next});
      if (!mounted) return;
      if (saved == false) {
        throw PlatformException(
          code: 'bot_visibility_failed',
          message: _t(context, 'Home visibility could not be changed.',
              '无法更改首页可见性。'),
        );
      }
      _bot['sidebarHidden'] = next;
      _original['sidebarHidden'] = next;
      await widget.onChanged?.call();
    } on PlatformException catch (error) {
      if (!mounted) return;
      final message = _readable(error,
          en: 'Home visibility could not be changed.', zh: '无法更改首页可见性。');
      setState(() {
        _sidebarHidden = previous;
        _visibilityError = message;
      });
      ScaffoldMessenger.of(context)
          .showSnackBar(SnackBar(content: Text(message)));
    } catch (_) {
      if (!mounted) return;
      final message =
          _t(context, 'Home visibility could not be changed.', '无法更改首页可见性。');
      setState(() {
        _sidebarHidden = previous;
        _visibilityError = message;
      });
      ScaffoldMessenger.of(context)
          .showSnackBar(SnackBar(content: Text(message)));
    } finally {
      if (mounted) setState(() => _visibilityBusy = false);
    }
  }

  Future<Map<String, Object?>> _reloadCatalogForSheet() async {
    await _loadCatalog();
    return {
      'instances': _instances,
      'error': _catalogError,
      'notice': _catalogStructureNotice,
    };
  }

  Future<void> _openModelPicker() async {
    if (!_loaded) return;
    if (_instances.isEmpty && !_catalogLoading) {
      await _loadCatalog();
      if (!mounted) return;
    }
    // 即使目录为空或部分格式异常也打开可恢复的选择页（支持重试/退出），
    // 已选 _selection 与未保存输入保持不动。
    final result = await showModalBottomSheet<_ModelSelectionResult>(
      context: context,
      showDragHandle: true,
      isScrollControlled: true,
      useSafeArea: true,
      builder: (sheetContext) => ConstrainedBox(
        constraints: BoxConstraints(
            maxHeight: MediaQuery.sizeOf(sheetContext).height * .86),
        child: _ModelPickerSheet(
          instances: _instances,
          selection: _selection,
          catalogError: _catalogError,
          catalogNotice: _catalogStructureNotice,
          onRetryCatalog: _reloadCatalogForSheet,
          canUseWorkspaceDefault:
              _normalizeModelSelection(_original['modelSelection']) == null,
        ),
      ),
    );
    if (!mounted || result == null) return;
    setState(() => _selection = result.selection);
  }

  Future<void> _openAppearance() async {
    final callback = widget.onEditAppearance;
    if (callback == null || !_loaded) return;
    await callback(_bot);
    if (!mounted) return;
    await _refreshAppearance();
  }

  Future<void> _refreshAppearance() async {
    try {
      final fresh = await _native.invokeMapMethod<String, Object?>(
          'getBotEditData', {'botId': widget.botId});
      if (!mounted || fresh == null) return;
      const appearanceKeys = <String>[
        'avatarUrl',
        'avatarCrop',
        'avatarZoom',
        'avatarFocusX',
        'avatarFocusY',
        'mascotBody',
        'mascotExpression',
        'mascotFaceColor',
        'mascotBodyColor',
        'mascotMaterial',
        'color',
      ];
      setState(() {
        final bot = Map<String, Object?>.from(_bot);
        final original = Map<String, Object?>.from(_original);
        for (final key in appearanceKeys) {
          if (!fresh.containsKey(key)) continue;
          bot[key] = fresh[key];
          original[key] = fresh[key];
        }
        _bot = bot;
        _original = original;
      });
    } catch (e, st) {
          // The appearance editor itself reported its own failure.
          mozeLog.warn('bot_edit_page', 'caught exception in bot_edit_page.containsKey', e, st);
        }
  }

  Map<String, Object?>? _instanceById(String id) {
    for (final instance in _instances) {
      if (_textOf(instance['instanceId']) == id) return instance;
    }
    return null;
  }

  Map<String, Object?>? _modelById(
      Map<String, Object?>? instance, String id) {
    if (instance == null) return null;
    for (final model in parseBotModels(instance['models'])) {
      if (_textOf(model['id']) == id) return model;
    }
    return null;
  }

  String _modelLabel(Map<String, Object?>? model, String id) {
    final label = _textOf(model?['label']).trim();
    return label.isEmpty ? id : label;
  }

  String _instanceLabel(Map<String, Object?>? instance, String id) {
    final label = _textOf(instance?['displayName']).trim();
    return label.isEmpty ? id : label;
  }

  String _selectionLabel(BuildContext context) {
    final selection = _selection;
    if (selection == null) {
      return _t(context, 'Workspace default', '工作区默认');
    }
    final instanceId = _textOf(selection['instanceId']);
    final modelId = _textOf(selection['model']);
    final instance = _instanceById(instanceId);
    final model = _modelById(instance, modelId);
    final modelLabel = _modelLabel(model, modelId);
    final effort = _textOf(selection['effort']).trim();
    return effort.isEmpty ? modelLabel : '$modelLabel · $effort';
  }

  String _selectionDetail(BuildContext context) {
    final selection = _selection;
    if (selection == null) {
      return _t(context, 'This bot follows the workspace default.',
          '此机器人跟随工作区默认模型。');
    }
    final instanceId = _textOf(selection['instanceId']);
    final instance = _instanceById(instanceId);
    final effort = _textOf(selection['effort']).trim();
    final instanceLabel = _instanceLabel(instance, instanceId);
    return effort.isEmpty ? instanceLabel : '$instanceLabel · $effort';
  }

  String _appearanceSummary(BuildContext context) {
    final crop = _textOf(_bot['avatarCrop'] ?? 'mascot');
    final url = _textOf(_bot['avatarUrl']).trim();
    if (url.isNotEmpty && crop != 'mascot') {
      final cropLabel = switch (crop) {
        'circle' => _t(context, 'Circle', '圆形'),
        'rounded' => _t(context, 'Rounded', '圆角'),
        _ => _t(context, 'Photo', '照片'),
      };
      return cropLabel;
    }
    final body = _textOf(_bot['mascotBody'] ?? 'cursor');
    final material = mascotMaterialOf(_bot['mascotMaterial']);
    return '${_shapeLabel(context, body)} · ${_materialLabel(context, material)}';
  }

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final theme = Theme.of(context);
    final isDefaultBot = _bot['defaultBot'] == true;
    final dirty = _loaded && _changes().isNotEmpty;
    return PopScope(
      canPop: _allowPop || !dirty,
      onPopInvokedWithResult: (didPop, _) async {
        if (didPop || !mounted) return;
        final discard = await showDialog<bool>(
          context: context,
          builder: (dialogContext) => AlertDialog(
            key: const ValueKey('bot-edit-discard-dialog'),
            title: Text(_t(dialogContext, 'Discard changes?', '放弃修改？')),
            content: Text(_t(dialogContext,
                'Your edits to this bot have not been saved.', '你对这个机器人的修改还没有保存。')),
            actions: [
              TextButton(
                  onPressed: () => Navigator.pop(dialogContext, false),
                  child: Text(_t(dialogContext, 'Keep editing', '继续编辑'))),
              FilledButton(
                  key: const ValueKey('bot-edit-discard-confirm'),
                  onPressed: () => Navigator.pop(dialogContext, true),
                  child: Text(_t(dialogContext, 'Discard', '放弃'))),
            ],
          ),
        );
        if (discard == true && mounted && context.mounted) {
          setState(() => _allowPop = true);
          if (context.mounted) Navigator.of(context).pop(false);
        }
      },
      child: Scaffold(
        appBar: AppBar(
          title: Text(_t(context, 'Edit bot', '编辑机器人'),
              maxLines: 1, overflow: TextOverflow.ellipsis),
          actions: [
            Padding(
              padding: const EdgeInsetsDirectional.only(end: 12),
              child: FilledButton.tonal(
                key: const ValueKey('bot-edit-save'),
                onPressed: _canSave ? _save : null,
                style: FilledButton.styleFrom(minimumSize: const Size(64,44)),
                // A conflict dialog waits for the user, not a network
                // response. Never run a progress ticker behind that dialog.
                child: _saving && ModalRoute.isCurrentOf(context) != false
                    ? SizedBox.square(
                        dimension: 18,
                        child: MediaQuery.disableAnimationsOf(context)
                            ? AppIcon(Icons.hourglass_empty, size: 18,
                                semanticLabel: _t(context, 'Saving…', '保存中…'))
                            : CircularProgressIndicator(strokeWidth: 2,
                                semanticsLabel: _t(context, 'Saving…', '保存中…')))
                    : Text(_t(context, 'Save', '保存')),
              ),
            ),
          ],
        ),
        body: SafeArea(
          top: false,
          child: Align(
              alignment: Alignment.topCenter,
              child: ConstrainedBox(
                  constraints: const BoxConstraints(maxWidth: 760),
                  child: ListView(
                    padding: EdgeInsets.fromLTRB(
                        16, 8, 16, 28 + MediaQuery.paddingOf(context).bottom),
                    children: [
                      _header(context, theme, scheme),
                      const SizedBox(height: MozeStyle.gutter),
                      if (_loadError != null)
                        _loadErrorCard(context, scheme)
                      else if (_loading)
                        const Padding(
                          padding: EdgeInsets.symmetric(vertical: 32),
                          child: Center(
                              child: SizedBox(
                                  width: 28,
                                  height: 28,
                                  child: CircularProgressIndicator(
                                      strokeWidth: 2.5))),
                        )
                      else ...[
                        if (_error != null) ...[
                          _inlineError(context, scheme, _error!),
                          const SizedBox(height: MozeStyle.gutter),
                        ],
                        _profileSection(context, theme, scheme),
                        const SizedBox(height: MozeStyle.gutter),
                        _modelSection(context, theme, scheme),
                        if (widget.featuresBuilder != null || widget.toolsBuilder != null) ...[
                          const SizedBox(height: MozeStyle.gutter),
                          _toolSection(context, theme, scheme),
                        ],
                        const SizedBox(height: MozeStyle.gutter),
                        _appearanceSection(context, theme, scheme),
                        const SizedBox(height: MozeStyle.gutter),
                        _visibilitySection(
                            context, theme, scheme, isDefaultBot),
                      ],
                    ],
                  ))),
        ),
      ),
    );
  }

  Widget _header(
      BuildContext context, ThemeData theme, ColorScheme scheme) {
    final name = _nameValue.isEmpty
        ? _t(context, 'Unnamed bot', '未命名机器人')
        : _nameValue;
    final title = _titleValue;
    return Row(
      crossAxisAlignment: CrossAxisAlignment.center,
      children: [
        _BotIdentity(bot: _bot, size: 56),
        const SizedBox(width: 14),
        Expanded(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                name,
                maxLines: 2,
                overflow: TextOverflow.ellipsis,
                style: AppTextStyle.title3.of(context, emphasized: true),
              ),
              const SizedBox(height: 2),
              Text(
                title.isEmpty ? _t(context, 'No title', '暂无标题') : title,
                maxLines: 2,
                overflow: TextOverflow.ellipsis,
                style: theme.textTheme.bodyMedium
                    ?.copyWith(color: scheme.onSurfaceVariant),
              ),
              if (_bot['defaultBot'] == true) ...[
                const SizedBox(height: 6),
                _badge(context, scheme, _t(context, 'Default bot', '默认机器人')),
              ],
            ],
          ),
        ),
      ],
    );
  }

  Widget _badge(BuildContext context, ColorScheme scheme, String label) =>
      Container(
        padding: const EdgeInsets.symmetric(horizontal: 9, vertical: 2),
        decoration: ShapeDecoration(
          color: SurfaceLevel.card.colorOf(scheme),
          shape: AppShape.full,
        ),
        child: Text(
          label,
          style: AppTextStyle.caption1
              .of(context, emphasized: true)
              .copyWith(color: scheme.onSurfaceVariant),
        ),
      );

  Widget _loadErrorCard(BuildContext context, ColorScheme scheme) => Material(
        color: scheme.errorContainer,
        shape: AppShape.md,
        child: Padding(
          padding: const EdgeInsets.all(16),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                _loadError!,
                key: const ValueKey('bot-edit-load-error'),
                style: TextStyle(color: scheme.onErrorContainer),
              ),
              const SizedBox(height: 8),
              Align(
                alignment: AlignmentDirectional.centerEnd,
                child: TextButton(
                  key: const ValueKey('bot-edit-load-retry'),
                  onPressed: _load,
                  child: Text(_t(context, 'Retry', '重试')),
                ),
              ),
            ],
          ),
        ),
      );

  Widget _inlineError(
          BuildContext context, ColorScheme scheme, String message) =>
      Container(
        padding: const EdgeInsets.all(12),
        decoration: ShapeDecoration(
          color: scheme.errorContainer,
          shape: AppShape.md,
        ),
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            AppIcon(Icons.error_outline,
                size: 18, color: scheme.onErrorContainer),
            const SizedBox(width: 8),
            Expanded(
              child: Text(
                message,
                key: const ValueKey('bot-edit-error'),
                style: TextStyle(color: scheme.onErrorContainer),
              ),
            ),
          ],
        ),
      );

  Widget _section(BuildContext context, ThemeData theme, ColorScheme scheme,
          String title, List<Widget> children,
          {String? caption}) =>
      Material(
        color: SurfaceLevel.card.colorOf(scheme),
        shape: AppShape.md,
        child: SurfaceScope(
            level: SurfaceLevel.card,
            child: Padding(
              padding: const EdgeInsets.fromLTRB(16, 16, 16, 12),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  Semantics(
                      header: true,
                      child: Text(title,
                          style: AppTextStyle.headline.of(context))),
                  if (caption != null) ...[
                    const SizedBox(height: 4),
                    Text(
                      caption,
                      style: theme.textTheme.bodySmall
                          ?.copyWith(color: scheme.onSurfaceVariant),
                    ),
                  ],
                  const SizedBox(height: MozeStyle.inset),
                  ...children,
                ],
              ),
            )),
      );

  Widget _fieldFooter(BuildContext context, ThemeData theme, ColorScheme scheme,
      String? error, String counter) {
    return Padding(
      padding: const EdgeInsets.only(top: 4),
      child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
        if (error != null)
          Semantics(liveRegion: true, child: Text(error,
            style: theme.textTheme.bodySmall?.copyWith(color: scheme.error))),
        Text(counter, textAlign: TextAlign.end, style: MozeStyle.time(context)
          .copyWith(color: error == null ? scheme.onSurfaceVariant : scheme.error)),
      ]),
    );
  }

  Widget _toolSection(BuildContext context, ThemeData theme, ColorScheme scheme) {
    Widget row(String id, String label, IconData glyph, WidgetBuilder builder) =>
      ListTile(
        key: ValueKey('bot-edit-$id'),
        contentPadding: EdgeInsets.zero,
        leading: AppIcon(glyph, size: MozeStyle.iconSize),
        title: Text(label, style: AppTextStyle.subheadline.of(context)),
        trailing: const AppIcon(Icons.chevron_right, size: 18),
        onTap: _saving ? null : () => Navigator.of(context).push<void>(
          MozePageRoute<void>(builder: builder)),
      );
    return _section(context, theme, scheme,
      _t(context,'Workspace tools','工作区工具'),[
        if (widget.featuresBuilder != null)
          row('features', _t(context, 'Tools & automation', '工具与自动化开关'),
            Icons.tune, widget.featuresBuilder!),
        if (widget.featuresBuilder != null && widget.toolsBuilder != null)
          MozeStyle.divider(context, indent: MozeStyle.rowTextStart),
        if (widget.toolsBuilder != null)
          row('tools', _t(context, 'Tool approvals', '工具调用确认'),
            Icons.verified_user_outlined, widget.toolsBuilder!),
      ], caption: _t(context, 'Applies to every bot in this workspace.',
          '设置对当前工作区内所有机器人生效。'));
  }

  Widget _profileSection(
      BuildContext context, ThemeData theme, ColorScheme scheme) {
    final nameError = _nameInvalid
        ? (_nameValue.isEmpty
            ? _t(context, 'Name is required.', '请填写名称。')
            : _t(context, 'Use 100 characters or fewer.',
                '名称不能超过 100 个字符。'))
        : null;
    final titleError = _titleInvalid
        ? _t(context, 'Use 200 characters or fewer.', '标题不能超过 200 个字符。')
        : null;
    final descriptionError = _descriptionInvalid
        ? _t(context, 'Use 4000 characters or fewer.', '描述不能超过 4000 个字符。')
        : null;
    final soulError = _soulInvalid
        ? _t(context, 'Use 24000 bytes or fewer.', '常驻指令不能超过 24000 字节。')
        : null;
    return _section(
      context,
      theme,
      scheme,
      _t(context, 'Profile & behavior', '资料与行为'),
      [
        TextField(
          key: const ValueKey('bot-edit-name'),
          controller: _name,
          textInputAction: TextInputAction.next,
          maxLines: 1,
          onChanged: (_) => setState(() {}),
          decoration: InputDecoration(
            labelText: _t(context, 'Name', '名称'),
            hintText: _t(context, 'e.g. Research assistant', '例如：研究助理'),
            filled: true,
            fillColor: SurfaceLevel.block.colorOf(scheme),
            border: AppShape.input,
          ),
        ),
        _fieldFooter(context, theme, scheme, nameError,
            '${_nameValue.runes.length}/100'),
        const SizedBox(height: MozeStyle.inset),
        TextField(
          key: const ValueKey('bot-edit-title'),
          controller: _title,
          textInputAction: TextInputAction.next,
          maxLines: 1,
          onChanged: (_) => setState(() {}),
          decoration: InputDecoration(
            labelText: _t(context, 'Title', '标题'),
            hintText: _t(context, 'e.g. Research lead', '例如：研究负责人'),
            filled: true,
            fillColor: SurfaceLevel.block.colorOf(scheme),
            border: AppShape.input,
          ),
        ),
        _fieldFooter(context, theme, scheme, titleError,
            '${_titleValue.runes.length}/200'),
        const SizedBox(height: MozeStyle.inset),
        TextField(
          key: const ValueKey('bot-edit-description'),
          controller: _description,
          minLines: 3,
          maxLines: 6,
          keyboardType: TextInputType.multiline,
          onChanged: (_) => setState(() {}),
          decoration: InputDecoration(
            labelText: _t(context, 'Description', '描述'),
            hintText: _t(context, 'What this bot is for', '这个机器人的用途'),
            filled: true,
            fillColor: SurfaceLevel.block.colorOf(scheme),
            border: AppShape.input,
          ),
        ),
        _fieldFooter(context, theme, scheme, descriptionError,
            '${_description.text.runes.length}/4000'),
        const SizedBox(height: MozeStyle.gutter),
        Semantics(header: true, child: Text(
          _t(context, 'Behavior / standing instructions', '行为方式 / 常驻指令'),
          style: AppTextStyle.subheadline.of(context, emphasized: true))),
        const SizedBox(height: 4),
        Text(_t(context,
            'Standing instructions this bot follows in every conversation.',
            '此机器人在每个对话中都会遵循的常驻指令。'),
            style: MozeStyle.metadata(context)),
        const SizedBox(height: MozeStyle.gap),
        TextField(
          key: const ValueKey('bot-edit-soul'),
          controller: _soul,
          minLines: 5,
          maxLines: 10,
          keyboardType: TextInputType.multiline,
          textAlignVertical: TextAlignVertical.top,
          style: AppTextStyle.subheadline.of(context).copyWith(height: 1.48),
          onChanged: (_) => setState(() {}),
          decoration: InputDecoration(
            contentPadding: const EdgeInsets.all(MozeStyle.inset),
            hintMaxLines: 4,
            hintText: _t(context, 'How this bot should behave', '机器人应如何行动'),
            filled: true,
            fillColor: SurfaceLevel.block.colorOf(scheme),
            border: AppShape.input,
          ),
        ),
        _fieldFooter(context, theme, scheme, soulError,
            _t(context, '$_soulBytes/24000 bytes', '$_soulBytes/24000 字节')),
      ],
    );
  }

  Widget _modelSection(
      BuildContext context, ThemeData theme, ColorScheme scheme) {
    return _section(
      context,
      theme,
      scheme,
      _t(context, 'Default model', '默认模型'),
      [
        Text(
          _t(
            context,
            'Workspace default: used when this bot does not choose a model.',
            '工作区默认：当此机器人未选择模型时使用。',
          ),
          style: theme.textTheme.bodySmall
              ?.copyWith(color: scheme.onSurfaceVariant),
        ),
        const SizedBox(height: 4),
        ListTile(
          key: const ValueKey('bot-edit-model'),
          contentPadding: EdgeInsets.zero,
          leading: const AppIcon(Icons.auto_awesome_outlined),
          title: Text(_selectionLabel(context)),
          subtitle: Text(_selectionDetail(context)),
          trailing: const AppIcon(Icons.chevron_right),
          onTap: _openModelPicker,
        ),
      ],
    );
  }

  Widget _appearanceSection(
      BuildContext context, ThemeData theme, ColorScheme scheme) {
    final callback = widget.onEditAppearance;
    return _section(
      context,
      theme,
      scheme,
      _t(context, 'Appearance', '外观'),
      [
        ListTile(
          key: const ValueKey('bot-edit-appearance'),
          contentPadding: EdgeInsets.zero,
          leading: const AppIcon(Icons.palette_outlined),
          title: Text(_t(context, 'Avatar and finish', '头像与材质')),
          subtitle: Text(_appearanceSummary(context)),
          trailing: callback == null
              ? null
              : const AppIcon(Icons.chevron_right),
          onTap: callback == null ? null : _openAppearance,
        ),
      ],
    );
  }

  Widget _visibilitySection(BuildContext context, ThemeData theme,
      ColorScheme scheme, bool isDefaultBot) {
    if (!isDefaultBot) {
      return _section(
        context,
        theme,
        scheme,
        _t(context, 'Visibility', '可见性'),
        [
          Text(
            _t(
              context,
              'Only the default bot can be shown or hidden from Home. Deleting and hiding are managed elsewhere for this bot.',
              '只有默认机器人可以在首页显示或隐藏。此机器人的删除与隐藏在其他页面管理。',
            ),
            style: theme.textTheme.bodyMedium
                ?.copyWith(color: scheme.onSurfaceVariant),
          ),
        ],
      );
    }
    return _section(
      context,
      theme,
      scheme,
      _t(context, 'Visibility', '可见性'),
      [
        SwitchListTile(
          key: const ValueKey('bot-edit-visibility'),
          contentPadding: EdgeInsets.zero,
          title: Text(_t(context, 'Show on Home', '在首页显示')),
          subtitle: Text(
            _sidebarHidden
                ? _t(context, 'Hidden from Home', '已从首页隐藏')
                : _t(context, 'Visible on Home', '在首页可见'),
          ),
          value: !_sidebarHidden,
          onChanged: _visibilityBusy ? null : _setVisibility,
        ),
        if (_visibilityError != null)
          Padding(
            padding: const EdgeInsets.only(top: 6),
            child: Text(
              _visibilityError!,
              style: theme.textTheme.bodySmall?.copyWith(color: scheme.error),
            ),
          ),
      ],
    );
  }
}

enum _ConflictChoice { cancel, reload, keepMine }

String _fieldLabel(BuildContext context, String key) {
  return switch (key) {
    'name' => _t(context, 'Name', '名称'),
    'title' => _t(context, 'Title', '标题'),
    'description' => _t(context, 'Description', '描述'),
    'soul' => _t(context, 'Behavior', '行为方式'),
    'modelSelection' => _t(context, 'Default model', '默认模型'),
    _ => key,
  };
}

String _shapeLabel(BuildContext context, String body) {
  const en = <String, String>{
    'cursor': 'Cursor',
    'blob': 'Blob',
    'circle': 'Circle',
    'squircle': 'Squircle',
    'capsule': 'Capsule',
    'drop': 'Drop',
    'shield': 'Shield',
    'hexagon': 'Hexagon',
    'diamond': 'Diamond',
    'star': 'Star',
  };
  const zh = <String, String>{
    'cursor': '光标',
    'blob': '团块',
    'circle': '圆形',
    'squircle': '圆角方形',
    'capsule': '胶囊',
    'drop': '水滴',
    'shield': '盾牌',
    'hexagon': '六边形',
    'diamond': '菱形',
    'star': '星星',
  };
  return _t(context, en[body] ?? body, zh[body] ?? body);
}

String _materialLabel(BuildContext context, String material) {
  const en = <String, String>{
    'flat': 'Flat',
    'matte': 'Matte',
    'metallic': 'Metallic',
    'fluffy': 'Fluffy',
  };
  const zh = <String, String>{
    'flat': '平面',
    'matte': '哑光',
    'metallic': '金属',
    'fluffy': '毛绒',
  };
  return _t(context, en[material] ?? material, zh[material] ?? material);
}

class _ModelSelectionResult {
  const _ModelSelectionResult(this.selection);
  final Map<String, Object?>? selection;
}

class _EffortChoice {
  const _EffortChoice(this.id, this.label);
  final String id;
  final String label;
}

class _ModelPickerSheet extends StatefulWidget {
  const _ModelPickerSheet({
    required this.instances,
    required this.selection,
    required this.canUseWorkspaceDefault,
    this.catalogError,
    this.catalogNotice,
    this.onRetryCatalog,
  });

  final List<Map<String, Object?>> instances;
  final Map<String, Object?>? selection;
  final bool canUseWorkspaceDefault;
  final String? catalogError;
  final String? catalogNotice;
  final Future<Map<String, Object?>> Function()? onRetryCatalog;

  @override
  State<_ModelPickerSheet> createState() => _ModelPickerSheetState();
}

class _ModelPickerSheetState extends State<_ModelPickerSheet> {
  Map<String, Object?>? _pendingInstance;
  Map<String, Object?>? _pendingModel;
  List<_EffortChoice> _pendingEfforts = const [];
  late List<Map<String, Object?>> _sheetInstances = widget.instances;
  String? _sheetCatalogError;
  String? _sheetCatalogNotice;
  bool _retryingCatalog = false;

  @override
  void initState() {
    super.initState();
    _sheetCatalogError = widget.catalogError;
    _sheetCatalogNotice = widget.catalogNotice;
  }

  Future<void> _retryCatalog() async {
    final callback = widget.onRetryCatalog;
    if (callback == null || _retryingCatalog) return;
    setState(() => _retryingCatalog = true);
    try {
      final res = await callback();
      if (!mounted) return;
      final next = normalizeBotModelInstances(res['instances']);
      setState(() {
        _sheetInstances = next;
        _sheetCatalogError = res['error'] as String?;
        _sheetCatalogNotice = res['notice'] as String?;
        if (_pendingInstance != null) {
          final pid = _textOf(_pendingInstance!['instanceId']);
          final matches = next.where((e) => _textOf(e['instanceId']) == pid).toList();
          if (matches.isEmpty) {
            _pendingInstance = null;
            _pendingModel = null;
            _pendingEfforts = const [];
          } else {
            _pendingInstance = matches.first;
          }
        }
      });
    } catch (_) {
      if (mounted) {
        setState(() => _sheetCatalogError = _t(context,
            'Retry failed. Your current selection was not changed.', '重试加载失败，你当前的模型选择未被改动。'));
      }
    } finally {
      if (mounted) setState(() => _retryingCatalog = false);
    }
  }

  void _chooseModel(
      Map<String, Object?> instance, Map<String, Object?> model) {
    final efforts = _effortsFor(instance, model);
    if (efforts.isEmpty) {
      _submit(instance, model);
      return;
    }
    setState(() {
      _pendingInstance = instance;
      _pendingModel = model;
      _pendingEfforts = efforts;
    });
  }

  void _submit(Map<String, Object?> instance, Map<String, Object?> model,
      {String? effort}) {
    final selection = <String, Object?>{
      'instanceId': _textOf(instance['instanceId']),
      'model': _textOf(model['id']),
      if (effort != null && effort.isNotEmpty) 'effort': effort,
    };
    Navigator.pop(
        context, _ModelSelectionResult(_normalizeModelSelection(selection)));
  }

  List<_EffortChoice> _effortsFor(
      Map<String, Object?> instance, Map<String, Object?> model) {
    final rawEfforts = model['effortLevels'] ?? instance['effortLevels'];
    final raw = rawEfforts is List
        ? rawEfforts
        : (rawEfforts is Map ? rawEfforts.values.toList(growable: false) : const []);
    return raw
        .map((entry) {
          if (entry is Map) {
            final id = _textOf(
                    entry['id'] ?? entry['value'] ?? entry['level'] ?? entry['name'])
                .trim();
            final label = _textOf(entry['label'] ?? entry['name']).trim();
            if (id.isEmpty) return null;
            return _EffortChoice(id, label.isEmpty ? id : label);
          }
          final id = _textOf(entry).trim();
          if (id.isEmpty) return null;
          return _EffortChoice(id, id);
        })
        .whereType<_EffortChoice>()
        .toList(growable: false);
  }

  bool _isSelected(String instanceId, String? modelId, [String? effort]) {
    final selection = widget.selection;
    if (selection == null) return false;
    if (_textOf(selection['instanceId']) != instanceId) return false;
    if (modelId != null && _textOf(selection['model']) != modelId) return false;
    return _textOf(selection['effort']) == _textOf(effort);
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    return SafeArea(
      top: false,
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(20, 4, 20, 8),
            child: Text(
              _t(context, 'Choose a default model', '选择默认模型'),
              style: theme.textTheme.titleLarge,
            ),
          ),
          if (_sheetCatalogError != null || _sheetCatalogNotice != null || _sheetInstances.isEmpty)
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 0, 16, 8),
              child: Container(
                key: const ValueKey('model-catalog-recovery'),
                padding: const EdgeInsets.all(12),
                decoration: ShapeDecoration(
                  color: SurfaceLevel.block.colorOf(scheme),
                  shape: AppShape.md,
                ),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      _sheetCatalogError ?? _sheetCatalogNotice ??
                          _t(context, 'No models are available yet. Your current model was kept.',
                              '暂无可用模型列表，你当前的模型未被改动。'),
                      key: const ValueKey('model-catalog-recovery-text'),
                      style: theme.textTheme.bodySmall,
                    ),
                    const SizedBox(height: 6),
                    Wrap(
                      spacing: 8,
                      children: [
                        TextButton.icon(
                          key: const ValueKey('model-catalog-retry-btn'),
                          onPressed: _retryingCatalog ? null : _retryCatalog,
                          icon: AppIcon(_retryingCatalog ? Icons.hourglass_top : Icons.refresh, size: 16),
                          label: Text(_retryingCatalog ? _t(context, 'Loading…', '加载中…') : _t(context, 'Retry', '重试加载')),
                        ),
                        TextButton(
                          key: const ValueKey('model-catalog-close-btn'),
                          onPressed: () => Navigator.pop(context),
                          child: Text(_t(context, 'Close', '关闭')),
                        ),
                      ],
                    ),
                  ],
                ),
              ),
            ),
          Flexible(
            child: ListView(
              shrinkWrap: true,
              padding: const EdgeInsets.fromLTRB(12, 0, 12, 20),
              children: [
                ListTile(
                  key: const ValueKey('model-use-default'),
                  shape: AppShape.md,
                  enabled: widget.canUseWorkspaceDefault,
                  leading: const AppIcon(Icons.restart_alt),
                  title: Text(_t(context, 'Use workspace default', '使用工作区默认')),
                  subtitle: Text(
                    widget.canUseWorkspaceDefault
                        ? _t(context,
                            'This bot follows the workspace default model.',
                            '此机器人跟随工作区默认模型。')
                        : _t(context,
                            "Clearing this bot's model isn't supported. Choose a model instead.",
                            '当前不支持清除此机器人的模型，请选择一个模型。'),
                  ),
                  onTap: widget.canUseWorkspaceDefault
                      ? () => Navigator.pop(
                          context, const _ModelSelectionResult(null))
                      : null,
                ),
                if (_pendingInstance != null && _pendingModel != null)
                  _effortPanel(context, scheme),
                for (final instance in [
                  ..._sheetInstances.where((i) => i['available'] != false),
                  ..._sheetInstances.where((i) => i['available'] == false),
                ])
                  ..._instanceRows(context, scheme, instance),
              ],
            ),
          ),
        ],
      ),
    );
  }

  Widget _effortPanel(BuildContext context, ColorScheme scheme) {
    final instance = _pendingInstance!;
    final model = _pendingModel!;
    return Container(
      margin: const EdgeInsets.fromLTRB(8, 4, 8, 8),
      padding: const EdgeInsets.all(12),
      decoration: ShapeDecoration(
        color: SurfaceLevel.card.colorOf(scheme),
        shape: AppShape.md,
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            _t(
              context,
              '${_textOf(model['label']).isEmpty ? _textOf(model['id']) : _textOf(model['label'])} · Reasoning effort',
              '${_textOf(model['label']).isEmpty ? _textOf(model['id']) : _textOf(model['label'])} · 推理强度',
            ),
            style: Theme.of(context).textTheme.titleSmall,
          ),
          const SizedBox(height: 8),
          Wrap(
            spacing: 8,
            runSpacing: 8,
            children: [
              for (final effort in _pendingEfforts)
                ChoiceChip(
                  key: ValueKey('model-effort-${effort.id}'),
                  label: Text(effort.label),
                  backgroundColor: SurfaceLevel.block.colorOf(scheme),
                  selected: _isSelected(_textOf(instance['instanceId']),
                      _textOf(model['id']), effort.id),
                  onSelected: (_) =>
                      _submit(instance, model, effort: effort.id),
                ),
              TextButton(
                key: const ValueKey('model-effort-default'),
                onPressed: () => _submit(instance, model),
                child: Text(_t(context, 'Model default', '模型默认')),
              ),
            ],
          ),
        ],
      ),
    );
  }

  List<Widget> _instanceRows(BuildContext context, ColorScheme scheme,
      Map<String, Object?> instance) {
    final theme = Theme.of(context);
    final instanceId = _textOf(instance['instanceId']);
    final displayName = _textOf(instance['displayName']).trim().isEmpty
        ? instanceId
        : _textOf(instance['displayName']).trim();
    final available = instance['available'] != false;
    final models = parseBotModels(instance['models']);
    final modelsMalformed = instance['_modelsMalformed'] == true;
    return [
      Padding(
        padding: const EdgeInsets.fromLTRB(8, 14, 8, 2),
        child: ListTile(
          key: ValueKey('model-instance-$instanceId'),
          enabled: available,
          contentPadding: const EdgeInsets.symmetric(horizontal: 8),
          title: Text(displayName,
              style: AppTextStyle.headline.of(context).copyWith(
                  color: available ? scheme.onSurface : theme.disabledColor)),
          subtitle: available
              ? null
              : Text(_t(context, 'Unavailable', '不可用'),
                  style: TextStyle(color: scheme.error)),
          trailing: _isSelected(instanceId, null)
              ? const AppIcon(Icons.check, size: 18)
              : null,
        ),
      ),
      if (models.isEmpty)
        Padding(
          padding: const EdgeInsets.fromLTRB(56, 2, 16, 6),
          child: modelsMalformed
              ? Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      _t(context,
                          'Model list format is not recognized. Nothing was written to this instance.',
                          '该实例模型列表格式异常，未向该实例写入任何配置。'),
                      key: ValueKey('model-malformed-$instanceId'),
                      style: theme.textTheme.bodySmall?.copyWith(color: scheme.error),
                    ),
                    TextButton.icon(
                      key: ValueKey('model-retry-$instanceId'),
                      onPressed: _retryingCatalog ? null : _retryCatalog,
                      icon: const AppIcon(Icons.refresh, size: 14),
                      label: Text(_t(context, 'Retry loading', '重试加载')),
                    ),
                  ],
                )
              : Text(
                  _t(context, 'No models', '暂无模型'),
                  style: theme.textTheme.bodySmall
                      ?.copyWith(color: scheme.onSurfaceVariant),
                ),
        ),
      for (final model in models)
        ListTile(
          key: ValueKey('model-option-${_textOf(model['id'])}'),
          enabled: available,
          selected: _isSelected(instanceId, _textOf(model['id'])),
          shape: AppShape.md,
          contentPadding: EdgeInsetsDirectional.only(
              start: MediaQuery.textScalerOf(context).scale(15) > 20 ? 24 : 56,
              end: 16),
          title: Text(_textOf(model['label']).trim().isEmpty
              ? _textOf(model['id'])
              : _textOf(model['label'])),
          trailing: _isSelected(instanceId, _textOf(model['id']))
              ? const AppIcon(Icons.check, size: 18)
              : null,
          onTap: available
              ? () => _chooseModel(instance, model)
              : null,
        ),
    ];
  }
}

class _BotIdentity extends StatelessWidget {
  const _BotIdentity({required this.bot, required this.size});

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
    final custom = _hexColor(_textOf(bot['mascotBodyColor']));
    final tint = custom ??
        _tones[_textOf(bot['color'])] ??
        const Color(0xFF8092A0);
    final url = _textOf(bot['avatarUrl']).trim();
    final crop = _textOf(bot['avatarCrop'] ?? 'mascot');
    if (url.isNotEmpty && crop != 'mascot') {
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
            future: _resolveAvatarUrl(url),
            builder: (context, snapshot) {
              final resolved = snapshot.data ?? '';
              if (resolved.isEmpty) return _mascot(context, tint, scheme);
              return Image.network(
                resolved,
                fit: BoxFit.cover,
                errorBuilder: (_, __, ___) =>
                    _mascot(context, tint, scheme),
              );
            },
          ),
        ),
      );
    }
    return SizedBox.square(
        dimension: size, child: _mascot(context, tint, scheme));
  }

  Widget _mascot(
      BuildContext context, Color tint, ColorScheme scheme) {
    return FutureBuilder<Map<String, Object?>>(
      future: _mascotCatalog(),
      builder: (context, snapshot) {
        final catalog = snapshot.data;
        if (catalog == null) {
          return DecoratedBox(
            decoration: BoxDecoration(color: tint, shape: BoxShape.circle),
            child: const SizedBox.expand(),
          );
        }
        return Semantics(
          label: '${_textOf(bot['name'])} avatar',
          child: SvgPicture.string(
            MascotSvgCache.shared.svg(
              bot: bot,
              catalog: catalog,
              surface: scheme.surface,
            ),
            width: size,
            height: size,
            fit: BoxFit.contain,
          ),
        );
      },
    );
  }
}

Future<String> _resolveAvatarUrl(String path) async {
  try {
    return await _native.invokeMethod<String>(
            'resolveBackendUrl', {'path': path}) ??
        '';
  } catch (_) {
    return '';
  }
}

Future<Map<String, Object?>>? _mascotCatalogFuture;

Future<Map<String, Object?>> _mascotCatalog() => _mascotCatalogFuture ??=
    rootBundle.loadString(MozeAssets.key('assets/data/mascots.json')).then(
          (raw) => Map<String, Object?>.from(jsonDecode(raw) as Map),
        );

Color? _hexColor(String value) {
  final match = RegExp(r'^#?([0-9a-fA-F]{6})$').firstMatch(value.trim());
  if (match == null) return null;
  return Color(int.parse('FF${match.group(1)}', radix: 16));
}
