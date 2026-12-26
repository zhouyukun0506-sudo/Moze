import 'dart:async';
import 'dart:convert';
import 'dart:math' as math;
import 'dart:ui' as ui;

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

import 'app_icon.dart';
import 'features/v070/island_shell_700.dart';
import 'remote_keyboard.dart';
import 'remote_two_finger_gesture.dart';
import 'remote_edit.dart';
import 'remote_file_transfer.dart';
import 'remote_session_controls_501.dart';
import 'widgets/moze_privacy_curtain.dart';
import 'widgets/moze_liquid_surface.dart';
import 'workspace_scope.dart';
import 'core/moze_diagnostics_log.dart';

const _frontend = MethodChannel('com.openmausbot.android/frontend');
const _desktopStream =
    EventChannel('com.openmausbot.android/frontend/desktop-stream');
const _desktopVideoEvents =
    EventChannel('com.openmausbot.android/frontend/desktop-video-events');

String _t(BuildContext context, String english, String chinese) =>
    Localizations.localeOf(context).languageCode.toLowerCase().startsWith('zh')
        ? chinese
        : english;

/// A selected Mac is a binding, not a preference. Never substitute another
/// paired device merely because a connection expired or a list was reordered.
Future<Map<String, Object?>?> chooseDesktopTarget(BuildContext context,
    Map<String, Object?>? workspace, List<Map<String, Object?>> computers,
    {String? displayedId}) async {
  final mode = workspace?['mode'];
  final id = workspace?['id']?.toString();
  // A one-tap shortcut is bound to the ID that was visible when tapped.
  // If the pairing changed in the meantime, never fall through to another Mac.
  if (displayedId != null) {
    final matches = computers.where((c) => c['id'] == displayedId);
    if (displayedId.isNotEmpty &&
        (mode == 'local' || mode == 'mac' && id == displayedId) &&
        matches.length == 1 &&
        matches.single['online'] == true) return matches.single;
    ScaffoldMessenger.maybeOf(context)?.showSnackBar(SnackBar(
        content: Text(_t(context, 'Selected Mac unavailable. Check Devices.',
            '所选电脑暂不可用，请检查设备。'))));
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
              title: Text(
                  '${computer['label'] ?? computer['serverName'] ?? 'Mac'}'),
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
  /// Open remote desktop pages in this process (switch preview impact).
  static int activeSessions = 0;
  const RemoteDesktopPage({
    required this.computer,
    this.embedded = false,
    this.onExit,
    this.onOpenDevices,
    this.clock,
    super.key,
  });

  final Map<String, Object?> computer;
  final bool embedded;
  final VoidCallback? onExit;
  final VoidCallback? onOpenDevices;

  /// Monotonic session time used for input latency and link-quality windows.
  /// Defaults to the page's own stopwatch; tests can pass a replayable clock.
  @visibleForTesting
  final Duration Function()? clock;

  @override
  State<RemoteDesktopPage> createState() => _RemoteDesktopPageState();
}

class _RemoteDesktopPageState extends State<RemoteDesktopPage>
    with WidgetsBindingObserver {
  final TextEditingController _keyboard = TextEditingController();
  final Map<int, Offset> _pointers = <int, Offset>{};
  final List<Map<String, Object?>> _pending = <Map<String, Object?>>[];
  final _receipts = Map<Map<String, Object?>, Completer<bool>>.identity();
  final _frameImage = ValueNotifier<ui.Image?>(null);
  late final RemoteLinkStatus _linkStatus = RemoteLinkStatus();
  bool _inputNoticeCooling = false;
  Timer? _inputNoticeCooldown;
  Timer? _statusTick;
  int _flushToken = 0;
  int _activeFlush = 0;
  List<Map<String, Object?>>? _inFlightBatch;
  bool _controlRevoked = false;
  bool _sessionMayHoldInput = false;
  bool _inputSessionRegistered = false;
  String _inputSession = '';
  // The accepted picture and all queued input must belong to the same input
  // session. A frame from a previous switch/reconnect never unlocks input.
  String _frameSession = '';
  bool _sessionHasFrame = false;
  Size? _metricsSize;
  static const _inputRequestTimeout = Duration(seconds: 12);

  Map<String, Object?> _info = const {};
  Map<Object?, Object?>? _queuedFrame;
  bool _decoding = false;
  int? _textureId;
  int _streamMaxWidth = 2560;
  final _linkQuality = RemoteLinkQuality();
  final _sessionClock = Stopwatch()..start();
  Duration get _now => widget.clock?.call() ?? _sessionClock.elapsed;
  bool _autoQuality = false;
  int? _lastVideoSeq;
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
  bool _keyboardPannable = false;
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
  Offset _pan = Offset.zero;
  bool _pinching = false;
  TwoFingerGestureTracker? _twoFingerTracker;
  bool _multiTouchHold = false;
  int _textFailStreak = 0;
  bool _selectingWindow = false;
  Timer? _videoRecovery;
  int _retries = 0;
  final _queuedAt = Map<Map<String, Object?>, Duration>.identity();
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
  bool _hudExpanded = false;
  bool _windowsOpen = false;
  bool _showShortcuts = false;
  bool _showKeyboard = false;
  int _inlineUploadSession = 0;
  List<Map>? _inlineUploadFiles;
  String? _inlineUploadResumePendingId;
  bool _uploadCollapsed = false;
  bool _uploadIslandRegistered = false;
  bool _pickingUploadFiles = false;
  Timer? _backgroundStopTimer;
  MozeRemoteTransferSnapshot? _transferSnapshot;
  final FocusNode _statusExpandFocus =
      FocusNode(debugLabel: 'remote-status-expand');
  final FocusNode _statusPanelFocus =
      FocusNode(debugLabel: 'remote-status-panel');
  final FocusNode _uploadActionFocus =
      FocusNode(debugLabel: 'remote-upload-action');
  RemoteEditSession? _session;
  Timer? _probeTimer;
  Timer? _editorReads;
  int _probeId = 0;

  Future<RemoteEditorSnapshot?> _readEditor() async {
    final target = _target;
    final seq = _keySequence;
    final id = _computerId;
    final generation = _generation;
    final session = _session;
    if (target == null ||
        _secure ||
        !_inputReady ||
        !_foreground ||
        _probing ||
        _entering ||
        session == null ||
        session.paused) return null;
    try {
      final response = await _frontend
          .invokeMapMethod<String, Object?>('sendComputerDesktopInput', {
        'id': id,
        'events': [
          {'type': 'readEditor', 'target': target, 'seq': seq},
        ]
      }).timeout(const Duration(seconds: 2));
      if (!mounted ||
          !_inputReady ||
          !_foreground ||
          _secure ||
          _target != target ||
          _generation != generation ||
          _computerId != id ||
          seq != _keySequence ||
          _session != session ||
          _probing ||
          _entering) return null;
      final result = classifyRemoteInputOutcome(response, 1);
      return result.full
          ? RemoteEditorSnapshot.parse(result.editor, target, seq)
          : null;
    } on PlatformException catch (error) {
      if (mounted &&
          session == _session &&
          generation == _generation &&
          _isControlError(error)) {
        _handleControlFailure(error);
      }
      return null;
    } catch (_) {
      return null;
    }
  }

  void _watchEditor() {
    _editorReads?.cancel();
    final session = _session;
    if (session == null || session.read == null) return;
    _editorReads = Timer.periodic(const Duration(milliseconds: 650), (_) {
      if (_showKeyboard &&
          !_sendBusy &&
          _pending.isEmpty &&
          !_blocked &&
          !_entering &&
          _session == session) unawaited(session.refresh());
    });
  }

  int _keySequence = 0;
  String? _target;
  bool _secure = false;
  bool _probing = false;
  bool _entering = false;
  RemoteEditSession? _returnPending;
  double? _keyboardAnchor;
  bool _blocked = false;
  bool _liveWithoutSnapshot = false;
  final _probes = Map<Map<String, Object?>, Completer<Map?>>.identity();

  void _cancelProbe() {
    _probeTimer?.cancel();
    _probeId++;
    _returnPending = null;
    _probing = false;
  }

  void _closeKeyboard() {
    _cancelProbe();
    _showKeyboard = false;
    _editorReads?.cancel();
    if (_session?.dirty != true &&
        _session?.busy != true &&
        _session?.composing != true) {
      _session?.dispose();
      _session = null;
    }
  }

  void _toggleKeyboard() {
    if (_showKeyboard) {
      setState(_closeKeyboard);
      return;
    }
    if (!_controlAvailable) {
      _notifyControlBlocked();
      return;
    }
    if (!_pictureReady) {
      ScaffoldMessenger.maybeOf(context)?.showSnackBar(SnackBar(
          content: Text(
              _t(context, 'Waiting for a fresh frame.', '画面暂停，收到新画面后可输入。'))));
      return;
    }
    if (_session != null) {
      setState(() => _showKeyboard = true);
      _watchEditor();
    } else {
      unawaited(_openKeyboard());
    }
  }

  Future<void> _reloadEditor(RemoteEditSession session,
      {bool useLive = false}) async {
    if (_probing || _entering || session.busy) return;
    if (session.dirty) {
      final discard = await showDialog<bool>(
          context: context,
          builder: (context) => AlertDialog(
                  title: Text(useLive
                      ? _t(context, 'Switch to live input?', '改用实时输入？')
                      : _t(context, 'Reload from Mac?', '重新读取 Mac 文字？')),
                  content: Text(useLive
                      ? _t(
                          context,
                          'Unsynced edits will not be resent. Copy them first if needed.',
                          '未同步的修改不会重发。如需保留，请先复制。')
                      : _t(
                          context,
                          'This replaces unsynced phone edits. Copy them first if needed.',
                          '手机上未同步的修改会被替换。如需保留，请先复制。')),
                  actions: [
                    TextButton(
                        onPressed: () => Navigator.pop(context, false),
                        child: Text(_t(context, 'Cancel', '取消'))),
                    TextButton(
                        onPressed: () => Navigator.pop(context, true),
                        child: Text(useLive
                            ? _t(context, 'Use live input', '使用实时输入')
                            : _t(context, 'Reload', '重载'))),
                  ]));
      if (discard != true || !mounted || session != _session) return;
    }
    await _openKeyboard(forceLive: useLive);
  }

  Future<void> _macReturn(RemoteEditSession session) async {
    if (!_inputReady ||
        !_foreground ||
        _blocked ||
        _probing ||
        _entering ||
        session != _session ||
        !_showKeyboard ||
        _returnPending != null ||
        session.composing ||
        session.paused ||
        session.awaitingMac) return;
    final ticket = _probeId;
    final generation = _generation;
    final target = _target;
    final value = session.controller.value;
    setState(() => _returnPending = session);
    final confirmed = await session.confirmForReturn();
    if (!mounted || _returnPending != session) return;
    setState(() => _returnPending = null);
    if (session != _session ||
        ticket != _probeId ||
        generation != _generation ||
        target != _target ||
        !_showKeyboard ||
        !_inputReady ||
        !_foreground ||
        _blocked ||
        _probing ||
        session.paused ||
        value != session.controller.value) return;
    if (!confirmed || session.dirty || session.busy || session.awaitingMac) {
      ScaffoldMessenger.maybeOf(context)?.showSnackBar(SnackBar(
          content: Text(_t(context, 'Text not confirmed. Return was not sent.',
              '文字还未确认，未发送回车。'))));
      return;
    }
    setState(() => _entering = true);
    final ok = await _sendGuarded({
      'type': 'key',
      'key': 'return',
      'checkValue': true,
      if (session.revision != null) 'revision': session.revision
    });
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
    if (!_controlAvailable) {
      _notifyControlBlocked();
      return;
    }
    _cancelProbe();
    final ticket = _probeId;
    final event = <String, Object?>{
      'type': 'openEditor',
      if (tap != null) ...{'auto': true, 'x': tap.dx, 'y': tap.dy}
    };
    final receipt = Completer<Map?>();
    _probes[event] = receipt;
    setState(() => _probing = true);
    _queueImmediate(event);
    final info = await receipt.future
        .timeout(const Duration(seconds: 3), onTimeout: () => null);
    if (!mounted || ticket != _probeId) return;
    setState(() => _probing = false);
    final mode = info?['mode'];
    final target = info?['target'];
    final validTarget = target is String && target.isNotEmpty;
    if (info == null ||
        mode == 'unavailable' ||
        (tap != null &&
            (mode != 'sync' &&
                !(mode == 'live' &&
                    info['reason'] == 'text_unavailable' &&
                    info['secure'] != true &&
                    validTarget))) ||
        (forceLive && !validTarget)) {
      if (tap == null) {
        ScaffoldMessenger.maybeOf(context)?.showSnackBar(SnackBar(
            content: Text(info == null
                ? _t(context, 'Mac did not confirm. Tap Keyboard to retry.',
                    'Mac 未响应，点键盘重试。')
                : _t(context, 'Click a Mac field and try again.',
                    '请点 Mac 输入框，再打开键盘。'))));
      }
      return;
    }
    final text = info['text'];
    final start = info['start'];
    final count = info['count'];
    setState(() {
      if (!_showKeyboard) _keyboardAnchor = (tap ?? _cursor)?.dy;
      _target = validTarget ? target : null;
      _liveWithoutSnapshot = forceLive || info['reason'] == 'text_unavailable';
      _keySequence = 0;
      _secure = info['secure'] == true;
      _blocked = false;
      _session?.dispose();
      _session = null;
      if (!forceLive &&
          !_secure &&
          _target != null &&
          mode == 'sync' &&
          text is String &&
          start is int &&
          count is int &&
          start >= 0 &&
          count >= 0 &&
          start + count <= text.length &&
          _keyboard.text.isEmpty) {
        _session = RemoteEditSession(
            info['app'] as String? ?? 'Mac',
            TextEditingValue(
                text: text,
                selection: TextSelection(
                    baseOffset: start, extentOffset: start + count)),
            _sendGuarded,
            read: info['canReadBack'] == true ? _readEditor : null);
      }
      _watchEditor();
      _windowsOpen = false;
      _showShortcuts = false;
      _showKeyboard = true;
      _hudExpanded = false;
      _uploadCollapsed = true;
    });
    MozeV070IslandCoordinator.shared.close(_statusIslandId);
    if (_inlineUploadFiles != null) {
      MozeV070IslandCoordinator.shared.close(_uploadIslandId);
    }
  }

  Future<bool> _sendGuarded(Map<String, Object?> event) async {
    if (_blocked || _probing) return false;
    if (!_controlAvailable) {
      _notifyControlBlocked();
      return false;
    }
    final target = _target;
    final secure = _secure;
    final ok = await _sendKeyboardEvent({
      ...event,
      if (target != null) ...{'target': target},
    });
    if (mounted && !ok && target == _target && event['type'] != 'edit') {
      final checked = event['checkValue'] == true || secure || event['type'] != 'text';
      _textFailStreak++;
      if (checked || _textFailStreak >= 3) {
        _textFailStreak = 0;
        setState(() => _blocked = true);
      }
    } else if (mounted && ok) {
      _textFailStreak = 0;
    }
    return ok;
  }

  Future<void> _afterClick(Offset tap, Map<String, Object?> click) async {
    _cancelProbe();
    final session = _session;
    if (_showKeyboard && session != null && session.read != null) {
      // Keep the same input connection. Read the caret only after the Mac
      // received this click. Never reopen an unrelated field automatically.
      final ticket = _probeId;
      session.invalidateCursor();
      final ok = await _sendKeyboardEvent(click);
      if (ok &&
          mounted &&
          ticket == _probeId &&
          session == _session &&
          _showKeyboard &&
          _foreground &&
          _inputReady &&
          !_entering) {
        await session.refresh();
      }
      return;
    }
    _queueImmediate(click);
    if (_showShortcuts ||
        _windowsOpen ||
        _keyboard.text.isNotEmpty ||
        _session?.paused == true ||
        _entering) return;
    if (_session?.dirty == true ||
        _session?.busy == true ||
        _session?.composing == true) {
      // A click alone does not mean the editor changed. Let the token and
      // the host focus check decide, preserving the in-flight draft.
      return;
    }
    // Text-only fields keep the same live channel while repositioning.
    // A different target is rejected by the host and needs explicit refocus.
    if (_showKeyboard && _target != null && session == null && !_secure) return;
    if (_showKeyboard) setState(_closeKeyboard);
    _probeTimer = Timer(const Duration(milliseconds: 115),
        () => unawaited(_openKeyboard(tap: tap)));
  }

  String get _computerId => '${widget.computer['id'] ?? ''}';
  String get _label =>
      '${widget.computer['label'] ?? widget.computer['serverName'] ?? 'Mac'}';
  String get _statusIslandId => 'remote-status:$_computerId';
  String get _uploadIslandId => 'remote-transfer:$_computerId';
  bool get _screenGranted => _info['screenRecording'] == true;
  bool get _accessibilityGranted => _info['accessibility'] == true;
  bool get _hostControlAllowed {
    final value = _info['controlAvailable'];
    return value is bool ? value : _accessibilityGranted;
  }

  bool get _pictureAllowed => _screenGranted && _info['running'] == true;
  bool get _controlAvailable =>
      _info.isNotEmpty &&
      _errorText == null &&
      _accessibilityGranted &&
      _hostControlAllowed &&
      !_controlRevoked;
  RemoteControlState get _controlState {
    if (_errorText != null || _errorCode != null) {
      return RemoteControlState.unavailable;
    }
    if (_info.isEmpty) return RemoteControlState.checking;
    if (!_accessibilityGranted) return RemoteControlState.accessibilityDenied;
    if (!_hostControlAllowed || _controlRevoked)
      return RemoteControlState.revoked;
    return RemoteControlState.available;
  }

  String _newInputSession() {
    final random = math.Random();
    return List.generate(
            4,
            (_) =>
                random.nextInt(0x100000000).toRadixString(16).padLeft(8, '0'))
        .join();
  }

  void _beginInputSession() {
    _inputSession = _newInputSession();
    _inputSessionRegistered = false;
    _sessionMayHoldInput = false;
    _frameSession = '';
    _sessionHasFrame = false;
    _lastVideoSeq = null;
  }

  void _syncLinkStatus() {
    final RemotePictureState picture;
    if (_privacyMask) {
      picture = RemotePictureState.privacy;
    } else if (_streaming && !_waitingForFrame) {
      picture = RemotePictureState.live;
    } else if (_streaming) {
      picture = _sessionHasFrame
          ? RemotePictureState.stale
          : RemotePictureState.connecting;
    } else if (_errorText != null || _errorCode != null) {
      picture = RemotePictureState.unavailable;
    } else if (_info.isNotEmpty &&
        (!_screenGranted || _info['running'] != true)) {
      picture = RemotePictureState.unavailable;
    } else {
      picture = RemotePictureState.paused;
    }
    _linkStatus.setPicture(
      state: picture,
      codec: _codecLabel,
      fps: _fps,
      width: _frameWidth,
      height: _frameHeight,
      rttMs: _inputRtt,
    );
    _linkStatus.setControl(_controlState);
  }

  String _controlRestoreHint() {
    if (_controlState == RemoteControlState.accessibilityDenied) {
      return _t(
          context,
          'Control is off. On the Mac: System Settings → Privacy & Security → Accessibility → turn on Moze.',
          '控制不可用。请在 Mac 上前往「系统设置 → 隐私与安全性 → 辅助功能」打开 Moze。');
    }
    return _t(
        context,
        'Control permission was revoked. On the Mac: open Remote access and allow control for this phone.',
        '控制权限已撤销。请在 Mac 上打开「远程访问」，为本机重新开启控制输入。');
  }

  String _transferSize(int size) => size < 1024
      ? '$size B'
      : size < 1048576
          ? '${(size / 1024).toStringAsFixed(1)} KiB'
          : '${(size / 1048576).toStringAsFixed(1)} MiB';

  String _transferSummary(BuildContext context) {
    final transfer = _transferSnapshot;
    if (transfer == null) return '';
    final total = transfer.totalCount;
    final saved = transfer.savedCount;
    if (transfer.busy && transfer.cancelling) {
      return _t(context, 'Stopping transfer…', '正在停止传输…');
    }
    if (!transfer.busy && transfer.cancelling) {
      return _t(
          context, 'Stopped · saved $saved/$total', '已停止 · 已保存 $saved/$total');
    }
    switch (transfer.phase) {
      case MozeRemoteTransferPhase.waiting:
        return _t(context, 'Ready · $total file${total == 1 ? '' : 's'}',
            '待确认 · $total 个文件');
      case MozeRemoteTransferPhase.completed:
        return _t(context, 'Saved $saved/$total', '已保存 $saved/$total');
      case MozeRemoteTransferPhase.partial:
        return _t(context, 'Saved $saved/$total · needs attention',
            '已保存 $saved/$total · 需处理');
      case MozeRemoteTransferPhase.interrupted:
        return _t(context, 'Transfer interrupted · $saved/$total',
            '传输中断 · $saved/$total');
      case MozeRemoteTransferPhase.uploading:
        if (_privacyMask) {
          return _t(context, 'Transferring $saved/$total files',
              '正在传输 $saved/$total 个文件');
        }
        final active = transfer.activeItem;
        if (active == null) {
          return _t(context, 'Uploading $saved/$total', '正在上传 $saved/$total');
        }
        if (active.progressUnavailable) {
          return _t(context, '${active.name} · waiting for receipt',
              '${active.name} · 等待回执');
        }
        return '${active.name} · ${_transferSize(active.bytes)}'
            '${active.size == null ? '' : ' / ${_transferSize(active.size!)}'}';
    }
  }

  String _picturePermissionLabel(BuildContext context) {
    if (_privacyMask) return _t(context, 'Picture · private', '画面 · 隐私暂停');
    if (_screenGranted) return _t(context, 'Picture · allowed', '画面 · 已授权');
    return _t(context, 'Picture · not granted', '画面 · 未授权');
  }

  String _inputPermissionLabel(BuildContext context) {
    return switch (_controlState) {
      RemoteControlState.available => _t(context, 'Input · allowed', '输入 · 可用'),
      RemoteControlState.checking =>
        _t(context, 'Input · checking', '输入 · 检查中'),
      RemoteControlState.accessibilityDenied =>
        _t(context, 'Input · Mac permission off', '输入 · Mac 未授权'),
      RemoteControlState.revoked => _t(context, 'Input · revoked', '输入 · 已撤销'),
      RemoteControlState.unavailable =>
        _t(context, 'Input · unavailable', '输入 · 不可用'),
    };
  }

  bool _allowInputNotice({bool force = false}) {
    if (!force && _inputNoticeCooling) return false;
    _inputNoticeCooldown?.cancel();
    _inputNoticeCooling = true;
    _inputNoticeCooldown = Timer(const Duration(milliseconds: 1800), () {
      _inputNoticeCooling = false;
    });
    return true;
  }

  void _showInputNotice(String message, {bool force = false}) {
    if (!mounted) return;
    if (!_allowInputNotice(force: force)) return;
    final messenger = ScaffoldMessenger.maybeOf(context);
    messenger?.hideCurrentSnackBar();
    messenger?.showSnackBar(SnackBar(content: Text(message)));
  }

  void _notifyControlBlocked() {
    _showInputNotice(_controlRestoreHint());
  }

  bool _isControlError(PlatformException error) => const {
        'computer_permission',
        'computer_accessibility',
        'computer_control_revoked',
      }.contains(error.code);

  bool _isTimeoutError(PlatformException error) {
    final text = '${error.code} ${error.message ?? ''}'.toLowerCase();
    return text.contains('timeout') ||
        text.contains('timed out') ||
        text.contains('超时');
  }

  void _handleControlFailure(PlatformException error) {
    final message = error.message ?? '';
    final lower = message.toLowerCase();
    final accessibility = error.code == 'computer_accessibility' ||
        lower.contains('accessibility') ||
        message.contains('辅助功能');
    _releaseActiveDrag(notifyUi: false, notifyHost: false);
    _discardInput();
    if (accessibility) {
      _info = {..._info, 'accessibility': false};
      _controlRevoked = false;
    } else {
      _controlRevoked = true;
    }
    _syncLinkStatus();
    if (mounted) setState(() {});
    _showInputNotice(_controlRestoreHint());
  }

  void _noteConfirmed(Duration rtt, int applied, int total) {
    _linkStatus.noteConfirmed(
      at: DateTime.now(),
      rttMs: rtt.inMilliseconds,
      applied: applied,
      total: total,
    );
    _statusTick ??= Timer.periodic(const Duration(seconds: 1), (_) {
      if (mounted) _linkStatus.tick();
    });
  }

  @override
  void initState() {
    super.initState();
    RemoteDesktopPage.activeSessions++;
    _inputSession = _newInputSession();
    WidgetsBinding.instance.addObserver(this);
    MozeV070IslandCoordinator.shared.register(_statusIslandId);
    MozeV070IslandCoordinator.shared.addListener(_handleIslandChange);
    MozeRemoteTransferMonitor.shared.addListener(_handleTransferChange);
    _transferSnapshot =
        MozeRemoteTransferMonitor.shared.snapshot?.deviceId == _computerId
            ? MozeRemoteTransferMonitor.shared.snapshot
            : null;
    _syncLinkStatus();
    unawaited(_loadInfo());
  }

  void _handleIslandChange() {
    if (!mounted) return;
    final islands = MozeV070IslandCoordinator.shared;
    final active = islands.activeId;
    final collapseStatus =
        active != null && active != _statusIslandId && _hudExpanded;
    final collapseUpload = active != null &&
        active != _uploadIslandId &&
        _inlineUploadFiles != null &&
        !_uploadCollapsed;
    if (!collapseStatus && !collapseUpload) return;
    setState(() {
      if (collapseStatus) _hudExpanded = false;
      if (collapseUpload) _uploadCollapsed = true;
    });
  }

  void _handleTransferChange() {
    if (!mounted) return;
    final snapshot = MozeRemoteTransferMonitor.shared.snapshot;
    final mine = snapshot?.deviceId == _computerId ? snapshot : null;
    final shouldCollapseHud =
        mine != null && mine.busy && _hudExpanded && !_privacyMask;
    if (identical(mine, _transferSnapshot) && !shouldCollapseHud) return;
    setState(() {
      _transferSnapshot = mine;
      if (shouldCollapseHud) _hudExpanded = false;
    });
  }

  void _requestStatusIsland() {
    final islands = MozeV070IslandCoordinator.shared;
    islands.request(_statusIslandId);
    if (mounted) {
      setState(() => _hudExpanded = true);
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted && _hudExpanded) _statusPanelFocus.requestFocus();
      });
    }
  }

  void _collapseStatusIsland() {
    MozeV070IslandCoordinator.shared.close(_statusIslandId);
    if (mounted) setState(() => _hudExpanded = false);
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted && !_hudExpanded) _statusExpandFocus.requestFocus();
    });
  }

  Future<void> _pickInlineUpload({String? resumePendingId}) async {
    if (_inlineUploadFiles != null) {
      MozeV070IslandCoordinator.shared.request(_uploadIslandId);
      setState(() {
        _hudExpanded = false;
        _uploadCollapsed = false;
      });
      return;
    }
    final files = await () async {
      _pickingUploadFiles = true;
      try {
        return await pickDesktopFilesData(context);
      } finally {
        _pickingUploadFiles = false;
      }
    }();
    if (files == null || !mounted) return;
    final islands = MozeV070IslandCoordinator.shared;
    if (!_uploadIslandRegistered) {
      islands.register(_uploadIslandId);
      _uploadIslandRegistered = true;
    }
    islands.request(_uploadIslandId);
    setState(() {
      _hudExpanded = false;
      _inlineUploadSession++;
      _inlineUploadFiles = files;
      _inlineUploadResumePendingId = resumePendingId;
      _uploadCollapsed = false;
    });
  }

  void _closeInlineUpload() {
    final islands = MozeV070IslandCoordinator.shared;
    islands.close(_uploadIslandId);
    if (_uploadIslandRegistered) {
      islands.unregister(_uploadIslandId);
      _uploadIslandRegistered = false;
    }
    if (!mounted) return;
    setState(() {
      _inlineUploadFiles = null;
      _inlineUploadResumePendingId = null;
      _uploadCollapsed = false;
    });
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) _uploadActionFocus.requestFocus();
    });
  }

  Future<void> _reuploadInline(String pendingId) async {
    _closeInlineUpload();
    await Future<void>.delayed(Duration.zero);
    if (mounted) await _pickInlineUpload(resumePendingId: pendingId);
  }

  void _releaseActiveDrag(
      {bool notifyUi = false, bool notifyHost = true, String? targetId}) {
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
      if (notifyHost) {
        final id = targetId ?? _computerId;
        final session = _inputSession;
        _sessionMayHoldInput = false;
        unawaited(_frontend.invokeMapMethod<String, Object?>(
          'sendComputerDesktopInput',
          {
            'id': id,
            'events': [
              // A release never carries a control fence: a late release from an
              // old session must not take ownership back from a new session.
              {'type': 'release', 'session': session},
              {..._mouse('up', releasePos), 'session': session},
            ],
          },
        ).catchError((_) => null));
      }
      if (notifyUi && mounted) {
        setState(() {});
      }
    }
  }

  void _sendHostRelease({String? targetId}) {
    final hadSession =
        _sessionMayHoldInput || _inputSessionRegistered || _activeFlush != 0;
    _sessionMayHoldInput = false;
    if (!hadSession) return;
    final id = targetId ?? _computerId;
    final session = _inputSession;
    _inputSessionRegistered = false;
    unawaited(_frontend.invokeMapMethod<String, Object?>(
      'sendComputerDesktopInput',
      {
        'id': id,
        'events': [
          {'type': 'release', 'session': session},
        ],
      },
    ).catchError((_) => null));
  }

  void _resetForTarget() {
    _cancelProbe();
    final oldImage = _frameImage.value;
    _frameImage.value = null;
    oldImage?.dispose();
    _info = const {};
    _infoBusy = false;
    _initialAutoRetried = false;
    _initialRetryTimer?.cancel();
    _initialRetryTimer = null;
    _errorCode = null;
    _errorText = null;
    _hint = null;
    _windows = const [];
    _iconCache.clear();
    _activeWindowId = 0;
    _loadingWindows = false;
    _streaming = false;
    _waitingForFrame = true;
    _textureId = null;
    _frameWidth = 0;
    _frameHeight = 0;
    _frameSeq = 0;
    _fps = 0;
    _inputRtt = null;
    _codecLabel = 'H.264';
    _renderIntervalMs = null;
    _firstRenderMs = null;
    _hostAgeMs = null;
    _receivedAt = null;
    _lastJpegSeq = null;
    _unverifiedSeq = null;
    _target = null;
    _editorReads?.cancel();
    _session?.dispose();
    _session = null;
    _showKeyboard = false;
    _windowsOpen = false;
    _showShortcuts = false;
    _blocked = false;
    _secure = false;
    _probing = false;
    _entering = false;
    _liveWithoutSnapshot = false;
    _controlRevoked = false;
    _privacyMask = false;
    _dragLocked = false;
    _cursor = const Offset(0.5, 0.5);
    _tapRing = null;
    _autoQuality = false;
    _streamMaxWidth = 2560;
    _linkQuality.reset();
    _pending.clear();
    _receipts.clear();
    _probes.clear();
    _queuedAt.clear();
    _flushTimer?.cancel();
    _flushTimer = null;
    _inFlightBatch = null;
    _activeFlush = 0;
    _sendBusy = false;
    _flushToken++;
    _inputNoticeCooldown?.cancel();
    _inputNoticeCooldown = null;
    _inputNoticeCooling = false;
    _linkStatus.resetSession();
    _beginInputSession();
    _syncLinkStatus();
  }

  @override
  void didUpdateWidget(RemoteDesktopPage oldWidget) {
    super.didUpdateWidget(oldWidget);
    final oldId = '${oldWidget.computer['id'] ?? ''}';
    if (oldId != _computerId) {
      // Old queued or in-flight events belong to the previous Mac. Release the
      // old target and fence its responses before talking to the new one.
      final islands = MozeV070IslandCoordinator.shared;
      islands.unregister('remote-status:$oldId');
      islands.register(_statusIslandId);
      if (_uploadIslandRegistered) {
        islands.unregister('remote-transfer:$oldId');
        islands.register(_uploadIslandId);
      }
      _releaseActiveDrag(notifyUi: false, targetId: oldId);
      _sendHostRelease(targetId: oldId);
      _stop();
      _resetForTarget();
      _inlineUploadFiles = null;
      _inlineUploadResumePendingId = null;
      _uploadCollapsed = false;
      _transferSnapshot = null;
      unawaited(_loadInfo());
    }
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _metricsSize ??= MediaQuery.maybeSizeOf(context);
  }

  @override
  void didChangeMetrics() {
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      final size = MediaQuery.maybeSizeOf(context);
      final previous = _metricsSize;
      _metricsSize = size;
      if (previous != null &&
          size != null &&
          previous != size &&
          (_dragging || _holdDrag || _doubleTapDrag || _dragLocked)) {
        _releaseActiveDrag(notifyUi: true);
        _sendHostRelease();
      }
    });
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed) {
      _backgroundStopTimer?.cancel();
      _backgroundStopTimer = null;
      final wasBackground = !_foreground;
      _foreground = true;
      if (wasBackground && _streaming) {
        if (!_waitingForFrame && !_pickingUploadFiles && _transferSnapshot?.busy != true) {
          // Clear stale in-flight input batches and rotate the input session id
          // so pre-background responses stay fenced without tearing down the stream.
          _discardInput();
          final next = _newInputSession();
          _inputSession = next;
          _inputSessionRegistered = false;
          _frameSession = next;
          _sessionHasFrame = true;
          _syncLinkStatus();
        }
        if (!_infoBusy) unawaited(_loadInfo(keepStream: true));
      } else if (!_infoBusy) {
        unawaited(_loadInfo());
      }
      return;
    }
    if (state == AppLifecycleState.inactive) {
      // Transient system overlays (file picker, shade, permission dialogs)
      // must release held drags without disconnecting the stream.
      _releaseActiveDrag(notifyUi: true);
      _sendHostRelease();
      return;
    }
    // hidden / paused
    _foreground = false;
    _releaseActiveDrag(notifyUi: true);
    _sendHostRelease();
    if (_pickingUploadFiles || _transferSnapshot?.busy == true) {
      _backgroundStopTimer?.cancel();
      _backgroundStopTimer = null;
      return;
    }
    _backgroundStopTimer?.cancel();
    _backgroundStopTimer = Timer(const Duration(seconds: 25), () {
      if (mounted &&
          !_foreground &&
          !_pickingUploadFiles &&
          _transferSnapshot?.busy != true) {
        _stop();
      }
    });
  }

  @override
  void dispose() {
    if (RemoteDesktopPage.activeSessions > 0)
      RemoteDesktopPage.activeSessions--;
    WidgetsBinding.instance.removeObserver(this);
    MozeV070IslandCoordinator.shared.removeListener(_handleIslandChange);
    MozeV070IslandCoordinator.shared.unregister(_statusIslandId);
    if (_uploadIslandRegistered) {
      MozeV070IslandCoordinator.shared.unregister(_uploadIslandId);
      _uploadIslandRegistered = false;
    }
    MozeRemoteTransferMonitor.shared.removeListener(_handleTransferChange);
    final targetId = _computerId;
    _releaseActiveDrag(notifyUi: false, targetId: targetId);
    _sendHostRelease(targetId: targetId);
    _stop();
    if (_activeWindowId > 0) {
      unawaited(_frontend.invokeMethod<void>('focusComputerDesktopWindow', {
        'id': targetId,
        'windowId': 0,
        'restore': true,
      }).catchError((_) {}));
    }
    _flushTimer?.cancel();
    _holdTimer?.cancel();
    _tapRingTimer?.cancel();
    _initialRetryTimer?.cancel();
    _backgroundStopTimer?.cancel();
    _backgroundStopTimer = null;
    _statusTick?.cancel();
    _statusTick = null;
    _inputNoticeCooldown?.cancel();
    _inputNoticeCooldown = null;
    _statusExpandFocus.dispose();
    _statusPanelFocus.dispose();
    _uploadActionFocus.dispose();
    _linkStatus.dispose();
    final oldImage = _frameImage.value;
    _frameImage.value = null;
    oldImage?.dispose();
    _frameImage.dispose();
    _editorReads?.cancel();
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
        return _t(
            context, 'The Mac Companion is too old', 'Mac 上的 Companion 版本不支持');
      case 'computer_expired':
        return _t(context, 'The pairing is no longer readable', '本机配对已失效');
      default:
        return _t(context, 'The desktop could not be read', '无法读取 Mac 桌面');
    }
  }

  Future<void> _loadInfo({bool keepStream = false}) async {
    if (_infoBusy || !mounted) return;
    final targetId = _computerId;
    if (_streaming && !keepStream) _stop();
    _retries = 0;
    setState(() {
      _infoBusy = true;
      _errorCode = null;
      _errorText = null;
      _streamUnsupported = false;
      _videoUnsupported = false;
    });
    _syncLinkStatus();
    try {
      final info = await _frontend.invokeMapMethod<String, Object?>(
          'getComputerDesktopInfo', {'id': targetId});
      if (!mounted || targetId != _computerId) return;
      final next = info ?? const <String, Object?>{};
      final controlAllowed = next['controlAvailable'] is bool
          ? next['controlAvailable'] as bool
          : next['accessibility'] == true;
      setState(() {
        _info = next;
        _infoBusy = false;
        _hint = null;
        if (next['accessibility'] == true && controlAllowed) {
          _controlRevoked = false;
        }
      });
      _syncLinkStatus();
      if (_pictureAllowed) {
        if (!_streaming) {
          _start();
          unawaited(_loadWindows());
        } else if (_pictureReady && _controlAvailable) {
          _syncHostCursorVisibility();
        }
      } else {
        _stop();
      }
    } on PlatformException catch (error) {
      if (!mounted || targetId != _computerId) return;
      final shouldGraceRetry = error.code == 'computer_offline' &&
          !_initialAutoRetried &&
          _info.isEmpty;
      setState(() {
        _infoBusy = false;
        _errorCode = error.code;
        _errorText = error.message ??
            _t(context, 'The Mac desktop is unavailable.', 'Mac 桌面暂不可用。');
      });
      _syncLinkStatus();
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
    final targetId = _computerId;
    setState(() => _loadingWindows = true);
    try {
      final result = await _frontend.invokeMapMethod<String, Object?>(
          'getComputerDesktopWindows', {'id': targetId});
      if (!mounted || result == null || targetId != _computerId) return;
      final raw = (result['windows'] as List?) ?? const [];
      final parsed = raw
          .whereType<Map>()
          .map((row) => Map<String, Object?>.from(row))
          .toList();
      for (final row in parsed) {
        final b64 = row['iconPng'];
        final bundle = '${row['bundleId'] ?? row['appName'] ?? ''}';
        if (b64 is String &&
            b64.isNotEmpty &&
            !_iconCache.containsKey(bundle)) {
          try {
            _iconCache[bundle] = base64Decode(b64);
          } catch (e, st) {
          mozeLog.warn('remote_desktop_page', 'caught exception in remote_desktop_page.base64Decode', e, st);
        }
        }
      }
      setState(() {
        _windows = parsed;
        _activeWindowId =
            (result['activeWindowId'] as num?)?.toInt() ?? _activeWindowId;
      });
    } on PlatformException {
      // Host Companion/Mac may not support /windows yet.
    } on MissingPluginException {
      // Ignored in tests or non-Android hosts.
    } finally {
      if (mounted && targetId == _computerId) {
        setState(() => _loadingWindows = false);
      }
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
      if (reply == null ||
          reply['ok'] == false ||
          (reply['activeWindowId'] != null &&
              reply['activeWindowId'] != windowId)) {
        throw PlatformException(code: 'window_unavailable');
      }
      setState(() {
        _activeWindowId = windowId;
        if (windowId > 0) _fitPhoneAspect = fit;
        _zoom = 1;
        _pan = Offset.zero;
      });
      if (_pictureAllowed) {
        _stop();
        _start();
      }
    } on PlatformException {
      if (!mounted || generation != _generation) return;
      ScaffoldMessenger.maybeOf(context)?.showSnackBar(SnackBar(
          content: Text(_t(context, 'Window unavailable.', '切换窗口失败。')),
          action: SnackBarAction(
              label: _t(context, 'Retry', '重试'),
              onPressed: () {
                if (mounted && generation == _generation)
                  unawaited(_selectWindow(windowId, pid: pid, fit: fit));
              })));
    } on MissingPluginException {
      if (mounted)
        ScaffoldMessenger.maybeOf(context)?.showSnackBar(SnackBar(
            content: Text(_t(context, 'Update Mac Companion.', '请更新 Mac 端。'))));
    } finally {
      _selectingWindow = false;
    }
  }

  void _syncHostCursorVisibility() {
    if (!_controlAvailable) return;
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
    if (!_controlAvailable) {
      _notifyControlBlocked();
      return;
    }
    if (!_inputReady) return;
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
    _beginInputSession();
    _syncLinkStatus();
    _fpsTimer?.cancel();
    _fpsTimer = Timer.periodic(const Duration(seconds: 1), (_) {
      if (!mounted) return;
      if (_textureId != null) return;
      _fps = _framesThisSecond.toDouble();
      _framesThisSecond = 0;
      _syncLinkStatus();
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
    _frameSession = '';
    _lastVideoSeq = null;
    _fps = 0;
    _framesThisSecond = 0;
    _renderIntervalMs = null;
    _hostAgeMs = null;
    _receivedAt = null;
    _syncLinkStatus();
  }

  void _frameReady() {
    if (!_waitingForFrame) return;
    _waitingForFrame = false;
    // Bind the fresh picture to the input session that started this stream.
    _frameSession = _inputSession;
    _sessionHasFrame = true;
    _syncLinkStatus();
    if (_controlAvailable) _syncHostCursorVisibility();
    if (_autoQuality) _updateAutoQuality();
  }

  void _watchVideo() {
    _videoWatchdog?.cancel();
    _videoWatchdog =
        Timer(const Duration(milliseconds: 4500), _fallbackFromVideo);
  }

  Future<void> _startHardwareVideo() async {
    final generation = ++_generation;
    bool current() => mounted && _streaming && generation == _generation;
    _waitingForFrame = true;
    _videoWatchdog?.cancel();
    _videoEventSub?.cancel();
    final bitrate = switch (_streamMaxWidth) {
      1280 => 5000000,
      1920 => 10000000,
      2560 => 16000000,
      _ => 28000000,
    };
    int? presented;
    final videoUptime = Stopwatch()..start();
    void acceptStats(Map event) {
      if (!current() || _textureId == null || event['textureId'] != _textureId)
        return;
      final rendered = (event['rendered'] as num?)?.toInt() ?? 0;
      if (rendered <= 0) {
        if (_pictureReady) {
          _noteFrameHealth(dropped: 0, rendered: 0, stale: true);
          setState(_pauseForFrame);
        }
        return;
      }
      final receipt = (event['receivedAt'] as num?)?.toInt();
      final age = receipt == null
          ? 0
          : (DateTime.now().millisecondsSinceEpoch - receipt)
              .clamp(0, 3500)
              .toInt();
      if (age >= 3500) return;
      final sequence = (event['seq'] as num?)?.toInt();
      if (sequence != null && presented != null && sequence <= presented!)
        return;
      _receivedAt = receipt;
      presented = sequence ?? presented;
      if (presented != null &&
          videoUptime.elapsed >= const Duration(seconds: 5)) _retries = 0;
      _watchVideo();
      _staleVideoTimer?.cancel();
      _staleVideoTimer = Timer(Duration(milliseconds: 3500 - age), () {
        if (current() && _pictureReady) {
          _noteFrameHealth(dropped: 0, rendered: 0, stale: true);
          setState(_pauseForFrame);
        }
      });
      final wasWaiting = _waitingForFrame;
      final previousWidth = _frameWidth;
      final previousHeight = _frameHeight;
      _frameWidth = (event['width'] as num?)?.toInt() ?? _frameWidth;
      _frameHeight = (event['height'] as num?)?.toInt() ?? _frameHeight;
      _frameSeq = (event['seq'] as num?)?.toInt() ?? _frameSeq;
      _firstRenderMs =
          (event['firstRenderMs'] as num?)?.toInt() ?? _firstRenderMs;
      _renderIntervalMs = (event['renderIntervalMs'] as num?)?.toDouble();
      _fps = (event['fps'] as num?)?.toDouble() ?? 0;
      if (wasWaiting) _frameReady();
      _syncLinkStatus();
      // Host frames carry a monotonic sequence. Frames skipped between two
      // rendered windows are dropped frames, not a still-desktop low fps.
      final seq = (event['seq'] as num?)?.toInt();
      final firstSample = event['firstRenderMs'] != null;
      if (!firstSample) {
        final previous = _lastVideoSeq;
        final dropped = seq != null && previous != null && seq > previous
            ? math.max(0, seq - previous - rendered)
            : 0;
        _noteFrameHealth(dropped: dropped, rendered: rendered, stale: false);
      }
      if (seq != null) _lastVideoSeq = seq;
      if (_autoQuality) _updateAutoQuality();
      if (wasWaiting ||
          previousWidth != _frameWidth ||
          previousHeight != _frameHeight) {
        setState(() {});
      }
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
              const {
                'computer_revoked',
                'computer_permission',
                'computer_expired'
              }.contains(error.code)) {
            _stop();
            setState(() {
              _errorCode = error.code;
              _errorText = error.message ?? _reasonLabel(error.code);
            });
            _syncLinkStatus();
            return;
          }
          // A legacy host explicitly advertising no AVC should not lose a
          // working fallback every few seconds. Manual refresh always retries.
          if (error is PlatformException && error.code == 'stream_unsupported')
            _retries = 3;
          // Transport errors are recoverable; the replacement frame should
          // never be hidden behind the previous codec's error overlay.
          _fallbackFromVideo();
        },
        onDone: () {
          if (current()) _fallbackFromVideo();
        },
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
        _syncLinkStatus();
        final pending = earlyStats;
        earlyStats = null;
        if (pending != null) acceptStats(pending);
      } else {
        if (current()) {
          _retries = 3;
          _fallbackFromVideo();
        }
      }
    } on MissingPluginException {
      if (current()) {
        _retries = 3;
        _fallbackFromVideo();
      }
    } on PlatformException catch (error) {
      if (current() &&
          const {'computer_revoked', 'computer_permission', 'computer_expired'}
              .contains(error.code)) {
        _stop();
        setState(() {
          _errorCode = error.code;
          _errorText = error.message ?? _reasonLabel(error.code);
        });
        _syncLinkStatus();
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
    unawaited(
        _frontend.invokeMethod<void>('stopDesktopVideo').catchError((_) {}));
    if (!mounted) return;
    setState(() {
      _textureId = null;
      _codecLabel = 'MJPEG';
      _firstRenderMs = null;
    });
    _syncLinkStatus();
    if (_streaming) {
      _startStream();
      _scheduleVideoRecovery();
    }
  }

  void _scheduleVideoRecovery() {
    _videoRecovery?.cancel();
    if (!_foreground || !_videoUnsupported || !_streaming || _retries >= 3)
      return;
    // Bound the disruptions on older Macs. Never interrupt an edit or drag.
    _videoRecovery = Timer(Duration(seconds: const [3, 8, 20][_retries]), () {
      if (!mounted || !_foreground || !_streaming || !_videoUnsupported) return;
      if (_showKeyboard ||
          _pending.isNotEmpty ||
          _sendBusy ||
          _pointers.isNotEmpty ||
          _dragLocked ||
          _probing ||
          _selectingWindow ||
          _session?.dirty == true) {
        _scheduleVideoRecovery();
        return;
      }
      _retries++;
      setState(() {
        _stop();
        _start();
      });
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
      _streamSub = _desktopStream.receiveBroadcastStream(
          {'id': _computerId, 'maxWidth': _streamMaxWidth}).listen(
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
              (error is PlatformException &&
                  error.code == 'stream_unsupported')) {
            _streamUnsupported = true;
            _startPollingFallback();
            return;
          }
          if (error is PlatformException) {
            setState(() {
              _errorCode = error.code;
              _errorText = error.message ??
                  _t(context, 'The Mac stopped sending frames.',
                      'Mac 停止了画面传输。');
              _streaming = false;
            });
            _stop();
            _syncLinkStatus();
            if (!const {
              'computer_revoked',
              'computer_permission',
              'computer_expired'
            }.contains(error.code)) unawaited(_loadInfo());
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
    _syncLinkStatus();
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
    _sendHostRelease();
    _staleVideoTimer?.cancel();
    _videoWatchdog?.cancel();
    _videoWatchdog = null;
    _videoEventSub?.cancel();
    _videoEventSub = null;
    if (_textureId != null || (_streaming && !_videoUnsupported)) {
      unawaited(
          _frontend.invokeMethod<void>('stopDesktopVideo').catchError((_) {}));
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
    _syncLinkStatus();
  }

  void _cycleQuality() {
    _autoQuality = false;
    _qualityIdle?.cancel();
    _qualityIdle = null;
    _linkQuality.reset();
    final next = switch (_streamMaxWidth) {
      2560 => 1920,
      1920 => 1280,
      _ => 2560,
    };
    setState(() => _streamMaxWidth = next);
    if (_pictureAllowed) {
      _stop();
      _start();
    }
  }

  void _toggle4kQuality() {
    _autoQuality = false;
    _qualityIdle?.cancel();
    _qualityIdle = null;
    _linkQuality.reset();
    setState(() => _streamMaxWidth = _streamMaxWidth == 3840 ? 2560 : 3840);
    if (_pictureAllowed) {
      _stop();
      _start();
    }
  }

  void _togglePrivacy() {
    if (_privacyMask) {
      setState(() {
        _privacyMask = false;
        if (_inlineUploadFiles != null) {
          _hudExpanded = false;
          _uploadCollapsed = false;
        }
      });
      if (_inlineUploadFiles != null) {
        MozeV070IslandCoordinator.shared.request(_uploadIslandId);
      }
      unawaited(_loadInfo());
      return;
    }
    // Release any held mouse button through the existing path before closing.
    _releaseActiveDrag();
    _sendHostRelease();
    _closeKeyboard();
    _stop();
    _qualityIdle?.cancel();
    _qualityIdle = null;
    _linkQuality.reset();
    MozeV070IslandCoordinator.shared.close(_statusIslandId);
    MozeV070IslandCoordinator.shared.close(_uploadIslandId);
    setState(() {
      _privacyMask = true;
      _hudExpanded = false;
      _uploadCollapsed = true;
      final oldImage = _frameImage.value;
      _frameImage.value = null;
      oldImage?.dispose();
      _frameWidth = 0;
      _frameHeight = 0;
      _tapRing = null;
    });
    _syncLinkStatus();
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
    } catch (e, st) {
          // Viewer stays masked even when the collaboration channel is missing.
          mozeLog.warn('remote_desktop_page', 'caught exception in remote_desktop_page._pausePhoneSharing', e, st);
        }
    if (!mounted || !_privacyMask || paused) return;
    ScaffoldMessenger.maybeOf(context)?.showSnackBar(SnackBar(
      content: Text(_t(
          context,
          'Screen masked. Phone collaboration pause was not confirmed.',
          '远控已遮罩，手机协同暂停未获确认。')),
    ));
  }

  void _noteFrameHealth({
    required int dropped,
    required int rendered,
    required bool stale,
  }) {
    if (!_autoQuality) return;
    _linkQuality.observeFrame(
      dropped: dropped,
      rendered: rendered,
      stale: stale,
      now: _now,
    );
  }

  void _updateAutoQuality() {
    _qualityIdle?.cancel();
    if (!_autoQuality || !_foreground || _textureId == null || !_pictureReady) {
      return;
    }
    _qualityIdle = Timer(const Duration(milliseconds: 700), () {
      if (!mounted ||
          !_autoQuality ||
          !_foreground ||
          !_pictureReady ||
          _textureId == null) return;
      final now = _now;
      final next = _linkQuality.suggest(_streamMaxWidth, now,
          idle: !_showKeyboard &&
              !_sendBusy &&
              _pointers.isEmpty &&
              _pending.isEmpty &&
              !_dragLocked &&
              !_dragging &&
              !_selectingWindow &&
              !_probing &&
              _session?.dirty != true);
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
        3840 => _t(context, 'Ultra 4K · target 60fps', '超清 4K · 目标 60fps'),
        _ => _t(context, 'Ultra 2.5K · target 60fps', '超清 2.5K · 目标 60fps'),
      };

  String _qualityShortLabel() => switch (_streamMaxWidth) {
        1280 => '720p',
        1920 => '1080p',
        3840 => '4K',
        _ => '2.5K',
      };

  /// Always names the tier actually in effect, including while automatic.
  String _qualityStatusLabel(BuildContext context) => _autoQuality
      ? '${_t(context, 'Auto', '自动')} ${_qualityShortLabel()}'
      : _qualityShortLabel();

  String _connectionStateText(BuildContext context) {
    if (_privacyMask) return _t(context, 'Privacy pause', '隐私暂停');
    if (_streaming && _waitingForFrame) {
      return _sessionHasFrame
          ? _t(context, 'Waiting for a fresh frame · input paused',
              '等待新画面 · 输入暂停')
          : _t(context, 'Connecting', '连接中');
    }
    if (_streaming) return _t(context, 'Live', '在线');
    if (_errorText != null || _errorCode != null) {
      return _t(context, 'Offline', '离线');
    }
    return _t(context, 'Paused', '已暂停');
  }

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
      final local = receivedAt <= 0
          ? 0
          : DateTime.now().millisecondsSinceEpoch - receivedAt;
      if (local < 0 ||
          local >= 3000 ||
          (hostAge != null && (hostAge < 0 || hostAge >= 3000))) {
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
      _receivedAt =
          receivedAt > 0 ? receivedAt : DateTime.now().millisecondsSinceEpoch;
      final wasWaiting = _waitingForFrame;
      final oldWidth = _frameWidth;
      final oldHeight = _frameHeight;
      _frameWidth = decoded.image.width;
      _frameHeight = decoded.image.height;
      _frameSeq = seq;
      _framesThisSecond++;
      final old = _frameImage.value;
      _frameImage.value = decoded.image;
      if (wasWaiting) _frameReady();
      _syncLinkStatus();
      if (wasWaiting || oldWidth != _frameWidth || oldHeight != _frameHeight) {
        setState(() {});
      }
      old?.dispose();
    } catch (e, st) {
          // Drop corrupt or truncated network frames without breaking stream decode.
          mozeLog.warn('remote_desktop_page', 'caught exception in remote_desktop_page.dispose', e, st);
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
          'getComputerDesktopFrame',
          {'id': _computerId, 'maxWidth': _streamMaxWidth});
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
      _syncLinkStatus();
      if (!const {'computer_revoked', 'computer_permission', 'computer_expired'}
          .contains(error.code)) await _loadInfo();
    } finally {
      if (generation == _generation) _frameBusy = false;
    }
  }

  void _discardInput() {
    _cancelProbe();
    _session?.pause();
    if (_showKeyboard) _blocked = true;
    _queuedAt.clear();
    _flushTimer?.cancel();
    _flushTimer = null;
    for (final event in _pending) {
      _probes.remove(event)?.complete(null);
      _receipts.remove(event)?.complete(false);
    }
    _pending.clear();
    // Stop waiting for an in-flight batch immediately. Its late response is
    // fenced by the flush token/generation and can never touch a new target.
    final inFlight = _inFlightBatch;
    _inFlightBatch = null;
    _activeFlush = 0;
    _sendBusy = false;
    if (inFlight != null) {
      for (final event in inFlight) {
        _probes.remove(event)?.complete(null);
        _receipts.remove(event)?.complete(false);
      }
    }
  }

  bool get _inputReady =>
      mounted &&
      _streaming &&
      !_waitingForFrame &&
      !_privacyMask &&
      _controlAvailable &&
      _frameSession.isNotEmpty &&
      _frameSession == _inputSession;

  bool _batchNeedsNotice(List<Map<String, Object?>> batch) =>
      batch.any((event) {
        final type = event['type'];
        if (type == 'cursorConfig') return false;
        if (type == 'mouse' && event['action'] == 'move') return false;
        return true;
      });

  bool _batchMayHoldMouse(List<Map<String, Object?>> batch) =>
      batch.any((event) =>
          event['type'] == 'mouse' &&
          (event['action'] == 'down' || event['action'] == 'drag'));

  void _completeBatchEvents(List<Map<String, Object?>> batch, int confirmed,
      Map<String, Object?>? editor) {
    for (var i = 0; i < batch.length; i++) {
      final event = batch[i];
      _probes.remove(event)?.complete(i < confirmed ? editor : null);
      _receipts.remove(event)?.complete(i < confirmed);
    }
  }

  Future<bool> _sendKeyboardEvent(Map<String, Object?> event) {
    if (!_inputReady) return Future.value(false);
    final receipt = Completer<bool>();
    _receipts[event] = receipt;
    if (!_queueImmediate(event)) {
      _receipts.remove(event);
      return Future.value(false);
    }
    return receipt.future.timeout(const Duration(seconds: 3), onTimeout: () {
      _receipts.remove(event);
      return false;
    });
  }

  void _queue(Map<String, Object?> event) {
    if (_waitingForFrame ||
        !_streaming ||
        !_controlAvailable ||
        _frameSession.isEmpty ||
        _frameSession != _inputSession) {
      return;
    }
    _queuedAt[event] = _now;
    _pending.add(event);
    _flushTimer ??= Timer(const Duration(milliseconds: 12), () {
      _flushTimer = null;
      unawaited(_flush());
    });
  }

  bool _queueImmediate(Map<String, Object?> event) {
    _flushTimer?.cancel();
    _flushTimer = null;
    if (_waitingForFrame ||
        !_streaming ||
        !_controlAvailable ||
        _frameSession.isEmpty ||
        _frameSession != _inputSession) {
      return false;
    }
    _queuedAt[event] = _now;
    _pending.add(event);
    unawaited(_flush());
    return true;
  }

  Future<void> _flush() async {
    if (_sendBusy || _pending.isEmpty) return;
    if (!_inputReady) return;
    final generation = _generation;
    final targetId = _computerId;
    final session = _inputSession;
    _sendBusy = true;
    final token = ++_flushToken;
    _activeFlush = token;
    bool active() =>
        mounted &&
        token == _activeFlush &&
        generation == _generation &&
        session == _inputSession &&
        _frameSession == session &&
        targetId == _computerId;
    final inputClock = _queuedAt[_pending.first] ?? _now;
    bool isText(Map<String, Object?> e) =>
        const {'text', 'paste', 'edit', 'openEditor'}.contains(e['type']);
    final rawBatch = isText(_pending.first)
        ? [_pending.first]
        : _pending.takeWhile((e) => !isText(e)).take(64).toList();
    for (final event in rawBatch) {
      _queuedAt.remove(event);
    }
    _pending.removeRange(0, rawBatch.length);
    final batch = isText(rawBatch.first)
        ? rawBatch
        : coalesceDesktopInputEvents(rawBatch);
    final wireBatch = <Map<String, Object?>>[];
    for (final e in batch) {
      if (e['target'] != null) {
        _keySequence++;
        wireBatch.add({...e, 'seq': _keySequence});
      } else {
        wireBatch.add(e);
      }
    }
    final expected = batch.length;
    _inFlightBatch = batch;
    if (_batchMayHoldMouse(batch)) _sessionMayHoldInput = true;
    final holdsEditor = batch.first['type'] == 'openEditor';
    final editing = batch.first['type'] == 'edit' && _session?.read != null;
    var outcome = RemoteInputOutcome.unconfirmed(expected);
    PlatformException? permissionError;
    var failureKind = '';
    var registrationFailed = false;
    try {
      if (!_inputSessionRegistered) {
        try {
          await _frontend.invokeMapMethod<String, Object?>(
            'sendComputerDesktopInput',
            {
              'id': targetId,
              'events': [
                {'type': 'control', 'session': session},
              ],
            },
          ).timeout(_inputRequestTimeout);
          if (!active()) return;
          _inputSessionRegistered = true;
        } on TimeoutException {
          registrationFailed = true;
          failureKind = 'timeout';
        } on PlatformException catch (error) {
          registrationFailed = true;
          if (_isControlError(error)) {
            permissionError = error;
          } else {
            failureKind = _isTimeoutError(error) ? 'timeout' : 'failed';
          }
        } catch (_) {
          registrationFailed = true;
          failureKind = 'failed';
        }
      }
      if (!registrationFailed) {
        try {
          final res = await _frontend.invokeMapMethod<String, Object?>(
            'sendComputerDesktopInput',
            {'id': targetId, 'events': wireBatch},
          ).timeout(_inputRequestTimeout);
          if (!active()) return;
          final hostInputSeq = (res?['inputSeq'] as num?)?.toInt();
          if (hostInputSeq != null) _keySequence = hostInputSeq;
          outcome = classifyRemoteInputOutcome(res, expected);
          if (holdsEditor && outcome.applied > 0) {
            outcome = RemoteInputOutcome(
              status: outcome.status,
              applied: outcome.applied,
              total: outcome.total,
              editor: outcome.editor ?? const {'mode': 'legacy'},
              cursor: outcome.cursor,
            );
          }
        } on TimeoutException {
          failureKind = 'timeout';
        } on PlatformException catch (error) {
          if (_isControlError(error)) {
            permissionError = error;
          } else {
            failureKind = _isTimeoutError(error) ? 'timeout' : 'failed';
          }
        } on MissingPluginException {
          failureKind = 'failed';
        } catch (_) {
          failureKind = 'failed';
        }
      }
    } finally {
      if (!active()) return;
      _inFlightBatch = null;
      _sendBusy = false;
      final confirmed =
          failureKind.isEmpty && permissionError == null ? outcome.applied : 0;
      _completeBatchEvents(batch, confirmed, outcome.editor);
      if (permissionError == null && failureKind.isEmpty) {
        if (outcome.status != RemoteInputOutcomeStatus.unconfirmed) {
          final rtt = _now - inputClock;
          _inputRtt = rtt.isNegative ? 0 : rtt.inMilliseconds;
          _noteConfirmed(Duration(milliseconds: _inputRtt!), outcome.applied,
              outcome.total);
          if (_autoQuality) {
            _linkQuality.observe(_inputRtt!, _now);
            _updateAutoQuality();
          }
          if (!_batchMayHoldMouse(batch)) _sessionMayHoldInput = false;
        }
        final shape = outcome.cursor;
        if (shape != null && shape.isNotEmpty && shape != _cursorShape) {
          setState(() => _cursorShape = shape);
        }
        if (!mounted) return;
        if (outcome.status == RemoteInputOutcomeStatus.partial) {
          _showInputNotice(_t(
              context,
              'Only ${outcome.applied} of ${outcome.total} input actions were confirmed. Check the Mac screen.',
              '仅确认了 ${outcome.applied}/${outcome.total} 个输入动作，请检查 Mac 画面。'));
        } else if (outcome.status == RemoteInputOutcomeStatus.unconfirmed &&
            !editing &&
            _batchNeedsNotice(batch)) {
          _showInputNotice(_t(
              context,
              'Input not confirmed. Check the Mac screen.',
              '未收到输入确认，请检查 Mac 画面。'));
        }
      } else if (permissionError != null) {
        _handleControlFailure(permissionError);
      } else {
        if (!mounted) return;
        if (_batchMayHoldMouse(batch)) _sessionMayHoldInput = true;
        final text = failureKind == 'timeout'
            ? _t(
                context,
                'Input timed out. Check the Mac screen before trying again.',
                '输入确认超时，请先检查 Mac 画面再重试。')
            : _t(
                context,
                'Input not sent. Check the connection and Mac screen.',
                '输入未送达，请检查连接和 Mac 画面。');
        if (!editing && _batchNeedsNotice(batch)) _showInputNotice(text);
      }
      if (_pending.isNotEmpty && _inputReady) {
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
    // Coordinates belong to the accepted picture of this input session only.
    if (!_inputReady) return;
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
      _twoFingerTracker = TwoFingerGestureTracker([
        _pointers.values.elementAt(0),
        _pointers.values.elementAt(1),
      ], preferPinch: _zoom > 1.01);
      _multiTouchHold = true;
      _pinching = false;
      _twoFingerDownAt = DateTime.now();
      _twoFingerMoved = false;
      _scrollCentroid = _centroid();
    } else if (_pointers.length >= 3) {
      _holdTimer?.cancel();
      _multiTouchHold = true;
      _twoFingerTracker = null;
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
      final tracker = _twoFingerTracker;
      if (tracker == null) return;
      final pts = _pointers.values.toList(growable: false);
      if (pts.length < 2) return;
      final step = tracker.update(pts.sublist(0, 2));
      if (step.mode == TwoFingerGestureMode.undecided) return;
      _scrolled = _twoFingerMoved = true;
      if (step.mode == TwoFingerGestureMode.pinch) {
        _pinching = true;
        setState(() {
          final oldZoom = _zoom;
          final nextZoom = (_zoom * step.scaleFactor).clamp(1.0, 5.0);
          if (nextZoom <= 1.02) {
            _zoom = 1.0;
            _pan = Offset.zero;
          } else {
            final ratio = oldZoom > 0 ? nextZoom / oldZoom : 1.0;
            _zoom = nextZoom;
            _pan = _pan * ratio + step.panDelta;
          }
        });
        return;
      }
      _pinching = false;
      final delta = step.panDelta;
      if ((_zoom > 1 || _fit != BoxFit.contain || _keyboardPannable) &&
          delta.distance > 0) {
        setState(() => _pan += delta);
        return;
      }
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
        }
      }
      return;
    }
    if (_pointers.length != 1 || _pinching || _multiTouchHold) return;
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
    unawaited(_afterClick(
        target, _mouse('click', target, clickCount: isDoubleTap ? 2 : 1)));
  }

  void _pointerUp(PointerEvent event) {
    if (!_pointers.containsKey(event.pointer)) return;
    if (event is PointerCancelEvent) {
      _releaseActiveDrag(notifyUi: true);
      _pinching = false;
      _twoFingerTracker = null;
      _multiTouchHold = false;
      _twoFingerDownAt = null;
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
    if (_pointers.isEmpty) {
      _pinching = false;
      _twoFingerTracker = null;
      _multiTouchHold = false;
    } else if (_pinching || _twoFingerTracker != null) {
      _scrollCentroid = _centroid();
      return;
    }
    if (_pointers.isNotEmpty) {
      if (wasMultiFinger &&
          _pointers.length == 1 &&
          twoStart != null &&
          !twoMoved &&
          !_scrolled &&
          DateTime.now().difference(twoStart) <=
              const Duration(milliseconds: 260)) {
        _twoFingerDownAt = null;
        _scrolled = true;
        _rightClick();
      }
      _scrollCentroid = _centroid();
      return;
    }
    final endedMultiTouch = wasMultiFinger || _multiTouchHold;
    _twoFingerTracker = null;
    _multiTouchHold = false;
    _twoFingerDownAt = null;
    _threeFingerStart = null;
    _scrollAccumX = 0;
    _scrollAccumY = 0;
    if (endedMultiTouch) {
      _press = null;
      _dragging = false;
      _trackpadStart = null;
      _scrollCentroid = null;
      _scrolled = false;
      return;
    }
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
    if (!_controlAvailable) {
      _notifyControlBlocked();
      return;
    }
    if (!_inputReady) return;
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
    if (!_controlAvailable) {
      _notifyControlBlocked();
      return;
    }
    if (!_inputReady) return;
    unawaited(HapticFeedback.selectionClick());
    _queueImmediate({
      'type': 'key',
      'key': key,
      if (modifiers.isNotEmpty) 'modifiers': modifiers,
    });
  }

  Future<void> _pastePhoneClipboard() async {
    if (!_controlAvailable) {
      _notifyControlBlocked();
      return;
    }
    if (!_inputReady) return;
    final generation = _generation;
    final data = await Clipboard.getData(Clipboard.kTextPlain);
    if (generation != _generation || !_inputReady) return;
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
          content: Text(_t(context, 'Paste in smaller parts or upload a file.',
              '内容过长，请分段粘贴或上传文件。'))));
      return;
    }
    if (!await _sendKeyboardEvent({'type': 'paste', 'text': text}) || !mounted)
      return;
    ScaffoldMessenger.maybeOf(context)?.showSnackBar(
      SnackBar(
        content: Text(
            _t(context, 'Pasted phone clipboard to Mac', '已把手机剪贴板粘贴到 Mac')),
        duration: const Duration(milliseconds: 1400),
      ),
    );
  }

  Future<void> _copyDiagnostics() async {
    await Clipboard.setData(ClipboardData(
        text:
            'Mac $_label\nframe ${_frameWidth}x$_frameHeight inputSeq=$_frameSeq '
            'codec=$_codecLabel live=$_pictureReady measuredFps=$_fps '
            'targetFps=${_textureId == null ? "n/a" : _targetFps} '
            'inputRttMs=${_inputRtt ?? "n/a"} '
            'hostAgeAtSendMs=${_hostAgeMs ?? "n/a"} '
            'sinceReceiptMs=${_receivedAt == null ? "n/a" : DateTime.now().millisecondsSinceEpoch - _receivedAt!} '
            'firstRenderMs=${_firstRenderMs ?? "n/a"} '
            'renderIntervalMs=${_renderIntervalMs?.toStringAsFixed(1) ?? "n/a"}\n'
            'screenRecording=${_info['screenRecording']} '
            'accessibility=${_info['accessibility']} '
            'control=${_controlState.name} '
            'lastConfirmed=${_linkStatus.lastConfirmedAt == null ? "n/a" : "yes"} '
            'running=${_info['running']}'));
    if (!mounted) return;
    ScaffoldMessenger.maybeOf(context)
        ?.showSnackBar(SnackBar(content: Text(_t(context, 'Copied', '已复制'))));
  }

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final studioCanvas = Column(children: [
      if (!_showKeyboard)
        SafeArea(
            top: widget.embedded,
            bottom: false,
            child: _deviceBar(context, scheme)),
      Expanded(
        child: Stack(
          fit: StackFit.expand,
          children: [
            if (_privacyMask)
              MozePrivacyCurtain(onResume: _togglePrivacy)
            else
              _screen(context, scheme),
            if (!_privacyMask && (_errorText != null || !_screenGranted))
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
            if (_inlineUploadFiles != null)
              Positioned.fill(
                child: SafeArea(
                  top: widget.embedded,
                  bottom: false,
                  child: Padding(
                    padding: EdgeInsets.fromLTRB(
                      12,
                      _hudExpanded ? 146 : 8,
                      12,
                      64,
                    ),
                    child: Align(
                      alignment: Alignment.topCenter,
                      child: Offstage(
                        offstage: _showKeyboard || _privacyMask,
                        child: ConstrainedBox(
                          constraints: const BoxConstraints(maxWidth: 460),
                          child: MozeDesktopUploadPanel(
                            key: ValueKey(
                                'remote-upload-session-$_inlineUploadSession'),
                            _computerId,
                            _label,
                            _inlineUploadFiles!,
                            workspace: WorkspaceScope.pinnedScope ?? 'local',
                            resumePendingId: _inlineUploadResumePendingId,
                            modal: false,
                            collapsed: _uploadCollapsed,
                            onToggleCollapsed: () {
                              final islands = MozeV070IslandCoordinator.shared;
                              setState(() {
                                _uploadCollapsed = !_uploadCollapsed;
                                if (!_uploadCollapsed) _hudExpanded = false;
                              });
                              if (_uploadCollapsed) {
                                islands.close(_uploadIslandId);
                              } else {
                                islands.request(_uploadIslandId);
                              }
                            },
                            onClose: _closeInlineUpload,
                            onReupload: _reuploadInline,
                          ),
                        ),
                      ),
                    ),
                  ),
                ),
              ),
            if (!_showKeyboard &&
                !_privacyMask &&
                (_windowsOpen || _showShortcuts))
              Positioned(
                left: 8,
                right: 8,
                bottom: 6,
                child: SafeArea(
                    top: false,
                    bottom: false,
                    child: _toolShelf(context, scheme)),
              ),
            if (!_showKeyboard && _hudExpanded)
              Positioned.fill(
                child: SafeArea(
                    top: false,
                    bottom: false,
                    child: Align(
                      alignment: Alignment.topCenter,
                      child: SingleChildScrollView(
                        primary: false,
                        padding: const EdgeInsets.fromLTRB(8, 6, 8, 12),
                        child: ConstrainedBox(
                            constraints: const BoxConstraints(maxWidth: 680),
                            child: _topHud(context)),
                      ),
                    )),
              ),
          ],
        ),
      ),
      if (!_privacyMask)
        ConstrainedBox(
            constraints: BoxConstraints(
                maxHeight: math.max(
                    60,
                    MediaQuery.sizeOf(context).height -
                        MediaQuery.viewInsetsOf(context).bottom -
                        MediaQuery.paddingOf(context).vertical -
                        1)),
            child: LayoutBuilder(
              builder: (context, box) => _controlDeck(context, scheme,
                  box.maxWidth - MediaQuery.paddingOf(context).horizontal),
            )),
    ]);

    if (widget.embedded) {
      final embeddedContent = Container(
        color: scheme.surface,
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
    return AnnotatedRegion<SystemUiOverlayStyle>(
      value: (scheme.brightness == Brightness.dark
              ? SystemUiOverlayStyle.light
              : SystemUiOverlayStyle.dark)
          .copyWith(
        statusBarColor: Colors.transparent,
        systemNavigationBarColor: scheme.surface,
      ),
      child: Scaffold(
        backgroundColor: scheme.surface,
        body: SafeArea(child: studioCanvas),
      ),
    );
  }

  Widget _deviceBar(BuildContext context, ColorScheme scheme) {
    final healthy = _pictureReady && _controlAvailable && !_privacyMask;
    final detail = _privacyMask
        ? _t(context, 'Private', '隐私暂停')
        : !_controlAvailable && _pictureReady
            ? _t(context, 'View only', '仅查看')
            : _connectionStateText(context);
    final name = healthy && _transferSnapshot?.busy != true
        ? _label
        : _transferSnapshot?.busy == true
            ? _transferSummary(context)
            : detail;
    final back = widget.onExit != null || !widget.embedded;
    final expanded = _hudExpanded;
    Widget group(List<Widget> actions) =>
        Stack(alignment: Alignment.center, children: [
          Positioned.fill(
              top: 4,
              bottom: 4,
              left: 3,
              right: 3,
              child: DecoratedBox(
                  decoration: BoxDecoration(
                      color: scheme.surfaceContainerHigh.withValues(alpha: .68),
                      borderRadius: BorderRadius.circular(24)))),
          Material(
              type: MaterialType.transparency,
              child: Row(mainAxisSize: MainAxisSize.min, children: actions))
        ]);
    return Material(
        color: scheme.surface,
        child: SizedBox(
            height: 48,
            child: Padding(
                padding: const EdgeInsets.symmetric(horizontal: 6),
                child: Row(children: [
                  if (back)
                    group([
                      IconButton(
                          tooltip: MaterialLocalizations.of(context)
                              .backButtonTooltip,
                          onPressed: widget.onExit ??
                              () => Navigator.of(context).maybePop(),
                          icon:
                              const AppIcon(Icons.arrow_back_rounded, size: 21))
                    ]),
                  Expanded(
                      child: Align(
                          alignment: Alignment.center,
                          child: InkWell(
                              key: ValueKey(expanded
                                  ? 'remote-status-collapse'
                                  : 'remote-status-expand'),
                              borderRadius: BorderRadius.circular(24),
                              focusNode: expanded ? null : _statusExpandFocus,
                              onLongPress: _copyDiagnostics,
                              onTap: () {
                                if (expanded) {
                                  _collapseStatusIsland();
                                  return;
                                }
                                setState(() {
                                  _windowsOpen = false;
                                  _showShortcuts = false;
                                });
                                _requestStatusIsland();
                              },
                              child: SizedBox(
                                  height: 48,
                                  child: Padding(
                                      padding: const EdgeInsets.symmetric(
                                          horizontal: 8),
                                      child: Row(
                                          mainAxisSize: MainAxisSize.min,
                                          children: [
                                            Container(
                                                width: 7,
                                                height: 7,
                                                decoration: BoxDecoration(
                                                    color: healthy
                                                        ? const Color(
                                                            0xFF23B685)
                                                        : const Color(
                                                            0xFFE39731),
                                                    shape: BoxShape.circle)),
                                            const SizedBox(width: 7),
                                            Flexible(
                                                child: Text(name,
                                                    maxLines: 1,
                                                    overflow:
                                                        TextOverflow.ellipsis,
                                                    semanticsLabel:
                                                        '$_label · $detail',
                                                    style: TextStyle(
                                                        color: scheme.onSurface,
                                                        fontSize: 16,
                                                        fontWeight:
                                                            FontWeight.w600))),
                                            const SizedBox(width: 3),
                                            AppIcon(
                                                expanded
                                                    ? Icons.expand_less_rounded
                                                    : Icons.expand_more_rounded,
                                                color: scheme.onSurfaceVariant,
                                                size: 18)
                                          ])))))),
                  if (!_privacyMask)
                    group([
                      IconButton(
                          key: const ValueKey('remote-windows'),
                          tooltip: _t(context, 'Windows, display and upload',
                              '窗口、显示与上传'),
                          onPressed: () {
                            if (_hudExpanded) _collapseStatusIsland();
                            setState(() {
                              _showShortcuts = false;
                              _windowsOpen = !_windowsOpen;
                            });
                          },
                          icon: AppIcon(Icons.filter_none_rounded,
                              size: 20,
                              color: _windowsOpen
                                  ? scheme.primary
                                  : scheme.onSurface)),
                      IconButton(
                          key: const ValueKey('remote-privacy-mask'),
                          tooltip: _t(context, 'Privacy pause', '隐私暂停'),
                          onPressed: _togglePrivacy,
                          icon: const AppIcon(Icons.visibility_off_outlined,
                              size: 21)),
                    ]),
                ]))));
  }

  Widget _toolShelf(BuildContext context, ColorScheme scheme) {
    Widget action(String key, IconData icon, String label, VoidCallback tap,
        {bool selected = false, FocusNode? focus}) {
      return Expanded(
          child: Tooltip(
              message: key == 'remote-upload'
                  ? _t(context, 'Upload to Mac', '上传到 Mac')
                  : label,
              child: InkWell(
                  key: ValueKey(key),
                  onTap: tap,
                  focusNode: focus,
                  borderRadius: BorderRadius.circular(16),
                  child: SizedBox(
                      height: 48,
                      child: Center(
                          child: FittedBox(
                              fit: BoxFit.scaleDown,
                              child: Row(
                                  mainAxisSize: MainAxisSize.min,
                                  children: [
                                    AppIcon(icon,
                                        size: 18,
                                        color: selected
                                            ? scheme.primary
                                            : scheme.onSurface),
                                    const SizedBox(width: 5),
                                    Text(label,
                                        style: TextStyle(
                                            fontSize: 13,
                                            fontWeight: FontWeight.w500,
                                            color: selected
                                                ? scheme.primary
                                                : scheme.onSurface)),
                                  ])))))));
    }

    return Center(
        child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 620),
            child: MozeLiquidSurface(
                shape: RoundedSuperellipseBorder(
                    borderRadius: BorderRadius.circular(23)),
                style: mozeGlassStyle(scheme, menu: true),
                child: Padding(
                    padding:
                        const EdgeInsets.symmetric(horizontal: 6, vertical: 4),
                    child: _showShortcuts
                        ? _shortcutsStrip(context)
                        : Column(mainAxisSize: MainAxisSize.min, children: [
                            _runningAppsDock(context, scheme),
                            Divider(
                                height: 1,
                                color: scheme.outlineVariant
                                    .withValues(alpha: .4)),
                            Row(children: [
                              action('remote-local-fit', Icons.fit_screen,
                                  _t(context, 'Scale', '比例'), _openFitMenu),
                              action(
                                  'remote-fit-phone',
                                  Icons.stay_current_portrait_outlined,
                                  _t(context, 'Fit phone', '适配手机'), () {
                                if (_selectingWindow) return;
                                final next = !_fitPhoneAspect;
                                if (_activeWindowId > 0 && next) {
                                  unawaited(_selectWindow(_activeWindowId,
                                      fit: true));
                                } else {
                                  setState(() => _fitPhoneAspect = next);
                                }
                              }, selected: _fitPhoneAspect),
                              action(
                                  'remote-upload',
                                  Icons.file_upload_outlined,
                                  _t(context, 'Upload', '上传'), () {
                                setState(() => _windowsOpen = false);
                                unawaited(_pickInlineUpload());
                              }, focus: _uploadActionFocus),
                            ]),
                          ])))));
  }

  Widget _controlDeck(
      BuildContext context, ColorScheme scheme, double available) {
    void mode(bool mouse) {
      if (mouse == _trackpadMode) return;
      _releaseActiveDrag();
      setState(() => _trackpadMode = mouse);
    }

    Widget button(String key, String label, IconData icon, VoidCallback tap,
        {bool active = false, bool primary = false}) {
      final foreground = primary
          ? scheme.onPrimary
          : active
              ? scheme.primary
              : scheme.onSurface;
      return Expanded(
          child: Semantics(
              button: true,
              selected: active,
              child: Tooltip(
                  message: label,
                  child: InkWell(
                      key: ValueKey(key),
                      borderRadius: BorderRadius.circular(24),
                      onTap: tap,
                      child: SizedBox(
                          height: 48,
                          child: Center(
                              child: AnimatedContainer(
                                  duration:
                                      MediaQuery.disableAnimationsOf(context)
                                          ? Duration.zero
                                          : const Duration(milliseconds: 150),
                                  curve: Curves.easeOut,
                                  // Keep the highlight independent of icon size and label length.
                                  width: primary ? 44 : double.infinity,
                                  height: primary ? 44 : 40,
                                  margin:
                                      const EdgeInsets.symmetric(horizontal: 5),
                                  decoration: BoxDecoration(
                                      borderRadius: BorderRadius.circular(22),
                                      color: primary
                                          ? scheme.primary
                                          : active
                                              ? scheme.surfaceContainerLowest
                                              : Colors.transparent,
                                      boxShadow: active
                                          ? [
                                              BoxShadow(
                                                  color: scheme.shadow
                                                      .withValues(alpha: .08),
                                                  blurRadius: 4,
                                                  offset: const Offset(0, 1))
                                            ]
                                          : null),
                                  child: Column(
                                      mainAxisAlignment:
                                          MainAxisAlignment.center,
                                      children: [
                                        AppIcon(icon,
                                            color: foreground,
                                            size: primary ? 22 : 19),
                                        if (!primary &&
                                            MediaQuery.textScalerOf(context)
                                                    .scale(11) <
                                                16)
                                          Padding(
                                              padding:
                                                  const EdgeInsets.symmetric(
                                                      horizontal: 4),
                                              child: FittedBox(
                                                  fit: BoxFit.scaleDown,
                                                  child: Text(label,
                                                      maxLines: 1,
                                                      style: TextStyle(
                                                          color: foreground,
                                                          fontSize: 11,
                                                          height: 1.25,
                                                          fontWeight: active
                                                              ? FontWeight.w600
                                                              : FontWeight
                                                                  .w500)))),
                                      ]))))))));
    }

    Widget cluster(int flex, List<Widget> actions) => Expanded(
        flex: flex,
        child: Stack(alignment: Alignment.center, children: [
          Positioned.fill(
              left: 2,
              right: 2,
              top: 1,
              bottom: 1,
              child: DecoratedBox(
                  decoration: BoxDecoration(
                      color: scheme.surfaceContainerHigh.withValues(alpha: .65),
                      borderRadius: BorderRadius.circular(24)))),
          Material(
              type: MaterialType.transparency, child: Row(children: actions))
        ]));
    final controls = Row(children: [
      cluster(2, [
        button('remote-mode', _t(context, 'Mouse', '鼠标'), Icons.mouse_outlined,
            () => mode(true),
            active: _trackpadMode),
        button('remote-touch', _t(context, 'Touch', '触摸'),
            Icons.touch_app_outlined, () => mode(false),
            active: !_trackpadMode),
      ]),
      cluster(3, [
        button(
            'drag-lock-toggle',
            _dragLocked
                ? _t(context, 'Release', '释放')
                : _t(context, 'Drag', '拖拽'),
            _dragLocked ? Icons.lock_open_rounded : Icons.pan_tool_alt_outlined,
            _toggleDragLock,
            active: _dragLocked),
        button('right-click', _t(context, 'Right', '右键'), Icons.ads_click,
            _rightClick),
        button('remote-shortcuts', _t(context, 'Shortcuts', '快捷'),
            Icons.keyboard_command_key_rounded, () {
          if (_hudExpanded) _collapseStatusIsland();
          setState(() {
            _windowsOpen = false;
            _showShortcuts = !_showShortcuts;
          });
        }, active: _showShortcuts),
      ]),
      button(
          'remote-keyboard-toggle',
          _t(context, 'Keyboard', '键盘输入'),
          _probing ? Icons.hourglass_top : Icons.keyboard_outlined,
          _toggleKeyboard,
          primary: true),
    ]);
    return Material(
        color: scheme.surface,
        child: SafeArea(
            top: false,
            bottom: widget.embedded,
            child: Padding(
                padding: const EdgeInsets.symmetric(horizontal: 6),
                child: Column(mainAxisSize: MainAxisSize.min, children: [
                  if (!_showKeyboard && _pictureReady && !_controlAvailable)
                    _controlBlockedBanner(context),
                  if (_showKeyboard) ...[
                    if (_session == null)
                      Row(children: [
                        IconButton(
                            key: const ValueKey('remote-return-to-screen'),
                            onPressed: _toggleKeyboard,
                            tooltip: _t(context, 'Screen', '回到画面'),
                            icon: const AppIcon(Icons.keyboard_hide_outlined)),
                        Expanded(
                            child: Text(
                                !_blocked && _liveWithoutSnapshot && !_secure
                                    ? _t(
                                        context,
                                        'Existing Mac text isn’t shown here.',
                                        '仅输入新文字，原文在 Mac 上')
                                    : _label,
                                style: TextStyle(
                                    color: scheme.onSurfaceVariant,
                                    fontSize: 13),
                                maxLines: 2,
                                overflow: TextOverflow.ellipsis)),
                        TextButton(
                            onPressed: () => _sendShortcut('escape', const []),
                            child: const Text('Esc')),
                      ]),
                    Flexible(
                        child: SingleChildScrollView(
                            child: _keyboardDrawer(context))),
                  ] else if (available >= 300)
                    ConstrainedBox(
                        constraints: const BoxConstraints(maxWidth: 600),
                        child: controls)
                  else
                    SingleChildScrollView(
                        scrollDirection: Axis.horizontal,
                        child: SizedBox(width: 288, child: controls)),
                ]))));
  }

  Widget _controlBlockedBanner(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return Container(
      key: const ValueKey('remote-control-blocked'),
      margin: const EdgeInsets.only(bottom: 4),
      padding: const EdgeInsets.fromLTRB(10, 6, 6, 4),
      decoration: BoxDecoration(
        color: scheme.errorContainer,
        borderRadius: BorderRadius.circular(12),
      ),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            _controlRestoreHint(),
            key: const ValueKey('remote-control-restore-hint'),
            maxLines: 3,
            overflow: TextOverflow.ellipsis,
            style: TextStyle(
                color: scheme.onErrorContainer, fontSize: 12, height: 1.3),
          ),
          Align(
            alignment: Alignment.centerRight,
            child: TextButton(
              key: const ValueKey('remote-control-check'),
              onPressed: _infoBusy
                  ? null
                  : () => unawaited(_loadInfo(keepStream: true)),
              style: TextButton.styleFrom(
                foregroundColor: scheme.onErrorContainer,
                minimumSize: const Size(48, 36),
                padding: const EdgeInsets.symmetric(horizontal: 8),
              ),
              child: Text(_t(context, 'Check again', '重新检查')),
            ),
          ),
        ],
      ),
    );
  }

  Future<void> _openFitMenu() async {
    final targetWindow = _activeWindowId;
    final generation = _generation;
    final selection = await showModalBottomSheet<String>(
        context: context,
        showDragHandle: true,
        builder: (sheet) => SafeArea(
                child: ListView(shrinkWrap: true, children: [
              for (final row in [
                (
                  'fit',
                  _t(context, 'Fit entire screen', '完整显示'),
                  BoxFit.contain
                ),
                ('fill', _t(context, 'Fill screen', '填满屏幕'), BoxFit.cover),
                ('actual', '100%', BoxFit.none)
              ])
                ListTile(
                    key: ValueKey('fit-${row.$1}'),
                    title: Text(row.$2),
                    trailing: _fit == row.$3 && _zoom == 1
                        ? const Icon(Icons.check)
                        : null,
                    onTap: () => Navigator.pop(sheet, row.$1)),
              if (targetWindow > 0) ...[
                const Divider(),
                ListTile(
                    key: const ValueKey('resize-mac-window'),
                    title: Text(_t(
                        context, 'Resize Mac window to phone', '让 Mac 窗口适配手机')),
                    subtitle: _fitPhoneAspect
                        ? Text(_t(context, 'Applied', '已适配'))
                        : null,
                    onTap: () => Navigator.pop(sheet, 'window')),
              ],
            ])));
    if (!mounted ||
        selection == null ||
        generation != _generation ||
        targetWindow != _activeWindowId) return;
    if (selection == 'window') {
      if (targetWindow > 0) await _selectWindow(targetWindow, fit: true);
      return;
    }
    _releaseActiveDrag();
    setState(() {
      _fit = switch (selection) {
        'fill' => BoxFit.cover,
        'actual' => BoxFit.none,
        _ => BoxFit.contain
      };
      _zoom = 1;
      _pan = Offset.zero;
    });
  }

  Widget _shortcutsStrip(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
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
                color: scheme.surfaceContainerHighest,
                borderRadius: BorderRadius.circular(12),
              ),
              child: ConstrainedBox(
                constraints: const BoxConstraints(minWidth: 28),
                child: Row(
                  mainAxisAlignment: MainAxisAlignment.center,
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    if (icon != null) ...[
                      AppIcon(icon, size: 14, color: scheme.onSurfaceVariant),
                      const SizedBox(width: 5),
                    ],
                    Text(label,
                        maxLines: 1,
                        style: TextStyle(
                          color: scheme.onSurface,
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
            label: _customModifier.isEmpty
                ? _customKey
                : '$_customModifier+$_customKey',
            onTap: () => _sendShortcut(
                _customKey, _customModifier.isEmpty ? [] : [_customModifier]),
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
    final save = await showDialog<bool>(
        context: context,
        builder: (context) {
          return StatefulBuilder(
              builder: (context, update) => AlertDialog(
                    scrollable: true,
                    title: Text(_t(context, 'Remote shortcut', '远控快捷键')),
                    content: Column(mainAxisSize: MainAxisSize.min, children: [
                      DropdownButton<String>(
                        isExpanded: true,
                        value: modifier,
                        items: ['', 'cmd', 'ctrl', 'alt', 'shift']
                            .map((value) => DropdownMenuItem(
                                value: value,
                                child: Text(value.isEmpty
                                    ? _t(context, 'No modifier', '无修饰键')
                                    : value)))
                            .toList(),
                        onChanged: (value) =>
                            update(() => modifier = value ?? ''),
                      ),
                      DropdownButton<String>(
                        isExpanded: true,
                        value: key,
                        items: [
                          'tab',
                          'escape',
                          'left',
                          'right',
                          'up',
                          'down',
                          'c',
                          'v',
                          'z'
                        ]
                            .map((value) => DropdownMenuItem(
                                value: value, child: Text(value)))
                            .toList(),
                        onChanged: (value) =>
                            update(() => key = value ?? 'tab'),
                      ),
                    ]),
                    actions: [
                      TextButton(
                          onPressed: () => Navigator.of(context).pop(false),
                          child: Text(_t(context, 'Cancel', '取消'))),
                      FilledButton(
                          onPressed: () => Navigator.of(context).pop(true),
                          child: Text(_t(context, 'Save', '保存'))),
                    ],
                  ));
        });
    if (mounted && save == true)
      setState(() {
        _customKey = key;
        _customModifier = modifier;
      });
  }

  Widget _topHud(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final compact = MediaQuery.sizeOf(context).width < 580 ||
        MediaQuery.textScalerOf(context).scale(12) > 16;
    final frameDetail = _frameWidth > 0 && _frameHeight > 0
        ? '$_codecLabel · ${_fps.toStringAsFixed(0)}fps'
            '${_renderIntervalMs == null ? "" : " · ${_t(context, 'Frame interval', '帧间隔')} ${_renderIntervalMs!.toStringAsFixed(1)}ms"}'
            '${_inputRtt == null ? "" : " · ${_t(context, 'Input RTT', '输入往返')} ${_inputRtt}ms"}'
        : '$_codecLabel · ${_t(context, 'Waiting for a picture', '等待画面')}';
    final statusDetail =
        '${_qualityStatusLabel(context)} · ${_connectionStateText(context)} · $frameDetail';
    final status = compact
        ? '${_connectionStateText(context)} · ${_qualityStatusLabel(context)}'
        : '$_label · $statusDetail';
    return Focus(
      focusNode: _statusPanelFocus,
      canRequestFocus: true,
      onKeyEvent: (node, event) {
        if (event is KeyDownEvent &&
            event.logicalKey == LogicalKeyboardKey.escape) {
          _collapseStatusIsland();
          return KeyEventResult.handled;
        }
        return KeyEventResult.ignored;
      },
      child: Listener(
        behavior: HitTestBehavior.opaque,
        child: Container(
          padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 9),
          decoration: BoxDecoration(
            color: scheme.surfaceContainerLowest,
            boxShadow: [
              BoxShadow(
                  color: scheme.shadow.withValues(alpha: .09),
                  blurRadius: 18,
                  offset: const Offset(0, 5))
            ],
            borderRadius: BorderRadius.circular(22),
            border: Border.all(color: scheme.onSurface.withValues(alpha: 0.09)),
          ),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              MediaQuery.withClampedTextScaling(
                  maxScaleFactor: 1.15,
                  child: Row(
                    children: [
                      Expanded(
                        child: Tooltip(
                            message:
                                '$_label · $statusDetail · ${_qualityLabel(context)}',
                            child: Text(
                              status,
                              key: const ValueKey('remote-device-status'),
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: TextStyle(
                                color: scheme.onSurface,
                                fontSize: 16,
                                fontWeight: FontWeight.w600,
                              ),
                            )),
                      ),
                      const SizedBox(width: 6),
                      PopupMenuButton<String>(
                        key: const ValueKey('cursor-style-pill'),
                        tooltip: _t(context, 'Cursor style', '鼠标样式'),
                        color: scheme.surfaceContainerHigh,
                        initialValue: _cursorStyle,
                        onSelected: _setCursorStyle,
                        itemBuilder: (context) => [
                          PopupMenuItem(
                            value: 'windows',
                            child: Text(
                              _t(context, 'Windows Classic (White)',
                                  'Windows 经典 (白色)'),
                              style: TextStyle(
                                  color: scheme.onSurface, fontSize: 13),
                            ),
                          ),
                          PopupMenuItem(
                            value: 'macos',
                            child: Text(
                              _t(context, 'macOS Classic (Black)',
                                  'macOS 经典 (黑色)'),
                              style: TextStyle(
                                  color: scheme.onSurface, fontSize: 13),
                            ),
                          ),
                          PopupMenuItem(
                            value: 'host',
                            child: Text(
                              _t(context, 'Mac Native Cursor', 'Mac 系统原生指针'),
                              style: TextStyle(
                                  color: scheme.onSurface, fontSize: 13),
                            ),
                          ),
                        ],
                        child: Container(
                          padding: const EdgeInsets.symmetric(
                              horizontal: 10, vertical: 8),
                          decoration: BoxDecoration(
                            color: scheme.onSurface.withValues(alpha: 0.08),
                            borderRadius: BorderRadius.circular(12),
                          ),
                          child: Text(
                            compact
                                ? switch (_cursorStyle) {
                                    'macos' => 'Mac',
                                    'host' => _t(context, 'Host', '原生'),
                                    _ => 'Win',
                                  }
                                : _cursorStyleLabel(context),
                            style: TextStyle(
                              color: scheme.onSurface,
                              fontSize: 12,
                              fontWeight: FontWeight.w600,
                            ),
                          ),
                        ),
                      ),
                      const SizedBox(width: 4),
                      Tooltip(
                          message: '${_qualityStatusLabel(context)} · '
                              '${_t(context, 'Quality: tap to cycle, hold for automatic', '画质：点击切换，长按自动')}',
                          child: InkWell(
                            borderRadius: BorderRadius.circular(12),
                            key: const ValueKey('remote-quality-501'),
                            onTap: _privacyMask ? null : _cycleQuality,
                            onLongPress: _privacyMask
                                ? null
                                : () {
                                    _qualityIdle?.cancel();
                                    _qualityIdle = null;
                                    setState(
                                        () => _autoQuality = !_autoQuality);
                                    _linkQuality.reset();
                                    if (_autoQuality) _updateAutoQuality();
                                  },
                            child: Container(
                              padding: const EdgeInsets.symmetric(
                                  horizontal: 10, vertical: 8),
                              decoration: BoxDecoration(
                                color: scheme.onSurface.withValues(alpha: 0.08),
                                borderRadius: BorderRadius.circular(12),
                              ),
                              child: Text(
                                compact
                                    ? _t(context, 'Quality', '画质')
                                    : _autoQuality
                                        ? '${_t(context, 'Auto', '自动')} · ${_qualityShortLabel()}'
                                        : _qualityLabel(context),
                                key: const ValueKey('remote-quality-label'),
                                style: TextStyle(
                                  color: scheme.onSurface,
                                  fontSize: 12,
                                  fontWeight: FontWeight.w600,
                                ),
                              ),
                            ),
                          )),
                      const SizedBox(width: 4),
                      Tooltip(
                        message: _t(context, '4K stream (toggles 2.5K / 4K)', '4K 超清投屏（在 2.5K 与 4K 间切换）'),
                        child: InkWell(
                          key: const ValueKey('remote-quality-4k'),
                          borderRadius: BorderRadius.circular(12),
                          onTap: _privacyMask ? null : _toggle4kQuality,
                          child: Container(
                            padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 8),
                            decoration: BoxDecoration(
                              color: _streamMaxWidth == 3840
                                  ? scheme.primary.withValues(alpha: 0.2)
                                  : scheme.onSurface.withValues(alpha: 0.08),
                              borderRadius: BorderRadius.circular(12),
                            ),
                            child: Text(
                              '4K',
                              style: TextStyle(
                                color: _streamMaxWidth == 3840 ? scheme.primary : scheme.onSurface,
                                fontSize: 12,
                                fontWeight: FontWeight.w700,
                              ),
                            ),
                          ),
                        ),
                      ),
                      const SizedBox(width: 4),
                      InkWell(
                        key: const ValueKey('remote-retry-video'),
                        borderRadius: BorderRadius.circular(12),
                        onTap: _infoBusy || _privacyMask
                            ? null
                            : () => unawaited(_loadInfo()),
                        child: Tooltip(
                            message: _t(context, 'Reconnect · Retry H.264',
                                '重连 · 重试 H.264'),
                            child: SizedBox.square(
                                dimension: 42,
                                child: Center(
                                    child: AppIcon(Icons.refresh,
                                        size: 18,
                                        color: _infoBusy
                                            ? scheme.outline
                                            : scheme.onSurfaceVariant)))),
                      ),
                      if (widget.onOpenDevices != null)
                        InkWell(
                          borderRadius: BorderRadius.circular(12),
                          onTap: widget.onOpenDevices,
                          child: Padding(
                            padding: EdgeInsets.all(5),
                            child: AppIcon(Icons.tune_rounded,
                                size: 16, color: scheme.onSurfaceVariant),
                          ),
                        ),
                    ],
                  )),
              if (compact)
                Padding(
                  padding: const EdgeInsets.fromLTRB(0, 2, 0, 6),
                  child: Align(
                    alignment: Alignment.centerLeft,
                    child: Text(
                      frameDetail,
                      maxLines: 2,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        color: scheme.onSurfaceVariant,
                        fontSize: 12,
                        fontWeight: FontWeight.w500,
                      ),
                    ),
                  ),
                ),
              Divider(
                  height: 14,
                  color: scheme.outlineVariant.withValues(alpha: .45)),
              _RemoteLinkStatusBar(status: _linkStatus),
              _buildPermissionAndTransferRows(context),
            ],
          ),
        ),
      ),
    );
  }

  Widget _buildPermissionAndTransferRows(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final transfer = _transferSnapshot;
    Widget chip(String key, String label, Color color) => Container(
          key: ValueKey(key),
          padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
          decoration: BoxDecoration(
            color: color.withValues(alpha: 0.07),
            borderRadius: BorderRadius.circular(12),
          ),
          child: Text(
            label,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: TextStyle(
              color: color,
              fontSize: 10.5,
              fontWeight: FontWeight.w600,
            ),
          ),
        );
    final pictureColor = _privacyMask
        ? const Color(0xFFFFD28A)
        : _screenGranted
            ? scheme.primary
            : scheme.error;
    final inputColor = _controlAvailable
        ? scheme.primary
        : _controlState == RemoteControlState.checking
            ? scheme.outline
            : scheme.error;
    final showTransfer = transfer != null;
    return Padding(
      padding: const EdgeInsets.only(left: 0, right: 0, top: 4, bottom: 4),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Wrap(
            spacing: 6,
            runSpacing: 3,
            children: [
              chip(
                'remote-permission-picture',
                _picturePermissionLabel(context),
                pictureColor,
              ),
              chip(
                'remote-permission-input',
                _inputPermissionLabel(context),
                inputColor,
              ),
            ],
          ),
          if (showTransfer) ...[
            const SizedBox(height: 4),
            Row(
              children: [
                Expanded(
                  child: Text(
                    _transferSummary(context),
                    key: const ValueKey('remote-transfer-summary'),
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                      color: scheme.onSurfaceVariant,
                      fontSize: 11.5,
                      fontFeatures: [ui.FontFeature.tabularFigures()],
                    ),
                  ),
                ),
                if (transfer.busy)
                  TextButton(
                    key: const ValueKey('remote-transfer-stop'),
                    style: TextButton.styleFrom(
                      foregroundColor: const Color(0xFFFFD28A),
                      minimumSize: const Size(48, 36),
                      visualDensity: VisualDensity.compact,
                      padding: const EdgeInsets.symmetric(horizontal: 8),
                    ),
                    onPressed: () => unawaited(
                        MozeRemoteTransferMonitor.shared.requestStop()),
                    child: Text(
                      _t(context, 'Stop', '停止'),
                      maxLines: 1,
                    ),
                  ),
              ],
            ),
            if (transfer.busy)
              LinearProgressIndicator(
                key: const ValueKey('remote-transfer-progress'),
                value: transfer.fraction,
                minHeight: 3,
              ),
          ],
        ],
      ),
    );
  }

  Widget _screen(BuildContext context, ColorScheme scheme) {
    // Scaffold consumes the IME insets before laying out its body. An embedded
    // viewer may itself sit inside another already-resized scaffold.
    final view = View.of(context);
    final inset = math.max(MediaQuery.viewInsetsOf(context).bottom,
        view.viewInsets.bottom / view.devicePixelRatio);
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
      // Keep tall Mac windows legible when the phone IME consumes half the
      // viewport. The same rect drives hit testing and cursor rendering.
      final followField = _showKeyboard &&
          _fit == BoxFit.contain &&
          aspect < 1 &&
          inset > 0 &&
          _keyboardAnchor != null;
      final width = _zoom *
          switch (_fit) {
            BoxFit.cover => cover,
            BoxFit.none when _frameWidth > 0 =>
              _frameWidth / MediaQuery.devicePixelRatioOf(context),
            _ when followField =>
              math.min(viewport.width, (viewport.height + inset) * aspect),
            _ => contain,
          };
      final height = width / aspect;
      final dx = math.max(0.0, (width - viewport.width) / 2);
      final dy = math.max(0.0, (height - viewport.height) / 2);
      _keyboardPannable = followField && dy > 0;
      final focusY =
          followField ? ((.5 - _keyboardAnchor!) * height).clamp(-dy, dy) : 0.0;
      _pan = Offset(
          _pan.dx.clamp(-dx, dx), _pan.dy.clamp(-dy - focusY, dy - focusY));
      final rect = Rect.fromCenter(
          center: viewport.center(Offset.zero) + _pan + Offset(0, focusY),
          width: width,
          height: height);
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
                  : ValueListenableBuilder<ui.Image?>(
                      valueListenable: _frameImage,
                      builder: (context, image, _) {
                        if (image != null) {
                          return RawImage(
                            image: image,
                            key: const ValueKey('mac-desktop-frame'),
                            fit: BoxFit.fill,
                            filterQuality: FilterQuality.medium,
                          );
                        }
                        return Container(
                          color: const Color(0xFF08090C),
                          alignment: Alignment.center,
                          child: FittedBox(
                            fit: BoxFit.scaleDown,
                            child: Column(
                              mainAxisSize: MainAxisSize.min,
                              children: [
                                if (_streaming || _infoBusy)
                                  const CircularProgressIndicator(
                                      strokeWidth: 2)
                                else
                                  const AppIcon(Icons.desktop_windows_outlined,
                                      size: 40, color: Colors.white38),
                                const SizedBox(height: 10),
                                Text(
                                  _streaming
                                      ? _t(
                                          context,
                                          'Waiting for the Mac picture…',
                                          '正在等待 Mac 画面…')
                                      : _t(
                                          context,
                                          'The desktop stream is paused.',
                                          '桌面画面已暂停。'),
                                  style: const TextStyle(color: Colors.white54),
                                ),
                              ],
                            ),
                          ),
                        );
                      }),
            ),
          ),
          if (_waitingForFrame &&
              (_textureId != null || _frameImage.value != null))
            Positioned.fill(
              child: ColoredBox(
                color: const Color(0x9908090C),
                child: Center(
                  child: Semantics(
                      liveRegion: true,
                      child: Text(
                        _t(context, 'Waiting for a fresh frame · Input paused',
                            '等待新画面 · 输入已暂停'),
                        key: const ValueKey('mac-desktop-stale'),
                        style: const TextStyle(color: Colors.white70),
                      )),
                ),
              ),
            ),
          if (_pictureReady &&
              _cursorStyle != 'host' &&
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
          if (_zoom > 1.02)
            Positioned(
              top: 10,
              right: 10,
              child: Material(
                color: const Color(0xCC111318),
                borderRadius: BorderRadius.circular(18),
                child: InkWell(
                  key: const ValueKey('remote-zoom-reset'),
                  borderRadius: BorderRadius.circular(18),
                  onTap: () => setState(() {
                    _zoom = 1.0;
                    _pan = Offset.zero;
                  }),
                  child: Padding(
                    padding: const EdgeInsets.symmetric(
                        horizontal: 10, vertical: 6),
                    child: Text(
                      '${_zoom.toStringAsFixed(1)}× · ${_t(context, 'Reset', '还原')}',
                      style: const TextStyle(
                        color: Colors.white,
                        fontSize: 12,
                        fontWeight: FontWeight.w600,
                      ),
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
                onPressed: _pictureAllowed ? _start : null,
                icon: const AppIcon(Icons.play_arrow_rounded, size: 18),
                label: Text(_t(context, 'Resume', '继续画面')),
              ),
            ),
        ]),
      );
    });
  }

  Widget _runningAppsDock(BuildContext context, ColorScheme scheme) {
    final counts = <String, int>{};
    String nameOf(Map win) => '${win['appName'] ?? win['title'] ?? 'App'}';
    for (final win in _windows) {
      counts.update(nameOf(win), (n) => n + 1, ifAbsent: () => 1);
    }
    Widget destination(int index) {
      final win = index == 0 ? null : _windows[index - 1];
      final wid = (win?['windowId'] as num?)?.toInt() ?? 0;
      final pid = (win?['pid'] as num?)?.toInt();
      final name = win == null ? _t(context, 'Desktop', '全桌面') : nameOf(win);
      final label = win != null && counts[name]! > 1 ? '$name · #$wid' : name;
      final bytes = win == null
          ? null
          : _iconCache['${win['bundleId'] ?? win['appName'] ?? ''}'];
      final selected = _activeWindowId == wid;
      final ink = selected ? scheme.primary : scheme.onSurfaceVariant;
      return Semantics(
        button: true,
        selected: selected,
        child: Tooltip(
          message: label,
          child: InkWell(
            borderRadius: BorderRadius.circular(13),
            onTap: () => unawaited(win == null
                ? _selectWindow(0)
                : _selectWindow(wid, pid: pid, fit: _fitPhoneAspect)),
            child:
                Column(mainAxisAlignment: MainAxisAlignment.center, children: [
              if (bytes != null)
                ClipRRect(
                  borderRadius: BorderRadius.circular(5),
                  child: Image.memory(bytes,
                      width: 21, height: 21, fit: BoxFit.cover),
                )
              else
                AppIcon(
                    win == null
                        ? Icons.desktop_mac_outlined
                        : Icons.apps_outlined,
                    size: 21,
                    color: ink),
              const SizedBox(height: 2),
              Padding(
                padding: const EdgeInsets.symmetric(horizontal: 3),
                child: FittedBox(
                    fit: BoxFit.scaleDown,
                    child: Row(mainAxisSize: MainAxisSize.min, children: [
                      if (selected) ...[
                        Container(
                            width: 5,
                            height: 5,
                            decoration: BoxDecoration(
                                color: ink, shape: BoxShape.circle)),
                        const SizedBox(width: 4),
                      ],
                      ConstrainedBox(
                        constraints: const BoxConstraints(maxWidth: 84),
                        child: Text(
                            win != null && counts[name]! > 1 ? name : label,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: TextStyle(
                                color: ink,
                                fontSize: 10.5,
                                height: 1.15,
                                fontWeight: selected
                                    ? FontWeight.w700
                                    : FontWeight.w500)),
                      ),
                      if (win != null && counts[name]! > 1)
                        Text(' #$wid',
                            style: TextStyle(
                                color: ink, fontSize: 10.5, height: 1.15)),
                    ])),
              ),
            ]),
          ),
        ),
      );
    }

    return SizedBox(
      height: 48,
      child: Row(children: [
        IconButton(
          constraints: const BoxConstraints.tightFor(width: 48, height: 48),
          tooltip: _t(context, 'Refresh windows', '刷新窗口'),
          onPressed: _loadingWindows ? null : () => unawaited(_loadWindows()),
          icon: AppIcon(Icons.refresh_rounded,
              size: 19,
              color:
                  _loadingWindows ? scheme.outline : scheme.onSurfaceVariant),
        ),
        Expanded(child: LayoutBuilder(builder: (context, constraints) {
          // Keep complete targets at both edges, including in split screen.
          final count = _windows.length + 1;
          final perPage = math.max(1, (constraints.maxWidth / 65).floor());
          final pages = (count / perPage).ceil();
          return PageView.builder(
            key: PageStorageKey('remote-windows-$perPage-$pages'),
            itemCount: pages,
            itemBuilder: (context, page) => Row(children: [
              for (var i = 0; i < perPage; i++)
                Expanded(
                    child: page * perPage + i < count
                        ? destination(page * perPage + i)
                        : const SizedBox.shrink()),
            ]),
          );
        })),
      ]),
    );
  }

  Widget _keyboardDrawer(BuildContext context) {
    final session = _session;
    if (session != null) {
      return RemoteEditField(
          key: ObjectKey(session),
          session: session,
          loading: _probing || _entering,
          waitingReturn: _returnPending == session,
          enter: () => unawaited(_macReturn(session)),
          close: _toggleKeyboard,
          escape: () => _sendShortcut('escape', const []),
          live: () {
            if (session.paused) {
              unawaited(_reloadEditor(session, useLive: true));
            } else {
              setState(() {
                _editorReads?.cancel();
                session.dispose();
                _session = null;
              });
            }
          },
          reload: () => unawaited(_reloadEditor(session)));
    }
    return Column(mainAxisSize: MainAxisSize.min, children: [
      if (_blocked)
        TextButton(
            onPressed: () => unawaited(_openKeyboard()),
            child: Text(_t(context, 'Input paused · Check target again',
                '输入已暂停，点此重新确认目标'))),
      RemoteKeyboard(
        key: ValueKey(_target),
        draft: _keyboard,
        secure: _secure,
        ready: _streaming &&
            !_waitingForFrame &&
            !_blocked &&
            !_probing &&
            _controlAvailable,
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
                isPermission
                    ? Icons.lock_outline_rounded
                    : Icons.wifi_off_rounded,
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
                  ? _t(
                      context,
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
            const SizedBox(height: 8),
            Text(
              _t(
                  context,
                  'Only desktop access failed here. Device online, workspace readable and file access are checked separately and stay unverified until confirmed.',
                  '这里仅桌面连接未完成；设备在线、工作区可读、文件可访问分别确认，未确认前保持“尚未核实”。'),
              key: const ValueKey('remote-desktop-scope-note'),
              textAlign: TextAlign.center,
              style: const TextStyle(
                color: Colors.white60,
                fontSize: 12,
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
                        side: BorderSide(
                            color: Colors.white.withValues(alpha: 0.14)),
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
                        side: BorderSide(
                            color: Colors.white.withValues(alpha: 0.14)),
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
              _t(context, 'Mac needs two macOS permissions', 'Mac 还需要两个系统权限'),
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
                    side:
                        BorderSide(color: Colors.white.withValues(alpha: 0.14)),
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
              size: 14,
              color: granted ? const Color(0xFF34C759) : Colors.orange),
          const SizedBox(width: 7),
          Expanded(
            child: Text('$title · $path',
                style: const TextStyle(color: Colors.white70, fontSize: 11.5)),
          ),
        ]),
      );
}

class _RemoteLinkStatusBar extends StatelessWidget {
  const _RemoteLinkStatusBar({required this.status});
  final RemoteLinkStatus status;

  String _since(BuildContext context, DateTime? at) {
    if (at == null) return _t(context, 'None yet', '暂无');
    final diff = DateTime.now().difference(at);
    final seconds = diff.isNegative ? 0 : diff.inSeconds;
    if (seconds <= 1) return _t(context, 'Just now', '刚刚');
    if (seconds < 60) return _t(context, '$seconds s ago', '$seconds 秒前');
    final minutes = diff.inMinutes;
    if (minutes < 60) return _t(context, '$minutes min ago', '$minutes 分钟前');
    final h = at.hour.toString().padLeft(2, '0');
    final m = at.minute.toString().padLeft(2, '0');
    return '$h:$m';
  }

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: status,
      builder: (context, _) {
        final picture = switch (status.picture) {
          RemotePictureState.live => status.fps > 0
              ? _t(context, 'Live ${status.fps.round()}fps',
                  '在线 ${status.fps.round()}fps')
              : _t(context, 'Live', '在线'),
          RemotePictureState.connecting => _t(context, 'Connecting', '连接中'),
          RemotePictureState.stale =>
            _t(context, 'Stale · input paused', '画面过期 · 输入暂停'),
          RemotePictureState.paused => _t(context, 'Paused', '已暂停'),
          RemotePictureState.privacy => _t(context, 'Private', '隐私暂停'),
          RemotePictureState.unavailable => _t(context, 'Unavailable', '不可用'),
        };
        final control = switch (status.control) {
          RemoteControlState.checking => _t(context, 'Checking', '检查中'),
          RemoteControlState.available => _t(context, 'Available', '可用'),
          RemoteControlState.accessibilityDenied =>
            _t(context, 'Mac accessibility off', 'Mac 辅助功能未开启'),
          RemoteControlState.revoked =>
            _t(context, 'Permission revoked', '权限已撤销'),
          RemoteControlState.unavailable => _t(context, 'Unavailable', '不可用'),
        };
        final confirmed = _since(context, status.lastConfirmedAt);
        Widget item(String key, String label, String value) => Text(
              '$label $value',
              key: ValueKey(key),
              maxLines: 2,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(
                color: Theme.of(context).colorScheme.onSurfaceVariant,
                fontSize: 11.5,
                height: 1.25,
              ),
            );
        return Padding(
          padding: const EdgeInsets.only(left: 0, right: 0, top: 4, bottom: 4),
          child: Align(
            alignment: Alignment.centerLeft,
            child: Wrap(spacing: 10, runSpacing: 2, children: [
              item('remote-picture-status', _t(context, 'Picture', '画面'),
                  picture),
              item('remote-control-status', _t(context, 'Control', '控制'),
                  control),
              item('remote-last-confirmed',
                  _t(context, 'Last confirmed', '最近确认'), confirmed),
            ]),
          ),
        );
      },
    );
  }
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
