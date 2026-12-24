import 'dart:async';

import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';
import 'package:fl_clash/ui/shape.dart';
import 'package:fl_clash/ui/surface.dart';
import 'package:fl_clash/ui/segmented_control.dart';
import 'widgets/moze_credential_rules.dart';
import 'widgets/moze_product_components.dart';
import 'widgets/moze_settings_layout.dart';

import 'app_icon.dart';
import 'moze_selectable_text.dart';
import 'core/moze_diagnostics_log.dart';

const _frontend = MethodChannel('com.openmausbot.android/frontend');
const _board = MethodChannel('com.openmausbot.android/moze-board');

const String _defaultHumanizerPrompt =
    '下面是一段AI写的话，帮我把它改写成你平时深夜跟朋友发消息的口吻。\n'
    '保留原本的核心意思、事实、数字和判断，不要编造新信息。\n'
    '去掉「当然可以」「以下是」「总结来说」「希望能帮到您」这类客套腔和客服味。\n'
    '不要列点、不要小标题、不要刻意总结，少用双引号，改用自然口语分段。\n'
    '如果原文里出现 [[MOZE_KEEP_0]] 这种占位符，必须一字不差地原样保留在合适位置。\n'
    '只输出改写后的正文，不要任何解释、标题或前后缀。';

const String _defaultSampleInput =
    '当然可以！针对您目前面临的部署频繁失败问题，以下是三点核心建议：\n'
    '1. 首先检查服务端口是否冲突。\n'
    '2. 其次确认环境变量和权限配置正确，详情请参考 https://example.com/docs。\n'
    '3. 最后查看实时日志定位具体报错。\n'
    '希望能帮到您，如有需要请随时告诉我！';

typedef _LocalMap = Map<String, Object?>;

_LocalMap _asMap(Object? value) =>
    value is Map ? Map<String, Object?>.from(value) : <String, Object?>{};

List<_LocalMap> _asList(Object? value) =>
    value is List ? value.whereType<Map>().map(_asMap).toList() : const [];

String _label(BuildContext context, String en, String zh) =>
    Localizations.localeOf(context).languageCode == 'zh' ? zh : en;

/// File-name hints are not hardware capabilities. Display a tag only when
/// the selected GGUF file contains an explicit quantization token.
String? mozeGgufQuantizationHint(String name) {
  if (!name.toLowerCase().endsWith('.gguf')) return null;
  final pattern = RegExp(
    r'(?:^|[._-])((?:I?Q[1-8](?:_(?:[0-9]+|K|S|M|L|XS|XXS|NL|XL|XXL)){0,3}|F16|F32|BF16))(?=[._-]|$)',
    caseSensitive: false);
  return pattern.allMatches(name).lastOrNull?.group(1)?.toUpperCase();
}

class LocalLlmPage extends StatefulWidget {
  const LocalLlmPage({
    this.embedded = false,
    this.onOpenBotChat,
    super.key,
  });

  final bool embedded;
  final Future<void> Function(String botId)? onOpenBotChat;

  @override
  State<LocalLlmPage> createState() => _LocalLlmPageState();
}

class _LocalLlmPageState extends State<LocalLlmPage> {
  _LocalMap _status = const {};
  _LocalMap _config = const {};
  _LocalMap _health = const {};
  _LocalMap? _worker;
  _LocalMap? _autoWorker;
  List<_LocalMap> _availableWorkers = const [];
  _LocalMap? _activeWorkspace;
  bool _loading = true;
  bool _engineBusy = false;
  bool _savingConfig = false;
  bool _creatingBot = false;
  bool _testingHumanize = false;
  String? _error;
  String? _selectedModelPath;
  String? _testOutput;
  int? _testElapsedMs;
  double? _testTokensPerSec;
  bool _showPromptEditor = false;
  bool _promptDirty = false;
  bool _externalDraftDirty = false;
  bool? _externalService;
  bool? _externalConsentValid;
  bool? _externalConsentRequired;
  final _externalEndpoint = TextEditingController();
  final _externalModel = TextEditingController();
  final _externalEndpointFocus =
      FocusNode(debugLabel: 'Local model service URL');
  final _externalModelFocus = FocusNode(debugLabel: 'Local model ID');
  final _engineSectionKey = GlobalKey();
  late final TextEditingController _promptCtl;
  late final TextEditingController _testInputCtl;

  @override
  void initState() {
    super.initState();
    _promptCtl = TextEditingController(text: _defaultHumanizerPrompt);
    _testInputCtl = TextEditingController(text: _defaultSampleInput);
    unawaited(_loadAll());
  }

  @override
  void dispose() {
    _externalEndpoint.dispose();
    _externalModel.dispose();
    _externalEndpointFocus.dispose();
    _externalModelFocus.dispose();
    _promptCtl.dispose();
    _testInputCtl.dispose();
    super.dispose();
  }

  Future<void> _loadAll() async {
    setState(() {
      _loading = true;
      _error = null;
    });
    _LocalMap status = _status;
    _LocalMap cfg = _config;
    _LocalMap health = _health;
    _LocalMap? worker = _worker;
    _LocalMap? autoWorker;
    List<_LocalMap> availableWorkers = _availableWorkers;
    _LocalMap? ws = _activeWorkspace;
    bool? externalService;
    bool? externalConsentValid;
    bool? externalConsentRequired;
    String? error;

    try {
      final rawWs =
          await _frontend.invokeMapMethod<String, Object?>('getActiveWorkspace');
      if (rawWs != null) ws = _asMap(rawWs);
    } catch (e, st) {
          mozeLog.warn('local_llm_page', 'caught exception in local_llm_page._asMap', e, st);
        }

    try {
      final rawStatus =
          await _frontend.invokeMapMethod<String, Object?>('localLlmStatus');
      if (rawStatus != null) status = _asMap(rawStatus);
    } on PlatformException catch (err) {
      error ??= err.message;
    }

    try {
      final res =
          _asMap(await _board.invokeMapMethod<String, Object?>('localLlmConfig'));
      if (res['config'] is Map) cfg = _asMap(res['config']);
      if (res['health'] is Map) health = _asMap(res['health']);
      autoWorker = res['autoWorker'] is Map ? _asMap(res['autoWorker']) : null;
      if (res.containsKey('worker')) {
        worker = res['worker'] is Map ? _asMap(res['worker']) : null;
      }
      if (res['availableWorkers'] is List) {
        availableWorkers = _asList(res['availableWorkers']);
      }
      if (res['externalService'] is bool) {
        externalService = res['externalService'] as bool;
      }
      if (res['externalConsentValid'] is bool) {
        externalConsentValid = res['externalConsentValid'] as bool;
      }
      if (res['externalConsentRequired'] is bool) {
        externalConsentRequired = res['externalConsentRequired'] as bool;
      }
    } on PlatformException catch (err) {
      error ??= err.message;
    }

    if (!mounted) return;
    if (status['byoOnly'] == true && !_externalDraftDirty) {
      final endpoint = cfg['externalConfigured'] == true ? '${cfg['endpoint'] ?? ''}' : '';
      final model = cfg['externalConfigured'] == true ? '${cfg['model'] ?? ''}' : '';
      if (_externalEndpoint.text != endpoint) _externalEndpoint.text = endpoint;
      if (_externalModel.text != model) _externalModel.text = model;
    }
    final serverPrompt = '${cfg['humanizerPrompt'] ?? ''}'.trim();
    // Never replace unsaved prompt edits on a background refresh.
    if (!_promptDirty && serverPrompt.isNotEmpty && _promptCtl.text != serverPrompt) {
      _promptCtl.text = serverPrompt;
    }
    setState(() {
      _status = status;
      _config = cfg;
      _health = health;
      _worker = worker;
      _autoWorker = autoWorker;
      _availableWorkers = availableWorkers;
      _activeWorkspace = ws;
      _externalService = externalService;
      _externalConsentValid = externalConsentValid;
      _externalConsentRequired = externalConsentRequired;
      _selectedModelPath =
          status['activeModelPath'] as String? ?? _selectedModelPath;
      _error = error;
      _loading = false;
    });
  }

  void _notice(String message) {
    if (!mounted || message.isEmpty) return;
    ScaffoldMessenger.of(context)
        .showSnackBar(SnackBar(content: Text(message)));
  }

  // A status entry owns an engine only when the local manager reports a
  // running child process. Older test/status fixtures omit pid entirely.
  bool _statusIsManaged(_LocalMap status) {
    if (status['managed'] is bool) return status['managed'] == true;
    if (status['external'] == true) return false;
    final pid = status['pid'];
    if (status.containsKey('pid') && !(pid is num && pid > 0)) return false;
    return true;
  }

  bool _isEngineActive(_LocalMap status) {
    if (!_statusIsManaged(status)) return false;
    final state = '${status['state'] ?? ''}';
    return state == 'ready' || state == 'starting';
  }

  bool _isExternalService(_LocalMap status, _LocalMap health) {
    final state = '${status['state'] ?? ''}';
    if (state == 'starting' || _isEngineActive(status)) return false;
    if (health['reachable'] == true) return true;
    return state == 'ready' && !_statusIsManaged(status);
  }

  String _externalServiceNotice() => _label(
        context,
        'An external or unknown service is answering on port 8891. This app does not manage it, so it cannot be stopped here.',
        '8891 端口上有外部或未知服务在响应，本应用未托管该进程，无法在这里停止。',
      );

  static const String _onDeviceEndpoint = 'http://127.0.0.1:8891/v1';
  static const Set<String> _checkReasons = {
    'ok',
    'unconfigured',
    'connect_failed',
    'tls_untrusted',
    'auth_failed',
    'model_missing',
  };

  String get _configEndpoint {
    final raw = '${_config['endpoint'] ?? _onDeviceEndpoint}'.trim();
    return raw.replaceFirst(RegExp(r'/+$'), '');
  }

  int get _humanizerTurns =>
      (_config['humanizerContextTurns'] as num?)?.toInt() ?? 6;

  bool get _autoHumanizeEnabled => _config['autoHumanize'] != false;

  bool get _byoOnly => _status['byoOnly'] == true;

  /// True when humanized text would leave the built-in on-device engine.
  bool get _externalRecipient {
    if (_externalService != null) return _externalService!;
    if (_byoOnly) return true;
    final endpoint = '${_config['endpoint'] ?? ''}'.trim();
    return endpoint.isNotEmpty && _configEndpoint != _onDeviceEndpoint;
  }

  Map<String, Object?>? get _externalConsentMap =>
      _config['externalConsent'] is Map
          ? _asMap(_config['externalConsent'])
          : null;

  bool _consentCovers(
    Map<String, Object?> consent, {
    int? turns,
    bool? autoHumanize,
  }) {
    final consentEndpoint = '${consent['endpoint'] ?? ''}'
        .trim()
        .replaceFirst(RegExp(r'/+$'), '');
    if (consentEndpoint != _configEndpoint) return false;
    final allowedTurns = (consent['contextTurns'] as num?)?.toInt() ?? -1;
    if (allowedTurns < (turns ?? _humanizerTurns)) return false;
    if ((autoHumanize ?? _autoHumanizeEnabled) && consent['autoHumanize'] != true) {
      return false;
    }
    return true;
  }

  bool get _externalRecipientConsentValid {
    if (!_externalRecipient) return true;
    if (_externalConsentValid != null) return _externalConsentValid!;
    final consent = _externalConsentMap;
    return consent != null && _consentCovers(consent);
  }

  bool get _externalConsentMissing =>
      _externalRecipient && !_externalRecipientConsentValid;

  bool _consentAllows({int? turns, bool? autoHumanize}) {
    if (!_externalRecipient) return true;
    final consent = _externalConsentMap;
    return consent != null &&
        _consentCovers(consent, turns: turns, autoHumanize: autoHumanize);
  }

  Map<String, Object?> _consentPayload({
    String? endpoint,
    int? contextTurns,
    bool? autoHumanize,
  }) =>
      {
        'endpoint': (endpoint ?? _configEndpoint).trim(),
        'contextTurns': contextTurns ?? _humanizerTurns,
        'autoHumanize': autoHumanize ?? _autoHumanizeEnabled,
      };

  String _selfCheckReason({required bool byoOnly, required bool configured}) {
    final raw = '${_health['reason'] ?? ''}';
    if (_checkReasons.contains(raw)) return raw;
    if (byoOnly && !configured) return 'unconfigured';
    if (_health['reachable'] == true) return 'ok';
    final detail = '${_health['error'] ?? ''}'.toLowerCase();
    if (detail.contains('certificate') ||
        detail.contains('self-signed') ||
        detail.contains('self signed') ||
        detail.contains('tls')) {
      return 'tls_untrusted';
    }
    if (detail.contains('401') ||
        detail.contains('403') ||
        detail.contains('auth') ||
        detail.contains('unauthor')) {
      return 'auth_failed';
    }
    if (detail.contains('not serving') ||
        detail.contains('model missing') ||
        (detail.contains('model') && !detail.contains('server unavailable'))) {
      return 'model_missing';
    }
    return 'connect_failed';
  }

  String _selfCheckTitle(String reason) => switch (reason) {
        'ok' => _label(context, 'Self-check passed', '自检通过'),
        'unconfigured' =>
          _label(context, 'Service not configured', '尚未配置服务'),
        'tls_untrusted' =>
          _label(context, 'Certificate not trusted', '证书不受信任'),
        'auth_failed' => _label(context, 'Authorization rejected', '鉴权失败'),
        'model_missing' =>
          _label(context, 'Service online, model missing', '服务在线，但模型不存在'),
        _ => _label(context, 'Cannot reach the service', '无法连接服务'),
      };

  String _selfCheckHint(String reason) => switch (reason) {
        'ok' => _label(
            context,
            'The service answered and the configured model is listed.',
            '服务响应正常，模型目录中包含所配置的模型。',
          ),
        'unconfigured' => _label(
            context,
            'Add your own service URL and the exact model ID it serves.',
            '请填写自己的服务地址，以及服务实际提供的模型 ID。',
          ),
        'tls_untrusted' => _label(
            context,
            'Use an HTTPS address with a valid, trusted certificate.',
            '请改用证书有效且受信任的 HTTPS 地址。',
          ),
        'auth_failed' => _label(
            context,
            'The service refused this request. Check its authorization settings or use a local address that needs no key.',
            '服务拒绝了请求。请检查其鉴权设置，或改用无需密钥的本机地址。',
          ),
        'model_missing' => _label(
            context,
            'The service is online, but it is not serving the configured model. Load it or fix the model ID.',
            '服务在线，但没有提供所配置的模型。请加载该模型或修正模型 ID。',
          ),
        _ => _label(
            context,
            'Check the service address, start the local engine, or check the network.',
            '请检查服务地址、启动本地引擎或检查网络连接。',
          ),
      };

  String _selfCheckFixLabel(String reason, {required bool byoOnly}) {
    if (byoOnly) {
      return switch (reason) {
        'unconfigured' => _label(context, 'Fill service URL', '填写服务地址'),
        'tls_untrusted' =>
          _label(context, 'Review HTTPS address', '检查 HTTPS 地址'),
        'auth_failed' =>
          _label(context, 'Review authorization', '检查鉴权设置'),
        'model_missing' => _label(context, 'Fix model ID', '修正模型 ID'),
        'connect_failed' => _label(context, 'Check service URL', '检查服务地址'),
        _ => _label(context, 'Run self-check', '重新自检'),
      };
    }
    return switch (reason) {
      'connect_failed' => _asList(_status['models']).isEmpty
          ? _label(context, 'Import model file', '导入模型文件')
          : _label(context, 'Start engine now', '立即启动引擎'),
      'model_missing' => _asList(_status['models']).isEmpty
          ? _label(context, 'Import model file', '导入模型文件')
          : _label(context, 'Choose model', '选择模型'),
      'tls_untrusted' || 'auth_failed' =>
        _label(context, 'Restore on-device engine', '恢复本机引擎'),
      _ => _label(context, 'Run self-check', '重新自检'),
    };
  }

  Future<bool> _confirmExternalSending({
    String? endpoint,
    String? model,
    int? contextTurns,
    bool liveTestOnly = false,
  }) async {
    final target = (endpoint ?? _configEndpoint).trim();
    final targetModel = (model ?? '${_config['model'] ?? ''}').trim();
    final turns = contextTurns ?? _humanizerTurns;
    final accepted = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        scrollable: true,
        title: Text(_label(
            ctx, 'Send to external service?', '允许发送到外部服务？')),
        content: Text([
          _label(ctx, 'Recipient: $target', '数据接收方：$target'),
          if (targetModel.isNotEmpty)
            _label(ctx, 'Model: $targetModel', '模型：$targetModel'),
          '',
          liveTestOnly
              ? _label(
                  ctx,
                  'Only the text in the live test box is sent. No chat messages or context are included.',
                  '仅发送「现场试一试」输入框里的文字，不包含聊天消息或上下文。',
                )
              : _label(
                  ctx,
                  'For each rewrite, Moze sends the bot reply being rewritten, plus up to $turns recent conversation turns as tone context.',
                  '每次改写会发送被改写的 Bot 回复，以及最多 $turns 轮最近对话上下文（仅作语气参考）。',
                ),
          _label(
            ctx,
            'Original replies are kept, and you can view the original and undo the rewrite. Changing the address or widening the context needs new confirmation.',
            '原回复会保留，可随时查看原文并撤销改写结果。更换地址或扩大上下文范围需要重新确认。',
          ),
        ].join('\n')),
        actions: [
          TextButton(
            key: const ValueKey('external-consent-cancel'),
            onPressed: () => Navigator.pop(ctx, false),
            child: Text(_label(ctx, 'Cancel', '取消')),
          ),
          FilledButton(
            key: const ValueKey('external-consent-confirm'),
            onPressed: () => Navigator.pop(ctx, true),
            child: Text(_label(ctx, 'Allow & save', '允许并保存')),
          ),
        ],
      ),
    );
    return accepted == true;
  }

  Future<void> _requestExternalConsent() async {
    if (_savingConfig) return;
    final accepted = await _confirmExternalSending();
    if (accepted != true || !mounted) return;
    await _saveConfig(
      {'externalConsent': _consentPayload()},
      toast: _label(context, 'External sending confirmed.', '已确认外部发送范围。'),
    );
  }

  Future<void> _setAutoHumanize(bool value) async {
    if (_savingConfig) return;
    if (value &&
        _externalRecipient &&
        !_consentAllows(autoHumanize: true)) {
      final accepted = await _confirmExternalSending();
      if (accepted != true || !mounted) return;
      await _saveConfig({
        'autoHumanize': true,
        'externalConsent': _consentPayload(autoHumanize: true),
      });
      return;
    }
    await _saveConfig({'autoHumanize': value});
  }

  Future<void> _setHumanizerTurns(int turns) async {
    if (_savingConfig) return;
    if (_externalRecipient && !_consentAllows(turns: turns)) {
      final accepted = await _confirmExternalSending(contextTurns: turns);
      if (accepted != true || !mounted) return;
      await _saveConfig({
        'humanizerContextTurns': turns,
        'externalConsent': _consentPayload(contextTurns: turns),
      });
      return;
    }
    await _saveConfig({'humanizerContextTurns': turns});
  }

  Future<void> _handleSelfCheckFix(String reason, {required bool byoOnly}) async {
    if (!mounted) return;
    if (byoOnly) {
      if (reason == 'ok') {
        await _loadAll();
        return;
      }
      if (reason == 'model_missing') {
        _externalModelFocus.requestFocus();
      } else {
        _externalEndpointFocus.requestFocus();
      }
      return;
    }
    if (reason == 'ok') {
      await _loadAll();
      return;
    }
    if (reason == 'connect_failed') {
      if (_asList(_status['models']).isEmpty) {
        await _importModel();
      } else {
        await _startOrStopEngine();
      }
      return;
    }
    if (reason == 'model_missing') {
      if (_asList(_status['models']).isEmpty) {
        await _importModel();
      } else {
        final target = _engineSectionKey.currentContext;
        if (target != null) {
          await Scrollable.ensureVisible(
            target,
            duration: const Duration(milliseconds: 180),
            alignment: 0.1,
          );
        }
      }
      return;
    }
    if (reason == 'tls_untrusted' || reason == 'auth_failed') {
      await _saveConfig(
        {'endpoint': _onDeviceEndpoint, 'allowRemoteEndpoint': false},
        toast: _label(
            context, 'On-device engine address restored.', '已恢复本机引擎地址。'),
      );
      return;
    }
    if (_asList(_status['models']).isEmpty) {
      await _importModel();
    } else {
      await _loadAll();
    }
  }

  Future<void> _setMode(String selection) async {
    if (_savingConfig || _engineBusy) return;
    final enablesAuto = (selection == 'humanizer' || selection == 'both') &&
        _autoHumanizeEnabled;
    final needsConsent = enablesAuto &&
        _externalRecipient &&
        !_consentAllows(autoHumanize: true);
    if (needsConsent) {
      final accepted = await _confirmExternalSending();
      if (accepted != true || !mounted) return;
    }
    // Only a managed local process can be stopped here; an external service
    // answering on 8891 is left alone. Stopping is best-effort and never
    // blocks the saved mode change.
    final willStop = selection == 'off' && _isEngineActive(_status);
    await _saveConfig(
      {
        'mode': selection,
        if (needsConsent)
          'externalConsent': _consentPayload(autoHumanize: true),
      },
      toast: willStop
          ? null
          : _label(context, 'Mode updated.', '已切换本地模型形态'),
    );
    if (!willStop || !mounted) return;
    setState(() => _engineBusy = true);
    var stopFailed = false;
    try {
      await _frontend.invokeMapMethod<String, Object?>('localLlmStop');
    } on PlatformException catch (_) {
      stopFailed = true;
    } catch (_) {
      stopFailed = true;
    }
    if (!mounted) return;
    if (stopFailed) {
      _notice(_label(
        context,
        'Mode switched to Off, but the local engine could not be stopped automatically. Stop it manually.',
        '已切换为关闭，但未能自动停止本地模型服务，请手动停止。',
      ));
    }
    try {
      await _loadAll();
    } finally {
      if (mounted) setState(() => _engineBusy = false);
    }
    if (mounted && !stopFailed) {
      _notice(_label(
        context,
        'Mode switched to Off and local model stopped.',
        '已切换为关闭并停止本地模型服务',
      ));
    }
  }

  Future<void> _startOrStopEngine({bool forceRestart = false}) async {
    if (_engineBusy) return;
    // Stop only a managed local engine. Backend health alone can be a foreign
    // service on port 8891 and must not be reported as our engine stopped.
    final isReady = !forceRestart && _isEngineActive(_status);
    final configuredCtx = (_config['ctxSize'] as num?)?.toInt() ??
        (_status['ctxSize'] as num?)?.toInt() ??
        8192;
    setState(() {
      _engineBusy = true;
      _error = null;
    });
    try {
      final nextStatus = isReady
          ? await _frontend.invokeMapMethod<String, Object?>('localLlmStop')
          : await _frontend.invokeMapMethod<String, Object?>(
              'localLlmStart',
              {
                if ((_selectedModelPath ?? '').isNotEmpty)
                  'modelPath': _selectedModelPath,
                'ctxSize': configuredCtx,
              },
            );
      final cfgRes = _asMap(
          await _board.invokeMapMethod<String, Object?>('localLlmConfig'));
      if (!mounted) return;
      setState(() {
        if (nextStatus != null) _status = _asMap(nextStatus);
        if (cfgRes['config'] is Map) _config = _asMap(cfgRes['config']);
        if (cfgRes['health'] is Map) _health = _asMap(cfgRes['health']);
        _autoWorker = cfgRes['autoWorker'] is Map ? _asMap(cfgRes['autoWorker']) : null;
        if (cfgRes.containsKey('worker')) {
          _worker = cfgRes['worker'] is Map ? _asMap(cfgRes['worker']) : null;
        }
        if (cfgRes['availableWorkers'] is List) {
          _availableWorkers = _asList(cfgRes['availableWorkers']);
        }
      });
      final state = '${_status['state'] ?? ''}';
      final managedActive = _isEngineActive(_status);
      final external = _isExternalService(_status, _health);
      final err = '${_status['lastError'] ?? ''}'.trim();
      if (!isReady && err.isNotEmpty && state != 'ready' && state != 'starting') {
        _notice(err);
      } else if (isReady) {
        if (state == 'stopped') {
          _notice(external
              ? _label(
                  context,
                  'Local model stopped, but another service is still answering on port 8891.',
                  '已停止本地模型，但 8891 端口仍有外部服务在响应。')
              : _label(context, 'Local model stopped.', '已停止本地模型服务'));
        } else if (state == 'error' && err.isNotEmpty) {
          _notice(err);
        } else if (state != 'starting') {
          _notice(external
              ? _externalServiceNotice()
              : _label(context, 'Refresh to check engine status.', '请刷新查看引擎状态。'));
        }
      } else if (state == 'ready' && managedActive) {
        _notice(_label(context, 'Local model is ready.', '本地模型已就绪'));
      } else if (external) {
        _notice(_externalServiceNotice());
      } else if (state != 'starting') {
        _notice(_label(context, 'Refresh to check engine status.', '请刷新查看引擎状态。'));
      }
    } on PlatformException catch (err) {
      _notice(err.message ??
          _label(context, 'Could not change model state.', '操作本地模型失败'));
    } finally {
      if (mounted) setState(() => _engineBusy = false);
    }
  }

  Future<void> _importModel() async {
    if (_engineBusy) return;
    setState(() => _engineBusy = true);
    try {
      final res = await _frontend
          .invokeMapMethod<String, Object?>('localLlmImportModel');
      if (!mounted) return;
      if (res != null) {
        final next = _asMap(res);
        setState(() {
          _status = next;
          _selectedModelPath = next['activeModelPath'] as String?;
        });
        _notice(_label(context, 'GGUF model imported.', '已导入 .gguf 模型文件'));
      }
    } on PlatformException catch (err) {
      _notice(
          err.message ?? _label(context, 'Model import failed.', '导入模型失败'));
    } finally {
      if (mounted) setState(() => _engineBusy = false);
    }
  }

  Future<void> _deleteModel(String path, String name) async {
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (dialogCtx) => AlertDialog(
        scrollable: true,
        title: Text(_label(dialogCtx, 'Delete model?', '删除本地模型？')),
        content: Text(_label(
            dialogCtx,
            'Remove "$name" from app storage? You can re-import it anytime.',
            '将从应用目录中删除「$name」，后续可随时重新导入。')),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(dialogCtx).pop(false),
            child: Text(_label(dialogCtx, 'Cancel', '取消')),
          ),
          FilledButton(
            onPressed: () => Navigator.of(dialogCtx).pop(true),
            child: Text(_label(dialogCtx, 'Delete', '删除')),
          ),
        ],
      ),
    );
    if (confirmed != true || !mounted) return;
    setState(() => _engineBusy = true);
    try {
      final res = await _frontend.invokeMapMethod<String, Object?>(
        'localLlmDeleteModel',
        {'modelPath': path},
      );
      if (!mounted) return;
      if (res != null) {
        final next = _asMap(res);
        setState(() {
          _status = next;
          _selectedModelPath = next['activeModelPath'] as String?;
        });
      }
    } on PlatformException catch (err) {
      _notice(
          err.message ?? _label(context, 'Could not delete model.', '删除失败'));
    } finally {
      if (mounted) setState(() => _engineBusy = false);
    }
  }

  Future<void> _approveWorker(_LocalMap worker, {required bool auto}) async {
    if (_savingConfig) return;
    final id = '${worker['instanceId'] ?? ''}'.trim();
    final model = '${worker[auto ? 'model' : 'defaultModel'] ?? ''}'.trim();
    if (id.isEmpty || model.isEmpty) return;
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        scrollable: true,
        title: Text(_label(ctx, 'Allow this engine?', '允许这个引擎处理任务？')),
        content: Text('$id · $model\n\n' +
            _label(ctx,
                'For code, tools and follow-ups, this engine may receive the request, chat history, attachments and workspace context, including recalled notes. Charges may apply. A different engine or model needs new approval.',
                '代码、工具任务和相关追问可能会把本次消息、对话历史、附件、工作区上下文和记忆发给该引擎，可能产生费用。更换引擎或模型需重新确认。')),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(ctx).pop(false),
            child: Text(_label(ctx, 'Cancel', '取消')),
          ),
          FilledButton(
            onPressed: () => Navigator.of(ctx).pop(true),
            child: Text(_label(ctx, 'Allow', '允许')),
          ),
        ],
      ),
    );
    if (confirmed != true || !mounted) return;
    await _saveConfig({
      'delegateTasks': true,
      'workerInstanceId': auto ? '' : id,
      'workerModel': auto ? '' : model,
      'workerConsent': {'instanceId': id, 'model': model},
    });
  }

  Future<void> _saveConfig(_LocalMap patch, {String? toast, VoidCallback? onSaved}) async {
    if (_savingConfig) return;
    setState(() => _savingConfig = true);
    try {
      final res = _asMap(await _board.invokeMapMethod<String, Object?>(
        'localLlmSaveConfig',
        {'payload': patch},
      ));
      if (!mounted) return;
      setState(() {
        if (res['config'] is Map) _config = _asMap(res['config']);
        if (res['health'] is Map) _health = _asMap(res['health']);
        _autoWorker = res['autoWorker'] is Map ? _asMap(res['autoWorker']) : null;
        if (res.containsKey('worker')) {
          _worker = res['worker'] is Map ? _asMap(res['worker']) : null;
        }
        if (res['availableWorkers'] is List) {
          _availableWorkers = _asList(res['availableWorkers']);
        }
        _externalService =
            res['externalService'] is bool ? res['externalService'] as bool : null;
        _externalConsentValid = res['externalConsentValid'] is bool
            ? res['externalConsentValid'] as bool
            : null;
        _externalConsentRequired = res['externalConsentRequired'] is bool
            ? res['externalConsentRequired'] as bool
            : null;
      });
      onSaved?.call();
      if (toast != null) _notice(toast);
    } on PlatformException catch (err) {
      _notice(
          err.message ?? _label(context, 'Failed to save config.', '保存配置失败'));
    } finally {
      if (mounted) setState(() => _savingConfig = false);
    }
  }

  Future<void> _createOrOpenFriendBot() async {
    if (_creatingBot) return;
    setState(() => _creatingBot = true);
    try {
      final currentMode = '${_config['mode'] ?? 'both'}';
      if (currentMode != 'chat' && currentMode != 'both') {
        await _saveConfig({'mode': 'both'});
      }
      final home =
          _asMap(await _frontend.invokeMapMethod<String, Object?>('getHomeSnapshot'));
      final bots = _asList(home['bots']);
      String? targetId;
      for (final bot in bots) {
        final id = '${bot['id'] ?? ''}';
        if (id.isEmpty) continue;
        final editData = _asMap(await _frontend
            .invokeMapMethod<String, Object?>('getBotEditData', {'botId': id}));
        final sel = _asMap(editData['modelSelection']);
        if ('${sel['instanceId'] ?? ''}' == 'openai-compat-moze-local') {
          targetId = id;
          break;
        }
      }
      if (targetId == null) {
        final existingName = bots.any((b) => '${b['name'] ?? ''}' == '本地朋友');
        final botName = existingName ? '本地朋友 · 4B' : '本地朋友';
        targetId = await _frontend
            .invokeMethod<String>('createBot', {'name': botName});
        if (targetId != null && targetId.isNotEmpty) {
          final modelId = '${_config['model'] ?? 'human-friend-q35-4b'}';
          final soul = '${_config['chatSystemPrompt'] ?? ''}'.trim();
          await _frontend.invokeMethod<bool>('patchBotDetails', {
            'botId': targetId,
            'fields': {
              if (soul.isNotEmpty) 'soul': soul,
              'description': '本地微调 Qwen3.5-4B · 说人话的深夜朋友',
              'modelSelection': {
                'instanceId': 'openai-compat-moze-local',
                'model': modelId,
              },
            },
          });
        }
      }
      if (!mounted || targetId == null || targetId.isEmpty) return;
      _notice(_label(context, 'Local friend bot ready.', '「本地朋友」机器人已就绪'));
      if (widget.onOpenBotChat != null) {
        await widget.onOpenBotChat!(targetId);
      }
    } on PlatformException catch (err) {
      if (!mounted) return;
      _notice(
          err.message ?? _label(context, 'Could not set up bot.', '创建本地机器人失败'));
    } finally {
      if (mounted) setState(() => _creatingBot = false);
    }
  }

  Future<void> _runLiveTest() async {
    final text = _testInputCtl.text.trim();
    if (text.isEmpty || _testingHumanize) return;
    if (_status['byoOnly'] == true &&
        (_config['externalConfigured'] != true || _health['reachable'] != true)) {
      _notice(_label(context, 'Connect an available local model first.', '请先连接可用的本地模型。'));
      return;
    }
    if (_externalRecipient && !_externalRecipientConsentValid) {
      final accepted = await _confirmExternalSending(liveTestOnly: true);
      if (accepted != true || !mounted) return;
      await _saveConfig({'externalConsent': _consentPayload()});
      if (!mounted) return;
      if (!_externalRecipientConsentValid) {
        _notice(_label(context,
            'Confirm external sending in settings first.', '请先在设置中确认外部发送范围。'));
        return;
      }
    }
    setState(() {
      _testingHumanize = true;
      _testOutput = null;
      _testElapsedMs = null;
      _testTokensPerSec = null;
    });
    try {
      final res = _asMap(await _board.invokeMapMethod<String, Object?>(
        'localLlmHumanize',
        {
          'payload': {
            'text': text,
            'systemPrompt': _promptCtl.text.trim(),
          },
        },
      ));
      if (!mounted) return;
      setState(() {
        _testOutput = '${res['text'] ?? ''}';
        _testElapsedMs = (res['elapsedMs'] as num?)?.toInt();
        _testTokensPerSec = (res['tokensPerSecond'] as num?)?.toDouble();
      });
    } on PlatformException catch (err) {
      if (!mounted) return;
      _notice(err.message ??
          _label(context, 'Start the local model first.', '请先启动本地模型服务再试'));
    } finally {
      if (mounted) setState(() => _testingHumanize = false);
    }
  }

  Future<void> _saveExternalLocalModel() async {
    final endpoint = _externalEndpoint.text.trim();
    final model = _externalModel.text.trim();
    final endpointIssue = MozeCredentialRules.serviceUrl(endpoint);
    if (endpointIssue != null) {
      _notice(_label(context,
        'Enter a service URL without credentials, query parameters or unsupported characters.',
        '请填写不含凭据、查询参数或非法字符的服务地址。'));
      _externalEndpointFocus.requestFocus();
      return;
    }
    final modelIssue = MozeCredentialRules.modelId(model);
    if (modelIssue != null) {
      _notice(_label(context,
        'Enter the exact model ID reported by the service.',
        '请填写该服务实际报告的准确模型 ID。'));
      _externalModelFocus.requestFocus();
      return;
    }
    final confirmed = await _confirmExternalSending(
      endpoint: endpoint,
      model: model,
      contextTurns: _humanizerTurns,
    );
    if (confirmed != true || !mounted) return;
    await _saveConfig({
      'endpoint': endpoint,
      'model': model,
      'displayName': _label(context, 'Local model', '本地模型'),
      'externalConfigured': true,
      if (_byoOnly || _externalRecipient || endpoint != _onDeviceEndpoint)
        'externalConsent': _consentPayload(endpoint: endpoint),
    }, onSaved: () {
      if (_externalEndpoint.text.trim() == endpoint && _externalModel.text.trim() == model) {
        _externalDraftDirty = false;
      }
    });
  }

  Widget _externalModelCard(BuildContext context) {
    final configured = _config['externalConfigured'] == true;
    final reachable = configured && _health['reachable'] == true;
    final error = '${_health['error'] ?? ''}'.trim();
    final checkReason = _selfCheckReason(byoOnly: true, configured: configured);
    final statusText = switch (checkReason) {
      'ok' => _label(context, 'Model available', '模型可用'),
      'unconfigured' => _label(context, 'Configuration required', '待配置'),
      'model_missing' => _label(context, 'Model missing', '模型不存在'),
      'tls_untrusted' =>
        _label(context, 'Certificate untrusted', '证书不受信任'),
      'auth_failed' => _label(context, 'Authorization failed', '鉴权失败'),
      _ => _label(context, 'Service not ready', '服务或模型未就绪'),
    };
    return Card(
      key: const ValueKey('local-model-byo'),
      child: Padding(
        padding: const EdgeInsets.all(MozeStyle.gutter),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Text(_label(context, 'Connect your local model', '连接自己的本地模型'),
                style: MozeStyle.title(context)),
            const SizedBox(height: 8),
            Text(_label(context,
              'Run an OpenAI-compatible server yourself and load your model there. Moze ships no model or inference engine. Loopback addresses refer to the active workspace device.',
              '请自行启动兼容 OpenAI 接口的服务，并在该服务中加载模型。Moze 不内置模型或推理引擎。回环地址指当前工作区所在设备。')),
            const SizedBox(height: 12),
            TextField(
              key: const ValueKey('local-model-byo-endpoint'),
              controller: _externalEndpoint,
              focusNode: _externalEndpointFocus,
              keyboardType: TextInputType.url,
              autocorrect: false,
              enableSuggestions: false,
              enableIMEPersonalizedLearning: false,
              smartQuotesType: SmartQuotesType.disabled,
              smartDashesType: SmartDashesType.disabled,
              autofillHints: const [],
              onChanged: (_) => setState(() => _externalDraftDirty = true),
              decoration: InputDecoration(
                labelText: _label(context, 'Service URL', '服务地址'),
                hintText: 'http://127.0.0.1:8891/v1',
              ),
            ),
            const SizedBox(height: 12),
            TextField(
              key: const ValueKey('local-model-byo-id'),
              controller: _externalModel,
              focusNode: _externalModelFocus,
              autocorrect: false,
              enableSuggestions: false,
              enableIMEPersonalizedLearning: false,
              smartQuotesType: SmartQuotesType.disabled,
              smartDashesType: SmartDashesType.disabled,
              autofillHints: const [],
              onChanged: (_) => setState(() => _externalDraftDirty = true),
              decoration: InputDecoration(
                labelText: _label(context, 'Model ID', '模型 ID'),
                hintText: _label(context, 'ID from /v1/models', '/v1/models 返回的 ID'),
              ),
            ),
            const SizedBox(height: 12),
            MozeStatusLabel(
              statusText,
              tone: reachable ? MozeTone.active : MozeTone.neutral,
              icon: reachable ? Icons.check_circle_outline : Icons.link,
            ),
            if (configured && !reachable && error.isNotEmpty)
              Padding(padding: const EdgeInsets.only(top: 6), child: Text(error)),
            const SizedBox(height: 8),
            Wrap(spacing: 10, runSpacing: 8, children: [
              FilledButton(
                key: const ValueKey('local-model-byo-save'),
                onPressed: _savingConfig ? null : _saveExternalLocalModel,
                child: Text(_label(context, 'Save and check', '保存并检查')),
              ),
              if (configured)
                OutlinedButton(
                  key: const ValueKey('local-model-byo-recheck'),
                  onPressed: _savingConfig || _loading ? null : _loadAll,
                  child: Text(_label(context, 'Check again', '重新检查')),
                ),
            ]),
          ],
        ),
      ),
    );
  }

  Widget _selfCheckCard(
    BuildContext context, {
    required bool byoOnly,
    required bool configured,
  }) {
    final reason = _selfCheckReason(byoOnly: byoOnly, configured: configured);
    final tone = reason == 'ok'
        ? MozeTone.active
        : reason == 'unconfigured'
            ? MozeTone.neutral
            : MozeTone.error;
    final fixLabel = _selfCheckFixLabel(reason, byoOnly: byoOnly);
    return Card(
      key: const ValueKey('local-model-self-check'),
      child: Padding(
        padding: const EdgeInsets.all(MozeStyle.gutter),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Row(children: [
              const AppIcon(Icons.fact_check_outlined, size: 20),
              const SizedBox(width: 8),
              Expanded(
                child: Text(
                  _label(context, 'Connection self-check', '连接自检'),
                  style: Theme.of(context).textTheme.titleSmall,
                ),
              ),
            ]),
            const SizedBox(height: 8),
            Align(
              alignment: Alignment.centerLeft,
              child: MozeStatusLabel(
                key: const ValueKey('local-model-self-check-result'),
                _selfCheckTitle(reason),
                tone: tone,
                icon: reason == 'ok'
                    ? Icons.check_circle_outline
                    : reason == 'unconfigured'
                        ? Icons.tune
                        : Icons.error_outline,
              ),
            ),
            const SizedBox(height: 6),
            Text(_selfCheckHint(reason),
                style: Theme.of(context).textTheme.bodySmall),
            const SizedBox(height: 4),
            Text(
              _label(
                context,
                'Reads service status and the model catalog only. No chat content is sent.',
                '只读取服务状态和模型目录，不会发送任何聊天内容。',
              ),
              style: Theme.of(context).textTheme.labelSmall,
            ),
            const SizedBox(height: 10),
            Wrap(spacing: 8, runSpacing: 8, children: [
              if (reason != 'ok')
                FilledButton.tonal(
                  key: const ValueKey('local-model-self-check-fix'),
                  onPressed: _savingConfig || _loading
                      ? null
                      : () => unawaited(
                            _handleSelfCheckFix(reason, byoOnly: byoOnly),
                          ),
                  child: Text(fixLabel),
                ),
              OutlinedButton(
                key: const ValueKey('local-model-self-check-recheck'),
                onPressed: _savingConfig || _loading ? null : _loadAll,
                child: Text(_label(context, 'Run self-check', '重新自检')),
              ),
            ]),
          ],
        ),
      ),
    );
  }

  Widget _dataRecipientCard(BuildContext context) {
    final external = _externalRecipient;
    final configured = _config['externalConfigured'] == true || external;
    final endpoint = _configEndpoint;
    final model = '${_config['model'] ?? ''}'.trim();
    final turns = _humanizerTurns;
    final modeNow = '${_config['mode'] ?? 'both'}';
    final autoActive =
        (modeNow == 'humanizer' || modeNow == 'both') && _autoHumanizeEnabled;
    if (!external) {
      return Card(
        key: const ValueKey('local-model-recipient'),
        child: ListTile(
          leading: const AppIcon(Icons.phone_android_outlined),
          title: Text(_label(
              context, 'Data recipient: this phone’s local engine', '数据接收方：本机端侧引擎')),
          subtitle: Text(_label(
            context,
            'Humanizing runs on the built-in local engine at $endpoint. Replies and context stay on this phone.',
            '改写由 $endpoint 的内置本机引擎完成，回复和上下文只在这台手机上处理。',
          )),
        ),
      );
    }
    if (_byoOnly && !configured) {
      return Card(
        key: const ValueKey('local-model-recipient'),
        child: ListTile(
          leading: const AppIcon(Icons.public_off_outlined),
          title: Text(_label(
              context, 'Data recipient: not configured', '数据接收方：尚未配置')),
          subtitle: Text(_label(
            context,
            'No external service is configured yet. Nothing is sent.',
            '尚未配置外部服务，暂不发送任何数据。',
          )),
        ),
      );
    }
    final confirmed = _externalRecipientConsentValid;
    return Card(
      key: const ValueKey('local-model-recipient'),
      child: Padding(
        padding: const EdgeInsets.all(MozeStyle.gutter),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Row(children: [
              const AppIcon(Icons.public_outlined, size: 20),
              const SizedBox(width: 8),
              Expanded(
                child: Text(
                  _label(context, 'External humanizer service', '外部「说人话」服务'),
                  style: Theme.of(context).textTheme.titleSmall,
                ),
              ),
            ]),
            const SizedBox(height: 8),
            Align(
              alignment: Alignment.centerLeft,
              child: MozeStatusLabel(
                key: const ValueKey('local-model-recipient-status'),
                confirmed
                    ? _label(context, 'Confirmed', '已确认')
                    : _label(context, 'Confirmation required', '需确认'),
                tone: confirmed ? MozeTone.active : MozeTone.attention,
                icon: confirmed
                    ? Icons.verified_user_outlined
                    : Icons.privacy_tip_outlined,
              ),
            ),
            const SizedBox(height: 6),
            Text(
              _label(
                context,
                'Recipient: $endpoint${model.isEmpty ? '' : ' · Model: $model'}',
                '数据接收方：$endpoint${model.isEmpty ? '' : ' · 模型：$model'}',
              ),
              style: Theme.of(context).textTheme.bodySmall,
            ),
            const SizedBox(height: 4),
            Text(
              _label(
                context,
                'Sends the bot reply being rewritten plus up to $turns recent conversation turns as tone context.',
                '会发送被改写的 Bot 回复，以及最多 $turns 轮最近对话上下文（仅作语气参考）。',
              ),
              style: Theme.of(context).textTheme.bodySmall,
            ),
            const SizedBox(height: 4),
            Text(
              autoActive
                  ? _label(
                      context,
                      'Auto-humanize is on for eligible replies; manual rewrite uses the same service.',
                      '符合条件的回复会自动改写；手动「说人话」也会使用该服务。',
                    )
                  : _label(
                      context,
                      'Auto-humanize is currently off; only manual "Humanize" sends text to this service.',
                      '自动改写当前未开启；只有手动「说人话」才会把文字发给该服务。',
                    ),
              style: Theme.of(context).textTheme.labelSmall,
            ),
            if (!confirmed) ...[
              const SizedBox(height: 10),
              Align(
                alignment: Alignment.centerLeft,
                child: FilledButton.tonal(
                  key: const ValueKey('local-model-external-consent'),
                  onPressed:
                      _savingConfig ? null : () => unawaited(_requestExternalConsent()),
                  child: Text(_label(context, 'Review & allow', '查看并允许')),
                ),
              ),
            ],
          ],
        ),
      ),
    );
  }

  Widget _buildBody(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final state = '${_status['state'] ?? 'stopped'}';
    final reported = _status['state'] is String;
    final managed = _statusIsManaged(_status);
    final byoOnly = _status['byoOnly'] == true;
    final byoConfigured = _config['externalConfigured'] == true;
    final managedActive = _isEngineActive(_status);
    // Running state comes from the managed local engine status only. Backend
    // health on 8891 may be an unrelated external service.
    final reachable = managed && state == 'ready';
    final externalService = _isExternalService(_status, _health);
    final models = _asList(_status['models']);
    final activeModelName = '${_status['activeModelName'] ?? ''}'.trim();
    final rssMb = (_status['rssMb'] as num?)?.toInt();
    final mode = '${_config['mode'] ?? 'both'}';
    final autoHumanize = _config['autoHumanize'] != false;
    final preserveCode = _config['preserveCodeAndLinks'] != false;
    final streamHumanize = _config['streamHumanize'] != false;
    final allowRemoteField = _config['allowRemoteEndpoint'];
    final allowRemoteSupported = allowRemoteField is bool;
    final allowRemote = allowRemoteField == true;
    final delegateTasks = _config['delegateTasks'] == true;
    final workerInstanceId = '${_config['workerInstanceId'] ?? ''}'.trim();
    final consent = _asMap(_config['workerConsent']);
    final workerApproved = _worker != null &&
        consent['instanceId'] == _worker!['instanceId'] &&
        consent['model'] == _worker!['model'];
    final workerLabel = '${_worker?['instanceId']} · ${_worker?['model']}';
    final ctxSize = (_config['ctxSize'] as num?)?.toInt() ??
        (_status['ctxSize'] as num?)?.toInt() ??
        8192;
    final runningCtx = (_status['ctxSize'] as num?)?.toInt();
    final humanizerCtxTurns =
        (_config['humanizerContextTurns'] as num?)?.toInt() ?? 6;
    final isMacWorkspace = _activeWorkspace?['mode'] == 'mac';

    final displayedName = reachable
        ? activeModelName
        : (models.where((m) => m['path'] != null && m['path'] == _selectedModelPath)
            .firstOrNull?['name'] as String?) ?? activeModelName;
    final quantization = mozeGgufQuantizationHint(displayedName);
    final loading = state == 'starting' && !reachable;
    final unavailable = !reachable && !externalService && _status['supported'] == false;
    final statusLabel = reachable
        ? _label(context, 'Running', '已就绪')
        : state == 'starting'
            ? _label(context, 'Loading…', '加载中…')
            : state == 'error'
                ? _label(context, 'Error', '启动异常')
                : externalService
                    ? _label(context, 'External / unknown', '外部/未知服务')
                    : unavailable
                        ? _label(context, 'Unavailable', '不可用')
                        : !reported
                            ? _label(context, 'Not reported', '未获取状态')
                            : _label(context, 'Stopped', '未启动');
    final inUse = reachable && runningCtx != null && runningCtx > 0;
    final window = inUse ? runningCtx : ctxSize;
    final windowLabel = window % 1024 == 0 ? '${window ~/ 1024}K' : '$window';
    Widget tag(String label) => DecoratedBox(
      decoration: ShapeDecoration(shape: AppShape.sm,
          color: SurfaceLevel.block.colorOf(scheme)),
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: MozeStyle.gap, vertical: 4),
        child: Text(label, style: MozeStyle.time(context)),
      ),
    );

    return RefreshIndicator(
      onRefresh: _loadAll,
      child: SettingsPaneList(
        padding: const EdgeInsets.fromLTRB(16, 12, 16, 28),
        children: [
          if (isMacWorkspace)
            Padding(
              padding: const EdgeInsets.only(bottom: 12),
              child: Card(
                color: scheme.secondaryContainer,
                child: Padding(
                  padding: const EdgeInsets.all(12),
                  child: Row(
                    children: [
                      const AppIcon(Icons.computer_outlined, size: 18),
                      const SizedBox(width: 10),
                      Expanded(
                        child: Text(
                          _label(
                            context,
                            'Workspace: ${_activeWorkspace?['label'] ?? 'Mac'} · Rule settings target the active workspace.',
                            '当前工作区：${_activeWorkspace?['label'] ?? 'Mac'} · 推理引擎在本机运行，润色开关保存至当前工作区。',
                          ),
                          style: Theme.of(context).textTheme.bodySmall?.copyWith(
                                color: scheme.onSecondaryContainer,
                              ),
                        ),
                      ),
                    ],
                  ),
                ),
              ),
            ),
          if (_error != null && _error!.isNotEmpty)
            Padding(
              padding: const EdgeInsets.only(bottom: 12),
              child: Card(
                color: scheme.errorContainer,
                child: Padding(
                  padding: const EdgeInsets.all(12),
                  child: Text(
                    _error!,
                    style: TextStyle(color: scheme.onErrorContainer),
                  ),
                ),
              ),
            ),

          // Public builds expose a connector, never a process/file manager.
          if (byoOnly) _externalModelCard(context) else Card(
            key: _engineSectionKey,
            shape: AppShape.md,
            elevation: 0,
            color: SurfaceLevel.card.colorOf(scheme),
            child: Padding(
              padding: const EdgeInsets.all(MozeStyle.gutter),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  SettingsActionLine(
                    threshold: 320,
                    content: Row(children: [
                      const AppIcon(Icons.auto_awesome_outlined, size: MozeStyle.iconSize),
                      const SizedBox(width: MozeStyle.gap),
                      Expanded(child: Text(
                        _label(context, 'On-Device Fine-Tuned Model', '端侧微调模型引擎'),
                        style: MozeStyle.title(context),
                      )),
                    ]),
                    action: Semantics(liveRegion: true, child: MozeStatusLabel(
                      statusLabel,
                      tone: reachable || loading ? MozeTone.active :
                        state == 'error' ? MozeTone.error : MozeTone.neutral,
                      icon: reachable ? Icons.check_circle_outline :
                        loading ? Icons.hourglass_empty :
                        state == 'error' ? Icons.error_outline :
                        externalService ? Icons.help_outline :
                        Icons.pause_circle_outline,
                    )),
                  ),
                  if (_engineBusy || loading) ...[
                    const SizedBox(height: MozeStyle.gap),
                    LinearProgressIndicator(
                      key: const ValueKey('local-engine-progress'),
                      minHeight: 3,
                      color: scheme.primary,
                      backgroundColor: scheme.surfaceContainerHigh,
                      borderRadius: const BorderRadius.all(Radius.circular(2)),
                    ),
                  ],
                  const SizedBox(height: MozeStyle.inset),
                  Text(
                    displayedName.isNotEmpty
                      ? (reachable
                          ? _label(context, 'Active file: $displayedName', '当前模型：$displayedName')
                          : _label(context, 'Selected file: $displayedName', '已选文件：$displayedName'))
                      : !reported ? _label(context,'Model details unavailable', '模型信息暂不可用')
                      : _label(context, 'No .gguf file found yet. Import a GGUF model to run offline.',
                        '暂未检测到 .gguf 模型文件，请导入你的微调模型。'),
                    style: Theme.of(context).textTheme.bodyMedium?.copyWith(
                      color: scheme.onSurfaceVariant,
                      fontFeatures: const [FontFeature.tabularFigures()]),
                  ),
                  if (externalService) ...[
                    const SizedBox(height: MozeStyle.gap),
                    Text(
                      _label(
                        context,
                        'Port 8891 is answering, but the local engine is not running as a process managed by this app. It is an external or unknown service and cannot be stopped here.',
                        '8891 端口有服务在响应，但并非由本应用托管的本地引擎进程；这属于外部或未知服务，无法在这里停止。',
                      ),
                      key: const ValueKey('local-engine-external-hint'),
                      style: Theme.of(context).textTheme.bodySmall?.copyWith(
                        color: scheme.onSurfaceVariant,
                      ),
                    ),
                  ],
                  const SizedBox(height: MozeStyle.gap),
                  Wrap(spacing: 6, runSpacing: 6, children: [
                    if (quantization != null)
                      tag(_label(context, 'File · $quantization', '文件名 · $quantization')),
                    if (window > 0) tag(inUse
                        ? _label(context,'Context $windowLabel','上下文 $windowLabel')
                        : _label(context,'Target $windowLabel','配置 $windowLabel')),
                    if (reachable && rssMb != null && rssMb >= 0)
                      tag('RAM $rssMb MB'),
                    // Both native bundled runners request these flags. A
                    // reachable external endpoint need not support them.
                    if (reachable && _status['supported'] == true) ...[
                      tag('KV Q8'),
                      tag('Flash-Attn'),
                      tag(_label(context, 'Prefix cache', '前缀缓存')),
                    ],
                  ]),
                  const SizedBox(height: MozeStyle.gutter),
                  Wrap(
                    spacing: 10,
                    runSpacing: 10,
                    children: [
                      FilledButton.icon(
                        onPressed:
                            (_engineBusy || models.isEmpty) ? null : _startOrStopEngine,
                        icon: _engineBusy
                            ? const SizedBox.square(
                                dimension: 16,
                                child: CircularProgressIndicator(
                                    strokeWidth: 2),
                              )
                            : AppIcon(
                                managedActive
                                    ? Icons.stop
                                    : Icons.play_arrow_rounded,
                                size: 18,
                              ),
                        label: Text(managedActive
                            ? _label(context, 'Stop Engine', '停止模型')
                            : _label(context, 'Start Engine', '启动模型')),
                      ),
                      OutlinedButton.icon(
                        onPressed: _engineBusy ? null : _importModel,
                        icon: const AppIcon(Icons.file_upload_outlined,
                            size: 18),
                        label: Text(
                            _label(context, 'Import .gguf', '导入 .gguf')),
                      ),
                    ],
                  ),
                  if (models.isNotEmpty) ...[
                    const SizedBox(height: 14),
                    const Divider(height: 1),
                    const SizedBox(height: 10),
                    for (final model in models)
                      ListTile(
                        dense: true,
                        contentPadding: EdgeInsets.zero,
                        leading: Radio<String>(
                          value: '${model['path'] ?? ''}',
                          groupValue: _selectedModelPath,
                          onChanged: _engineBusy
                              ? null
                              : (val) =>
                                  setState(() => _selectedModelPath = val),
                        ),
                        title: Text(
                          '${model['name'] ?? ''}',
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                        ),
                        subtitle: Text(
                          '${model['sizeGb'] ?? '—'} GB · ${model['location'] == 'app_external' ? _label(context, 'App storage', '应用目录') : '${model['location'] ?? ''}'}',
                          style: const TextStyle(
                            fontFeatures: [FontFeature.tabularFigures()],
                          ),
                        ),
                        trailing: model['deletable'] == true
                            ? IconButton(
                                tooltip: _label(context, 'Delete', '删除'),
                                icon: const AppIcon(Icons.delete_outline,
                                    size: 18),
                                onPressed: _engineBusy
                                    ? null
                                    : () => unawaited(_deleteModel(
                                          '${model['path'] ?? ''}',
                                          '${model['name'] ?? ''}',
                                        )),
                              )
                            : null,
                        onTap: _engineBusy
                            ? null
                            : () => setState(() =>
                                _selectedModelPath = '${model['path'] ?? ''}'),
                      ),
                  ],
                ],
              ),
            ),
          ),
          const SizedBox(height: 12),
          _selfCheckCard(context, byoOnly: byoOnly, configured: byoConfigured),
          const SizedBox(height: 12),
          _dataRecipientCard(context),
          const SizedBox(height: 12),

          // Dual-mode selector
          Card(
            child: Padding(
              padding: const EdgeInsets.all(16),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  Text(
                    _label(context, 'Dual-Mode Behavior', '双形态运行模式'),
                    style: Theme.of(context)
                        .textTheme
                        .titleMedium
                        ?.copyWith(fontWeight: FontWeight.w700),
                  ),
                  const SizedBox(height: 6),
                  Text(
                    _label(
                      context,
                      'Use locally as a standalone offline friend, or let it rewrite stiff AI replies into natural human speech.',
                      '可作为离线朋友直接聊天，也能充当幕后「说人话辅助」，把其他模型的官腔回复改成自然人话。',
                    ),
                    style: Theme.of(context).textTheme.bodySmall?.copyWith(
                          color: scheme.onSurfaceVariant,
                        ),
                  ),
                  const SizedBox(height: 12),
                  SurfaceScope(
                    level: SurfaceLevel.card,
                    child: SegmentedControl<String>(
                      segments: [
                        ('both', _label(context, 'Dual', '双形态')),
                        ('humanizer', _label(context, 'Humanizer', '仅辅助')),
                        ('chat', _label(context, 'Chat', '仅聊天')),
                        ('off', _label(context, 'Off', '关闭')),
                      ],
                      value: mode,
                      onChanged: (_savingConfig || _engineBusy || (byoOnly && !byoConfigured))
                          ? null
                          : (selection) => unawaited(_setMode(selection)),
                    ),
                  ),
                  if (mode == 'chat' || mode == 'both') ...[
                    const SizedBox(height: 14),
                    FilledButton.tonalIcon(
                      onPressed:
                          _creatingBot ? null : _createOrOpenFriendBot,
                      icon: _creatingBot
                          ? const SizedBox.square(
                              dimension: 16,
                              child: CircularProgressIndicator(strokeWidth: 2),
                            )
                          : const AppIcon(Icons.smart_toy_outlined, size: 18),
                      label: Text(_label(
                        context,
                        'Create / Open "Local Friend" Bot',
                        '一键新建 / 打开「本地朋友」Bot',
                      )),
                    ),
                  ],
                ],
              ),
            ),
          ),
          const SizedBox(height: 12),

          if (mode == 'chat' || mode == 'both') ...[
            Card(
              child: Padding(
                padding: const EdgeInsets.all(16),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(_label(context, 'Coding & tool requests', '代码和工具任务'),
                        style: Theme.of(context).textTheme.titleMedium),
                    const SizedBox(height: 8),
                    Wrap(spacing: 8, runSpacing: 6, children: [
                      ChoiceChip(
                        label: Text(_label(context, 'Local only', '仅本机')),
                        selected: !delegateTasks,
                        checkmarkColor: !delegateTasks ? scheme.onSurface : null,
                        onSelected: _savingConfig || !delegateTasks
                            ? null
                            : (_) => unawaited(_saveConfig({
                                  'delegateTasks': false,
                                  'workerInstanceId': '',
                                  'workerModel': '',
                                })),
                      ),
                      ChoiceChip(
                        label: Text(_label(context, 'Auto', '允许自动选择')),
                        selected: delegateTasks && workerInstanceId.isEmpty,
                        onSelected: _savingConfig || _autoWorker == null
                            ? null
                            : (_) => unawaited(_approveWorker(_autoWorker!, auto: true)),
                      ),
                      for (final w in _availableWorkers)
                        ChoiceChip(
                          label: Text(_label(context,
                              'Only ${w['displayName']}', '只用 ${w['displayName']}')),
                          selected: delegateTasks && workerInstanceId == w['instanceId'],
                          onSelected: _savingConfig
                              ? null
                              : (_) => unawaited(_approveWorker(w, auto: false)),
                        ),
                    ]),
                    const SizedBox(height: 8),
                    Text(
                      !delegateTasks
                          ? _label(context,
                              'The local model handles chat. External tools are off.',
                              '由本机模型回答，关闭外部协同。')
                          : _worker == null
                              ? _label(context,
                                  'Worker $workerInstanceId unavailable. Pick another engine or use local chat.',
                                  '协同引擎 $workerInstanceId 不可用，请改选或切回本机。')
                              : workerApproved
                                  ? _label(context, 'Approved: $workerLabel', '已授权：$workerLabel')
                                  : _label(context,
                                      'Paused. Tap the choice above to approve $workerLabel.',
                                      '委派暂停。点选上方选项确认 $workerLabel。'),
                      style: Theme.of(context).textTheme.bodySmall,
                    ),
                  ],
                ),
              ),
            ),
            const SizedBox(height: 12),
          ],

          // Mode 2 humanizer controls
          Card(
            child: Column(
              children: [
                SwitchListTile(
                  key: const ValueKey('local-llm-auto-humanize'),
                  secondary: const AppIcon(Icons.chat_bubble_outline),
                  title: Text(_label(
                    context,
                    'Auto-humanize other models',
                    '自动帮其他模型「说人话」',
                  )),
                  subtitle: Text(_label(
                    context,
                    'Automatically rewrite stiff replies after a turn finishes while keeping originals toggleable.',
                    '其他模型回复完成后，自动润色成人话腔调，并保留一键「看原文」。',
                  )),
                  value: autoHumanize,
                  onChanged: (_savingConfig ||
                          (mode != 'humanizer' && mode != 'both'))
                      ? null
                      : (v) => unawaited(_setAutoHumanize(v)),
                ),
                const Divider(height: 1, indent: 56),
                SwitchListTile(
                  secondary: const AppIcon(Icons.shield_outlined),
                  title: Text(_label(
                    context,
                    'Protect code blocks & web links',
                    '严格保护代码块与网页链接',
                  )),
                  subtitle: Text(_label(
                    context,
                    'Freeze fenced code, commands, and URLs before rewriting prose.',
                    '改写前锁定代码、命令与链接占位符，保证参数与网址零改动。',
                  )),
                  value: preserveCode,
                  onChanged: _savingConfig
                      ? null
                      : (v) => unawaited(
                          _saveConfig({'preserveCodeAndLinks': v})),
                ),
                const Divider(height: 1, indent: 56),
                SwitchListTile(
                  secondary: const AppIcon(Icons.bolt_outlined),
                  title: Text(_label(
                    context,
                    'Stream humanized output live',
                    '流式实时输出「说人话」',
                  )),
                  subtitle: Text(_label(
                    context,
                    'Update chat bubbles token by token with KV prompt caching.',
                    '打开后气泡内逐字流式刷新，不用等整段生成完。',
                  )),
                  value: streamHumanize,
                  onChanged: _savingConfig
                      ? null
                      : (v) => unawaited(_saveConfig({'streamHumanize': v})),
                ),
                const Divider(height: 1, indent: 56),
                SwitchListTile(
                  key: const ValueKey('local-llm-allow-remote-endpoint'),
                  secondary: const AppIcon(Icons.public_outlined),
                  title: Text(_label(
                    context,
                    'Allow public HTTPS endpoint',
                    '允许公网 HTTPS 端点',
                  )),
                  subtitle: Text(_label(
                    context,
                    'Off by default. When enabled, prompts, chat history and notes may leave this device and be sent to a public HTTPS server for processing.',
                    '默认关闭。开启后，提示词、聊天记录和笔记可能离开本机，发送到公网 HTTPS 服务器处理。',
                  )),
                  value: allowRemote,
                  onChanged: (_savingConfig || !allowRemoteSupported)
                      ? null
                      : (v) => unawaited(_saveConfig(
                            {'allowRemoteEndpoint': v},
                            toast: v
                                ? _label(
                                    context,
                                    'Public HTTPS endpoint allowed. Requests may leave this device.',
                                    '已允许公网 HTTPS 端点，请求可能离开本机。',
                                  )
                                : _label(
                                    context,
                                    'Public HTTPS endpoint disabled.',
                                    '已关闭公网 HTTPS 端点。',
                                  ),
                          )),
                ),
                const Divider(height: 1, indent: 56),
                Padding(
                  padding: const EdgeInsets.fromLTRB(16, 12, 16, 12),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      Row(
                        children: [
                          Expanded(
                            child: Text(
                              _label(
                                  context, 'Context Window (KV Cache)', '上下文窗口与多轮记忆'),
                              style: Theme.of(context).textTheme.titleSmall,
                            ),
                          ),
                          if (reachable &&
                              runningCtx != null &&
                              runningCtx != ctxSize)
                            TextButton(
                              onPressed: _engineBusy
                                  ? null
                                  : () => unawaited(
                                      _startOrStopEngine(forceRestart: true)),
                              child: Text(
                                  _label(context, 'Apply & Restart', '重启生效')),
                            ),
                        ],
                      ),
                      const SizedBox(height: 8),
                      SurfaceScope(
                        level: SurfaceLevel.card,
                        child: SegmentedControl<int>(
                          segments: const [(4096, '4K'), (8192, '8K'), (16384, '16K')],
                          value: [4096, 8192, 16384].contains(ctxSize) ? ctxSize : 8192,
                          onChanged: _savingConfig
                              ? null
                              : (sel) => unawaited(_saveConfig(
                                  {'ctxSize': sel},
                                  toast: reachable
                                      ? _label(context, 'Restart engine to apply.',
                                          '已保存上下文设置，重启模型后生效')
                                      : _label(context, 'Context updated.',
                                          '已更新上下文窗口'),
                                )),
                        ),
                      ),
                      const SizedBox(height: 10),
                      Wrap(
                        spacing: 8,
                        crossAxisAlignment: WrapCrossAlignment.center,
                        children: [
                          Text(
                            _label(context, 'Humanizer context:', '辅助参考上文：'),
                            style: Theme.of(context)
                                .textTheme
                                .bodySmall
                                ?.copyWith(color: scheme.onSurfaceVariant),
                          ),
                          for (final turns in const [4, 6, 10])
                            ChoiceChip(
                              key: ValueKey('local-llm-context-$turns'),
                              label: Text(_label(
                                  context, '$turns turns', '$turns 轮')),
                              selected: humanizerCtxTurns == turns,
                              onSelected: _savingConfig
                                  ? null
                                  : (picked) {
                                      if (picked) {
                                        unawaited(_setHumanizerTurns(turns));
                                      }
                                    },
                            ),
                        ],
                      ),
                    ],
                  ),
                ),
                const Divider(height: 1, indent: 56),
                ListTile(
                  leading: const AppIcon(Icons.tune),
                  title: Text(
                      _label(context, 'Humanizer instruction', '人话改写指令')),
                  trailing: AppIcon(_showPromptEditor
                      ? Icons.expand_less
                      : Icons.expand_more),
                  onTap: () =>
                      setState(() => _showPromptEditor = !_showPromptEditor),
                ),
                if (_showPromptEditor)
                  Padding(
                    padding: const EdgeInsets.fromLTRB(16, 0, 16, 16),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: [
                        TextField(
                          controller: _promptCtl,
                          minLines: 4,
                          maxLines: 8,
                          onChanged: (_) => _promptDirty = true,
                          decoration: const InputDecoration(
                            border: OutlineInputBorder(),
                          ),
                        ),
                        const SizedBox(height: 10),
                        MozeActionRow(
                          alignment: WrapAlignment.end,
                          children: [
                            TextButton.icon(
                              onPressed: _savingConfig
                                  ? null
                                  : () {
                                _promptCtl.text = _defaultHumanizerPrompt;
                                _promptDirty = true;
                                unawaited(_saveConfig({
                                  'humanizerPrompt': _defaultHumanizerPrompt,
                                },
                                  toast: _label(context, 'Reset.', '已恢复默认指令'),
                                  onSaved: () {
                                    if (_promptCtl.text.trim() ==
                                        _defaultHumanizerPrompt) {
                                      _promptDirty = false;
                                    }
                                  },
                                ));
                              },
                              icon: const AppIcon(Icons.restart_alt, size: 16),
                              label: Text(_label(context, 'Reset', '恢复默认')),
                            ),
                            FilledButton(
                              onPressed: _savingConfig
                                  ? null
                                  : () {
                                      final prompt = _promptCtl.text.trim();
                                      unawaited(_saveConfig({
                                        'humanizerPrompt': prompt,
                                      },
                                        toast: _label(context, 'Saved.', '已保存改写指令'),
                                        onSaved: () {
                                          if (_promptCtl.text.trim() == prompt) {
                                            _promptDirty = false;
                                          }
                                        },
                                      ));
                                    },
                              child: Text(_label(context, 'Save', '保存')),
                            ),
                          ],
                        ),
                      ],
                    ),
                  ),
              ],
            ),
          ),
          const SizedBox(height: 12),

          // Live test sandbox
          Card(
            child: Padding(
              padding: const EdgeInsets.all(16),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  Row(
                    children: [
                      const AppIcon(Icons.bolt_outlined, size: 20),
                      const SizedBox(width: 8),
                      Expanded(
                        child: Text(
                          _label(context, 'Live Humanizer Test', '现场试一试「说人话」'),
                          style: Theme.of(context)
                              .textTheme
                              .titleMedium
                              ?.copyWith(fontWeight: FontWeight.w700),
                        ),
                      ),
                    ],
                  ),
                  const SizedBox(height: 10),
                  TextField(
                    controller: _testInputCtl,
                    minLines: 3,
                    maxLines: 6,
                    decoration: InputDecoration(
                      labelText:
                          _label(context, 'AI-sounding draft', '输入一段官腔 AI 回复'),
                      border: const OutlineInputBorder(),
                    ),
                  ),
                  const SizedBox(height: 10),
                  Align(
                    alignment: Alignment.centerRight,
                    child: FilledButton.icon(
                      onPressed: _testingHumanize ? null : _runLiveTest,
                      icon: _testingHumanize
                          ? const SizedBox.square(
                              dimension: 16,
                              child: CircularProgressIndicator(strokeWidth: 2),
                            )
                          : const AppIcon(Icons.auto_awesome_outlined, size: 18),
                      label: Text(_label(context, 'Humanize Now', '转成人话')),
                    ),
                  ),
                  if (_testOutput != null) ...[
                    const SizedBox(height: 12),
                    Container(
                      padding: const EdgeInsets.all(12),
                      decoration: ShapeDecoration(
                        color: SurfaceLevel.block.colorOf(scheme),
                        shape: AppShape.md,
                      ),
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.stretch,
                        children: [
                          MozeSelectableText(_testOutput!),
                          if (_testElapsedMs != null) ...[
                            const SizedBox(height: 6),
                            Text(
                              _testTokensPerSec != null
                                  ? '${_testTokensPerSec!.toStringAsFixed(1)} tok/s · ${_testElapsedMs}ms'
                                  : '${_testElapsedMs}ms',
                              textAlign: TextAlign.end,
                              style: Theme.of(context)
                                  .textTheme
                                  .labelSmall
                                  ?.copyWith(
                                    color: scheme.onSurfaceVariant,
                                    fontFeatures: const [
                                      FontFeature.tabularFigures()
                                    ],
                                  ),
                            ),
                          ],
                        ],
                      ),
                    ),
                  ],
                ],
              ),
            ),
          ),
        ],
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    if (widget.embedded) {
      return _loading && _status.isEmpty
          ? const Center(child: CircularProgressIndicator())
          : _buildBody(context);
    }
    return Scaffold(
      appBar: AppBar(
        title: Text(_label(context, 'Local Model & Humanizer', '本地模型 · 说人话助手')),
        actions: [
          IconButton(
            tooltip: _label(context, 'Refresh', '刷新'),
            icon: const AppIcon(Icons.refresh),
            onPressed: _loading ? null : _loadAll,
          ),
        ],
      ),
      body: _loading && _status.isEmpty
          ? const Center(child: CircularProgressIndicator())
          : _buildBody(context),
    );
  }
}
