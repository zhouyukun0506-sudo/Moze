import 'dart:async';
import 'dart:convert';
import 'dart:math' as math;
import 'dart:ui' as ui;

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

import 'app_icon.dart';
import 'remote_keyboard.dart';
import 'remote_edit.dart';
import 'remote_file_transfer.dart';
import 'remote_session_controls_501.dart';
import 'widgets/moze_privacy_curtain.dart';

const _frontend = MethodChannel('com.openmausbot.android/frontend');
const _desktopStream = EventChannel('com.openmausbot.android/frontend/desktop-stream');
const _desktopVideoEvents = EventChannel('com.openmausbot.android/frontend/desktop-video-events');

String _t(BuildContext context, String english, String chinese) =>
    Localizations.localeOf(context).languageCode.toLowerCase().startsWith('zh')
        ? chinese
        : english;

/// A selected Mac is a binding, not a preference. Never substitute another
/// paired device merely because a connection expired or a list was reordered.
Future<Map<String, Object?>?> chooseDesktopTarget(
    BuildContext context,
    Map<String, Object?>? workspace,
    List<Map<String, Object?>> computers, {String? displayedId}) async {
  final mode = workspace?['mode'];
  final id = workspace?['id']?.toString();
  // A one-tap shortcut is bound to the ID that was visible when tapped.
  // If the pairing changed in the meantime, never fall through to another Mac.
  if (displayedId != null) {
    final matches = computers.where((c) => c['id'] == displayedId);
    if (displayedId.isNotEmpty && (mode == 'local' || mode == 'mac' && id == displayedId) &&
        matches.length == 1 && matches.single['online'] == true) return matches.single;
    ScaffoldMessenger.maybeOf(context)?.showSnackBar(SnackBar(content: Text(_t(context,
        'Selected Mac unavailable. Check Devices.', '所选电脑暂不可用，请检查设备。'))));
    return null;
  }
  if (mode == 'mac' && id != null && id.isNotEmpty) {
    final target = computers.where((c) => c['id'] == id).firstOrNull;
    if (target?['online'] == true) return target;
  }
  if (mode != 'local' || computers.isEmpty) {
    ScaffoldMessenger.maybeOf(context)?.showSnackBar(SnackBar(
      content: Text(mode == 'local'
          ? _t(context, 'Pair a Mac in Devices first.', '请在设备页配对 Mac。')
          : _t(context, 'Selected Mac unavailable. Check Devices.',
              '当前 Mac 暂不可用，请在设备页检查连接。')),
    ));
    return null;
  }
  return showModalBottomSheet<Map<String, Object?>>(
    context: context,
    showDragHandle: true,
    builder: (sheet) => SafeArea(
      child: ListView(shrinkWrap: true, children: [
        ListTile(title: Text(_t(sheet, 'Choose a Mac', '选择要远控的 Mac'))),
        for (final computer in computers)
          if ((computer['id']?.toString() ?? '').isNotEmpty)
            ListTile(
              key: ValueKey('remote-pick-${computer['id']}'),
              title: Text('${computer['label'] ?? computer['serverName'] ?? 'Mac'}'),
              subtitle: Text(computer['online'] == true
                  ? '${computer['address'] ?? _t(sheet, 'Online', '在线')}'
                  : _t(sheet, 'Offline', '离线')),
              enabled: computer['online'] == true,
              onTap: computer['online'] == true
                  ? () => Navigator.pop(sheet, computer)
                  : null,
            ),
      ]),
    ),
  );
}

/// The embedded Mac desktop: the Mac app captures its own screen and applies
/// mouse/keyboard events; this phone page only renders frames and forwards
/// gestures through the already-paired Companion connection. No second app is
/// installed and no public listener is added.
class RemoteDesktopPage extends StatefulWidget {
  const RemoteDesktopPage({
    required this.computer,
    this.embedded = false,
    this.onExit,
    this.onOpenDevices,
    super.key,
  });

  final Map<String, Object?> computer;
  final bool embedded;
  final VoidCallback? onExit;
  final VoidCallback? onOpenDevices;

  @override
  State<RemoteDesktopPage> createState() => _RemoteDesktopPageState();
}

class _RemoteDesktopPageState extends State<RemoteDesktopPage>
    with WidgetsBindingObserver {
  final TextEditingController _keyboard = TextEditingController();
  final Map<int, Offset> _pointers = <int, Offset>{};
  final List<Map<String, Object?>> _pending = <Map<String, Object?>>[];
  final _receipts = Map<Map<String, Object?>, Completer<bool>>.identity();

  Map<String, Object?> _info = const {};
  ui.Image? _uiImage;
  Map<Object?, Object?>? _queuedFrame;
  bool _decoding = false;
  int? _textureId;
  int _streamMaxWidth = 2560;
  final _linkQuality = RemoteLinkQuality();
  final _sessionClock = Stopwatch()..start();
  bool _autoQuality = false;
  bool _privacyMask = false;
  Timer? _qualityIdle;
  String _customKey = 'tab';
  String _customModifier = '';

  static const int _targetFps = 60;
  int _frameWidth = 0;
  int _frameHeight = 0;
  int _frameSeq = 0;
  double _fps = 0;
  int? _inputRtt;
  int _generation = 0;
  bool _waitingForFrame = true;
  int? _lastJpegSeq;
  int? _unverifiedSeq;
  int? _hostAgeMs;
  int? _receivedAt;
  bool _foreground = true;
  int? _firstRenderMs;
  double? _renderIntervalMs;
  Timer? _staleVideoTimer;
  bool get _pictureReady => !_privacyMask && _streaming && !_waitingForFrame;
  Rect _imageRect = Rect.zero;
  double _viewportAspect = 9 / 16;
  bool _streaming = false;
  bool _frameBusy = false;
  bool _sendBusy = false;
  bool _infoBusy = false;
  bool _initialAutoRetried = false;
  Timer? _initialRetryTimer;
  String? _errorCode;
  String? _errorText;
  String? _hint;
  Timer? _poll;
  StreamSubscription<Object?>? _streamSub;
  StreamSubscription<Object?>? _videoEventSub;
  Timer? _streamWatchdog;
  Timer? _videoWatchdog;
  bool _streamUnsupported = false;
  bool _videoUnsupported = false;
  String _codecLabel = 'H.264';
  List<Map<String, Object?>> _windows = const [];
  final Map<String, Uint8List> _iconCache = <String, Uint8List>{};
  int _activeWindowId = 0;
  bool _fitPhoneAspect = true;
  BoxFit _fit = BoxFit.contain;
  double _zoom = 1;
  double _pinchBase = 1;
  double _pinchDistance = 0;
  Offset _pan = Offset.zero;
  bool _pinching = false;
  bool _selectingWindow = false;
  Timer? _videoRecovery;
  int _retries = 0;
  final _queuedAt = Map<Map<String, Object?>, Stopwatch>.identity();
  bool _loadingWindows = false;
  Timer? _flushTimer;
  Timer? _fpsTimer;
  int _framesThisSecond = 0;
  Offset? _press;
  bool _dragging = false;
  bool _scrolled = false;
  Offset? _scrollCentroid;
  DateTime? _lastScrollAt;
  double _scrollAccumX = 0;
  double _scrollAccumY = 0;
  DateTime? _twoFingerDownAt;
  bool _twoFingerMoved = false;
  Offset? _threeFingerStart;
  bool _threeFingerFired = false;
  DateTime? _lastTapAt;
  Offset? _lastTapPos;
  bool _trackpadMode = true;
  Offset? _cursor = const Offset(0.5, 0.5);
  String _cursorStyle = 'windows';
  String _cursorShape = 'arrow';
  bool _dragLocked = false;
  DateTime? _lastTrackpadTapAt;
  bool _doubleTapDrag = false;
  Offset? _trackpadStart;
  Offset? _holdOrigin;
  bool _movedSinceDown = false;
  bool _holdDrag = false;
  Timer? _holdTimer;
  Offset? _tapRing;
  Timer? _tapRingTimer;
  bool _hudExpanded = true;
  bool _showShortcuts = false;
  bool _showKeyboard = false;
  RemoteEditSession? _session;
  Timer? _probeTimer;
  int _probeId = 0;
  int _keySequence = 0;
  String? _target;
  bool _secure = false;
  bool _probing = false;
  bool _entering = false;
  bool _blocked = false;
  bool _liveWithoutSnapshot = false;
  final _probes = Map<Map<String, Object?>, Completer<Map?>>.identity();

  void _cancelProbe() {
    _probeTimer?.cancel();
    _probeId++;
    _probing = false;
  }

  void _closeKeyboard() {
    _cancelProbe();
    _showKeyboard = false;
    if (_session?.dirty != true && _session?.busy != true) {
      _session?.dispose();
      _session = null;
    }
  }

  void _toggleKeyboard() {
    if (!_showKeyboard && !_pictureReady) {
      ScaffoldMessenger.maybeOf(context)?.showSnackBar(SnackBar(content: Text(_t(context,
        'Waiting for a fresh frame.', '画面暂停，收到新画面后可输入。'))));
      return;
    }
    if (_showKeyboard) {
      setState(_closeKeyboard);
    } else if (_session != null) {
      setState(() => _showKeyboard = true);
    } else {
      unawaited(_openKeyboard());
    }
  }

  Future<void> _reloadEditor(RemoteEditSession session,
      {bool useLive = false}) async {
    if (_probing || _entering || session.busy) return;
    if (session.dirty) {
      final discard = await showDialog<bool>(context: context, builder: (context) => AlertDialog(
        title: Text(useLive
            ? _t(context, 'Switch to live input?', '改用实时输入？')
            : _t(context, 'Reload from Mac?', '重新读取 Mac 文字？')),
        content: Text(useLive
            ? _t(context, 'Unsynced edits will not be resent. Copy them first if needed.',
                '未同步的修改不会重发。如需保留，请先复制。')
            : _t(context, 'This replaces unsynced phone edits. Copy them first if needed.',
                '手机上未同步的修改会被替换。如需保留，请先复制。')),
        actions: [
          TextButton(onPressed: () => Navigator.pop(context, false), child: Text(_t(context, 'Cancel', '取消'))),
          TextButton(onPressed: () => Navigator.pop(context, true), child: Text(useLive
              ? _t(context, 'Use live input', '使用实时输入')
              : _t(context, 'Reload', '重载'))),
        ]));
      if (discard != true || !mounted || session != _session) return;
    }
    await _openKeyboard(forceLive: useLive);
  }

  Future<void> _macReturn(RemoteEditSession session) async {
    if (session.busy || session.paused || session.dirty || _entering || _probing) return;
    setState(() => _entering = true);
    final ok = await _sendGuarded({'type': 'key', 'key': 'return', 'checkValue': true});
    if (!mounted) return;
    setState(() => _entering = false);
    if (session != _session) return;
    if (ok) {
      setState(_closeKeyboard);
    } else {
      session.pause();
    }
  }

  Future<void> _openKeyboard({Offset? tap, bool forceLive = false}) async {
    if (!mounted || !_pictureReady) return;
    _cancelProbe();
    final ticket = _probeId;
    final event = <String, Object?>{'type': 'openEditor',
      if (tap != null) ...{'auto': true, 'x': tap.dx, 'y': tap.dy}};
    final receipt = Completer<Map?>();
    _probes[event] = receipt;
    setState(() => _probing = true);
    _queueImmediate(event);
    final info = await receipt.future.timeout(const Duration(seconds: 3), onTimeout: () => null);
    if (!mounted || ticket != _probeId) return;
    setState(() => _probing = false);
    final mode = info?['mode'];
    final target = info?['target'];
    final validTarget = target is String && target.isNotEmpty;
    if (info == null || mode == 'unavailable' ||
        (tap != null && (mode != 'sync' &&
            !(mode == 'live' && info['reason'] == 'text_unavailable' &&
              info['secure'] != true && validTarget))) ||
        (forceLive && !validTarget)) {
      if (tap == null) {
        ScaffoldMessenger.maybeOf(context)?.showSnackBar(SnackBar(
          content: Text(info == null ? _t(context, 'Mac did not confirm. Tap Keyboard to retry.', 'Mac 未响应，点键盘重试。') : _t(context, 'Click a Mac field and try again.', '请点 Mac 输入框，再打开键盘。'))));
      }
      return;
    }
    final text = info['text'];
    final start = info['start'];
    final count = info['count'];
    setState(() {
      _target = validTarget ? target : null;
      _liveWithoutSnapshot = forceLive || info['reason'] == 'text_unavailable';
      _keySequence = 0;
      _secure = info['secure'] == true;
      _blocked = false;
      _session?.dispose();
      _session = null;
      if (!forceLive && !_secure && _target != null && mode == 'sync' && text is String &&
          start is int && count is int && start >= 0 && count >= 0 && start + count <= text.length &&
          _keyboard.text.isEmpty) {
        _session = RemoteEditSession(info['app'] as String? ?? 'Mac',
            TextEditingValue(text: text, selection: TextSelection(baseOffset: start, extentOffset: start + count)),
            _sendGuarded);
      }
      _showShortcuts = false;
      _showKeyboard = true;
    });
  }

  Future<bool> _sendGuarded(Map<String, Object?> event) async {
    if (_blocked || _probing) return false;
    final target = _target;
    final secure = _secure;
    final ok = await _sendKeyboardEvent({
      ...event,
      if (target != null) ...{'target': target, 'seq': ++_keySequence},
    });
    if (mounted && !ok && target == _target) {
      if (!secure && event['type'] == 'text' && _keyboard.text.length < 48000) {
        _keyboard.text += event['text'] as String;
      }
      setState(() => _blocked = true);
    }
    return ok;
  }

  void _afterClick(Offset tap) {
    _cancelProbe();
    if (_showShortcuts || _keyboard.text.isNotEmpty || _session?.paused == true || _entering) return;
    if (_session?.dirty == true || _session?.busy == true) {
      _session?.pause();
      return;
    }
    if (_showKeyboard) setState(_closeKeyboard);
    _probeTimer = Timer(const Duration(milliseconds: 180), () => unawaited(_openKeyboard(tap: tap)));
  }

  String get _computerId => '${widget.computer['id'] ?? ''}';
  String get _label => '${widget.computer['label'] ?? widget.computer['serverName'] ?? 'Mac'}';
  bool get _screenGranted => _info['screenRecording'] == true;
  bool get _accessibilityGranted => _info['accessibility'] == true;
  bool get _permissionsReady => _screenGranted && _accessibilityGranted;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    unawaited(_loadInfo());
  }

  void _releaseActiveDrag({bool notifyUi = false}) {
    _holdTimer?.cancel();
    _holdTimer = null;
    final hadActiveDrag =
        _dragging || _holdDrag || _doubleTapDrag || _dragLocked;
    final releasePos = _cursor ?? const Offset(0.5, 0.5);
    _dragging = false;
    _holdDrag = false;
    _doubleTapDrag = false;
    _dragLocked = false;
    _press = null;
    _holdOrigin = null;
    _trackpadStart = null;
    _movedSinceDown = false;
    _scrollCentroid = null;
    _pointers.clear();
    _pinching = false;
    _lastTrackpadTapAt = null;
    _lastTapAt = null;
    _lastTapPos = null;
    if (hadActiveDrag) {
      _flushTimer?.cancel();
      _flushTimer = null;
      _discardInput();
      unawaited(_frontend.invokeMapMethod<String, Object?>(
        'sendComputerDesktopInput',
        {
          'id': _computerId,
          'events': [_mouse('up', releasePos)],
        },
      ).catchError((_) => null));
      if (notifyUi && mounted) {
        setState(() {});
      }
    }
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    _foreground = state == AppLifecycleState.resumed;
    if (_foreground) {
      if (!_infoBusy) unawaited(_loadInfo());
    } else {
      _releaseActiveDrag(notifyUi: true);
      _stop();
    }
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _releaseActiveDrag(notifyUi: false);
    _stop();
    if (_activeWindowId > 0) {
      unawaited(_frontend.invokeMethod<void>('focusComputerDesktopWindow', {
        'id': _computerId,
        'windowId': 0,
        'restore': true,
      }).catchError((_) {}));
    }
    _flushTimer?.cancel();
    _holdTimer?.cancel();
    _tapRingTimer?.cancel();
    _initialRetryTimer?.cancel();
    _uiImage?.dispose();
    _uiImage = null;
    _session?.dispose();
    _keyboard.dispose();
    super.dispose();
  }

  String _reasonLabel(String? code) {
    switch (code) {
      case 'computer_revoked':
        return _t(context, 'Pairing was revoked on the Mac', '配对已在 Mac 上被撤销');
      case 'computer_offline':
        return _t(context, 'The Mac is not reachable', '连不上这台 Mac');
      case 'computer_permission':
        return _t(context, 'The Mac did not grant this', 'Mac 没有授权这个操作');
      case 'computer_unsupported':
        return _t(context, 'The Mac Companion is too old', 'Mac 上的 Companion 版本不支持');
      case 'computer_expired':
        return _t(context, 'The pairing is no longer readable', '本机配对已失效');
      default:
        return _t(context, 'The desktop could not be read', '无法读取 Mac 桌面');
    }
  }

  Future<void> _loadInfo() async {
    if (_infoBusy || !mounted) return;
    if (_streaming) _stop();
    _retries = 0;
    setState(() {
      _infoBusy = true;
      _errorCode = null;
      _errorText = null;
      _streamUnsupported = false;
      _videoUnsupported = false;
    });
    try {
      final info = await _frontend.invokeMapMethod<String, Object?>(
          'getComputerDesktopInfo', {'id': _computerId});
      if (!mounted) return;
      setState(() {
        _info = info ?? const {};
        _infoBusy = false;
        _hint = null;
      });
      if (_permissionsReady && _info['running'] == true) {
        _start();
        unawaited(_loadWindows());
      } else {
        _stop();
      }
    } on PlatformException catch (error) {
      if (!mounted) return;
      final shouldGraceRetry =
          error.code == 'computer_offline' && !_initialAutoRetried && _info.isEmpty;
      setState(() {
        _infoBusy = false;
        _errorCode = error.code;
        _errorText = error.message ??
            _t(context, 'The Mac desktop is unavailable.', 'Mac 桌面暂不可用。');
      });
      _stop();
      if (shouldGraceRetry) {
        _initialAutoRetried = true;
        _initialRetryTimer?.cancel();
        _initialRetryTimer = Timer(const Duration(milliseconds: 1500), () {
          if (mounted) unawaited(_loadInfo());
        });
      }
    }
  }

  Future<void> _requestPermissions() async {
    try {
      final result = await _frontend.invokeMapMethod<String, Object?>(
          'requestComputerDesktopPermissions', {'id': _computerId});
      if (!mounted) return;
      setState(() => _hint = '${result?['hint'] ?? ''}');
      await _loadInfo();
    } on PlatformException catch (error) {
      if (!mounted) return;
      setState(() => _hint = error.message);
    }
  }

  Future<void> _loadWindows() async {
    if (_loadingWindows) return;
    setState(() => _loadingWindows = true);
    try {
      final result = await _frontend.invokeMapMethod<String, Object?>(
          'getComputerDesktopWindows', {'id': _computerId});
      if (!mounted || result == null) return;
      final raw = (result['windows'] as List?) ?? const [];
      final parsed = raw
          .whereType<Map>()
          .map((row) => Map<String, Object?>.from(row))
          .toList();
      for (final row in parsed) {
        final b64 = row['iconPng'];
        final bundle = '${row['bundleId'] ?? row['appName'] ?? ''}';
        if (b64 is String && b64.isNotEmpty && !_iconCache.containsKey(bundle)) {
          try {
            _iconCache[bundle] = base64Decode(b64);
          } catch (_) {}
        }
      }
      setState(() {
        _windows = parsed;
        _activeWindowId = (result['activeWindowId'] as num?)?.toInt() ?? _activeWindowId;
      });
    } on PlatformException {
      // Host Companion/Mac may not support /windows yet.
    } on MissingPluginException {
      // Ignored in tests or non-Android hosts.
    } finally {
      if (mounted) setState(() => _loadingWindows = false);
    }
  }

  Future<void> _selectWindow(int windowId, {int? pid, bool fit = false}) async {
    if (!_pictureReady || _selectingWindow) return;
    final generation = _generation;
    _selectingWindow = true;
    try {
      final reply = await _frontend.invokeMapMethod<String, Object?>(
        'focusComputerDesktopWindow',
        {
          'id': _computerId,
          'windowId': windowId,
          if (pid != null) 'pid': pid,
          if (fit && windowId > 0) 'fitAspect': _viewportAspect,
          'restore': windowId <= 0,
        },
      );
      if (!mounted || generation != _generation) return;
      if (reply == null || reply['ok'] == false || (reply['activeWindowId'] != null && reply['activeWindowId'] != windowId)) {
        throw PlatformException(code: 'window_unavailable');
      }
      setState(() {
        _activeWindowId = windowId;
        if (windowId > 0) _fitPhoneAspect = fit;
        _zoom = 1;
        _pan = Offset.zero;
      });
      if (_permissionsReady && _info['running'] == true) {
        _stop();
        _start();
      }
    } on PlatformException {
      if (!mounted || generation != _generation) return;
      ScaffoldMessenger.maybeOf(context)?.showSnackBar(SnackBar(
        content: Text(_t(context, 'Window unavailable.', '切换窗口失败。')),
        action: SnackBarAction(label: _t(context, 'Retry', '重试'), onPressed: () {
          if (mounted && generation == _generation) unawaited(_selectWindow(windowId, pid: pid, fit: fit));
        })));
    } on MissingPluginException {
      if (mounted) ScaffoldMessenger.maybeOf(context)?.showSnackBar(SnackBar(
        content: Text(_t(context, 'Update Mac Companion.', '请更新 Mac 端。'))));
    } finally {
      _selectingWindow = false;
    }
  }

  void _syncHostCursorVisibility() {
    _queueImmediate({
      'type': 'cursorConfig',
      'showHostCursor': _cursorStyle == 'host',
    });
  }

  void _setCursorStyle(String style) {
    if (_cursorStyle == style) return;
    setState(() => _cursorStyle = style);
    _syncHostCursorVisibility();
  }

  String _cursorStyleLabel(BuildContext context, [String? style]) {
    return switch (style ?? _cursorStyle) {
      'macos' => _t(context, 'macOS Cursor', 'macOS 指针'),
      'host' => _t(context, 'Native Cursor', '系统原生'),
      _ => _t(context, 'Win Cursor', 'Win 指针'),
    };
  }

  void _toggleDragLock() {
    if (!_pictureReady) return;
    final p = _cursor ?? const Offset(0.5, 0.5);
    unawaited(HapticFeedback.mediumImpact());
    if (_dragLocked) {
      _queueImmediate(_mouse('up', p));
      setState(() => _dragLocked = false);
      return;
    }
    setState(() {
      _dragLocked = true;
      _trackpadMode = true;
      _cursor ??= p;
    });
    _queueImmediate(_mouse('down', p));
  }

  void _start() {
    if (_privacyMask || _streaming || !_foreground) return;
    _streaming = true;
    _waitingForFrame = true;
    _fpsTimer?.cancel();
    _fpsTimer = Timer.periodic(const Duration(seconds: 1), (_) {
      if (!mounted) return;
      if (_textureId != null) return;
      setState(() {
        _fps = _framesThisSecond.toDouble();
        _framesThisSecond = 0;
      });
    });
    if (!_videoUnsupported) {
      unawaited(_startHardwareVideo());
    } else {
      _startStream();
    }
  }

  // Cancel held gestures, deferred editor probes and queued events together.
  // Keep the last image visible but clearly mark it as stale until a new one arrives.
  void _pauseForFrame() {
    _releaseActiveDrag();
    _discardInput();
    _waitingForFrame = true;
    _fps = 0;
    _framesThisSecond = 0;
    _renderIntervalMs = null;
    _hostAgeMs = null;
    _receivedAt = null;
  }

  void _frameReady() {
    if (!_waitingForFrame) return;
    _waitingForFrame = false;
    _syncHostCursorVisibility();
  }

  void _watchVideo() {
    _videoWatchdog?.cancel();
    _videoWatchdog = Timer(const Duration(milliseconds: 2600), _fallbackFromVideo);
  }

  Future<void> _startHardwareVideo() async {
    final generation = ++_generation;
    bool current() => mounted && _streaming && generation == _generation;
    _waitingForFrame = true;
    _videoWatchdog?.cancel();
    _videoEventSub?.cancel();
    final bitrate = switch (_streamMaxWidth) {
      1280 => 4000000,
      1920 => 7000000,
      _ => 10000000,
    };
    int? presented;
    final videoUptime = Stopwatch()..start();
    void acceptStats(Map event) {
      if (!current() || _textureId == null || event['textureId'] != _textureId) return;
      final rendered = (event['rendered'] as num?)?.toInt() ?? 0;
      if (rendered <= 0) {
        if (_pictureReady) setState(_pauseForFrame);
        return;
      }
      final receipt = (event['receivedAt'] as num?)?.toInt();
      final age = receipt == null ? 0 : (DateTime.now().millisecondsSinceEpoch - receipt).clamp(0, 1500).toInt();
      if (age >= 1500) return;
      final sequence = (event['seq'] as num?)?.toInt();
      if (sequence != null && presented != null && sequence <= presented!) return;
      _receivedAt = receipt;
      presented = sequence ?? presented;
      if (presented != null && videoUptime.elapsed >= const Duration(seconds: 5)) _retries = 0;
      _watchVideo();
      _staleVideoTimer?.cancel();
      _staleVideoTimer = Timer(Duration(milliseconds: 1500 - age), () {
        if (current() && _pictureReady) setState(_pauseForFrame);
      });
      setState(() {
        _frameWidth = (event['width'] as num?)?.toInt() ?? _frameWidth;
        _frameHeight = (event['height'] as num?)?.toInt() ?? _frameHeight;
        _frameSeq = (event['seq'] as num?)?.toInt() ?? _frameSeq;
        _firstRenderMs = (event['firstRenderMs'] as num?)?.toInt() ?? _firstRenderMs;
        _renderIntervalMs = (event['renderIntervalMs'] as num?)?.toDouble();
        _fps = (event['fps'] as num?)?.toDouble() ?? 0;
        _frameReady();
      });
    }

    Map? earlyStats;
    _watchVideo();
    try {
      _videoEventSub = _desktopVideoEvents.receiveBroadcastStream().listen(
        (event) {
          if (!current()) return;
          if (event is! Map) return;
          if (_textureId == null) {
            earlyStats = event;
          } else {
            acceptStats(event);
          }
        },
        onError: (Object error) {
          if (!current()) return;
          if (error is PlatformException &&
              const {'computer_revoked', 'computer_permission', 'computer_expired'}.contains(error.code)) {
            _stop();
            setState(() {
              _errorCode = error.code;
              _errorText = error.message ?? _reasonLabel(error.code);
            });
            return;
          }
          // A legacy host explicitly advertising no AVC should not lose a
          // working fallback every few seconds. Manual refresh always retries.
          if (error is PlatformException && error.code == 'stream_unsupported') _retries = 3;
          // Transport errors are recoverable; the replacement frame should
          // never be hidden behind the previous codec's error overlay.
          _fallbackFromVideo();
        },
        onDone: () { if (current()) _fallbackFromVideo(); },
        cancelOnError: true,
      );
      final started = await _frontend.invokeMapMethod<String, Object?>(
        'startDesktopVideo',
        {
          'id': _computerId,
          'maxWidth': _streamMaxWidth,
          'fps': _targetFps,
          'bitrate': bitrate,
        },
      );
      final tid = (started?['textureId'] as num?)?.toInt();
      if (!current()) return;
      if (tid != null) {
        setState(() {
          _textureId = tid;
          _codecLabel = 'H.264';
        });
        final pending = earlyStats;
        earlyStats = null;
        if (pending != null) acceptStats(pending);
      } else {
        if (current()) { _retries = 3; _fallbackFromVideo(); }
      }
    } on MissingPluginException {
      if (current()) { _retries = 3; _fallbackFromVideo(); }
    } on PlatformException catch (error) {
      if (current() && const {'computer_revoked','computer_permission','computer_expired'}.contains(error.code)) {
        _stop();
        setState(() { _errorCode = error.code; _errorText = error.message ?? _reasonLabel(error.code); });
        return;
      }
      if (current()) _fallbackFromVideo();
    } catch (_) {
      if (current()) _fallbackFromVideo();
    }
  }

  void _fallbackFromVideo() {
    if (!mounted || !_streaming || _videoUnsupported) return;
    _generation++;
    _pauseForFrame();
    _staleVideoTimer?.cancel();
    _videoWatchdog?.cancel();
    _videoWatchdog = null;
    _videoEventSub?.cancel();
    _videoEventSub = null;
    _videoUnsupported = true;
    unawaited(_frontend.invokeMethod<void>('stopDesktopVideo').catchError((_) {}));
    if (!mounted) return;
    setState(() {
      _textureId = null;
      _codecLabel = 'MJPEG';
      _firstRenderMs = null;
    });
    if (_streaming) {
      _startStream();
      _scheduleVideoRecovery();
    }
  }

  void _scheduleVideoRecovery() {
    _videoRecovery?.cancel();
    if (!_foreground || !_videoUnsupported || !_streaming || _retries >= 3) return;
    // Bound the disruptions on older Macs. Never interrupt an edit or drag.
    _videoRecovery = Timer(Duration(seconds: const [3, 8, 20][_retries]), () {
      if (!mounted || !_foreground || !_streaming || !_videoUnsupported) return;
      if (_showKeyboard || _pending.isNotEmpty || _sendBusy || _pointers.isNotEmpty ||
          _dragLocked || _probing || _selectingWindow || _session?.dirty == true) {
        _scheduleVideoRecovery();
        return;
      }
      _retries++;
      setState(() { _stop(); _start(); });
    });
  }

  void _watchStream({int ageMs = 0}) {
    _streamWatchdog?.cancel();
    _streamWatchdog = Timer(Duration(milliseconds: 3000 - ageMs), () {
      if (!mounted || !_streaming) return;
      if (_poll != null) {
        if (_pictureReady) setState(_pauseForFrame);
        return;
      }
      _streamUnsupported = true;
      _startPollingFallback();
    });
  }

  void _startStream() {
    _streamWatchdog?.cancel();
    _streamWatchdog = null;
    if (_streamUnsupported) {
      _startPollingFallback();
      return;
    }
    _streamSub?.cancel();
    final generation = _generation;
    bool current() => mounted && _streaming && generation == _generation;
    _watchStream();
    try {
      _streamSub = _desktopStream
          .receiveBroadcastStream({'id': _computerId, 'maxWidth': _streamMaxWidth})
          .listen(
        (event) {
          if (!current()) return;
          if (event is Map) {
            unawaited(_handleFramePayload(Map<Object?, Object?>.from(event)));
          }
        },
        onDone: () {
          if (current()) _startPollingFallback();
        },
        onError: (Object error) {
          if (!current()) return;
          _streamWatchdog?.cancel();
          _streamWatchdog = null;
          _streamSub?.cancel();
          _streamSub = null;
          if (error is MissingPluginException ||
              (error is PlatformException && error.code == 'stream_unsupported')) {
            _streamUnsupported = true;
            _startPollingFallback();
            return;
          }
          if (error is PlatformException) {
            setState(() {
              _errorCode = error.code;
              _errorText = error.message ??
                  _t(context, 'The Mac stopped sending frames.', 'Mac 停止了画面传输。');
              _streaming = false;
            });
            _stop();
            if (!const {'computer_revoked', 'computer_permission', 'computer_expired'}.contains(error.code)) unawaited(_loadInfo());
          } else {
            _startPollingFallback();
          }
        },
        cancelOnError: true,
      );
    } on MissingPluginException {
      _streamWatchdog?.cancel();
      _streamWatchdog = null;
      _streamUnsupported = true;
      _startPollingFallback();
    } catch (_) {
      _streamWatchdog?.cancel();
      _streamWatchdog = null;
      _startPollingFallback();
    }
  }

  void _startPollingFallback() {
    if (!mounted || !_streaming || _poll != null) return;
    // Invalidate asynchronous MJPEG decodes before switching transports.
    _generation++;
    _streamSub?.cancel();
    _streamSub = null;
    _streamWatchdog?.cancel();
    _queuedFrame = null;
    _decoding = false;
    setState(() {
      _pauseForFrame();
      _codecLabel = 'JPEG';
    });
    _poll = Timer.periodic(const Duration(milliseconds: 90), (_) {
      unawaited(_pollFrame());
    });
    unawaited(_pollFrame());
  }

  void _stop() {
    _qualityIdle?.cancel();
    _qualityIdle = null;
    _generation++;
    _videoRecovery?.cancel();
    _lastJpegSeq = null;
    _decoding = false;
    _frameBusy = false;
    _unverifiedSeq = null;
    _firstRenderMs = null;
    _inputRtt = null;
    _pauseForFrame();
    _staleVideoTimer?.cancel();
    _videoWatchdog?.cancel();
    _videoWatchdog = null;
    _videoEventSub?.cancel();
    _videoEventSub = null;
    if (_textureId != null || (_streaming && !_videoUnsupported)) {
      unawaited(_frontend.invokeMethod<void>('stopDesktopVideo').catchError((_) {}));
      _textureId = null;
    }
    _streamWatchdog?.cancel();
    _streamWatchdog = null;
    _streamSub?.cancel();
    _streamSub = null;
    _queuedFrame = null;
    _poll?.cancel();
    _poll = null;
    _fpsTimer?.cancel();
    _fpsTimer = null;
    _streaming = false;
    _videoUnsupported = false;
    _streamUnsupported = false;
  }

  void _cycleQuality() {
    _autoQuality = false;
    _linkQuality.reset();
    final next = switch (_streamMaxWidth) {
      2560 => 1920,
      1920 => 1280,
      _ => 2560,
    };
    setState(() => _streamMaxWidth = next);
    if (_permissionsReady && _info['running'] == true) {
      _stop();
      _start();
    }
  }

  void _togglePrivacy() {
    if (_privacyMask) {
      setState(() => _privacyMask = false);
      unawaited(_loadInfo());
      return;
    }
    // Release any held mouse button through the existing path before closing.
    _releaseActiveDrag();
    _closeKeyboard();
    _stop();
    _linkQuality.reset();
    setState(() {
      _privacyMask = true;
      _uiImage?.dispose();
      _uiImage = null;
      _frameWidth = 0;
      _frameHeight = 0;
      _tapRing = null;
    });
    if (defaultTargetPlatform == TargetPlatform.android) {
      unawaited(_pausePhoneSharing());
    }
  }

  Future<void> _pausePhoneSharing() async {
    bool paused = false;
    try {
      final answer = await _frontend.invokeMapMethod<String, Object?>(
          'pausePhoneCollaboration', const <String, Object?>{});
      paused = answer?['paused'] == true && answer?['manualClosed'] == true;
    } catch (_) {
      // Viewer stays masked even when the collaboration channel is missing.
    }
    if (!mounted || !_privacyMask || paused) return;
    ScaffoldMessenger.maybeOf(context)?.showSnackBar(SnackBar(
      content: Text(_t(context, 'Screen masked. Phone collaboration pause was not confirmed.',
          '远控已遮罩，手机协同暂停未获确认。')),
    ));
  }

  void _updateAutoQuality() {
    _qualityIdle?.cancel();
    if (!_autoQuality || !_foreground || _textureId == null || !_pictureReady) return;
    _qualityIdle = Timer(const Duration(milliseconds: 700), () {
      if (!mounted || !_autoQuality || !_foreground || !_pictureReady ||
          _textureId == null) return;
      final now = _sessionClock.elapsed;
      final next = _linkQuality.suggest(_streamMaxWidth, now,
          idle: !_showKeyboard && !_sendBusy && _pointers.isEmpty &&
              _pending.isEmpty && !_dragLocked && !_dragging &&
              !_selectingWindow && !_probing && _session?.dirty != true);
      if (next == null) return;
      _linkQuality.applied(now);
      setState(() {
        _streamMaxWidth = next;
        _stop();
        _start();
      });
    });
  }

  String _qualityLabel(BuildContext context) => switch (_streamMaxWidth) {
        1280 => _t(context, 'Smooth 720p · target 60fps', '流畅 720p · 目标 60fps'),
        1920 => _t(context, 'HD 1080p · target 60fps', '高清 1080p · 目标 60fps'),
        _ => _t(context, 'Ultra 2.5K · target 60fps', '超清 2.5K · 目标 60fps'),
      };

  Future<void> _handleFramePayload(Map<Object?, Object?> result) async {
    if (!mounted || !_streaming) return;
    final bytes = result['bytes'];
    final seq = (result['sequence'] as num?)?.toInt() ?? 0;
    if (bytes is! Uint8List) return;
    // Polling may return the very same cached image while capture is frozen.
    // Do not unlock stale input just because a duplicate arrived after timeout.
    if (seq <= 0 || (_lastJpegSeq != null && seq <= _lastJpegSeq!)) return;
    final hostAge = (result['hostAgeMs'] as num?)?.toInt();
    final receivedAt = (result['at'] as num?)?.toInt() ?? 0;
    // Only compare clocks on the same machine. Mac age excludes transit;
    // Android receipt time bounds the Dart queue and decoding delay.
    int ageMs() {
      final local = receivedAt <= 0 ? 0 : DateTime.now().millisecondsSinceEpoch - receivedAt;
      if (local < 0 || local >= 3000 || (hostAge != null && (hostAge < 0 || hostAge >= 3000))) {
        return 3000;
      }
      return local + (hostAge ?? 0);
    }
    if (ageMs() >= 3000) return;
    // Older hosts cannot attest cache age: require the sequence to advance
    // before unlocking input, rather than trusting an initial cached image.
    if (hostAge == null && _waitingForFrame) {
      _unverifiedSeq ??= _lastJpegSeq ?? seq;
      if (seq <= _unverifiedSeq!) return;
    }
    final generation = _generation;
    if (_decoding) {
      _queuedFrame = result;
      return;
    }
    _decoding = true;
    try {
      final codec = await ui.instantiateImageCodec(bytes);
      final decoded = await codec.getNextFrame().whenComplete(codec.dispose);
      if (!mounted || !_streaming || generation != _generation) {
        decoded.image.dispose();
        return;
      }
      final age = ageMs();
      if (age >= 3000) {
        decoded.image.dispose();
        return;
      }
      _watchStream(ageMs: age);
      _lastJpegSeq = seq;
      _unverifiedSeq = null;
      _hostAgeMs = hostAge;
      _receivedAt = receivedAt > 0 ? receivedAt : DateTime.now().millisecondsSinceEpoch;
      _frameReady();
      final old = _uiImage;
      setState(() {
        _uiImage = decoded.image;
        _frameWidth = decoded.image.width;
        _frameHeight = decoded.image.height;
        _frameSeq = seq;
        _framesThisSecond++;
      });
      old?.dispose();
    } catch (_) {
      // Drop corrupt or truncated network frames without breaking stream decode.
    } finally {
      if (generation == _generation) {
        _decoding = false;
        final pending = _queuedFrame;
        _queuedFrame = null;
        if (pending != null && mounted && _streaming) {
          unawaited(_handleFramePayload(pending));
        }
      }
    }
  }

  Future<void> _pollFrame() async {
    if (!mounted || _frameBusy || !_streaming) return;
    _frameBusy = true;
    final generation = _generation;
    try {
      final result = await _frontend.invokeMapMethod<String, Object?>(
          'getComputerDesktopFrame', {'id': _computerId, 'maxWidth': _streamMaxWidth});
      if (!mounted || result == null || generation != _generation) return;
      await _handleFramePayload(result);
    } on PlatformException catch (error) {
      if (!mounted || generation != _generation) return;
      setState(() {
        _errorCode = error.code;
        _errorText = error.message ??
            _t(context, 'The Mac stopped sending frames.', 'Mac 停止了画面传输。');
        _streaming = false;
      });
      _stop();
      if (!const {'computer_revoked', 'computer_permission', 'computer_expired'}.contains(error.code)) await _loadInfo();
    } finally {
      if (generation == _generation) _frameBusy = false;
    }
  }

  void _discardInput() {
    _cancelProbe();
    _session?.pause();
    if (_showKeyboard) _blocked = true;
    _queuedAt.clear();
    for (final event in _pending) {
      _probes.remove(event)?.complete(null);
      _receipts.remove(event)?.complete(false);
    }
    _pending.clear();
  }

  Future<bool> _sendKeyboardEvent(Map<String, Object?> event) {
    if (!mounted || !_streaming || _waitingForFrame) return Future.value(false);
    final receipt = Completer<bool>();
    _receipts[event] = receipt;
    _queueImmediate(event);
    return receipt.future;
  }

  void _queue(Map<String, Object?> event) {
    if (_waitingForFrame || !_streaming) return;
    _queuedAt[event] = Stopwatch()..start();
    _pending.add(event);
    _flushTimer ??= Timer(const Duration(milliseconds: 12), () {
      _flushTimer = null;
      unawaited(_flush());
    });
  }

  void _queueImmediate(Map<String, Object?> event) {
    _flushTimer?.cancel();
    _flushTimer = null;
    if (_waitingForFrame || !_streaming) return;
    _queuedAt[event] = Stopwatch()..start();
    _pending.add(event);
    unawaited(_flush());
  }

  Future<void> _flush() async {
    if (_sendBusy || _pending.isEmpty) return;
    _sendBusy = true;
    final generation = _generation;
    final inputClock = _queuedAt[_pending.first] ?? (Stopwatch()..start());
    bool isText(Map<String, Object?> e) => const {'text', 'paste', 'edit', 'openEditor'}.contains(e['type']);
    final batch = isText(_pending.first)
        ? [_pending.first]
        : _pending.takeWhile((e) => !isText(e)).take(64).toList();
    for (final event in batch) { _queuedAt.remove(event); }
    _pending.removeRange(0, batch.length);
    var applied = false;
    Map? editor;
    try {
      final res = await _frontend.invokeMapMethod<String, Object?>(
        'sendComputerDesktopInput',
        {
          'id': _computerId,
          'events': batch,
        },
      );
      if (!mounted || generation != _generation || !_pictureReady) return;
      applied = res?['ok'] == true && res?['applied'] == batch.length;
      if (res?['ok'] == true && batch.first['type'] == 'openEditor') {
        editor = res?['editor'] as Map? ?? const {'mode': 'legacy'};
      }
      if (mounted) {
        if (applied) {
          _inputRtt = inputClock.elapsedMilliseconds;
          if (_autoQuality && _inputRtt != null) {
            _linkQuality.observe(_inputRtt!, _sessionClock.elapsed);
            _updateAutoQuality();
          }
        }
        final shape = res?['cursor']?.toString().trim() ?? '';
        if (shape.isNotEmpty && shape != _cursorShape) {
          setState(() => _cursorShape = shape);
        }
      }
    } on PlatformException catch (error) {
      if (!mounted) return;
      if (error.code == 'computer_permission') {
        setState(() {
          _errorCode = error.code;
          _errorText = error.message ??
              _t(context, 'Turn on Accessibility for Moze on the Mac.',
                  '请在 Mac 上给 Moze 打开辅助功能权限。');
        });
      }
    } finally {
      var keyboardInput = false;
      for (final event in batch) {
        _probes.remove(event)?.complete(editor);
        final receipt = _receipts.remove(event);
        if (receipt != null) {
          keyboardInput = true;
          receipt.complete(applied);
        }
      }
      if (mounted && keyboardInput && !applied) {
        ScaffoldMessenger.maybeOf(context)
          ?..hideCurrentSnackBar()
          ..showSnackBar(SnackBar(content: Text(_t(context,
              'Input not confirmed. Check the Mac screen.', '未收到输入确认，请检查 Mac 画面。'))));
      }
      _sendBusy = false;
      if (_pending.isNotEmpty) {
        _flushTimer ??= Timer(const Duration(milliseconds: 12), () {
          _flushTimer = null;
          unawaited(_flush());
        });
      }
    }
  }

  Offset? _normalized(Offset local, {bool clamp = false, double margin = 0}) {
    if (_imageRect.width <= 0 || _imageRect.height <= 0) return null;
    if (!clamp &&
        (local.dx < _imageRect.left - margin ||
            local.dx > _imageRect.right + margin ||
            local.dy < _imageRect.top - margin ||
            local.dy > _imageRect.bottom + margin)) {
      return null;
    }
    final x = ((local.dx - _imageRect.left) / _imageRect.width).clamp(0.0, 1.0);
    final y = ((local.dy - _imageRect.top) / _imageRect.height).clamp(0.0, 1.0);
    return Offset(x, y);
  }

  Map<String, Object?> _mouse(String action, Offset p,
          {String button = 'left', int clickCount = 1}) =>
      {
        'type': 'mouse',
        'action': action,
        'button': button,
        if (clickCount > 1) 'clickCount': clickCount,
        'x': p.dx,
        'y': p.dy,
      };

  void _pointerDown(PointerDownEvent event) {
    if (!_pictureReady) return;
    // Yield left/right screen edge swipes to Android's system back gesture so
    // swiping back from RemoteDesktopPage never gets swallowed as a drag/click.
    if (defaultTargetPlatform == TargetPlatform.android) {
      final screenW = MediaQuery.sizeOf(context).width;
      const edgeGuard = 24.0;
      if (event.position.dx < edgeGuard ||
          event.position.dx > screenW - edgeGuard) {
        return;
      }
    }
    _pointers[event.pointer] = event.localPosition;
    if (_pointers.length == 1) {
      _press = event.localPosition;
      _dragging = false;
      _scrolled = false;
      _movedSinceDown = false;
      _trackpadStart = event.localPosition;
      _holdOrigin = event.localPosition;
      _holdDrag = false;
      _doubleTapDrag = false;
      _twoFingerDownAt = null;
      _twoFingerMoved = false;
      _threeFingerStart = null;
      _threeFingerFired = false;
      _holdTimer?.cancel();
      if (_trackpadMode) {
        final now = DateTime.now();
        if (!_dragLocked &&
            _lastTrackpadTapAt != null &&
            now.difference(_lastTrackpadTapAt!) <=
                const Duration(milliseconds: 320)) {
          _lastTrackpadTapAt = null;
          _doubleTapDrag = true;
          unawaited(HapticFeedback.selectionClick());
          final p = _cursor ?? const Offset(0.5, 0.5);
          _queueImmediate(_mouse('down', p));
        } else if (!_dragLocked) {
          _holdTimer = Timer(const Duration(milliseconds: 260), () {
            if (!mounted || _pointers.length != 1) return;
            final origin = _holdOrigin;
            final curr = _pointers.values.firstOrNull;
            if (origin != null &&
                curr != null &&
                (curr - origin).distance > 10.0) {
              return;
            }
            setState(() => _holdDrag = true);
            unawaited(HapticFeedback.mediumImpact());
            final p = _cursor ?? const Offset(0.5, 0.5);
            _queueImmediate(_mouse('down', p));
          });
        }
      }
    } else if (_pointers.length == 2) {
      _holdTimer?.cancel();
      if (_holdDrag || _doubleTapDrag) {
        _holdDrag = false;
        _doubleTapDrag = false;
        final p = _cursor;
        if (p != null) _queueImmediate(_mouse('up', p));
      }
      if (_dragging) {
        final p = _normalized(_pointers.values.first, clamp: true);
        if (p != null) _queueImmediate(_mouse('up', p));
      }
      _dragging = false;
      _scrollAccumX = 0;
      _scrollAccumY = 0;
      _pinchBase = _zoom;
      _pinchDistance = (_pointers.values.first - _pointers.values.last).distance;
      _pinching = false;
      _twoFingerDownAt = DateTime.now();
      _twoFingerMoved = false;
      _scrollCentroid = _centroid();
    } else if (_pointers.length >= 3) {
      _holdTimer?.cancel();
      _twoFingerDownAt = null;
      _threeFingerStart = _centroid();
      _threeFingerFired = false;
    }
  }

  void _pointerMove(PointerMoveEvent event) {
    if (!_pointers.containsKey(event.pointer)) return;
    _pointers[event.pointer] = event.localPosition;
    if (_pointers.length >= 3) {
      final centroid = _centroid();
      final start = _threeFingerStart;
      if (!_threeFingerFired && centroid != null && start != null) {
        final delta = centroid - start;
        if (delta.dy < -24) {
          _threeFingerFired = true;
          _scrolled = true;
          _sendShortcut('up', const ['ctrl']);
        } else if (delta.dx.abs() > 28) {
          _threeFingerFired = true;
          _scrolled = true;
          _sendShortcut('tab', const ['cmd']);
        }
      }
      return;
    }
    if (_pointers.length == 2) {
      final centroid = _centroid();
      if (centroid == null) return;
      final previous = _scrollCentroid;
      _scrollCentroid = centroid;
      final distance = (_pointers.values.first - _pointers.values.last).distance;
      if (_pinchDistance > 12 && (_pinching || (distance - _pinchDistance).abs() > 12)) {
        _scrolled = _twoFingerMoved = _pinching = true;
        setState(() {
          _zoom = (_pinchBase * distance / _pinchDistance).clamp(1.0, 5.0);
          if (previous != null) _pan += centroid - previous;
        });
        return;
      }
      if (previous != null) {
        final delta = centroid - previous;
        if ((_zoom > 1 || _fit != BoxFit.contain) && delta.distance > 0) {
          _twoFingerMoved = _scrolled = true;
          setState(() => _pan += delta);
          return;
        }
        if (delta.distance > 1.2) _twoFingerMoved = true;
        _scrollAccumX += delta.dx * 3.2;
        _scrollAccumY += delta.dy * 3.2;
        final now = DateTime.now();
        if (_lastScrollAt == null ||
            now.difference(_lastScrollAt!) >= const Duration(milliseconds: 16)) {
          final sx = _scrollAccumX.truncate();
          final sy = _scrollAccumY.truncate();
          if (sx != 0 || sy != 0) {
            _lastScrollAt = now;
            _scrollAccumX -= sx;
            _scrollAccumY -= sy;
            final p = _cursor ?? const Offset(0.5, 0.5);
            _queue({
              'type': 'scroll',
              'dx': sx,
              'dy': sy,
              'x': p.dx,
              'y': p.dy,
            });
            _scrolled = true;
          }
        }
      }
      return;
    }
    if (_pointers.length != 1 || _pinching) return;
    if (_trackpadMode) {
      final previous = _trackpadStart;
      if (previous == null || _imageRect.width <= 0) return;
      final rawDelta = event.localPosition - previous;
      _trackpadStart = event.localPosition;
      final origin = _holdOrigin ?? event.localPosition;
      final fromOrigin = (event.localPosition - origin).distance;
      if (fromOrigin > 10.0) {
        _movedSinceDown = true;
        _holdTimer?.cancel();
      } else if (rawDelta.distance > 1.2) {
        _movedSinceDown = true;
      }
      final dist = rawDelta.distance;
      final accel = dist < 3.0 ? 0.85 : (dist > 12.0 ? 1.8 : 1.2);
      final delta = rawDelta * accel;
      final current = _cursor ?? const Offset(0.5, 0.5);
      final next = Offset(
        (current.dx + delta.dx / _imageRect.width).clamp(0.0, 1.0),
        (current.dy + delta.dy / _imageRect.height).clamp(0.0, 1.0),
      );
      setState(() => _cursor = next);
      final activeDrag = _holdDrag || _doubleTapDrag || _dragLocked;
      _queue(_mouse(activeDrag ? 'drag' : 'move', next));
      return;
    }
    final p = _normalized(event.localPosition, clamp: _dragging, margin: 18);
    final start =
        _normalized(_press ?? event.localPosition, clamp: true, margin: 18);
    if (p == null || start == null) return;
    setState(() => _cursor = p);
    if (!_dragging &&
        _press != null &&
        (event.localPosition - _press!).distance > 6) {
      _dragging = true;
      _queueImmediate(_mouse('down', start));
    }
    if (_dragging) {
      _queue(_mouse('drag', p));
    }
  }

  void _showTapRing(Offset normalized) {
    _tapRingTimer?.cancel();
    setState(() => _tapRing = normalized);
    _tapRingTimer = Timer(const Duration(milliseconds: 260), () {
      if (mounted) setState(() => _tapRing = null);
    });
  }

  void _emitTapWithDoubleClickCheck(Offset target, Offset localPos) {
    final now = DateTime.now();
    final isDoubleTap = _lastTapAt != null &&
        now.difference(_lastTapAt!) <= const Duration(milliseconds: 320) &&
        _lastTapPos != null &&
        (localPos - _lastTapPos!).distance <= 28;
    _lastTapAt = isDoubleTap ? null : now;
    _lastTapPos = isDoubleTap ? null : localPos;
    _queueImmediate(_mouse('click', target, clickCount: isDoubleTap ? 2 : 1));
    _afterClick(target);
  }

  void _pointerUp(PointerEvent event) {
    if (!_pointers.containsKey(event.pointer)) return;
    if (event is PointerCancelEvent) {
      _releaseActiveDrag(notifyUi: true);
      _lastTrackpadTapAt = null;
      return;
    }
    _holdTimer?.cancel();
    final wasHold = _holdDrag || _doubleTapDrag;
    final wasDragging = _dragging;
    final moved = _movedSinceDown;
    final twoStart = _twoFingerDownAt;
    final twoMoved = _twoFingerMoved;
    final wasMultiFinger = _pointers.length >= 2;
    _pointers.remove(event.pointer);
    if (_pinching) {
      if (_pointers.isEmpty) { _pinching = false; _press = null; _trackpadStart = null; }
      return;
    }
    if (_pointers.isNotEmpty) {
      if (wasMultiFinger &&
          _pointers.length == 1 &&
          twoStart != null &&
          !twoMoved &&
          !_scrolled &&
          DateTime.now().difference(twoStart) <= const Duration(milliseconds: 260)) {
        _twoFingerDownAt = null;
        _scrolled = true;
        _rightClick();
      }
      _scrollCentroid = _centroid();
      return;
    }
    _twoFingerDownAt = null;
    _threeFingerStart = null;
    _scrollAccumX = 0;
    _scrollAccumY = 0;
    if (_trackpadMode) {
      if (wasHold) {
        final p = _cursor;
        if (p != null) _queueImmediate(_mouse('up', p));
        _lastTrackpadTapAt = null;
      } else if (_dragLocked && !_scrolled && !moved) {
        // Quick tap while drag-lock is active releases the drag cleanly.
        final p = _cursor;
        if (p != null) _queueImmediate(_mouse('up', p));
        setState(() => _dragLocked = false);
      } else if (!_dragLocked && !_scrolled && !moved) {
        _lastTrackpadTapAt = DateTime.now();
        final p = _cursor;
        if (p != null) {
          _emitTapWithDoubleClickCheck(p, event.localPosition);
        }
      } else if (moved) {
        _lastTrackpadTapAt = null;
      }
      _holdDrag = false;
      _doubleTapDrag = false;
      _holdOrigin = null;
      _trackpadStart = null;
      _movedSinceDown = false;
      _scrollCentroid = null;
      _press = null;
      return;
    }
    final p = _normalized(event.localPosition, clamp: wasDragging, margin: 18);
    final tapTarget =
        _normalized(_press ?? event.localPosition, clamp: true, margin: 18) ??
            p;
    if (p != null && wasDragging) {
      setState(() => _cursor = p);
      _queueImmediate(_mouse('up', p));
    } else if (tapTarget != null && !_scrolled) {
      setState(() => _cursor = tapTarget);
      _showTapRing(tapTarget);
      _emitTapWithDoubleClickCheck(tapTarget, _press ?? event.localPosition);
    }
    _press = null;
    _dragging = false;
    _holdOrigin = null;
    _scrollCentroid = null;
  }

  void _rightClick() {
    final p = _cursor;
    if (p == null) return;
    _queueImmediate(_mouse('click', p, button: 'right'));
  }

  Offset? _centroid() {
    if (_pointers.isEmpty) return null;
    var sum = Offset.zero;
    for (final p in _pointers.values) {
      sum += p;
    }
    return sum / _pointers.length.toDouble();
  }

  void _sendShortcut(String key, List<String> modifiers) {
    if (!_pictureReady) return;
    unawaited(HapticFeedback.selectionClick());
    _queueImmediate({
      'type': 'key',
      'key': key,
      if (modifiers.isNotEmpty) 'modifiers': modifiers,
    });
  }

  Future<void> _pastePhoneClipboard() async {
    if (!_pictureReady) return;
    final generation = _generation;
    final data = await Clipboard.getData(Clipboard.kTextPlain);
    if (generation != _generation || !_pictureReady) return;
    final text = data?.text ?? '';
    if (!mounted) return;
    if (text.isEmpty) {
      ScaffoldMessenger.maybeOf(context)?.showSnackBar(
        SnackBar(
          content: Text(_t(context, 'Phone clipboard is empty', '手机剪贴板为空')),
          duration: const Duration(milliseconds: 1400),
        ),
      );
      return;
    }
    unawaited(HapticFeedback.selectionClick());
    if (utf8.encode(jsonEncode(text)).length > 48000) {
      ScaffoldMessenger.maybeOf(context)?.showSnackBar(SnackBar(
        content: Text(_t(context, 'Paste in smaller parts or upload a file.', '内容过长，请分段粘贴或上传文件。'))));
      return;
    }
    if (!await _sendKeyboardEvent({'type': 'paste', 'text': text}) || !mounted) return;
    ScaffoldMessenger.maybeOf(context)?.showSnackBar(
      SnackBar(
        content: Text(_t(context, 'Pasted phone clipboard to Mac', '已把手机剪贴板粘贴到 Mac')),
        duration: const Duration(milliseconds: 1400),
      ),
    );
  }

  Future<void> _copyDiagnostics() async {
    await Clipboard.setData(ClipboardData(
        text: 'Mac $_label\nframe ${_frameWidth}x$_frameHeight inputSeq=$_frameSeq '
            'codec=$_codecLabel live=$_pictureReady measuredFps=$_fps '
            'targetFps=${_textureId == null ? "n/a" : _targetFps} '
            'inputRttMs=${_inputRtt ?? "n/a"} '
            'hostAgeAtSendMs=${_hostAgeMs ?? "n/a"} '
            'sinceReceiptMs=${_receivedAt == null ? "n/a" : DateTime.now().millisecondsSinceEpoch - _receivedAt!} '
            'firstRenderMs=${_firstRenderMs ?? "n/a"} '
            'renderIntervalMs=${_renderIntervalMs?.toStringAsFixed(1) ?? "n/a"}\n'
            'screenRecording=${_info['screenRecording']} '
            'accessibility=${_info['accessibility']} '
            'running=${_info['running']}'));
    if (!mounted) return;
    ScaffoldMessenger.maybeOf(context)
        ?.showSnackBar(SnackBar(content: Text(_t(context, 'Copied', '已复制'))));
  }

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final studioCanvas = Column(children: [
      Expanded(
        child: Stack(
          fit: StackFit.expand,
          children: [
            if (_privacyMask)
              MozePrivacyCurtain(onResume: _togglePrivacy)
            else
              _screen(context, scheme),
            if (!_privacyMask && (_errorText != null || !_permissionsReady))
              Positioned.fill(
                child: Container(
                  color: const Color(0xCC08090C),
                  alignment: Alignment.center,
                  padding: const EdgeInsets.fromLTRB(20, 72, 20, 20),
                  child: SingleChildScrollView(
                    child: _errorText != null
                        ? _errorBar(context, scheme)
                        : _permissionCard(context, scheme),
                  ),
                ),
              ),
            if (!_showKeyboard && !_privacyMask) Positioned(
              top: 60,
              right: 12,
              child: SafeArea(top: widget.embedded, bottom: false, child: Material(
                color: const Color(0xEA151820),
                shape: const CircleBorder(),
                child: IconButton(
                  key: const ValueKey('remote-privacy-mask'),
                  onPressed: _togglePrivacy,
                  tooltip: _t(context, 'Mask remote view and pause collaboration', '遮罩远控画面并暂停协同'),
                  icon: const AppIcon(Icons.visibility_off_outlined, size: 18, color: Colors.white70),
                ),
              )),
            ),
            if (!_showKeyboard) Positioned(
              left: 12,
              top: 8,
              right: 12,
              child: SafeArea(
                top: widget.embedded,
                bottom: false,
                child: _topHud(context),
              ),
            ),
          ],
        ),
      ),
      if (!_privacyMask) ConstrainedBox(constraints: BoxConstraints(maxHeight: math.max(60,
        MediaQuery.sizeOf(context).height - MediaQuery.viewInsetsOf(context).bottom -
        MediaQuery.paddingOf(context).vertical - 1)), child: LayoutBuilder(
          builder: (context, box) => _controlDeck(context, scheme,
              box.maxWidth - MediaQuery.paddingOf(context).horizontal),
        )),
    ]);

    if (widget.embedded) {
      final embeddedContent = Container(
        color: const Color(0xFF08090C),
        child: studioCanvas,
      );
      if (widget.onExit != null) {
        return PopScope(
          canPop: false,
          onPopInvokedWithResult: (didPop, _) {
            if (!didPop) widget.onExit?.call();
          },
          child: embeddedContent,
        );
      }
      return embeddedContent;
    }
    return Scaffold(
      backgroundColor: const Color(0xFF08090C),
      body: SafeArea(child: studioCanvas),
    );
  }

  Widget _controlDeck(BuildContext context, ColorScheme scheme, double available) {
    final large = MediaQuery.textScalerOf(context).scale(12) > 16;
    // Use the actual viewport after any outer SafeArea, not the full display.
    final narrow = available < 354;
    final compact = large || available < 370;
    void mode(bool mouse) {
      if (mouse == _trackpadMode) return;
      _releaseActiveDrag();
      setState(() => _trackpadMode = mouse);
    }

    Widget button(String key, String label, IconData icon, VoidCallback tap,
        {bool selected = false, bool iconOnly = false, bool segment = false}) {
      final foreground = selected && !segment ? const Color(0xFF101218) : Colors.white;
      return Semantics(button: true, selected: selected, child: Tooltip(
        message: label, child: InkWell(
          key: ValueKey(key), onTap: tap, borderRadius: BorderRadius.circular(12),
          child: Container(
            alignment: Alignment.center, height: 48, constraints: const BoxConstraints(minWidth: 48),
            padding: EdgeInsets.symmetric(horizontal: segment ? 0 : 2, vertical: 6),
            child: Container(
              alignment: Alignment.center,
              decoration: BoxDecoration(
                color: selected ? (segment ? const Color(0xFF303544) : const Color(0xFFE9EDF7))
                    : (segment ? Colors.transparent : const Color(0xFF1A1D26)),
                borderRadius: BorderRadius.circular(12)),
              child: iconOnly || large ? AppIcon(icon, size: 18, color: foreground)
                  : FittedBox(fit: BoxFit.scaleDown, child: Row(mainAxisSize: MainAxisSize.min, children: [
                    if (!compact && !segment && (key == 'drag-lock-toggle' || key == 'remote-shortcuts'))
                      Padding(padding: const EdgeInsets.only(right: 3), child: AppIcon(icon, color: foreground, size: 14)),
                    Text(label, maxLines: 1, style: TextStyle(fontSize: 12, fontWeight: FontWeight.w600,
                      color: segment && !selected ? Colors.white60 : foreground)),
                  ])),
            ),
          ),
        ),
      ));
    }

    final fitPhone = button('remote-fit-phone', _t(context, 'Fit phone', '适配手机'),
      Icons.stay_current_portrait_outlined, () {
        if (_selectingWindow) return;
        final next = !_fitPhoneAspect;
        if (_activeWindowId > 0 && next) {
          unawaited(_selectWindow(_activeWindowId, fit: true));
        } else {
          setState(() => _fitPhoneAspect = next);
        }
      }, selected: _fitPhoneAspect, iconOnly: true);
    final controls = Row(children: [
      Expanded(flex: 20, child: Stack(children: [
        Positioned.fill(top: 6, bottom: 6, child: DecoratedBox(decoration: BoxDecoration(
          borderRadius: BorderRadius.circular(13), color: const Color(0xFF1A1D26)))),
        Row(children: [
          Expanded(child: button('remote-mode', _t(context, 'Mouse', '鼠标'), Icons.mouse_outlined,
              () => mode(true), selected: _trackpadMode, segment: true)),
          Expanded(child: button('remote-touch', _t(context, 'Touch', '触摸'), Icons.touch_app_outlined,
              () => mode(false), selected: !_trackpadMode, segment: true)),
        ]),
      ])),
      Expanded(flex: 11, child: button('drag-lock-toggle', _dragLocked ? _t(context,'Release','释放') : _t(context,'Drag','拖拽'),
        _dragLocked ? Icons.lock_open_rounded : Icons.pan_tool_alt_outlined, _toggleDragLock, selected: _dragLocked)),
      Expanded(flex: 10, child: button('right-click', _t(context, 'Right', '右键'), Icons.ads_click, _rightClick)),
      Expanded(flex: 11, child: button('remote-shortcuts', _t(context, 'Shortcuts', '快捷'),
        Icons.bolt_rounded, () {
          unawaited(HapticFeedback.selectionClick());
          setState(() => _showShortcuts = !_showShortcuts);
        }, selected: _showShortcuts)),
      SizedBox(width: 48, child: button('remote-keyboard-toggle', _t(context,'Keyboard','键盘输入'),
        _probing ? Icons.hourglass_top : Icons.keyboard_outlined, _toggleKeyboard, iconOnly: true)),
      if (!narrow) SizedBox(width: 48, child: fitPhone),
    ]);
    return Material(color: const Color(0xFF101218), child: SafeArea(
      top: false, bottom: widget.embedded, child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 4),
        child: Column(mainAxisSize: MainAxisSize.min, children: [
          if (_showKeyboard) ...[
            Row(children: [
              Expanded(child: Align(alignment: Alignment.centerLeft, child: TextButton.icon(
                key: const ValueKey('remote-return-to-screen'), onPressed: _toggleKeyboard,
                icon: const Icon(Icons.keyboard_hide_outlined),
                label: Text(_t(context, 'Screen', '回到画面'), maxLines: 1, overflow: TextOverflow.ellipsis)))),
              TextButton(onPressed: () => _sendShortcut('escape', const []), child: const Text('Esc')),
            ]),
            Flexible(child: SingleChildScrollView(child: _keyboardDrawer(context))),
          ] else ...[
            Row(children: [
              Expanded(child: _showShortcuts ? _shortcutsStrip(context) : _runningAppsDock(context, scheme)),
              SizedBox(width: 48, child: button('remote-local-fit', _t(context, 'Display size', '显示比例'),
                Icons.fit_screen, _openFitMenu, iconOnly: true)),
              if (narrow) SizedBox(width: 48, child: fitPhone),
              SizedBox(width: 48, child: button('remote-upload', _t(context, 'Upload to Mac', '上传到 Mac'),
                Icons.upload_file_rounded, () => unawaited(pickDesktopFiles(context, _computerId, _label)), iconOnly: true)),
            ]),
            if (available >= 306)
              controls
            else
              SingleChildScrollView(
                scrollDirection: Axis.horizontal,
                child: SizedBox(width: 298, child: controls),
              ),
          ],
        ]))));
  }

  Future<void> _openFitMenu() async {
    final targetWindow = _activeWindowId;
    final generation = _generation;
    final selection = await showModalBottomSheet<String>(context: context,
      showDragHandle: true, builder: (sheet) => SafeArea(child: ListView(shrinkWrap: true, children: [
        for (final row in [('fit', _t(context, 'Fit entire screen', '完整显示'), BoxFit.contain),
          ('fill', _t(context, 'Fill screen', '填满屏幕'), BoxFit.cover),
          ('actual', '100%', BoxFit.none)])
          ListTile(key: ValueKey('fit-${row.$1}'), title: Text(row.$2),
            trailing: _fit == row.$3 && _zoom == 1 ? const Icon(Icons.check) : null,
            onTap: () => Navigator.pop(sheet, row.$1)),
        if (targetWindow > 0) ...[
          const Divider(),
          ListTile(key: const ValueKey('resize-mac-window'),
            title: Text(_t(context, 'Resize Mac window to phone', '让 Mac 窗口适配手机')),
            subtitle: _fitPhoneAspect ? Text(_t(context, 'Applied', '已适配')) : null,
            onTap: () => Navigator.pop(sheet, 'window')),
        ],
      ])));
    if (!mounted || selection == null || generation != _generation || targetWindow != _activeWindowId) return;
    if (selection == 'window') {
      if (targetWindow > 0) await _selectWindow(targetWindow, fit: true);
      return;
    }
    _releaseActiveDrag();
    setState(() {
      _fit = switch(selection) { 'fill' => BoxFit.cover, 'actual' => BoxFit.none, _ => BoxFit.contain };
      _zoom = 1;
      _pan = Offset.zero;
    });
  }

  Widget _shortcutsStrip(BuildContext context) {
    Widget chip({
      required String label,
      IconData? icon,
      required VoidCallback onTap,
      Key? key,
    }) =>
        InkWell(
          key: key,
          onTap: onTap,
          borderRadius: BorderRadius.circular(12),
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 2, vertical: 6),
            child: Ink(
              padding: const EdgeInsets.symmetric(horizontal: 10),
              decoration: BoxDecoration(
                color: const Color(0xFF1A1D26),
                borderRadius: BorderRadius.circular(12),
              ),
              child: ConstrainedBox(
                constraints: const BoxConstraints(minWidth: 28),
                child: Row(
                  mainAxisAlignment: MainAxisAlignment.center,
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    if (icon != null) ...[
                      AppIcon(icon, size: 14, color: Colors.white70),
                      const SizedBox(width: 5),
                    ],
                    Text(label, maxLines: 1, style: const TextStyle(
                      color: Colors.white,
                      fontSize: 12,
                      height: 1.2,
                      fontWeight: FontWeight.w500,
                    )),
                  ],
                ),
              ),
            ),
          ),
        );

    return SizedBox(
      height: 48,
      child: ListView(
        scrollDirection: Axis.horizontal,
        children: [
          chip(
            key: const ValueKey('shortcut-copy'),
            icon: Icons.copy_rounded,
            label: _t(context, 'Copy', '复制'),
            onTap: () => _sendShortcut('c', const ['cmd']),
          ),
          chip(
            key: const ValueKey('shortcut-paste'),
            icon: Icons.paste_rounded,
            label: _t(context, 'Paste', '粘贴'),
            onTap: () => _sendShortcut('v', const ['cmd']),
          ),
          chip(
            icon: Icons.smartphone_rounded,
            label: _t(context, 'Phone→Mac', '贴手机剪贴板'),
            onTap: () => unawaited(_pastePhoneClipboard()),
          ),
          chip(
            icon: Icons.screenshot_monitor_outlined,
            label: _t(context, 'Screenshot', '全屏截屏'),
            onTap: () => _sendShortcut('3', const ['cmd', 'shift']),
          ),
          chip(
            icon: Icons.crop_free_rounded,
            label: _t(context, 'Area Shot', '选区截屏'),
            onTap: () => _sendShortcut('4', const ['cmd', 'shift']),
          ),
          chip(
            icon: Icons.content_cut_rounded,
            label: _t(context, 'Cut', '剪切'),
            onTap: () => _sendShortcut('x', const ['cmd']),
          ),
          chip(
            icon: Icons.select_all_rounded,
            label: _t(context, 'All', '全选'),
            onTap: () => _sendShortcut('a', const ['cmd']),
          ),
          chip(
            icon: Icons.undo_rounded,
            label: _t(context, 'Undo', '撤销'),
            onTap: () => _sendShortcut('z', const ['cmd']),
          ),
          chip(
            icon: Icons.redo_rounded,
            label: _t(context, 'Redo', '重做'),
            onTap: () => _sendShortcut('z', const ['cmd', 'shift']),
          ),
          chip(
            icon: Icons.search_rounded,
            label: _t(context, 'Spotlight', '聚焦搜索'),
            onTap: () => _sendShortcut('space', const ['cmd']),
          ),
          chip(
            icon: Icons.swap_horiz_rounded,
            label: _t(context, 'Switch App', '切换应用'),
            onTap: () => _sendShortcut('tab', const ['cmd']),
          ),
          chip(
            icon: Icons.close_rounded,
            label: _t(context, 'Close', '关闭窗口'),
            onTap: () => _sendShortcut('w', const ['cmd']),
          ),
          chip(
            key: const ValueKey('shortcut-custom-501'),
            label: _customModifier.isEmpty ? _customKey : '$_customModifier+$_customKey',
            onTap: () => _sendShortcut(_customKey, _customModifier.isEmpty ? [] : [_customModifier]),
          ),
          chip(
            key: const ValueKey('shortcut-edit-501'),
            label: _t(context, 'Edit shortcut', '编辑按键'),
            onTap: () => unawaited(_editCustomShortcut()),
          ),
          chip(label: 'Esc', onTap: () => _sendShortcut('escape', const [])),
          chip(label: '↩', onTap: () => _sendShortcut('return', const [])),
          chip(label: '⌫', onTap: () => _sendShortcut('backspace', const [])),
        ],
      ),
    );
  }

  Future<void> _editCustomShortcut() async {
    var key = _customKey;
    var modifier = _customModifier;
    final save = await showDialog<bool>(context: context, builder: (context) {
      return StatefulBuilder(builder: (context, update) => AlertDialog(
        scrollable: true,
        title: Text(_t(context, 'Remote shortcut', '远控快捷键')),
        content: Column(mainAxisSize: MainAxisSize.min, children: [
          DropdownButton<String>(
            isExpanded: true,
            value: modifier,
            items: ['', 'cmd', 'ctrl', 'alt', 'shift'].map((value) =>
                DropdownMenuItem(value: value, child: Text(value.isEmpty ?
                    _t(context, 'No modifier', '无修饰键') : value))).toList(),
            onChanged: (value) => update(() => modifier = value ?? ''),
          ),
          DropdownButton<String>(
            isExpanded: true,
            value: key,
            items: ['tab', 'escape', 'left', 'right', 'up', 'down', 'c', 'v', 'z']
                .map((value) => DropdownMenuItem(value: value, child: Text(value))).toList(),
            onChanged: (value) => update(() => key = value ?? 'tab'),
          ),
        ]),
        actions: [
          TextButton(onPressed: () => Navigator.of(context).pop(false),
              child: Text(_t(context, 'Cancel', '取消'))),
          FilledButton(onPressed: () => Navigator.of(context).pop(true),
              child: Text(_t(context, 'Save', '保存'))),
        ],
      ));
    });
    if (mounted && save == true) setState(() {
      _customKey = key;
      _customModifier = modifier;
    });
  }

  Widget _topHud(BuildContext context) {
    if (!_hudExpanded) {
      return Align(
        alignment: Alignment.topRight,
        child: InkWell(
          key: const ValueKey('remote-status-expand'),
          borderRadius: BorderRadius.circular(18),
          onTap: () {
            unawaited(HapticFeedback.selectionClick());
            setState(() => _hudExpanded = true);
          },
          onLongPress: _copyDiagnostics,
          child: ConstrainedBox(
            constraints: const BoxConstraints(minHeight: 44),
            child: Center(widthFactor: 1, heightFactor: 1, child: Container(
            padding: const EdgeInsets.symmetric(horizontal: 11, vertical: 6),
            decoration: BoxDecoration(
              color: const Color(0xD4151820),
              borderRadius: BorderRadius.circular(22),
              border: Border.all(color: Colors.white.withValues(alpha: 0.10)),
            ),
            child: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                Container(
                  width: 6,
                  height: 6,
                  decoration: BoxDecoration(
                    shape: BoxShape.circle,
                    color: _streaming && !_waitingForFrame
                        ? const Color(0xFF76BBFF)
                        : const Color(0xFFFF9F0A),
                  ),
                ),
                const SizedBox(width: 6),
                Flexible(child: Text(
                  _label + ' · ' + (_privacyMask ? _t(context, 'Privacy pause', '隐私暂停') : _pictureReady ? _t(context, 'Connected', '已连接') : _t(context, 'Paused', '停帧')) +
                      (!_pictureReady ? '' :
                        ' · ${_fps.toStringAsFixed(0)}fps${_inputRtt == null ? '' : ' · RTT $_inputRtt ms'}'),
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: const TextStyle(
                    color: Colors.white,
                    fontSize: 12,
                    fontFeatures: [ui.FontFeature.tabularFigures()],
                    fontWeight: FontWeight.w500,
                  ),
                )),
                const SizedBox(width: 3),
                const AppIcon(Icons.keyboard_arrow_down_rounded,
                    size: 14, color: Colors.white70),
              ],
            ),
          ))),
        ),
      );
    }
    final compact = MediaQuery.sizeOf(context).width < 580 || MediaQuery.textScalerOf(context).scale(12) > 16;
    final statusDetail = _privacyMask ? _t(context, 'Privacy pause', '隐私暂停')
        : _frameWidth > 0 && _frameHeight > 0
        ? '$_codecLabel · ${_fps.toStringAsFixed(0)}fps'
            '${_renderIntervalMs == null ? "" : " · ${_t(context, 'Frame interval', '帧间隔')} ${_renderIntervalMs!.toStringAsFixed(1)}ms"}'
            '${_inputRtt == null ? "" : " · ${_t(context, 'Input RTT', '输入往返')} ${_inputRtt}ms"}'
        : '$_codecLabel · ${_t(context, 'Waiting for a picture', '等待画面')}';
    final status = compact ? '$statusDetail · $_label' : '$_label · $statusDetail';
    return MediaQuery.withClampedTextScaling(maxScaleFactor: 1.15, child: Container(
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
      decoration: BoxDecoration(
        color: const Color(0xEA151820),
        borderRadius: BorderRadius.circular(20),
        border: Border.all(color: Colors.white.withValues(alpha: 0.09)),
      ),
      child: Row(
        children: [
          if (widget.onExit != null || !widget.embedded) ...[
            InkWell(
              borderRadius: BorderRadius.circular(12),
              onTap: widget.onExit ?? () => Navigator.of(context).maybePop(),
              child: const Padding(
                padding: EdgeInsets.all(5),
                child: AppIcon(Icons.arrow_back_ios_new_rounded,
                    size: 15, color: Colors.white),
              ),
            ),
            const SizedBox(width: 4),
          ],
          Container(
            width: 7,
            height: 7,
            decoration: BoxDecoration(
              shape: BoxShape.circle,
              color: _streaming && !_waitingForFrame
                  ? const Color(0xFF76BBFF)
                  : const Color(0xFFFF9F0A),
            ),
          ),
          const SizedBox(width: 8),
          Expanded(
            child: Tooltip(message: '$_label · $statusDetail · ${_qualityLabel(context)}',
            child: Text(
              status,
              key: const ValueKey('remote-device-status'),
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: const TextStyle(
                color: Colors.white,
                fontSize: 12.5,
                fontWeight: FontWeight.w600,
              ),
            )),
          ),
          const SizedBox(width: 6),
          PopupMenuButton<String>(
            key: const ValueKey('cursor-style-pill'),
            tooltip: _t(context, 'Cursor style', '鼠标样式'),
            color: const Color(0xFF1A1D26),
            initialValue: _cursorStyle,
            onSelected: _setCursorStyle,
            itemBuilder: (context) => [
              PopupMenuItem(
                value: 'windows',
                child: Text(
                  _t(context, 'Windows Classic (White)', 'Windows 经典 (白色)'),
                  style: const TextStyle(color: Colors.white, fontSize: 13),
                ),
              ),
              PopupMenuItem(
                value: 'macos',
                child: Text(
                  _t(context, 'macOS Classic (Black)', 'macOS 经典 (黑色)'),
                  style: const TextStyle(color: Colors.white, fontSize: 13),
                ),
              ),
              PopupMenuItem(
                value: 'host',
                child: Text(
                  _t(context, 'Mac Native Cursor', 'Mac 系统原生指针'),
                  style: const TextStyle(color: Colors.white, fontSize: 13),
                ),
              ),
            ],
            child: Container(
              padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 5),
              decoration: BoxDecoration(
                color: Colors.white.withValues(alpha: 0.08),
                borderRadius: BorderRadius.circular(12),
              ),
              child: Text(
                compact ? switch (_cursorStyle) {
                  'macos' => 'Mac', 'host' => _t(context, 'Host', '原生'), _ => 'Win',
                } : _cursorStyleLabel(context),
                style: const TextStyle(
                  color: Colors.white,
                  fontSize: 11,
                  fontWeight: FontWeight.w600,
                ),
              ),
            ),
          ),
          const SizedBox(width: 4),
          Tooltip(
            message: _t(context, 'Quality: tap to cycle, hold for automatic',
                '画质：点击切换，长按自动'),
            child: InkWell(
            borderRadius: BorderRadius.circular(12),
            key: const ValueKey('remote-quality-501'),
            onTap: _privacyMask ? null : _cycleQuality,
            onLongPress: _privacyMask ? null : () {
              setState(() => _autoQuality = !_autoQuality);
              _linkQuality.reset();
            },
            child: Container(
              padding: const EdgeInsets.symmetric(horizontal: 9, vertical: 5),
              decoration: BoxDecoration(
                color: Colors.white.withValues(alpha: 0.08),
                borderRadius: BorderRadius.circular(12),
              ),
              child: Text(
                _autoQuality ? _t(context, 'Auto', '自动') : compact ? switch (_streamMaxWidth) {
                  1280 => '720p', 1920 => '1080p', _ => '2.5K',
                } : _qualityLabel(context),
                style: const TextStyle(
                  color: Colors.white,
                  fontSize: 11,
                  fontWeight: FontWeight.w600,
                ),
              ),
            ),
          )),
          const SizedBox(width: 4),
          InkWell(
            key: const ValueKey('remote-retry-video'),
            borderRadius: BorderRadius.circular(12),
            onTap: _infoBusy || _privacyMask ? null : () => unawaited(_loadInfo()),
            child: Tooltip(message: _t(context, 'Reconnect · Retry H.264', '重连 · 重试 H.264'),
              child: SizedBox.square(dimension: 36, child: Center(child: AppIcon(
                Icons.refresh, size: 18, color: _infoBusy ? Colors.white38 : Colors.white70)))),

          ),
          if (widget.onOpenDevices != null)
            InkWell(
              borderRadius: BorderRadius.circular(12),
              onTap: widget.onOpenDevices,
              child: const Padding(
                padding: EdgeInsets.all(5),
                child: AppIcon(Icons.tune_rounded,
                    size: 16, color: Colors.white70),
              ),
            ),
          InkWell(
            borderRadius: BorderRadius.circular(12),
            key: const ValueKey('remote-status-collapse'),
            onTap: () {
              unawaited(HapticFeedback.selectionClick());
              setState(() => _hudExpanded = false);
            },
            child: const SizedBox.square(
              dimension: 44,
              child: Center(child: AppIcon(Icons.keyboard_arrow_up_rounded,
                  size: 17, color: Colors.white70)),
            ),
          ),
        ],
      ),
    ));
  }

  Widget _screen(BuildContext context, ColorScheme scheme) {
    return LayoutBuilder(builder: (context, constraints) {
      _viewportAspect =
          (constraints.maxWidth / math.max(1.0, constraints.maxHeight))
              .clamp(0.35, 3.0);
      final aspect = _frameWidth > 0 && _frameHeight > 0
          ? _frameWidth / _frameHeight
          : 16 / 10;
      final viewport = constraints.biggest;
      final contain = math.min(viewport.width, viewport.height * aspect);
      final cover = math.max(viewport.width, viewport.height * aspect);
      final width = _zoom * switch (_fit) {
        BoxFit.cover => cover,
        BoxFit.none when _frameWidth > 0 => _frameWidth / MediaQuery.devicePixelRatioOf(context),
        _ => contain,
      };
      final height = width / aspect;
      final dx = math.max(0.0, (width - viewport.width) / 2);
      final dy = math.max(0.0, (height - viewport.height) / 2);
      _pan = Offset(_pan.dx.clamp(-dx, dx), _pan.dy.clamp(-dy, dy));
      final rect = Rect.fromCenter(center: viewport.center(Offset.zero) + _pan,
        width: width, height: height);
      _imageRect = rect;
      return Listener(
        key: const ValueKey('mac-desktop-surface'),
        behavior: HitTestBehavior.opaque,
        onPointerDown: _pointerDown,
        onPointerMove: _pointerMove,
        onPointerUp: _pointerUp,
        onPointerCancel: _pointerUp,
        child: Stack(children: [
          Positioned.fromRect(
            rect: rect,
            child: SizedBox(
              width: width,
              height: height,
              child: _textureId != null
                  ? Texture(
                      key: const ValueKey('mac-desktop-texture'),
                      textureId: _textureId!,
                      filterQuality: FilterQuality.medium,
                    )
                  : (_uiImage == null
                      ? Container(
                          color: const Color(0xFF08090C),
                          alignment: Alignment.center,
                          child: FittedBox(
                            fit: BoxFit.scaleDown,
                            child: Column(
                              mainAxisSize: MainAxisSize.min,
                              children: [
                                if (_streaming || _infoBusy)
                                  const CircularProgressIndicator(strokeWidth: 2)
                                else
                                  const AppIcon(Icons.desktop_windows_outlined,
                                      size: 40, color: Colors.white38),
                                const SizedBox(height: 10),
                                Text(
                                  _streaming
                                      ? _t(context, 'Waiting for the Mac picture…',
                                          '正在等待 Mac 画面…')
                                      : _t(context, 'The desktop stream is paused.',
                                          '桌面画面已暂停。'),
                                  style: const TextStyle(color: Colors.white54),
                                ),
                              ],
                            ),
                          ),
                        )
                      : RawImage(
                          image: _uiImage,
                          key: const ValueKey('mac-desktop-frame'),
                          fit: BoxFit.fill,
                          filterQuality: FilterQuality.medium,
                        )),
            ),
          ),
          if (_waitingForFrame && (_textureId != null || _uiImage != null))
            Positioned.fill(
              child: ColoredBox(
                color: const Color(0x9908090C),
                child: Center(
                  child: Semantics(liveRegion: true, child: Text(
                    _t(context, 'Waiting for a fresh frame · Input paused',
                        '等待新画面 · 输入已暂停'),
                    key: const ValueKey('mac-desktop-stale'),
                    style: const TextStyle(color: Colors.white70),
                  )),
                ),
              ),
            ),
          if (_pictureReady && _cursorStyle != 'host' &&
              _cursor != null &&
              (_trackpadMode || _dragging)) ...[
            Builder(builder: (context) {
              final hotspot = _cursorHotspot(_cursorShape);
              final draggingNow =
                  _holdDrag || _doubleTapDrag || _dragLocked || _dragging;
              return Positioned(
                left: rect.left + _cursor!.dx * rect.width - hotspot.dx,
                top: rect.top + _cursor!.dy * rect.height - hotspot.dy,
                child: IgnorePointer(
                  child: CustomPaint(
                    key: ValueKey('remote-cursor-$_cursorStyle-$_cursorShape'),
                    size: const Size(24, 24),
                    painter: _RemoteCursorPainter(
                      shape: _cursorShape,
                      style: _cursorStyle,
                      dragging: draggingNow,
                    ),
                  ),
                ),
              );
            }),
          ],
          if (!_trackpadMode && _tapRing != null)
            Positioned(
              left: rect.left + _tapRing!.dx * rect.width - 14,
              top: rect.top + _tapRing!.dy * rect.height - 14,
              child: IgnorePointer(
                child: Container(
                  width: 28,
                  height: 28,
                  decoration: BoxDecoration(
                    shape: BoxShape.circle,
                    color: const Color(0xFF0A84FF).withValues(alpha: 0.25),
                    border: Border.all(
                      color: const Color(0xFF69B5FF),
                      width: 2,
                    ),
                  ),
                ),
              ),
            ),
          if (!_streaming)
            Positioned(
              right: 12,
              bottom: 12,
              child: FilledButton.icon(
                onPressed: _permissionsReady ? _start : null,
                icon: const AppIcon(Icons.play_arrow_rounded, size: 18),
                label: Text(_t(context, 'Resume', '继续画面')),
              ),
            ),
        ]),
      );
    });
  }

  Widget _runningAppsDock(BuildContext context, ColorScheme scheme) {
    Widget appPill({
      required bool selected,
      required String label,
      required VoidCallback onTap,
      Widget? leading,
    }) =>
        Padding(
          padding: const EdgeInsets.fromLTRB(2, 6, 4, 6),
          child: InkWell(
            borderRadius: BorderRadius.circular(12),
            onTap: onTap,
            child: Container(
              padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
              decoration: BoxDecoration(
                color: selected
                    ? const Color(0xFF282D3B)
                    : const Color(0xFF171A22),
                borderRadius: BorderRadius.circular(12),
              ),
              child: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  if (leading != null) ...[leading, const SizedBox(width: 6)],
                  ConstrainedBox(
                    constraints: const BoxConstraints(maxWidth: 110),
                    child: Text(
                      label,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        color: selected ? Colors.white : Colors.white70,
                        fontSize: 11.5,
                        fontWeight: selected ? FontWeight.w600 : FontWeight.w500,
                      ),
                    ),
                  ),
                ],
              ),
            ),
          ),
        );

    return SizedBox(
      height: 48,
      child: Row(
        children: [
          InkWell(
            borderRadius: BorderRadius.circular(10),
            onTap: _loadingWindows ? null : () => unawaited(_loadWindows()),
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 6),
              child: AppIcon(
                Icons.refresh,
                size: 16,
                color: _loadingWindows ? Colors.white38 : Colors.white70,
              ),
            ),
          ),
          Expanded(
            child: ListView(
              scrollDirection: Axis.horizontal,
              children: [
                appPill(
                  selected: _activeWindowId == 0,
                  label: _t(context, 'Desktop', '全桌面'),
                  leading: const AppIcon(Icons.desktop_mac_outlined,
                      size: 14, color: Colors.white70),
                  onTap: () => unawaited(_selectWindow(0)),
                ),
                for (final win in _windows)
                  Builder(builder: (context) {
                    final wid = (win['windowId'] as num?)?.toInt() ?? 0;
                    final pid = (win['pid'] as num?)?.toInt();
                    final bundle = '${win['bundleId'] ?? win['appName'] ?? ''}';
                    final iconBytes = _iconCache[bundle];
                    final name = '${win['appName'] ?? win['title'] ?? 'App'}';
                    return appPill(
                      selected: _activeWindowId == wid,
                      label: _windows.where((item) => item['appName'] == name).length > 1
                          ? '$name · #$wid' : name,
                      leading: iconBytes != null
                          ? ClipRRect(
                              borderRadius: BorderRadius.circular(4),
                              child: Image.memory(
                                iconBytes,
                                width: 16,
                                height: 16,
                                fit: BoxFit.cover,
                              ),
                            )
                          : const AppIcon(Icons.apps_outlined,
                              size: 14, color: Colors.white70),
                      onTap: () => unawaited(_selectWindow(wid, pid: pid, fit: _fitPhoneAspect)),
                    );
                  }),
              ],
            ),
          ),
        ],
      ),
    );
  }

  Widget _keyboardDrawer(BuildContext context) {
    final session = _session;
    if (session != null) {
      return RemoteEditField(key: ObjectKey(session), session: session,
        loading: _probing || _entering,
        enter: () => unawaited(_macReturn(session)),
        live: () {
          if (session.paused) {
            unawaited(_reloadEditor(session, useLive: true));
          } else {
            setState(() {
              session.dispose();
              _session = null;
            });
          }
        },
        reload: () => unawaited(_reloadEditor(session)));
    }
    return Column(mainAxisSize: MainAxisSize.min, children: [
      if (_blocked) TextButton(onPressed: () => unawaited(_openKeyboard()),
        child: Text(_t(context, 'Input paused · Check target again', '输入已暂停，点此重新确认目标'))),
      if (!_blocked && _liveWithoutSnapshot && !_secure)
        Padding(
          padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 4),
          child: Text(_t(context, 'Live input · Existing Mac text isn’t shown here.',
              '实时输入 · 这里不显示 Mac 已有文字。'),
            maxLines: 2, overflow: TextOverflow.ellipsis,
            style: const TextStyle(color: Colors.white70, fontSize: 12))),
      RemoteKeyboard(
        key: ValueKey(_target),
        draft: _keyboard,
        secure: _secure,
        ready: _streaming && !_waitingForFrame && !_blocked && !_probing,
        send: _sendGuarded,
      ),
    ]);
  }

  Widget _errorBar(BuildContext context, ColorScheme scheme) {
    final isPermission = _errorCode == 'computer_permission';
    return ConstrainedBox(
      constraints: const BoxConstraints(maxWidth: 340),
      child: Container(
        decoration: BoxDecoration(
          color: const Color(0xFF161922),
          borderRadius: BorderRadius.circular(24),
          border: Border.all(color: Colors.white.withValues(alpha: 0.08)),
        ),
        padding: const EdgeInsets.fromLTRB(20, 20, 20, 18),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Container(
              width: 44,
              height: 44,
              decoration: BoxDecoration(
                color: Colors.white.withValues(alpha: 0.07),
                shape: BoxShape.circle,
              ),
              child: AppIcon(
                isPermission ? Icons.lock_outline_rounded : Icons.wifi_off_rounded,
                size: 22,
                color: isPermission ? const Color(0xFFFF9F0A) : Colors.white70,
              ),
            ),
            const SizedBox(height: 12),
            Text(
              _reasonLabel(_errorCode),
              textAlign: TextAlign.center,
              style: const TextStyle(
                color: Colors.white,
                fontSize: 16,
                fontWeight: FontWeight.w600,
              ),
            ),
            const SizedBox(height: 6),
            Text(
              isPermission
                  ? _t(context,
                      'On the Mac: System Settings → Privacy & Security → Accessibility / Screen Recording → turn on Moze.',
                      '在 Mac 上前往「系统设置 → 隐私与安全性 → 辅助功能 / 屏幕录制」允许 Moze，然后重开一次。')
                  : (_errorText ?? ''),
              textAlign: TextAlign.center,
              style: const TextStyle(
                color: Colors.white60,
                fontSize: 12.5,
                height: 1.4,
              ),
            ),
            const SizedBox(height: 16),
            Row(
              children: [
                if (isPermission) ...[
                  Expanded(
                    child: OutlinedButton(
                      onPressed: () => unawaited(_requestPermissions()),
                      style: OutlinedButton.styleFrom(
                        foregroundColor: Colors.white,
                        side: BorderSide(color: Colors.white.withValues(alpha: 0.14)),
                        shape: RoundedRectangleBorder(
                            borderRadius: BorderRadius.circular(14)),
                      ),
                      child: Text(_t(context, 'Request', '弹授权')),
                    ),
                  ),
                  const SizedBox(width: 8),
                ] else if (widget.onOpenDevices != null) ...[
                  Expanded(
                    child: OutlinedButton(
                      onPressed: widget.onOpenDevices,
                      style: OutlinedButton.styleFrom(
                        foregroundColor: Colors.white,
                        side: BorderSide(color: Colors.white.withValues(alpha: 0.14)),
                        shape: RoundedRectangleBorder(
                            borderRadius: BorderRadius.circular(14)),
                      ),
                      child: Text(_t(context, 'Network', '中继与设备')),
                    ),
                  ),
                  const SizedBox(width: 8),
                ],
                Expanded(
                  child: FilledButton(
                    onPressed: _infoBusy ? null : () => unawaited(_loadInfo()),
                    style: FilledButton.styleFrom(
                      backgroundColor: Colors.white,
                      foregroundColor: const Color(0xFF101218),
                      shape: RoundedRectangleBorder(
                          borderRadius: BorderRadius.circular(14)),
                    ),
                    child: Text(_t(context, 'Retry', '重试连接')),
                  ),
                ),
              ],
            ),
          ],
        ),
      ),
    );
  }

  Widget _permissionCard(BuildContext context, ColorScheme scheme) {
    return ConstrainedBox(
      constraints: const BoxConstraints(maxWidth: 340),
      child: Container(
        decoration: BoxDecoration(
          color: const Color(0xFF161922),
          borderRadius: BorderRadius.circular(24),
          border: Border.all(color: Colors.white.withValues(alpha: 0.08)),
        ),
        padding: const EdgeInsets.fromLTRB(20, 18, 20, 18),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              _t(context, 'Mac needs two macOS permissions',
                  'Mac 还需要两个系统权限'),
              style: const TextStyle(
                color: Colors.white,
                fontSize: 15.5,
                fontWeight: FontWeight.w600,
              ),
            ),
            const SizedBox(height: 10),
            _permissionRow(
                _screenGranted,
                _t(context, 'Screen Recording', '屏幕录制'),
                _t(context, 'Privacy & Security → Screen Recording → Moze',
                    '系统设置 → 隐私与安全性 → 屏幕录制 → Moze')),
            _permissionRow(
                _accessibilityGranted,
                _t(context, 'Accessibility', '辅助功能'),
                _t(context, 'Privacy & Security → Accessibility → Moze',
                    '系统设置 → 隐私与安全性 → 辅助功能 → Moze')),
            const SizedBox(height: 14),
            Row(children: [
              Expanded(
                child: FilledButton(
                  onPressed: () => unawaited(_requestPermissions()),
                  style: FilledButton.styleFrom(
                    backgroundColor: Colors.white,
                    foregroundColor: const Color(0xFF101218),
                    shape: RoundedRectangleBorder(
                        borderRadius: BorderRadius.circular(14)),
                  ),
                  child: Text(_t(context, 'Ask Mac', '请求授权')),
                ),
              ),
              const SizedBox(width: 8),
              Expanded(
                child: OutlinedButton(
                  onPressed: () => unawaited(_loadInfo()),
                  style: OutlinedButton.styleFrom(
                    foregroundColor: Colors.white,
                    side: BorderSide(color: Colors.white.withValues(alpha: 0.14)),
                    shape: RoundedRectangleBorder(
                        borderRadius: BorderRadius.circular(14)),
                  ),
                  child: Text(_t(context, 'Retry', '重试')),
                ),
              ),
            ]),
            if (_hint != null && _hint!.isNotEmpty)
              Padding(
                padding: const EdgeInsets.only(top: 8),
                child: Text(_hint!,
                    style: const TextStyle(
                        color: Color(0xFFFF9F0A), fontSize: 11.5)),
              ),
          ],
        ),
      ),
    );
  }

  Widget _permissionRow(bool granted, String title, String path) => Padding(
        padding: const EdgeInsets.symmetric(vertical: 2),
        child: Row(children: [
          AppIcon(granted ? Icons.check_circle : Icons.error_outline,
              size: 14, color: granted ? const Color(0xFF34C759) : Colors.orange),
          const SizedBox(width: 7),
          Expanded(
            child: Text('$title · $path',
                style: const TextStyle(color: Colors.white70, fontSize: 11.5)),
          ),
        ]),
      );


}

Offset _cursorHotspot(String shape) => switch (shape) {
      'arrow' => Offset.zero,
      'pointer' => const Offset(7, 2),
      _ => const Offset(12, 12),
    };

class _RemoteCursorPainter extends CustomPainter {
  const _RemoteCursorPainter({
    required this.shape,
    required this.style,
    this.dragging = false,
  });

  final String shape;
  final String style;
  final bool dragging;

  @override
  void paint(Canvas canvas, Size size) {
    final isWindows = style == 'windows';
    final fillColor = isWindows ? Colors.white : const Color(0xFF111318);
    final strokeColor = isWindows ? const Color(0xFF111318) : Colors.white;
    final fill = Paint()
      ..color = fillColor
      ..style = PaintingStyle.fill;
    final stroke = Paint()
      ..color = strokeColor
      ..style = PaintingStyle.stroke
      ..strokeWidth = 1.6
      ..strokeJoin = StrokeJoin.round
      ..strokeCap = StrokeCap.round;

    final hotspot = _cursorHotspot(shape);
    if (dragging) {
      canvas.drawCircle(
        hotspot == Offset.zero ? const Offset(3, 3) : hotspot,
        9,
        Paint()
          ..color = const Color(0xFF0A84FF).withValues(alpha: 0.28)
          ..style = PaintingStyle.fill,
      );
      canvas.drawCircle(
        hotspot == Offset.zero ? const Offset(3, 3) : hotspot,
        9,
        Paint()
          ..color = const Color(0xFF69B5FF)
          ..style = PaintingStyle.stroke
          ..strokeWidth = 1.4,
      );
    }

    switch (shape) {
      case 'ibeam':
        final p = Path()
          ..moveTo(8.5, 4)
          ..lineTo(15.5, 4)
          ..moveTo(12, 4)
          ..lineTo(12, 20)
          ..moveTo(8.5, 20)
          ..lineTo(15.5, 20);
        canvas.drawPath(
          p,
          Paint()
            ..color = strokeColor
            ..style = PaintingStyle.stroke
            ..strokeWidth = 3.2
            ..strokeCap = StrokeCap.round,
        );
        canvas.drawPath(
          p,
          Paint()
            ..color = fillColor
            ..style = PaintingStyle.stroke
            ..strokeWidth = 1.5
            ..strokeCap = StrokeCap.round,
        );
      case 'resizeEW':
        final p = Path()
          ..moveTo(3, 12)
          ..lineTo(7.5, 8)
          ..lineTo(7.5, 10.6)
          ..lineTo(16.5, 10.6)
          ..lineTo(16.5, 8)
          ..lineTo(21, 12)
          ..lineTo(16.5, 16)
          ..lineTo(16.5, 13.4)
          ..lineTo(7.5, 13.4)
          ..lineTo(7.5, 16)
          ..close();
        canvas.drawPath(p, fill);
        canvas.drawPath(p, stroke);
      case 'resizeNS':
        final p = Path()
          ..moveTo(12, 3)
          ..lineTo(16, 7.5)
          ..lineTo(13.4, 7.5)
          ..lineTo(13.4, 16.5)
          ..lineTo(16, 16.5)
          ..lineTo(12, 21)
          ..lineTo(8, 16.5)
          ..lineTo(10.6, 16.5)
          ..lineTo(10.6, 7.5)
          ..lineTo(8, 7.5)
          ..close();
        canvas.drawPath(p, fill);
        canvas.drawPath(p, stroke);
      case 'resizeNWSE':
        canvas.save();
        canvas.translate(12, 12);
        canvas.rotate(0.785398);
        canvas.translate(-12, -12);
        final p = Path()
          ..moveTo(3, 12)
          ..lineTo(7.5, 8)
          ..lineTo(7.5, 10.6)
          ..lineTo(16.5, 10.6)
          ..lineTo(16.5, 8)
          ..lineTo(21, 12)
          ..lineTo(16.5, 16)
          ..lineTo(16.5, 13.4)
          ..lineTo(7.5, 13.4)
          ..lineTo(7.5, 16)
          ..close();
        canvas.drawPath(p, fill);
        canvas.drawPath(p, stroke);
        canvas.restore();
      case 'resizeNESW':
        canvas.save();
        canvas.translate(12, 12);
        canvas.rotate(-0.785398);
        canvas.translate(-12, -12);
        final p = Path()
          ..moveTo(3, 12)
          ..lineTo(7.5, 8)
          ..lineTo(7.5, 10.6)
          ..lineTo(16.5, 10.6)
          ..lineTo(16.5, 8)
          ..lineTo(21, 12)
          ..lineTo(16.5, 16)
          ..lineTo(16.5, 13.4)
          ..lineTo(7.5, 13.4)
          ..lineTo(7.5, 16)
          ..close();
        canvas.drawPath(p, fill);
        canvas.drawPath(p, stroke);
        canvas.restore();
      case 'pointer':
        final p = Path()
          ..moveTo(6.5, 2)
          ..lineTo(6.5, 13)
          ..lineTo(4, 10.5)
          ..lineTo(2.5, 12)
          ..lineTo(7, 19.5)
          ..lineTo(15.5, 19.5)
          ..lineTo(17, 11)
          ..lineTo(15, 9.5)
          ..lineTo(13, 10)
          ..lineTo(11, 9.5)
          ..lineTo(9.5, 10)
          ..lineTo(9.5, 2)
          ..close();
        canvas.drawPath(p, fill);
        canvas.drawPath(p, stroke);
      case 'openHand':
      case 'closedHand':
        final r = RRect.fromRectAndRadius(
          Rect.fromCenter(
            center: const Offset(12, 13),
            width: shape == 'closedHand' ? 11 : 13,
            height: shape == 'closedHand' ? 10 : 13,
          ),
          const Radius.circular(4),
        );
        canvas.drawRRect(r, fill);
        canvas.drawRRect(r, stroke);
      case 'crosshair':
        final p = Path()
          ..moveTo(12, 4)
          ..lineTo(12, 20)
          ..moveTo(4, 12)
          ..lineTo(20, 12);
        canvas.drawPath(
          p,
          Paint()
            ..color = strokeColor
            ..style = PaintingStyle.stroke
            ..strokeWidth = 3.0
            ..strokeCap = StrokeCap.round,
        );
        canvas.drawPath(
          p,
          Paint()
            ..color = fillColor
            ..style = PaintingStyle.stroke
            ..strokeWidth = 1.4
            ..strokeCap = StrokeCap.round,
        );
      case 'notAllowed':
        canvas.drawCircle(const Offset(12, 12), 7.5, fill);
        canvas.drawCircle(
          const Offset(12, 12),
          7.5,
          Paint()
            ..color = const Color(0xFFFF453A)
            ..style = PaintingStyle.stroke
            ..strokeWidth = 2.0,
        );
        canvas.drawLine(
          const Offset(7, 17),
          const Offset(17, 7),
          Paint()
            ..color = const Color(0xFFFF453A)
            ..strokeWidth = 2.0
            ..strokeCap = StrokeCap.round,
        );
      default:
        // Classic crisp arrow pointer with exact hotspot at (0, 0).
        final path = Path()
          ..moveTo(0, 0)
          ..lineTo(0, 17)
          ..lineTo(4.5, 13.2)
          ..lineTo(7.8, 20.5)
          ..lineTo(10.5, 19.3)
          ..lineTo(7.2, 12.1)
          ..lineTo(12.6, 12.1)
          ..close();
        canvas.drawPath(path, fill);
        canvas.drawPath(path, stroke);
    }
  }

  @override
  bool shouldRepaint(covariant _RemoteCursorPainter oldDelegate) =>
      oldDelegate.shape != shape ||
      oldDelegate.style != style ||
      oldDelegate.dragging != dragging;
}
