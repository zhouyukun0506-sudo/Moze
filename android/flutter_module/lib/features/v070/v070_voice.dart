// Moze 0.7.0 F8 voice service: real system speech recognition + TTS, stale
// callback protection, barge-in, lifecycle/route stop, text fallback.
import 'dart:async';

import 'package:flutter/widgets.dart';

import 'action_schedule_700.dart';
import 'delegation_voice_700.dart';
import 'v070_platform.dart';

String _voiceLocaleTag() {
  final locale = WidgetsBinding.instance.platformDispatcher.locale;
  final lang = locale.languageCode.isEmpty ? 'zh' : locale.languageCode;
  return locale.countryCode != null && locale.countryCode!.isNotEmpty
      ? '$lang-${locale.countryCode}'
      : lang;
}

class MozeV070VoiceService extends ChangeNotifier with WidgetsBindingObserver {
  MozeV070VoiceService._();
  static final MozeV070VoiceService shared = MozeV070VoiceService._();

  final MozeVoiceController controller = MozeVoiceController();
  StreamSubscription<Map<String, Object?>>? _sub;
  bool _initialized = false;
  bool _disposed = false;

  bool micGranted = false;
  bool speechAuthorized = false;
  bool speechAvailable = false;
  bool onDeviceAvailable = false;
  bool requiresNetworkConsent = false;
  bool supportsButtonBargeIn = true;
  bool supportsNaturalBargeIn = false;
  bool localTtsOnly = true;
  bool busyStarting = false;
  bool sessionActive = false;
  bool nativeListening = false;
  bool textOnly = false;
  bool allowNetworkConsent = false;
  String? engine;
  String? error;
  String? notice;
  double level = 0;
  String? _nativeSessionId;
  int _seq = 0;
  int _sessionEpoch = 0;
  bool _nativeStarting = false;
  String? _sessionDraftWorkspace;

  MozeVoiceSnapshot get snapshot => controller.snapshot;
  bool get speaking => snapshot.phase == MozeVoicePhase.speaking;
  bool get listening =>
      snapshot.phase == MozeVoicePhase.listening ||
      snapshot.phase == MozeVoicePhase.transcribing;
  bool get active =>
      snapshot.phase != MozeVoicePhase.idle &&
      snapshot.phase != MozeVoicePhase.ended;

  void _ensureInit() {
    if (_initialized) return;
    _initialized = true;
    MozeV070Native.init();
    WidgetsBinding.instance.addObserver(this);
    _sub = MozeV070Native.rawEvents.listen((event) {
      if (event['type'] == 'speech') _onNativeSpeech(event);
    });
  }

  Future<void> refreshPermission() async {
    _ensureInit();
    final res = await MozeV070Native.instance.speechPermission(request: false);
    _applyPermission(res);
    notifyListeners();
  }

  void _applyPermission(Map<String, Object?> res) {
    micGranted = res['micGranted'] == true;
    speechAuthorized = res['speechAuthorized'] !=
        false; // Android has no separate speech permission.
    speechAvailable = res['speechAvailable'] == true;
    onDeviceAvailable = res['onDeviceAvailable'] == true;
    requiresNetworkConsent = res['requiresNetworkConsent'] == true;
    supportsButtonBargeIn = res['supportsButtonBargeIn'] != false;
    supportsNaturalBargeIn = res['supportsNaturalBargeIn'] == true;
    localTtsOnly = res['localTtsOnly'] != false;
    engine = res['engine'] as String?;
  }

  Future<bool> start({
    bool textOnly = false,
    bool allowNetwork = false,
    MozeActionDraft? resumeDraft,
  }) async {
    _ensureInit();
    if (busyStarting || _nativeStarting) return false;
    final requestEpoch = _sessionEpoch;
    busyStarting = true;
    error = null;
    notice = null;
    notifyListeners();
    try {
      final perm =
          await MozeV070Native.instance.speechPermission(request: true);
      _applyPermission(perm);
      if (perm['micGranted'] != true) {
        error = '未授予麦克风权限，请在系统设置中允许后重试';
        notice = '无法开始连续语音';
        notifyListeners();
        return false;
      }
      if (perm['speechAuthorized'] == false ||
          perm['speechAvailable'] != true) {
        error = '当前设备没有可用的语音识别服务；可在下方继续用文字改口';
        notice = '语音识别不可用，已保留文字入口';
        notifyListeners();
        return false;
      }
      if (perm['requiresNetworkConsent'] == true && !allowNetwork) {
        requiresNetworkConsent = true;
        error = '本机离线语音识别不可用；系统识别服务可能联网并产生系统服务流量。未同意前不会上传语音，请允许或改用文字。';
        notice = '需要你确认语音服务去向';
        notifyListeners();
        return false;
      }
      if (requestEpoch != _sessionEpoch) return false;
      return await _startNativeTurn(
        textOnly: textOnly,
        allowNetwork: allowNetwork,
        resumeDraft: resumeDraft ?? controller.snapshot.draft,
      );
    } finally {
      busyStarting = false;
      notifyListeners();
    }
  }

  Future<bool> _startNativeTurn({
    required bool textOnly,
    required bool allowNetwork,
    MozeActionDraft? resumeDraft,
  }) async {
    if (_nativeStarting) return false;
    _nativeStarting = true;
    final startEpoch = _sessionEpoch;
    final sid = 'v070_${DateTime.now().microsecondsSinceEpoch}_${++_seq}';
    // Ignore any late callbacks from the previous native turn while starting.
    _nativeSessionId = null;
    try {
      final res = await MozeV070Native.instance.speechStart(
        sessionId: sid,
        locale: _voiceLocaleTag(),
        textOnly: textOnly,
        allowNetwork: allowNetwork,
      );
      // A stop can happen while the native engine is starting. Stop the late
      // native session instead of resurrecting voice after the user stopped.
      if (startEpoch != _sessionEpoch) {
        final lateSid = res['sessionId'] as String? ?? sid;
        if (res['ok'] == true) {
          await MozeV070Native.instance
              .speechStop(lateSid, reason: 'stale_start');
        }
        return false;
      }
      if (res['ok'] != true) {
        final code = res['code'] as String? ?? 'engine_unavailable';
        if (code == 'network_consent_required' || code == 'consent_required') {
          requiresNetworkConsent = true;
          error = (res['error'] as String?) ?? '系统语音识别需要联网同意';
        } else if (code == 'permission_denied') {
          error = '未授予麦克风或语音识别权限';
        } else {
          error = (res['error'] as String?) ?? '无法启动语音识别';
        }
        notice = '语音未开始';
        sessionActive = false;
        _nativeSessionId = null;
        notifyListeners();
        return false;
      }
      _nativeSessionId = res['sessionId'] as String? ?? sid;
      sessionActive = true;
      nativeListening = true;
      this.textOnly = textOnly;
      this.allowNetworkConsent = allowNetwork;
      engine = res['engine'] as String? ?? engine;
      onDeviceAvailable = res['onDevice'] == true;
      error = null;
      notice = textOnly ? '正在听取（仅出文字，不朗读）' : '正在听取（不保存原始录音）';
      level = 0;
      controller.start(textOnly: textOnly, resumeDraft: resumeDraft);
      _sessionDraftWorkspace ??= resumeDraft?.workspace ?? 'local';
      notifyListeners();
      return true;
    } finally {
      _nativeStarting = false;
    }
  }

  void _onNativeSpeech(Map<String, Object?> event) {
    final sid = event['sessionId'] as String?;
    if (!sessionActive ||
        sid == null ||
        _nativeSessionId == null ||
        sid != _nativeSessionId) {
      // Stale callbacks from an interrupted turn/session never write back.
      return;
    }
    final kind = event['event'] as String? ?? '';
    switch (kind) {
      case 'ready':
        nativeListening = true;
        notice = textOnly ? '正在听取（仅出文字）' : '正在听取（不保存原始录音）';
        break;
      case 'level':
        final v = event['level'];
        if (v is num) level = v.toDouble().clamp(0.0, 1.0);
        notifyListeners();
        return;
      case 'partial':
        final text = event['text'] as String? ?? '';
        if (text.isNotEmpty) {
          nativeListening = true;
          controller.onPartial(text, turnId: controller.snapshot.turnId);
          notice = '转写中…';
        }
        break;
      case 'final':
        nativeListening = false;
        level = 0;
        final text = (event['text'] as String? ?? '').trim();
        if (text.isEmpty) {
          notice = '没有听清，请再说一次';
          unawaited(stop(reason: 'no_match', keepDraft: true));
          return;
        }
        controller.onFinal(text,
            turnId: controller.snapshot.turnId,
            tzOffsetMinutes: DateTime.now().timeZoneOffset.inMinutes);
        notice = controller.snapshot.notice;
        notifyListeners();
        // Text-only continues the same voice session without speaking; the
        // user can keep correcting or press the fixed stop button.
        unawaited(textOnly ? _continueListeningNative() : _speakSummary());
        return;
      case 'speakStart':
        notice = '正在朗读摘要（可随时打断）';
        notifyListeners();
        return;
      case 'speakDone':
        if (event['interrupted'] == true || event['cancelled'] == true) return;
        level = 0;
        if (!sessionActive || textOnly) {
          notice = '已朗读完成';
          notifyListeners();
          return;
        }
        // Continuous conversation: after reading back, listen for the next
        // correction on the same draft.
        unawaited(_continueListeningNative());
        return;
      case 'error':
        final code = event['error'] as String? ?? 'speech_error';
        final recoverable = event['recoverable'] == true;
        final ttsError = code == 'tts_error' || code.startsWith('tts_error_');
        error = ttsError
            ? '系统朗读不可用，候选仍保留'
            : switch (code) {
                'permission_denied' => '麦克风权限已撤销，语音已停止',
                'network_error' || 'server_error' => '系统语音服务网络异常，语音已停止；可改用文字继续',
                'no_match' || 'speech_timeout' => '没有听清，请重试或继续用文字改口',
                'tts_unavailable' => '本机朗读不可用，候选仍保留',
                _ => '语音识别出错（$code）',
              };
        notice = recoverable ? '这一轮没有听清' : '语音已安全停止';
        // Recovery happens through explicit user action or text so errors can't loop.
        unawaited(stop(reason: code, keepDraft: true));
        return;
      case 'stopped':
        final reason = event['reason'] as String? ?? 'user';
        sessionActive = false;
        nativeListening = false;
        _nativeSessionId = null;
        level = 0;
        controller.onRouteChange(reason);
        notice = controller.snapshot.notice;
        error = switch (reason) {
          'permission_denied' || 'revoked' => '麦克风权限已撤销，语音已停止',
          _ => null,
        };
        notifyListeners();
        return;
    }
    notifyListeners();
  }

  String _spokenSummary() {
    final d = controller.snapshot.draft;
    if (d == null) return '已记录，但还没有生成可执行草案。';
    final tz = d.tzOffsetMinutes;
    final parts = <String>[];
    if (d.startAtMs != null) {
      parts.add(
          '${mozeFormatLocalTime(d.startAtMs!, tz, date: true)} ${mozeFormatLocalTime(d.startAtMs!, tz)}');
    } else if (d.deadlineAtMs != null) {
      parts.add(
          '截止 ${mozeFormatLocalTime(d.deadlineAtMs!, tz, date: true)} ${mozeFormatLocalTime(d.deadlineAtMs!, tz)}');
    }
    parts.add(d.title);
    if (d.location != null && d.location!.trim().isNotEmpty)
      parts.add('地点 ${d.location}');
    if (d.earlyArrivalMinutes != null)
      parts.add('提前 ${d.earlyArrivalMinutes} 分钟到');
    if (d.travelMinutes != null) {
      final tl = mozeActionTimeline(d);
      if (tl != null) parts.add('${mozeFormatLocalTime(tl.departAtMs, tz)} 出发');
    }
    if (d.followUpAtMs != null) {
      parts.add(
          '${mozeFormatLocalTime(d.followUpAtMs!, tz)} ${d.followUpCondition ?? "条件跟进"}');
    }
    if (d.needsConfirm) parts.add('还有信息需要你确认');
    return '已更新草案：${parts.join('，')}。你可以继续说改口，例如改到四点，地点不变；确认前不会执行。';
  }

  Future<void> _speakSummary() async {
    final sid = _nativeSessionId;
    if (sid == null || !sessionActive) return;
    final res = await MozeV070Native.instance.speak(
      sessionId: sid,
      text: _spokenSummary(),
      locale: _voiceLocaleTag(),
    );
    if (!sessionActive || _nativeSessionId != sid) {
      await MozeV070Native.instance.stopSpeaking(sid);
      return;
    }
    if (res['ok'] != true) {
      error = (res['error'] as String?) ?? '系统朗读不可用，候选仍保留';
      notice = '朗读不可用，可继续用文字改口';
      // Do not hang in "speaking"; stop recognition session but keep draft.
      await stop(reason: 'tts_unavailable', keepDraft: true);
    }
  }

  Future<void> _continueListeningNative() async {
    if (!sessionActive || _nativeStarting) return;
    final ok = await _startNativeTurn(
      textOnly: textOnly,
      allowNetwork: allowNetworkConsent,
      resumeDraft: controller.snapshot.draft,
    );
    if (!ok && active) {
      // Native engine can't continue: stop safely; the candidate remains.
      await stop(reason: 'engine_unavailable', keepDraft: true);
    }
  }

  /// Button barge-in while reading: stop TTS immediately and keep listening
  /// for the correction on the same draft/session.
  Future<void> interruptSpeaking() async {
    if (!sessionActive || _nativeStarting) return;
    final sid = _nativeSessionId;
    Map<String, Object?>? stopResult;
    if (sid != null) {
      stopResult = await MozeV070Native.instance.stopSpeaking(sid);
    }
    if (!sessionActive ||
        _nativeSessionId != sid ||
        stopResult?['stale'] == true) {
      return;
    }
    if (controller.snapshot.phase == MozeVoicePhase.speaking) {
      controller.interruptSpeech();
    }
    if (!sessionActive) return;
    final ok = await _startNativeTurn(
      textOnly: textOnly,
      allowNetwork: allowNetworkConsent,
      resumeDraft: controller.snapshot.draft,
    );
    if (!ok) await stop(reason: 'interrupt_failed', keepDraft: true);
    notifyListeners();
  }

  Future<void> stop({String reason = 'user', bool keepDraft = true}) async {
    final sid = _nativeSessionId;
    _sessionEpoch++;
    sessionActive = false;
    nativeListening = false;
    _nativeSessionId = null;
    level = 0;
    if (sid != null) {
      await MozeV070Native.instance.speechStop(sid, reason: reason);
    }
    if (keepDraft) {
      controller.stop(reason: reason);
    } else {
      controller.clear();
    }
    notice = controller.snapshot.notice;
    notifyListeners();
  }

  /// Text fallback / correction entry: updates the same draft without audio.
  Future<void> sendTextCorrection(String text, {int? tzOffsetMinutes}) async {
    _ensureInit();
    final trimmed = text.trim();
    if (trimmed.isEmpty) return;
    if (sessionActive) await stop(reason: 'text_continue', keepDraft: true);
    if (!active) {
      controller.start(textOnly: true, resumeDraft: controller.snapshot.draft);
    }
    controller.onFinal(trimmed,
        turnId: controller.snapshot.turnId,
        tzOffsetMinutes:
            tzOffsetMinutes ?? DateTime.now().timeZoneOffset.inMinutes);
    textOnly = true;
    error = null;
    notice = controller.snapshot.notice;
    notifyListeners();
  }

  void clearCandidate() {
    if (sessionActive) unawaited(stop(reason: 'clear', keepDraft: false));
    controller.clear();
    error = null;
    notice = null;
    level = 0;
    notifyListeners();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed && _initialized) {
      unawaited(refreshPermission());
    }
    if (!sessionActive && !active) return;
    if (state == AppLifecycleState.paused ||
        state == AppLifecycleState.hidden ||
        state == AppLifecycleState.detached) {
      unawaited(stop(reason: 'background', keepDraft: true));
    }
  }

  void onLeaveComposer() {
    if (sessionActive || active) {
      unawaited(stop(reason: 'workspace_changed', keepDraft: true));
    }
  }

  @override
  void dispose() {
    if (_disposed) return;
    _disposed = true;
    WidgetsBinding.instance.removeObserver(this);
    unawaited(_sub?.cancel());
    super.dispose();
  }
}
