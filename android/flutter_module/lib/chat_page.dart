part of 'main.dart';

class FlutterChatPage extends StatefulWidget {
  const FlutterChatPage(
      {this.botId = '',
      this.groupId = '',
      this.threadId,
      this.initialTool,
      this.initialUrl,
      this.embedded = false,
      this.onToggleSidebar,
      super.key});
  final String botId;
  final String groupId;
  final String? threadId;

  /// A virtual screen to show on arrival (e.g. `browser` when the agent opens
  /// a page), and the URL that screen should load.
  final String? initialTool;
  final String? initialUrl;

  /// When true, renders inline inside [HomeShell]'s wide workspace pane
  /// instead of pushing a standalone full-screen route.
  final bool embedded;
  final VoidCallback? onToggleSidebar;

  /// The chat screen currently mounted, so the home shell can tell whether an
  /// agent request needs a new chat page.
  static ({String botId, String? threadId})? activeChat;

  @override
  State<FlutterChatPage> createState() => _FlutterChatPageState();
}

class _FlutterChatPageState extends State<FlutterChatPage> {
  final _composer = TextEditingController();
  final _composerFocus = FocusNode();
  final _cameraThumbnail = GlobalKey();
  Object? _cameraAttachmentId;
  OverlayEntry? _cameraFlight;
  bool _cameraFlying = false;
  final _scroll = _TranscriptController();
  final _liveRevision = ValueNotifier<int>(0);
  final _liveKey = GlobalKey();
  String? _retainedTurnId;
  bool _creatingThread = false;
  bool _modelPickerOpen = false;
  int _findGeneration = 0;
  bool _trackPhoneReading = false;
  String? _lastReadingMark;

  List<Map<String, Object?>>? _filteredSource;
  bool _filteredTools = false;
  List<Map<String, Object?>> _filteredMessages = const [];
  Map<String, int> _visibleIndices = const {};
  final _arrivals = <String>{};

  void _syncRetainedTurnId(String? next) {
    if (_retainedTurnId == next) return;
    if (next != null && next.isNotEmpty) _retainChatTurn(next);
    final old = _retainedTurnId;
    _retainedTurnId = next;
    if (old != null && old.isNotEmpty) _releaseChatTurn(old);
  }

  Timer? _draftTimer;
  void Function()? _pendingDraftWrite;
  static final _draftWrites = <String, Future<void>>{};

  late final Future<String?> _draftWorkspace;
  int _draftEpoch = 0;
  int _textRevision = 0;
  int _attachmentRevision = 0;
  String _lastDraftText = '';
  StreamSubscription<dynamic>? _eventSubscription;
  int _lastTurnRevision = -1;
  String? _threadId;
  String _title = 'Chat';
  String? _error;
  String? _engine;
  Map<String, Object?>? _botProfile;
  List<Map<String, Object?>> _messages = const [];
  List<Map<String, Object?>> _threads = const [];
  List<Map<String, Object?>> _pendingAttachments = <Map<String, Object?>>[];
  final Map<String, GlobalKey> _messageKeys = <String, GlobalKey>{};
  final Set<String> _humanizingMessageIds = <String>{};
  final Set<String> _showOriginalMessageIds = <String>{};
  Map<String, Object?>? _replyTarget;
  Map<String, Object?> _fusion = {};
  String? _contextUsage;
  String? _modelInstanceId;
  String? _modelId;
  String? _modelVariant;
  String? _modelEffort;
  bool _goalMode = false;
  String? _followUpMode;
  bool _loading = true;
  bool _busy = false;
  bool _sending = false;
  bool _loadedOnce = false;
  int _loadRetries = 0;
  bool _scrollOnNextLoad = true;
  // Crossing the reading threshold changes the pill, not the transcript,
  // message actions or draft editor. Keep the synchronous scroll guard.
  final _followBottom = ValueNotifier<bool>(true);
  bool _showToolCalls = false;
  // Odd revisions denote a pending write. A snapshot started before or
  // during a write may carry an older value, even if it arrives last.
  int _toolPreferenceRevision = 0;
  final Set<String> _expandedRequestCards = <String>{};
  late ChatStreamBuffer _turn;
  int _loadGeneration = 0;
  // MOZE: The conversation can be paired with one tool at a time.
  _ChatScreen _screen = _ChatScreen.chat;
  _ChatScreen _pairedTool = _ChatScreen.browser;
  bool _pairOpen = false;
  final _visitedTools = <_ChatScreen>{};
  StreamSubscription<Map<String, Object?>>? _virtualScreens;
  BuildContext? _screenPickerContext;
  bool _screenPickerOpen = false;
  String _webUrl = '';

  @override
  void initState() {
    super.initState();
    FlutterChatPage.activeChat =
        (botId: widget.botId, threadId: widget.threadId);
    final initialTool = widget.initialTool;
    final initialScreen =
        initialTool == null ? null : _ChatScreen.fromName(initialTool);
    if (initialScreen != null) {
      _screen = initialScreen;
      _pairedTool = initialScreen == _ChatScreen.chat
          ? _ChatScreen.browser
          : initialScreen;
      _pairOpen = initialScreen != _ChatScreen.chat;
      if (_pairOpen) _visitedTools.add(_pairedTool);
    }
    if (widget.initialUrl != null && widget.initialUrl!.isNotEmpty) {
      _webUrl = widget.initialUrl!;
    }
    _threadId = widget.threadId;
    _syncRetainedTurnId(_threadId);
    _turn = widget.threadId == null
        ? ChatStreamBuffer()
        : _chatTurnsByThread.putIfAbsent(_turnKey(widget.threadId!),
            () => ChatStreamBuffer()..reset(widget.threadId!));
    _draftWorkspace = _currentDraftWorkspace();
    unawaited(_loadDraft());
    unawaited(_load());
    _composer.addListener(_saveDraftSoon);
    _virtualScreens = _virtualScreenRequests.stream.listen(_onVirtualScreen);
    if (defaultTargetPlatform == TargetPlatform.android) {
      unawaited(_native.invokeMethod<void>(
          'setVirtualScreenActive', {'active': true, 'url': _webUrl}));
    }
  }

  @override
  void dispose() {
    _eventSubscription?.cancel();
    _syncRetainedTurnId(null);
    _liveRevision.dispose();
    _followBottom.dispose();
    _flushDraft();
    _draftEpoch++;
    _composer.removeListener(_saveDraftSoon);
    _composer.dispose();
    _composerFocus.dispose();
    _cameraFlight?.remove();
    _cameraFlight?.dispose();
    _scroll.dispose();
    _virtualScreens?.cancel();
    if (FlutterChatPage.activeChat ==
        (botId: widget.botId, threadId: _threadId)) {
      FlutterChatPage.activeChat = null;
    }
    super.dispose();
  }

  Map<String, Object?> get _ids => {
        'botId': widget.botId,
        'groupId': widget.groupId,
        if (_threadId != null) 'threadId': _threadId,
      };

  String _turnKey(String thread) => thread;

  String _draftKey(Map<String, Object?> ids) =>
      jsonEncode([ids['botId'], ids['groupId'], ids['threadId']]);

  Future<String?> _currentDraftWorkspace() => _chatWorkspace();

  _ChatTarget get _sendTarget => (
    bot: widget.botId,
    group: widget.groupId,
    thread: _threadId ?? '',
  );

  bool _snapshotBound = false;

  bool _sameTarget(int epoch, _ChatTarget target) =>
      _currentDraft(epoch) && _snapshotBound && target == _sendTarget;

  bool _currentDraft(int epoch) => mounted && _draftEpoch == epoch;

  void _replaceDraftText(String text) {
    _lastDraftText = text;
    _composer.value = TextEditingValue(
      text: text,
      selection: TextSelection.collapsed(offset: text.length),
    );
  }

  void _leaveDraft() {
    _flushDraft();
    _draftEpoch++;
    _snapshotBound = false;
    _textRevision = 0;
    _attachmentRevision = 0;
    _replaceDraftText('');
    _pendingAttachments = [];
    _replyTarget = null;
    _sending = false;
    _followUpMode = null;
    _goalMode = false;
    _loadRetries = 0;
    _loadedOnce = false;
    _error = null;
    _engine = null;
    _followBottom.value = true;
    _scrollOnNextLoad = true;
    _findGeneration++;
    _messageKeys.clear();
    _showOriginalMessageIds.clear();
    _expandedRequestCards.clear();
    _humanizingMessageIds.clear();
    _arrivals.clear();
    _scroll.forgetAnchor();
    _filteredSource = null;
  }

  Future<void> _loadDraft() async {
    if (_threadId == null || _threadId!.isEmpty) return;
    final epoch = _draftEpoch;
    final ids = _ids;
    final writes = _draftWrites[_draftKey(ids)];
    try {
      final workspace = await _draftWorkspace;
      await writes;
      if (!_currentDraft(epoch) || workspace == null) return;
      final args = {...ids, 'draftWorkspace': workspace};
      final (text, attachments) = await (
        _native.invokeMethod<String>('getChatDraft', args),
        _native.invokeListMethod<Object?>('getChatAttachmentsDraft', args),
      ).wait;
      if (!mounted || !_currentDraft(epoch)) return;
      if (_textRevision == 0 &&
          text != null &&
          text != _composer.text &&
          !mozeIsComposing(_composer.value)) {
        _replaceDraftText(text);
      }
      if (_attachmentRevision == 0 && attachments != null &&
          (attachments.isNotEmpty || _pendingAttachments.isNotEmpty)) {
        setState(() => _pendingAttachments = _maps(attachments));
      }
    } catch (_) {
      if (mounted && _currentDraft(epoch)) {
        _notice(_text(context, 'Could not restore this draft.', '无法读取这条草稿。'));
      }
    }
  }

  Future<void> _writeDraft(String method, Map<String, Object?> args) {
    final workspace = _draftWorkspace;
    final epoch = _draftEpoch;
    final key = _draftKey(args);
    final previous = _draftWrites[key];
    final write = () async {
      await previous;
      final scope = await workspace;
      if (scope == null) throw StateError('Missing draft workspace');
      await _native
          .invokeMethod<void>(method, {...args, 'draftWorkspace': scope});
    }()
        .catchError((Object _) {
      if (mounted && _currentDraft(epoch)) {
        _notice(_text(context, 'Could not save this draft.', '草稿保存失败。'));
      }
    });
    _draftWrites[key] = write;
    return write.whenComplete(() {
      if (identical(_draftWrites[key], write)) _draftWrites.remove(key);
    });
  }

  Future<void> _saveAttachmentsDraft() {
    _attachmentRevision++;
    return _writeDraft('saveChatAttachmentsDraft', {
      ..._ids,
      'attachments': [..._pendingAttachments],
    });
  }

  void _flushDraft() {
    _draftTimer?.cancel();
    _pendingDraftWrite?.call();
    _pendingDraftWrite = null;
  }

  Future<bool> _requestChatCamera() async {
    if (defaultTargetPlatform != TargetPlatform.android) return false;
    try {
      final granted =
          await _native.invokeMethod<bool>('requestChatCamera') ?? false;
      if (!mounted || granted) return granted;
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(
        content: Text(_text(
            context, 'Allow camera access to take a photo.', '请允许相机权限后再拍照。')),
        action: SnackBarAction(
          label: _text(context, 'Settings', '设置'),
          onPressed: () => unawaited(
            _native
                .invokeMethod<void>('openRoute', {'route': 'app-permissions'}),
          ),
        ),
      ));
    } on PlatformException {
      if (mounted) {
        _notice(_text(context, 'Could not open the camera.', '无法打开相机。'));
      }
    } on MissingPluginException {
      return false;
    }
    return false;
  }

  Future<void> _addChatAttachments(String source) async {
    final epoch = _draftEpoch;
    try {
      final added = await _native.invokeListMethod<Object?>(
        'pickChatAttachments',
        {'source': source},
      );
      if (added == null || added.isEmpty || !_currentDraft(epoch)) return;
      setState(() => _pendingAttachments.addAll(_maps(added)));
      await _saveAttachmentsDraft();
      if (_currentDraft(epoch)) _composerFocus.requestFocus();
    } on PlatformException catch (error) {
      if (!mounted) return;
      final message = switch (error.code) {
        'camera_unavailable' =>
          _text(context, 'Could not open the camera.', '无法打开相机。'),
        'camera_empty' =>
          _text(context, 'The camera did not return a photo.', '相机未返回照片。'),
        'photo_picker_unavailable' =>
          _text(context, 'Could not open the photo picker.', '无法打开照片选择器。'),
        _ => _text(context, 'Could not attach the selection.', '无法添加所选附件。'),
      };
      _notice(message);
    }
  }

  String _attachmentTagValue(String value) => value
      .replaceAll('&', '&amp;')
      .replaceAll('"', '&quot;')
      .replaceAll('<', '&lt;')
      .replaceAll('>', '&gt;');

  void _saveDraftSoon() {
    if (_composer.text == _lastDraftText) return;
    _lastDraftText = _composer.text;
    _textRevision++;
    _scheduleDraftSave();
  }

  void _scheduleDraftSave() {
    _draftTimer?.cancel();
    final args = {..._ids, 'text': _lastDraftText};
    _pendingDraftWrite = () => unawaited(_writeDraft('saveChatDraft', args));
    _draftTimer = Timer(const Duration(milliseconds: 350), _flushDraft);
  }

  void _scrollToBottom({bool animate = true}) {
    final epoch = _draftEpoch;
    final find = _findGeneration;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!_currentDraft(epoch) ||
          !_scroll.hasClients ||
          !_followBottom.value ||
          find != _findGeneration ||
          _scroll.position.isScrollingNotifier.value) {
        return;
      }
      final target = _scroll.position.minScrollExtent;
      if ((_scroll.offset - target).abs() < 0.5) return;
      if (animate && !MediaQuery.disableAnimationsOf(context)) {
        unawaited(_scroll.animateTo(
          target,
          duration: const Duration(milliseconds: 160),
          curve: Curves.easeOut,
        ));
      } else {
        _scroll.jumpTo(target);
      }
    });
  }

  Future<void> _load({bool silent = false}) async {
    if (_loading && _loadedOnce) return;
    if (!silent && mounted) setState(() => _loading = true);
    final oldThreadId = _threadId;
    final generation = ++_loadGeneration;
    final toolRevision = _toolPreferenceRevision;
    final startTurn = _turn;
    final startRevision = _turn.revision;
    try {
      final value = await _native.invokeMapMethod<String, Object?>(
          'getChatSnapshot', _ids);
      if (!mounted) return;
      if (generation != _loadGeneration) return;
      final nextThread = value?['threadId'] as String?;
      if (value == null ||
          (value['botId'] != null && value['botId'] != widget.botId) ||
          (value['groupId'] != null && value['groupId'] != widget.groupId) ||
          (oldThreadId?.isNotEmpty == true && nextThread != oldThreadId)) {
        setState(() {
          _snapshotBound = false;
          _loading = false;
          _error = _text(context, 'Reopen this conversation.', '请重新打开此会话。');
        });
        return;
      }
      final resolvedThread =
          nextThread?.isNotEmpty == true ? nextThread : _threadId;
      if (resolvedThread != null) {
        _syncRetainedTurnId(resolvedThread);
        _turn = _chatTurnsByThread.putIfAbsent(_turnKey(resolvedThread),
            () => ChatStreamBuffer()..reset(resolvedThread));
        if (!_turn.runStateKnown) {
          _turn.rehydrateFromSnapshot(
            busy: value['busy'] == true,
            busySince: (value['busySince'] as num?)?.toInt(),
            activity: value['activity']?.toString(),
          );
          _busy = _turn.busy;
        }
        if (_turn.runStateKnown &&
            _turn.busy &&
            value['busy'] != true &&
            identical(startTurn, _turn) &&
            _turn.revision == startRevision) {
          _turn.finishFromSnapshot();
        }
        if (_turn.runStateKnown && _turn.busy) {
          _busy = true;
        } else if (_turn.runStateKnown && !_turn.busy) {
          _busy = false;
        } else if (_busy && value['busy'] != true) {
          _turn.reset(resolvedThread);
        }
      }
      if (oldThreadId == resolvedThread) _holdReadingPosition();
      setState(() {
        _title = '${value['ownerName'] ?? 'Chat'}';
        _botProfile = value['botProfile'] is Map
            ? Map<String, Object?>.from(value['botProfile'] as Map)
            : null;
        if (resolvedThread != oldThreadId && oldThreadId != null) _leaveDraft();
        _threadId = resolvedThread;
        _snapshotBound = nextThread?.isNotEmpty == true && value['error'] == null;
        if (oldThreadId != resolvedThread &&
            FlutterChatPage.activeChat ==
                (botId: widget.botId, threadId: oldThreadId)) {
          FlutterChatPage.activeChat =
              (botId: widget.botId, threadId: resolvedThread);
        }
        if (oldThreadId == null && resolvedThread != null) {
          if (_textRevision != 0) _scheduleDraftSave();
          if (_attachmentRevision != 0) unawaited(_saveAttachmentsDraft());
        }
        final next = _maps(value['messages']);
        _arrivals.clear();
        if (_loadedOnce &&
            _followBottom.value &&
            next.length > _messages.length &&
            _messages.isNotEmpty &&
            _messages.last['id'] != null &&
            next[_messages.length - 1]['id'] == _messages.last['id']) {
          for (final item
              in next.skip(math.max(_messages.length, next.length - 3))) {
            if (item['id'] != null) _arrivals.add('${item['id']}');
          }
        }
        _messages = next;
        // Retain only mounted anchors; rebuilding a detached row gets a new key.
        _messageKeys.removeWhere((_, key) => key.currentContext == null);
        _threads = _maps(value['threads']);
        _engine = value['engine'] as String?;
        _modelInstanceId = value['modelInstanceId'] as String?;
        _fusion = Map<String, Object?>.from(value['fusion'] as Map? ?? {});
        final tokens = value['contextTokens'];
        final window = value['contextWindow'];
        _contextUsage = tokens == null
            ? null
            : window == null
                ? '$tokens tokens'
                : '$tokens / $window tokens';
        _modelId = value['modelId'] as String?;
        _modelVariant = value['modelVariant'] as String?;
        _modelEffort = value['modelEffort'] as String?;
        if (!_turn.runStateKnown) {
          _busy = value['busy'] == true;
          _turn.busy = _busy;
        }
        final showTools = value['showToolCalls'];
        if (showTools is bool &&
            toolRevision.isEven &&
            toolRevision == _toolPreferenceRevision) {
          _showToolCalls = showTools;
        }
        _error = value['error'] as String?;
        _loading = false;
        _loadedOnce = true;
        _loadRetries = 0;
      });
      if (_snapshotBound && !_busy && !_sending && widget.groupId.isEmpty) {
        final captured = _sendTarget;
        final visit = _draftEpoch;
        unawaited(_ChatDelivery.resumePairedOutbox(captured, _draftWorkspace,
            () => _sameTarget(visit, captured), _deliveryNotice, context));
      }
      if (nextThread != null &&
          nextThread.isNotEmpty &&
          nextThread != oldThreadId) {
        unawaited(_loadDraft());
      }
      if (resolvedThread?.isNotEmpty == true &&
          (resolvedThread != oldThreadId || _eventSubscription == null)) {
        _connectEvents(resolvedThread!);
      }
      if (_scrollOnNextLoad) {
        _scrollOnNextLoad = false;
        final bookmark = value['phoneReadingAnchor'];
        if (defaultTargetPlatform == TargetPlatform.android && bookmark is String &&
            _messages.any((m) => m['id'] == bookmark)) {
          _jumpToMessage(bookmark);
        } else {
          _scrollToBottom(animate: false);
        }
      }
    } on PlatformException catch (error) {
      if (!mounted || generation != _loadGeneration) return;
      // The first snapshot can race the local service coming up; retry a few
      // times before telling the person the conversation is broken.
      if (!_loadedOnce && _loadRetries < 3) {
        _loadRetries++;
        setState(() => _loading = true);
        await Future<void>.delayed(
            Duration(milliseconds: 400 * _loadRetries * _loadRetries));
        if (!mounted || generation != _loadGeneration) return;
        return _load(silent: silent);
      }
      setState(() {
        _error = error.message;
        _loading = false;
        _loadedOnce = true;
      });
    }
  }

  void _connectEvents(String thread) {
    _eventSubscription?.cancel();
    _turn = _chatTurnsByThread.putIfAbsent(
        _turnKey(thread), () => ChatStreamBuffer()..reset(thread));
    _lastTurnRevision = -1;
    final capturedThread = thread;
    _eventSubscription = _chatEventHub.stream.listen((frame) {
      if (!mounted || _threadId != capturedThread) return;
      final kind = '${frame['kind'] ?? ''}';
      if (kind == 'connection') {
        if (frame['connected'] == true) unawaited(_load(silent: true));
        return;
      }
      if (kind == 'dock') {
        _onVirtualScreen(frame);
        return;
      }
      if (kind == 'runtime') {
        final event = frame['event'];
        if (event is! Map) return;
        final eventThread = '${event['threadId'] ?? ''}';
        if (eventThread.isEmpty || eventThread != capturedThread) return;
        final turn = _chatTurnsByThread[eventThread];
        if (turn == null) return;
        if (_lastTurnRevision == turn.revision &&
            event['type'] != 'turn.opening') {
          return;
        }
        _lastTurnRevision = turn.revision;
        final finished = turn.lastEventFinished;
        _turn = turn;
        if (finished || _turn.changed) {
          _holdReadingPosition(liveOnly: event['type'] == 'content.delta');
          // The buffer is shared. Wake only the live slot for ordinary deltas;
          // Flutter coalesces all notifications that arrive in the same frame.
          if (event['type'] == 'content.delta' &&
              _busy == _turn.busy &&
              !_loading &&
              (_messages.isNotEmpty || _busy)) {
            _liveRevision.value++;
          } else {
            setState(() {
              if (event['type'] != 'turn.opening') _busy = _turn.busy;
            });
          }
        }
        if (finished ||
            (event['type'] == 'item.completed' &&
                event['itemType'] == 'assistant_text')) {
          unawaited(_load(silent: true));
        }
      } else if (kind == 'message.patch' &&
          '${frame['threadId'] ?? ''}' == capturedThread) {
        final rawPatched = frame['message'];
        if (rawPatched is Map) {
          final patched = Map<String, Object?>.from(rawPatched);
          final patchedId = '${patched['id'] ?? ''}';
          final idx =
              _messages.indexWhere((m) => '${m['id'] ?? ''}' == patchedId);
          if (idx != -1 && patchedId.isNotEmpty) {
            _holdReadingPosition();
            setState(() {
              final next = List<Map<String, Object?>>.from(_messages);
              next[idx] = patched;
              _messages = next;
            });
            if (_followBottom.value && idx == _messages.length - 1) {
              _scrollToBottom(animate: false);
            }
          } else {
            unawaited(_load(silent: true));
          }
        } else {
          unawaited(_load(silent: true));
        }
      } else if (kind == 'message' &&
          '${frame['threadId'] ?? ''}' == capturedThread) {
        unawaited(_load(silent: true));
      } else if (kind == 'thread' &&
          '${frame['threadId'] ?? ''}' == capturedThread) {
        unawaited(_load(silent: true));
      }
    }, onError: (_) {
      // ChatApi.Events reconnects with its last cursor; surface data remains readable.
    });
  }

  Future<void> _newThread() async {
    if (_creatingThread) return;
    _creatingThread = true;
    final epoch = _draftEpoch;
    try {
      final response = await _native.invokeMethod<Object?>('createChatThread', {
        'botId': widget.botId,
        'groupId': widget.groupId,
      });
      if (!mounted || !_currentDraft(epoch)) return;
      final created = switch (response) {
        String id => id,
        {'threadId': String id} => id,
        {'task': {'threadId': String id}} => id,
        _ => '',
      };
      if (created.trim().isEmpty) {
        _notice(
            _text(context, 'Could not start a new conversation.', '无法新建会话。'));
        return;
      }
      await _switchThread(created);
    } on PlatformException catch (error) {
      if (_currentDraft(epoch)) {
        _notice(error.message ?? 'Could not start a new conversation.');
      }
    } finally {
      _creatingThread = false;
    }
  }

  Future<void> _switchThread(String id) async {
    if (!mounted || id.isEmpty || id == _threadId) return;
    setState(() {
      _leaveDraft();
      _threadId = id;
      _syncRetainedTurnId(id);
      FlutterChatPage.activeChat = (botId: widget.botId, threadId: id);
      _turn = _chatTurnsByThread.putIfAbsent(
          _turnKey(id), () => ChatStreamBuffer()..reset(id));
      _messages = const [];
      _busy = _turn.busy;
      _scrollOnNextLoad = true;
      _loading = false;
      _loadGeneration++;
    });
    _connectEvents(id);
    unawaited(_loadDraft());
    await _load();
  }

  void _deliveryNotice(String text) {
    if (!mounted) return;
    final available = MediaQuery.sizeOf(context).height -
        MediaQuery.viewInsetsOf(context).bottom;
    final bottom = available > 340 ? 94.0 : 8.0;
    ScaffoldMessenger.of(context)
      ..removeCurrentSnackBar()
      ..showSnackBar(SnackBar(
        behavior: SnackBarBehavior.floating,
        margin: EdgeInsets.fromLTRB(12, 0, 12, bottom),
        duration: const Duration(seconds: 3),
        content: Text(text),
      ));
  }

  Future<void> _send() async {
    if (mozeIsComposing(_composer.value)) return;
    final text = _composer.text.trim();
    if ((text.isEmpty && _pendingAttachments.isEmpty) ||
        _threadId?.isNotEmpty != true ||
        _sending) {
      return;
    }
    final epoch = _draftEpoch;
    final target = _sendTarget;
    final followUp = _followUpMode;
    final goal = _goalMode;
    if (!_snapshotBound || (_busy && followUp == null)) {
      _deliveryNotice(_text(context, 'Check the current conversation first.', '请先确认当前会话。'));
      return;
    }
    if (followUp != null && !_busy) {
      setState(() => _followUpMode = null);
      _deliveryNotice(_text(context, 'The run ended. Send as a new message?', '本轮已结束，请确认是否作为新消息发送。'));
      return;
    }
    final revision = _textRevision;
    final sentAttachments = [..._pendingAttachments];
    final reply = _replyTarget;
    final attachmentTags = sentAttachments.map((attachment) {
      final kind =
          attachment['kind'] == 'image' ? 'attached-image' : 'attached-file';
      final name = _attachmentTagValue('${attachment['name'] ?? 'Attachment'}');
      final path = _attachmentTagValue('${attachment['path'] ?? ''}');
      return '<$kind path="$path" name="$name" />';
    }).toList();
    final body =
        (<String>[if (text.isNotEmpty) text, ...attachmentTags]).join('\n\n');
    setState(() => _sending = true);
    _followBottom.value = true;
    _scrollOnNextLoad = true;
    try {
      _flushDraft();
      final workspace = await _draftWorkspace;
      if (!mounted || !_sameTarget(epoch, target)) return;
      final receipt = await _ChatDelivery.send(
        target: target,
        workspace: workspace,
        reviewContext: context,
        current: () => _sameTarget(epoch, target),
        text: body,
        reply: reply?['id'] as String?,
        goal: goal,
        followUp: followUp,
      );
      if (!mounted || !_sameTarget(epoch, target)) return;
      if (receipt == _ChatReceipt.offlineQueued) {
        _deliveryNotice(_text(context,
            'Saved on this phone. Retrying when this Mac reconnects.',
            '已存入本机待发队列，原 Mac 恢复连接时重发。'));
      } else if (receipt == _ChatReceipt.queued) {
        _deliveryNotice(followUp == 'steer'
            ? _text(context, 'Steering unavailable. The message was queued.',
                '本次无法引导，消息已排队。')
            : _text(context, 'Message queued.', '消息已排队。'));
      } else if (receipt == _ChatReceipt.steeringUnknown) {
        _deliveryNotice(_text(context, 'Message accepted. Check the conversation for steering status.', '消息已接收，引导结果请在会话中核对。'));
      } else if (receipt == _ChatReceipt.steered) {
        _deliveryNotice(_text(context, 'Follow-up recorded for this run.', '本轮已记录追加指令。'));
      } else if (followUp != null) {
        _deliveryNotice(_text(context, 'Received as a new message.', '已按新消息接收。'));
      }
      setState(() {
        if (revision == _textRevision &&
            text.isNotEmpty &&
            !mozeIsComposing(_composer.value)) {
          _composer.clear();
          _flushDraft();
        }
        if (sentAttachments.isNotEmpty) {
          _pendingAttachments.removeWhere(sentAttachments.contains);
          unawaited(_saveAttachmentsDraft());
        }
        if (identical(_replyTarget, reply)) _replyTarget = null;
        if (followUp == _followUpMode) _followUpMode = null;
      });
      unawaited(_load(silent: true));
    } on _SendIssue catch (issue) {
      if (_currentDraft(epoch)) _deliveryNotice(_text(context, issue.en, issue.zh));
    } finally {
      if (_currentDraft(epoch)) setState(() => _sending = false);
    }
  }

  Future<void> _stop() async {
    final epoch = _draftEpoch;
    try {
      await _native.invokeMethod<void>('stopChat', _ids);
      if (!mounted || !_currentDraft(epoch)) return;
      setState(() => _turn.opening = null);
      await _load();
    } on PlatformException catch (error) {
      if (_currentDraft(epoch)) {
        _notice(error.message ?? 'The run could not be stopped.');
      }
    }
  }

  Future<void> _humanizeMessage(Map<String, Object?> item) async {
    final epoch = _draftEpoch;
    final msgId = '${item['id'] ?? ''}';
    final threadId = _threadId ?? '';
    if (msgId.isEmpty ||
        threadId.isEmpty ||
        _humanizingMessageIds.contains(msgId)) {
      return;
    }
    setState(() => _humanizingMessageIds.add(msgId));
    try {
      final res = await _mozeBoardChannel.invokeMapMethod<String, Object?>(
        'localLlmHumanizeMessage',
        {
          'payload': {'threadId': threadId, 'messageId': msgId},
        },
      );
      if (!mounted || !_currentDraft(epoch)) return;
      final updated = res?['message'];
      if (updated is Map) {
        final nextRow = Map<String, Object?>.from(updated);
        setState(() {
          _showOriginalMessageIds.remove(msgId);
          _messages = _messages
              .map((row) => '${row['id'] ?? ''}' == msgId ? nextRow : row)
              .toList();
        });
      } else {
        await _load(silent: true);
      }
    } on PlatformException catch (error) {
      if (!mounted || !_currentDraft(epoch)) return;
      final msg = error.message ??
          _text(context, 'Local model is not running.', '本地模型未启动或暂时无法改写');
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(msg),
          action: SnackBarAction(
            label: _text(context, 'Open', '去设置'),
            onPressed: () {
              unawaited(Navigator.of(context).push<void>(
                MaterialPageRoute(builder: (_) => const LocalLlmPage()),
              ));
            },
          ),
        ),
      );
    } finally {
      if (_currentDraft(epoch)) {
        setState(() => _humanizingMessageIds.remove(msgId));
      }
    }
  }

  Future<void> _showThreadActions(Map<String, Object?>? current) async {
    if (current == null || _threadId == null) return;
    _composerFocus.unfocus();
    FocusManager.instance.primaryFocus?.unfocus();
    final pinned = current['pinned'] == true;
    final epoch = _draftEpoch;
    final action = await showModalBottomSheet<String>(
      context: context,
      showDragHandle: true,
      isScrollControlled: true,
      sheetAnimationStyle: MozeMotion.style(context),
      constraints: BoxConstraints(
          maxHeight: MediaQuery.sizeOf(context).height * .85, maxWidth: 540),
      builder: (context) => SafeArea(
        child: ListView(shrinkWrap: true, padding: EdgeInsets.zero, children: [
          Padding(
              padding: const EdgeInsets.fromLTRB(16, 0, 16, 8),
              child: Text(_text(context, 'Conversation actions', '会话操作'),
                  style: MozeStyle.title(context))),
          ListTile(
              leading: const AppIcon(Icons.edit_outlined),
              title: Text(_text(context, 'Rename', '重命名')),
              onTap: () => Navigator.pop(context, 'rename')),
          ListTile(
              leading:
                  AppIcon(pinned ? Icons.push_pin : Icons.push_pin_outlined),
              title: Text(_text(
                  context, pinned ? 'Unpin' : 'Pin', pinned ? '取消置顶' : '置顶')),
              onTap: () => Navigator.pop(context, 'pin')),
          ListTile(
              leading: const AppIcon(Icons.share_outlined),
              title: Text(_text(context, 'Export conversation', '导出会话')),
              onTap: () => Navigator.pop(context, 'export')),
          ListTile(
              leading: const AppIcon(Icons.call_split_outlined),
              title: Text(_text(context, 'Branch from latest', '从最新消息分支')),
              onTap: () => Navigator.pop(context, 'fork')),
          ListTile(
              leading: AppIcon(current['archived'] == true
                  ? Icons.unarchive_outlined
                  : Icons.archive_outlined),
              title: Text(current['archived'] == true
                  ? _text(context, 'Restore conversation', '恢复会话')
                  : _text(context, 'Archive conversation', '归档会话')),
              onTap: () => Navigator.pop(context,
                  current['archived'] == true ? 'unarchive' : 'archive')),
          if (widget.groupId.isEmpty) ...[
            ListTile(
                leading: const AppIcon(Icons.compress_outlined),
                title: Text(_text(context, 'Compact context', '压缩上下文')),
                onTap: () => Navigator.pop(context, 'compact')),
            ListTile(
                leading: const AppIcon(Icons.restart_alt),
                title: Text(_text(context, 'Start fresh', '重新开始')),
                onTap: () => Navigator.pop(context, 'start-fresh')),
          ],
          ListTile(
              leading: AppIcon(Icons.delete_outline,
                  color: Theme.of(context).colorScheme.error),
              title: Text(_text(context, 'Delete conversation', '删除会话'),
                  style: TextStyle(color: Theme.of(context).colorScheme.error)),
              onTap: () => Navigator.pop(context, 'delete')),
          const SizedBox(height: 8),
        ]),
      ),
    );
    if (action == null || !mounted || !_currentDraft(epoch)) return;
    if (action == 'export') {
      final thread = _threadId;
      if (thread == null || thread.isEmpty) return;
      await showMozeDocumentExport(context,
          threadId: thread,
          title: '${current['title'] ?? ''}',
          current: () => mounted && _currentDraft(epoch) && thread == _threadId);
      return;
    }
    if (action == 'rename') {
      final title = TextEditingController(text: '${current['title'] ?? ''}');
      final accepted = await showDialog<String>(
        context: context,
        builder: (context) => AlertDialog(
          title: Text(_text(context, 'Rename conversation', '重命名会话')),
          content: TextField(
              controller: title,
              autofocus: true,
              textInputAction: TextInputAction.done),
          actions: [
            TextButton(
                onPressed: () => Navigator.pop(context),
                child: Text(_text(context, 'Cancel', '取消'))),
            FilledButton(
                onPressed: () => Navigator.pop(context, title.text.trim()),
                child: Text(_text(context, 'Save', '保存')))
          ],
        ),
      );
      _disposeControllersSoon([title]);
      if (accepted == null || accepted.isEmpty || !_currentDraft(epoch)) return;
      await _performThreadAction('rename', title: accepted);
    } else if (action == 'delete' || action == 'start-fresh') {
      final accepted = await showDialog<bool>(
        context: context,
        builder: (context) => AlertDialog(
          title: Text(_text(
              context,
              action == 'delete' ? 'Delete conversation?' : 'Start fresh? ',
              action == 'delete' ? '删除此会话？' : '重新开始？')),
          content: Text(_text(
              context,
              action == 'delete'
                  ? 'This conversation will be removed.'
                  : 'The current context will be cleared.',
              action == 'delete' ? '此会话将被删除。' : '当前上下文将被清除。')),
          actions: [
            TextButton(
                onPressed: () => Navigator.pop(context, false),
                child: Text(_text(context, 'Cancel', '取消'))),
            FilledButton(
                onPressed: () => Navigator.pop(context, true),
                child: Text(_text(
                    context,
                    action == 'delete' ? 'Delete' : 'Continue',
                    action == 'delete' ? '删除' : '继续')))
          ],
        ),
      );
      if (accepted != true || !_currentDraft(epoch)) return;
      await _performThreadAction(action);
    } else {
      await _performThreadAction(action,
          pinned: !pinned, title: '${current['title'] ?? _title}');
    }
  }

  Future<void> _showArchivedThreads() async {
    final archived =
        _threads.where((thread) => thread['archived'] == true).toList();
    if (archived.isEmpty) {
      _notice(_text(context, 'No archived conversations', '没有已归档的会话'));
      return;
    }
    final selected = await showModalBottomSheet<String>(
      context: context,
      showDragHandle: true,
      builder: (sheetContext) => SafeArea(
        child: ListView(
          shrinkWrap: true,
          padding: const EdgeInsets.fromLTRB(12, 4, 12, 20),
          children: [
            ListTile(
              title: Text(
                  _text(sheetContext, 'Archived conversations', '已归档会话'),
                  style: Theme.of(sheetContext).textTheme.titleMedium),
              subtitle: Text(_text(sheetContext,
                  'Restore one to its conversation list.', '恢复后会回到会话列表。')),
            ),
            for (final thread in archived)
              ListTile(
                key: ValueKey('archived-thread-${thread['threadId']}'),
                leading: const AppIcon(Icons.archive_outlined),
                title: Text(_localizeThreadTitle(sheetContext, thread['title']),
                    maxLines: 1, overflow: TextOverflow.ellipsis),
                trailing: TextButton(
                  key: ValueKey('unarchive-${thread['threadId']}'),
                  onPressed: () =>
                      Navigator.pop(sheetContext, '${thread['threadId']}'),
                  child: Text(_text(sheetContext, 'Restore', '恢复')),
                ),
              ),
          ],
        ),
      ),
    );
    if (selected == null || !mounted) return;
    await _performThreadAction('unarchive', threadId: selected);
  }

  Future<void> _performThreadAction(String action,
      {String? title, bool? pinned, String? threadId}) async {
    final epoch = _draftEpoch;
    try {
      final result =
          await _native.invokeMapMethod<String, Object?>('chatThreadAction', {
        ..._ids,
        if (threadId != null) 'threadId': threadId,
        'action': action,
        'title': title ?? _title,
        'pinned': pinned ?? false,
      });
      if (!mounted || !_currentDraft(epoch)) return;
      if (action == 'fork') {
        final id = result?['threadId'] as String?;
        if (id?.isNotEmpty == true) await _switchThread(id!);
      } else if (action == 'delete') {
        await Navigator.of(context).maybePop();
      } else {
        await _load(silent: true);
        if (!mounted || !_currentDraft(epoch)) return;
        if (action == 'rename') setState(() => _title = title ?? _title);
        if (action == 'pin') {
          _notice(_text(
              context,
              pinned == true ? 'Conversation pinned' : 'Conversation unpinned',
              pinned == true ? '会话已置顶' : '已取消置顶'));
        }
        if (action == 'archive') {
          _notice(_text(context, 'Conversation archived', '会话已归档'));
        }
        if (action == 'unarchive') {
          _notice(_text(context, 'Conversation restored', '会话已恢复'));
        }
      }
    } on PlatformException catch (error) {
      _notice(error.message ?? 'Conversation action failed.');
    }
  }

  String _effortChipLabel(BuildContext context, String raw) =>
      switch (raw.toLowerCase()) {
        'none' || 'off' => _text(context, 'Off', '关闭思考'),
        'minimal' => _text(context, 'Minimal', '极简思考'),
        'low' => _text(context, 'Low', '低思考'),
        'medium' => _text(context, 'Medium', '中等思考'),
        'high' => _text(context, 'High', '深度思考'),
        'max' => _text(context, 'Max', '极限思考'),
        _ => raw,
      };

  Future<void> _chooseModel() async {
    if (_modelPickerOpen) return;
    _modelPickerOpen = true;
    try {
      await _showModelPicker();
    } finally {
      _modelPickerOpen = false;
    }
  }

  Future<void> _showModelPicker() async {
    final epoch = _draftEpoch;
    int choice = 0;
    if (widget.groupId.isNotEmpty) return;
    _composerFocus.unfocus();
    FocusManager.instance.primaryFocus?.unfocus();
    try {
      final models =
          _maps(await _native.invokeListMethod<Object?>('getChatModels'));
      if (!mounted || !_currentDraft(epoch)) return;
      final fusionIds = _ids;
      var selectedInstanceId = _modelInstanceId;
      var selectedModelId = _modelId;
      var selectedVariant = _modelVariant;
      var selectedEffort = _modelEffort;

      Map<String, Object?>? findOption(String? inst, String? mod) {
        for (final item in models) {
          if ('${item['instanceId'] ?? ''}' == '$inst' &&
              '${item['modelId'] ?? ''}' == '$mod') {
            return item;
          }
        }
        return models.firstOrNull;
      }

      String modelLabel(Map<String, Object?> row) =>
          '${row['modelLabel'] ?? row['modelName'] ?? row['label'] ?? row['modelId'] ?? ''}';

      Widget panel(BuildContext sheetContext) => StatefulBuilder(
            builder: (sheetContext, setSheetState) {
              final currentOpt =
                  findOption(selectedInstanceId, selectedModelId);
              final variants = _maps(currentOpt?['variants']);
              final efforts = currentOpt?['effortLevels'] is List
                  ? (currentOpt!['effortLevels'] as List)
                      .map((e) => '$e')
                      .where((e) => e.isNotEmpty)
                      .toList()
                  : const <String>[];
              final thinkingModes = variants.isNotEmpty
                  ? variants
                      .map((v) => (
                            id: '${v['id'] ?? ''}',
                            label: _effortChipLabel(
                                sheetContext, '${v['label'] ?? v['id'] ?? ''}'),
                            isVariant: true,
                          ))
                      .toList()
                  : efforts
                      .map((e) => (
                            id: e,
                            label: _effortChipLabel(sheetContext, e),
                            isVariant: false,
                          ))
                      .toList();

              Future<void> applySelection({
                required Map<String, Object?> item,
                String? variant,
                String? effort,
                bool closeSheet = true,
              }) async {
                if (!mounted || !_currentDraft(epoch)) return;
                final sequence = ++choice;
                final nextInst = '${item['instanceId'] ?? ''}';
                final nextMod = '${item['modelId'] ?? ''}';
                try {
                  await _native.invokeMethod<void>('setChatModel', {
                    ...fusionIds,
                    'instanceId': nextInst,
                    'model': nextMod,
                    if (variant != null && variant.isNotEmpty)
                      'variant': variant,
                    if (effort != null && effort.isNotEmpty) 'effort': effort,
                  });
                  if (!_currentDraft(epoch) || choice != sequence) return;
                  setState(() {
                    _modelInstanceId = nextInst;
                    _modelId = nextMod;
                    _engine = modelLabel(item);
                    _modelVariant = variant;
                    _modelEffort = effort;
                  });
                  if (closeSheet && sheetContext.mounted) {
                    Navigator.pop(sheetContext);
                  }
                } on PlatformException catch (error) {
                  if (!_currentDraft(epoch) || choice != sequence) return;
                  if (sheetContext.mounted) {
                    setSheetState(() {
                      selectedInstanceId = _modelInstanceId;
                      selectedModelId = _modelId;
                      selectedVariant = _modelVariant;
                      selectedEffort = _modelEffort;
                    });
                  }
                  _notice(error.message ?? 'Model could not be changed.');
                }
              }

              return SafeArea(
                child: ConstrainedBox(
                  constraints: BoxConstraints(
                      maxHeight: MediaQuery.sizeOf(sheetContext).height * .76),
                  child: ListView(
                    padding: const EdgeInsets.only(bottom: 8),
                    shrinkWrap: true,
                    children: [
                      Padding(
                        padding: const EdgeInsets.fromLTRB(16, 4, 16, 12),
                        child: Text(
                            _text(sheetContext, 'Choose model & thinking',
                                '选择模型与思考深度'),
                            style: MozeStyle.title(sheetContext)),
                      ),
                      if (thinkingModes.isNotEmpty && currentOpt != null)
                        Padding(
                          padding: const EdgeInsets.fromLTRB(16, 0, 16, 8),
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Text(
                                '${_text(sheetContext, 'Thinking depth', '思考深度')} · ${modelLabel(currentOpt)}',
                                style: Theme.of(sheetContext)
                                    .textTheme
                                    .labelMedium
                                    ?.copyWith(fontWeight: FontWeight.w600),
                              ),
                              const SizedBox(height: 4),
                              Wrap(spacing: 6, runSpacing: 6, children: [
                                for (final mode in thinkingModes)
                                  ChoiceChip(
                                    label: Text(mode.label),
                                    visualDensity:
                                        Theme.of(sheetContext).platform ==
                                                TargetPlatform.macOS
                                            ? VisualDensity.compact
                                            : VisualDensity.standard,
                                    selected: mode.isVariant
                                        ? selectedVariant == mode.id
                                        : selectedEffort == mode.id,
                                    onSelected: (_) {
                                      setSheetState(() {
                                        if (mode.isVariant) {
                                          selectedVariant = mode.id;
                                          selectedEffort = null;
                                        } else {
                                          selectedEffort = mode.id;
                                          selectedVariant = null;
                                        }
                                      });
                                      unawaited(applySelection(
                                        item: currentOpt,
                                        variant: selectedVariant,
                                        effort: selectedEffort,
                                        closeSheet: false,
                                      ));
                                    },
                                  ),
                              ]),
                            ],
                          ),
                        ),
                      if (models.isEmpty)
                        Padding(
                            padding: const EdgeInsets.all(16),
                            child: Text(_text(sheetContext,
                                'No models available.', '暂无可用模型。'))),
                      for (final item in models)
                        ListTile(
                          selected: item['instanceId'] == selectedInstanceId &&
                              item['modelId'] == selectedModelId,
                          shape: AppShape.md,
                          title: Text(modelLabel(item),
                              maxLines: 2, overflow: TextOverflow.ellipsis),
                          subtitle: Text(
                              '${item['instanceLabel'] ?? item['instanceId']}'),
                          trailing: item['instanceId'] == selectedInstanceId &&
                                  item['modelId'] == selectedModelId
                              ? AppIcon(Icons.check,
                                  color: Theme.of(sheetContext)
                                      .colorScheme
                                      .primary)
                              : null,
                          onTap: () {
                            final itemVariants = _maps(item['variants']);
                            final itemEfforts = item['effortLevels'] is List
                                ? (item['effortLevels'] as List)
                                    .map((e) => '$e')
                                    .toList()
                                : const <String>[];
                            final keepVariant = itemVariants
                                    .any((v) => '${v['id']}' == selectedVariant)
                                ? selectedVariant
                                : null;
                            final keepEffort =
                                itemEfforts.contains(selectedEffort)
                                    ? selectedEffort
                                    : null;
                            setSheetState(() {
                              selectedInstanceId = '${item['instanceId']}';
                              selectedModelId = '${item['modelId']}';
                              selectedVariant = keepVariant;
                              selectedEffort = keepEffort;
                            });
                            unawaited(applySelection(
                              item: item,
                              variant: keepVariant,
                              effort: keepEffort,
                              closeSheet: true,
                            ));
                          },
                        ),
                      MozeStyle.divider(sheetContext, indent: 16),
                      FusionTile(
                        supported: selectedInstanceId == 'opencodeGo' ||
                            models.any((m) =>
                                m['instanceId'] == selectedInstanceId &&
                                m['driverKind'] == 'opencodeGo'),
                        busy: _busy || _sending || _threadId == null,
                        fusion: _fusion,
                        usage: _contextUsage,
                        onSave: (change) => _native.invokeMethod<void>(
                            'setChatFusion', {...fusionIds, 'fusion': change}),
                        onReload: () async {
                          final latest =
                              await _native.invokeMapMethod<String, Object?>(
                                  'getChatSnapshot', fusionIds);
                          return Map<String, Object?>.from(
                              latest?['fusion'] as Map? ?? {});
                        },
                        onSaved: () {
                          if (sheetContext.mounted) Navigator.pop(sheetContext);
                          if (mounted) unawaited(_load(silent: true));
                        },
                      ),
                    ],
                  ),
                ),
              );
            },
          );
      if (Theme.of(context).platform == TargetPlatform.macOS) {
        await showDialog<void>(
          context: context,
          animationStyle: MozeMotion.style(context),
          builder: (context) => Dialog(
            alignment: Alignment.topCenter,
            insetPadding: const EdgeInsets.fromLTRB(16, 64, 16, 16),
            shape: AppShape.xl,
            child: ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 510),
              child: Padding(
                  padding: const EdgeInsets.only(top: 14),
                  child: panel(context)),
            ),
          ),
        );
      } else {
        await showModalBottomSheet<void>(
          context: context,
          isScrollControlled: true,
          showDragHandle: true,
          sheetAnimationStyle: MozeMotion.style(context),
          constraints: const BoxConstraints(maxWidth: 560),
          builder: panel,
        );
      }
    } on PlatformException catch (error) {
      _notice(error.message ?? 'Models could not be loaded.');
    }
  }

  bool _findOpen = false;

  Future<void> _showFindInConversation() async {
    if (_findOpen || mozeIsComposing(_composer.value)) return;
    _findOpen = true;
    final epoch = _draftEpoch;
    final restoreInput = _composerFocus.hasFocus;
    final search = TextEditingController();
    Widget contents(BuildContext sheetContext) => CallbackShortcuts(
          bindings: {
            const SingleActivator(LogicalKeyboardKey.escape,
                includeRepeats: false): () {
              if (!mozeIsComposing(search.value)) Navigator.pop(sheetContext);
            },
          },
          child: StatefulBuilder(
            builder: (context, setSheetState) {
              final query = search.text.trim().toLowerCase();
              final results = query.isEmpty
                  ? <Map<String, Object?>>[]
                  : _displayMessages
                      .where((item) =>
                          '${item['text'] ?? ''}'.toLowerCase().contains(query))
                      .toList()
                      .reversed
                      .toList();
              return SafeArea(
                child: SizedBox(
                  height: MediaQuery.sizeOf(context).height * .72,
                  child: Column(children: [
                    Padding(
                        padding: const EdgeInsets.fromLTRB(20, 8, 20, 12),
                        child: TextField(
                            controller: search,
                            autofocus: true,
                            decoration: InputDecoration(
                                prefixIcon: const AppIcon(Icons.search),
                                hintText: _text(
                                    context, 'Find in conversation', '在会话中查找'),
                                suffixIcon: IconButton(
                                    tooltip: _text(context, 'Clear', '清除'),
                                    onPressed: () {
                                      search.clear();
                                      setSheetState(() {});
                                    },
                                    icon: const AppIcon(Icons.close))),
                            onChanged: (_) => setSheetState(() {}))),
                    Expanded(
                        child: results.isEmpty
                            ? Center(
                                child: Text(query.isEmpty
                                    ? _text(context, 'Search this conversation',
                                        '搜索此会话')
                                    : _text(context, 'No matches', '没有匹配项')))
                            : ListView.builder(
                                itemCount: results.length,
                                itemBuilder: (context, index) {
                                  final item = results[index];
                                  return ListTile(
                                      title: Text('${item['text'] ?? ''}',
                                          maxLines: 2,
                                          overflow: TextOverflow.ellipsis),
                                      subtitle: Text(_text(
                                          context,
                                          '${item['role'] ?? ''}',
                                          '${item['role'] ?? ''}' == 'assistant'
                                              ? '助手'
                                              : '用户')),
                                      onTap: () {
                                        Navigator.pop(sheetContext);
                                        final id = '${item['id'] ?? ''}';
                                        if (id.isNotEmpty) _jumpToMessage(id);
                                      });
                                })),
                  ]),
                ),
              );
            },
          ),
        );
    try {
      if (Theme.of(context).platform == TargetPlatform.macOS) {
        await showDialog<void>(
            context: context,
            builder: (context) => Dialog(
                  insetPadding: const EdgeInsets.all(18),
                  shape: AppShape.xl,
                  child: ConstrainedBox(
                      constraints: const BoxConstraints(maxWidth: 570),
                      child: contents(context)),
                ));
      } else {
        await showModalBottomSheet<void>(
            context: context,
            isScrollControlled: true,
            showDragHandle: true,
            builder: (context) => Padding(
                padding: EdgeInsets.only(
                    bottom: MediaQuery.viewInsetsOf(context).bottom),
                child: contents(context)));
      }
    } finally {
      _findOpen = false;
      _disposeControllersSoon([search]);
      if (restoreInput && _currentDraft(epoch)) _composerFocus.requestFocus();
    }
  }

  bool _previewOpen = false;

  Future<void> _showTranscriptPreview(Map<String, Object?> attachment) async {
    if (_previewOpen || !mounted) return;
    _previewOpen = true;
    final epoch = _draftEpoch;
    try {
      final data = _loadTranscriptPreview(attachment,
          stillCurrent: () => _currentDraft(epoch));
      await showDialog<void>(
        context: context,
        builder: (_) => _TranscriptPreview(attachment: attachment, data: data),
      );
    } finally {
      _previewOpen = false;
    }
  }

  void _quoteMessage(Map<String, Object?> item) {
    setState(() => _replyTarget = item);
    _composerFocus.requestFocus();
  }

  String? _previousPrompt(Map<String, Object?> item) {
    final rows = _displayMessages;
    final index = _visibleIndices['id:${item['id']}'] ?? rows.indexOf(item);
    for (var i = index - 1; i >= 0; i--) {
      if (rows[i]['role'] != 'user') continue;
      final text = '${rows[i]['text'] ?? ''}'.trim();
      return text.isEmpty ? null : text;
    }
    return null;
  }

  // Editing / retrying never mutates the saved transcript. Restore a copy in
  // the composer; the user decides whether to include attachments and send.
  Future<void> _preparePrompt(String text) async {
    final epoch = _draftEpoch;
    if (mozeIsComposing(_composer.value)) {
      _notice(_text(context, 'Finish composing first.', '请先完成当前输入。'));
      return;
    }
    final previous = _composer.text;
    if (previous.isNotEmpty && previous != text) {
      final append = await showDialog<bool>(
        context: context,
        builder: (context) => AlertDialog(
          title: Text(_text(context, 'Add to your draft?', '追加到现有草稿？')),
          content: Text(text, maxLines: 4, overflow: TextOverflow.ellipsis),
          actions: [
            TextButton(
                onPressed: () => Navigator.pop(context, false),
                child: Text(_text(context, 'Cancel', '取消'))),
            TextButton(
                onPressed: () => Navigator.pop(context, true),
                child: Text(_text(context, 'Append', '追加'))),
          ],
        ),
      );
      if (append != true ||
          !_currentDraft(epoch) ||
          mozeIsComposing(_composer.value) ||
          previous != _composer.text) {
        return;
      }
    }
    final next =
        previous.isEmpty || previous == text ? text : '$previous\n\n$text';
    _composer.value = TextEditingValue(
        text: next, selection: TextSelection.collapsed(offset: next.length));
    _composerFocus.requestFocus();
  }

  Future<void> _showMessageActions(
      Map<String, Object?> item, Offset position) async {
    final epoch = _draftEpoch;
    final text = '${item['text'] ?? ''}'.trim();
    final user = item['role'] == 'user';
    if (text.isEmpty || item['tool'] != null || item['card'] != null) return;
    final retry = user ? null : _previousPrompt(item);
    PopupMenuItem<String> action(String id, String label, IconData icon) =>
        PopupMenuItem(
            value: id,
            child: Row(children: [
              AppIcon(icon, size: 18),
              const SizedBox(width: 12),
              Flexible(child: Text(label)),
            ]));
    final picked = await showMozeAnchoredMenu<String>(
      context: context,
      globalPosition: position,
      requestFocus: false,
      items: [
        action(
            'copy', _text(context, 'Copy text', '复制文本'), Icons.copy_outlined),
        action('reply', _text(context, 'Reply', '引用回复'), Icons.reply_outlined),
        if (user)
          action('edit', _text(context, 'Edit as new', '编辑后重发'),
              Icons.edit_outlined),
        if (retry != null)
          action('retry', _text(context, 'Retry in composer', '重新编辑提问'),
              Icons.refresh),
      ],
    );
    if (!mounted || !_currentDraft(epoch)) return;
    switch (picked) {
      case 'copy':
        await Clipboard.setData(ClipboardData(text: text));
        if (mounted && _currentDraft(epoch)) {
          _notice(_text(context, 'Copied', '已复制'));
        }
      case 'reply':
        _quoteMessage(item);
      case 'edit':
        await _preparePrompt(text);
      case 'retry':
        if (retry != null) await _preparePrompt(retry);
    }
  }

  Future<void> _sendVoiceInput() async {
    if (mozeIsComposing(_composer.value)) return;
    final epoch = _draftEpoch;
    try {
      final value = await _native.invokeMethod<String>('startVoiceInput');
      if (!_currentDraft(epoch) ||
          mozeIsComposing(_composer.value) ||
          value == null ||
          value.trim().isEmpty) {
        return;
      }
      final previous = _composer.value;
      final cursor = previous.selection.isValid
          ? previous.selection.end
          : previous.text.length;
      final insert = cursor == 0 ? value : ' $value';
      _composer.value = TextEditingValue(
        text: previous.text.replaceRange(cursor, cursor, insert),
        selection: TextSelection.collapsed(offset: cursor + insert.length),
      );
    } on PlatformException catch (error) {
      if (_currentDraft(epoch)) {
        _notice(error.message ?? 'Voice input is unavailable.');
      }
    }
  }

  List<Map<String, Object?>> get _displayMessages {
    if (identical(_filteredSource, _messages) &&
        _filteredTools == _showToolCalls) {
      return _filteredMessages;
    }
    final entries = <Map<String, Object?>>[];
    final lastUserIndex = _messages.lastIndexWhere(
        (message) => '${message['role'] ?? ''}'.toLowerCase() == 'user');
    final currentFailureIndex = _messages.lastIndexWhere((message) =>
        '${message['text'] ?? ''}'
            .trim()
            .startsWith("This run didn't finish:"));
    for (var index = 0; index < _messages.length; index++) {
      final message = _messages[index];
      if (_neverShowMessage(message)) continue;
      final isFailure = '${message['text'] ?? ''}'
          .trim()
          .startsWith("This run didn't finish:");
      if (isFailure &&
          (index != currentFailureIndex || index < lastUserIndex)) {
        continue;
      }
      if (_isVisibleMessage(message)) {
        entries.add(message);
      }
    }
    _filteredSource = _messages;
    _filteredTools = _showToolCalls;
    _filteredMessages = entries;
    _visibleIndices = {
      for (var i = 0; i < entries.length; i++) _rowId(entries[i], i): i,
    };
    return entries;
  }

  String _rowId(Map<String, Object?> row, int index) =>
      row['id'] == null || row['id'] == '' ? 'index:$index' : 'id:${row['id']}';

  void _showActivityInspector() {
    final events =
        _messages.where((message) => !_neverShowMessage(message)).toList();
    showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      showDragHandle: true,
      builder: (context) => SafeArea(
        child: SizedBox(
          height: MediaQuery.sizeOf(context).height * .72,
          child:
              Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
            Padding(
              padding: const EdgeInsets.fromLTRB(24, 8, 24, 12),
              child: Text(_text(context, 'Conversation activity', '会话活动'),
                  style: Theme.of(context).textTheme.titleLarge),
            ),
            Expanded(
              child: events.isEmpty
                  ? Center(
                      child: Text(
                          _text(context, 'No activity recorded', '暂无运行活动')))
                  : ListView.builder(
                      itemCount: events.length,
                      itemBuilder: (context, index) =>
                          _messageDetail(events[index]),
                    ),
            ),
          ]),
        ),
      ),
    );
  }

  bool _neverShowMessage(Map<String, Object?> message) {
    final role = '${message['role'] ?? ''}'.toLowerCase();
    return role.contains('reason') ||
        role.contains('thinking') ||
        role.contains('analysis') ||
        role == 'system' ||
        role.contains('orchestrator') ||
        role == 'internal';
  }

  bool _isVisibleMessage(Map<String, Object?> message) {
    final role = '${message['role'] ?? ''}'.toLowerCase();
    final transcriptText = '${message['text'] ?? ''}'.trim();
    // Harness internals and agent-to-agent orchestration prompts are never part
    // of the conversation, even with "Show tools and notices" turned on. That
    // switch is for trial activity, not for raw system prompts.
    if (_looksLikeLeakedHarness(transcriptText)) return false;
    if (_isOrchestrationPrompt(role, transcriptText)) return false;
    if (!_showToolCalls && isInternalRoutineTranscriptMarker(transcriptText)) {
      return false;
    }
    if (role == 'user' || role == 'bot' || role == 'assistant') {
      final kind = '${message['kind'] ?? 'text'}';
      final text = transcriptText;
      final retryPrompt = role == 'user' &&
          text.startsWith('[From OpenMausBot') &&
          text.toLowerCase().contains('retry') &&
          text.toLowerCase().contains('information only');
      if (retryPrompt && !_showToolCalls) return false;
      if (!_showToolCalls && isInternalBotNotice(role, text, kind: kind)) {
        return false;
      }
      final tool = message['tool'];
      final toolMap = tool is Map
          ? Map<String, Object?>.from(tool)
          : const <String, Object?>{};
      final failed = toolMap['ok'] == false ||
          '${toolMap['name'] ?? ''}'.startsWith('error');
      // A Super-Brain review row is conversation state, not a tool log line:
      // it stays visible whichever way "Show tools and notices" is set.
      if (messageCarriesSuperBrain(toolMap)) return true;
      final hasInternalActivity = kind == 'activity' ||
          kind == 'routine.run' ||
          kind == 'digest' ||
          toolMap.isNotEmpty ||
          message['toolSummary'] != null ||
          message['toolName'] != null;
      if (!_showToolCalls && hasInternalActivity) return false;
      if (kind == 'activity' || toolMap.isNotEmpty || kind == 'digest') {
        if (failed || _showToolCalls) return true;
        return false;
      }
      return true;
    }
    // Non-conversational events stay collapsed under the same user-facing switch.
    return _showToolCalls;
  }

  bool _isOrchestrationPrompt(String role, String text) =>
      isOrchestrationPrompt(role, text);

  static final _harnessMarker = RegExp(
    r'<SYSTEM_(?:MESSAGE|NOTIFICATION)>|The following is a <SYSTEM_',
    caseSensitive: false,
  );

  bool _looksLikeLeakedHarness(String text) {
    if (!text.contains('<') || !_harnessMarker.hasMatch(text)) return false;
    final stripped = text
        .replaceAll(
            RegExp(
                r'(?:(?:The following is a|Notice: This is a)\s*<SYSTEM_(?:MESSAGE|NOTIFICATION)>[^\n]*\n*)?<SYSTEM_(?:MESSAGE|NOTIFICATION)>[\s\S]*?</SYSTEM_(?:MESSAGE|NOTIFICATION)>',
                caseSensitive: false),
            '')
        .replaceAll(
            RegExp(
                r'(?:(?:The following is a|Notice: This is a)\s*<SYSTEM_(?:MESSAGE|NOTIFICATION)>[^\n]*\n*)?<SYSTEM_(?:MESSAGE|NOTIFICATION)>[\s\S]*$',
                caseSensitive: false),
            '')
        .replaceAll(
            RegExp(r'</?SYSTEM_(?:MESSAGE|NOTIFICATION)>',
                caseSensitive: false),
            '');
    return stripped.trim().isEmpty;
  }

  Future<void> _setShowToolCalls(bool enabled) async {
    if (_toolPreferenceRevision.isOdd) return;
    final epoch = _draftEpoch;
    final revision = ++_toolPreferenceRevision;
    bool current() =>
        _currentDraft(epoch) && revision == _toolPreferenceRevision;
    try {
      final scope = await _draftWorkspace;
      if (!current()) return;
      if (scope == null || scope != await _chatWorkspace()) {
        throw _SendIssue.scope;
      }
      if (!current()) return;
      final saved = await _native.invokeMethod<Object?>('setShowToolCalls',
          {'enabled': enabled}).timeout(const Duration(seconds: 12));
      if (!current() || scope != await _chatWorkspace() || !current()) return;
      final actual = _confirmedToolCalls(saved);
      if (actual == null || actual != enabled) throw const FormatException();
      if (mounted) setState(() => _showToolCalls = actual);
    } catch (_) {
      if (mounted && current()) {
        _notice(_text(context, 'Could not save chat display settings.',
            '聊天显示设置保存失败。'));
      }
    } finally {
      if (revision == _toolPreferenceRevision) _toolPreferenceRevision++;
    }
  }

  // Bind callbacks when the card is built, not when an old action completes.
  ValueChanged<String> get _promptAction {
    final epoch = _draftEpoch;
    final target = _sendTarget;
    return (prompt) {
      if (!_currentDraft(epoch) || target != _sendTarget) return;
      unawaited(_sendPrompt(prompt));
    };
  }

  Future<void> _sendPrompt(String prompt, {bool reportToBoard = false}) async {
    final epoch = _draftEpoch;
    final target = _sendTarget;
    final value = prompt.trim();
    var started = false;
    final origin = context;
    try {
      if (value.isEmpty || !_sameTarget(epoch, target)) throw _SendIssue.target;
      if (_sending) throw _SendIssue.pending;
      if (mozeIsComposing(_composer.value)) throw _SendIssue.composing;
      // Run state belongs exclusively to the stream/snapshot, never to an
      // optimistic button press. A rejected card must not leave a Stop button.
      setState(() => _sending = true);
      started = true;
      final receipt = await _ChatDelivery.send(
        target: target,
        workspace: await _draftWorkspace,
        current: () => _sameTarget(epoch, target),
        text: value,
        card: true,
      );
      if (!mounted || !_sameTarget(epoch, target)) throw _SendIssue.target;
      if (!reportToBoard && receipt == _ChatReceipt.queued) {
        _deliveryNotice(_text(context, 'Message queued.', '消息已排队。'));
      }
      unawaited(_load(silent: true));
    } on _SendIssue catch (issue) {
      // The board presents its own toast; returning normally lies about success.
      if (reportToBoard) {
        if (!origin.mounted) throw PlatformException(code: 'moze_send_${issue.name}', message: issue.en);
        throw issue.error(origin);
      }
      if (mounted && _currentDraft(epoch)) _deliveryNotice(_text(context, issue.en, issue.zh));
    } finally {
      if (started && _currentDraft(epoch)) setState(() => _sending = false);
    }
  }

  Future<void> _respondCard(
      Map<String, Object?> message, Map<String, Object?> card, String behavior,
      {String? answer,
      bool always = false,
      bool rememberCommand = false}) async {
    try {
      await _native.invokeMethod<void>('respondChatCard', {
        ..._ids,
        'requestId': card['requestId'],
        'behavior': behavior,
        if (card['allowKey'] != null) 'allowKey': card['allowKey'],
        if (answer != null) 'message': answer,
        'always': always,
        'rememberCommand': rememberCommand,
        if (card['reviewedSha256'] != null)
          'reviewedSha256': card['reviewedSha256'],
      });
      await _load(silent: true);
    } on PlatformException catch (error) {
      _notice(error.message ?? 'The request could not be answered.');
    }
  }

  Future<void> _dismissCard(Map<String, Object?> message) async {
    try {
      await _native.invokeMethod<void>('dismissChatCard', {
        ..._ids,
        'messageId': message['id'],
      });
      await _load(silent: true);
    } on PlatformException catch (error) {
      _notice(error.message ?? 'The request could not be dismissed.');
    }
  }

  Widget _messageDetail(Map<String, Object?> detail) {
    final text = '${detail['text'] ?? ''}'.trim();
    final tool = detail['tool'];
    final label = tool is Map
        ? '${tool['summary'] ?? tool['label'] ?? tool['name'] ?? 'Activity'}'
        : 'Activity';
    return ElasticPress(
        child: ListTile(
      dense: true,
      leading: AppIcon(tool is Map && tool['ok'] == false
          ? Icons.error_outline
          : Icons.bolt_outlined),
      title: Text(label, maxLines: 2, overflow: TextOverflow.ellipsis),
      subtitle: text.isEmpty
          ? null
          : Text(text, maxLines: 3, overflow: TextOverflow.ellipsis),
    ));
  }

  String? _extractHtmlTitle(String html) {
    final m = RegExp(r'<title[^>]*>([\s\S]*?)<\/title>', caseSensitive: false)
        .firstMatch(html);
    final raw = m?.group(1)?.replaceAll(RegExp(r'\s+'), ' ').trim();
    return (raw == null || raw.isEmpty) ? null : raw;
  }

  Map<String, Object?>? _tryRecoverIuiSpec(String raw) {
    try {
      final decoded = jsonDecode(raw);
      if (decoded is Map) return Map<String, Object?>.from(decoded);
    } catch (_) {}
    final firstBrace = raw.indexOf('{');
    final lastBrace = raw.lastIndexOf('}');
    if (firstBrace >= 0 && lastBrace > firstBrace) {
      final trimmed = raw.substring(firstBrace, lastBrace + 1);
      try {
        final decoded = jsonDecode(trimmed);
        if (decoded is Map) return Map<String, Object?>.from(decoded);
      } catch (_) {}
      final htmlField = RegExp(r'"html"\s*:\s*"([\s\S]*)"\s*(?:,[\s\S]*)?\}$')
          .firstMatch(trimmed);
      if (htmlField != null) {
        final recoveredHtml = htmlField
            .group(1)!
            .replaceAll(r'\"', '"')
            .replaceAll(r'\n', '\n')
            .replaceAll(r'\t', '\t')
            .replaceAll(r'\\', '\\')
            .trim();
        if (recoveredHtml.isNotEmpty) {
          final titleMatch =
              RegExp(r'"title"\s*:\s*"([^"]*)"').firstMatch(trimmed);
          final summaryMatch = RegExp(r'"(?:summary|caption)"\s*:\s*"([^"]*)"')
              .firstMatch(trimmed);
          return <String, Object?>{
            'kind': 'html',
            'title': titleMatch?.group(1) ??
                _extractHtmlTitle(recoveredHtml) ??
                'Interactive HTML',
            if (summaryMatch != null) 'summary': summaryMatch.group(1),
            'html': recoveredHtml,
          };
        }
      }
    }
    final literalHtml = RegExp(
            r'(<!doctype\s+html[\s\S]*?<\/html>|<html[\s\S]*?<\/html>)',
            caseSensitive: false)
        .firstMatch(raw);
    if (literalHtml != null) {
      final html = literalHtml.group(1)!.trim();
      return <String, Object?>{
        'kind': 'html',
        'title': _extractHtmlTitle(html) ?? 'Interactive HTML',
        'html': html,
      };
    }
    return null;
  }

  static final _htmlStart = RegExp(r'<html[\s>]', caseSensitive: false);

  bool _hasRichCardContent(String text) {
    if (!text.contains('```') && !text.contains('~~~') && !text.contains('<')) {
      return false;
    }
    final lower = text.toLowerCase();
    return lower.contains('```intelligence-ui') ||
        lower.contains('~~~intelligence-ui') ||
        lower.contains('```html') ||
        lower.contains('~~~html') ||
        lower.contains('```htm') ||
        lower.contains('<!doctype html') ||
        _htmlStart.hasMatch(text);
  }

  Widget _buildIuiCardWidget(
      Map<String, Object?> rawSpec, Map<String, Object?> message, int matchId) {
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 4),
      child: FlutterIuiCard(
        key: ValueKey('${message['id']}-$matchId'),
        messageId: '${message['id'] ?? ''}',
        root: normalizeIuiSpec(rawSpec),
        rev: 0,
        onPress: (ref, values) async {
          await _native.invokeMethod<String>('pressChatWidget', {
            ..._ids,
            'messageId': message['id'],
            'ref': ref,
            'rev': 0,
            'values': values,
          });
        },
        onPrompt: _promptAction,
        onOpenHtml: _openIuiHtmlFromChat,
      ),
    );
  }

  Widget _intelligenceFence(String text, Map<String, Object?> message) {
    final pattern = RegExp(
        r'(?:```|~~~)\s*(intelligence-ui|html?)\b[^\n]*\n?([\s\S]*?)(?:```|~~~)|((?:<!doctype\s+html\b[\s\S]*?<\/html>)|(?:<html\b[\s\S]*?<\/html>))',
        caseSensitive: false);
    final matches = pattern.allMatches(text).toList();
    final opening = RegExp(r'(?:```|~~~)\s*(?:intelligence-ui|html?)\b',
        caseSensitive: false);
    if (matches.isEmpty) {
      final open = opening.firstMatch(text);
      if (open != null) {
        final prose = text.substring(0, open.start).trim();
        return Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              if (prose.isNotEmpty) ChatMarkdown(data: prose),
              const IuiStreamingPlaceholder(),
            ]);
      }
      return ChatMarkdown(data: text);
    }
    final children = <Widget>[];
    var start = 0;
    for (final match in matches) {
      final prose = text.substring(start, match.start).trim();
      if (prose.isNotEmpty) children.add(ChatMarkdown(data: prose));
      final fenceLang = match.group(1)?.toLowerCase();
      final fenceBody = (match.group(2) ?? '').trim();
      final rawDoctype = (match.group(3) ?? '').trim();
      if (rawDoctype.isNotEmpty || fenceLang == 'html' || fenceLang == 'htm') {
        final html = rawDoctype.isNotEmpty ? rawDoctype : fenceBody;
        if (html.isNotEmpty) {
          children.add(_buildIuiCardWidget(
            {
              'kind': 'html',
              'title': _extractHtmlTitle(html) ??
                  _text(context, 'Interactive page', '交互页面'),
              'html': html,
            },
            message,
            match.start,
          ));
        }
      } else {
        final recovered = _tryRecoverIuiSpec(fenceBody);
        if (recovered != null) {
          children.add(_buildIuiCardWidget(recovered, message, match.start));
        } else {
          children.add(IuiBrokenCard(raw: fenceBody));
        }
      }
      start = match.end;
    }
    var trailing = text.substring(start).trim();
    final open = opening.firstMatch(trailing);
    if (open != null) {
      final prose = trailing.substring(0, open.start).trim();
      if (prose.isNotEmpty) children.add(ChatMarkdown(data: prose));
      children.add(const IuiStreamingPlaceholder());
      trailing = '';
    }
    if (trailing.isNotEmpty) children.add(ChatMarkdown(data: trailing));
    return Column(
        crossAxisAlignment: CrossAxisAlignment.stretch, children: children);
  }

  Future<void> _showSuperBrainDetails(Map<String, Object?> activity) async {
    await showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      showDragHandle: true,
      builder: (sheetContext) => SuperBrainDetailSheet(activity: activity),
    );
  }

  Future<void> _openIuiHtmlFromChat(
      String title, String html, bool split) async {
    if (split) {
      _selectScreen(_ChatScreen.browser);
      await WidgetsBinding.instance.endOfFrame;
    }
    try {
      final opened = await _native.invokeMethod<bool>('openIuiHtml', {
        'title': title,
        'html': html,
        'split': split,
      });
      if (!mounted) return;
      if (opened == false) {
        _notice(_text(
            context,
            'Could not open the split view. Try the full preview.',
            '无法打开分屏预览，请改用交互视图。'));
      }
    } on MissingPluginException {
      if (mounted) {
        _notice(_text(context, 'This build cannot preview HTML yet.',
            '这个版本暂不支持预览 HTML。'));
      }
    } on PlatformException catch (error) {
      if (mounted) {
        _notice(error.message ??
            _text(
                context, 'Could not open this HTML card.', '无法打开这个 HTML 卡片。'));
      }
    }
  }

  Future<void> _showActivityDetail(String summary, String text,
      {bool failed = false}) async {
    await showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      showDragHandle: true,
      builder: (sheetContext) => SafeArea(
        child: DraggableScrollableSheet(
          expand: false,
          initialChildSize: .55,
          maxChildSize: .9,
          builder: (context, controller) => ListView(
            controller: controller,
            padding: const EdgeInsets.fromLTRB(20, 0, 20, 24),
            children: [
              Row(children: [
                AppIcon(failed ? Icons.error_outline : Icons.build_outlined,
                    color: failed
                        ? Theme.of(context).colorScheme.error
                        : Theme.of(context).colorScheme.primary),
                const SizedBox(width: 8),
                Expanded(
                    child: Text(summary,
                        style: Theme.of(context).textTheme.titleMedium)),
              ]),
              const SizedBox(height: 12),
              MozeSelectableText(text,
                  style: Theme.of(context)
                      .textTheme
                      .bodySmall
                      ?.copyWith(fontFamily: 'monospace')),
            ],
          ),
        ),
      ),
    );
  }

  void _notice(String text) {
    if (mounted) showMozeNotice(context, text);
  }

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final current =
        _threads.where((item) => item['threadId'] == _threadId).firstOrNull;
    final inChat = _screen == _ChatScreen.chat;
    return CallbackShortcuts(
        bindings: {
          if (inChat) ...{
            const SingleActivator(LogicalKeyboardKey.keyF,
                meta: true, includeRepeats: false): _showFindInConversation,
            const SingleActivator(LogicalKeyboardKey.keyF,
                control: true, includeRepeats: false): _showFindInConversation,
          },
        },
        child: Focus(
            autofocus: Theme.of(context).platform == TargetPlatform.macOS,
            skipTraversal: true,
            child: PopScope(
              canPop: !_pairOpen,
              onPopInvokedWithResult: (didPop, _) {
                if (!didPop && _pairOpen) _selectScreen(_ChatScreen.chat);
              },
              child: PredictiveBackStep(
                // A drag on the paired tool closes the split with the finger; the
                // PopScope above stays for button backs, which cannot be dragged.
                enabled: _pairOpen,
                onBack: () => _selectScreen(_ChatScreen.chat),
                builder: (context, drag) => _buildChatPage(
                    context, scheme, current,
                    inChat: inChat, pairBackDrag: drag),
              ),
            )));
  }

  Widget _buildChatPage(
      BuildContext context, ColorScheme scheme, Map<String, Object?>? current,
      {required bool inChat, required double pairBackDrag}) {
    return LayoutBuilder(builder: (context, bounds) {
      final compact =
          inChat && bounds.maxWidth < 420 && _chatLayoutVisible('tools');
      final collapsed = compact &&
          (bounds.maxWidth < 350 ||
              MediaQuery.textScalerOf(context).scale(16) > 22);
      final actions = _chatToolbarActions(inChat, current,
          compact: compact, collapsed: collapsed);
      final primary = <String>{
        if (!collapsed) ...['threads', 'newThread'],
        if (!compact) 'threadActions',
        'tools',
      };
      final configured =
          MozeLayoutStore.shared.config.pages['chat'] ?? const [];
      final ordered = <String>{
        for (final row in configured) '${row['id']}',
        ...primary
      };
      final model = _chatLayoutVisible('model') && _engine?.isNotEmpty == true
          ? ((_modelVariant ?? _modelEffort)?.isNotEmpty == true
              ? '${_engine!} · ${_effortChipLabel(context, _modelVariant ?? _modelEffort!)}'
              : _engine)
          : null;
      return Scaffold(
        appBar: AppBar(
          automaticallyImplyLeading: false,
          centerTitle: false,
          toolbarHeight: _TranscriptTitle.height(context),
          scrolledUnderElevation: 0,
          surfaceTintColor: Colors.transparent,
          backgroundColor: SurfaceLevel.page.colorOf(scheme),
          bottom: PreferredSize(
            preferredSize: const Size.fromHeight(1),
            child: MozeStyle.divider(context),
          ),
          leading: _pairOpen
              ? BackButton(onPressed: () => _selectScreen(_ChatScreen.chat))
              : widget.embedded
                  ? (widget.onToggleSidebar != null
                      ? IconButton(
                          tooltip: _text(context, 'Show sidebar', '展开侧栏'),
                          onPressed: widget.onToggleSidebar,
                          icon: const AppIcon(Icons.menu),
                        )
                      : null)
                  : const BackButton(),
          titleSpacing:
              widget.embedded && widget.onToggleSidebar == null && !_pairOpen
                  ? 16
                  : 2,
          title: !inChat
              ? Text(
                  _screen.label(context),
                  style: Theme.of(context)
                      .textTheme
                      .titleMedium
                      ?.copyWith(fontWeight: FontWeight.w700),
                )
              : _TranscriptTitle(
                  name: _title,
                  profile: _botProfile,
                  model: model,
                  onChooseModel:
                      widget.botId.isNotEmpty && widget.groupId.isEmpty
                          ? _chooseModel
                          : null),
          actions: [
            if (_chatLayoutVisible('toolbar'))
              if (inChat && _chatLayoutVisible('tools')) ...[
                for (final id in ordered)
                  if (primary.contains(id) &&
                      actions.containsKey(id) &&
                      _chatLayoutVisible(id))
                    SizedBox.square(
                        dimension:
                            Theme.of(context).platform == TargetPlatform.macOS
                                ? 40
                                : 48,
                        child: actions[id])
              ] else
                MozeConfiguredToolbar(
                  pageId: 'chat',
                  compactWidth:
                      math.min(286, math.max(80, bounds.maxWidth - 350)),
                  expandedWidth: 336,
                  actions: actions,
                ),
            const SizedBox(width: 4),
          ],
        ),
        body: ChatVirtualSplit(
          open: _pairOpen,
          backDrag: pairBackDrag,
          toolFocused: !inChat,
          toolLabel: _pairedTool.label(context),
          toolIcon: _pairedTool.icon,
          onFocus: (tool) {
            final focused = tool ? _pairedTool : _ChatScreen.chat;
            if (_screen != focused) {
              FocusManager.instance.primaryFocus?.unfocus();
              unawaited(HapticFeedback.selectionClick());
              setState(() => _screen = focused);
            }
          },
          onClose: () => _selectScreen(_ChatScreen.chat),
          chat: _chatBody(current),
          tool: IndexedStack(
            index: _pairedTool.index - 1,
            sizing: StackFit.expand,
            children: [
              for (final tool in _ChatScreen.values.skip(1))
                ExcludeFocus(
                  excluding: tool != _pairedTool,
                  child: _visitedTools.contains(tool)
                      ? _toolPane(tool)
                      : const SizedBox.shrink(),
                ),
            ],
          ),
        ),
      );
    });
  }

  Widget _toolPane(_ChatScreen tool) => switch (tool) {
        _ChatScreen.chat => const SizedBox.shrink(),
        _ChatScreen.browser => _ChatWebPane(
            url: _webUrl,
            active: _pairOpen && _pairedTool == _ChatScreen.browser,
            onOpenUrl: _openWebUrl,
            botId: widget.botId,
            threadId: _threadId,
          ),
        _ChatScreen.activity => _dockActivityPane(),
        _ChatScreen.find =>
          _ChatFindPane(messages: _displayMessages, onJump: _jumpToMessage),
        _ChatScreen.files => const _ChatFilesPane(),
        _ChatScreen.tasks => _ChatTasksPane(onOpenChat: (botId, threadId) {
            if (botId.isNotEmpty) unawaited(_openDockThread(botId, threadId));
          }),
        _ChatScreen.board => MozeBoardsPage(
            threadId: _threadId,
            embedded: true,
            renderMarkdown: (text) => ChatMarkdown(data: text),
            renderInteractive: _renderBoardInteractive,
            onOpenThread: (botId, threadId) =>
                unawaited(_openBoardThread(botId, threadId)),
            onSendPrompt: _boardPromptAction,
          ),
      };

  Widget _renderBoardInteractive(BoardData data) => FlutterIuiCard(
        key: ValueKey('board-card-${data['id'] ?? data.hashCode}'),
        messageId: '${data['messageId'] ?? data['id'] ?? ''}',
        root: normalizeIuiSpec(data),
        rev: (data['rev'] as num?)?.toInt() ?? 0,
        onPrompt: _promptAction,
        onOpenHtml: _openIuiHtmlFromChat,
        onPress: (ref, values) async {
          final messageId = '${data['messageId'] ?? ''}';
          if (messageId.isEmpty) {
            _notice(_text(context, 'This card has no chat action target.',
                '此卡片没有对应的会话操作目标。'));
            return;
          }
          try {
            await _native.invokeMethod<String>('pressChatWidget', {
              ..._ids,
              'messageId': messageId,
              'ref': ref,
              'rev': (data['rev'] as num?)?.toInt() ?? 0,
              'values': values,
            });
          } on PlatformException catch (error) {
            if (!mounted) return;
            _notice(error.message ??
                _text(context, 'Card action could not be sent.', '卡片操作发送失败。'));
          }
        },
      );

  Future<void> Function(String, String) get _boardPromptAction {
    final epoch = _draftEpoch;
    final source = _sendTarget;
    final origin = context;
    return (thread, prompt) async {
      bool current() => _sameTarget(epoch, source);
      if (!current()) throw _SendIssue.target.error(origin);
      if (thread == source.thread) {
        return _sendPrompt(prompt, reportToBoard: true);
      }
      // A different linked conversation needs explicit membership. Never
      // substitute the open bot for an unknown or stale board thread.
      final rows = [
        for (final row in _threads)
          if (row['threadId'] == thread)
            {'botId': source.bot, 'groupId': source.group, ...row},
      ];
      final invalid = _SendIssue.target.error(origin);
      final workspace = await _draftWorkspace;
      if (!origin.mounted || !current()) throw invalid;
      return _sendHomeBoardPrompt(
        context: origin, threadId: thread, prompt: prompt,
        workspace: workspace, current: current, threads: rows, bots: const [],
      );
    };
  }

  Future<void> _openBoardThread(String? botId, String threadId) async {
    if (threadId.isEmpty) return;
    if (threadId == _threadId) {
      _selectScreen(_ChatScreen.chat);
      return;
    }
    final match = _threads
        .where((thread) => '${thread['threadId'] ?? ''}' == threadId)
        .firstOrNull;
    final targetBot = (botId?.isNotEmpty == true)
        ? botId!
        : '${match?['botId'] ?? (widget.groupId.isEmpty ? widget.botId : '')}';
    var groupId = '${match?['groupId'] ?? ''}';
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
        // Keep the current chat visible if offline room lookup fails.
      }
    }
    if (!mounted) return;
    if (targetBot.isNotEmpty) {
      await _openDockThread(targetBot, threadId);
    } else if (groupId.isNotEmpty) {
      await Navigator.of(context).push<void>(MaterialPageRoute(
        builder: (_) => FlutterChatPage(groupId: groupId, threadId: threadId),
      ));
    }
  }

  Widget _chatBody(Map<String, Object?>? current) {
    final scheme = Theme.of(context).colorScheme;
    final displayMessages = _displayMessages;
    final tailMessage = _messages.lastWhere(
      (item) =>
          item['kind'] == 'text' &&
          (item['role'] == 'user' ||
              item['role'] == 'bot' ||
              item['role'] == 'assistant'),
      orElse: () => const <String, Object?>{},
    );
    final waiting =
        (_sending || _busy || current?['busy'] == true) && _turn.text.isEmpty;
    final tailSuperBrainRunning = displayMessages.isNotEmpty &&
        displayMessages.last['tool'] is Map &&
        ((displayMessages.last['tool'] as Map)['superBrain'] is Map) &&
        '${((displayMessages.last['tool'] as Map)['superBrain'] as Map)['phase'] ?? ''}' ==
            'running';
    return LayoutBuilder(
        builder: (context, viewport) => Column(children: [
              if (_error != null && _messages.isNotEmpty)
                Material(
                    color: scheme.errorContainer,
                    child: ElasticPress(
                        child: ListTile(
                            leading: AppIcon(Icons.info_outline,
                                color: scheme.onErrorContainer),
                            title: Text(
                                _text(
                                    context,
                                    'Some messages could not be loaded',
                                    '部分消息无法加载'),
                                style:
                                    TextStyle(color: scheme.onErrorContainer)),
                            trailing: IconButton(
                                tooltip: _text(context, 'Try again', '重试'),
                                onPressed: () => unawaited(_load()),
                                icon: const AppIcon(Icons.refresh))))),
              Expanded(
                  child: !_chatLayoutVisible('messages')
                      ? Center(
                          child: TextButton.icon(
                              onPressed: () => Navigator.of(context).push<void>(
                                  MaterialPageRoute(
                                      builder: (_) =>
                                          const MozeLayoutEditorPage(
                                              pageId: 'chat'))),
                              icon: const AppIcon(Icons.tune),
                              label: Text(_text(context,
                                  'Conversation is hidden', '会话内容已隐藏'))))
                      : _loading && _messages.isEmpty
                          ? Semantics(
                              label: _text(
                                  context, 'Loading conversation', '加载会话'),
                              liveRegion: true,
                              child: const MozeChatSkeleton(),
                            )
                          : _messages.isEmpty && !waiting && _turn.text.isEmpty
                              ? (_error != null
                                  ? Center(
                                      child: SingleChildScrollView(
                                        padding: const EdgeInsets.all(24),
                                        child: Column(
                                          mainAxisSize: MainAxisSize.min,
                                          children: [
                                            AppIcon(Icons.cloud_off_outlined,
                                                size: 34, color: scheme.error),
                                            const SizedBox(height: 10),
                                            Text(
                                                _text(
                                                    context,
                                                    'This conversation could not be loaded.',
                                                    '这个对话暂时加载不了。'),
                                                textAlign: TextAlign.center),
                                            const SizedBox(height: 10),
                                            TextButton.icon(
                                                onPressed: () {
                                                  setState(() {
                                                    _error = null;
                                                    _loadedOnce = false;
                                                    _loadRetries = 0;
                                                  });
                                                  unawaited(_load());
                                                },
                                                icon: const AppIcon(
                                                    Icons.refresh),
                                                label: Text(_text(context,
                                                    'Try again', '重试'))),
                                          ],
                                        ),
                                      ),
                                    )
                                  : ChatEmptyWelcome(
                                      title: _title,
                                      avatar: _botProfile != null
                                          ? BotIdentity(
                                              bot: _botProfile!, size: 60)
                                          : null,
                                      subtitle: _text(
                                        context,
                                        'Type a message or start with a prompt below.',
                                        '输入消息，或从下方的示例开始。',
                                      ),
                                      onSelectPrompt: _promptAction,
                                    ))
                              : Stack(children: [
                                  NotificationListener<ScrollNotification>(
                                    onNotification: (notification) {
                                      if (notification.depth != 0) return false;
                                      if (notification
                                              is ScrollStartNotification &&
                                          notification.dragDetails != null) {
                                        _findGeneration++;
                                        _trackPhoneReading = true;
                                      }
                                      if (notification is ScrollEndNotification && _trackPhoneReading) {
                                        _trackPhoneReading = false;
                                        _rememberPhoneReading();
                                      }
                                      if (notification
                                              is ScrollUpdateNotification ||
                                          notification
                                              is ScrollEndNotification) {
                                        final m = notification.metrics;
                                        final nearBottom = m.extentBefore < 24;
                                        if (nearBottom != _followBottom.value) {
                                          if (nearBottom) {
                                            _scroll.forgetAnchor();
                                          }
                                          _followBottom.value = nearBottom;
                                        }
                                      }
                                      return false;
                                    },
                                    child: Align(
                                        alignment: Alignment.topCenter,
                                        child: ListView.builder(
                                          scrollCacheExtent: displayMessages.length >= 100 &&
                                                  defaultTargetPlatform == TargetPlatform.android
                                              ? const ScrollCacheExtent.pixels(120)
                                              : null,
                                          shrinkWrap:
                                              displayMessages.length <= 6,
                                          key:
                                              ValueKey('transcript:$_threadId'),
                                          controller: _scroll,
                                          reverse: true,
                                          padding: const EdgeInsets.fromLTRB(
                                              16, 14, 16, 14),
                                          itemCount: displayMessages.length + 1,
                                          findChildIndexCallback: (key) {
                                            if (key is! ValueKey<String>) {
                                              return null;
                                            }
                                            if (key.value == 'live-tail') {
                                              return 0;
                                            }
                                            final index =
                                                _visibleIndices[key.value];
                                            return index == null
                                                ? null
                                                : displayMessages.length -
                                                    index;
                                          },
                                          itemBuilder:
                                              (context, distanceFromEnd) {
                                            Widget rail(
                                                    Key key, Widget child) =>
                                                Center(
                                                  key: key,
                                                  child: ConstrainedBox(
                                                    constraints:
                                                        const BoxConstraints(
                                                            maxWidth: 760),
                                                    child: SizedBox(
                                                        width: double.infinity,
                                                        child: child),
                                                  ),
                                                );
                                            if (distanceFromEnd == 0) {
                                              return rail(
                                                const ValueKey('live-tail'),
                                                _MeasuredTail(
                                                    key: _liveKey,
                                                    child:
                                                        ValueListenableBuilder<
                                                            int>(
                                                      valueListenable:
                                                          _liveRevision,
                                                      builder: (_, revision,
                                                              child) =>
                                                          _liveTail(
                                                              current,
                                                              tailMessage,
                                                              tailSuperBrainRunning),
                                                    )),
                                              );
                                            }
                                            final index =
                                                displayMessages.length -
                                                    distanceFromEnd;
                                            final item = displayMessages[index];
                                            final prev = index > 0
                                                ? displayMessages[index - 1]
                                                : null;
                                            final showHeader = prev == null ||
                                                '${prev['role'] ?? ''}'
                                                        .toLowerCase() ==
                                                    'user' ||
                                                prev['senderName'] !=
                                                    item['senderName'];
                                            final id = _rowId(item, index);
                                            if (_messageKeys.length >= 96) {
                                              _messageKeys.removeWhere((_,
                                                      key) =>
                                                  key.currentContext == null);
                                            }
                                            final key = _messageKeys
                                                .putIfAbsent(id, GlobalKey.new);
                                            return rail(
                                                ValueKey(id),
                                                MozeMessageArrival(
                                                  animate: _arrivals.remove(
                                                      '${item['id'] ?? ''}'),
                                                  child: GestureDetector(
                                                    key: key,
                                                    behavior: HitTestBehavior
                                                        .translucent,
                                                    onLongPressStart: (details) =>
                                                        _showMessageActions(
                                                            item,
                                                            details
                                                                .globalPosition),
                                                    onSecondaryTapDown: (details) =>
                                                        _showMessageActions(
                                                            item,
                                                            details
                                                                .globalPosition),
                                                    child: _message(item,
                                                        showHeader: showHeader),
                                                  ),
                                                ));
                                          },
                                        )),
                                  ),
                                  Positioned(
                                    right: 16,
                                    bottom: 12,
                                    child: ValueListenableBuilder<bool>(
                                      valueListenable: _followBottom,
                                      builder: (context, following, _) =>
                                          ChatScrollToBottomButton(
                                        visible: !following,
                                        streaming: _busy || _turn.text.isNotEmpty,
                                        onPressed: _returnToLatest,
                                      ),
                                    ),
                                  ),
                                ])),
              _composerBar(scheme, availableHeight: viewport.maxHeight),
            ]));
  }

  void _returnToLatest() {
    _findGeneration++;
    _scroll.forgetAnchor();
    _followBottom.value = true;
    if (!_scroll.hasClients) return;
    final target = _scroll.position.minScrollExtent;
    if (MediaQuery.disableAnimationsOf(context)) {
      _scroll.jumpTo(target);
    } else {
      unawaited(_scroll.animateTo(target,
          duration: const Duration(milliseconds: 165),
          curve: Curves.easeOutCubic));
    }
  }

  void _rememberPhoneReading() {
    if (defaultTargetPlatform != TargetPlatform.android || !_scroll.hasClients ||
        widget.groupId.isNotEmpty || _threadId == null) {
      return;
    }
    final visit = _draftEpoch;
    final thread = _threadId!;
    final start = _scroll.offset;
    final far = start + _scroll.position.viewportDimension;
    String? selected;
    var best = double.infinity;
    for (final row in _messageKeys.entries) {
      if (!row.key.startsWith('id:')) continue;
      final edge = _rowAnchor(row.value);
      if (edge != null && edge >= start && edge <= far && edge - start < best) {
        selected = row.key.substring(3);
        best = edge - start;
      }
    }
    final message = selected;
    if (message == null || _lastReadingMark == '$thread:$message') return;
    _lastReadingMark = '$thread:$message';
    unawaited(() async {
      try {
        final workspace = await _draftWorkspace;
        if (!_currentDraft(visit) || _threadId != thread || workspace != 'local') return;
        await _native.invokeMethod<bool>('rememberLocalPhoneReadingAnchor', {
          'botId': widget.botId, 'threadId': thread, 'messageId': message,
        });
      } catch (_) { /* A local bookmark is best effort; no new retries. */ }
    }());
  }

  void _holdReadingPosition({bool liveOnly = false}) {
    if (_followBottom.value || !_scroll.hasClients) return;
    if (liveOnly) {
      // An unmounted tail costs no layout and needs no compensation.
      if (_liveKey.currentContext != null) _scroll.remember(_liveKey);
      return;
    }
    final pixels = _scroll.offset;
    for (final key in _messageKeys.values) {
      final end = _rowAnchor(key);
      if (end != null && end > pixels) {
        _scroll.remember(key, replaceLive: true);
        break;
      }
    }
  }

  Widget _liveTail(Map<String, Object?>? current, Map<String, Object?> tail,
      bool hasRunningReview) {
    if (_turn.text.isNotEmpty) {
      if (tail['role'] != 'user' && tail['text'] == _turn.text) {
        return const SizedBox.shrink();
      }
      return _message({
        'role': 'bot',
        'kind': 'text',
        'text': _turn.text,
        if (_turn.reasoning.isNotEmpty) 'reasoning': _turn.reasoning,
        if (_turn.reasoningMs != null) 'reasoningMs': _turn.reasoningMs,
        'streaming': true,
      });
    }
    if (!(_sending || _busy || current?['busy'] == true)) {
      return const SizedBox.shrink();
    }
    final opening = _turn.opening;
    final line = tail['role'] == 'user' && tail['id'] == opening?.messageId
        ? opening?.text
        : null;
    if (_turn.reasoning.isNotEmpty ||
        (_turn.busy && _turn.phase == 'thinking')) {
      return ThinkingBrainCapsule(
        reasoning: _turn.reasoning,
        elapsedMs: _turn.thinkingElapsedMs,
        elapsedProvider: () => _turn.thinkingElapsedMs,
        startedAtMs: _turn.reasoningStartedAt,
        opening: line,
        running: _turn.phase == 'thinking',
        showElapsed: _chatLayoutVisible('timer') &&
            (_turn.reasoningStartedAt != null || (_turn.reasoningMs ?? 0) > 0),
      );
    }
    return hasRunningReview
        ? const SizedBox.shrink()
        : _ChatOpeningStatus(text: line);
  }

  void _selectScreen(_ChatScreen screen, {String? url}) {
    final open = screen != _ChatScreen.chat;
    if (_pairOpen == open &&
        _screen == screen &&
        (url == null || url == _webUrl)) {
      return;
    }
    FocusManager.instance.primaryFocus?.unfocus();
    setState(() {
      _screen = screen;
      _pairOpen = open;
      if (open) {
        _pairedTool = screen;
        _visitedTools.add(screen);
      }
      if (url != null) _webUrl = url;
    });
    if (url != null && defaultTargetPlatform == TargetPlatform.android) {
      unawaited(_native.invokeMethod<void>(
          'setVirtualScreenActive', {'active': true, 'url': _webUrl}));
    }
  }

  void _onVirtualScreen(Map<String, Object?> request) {
    if (!mounted) return;
    final picker = _screenPickerContext;
    final pickerIsCurrent = picker != null &&
        picker.mounted &&
        ModalRoute.of(picker)?.isCurrent == true;
    if (ModalRoute.of(context)?.isCurrent == false && !pickerIsCurrent) return;
    final bot = request['botId'];
    final thread = request['threadId'];
    if (bot is String && bot.isNotEmpty && bot != widget.botId) return;
    if (thread is String && thread.isNotEmpty && thread != _threadId) return;

    final screen = request['open'] == false
        ? _ChatScreen.chat
        : _ChatScreen.fromName(request['tab'] ?? 'browser');
    if (screen == null) return;
    final address = request['url'];
    final url = screen == _ChatScreen.browser && address is String
        ? _browserUrl(address)
        : null;
    if (pickerIsCurrent) Navigator.of(picker).pop();
    _selectScreen(screen, url: url);
  }

  String? _browserUrl(String address) {
    final value = address.trim();
    if (value.isEmpty) return null;
    final withScheme = value.contains('://') ? value : 'https://$value';
    final uri = Uri.tryParse(withScheme);
    if (uri == null ||
        !uri.hasAuthority ||
        uri.host.isEmpty ||
        (uri.scheme != 'http' && uri.scheme != 'https')) {
      return null;
    }
    return uri.toString();
  }

  void _openWebUrl(String address) {
    final url = _browserUrl(address);
    if (url == null) {
      _notice(_text(context, 'Enter a valid web address', '请输入有效的网址'));
      return;
    }
    _selectScreen(_ChatScreen.browser, url: url);
  }

  Future<void> _pickScreen() async {
    if (_screenPickerOpen) return;
    _screenPickerOpen = true;
    FocusManager.instance.primaryFocus?.unfocus();
    try {
      final picked = await showModalBottomSheet<_ChatScreen>(
        context: context,
        showDragHandle: true,
        useSafeArea: true,
        builder: (sheetContext) {
          _screenPickerContext = sheetContext;
          final theme = Theme.of(sheetContext);
          return SafeArea(
            top: false,
            child: Padding(
              padding: const EdgeInsets.only(bottom: 14),
              child: Column(mainAxisSize: MainAxisSize.min, children: [
                Padding(
                  padding: const EdgeInsets.fromLTRB(16, 0, 12, 10),
                  child: Row(
                    children: [
                      const SizedBox(width: 48),
                      Expanded(
                        child: Text(
                          _text(sheetContext, 'Virtual screens', '虚拟屏'),
                          textAlign: TextAlign.center,
                          style: theme.textTheme.titleMedium,
                        ),
                      ),
                      if (_pairOpen)
                        TextButton.icon(
                          onPressed: () =>
                              Navigator.pop(sheetContext, _ChatScreen.chat),
                          icon: const AppIcon(Icons.close_fullscreen, size: 16),
                          label: Text(_text(sheetContext, 'Close', '关闭分屏')),
                        )
                      else
                        const SizedBox(width: 48),
                    ],
                  ),
                ),
                SingleChildScrollView(
                  scrollDirection: Axis.horizontal,
                  padding: const EdgeInsets.symmetric(horizontal: 16),
                  child: Row(
                    children: [
                      for (final tool in _ChatScreen.values.skip(1))
                        if (tool != _ChatScreen.board ||
                            _chatLayoutVisible('board'))
                          Padding(
                            padding: const EdgeInsets.only(right: 6),
                            child: SizedBox(
                              width: 64,
                              child: Column(
                                  mainAxisSize: MainAxisSize.min,
                                  children: [
                                    IconButton.filledTonal(
                                      tooltip: tool.label(sheetContext),
                                      isSelected:
                                          _pairOpen && _pairedTool == tool,
                                      icon: AppIcon(tool.icon),
                                      onPressed: () =>
                                          Navigator.pop(sheetContext, tool),
                                    ),
                                    Text(tool.label(sheetContext),
                                        maxLines: 1,
                                        overflow: TextOverflow.ellipsis,
                                        style: theme.textTheme.labelSmall),
                                  ]),
                            ),
                          ),
                      Padding(
                        padding: const EdgeInsets.only(right: 6),
                        child: SizedBox(
                          width: 64,
                          child: Column(
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              IconButton.filledTonal(
                                key: const ValueKey(
                                    'virtual-screen-remote-desktop'),
                                tooltip: _text(
                                    sheetContext, 'Remote desktop', '远程桌面'),
                                icon: const AppIcon(Icons.desktop_mac_outlined),
                                onPressed: () {
                                  Navigator.pop(sheetContext);
                                  unawaited(_openRemoteDesktopFromChat());
                                },
                              ),
                              Text(
                                _text(sheetContext, 'Desktop', '远程桌面'),
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: theme.textTheme.labelSmall,
                              ),
                            ],
                          ),
                        ),
                      ),
                    ],
                  ),
                ),
              ]),
            ),
          );
        },
      );
      if (mounted && picked != null) _selectScreen(picked);
    } finally {
      _screenPickerContext = null;
      _screenPickerOpen = false;
    }
  }

  Future<void> _openRemoteDesktopFromChat() async {
    try {
      final ws =
          await _native.invokeMapMethod<String, Object?>('getActiveWorkspace');
      final raw =
          await _native.invokeListMethod<Object?>('getComputerConnections');
      if (!mounted) return;
      final target = await chooseDesktopTarget(context, ws, _maps(raw));
      if (!mounted || target == null) return;
      await _openRemoteWindow(context, target);
    } on PlatformException catch (error) {
      if (mounted) {
        _notice(error.message ??
            _text(context, 'Could not open remote desktop.', '无法打开远程桌面。'));
      }
    } on MissingPluginException {
      if (mounted) {
        _notice(_text(context, 'Remote desktop is not supported on this host.',
            '当前宿主暂不支持远程桌面。'));
      }
    }
  }

  Future<void> _openDockThread(String botId, String threadId) async {
    if (!await openAndroidWindow(
            'chat', {'botId': botId, 'threadId': threadId}) &&
        mounted) {
      await Navigator.of(context).push<void>(MaterialPageRoute(
          builder: (_) => FlutterChatPage(botId: botId, threadId: threadId)));
    }
    if (mounted && defaultTargetPlatform == TargetPlatform.android) {
      unawaited(_native.invokeMethod<void>(
          'setVirtualScreenActive', {'active': true, 'url': _webUrl}));
    }
  }

  Widget _dockActivityPane() {
    final events = _messages
        .where((message) =>
            !_neverShowMessage(message) &&
            !isOrchestrationPrompt(
                '${message['role'] ?? ''}', '${message['text'] ?? ''}'))
        .toList();
    if (events.isEmpty) {
      return Center(
          child: Text(_text(context, 'No activity recorded', '暂无运行活动')));
    }
    return ListView.builder(
        padding: const EdgeInsets.fromLTRB(8, 8, 8, 12),
        itemCount: events.length,
        itemBuilder: (context, index) => _messageDetail(events[index]));
  }

  void _jumpToMessage(String id) {
    _selectScreen(_ChatScreen.chat);
    final generation = ++_findGeneration;
    final epoch = _draftEpoch;
    final key = 'id:$id';
    _scroll.forgetAnchor();
    // Variable heights make a single index * mean-size jump unreliable. Refine
    // against the currently mounted sliver after each frame, never rendering
    // the full conversation or overriding a new search / user drag.
    void seek(int attempt) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (!_currentDraft(epoch) ||
            generation != _findGeneration ||
            !_scroll.hasClients) {
          return;
        }
        final target = _messageKeys[key]?.currentContext;
        if (target != null) {
          unawaited(Scrollable.ensureVisible(target,
              alignment: .35,
              duration: MediaQuery.disableAnimationsOf(context)
                  ? Duration.zero
                  : const Duration(milliseconds: 180)));
          return;
        }
        final index = _visibleIndices[key];
        if (index == null || attempt >= 10) return;
        final viewport = _scroll.position;
        final length = _filteredMessages.length;
        final estimate =
            (viewport.maxScrollExtent + viewport.viewportDimension) /
                math.max(1, length);
        var nearest = length + 1;
        double? relative;
        for (final entry in _messageKeys.entries) {
          final row = _visibleIndices[entry.key];
          final end = _rowAnchor(entry.value);
          if (row == null || end == null || (row - index).abs() >= nearest) {
            continue;
          }
          nearest = (row - index).abs();
          relative =
              end + (row - index) * estimate - viewport.viewportDimension / 2;
        }
        final next = (relative ?? (length - index) * estimate)
            .clamp(viewport.minScrollExtent, viewport.maxScrollExtent);
        _scroll.jumpTo(next);
        seek(attempt + 1);
        WidgetsBinding.instance.scheduleFrame();
      });
    }

    seek(0);
    WidgetsBinding.instance.scheduleFrame();
  }

  Widget _message(Map<String, Object?> item, {bool showHeader = true}) {
    final role = '${item['role'] ?? 'bot'}';
    final kind = '${item['kind'] ?? 'text'}';
    final text = '${item['text'] ?? ''}'.trim();
    if (role == 'user' &&
        text.startsWith('[From OpenMausBot') &&
        text.toLowerCase().contains('retry')) {
      return Padding(
          padding: const EdgeInsets.symmetric(vertical: 4),
          child: Text(text,
              style: Theme.of(context).textTheme.bodySmall?.copyWith(
                  color: Theme.of(context).colorScheme.onSurfaceVariant)));
    }
    if (text.startsWith('[digest]') || kind == 'digest') {
      // Routines and recovery report failures as digests; keep them a one-line
      // diagnostic with details behind a disclosure instead of a wall of text.
      final firstLine = text
          .split('\n')
          .first
          .trim()
          .replaceFirst(RegExp(r'^\[digest\]\s*[\u00b7:|-]?\s*'), '')
          .trim();
      final failed = text.toLowerCase().contains('failed') ||
          text.toLowerCase().contains('error');
      final scheme = Theme.of(context).colorScheme;
      return Padding(
        padding: const EdgeInsets.symmetric(vertical: 4),
        child: Card(
          margin: EdgeInsets.zero,
          color: SurfaceLevel.card.colorOf(scheme),
          child: ExpansionTile(
            dense: true,
            leading: AppIcon(failed ? Icons.error_outline : Icons.notes,
                size: 20,
                color: failed ? scheme.error : scheme.onSurfaceVariant),
            title: Text(
                firstLine.length > 120
                    ? '${firstLine.substring(0, 117)}…'
                    : firstLine,
                maxLines: 2,
                overflow: TextOverflow.ellipsis),
            subtitle: Text(_text(context, 'Run summary', '运行摘要')),
            children: [
              Padding(
                  padding: const EdgeInsets.fromLTRB(16, 0, 16, 16),
                  child: ChatMarkdown(data: text)),
            ],
          ),
        ),
      );
    }
    final appData = item['app'] is Map
        ? Map<String, Object?>.from(item['app'] as Map)
        : null;
    if (kind == 'app' && appData != null) {
      return AppMessageCard(
        key: ValueKey('app-${item['id'] ?? ''}'),
        messageId: '${item['id'] ?? ''}',
        threadId: _threadId ?? widget.threadId ?? '',
        app: appData,
        fallbackText: text,
        onOpenExternal: _openIuiHtmlFromChat,
      );
    }
    final toolMap = item['tool'] is Map
        ? Map<String, Object?>.from(item['tool'] as Map)
        : null;
    final superBrain = toolMap?['superBrain'];
    if (superBrain is Map) {
      return SuperBrainStatusCapsule(
        key: ValueKey('super-brain-${item['id'] ?? ''}'),
        activity: Map<String, Object?>.from(superBrain),
        onTap: () => unawaited(
            _showSuperBrainDetails(Map<String, Object?>.from(superBrain))),
      );
    }
    if (kind == 'activity' || item['toolSummary'] != null || toolMap != null) {
      // Work log lines, not chat bubbles: a card per tool call turned the
      // transcript into a wall of tiles once "Show tools and notices" was on.
      final rawSummary = item['toolSummary'] ??
          toolMap?['summary'] ??
          toolMap?['stepTitle'] ??
          toolMap?['label'] ??
          toolMap?['name'] ??
          item['toolName'];
      final summary =
          '${rawSummary ?? (text.isNotEmpty ? text : _text(context, 'Working', '工具正在运行'))}';
      final failed = item['toolError'] == true || toolMap?['ok'] == false;
      final running = !failed && toolMap?['partial'] == true;
      final toolDetail = text.isNotEmpty
          ? text
          : [
              if (toolMap?['input'] != null &&
                  '${toolMap?['input']}'.trim().isNotEmpty)
                '${_text(context, 'Input', '输入')}:\n${toolMap?['input']}',
              if ((toolMap?['output'] ?? item['toolOutput']) != null &&
                  '${toolMap?['output'] ?? item['toolOutput']}'
                      .trim()
                      .isNotEmpty)
                '${_text(context, 'Output', '输出')}:\n${toolMap?['output'] ?? item['toolOutput']}',
            ].join('\n\n');
      final scheme = Theme.of(context).colorScheme;
      return InkWell(
        customBorder: AppShape.md,
        onTap: toolDetail.isEmpty
            ? null
            : () => _showActivityDetail(summary, toolDetail, failed: failed),
        child: ConstrainedBox(
          constraints: BoxConstraints(
              minHeight:
                  Theme.of(context).platform == TargetPlatform.macOS ? 34 : 48),
          child: Row(children: [
            AppIcon(
                failed
                    ? Icons.error_outline
                    : running
                        ? Icons.sync
                        : toolMap?['ok'] == true
                            ? Icons.check_circle_outline
                            : Icons.build_outlined,
                size: 17,
                color: failed
                    ? scheme.error
                    : running
                        ? scheme.primary
                        : scheme.onSurfaceVariant),
            const SizedBox(width: 8),
            Expanded(
                child: Text(summary.trim(),
                    maxLines: 2,
                    overflow: TextOverflow.ellipsis,
                    style: MozeStyle.metadata(context).copyWith(
                        color:
                            failed ? scheme.error : scheme.onSurfaceVariant))),
            if (toolDetail.isNotEmpty)
              AppIcon(Icons.chevron_right,
                  size: 14, color: scheme.onSurfaceVariant),
          ]),
        ),
      );
    }
    final cardData = item['card'];
    if (cardData is Map) {
      return _requestCard(item, Map<String, Object?>.from(cardData));
    }
    if (text.startsWith("This run didn't finish:")) {
      final scheme = Theme.of(context).colorScheme;
      return Padding(
        padding: const EdgeInsets.symmetric(vertical: 3),
        child: Material(
          color: scheme.errorContainer,
          shape: AppShape.md,
          child: ListTile(
            dense: true,
            leading:
                AppIcon(Icons.error_outline, size: 20, color: scheme.error),
            title: Text(
                _text(context, 'Could not complete this turn', '本轮未能完成'),
                style: Theme.of(context)
                    .textTheme
                    .labelLarge
                    ?.copyWith(color: scheme.onErrorContainer)),
            trailing: IconButton(
              tooltip: _text(context, 'Details', '详情'),
              onPressed: _showActivityInspector,
              icon: const AppIcon(Icons.info_outline),
            ),
          ),
        ),
      );
    }
    final diagnosticGroup = _maps(item['diagnosticGroup']);
    if (diagnosticGroup.isNotEmpty) {
      return Padding(
        padding: const EdgeInsets.symmetric(vertical: 4),
        child: Card(
          margin: EdgeInsets.zero,
          color: SurfaceLevel.card.colorOf(Theme.of(context).colorScheme),
          child: ExpansionTile(
            dense: true,
            leading: const AppIcon(Icons.info_outline, size: 20),
            title: Text(_text(context, 'Run details', '运行详情')),
            subtitle: Text(_text(
                context,
                '${diagnosticGroup.length} system notices',
                '${diagnosticGroup.length} 条运行提示')),
            children: [
              for (final detail in diagnosticGroup)
                Padding(
                  padding: const EdgeInsets.fromLTRB(16, 0, 16, 12),
                  child: MozeSelectableText('${detail['text'] ?? ''}'),
                ),
            ],
          ),
        ),
      );
    }
    if (item['diagnostic'] == true) {
      final firstLine = text.split('\n').first.trim();
      final summary = firstLine.length > 120
          ? '${firstLine.substring(0, 117)}…'
          : firstLine;
      return Padding(
        padding: const EdgeInsets.symmetric(vertical: 4),
        child: Card(
          margin: EdgeInsets.zero,
          color: SurfaceLevel.card.colorOf(Theme.of(context).colorScheme),
          child: ExpansionTile(
            dense: true,
            leading: const AppIcon(Icons.info_outline, size: 20),
            title: Text(summary, maxLines: 2, overflow: TextOverflow.ellipsis),
            subtitle: Text(_text(context, 'Run details', '运行详情')),
            children: [
              Padding(
                padding: const EdgeInsets.fromLTRB(16, 0, 16, 16),
                child: MozeSelectableText(text),
              ),
            ],
          ),
        ),
      );
    }
    final widgetData = item['widget'];
    if (widgetData is Map && widgetData['root'] is Map) {
      return Padding(
        padding: const EdgeInsets.symmetric(vertical: 6),
        child: FlutterIuiCard(
          messageId: '${item['id'] ?? ''}',
          root: Map<String, Object?>.from(widgetData['root'] as Map),
          rev: (widgetData['rev'] as num?)?.toInt() ?? 0,
          settledText: widgetData['settledText'] as String?,
          onPrompt: _promptAction,
          onOpenHtml: _openIuiHtmlFromChat,
          onPress: (ref, values) async {
            try {
              await _native.invokeMethod<String>('pressChatWidget', {
                ..._ids,
                'messageId': item['id'],
                'ref': ref,
                'rev': (widgetData['rev'] as num?)?.toInt() ?? 0,
                'values': values,
              });
            } on PlatformException catch (error) {
              _notice(error.message ?? 'Action could not be sent.');
            }
          },
        ),
      );
    }
    final attachments = _maps(item['attachments']);
    if (text.isEmpty && attachments.isEmpty) return const SizedBox.shrink();
    final isUser = role == 'user';
    final isStreaming = item['streaming'] == true;
    final msgId = '${item['id'] ?? ''}';
    final execution = item['mozeExecution'];
    final humanizedMeta = item['humanized'];
    final isHumanized = humanizedMeta is Map &&
        '${humanizedMeta['originalText'] ?? ''}'.trim().isNotEmpty;
    final isStreamingHumanize =
        humanizedMeta is Map && humanizedMeta['streaming'] == true;
    final showingOriginal = isHumanized &&
        msgId.isNotEmpty &&
        _showOriginalMessageIds.contains(msgId);
    final rawDisplay =
        showingOriginal ? '${humanizedMeta['originalText']}' : text;
    final displayedText =
        isUser ? text : _localizeDefaultGreeting(context, rawDisplay);
    final hasRichCard = _hasRichCardContent(displayedText);
    final color = Theme.of(context).colorScheme;
    final senderLabel = '${item['senderName'] ?? ''}'.trim();
    Widget attachmentTile(Map<String, Object?> attachment) => Padding(
        padding: EdgeInsets.only(top: displayedText.isEmpty ? 0 : 6),
        child: _TranscriptAttachment(
            attachment: attachment,
            preview: () => unawaited(_showTranscriptPreview(attachment))));
    if (isUser) {
      return LayoutBuilder(builder: (context, bounds) {
        final narrow = bounds.maxWidth < 340;
        final padding = narrow ? 11.0 : 14.0;
        return Padding(
          padding: const EdgeInsets.symmetric(vertical: 7),
          child: Row(mainAxisAlignment: MainAxisAlignment.end, children: [
            if (displayedText.isNotEmpty && bounds.maxWidth >= 190)
              Builder(
                  builder: (anchor) => IconButton(
                        tooltip: _text(context, 'Message actions', '消息操作'),
                        key: ValueKey('message-actions:$msgId'),
                        color: color.onSurfaceVariant,
                        onPressed: () {
                          final box = anchor.findRenderObject();
                          if (box is RenderBox && box.attached) {
                            unawaited(_showMessageActions(
                                item,
                                box.localToGlobal(
                                    box.size.center(Offset.zero))));
                          }
                        },
                        icon: const AppIcon(Icons.more_horiz, size: 18),
                      )),
            Flexible(
                child: ConstrainedBox(
              constraints: BoxConstraints(
                  maxWidth:
                      math.min(bounds.maxWidth * (narrow ? .90 : .82), 560)),
              child: DecoratedBox(
                decoration: ShapeDecoration(
                  color: Color.alphaBlend(
                      color.primary.withValues(
                          alpha:
                              color.brightness == Brightness.dark ? .18 : .09),
                      SurfaceLevel.card.colorOf(color)),
                  shape: const RoundedSuperellipseBorder(
                      borderRadius: BorderRadius.only(
                          topLeft: Radius.circular(AppCorner.lg),
                          topRight: Radius.circular(AppCorner.lg),
                          bottomLeft: Radius.circular(AppCorner.lg),
                          bottomRight: Radius.circular(AppCorner.sm))),
                ),
                child: Padding(
                  padding:
                      EdgeInsets.symmetric(horizontal: padding, vertical: 9),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      if (displayedText.isNotEmpty)
                        if (hasRichCard)
                          _intelligenceFence(displayedText, item)
                        else
                          ChatMarkdown(data: displayedText, compact: true),
                      for (final attachment in attachments)
                        attachmentTile(attachment),
                    ],
                  ),
                ),
              ),
            )),
          ]),
        );
      });
    }
    return SizedBox(
      width: double.infinity,
      child: Padding(
        padding: EdgeInsets.only(top: showHeader ? 8 : 3, bottom: 3),
        child:
            Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
          if (execution is Map && execution['instanceId'] is String)
            Padding(
              padding: const EdgeInsets.only(bottom: 4),
              child: Text(
                [
                  if (execution['mode'] == 'local')
                    _text(context, 'Local', '本机'),
                  if (execution['mode'] == 'auto') _text(context, 'Auto', '自动'),
                  if (execution['mode'] == 'pinned')
                    _text(context, 'Pinned', '指定'),
                  execution['instanceId'],
                  if (execution['model'] is String) execution['model'],
                ].join(' · '),
                style: Theme.of(context).textTheme.labelSmall?.copyWith(
                      color: color.onSurfaceVariant,
                    ),
              ),
            ),
          if (showHeader && senderLabel.isNotEmpty && senderLabel != _title)
            Padding(
              padding: const EdgeInsets.only(bottom: 4),
              child: Text(senderLabel,
                  maxLines: 2,
                  overflow: TextOverflow.ellipsis,
                  style: MozeStyle.metadata(context)
                      .copyWith(fontWeight: FontWeight.w600)),
            ),
          if (_chatLayoutVisible('messages') &&
              '${item['reasoning'] ?? ''}'.trim().isNotEmpty)
            ThinkingBrainCapsule(
              reasoning: '${item['reasoning']}',
              elapsedMs: (item['reasoningMs'] as num?)?.toInt(),
              running: false,
              showElapsed: _chatLayoutVisible('timer'),
            ),
          if (displayedText.isNotEmpty)
            if (hasRichCard)
              _intelligenceFence(displayedText, item)
            else
              ChatMarkdown(data: displayedText, streaming: isStreaming),
          for (final attachment in attachments)
            Align(
                alignment: Alignment.centerLeft,
                child: attachmentTile(attachment)),
          if (!isStreaming && text.isNotEmpty)
            ChatMessageActionRow(
              text: displayedText,
              onReply: () => _quoteMessage(item),
              onRetry: msgId.isEmpty
                  ? null
                  : () {
                      final prompt = _previousPrompt(item);
                      if (prompt == null) {
                        _notice(_text(context, 'No text prompt for this reply.',
                            '这条回复没有可重发的提问。'));
                      } else {
                        unawaited(_preparePrompt(prompt));
                      }
                    },
              humanizing: isStreamingHumanize ||
                  (msgId.isNotEmpty && _humanizingMessageIds.contains(msgId)),
              isHumanized: isHumanized,
              showingOriginal: showingOriginal,
              onHumanize: (!hasRichCard &&
                      msgId.isNotEmpty &&
                      (_threadId ?? '').isNotEmpty)
                  ? () => unawaited(_humanizeMessage(item))
                  : null,
              onToggleOriginal: isHumanized
                  ? () => setState(() {
                        if (!_showOriginalMessageIds.remove(msgId)) {
                          _showOriginalMessageIds.add(msgId);
                        }
                      })
                  : null,
            ),
        ]),
      ),
    );
  }

  Widget _requestCard(Map<String, Object?> message, Map<String, Object?> card) {
    final scheme = Theme.of(context).colorScheme;
    final options = (card['options'] as List?)
            ?.map((value) {
              if (value is Map) {
                return '${value['label'] ?? value['value'] ?? ''}';
              }
              return '$value';
            })
            .where((value) => value.isNotEmpty)
            .toList() ??
        const <String>[];
    final answered = '${card['answered'] ?? ''}'.trim().isNotEmpty ||
        card['dismissed'] == true ||
        card['expired'] == true ||
        card['stopped'] == true;
    final approval = '${card['tool'] ?? ''}'.isNotEmpty ||
        ((card['requestType'] == null || card['requestType'] == '') &&
            options.isEmpty);
    final title =
        '${card['title'] ?? (approval ? 'Approval needed' : 'A question for you')}';
    final rawDetail = '${card['subtitle'] ?? card['detail'] ?? ''}'.trim();
    final detail = rawDetail
        .replaceAll(
            '\n\nAdds one line to the prompt index; the body is read only when used.',
            '')
        .replaceAll(
            'Adds one line to the prompt index; the body is read only when used.',
            '')
        .trim();
    final cardId = '${message['id'] ?? card['requestId'] ?? title}';
    final isSkillCard = title.toLowerCase().contains('skill') ||
        '${card['requestType'] ?? ''}'.toLowerCase().contains('skill') ||
        '${card['tool'] ?? ''}' == 'stage_skill';

    if (answered) {
      final expanded = _expandedRequestCards.contains(cardId);
      final answeredText = '${card['answeredText'] ?? ''}'.trim();
      final textTheme = Theme.of(context).textTheme;
      return Padding(
        padding: const EdgeInsets.symmetric(vertical: 2),
        child: Material(
          color: SurfaceLevel.card.colorOf(scheme),
          shape: AppShape.md,
          child: InkWell(
            customBorder: AppShape.md,
            onTap: detail.isEmpty
                ? null
                : () => setState(() {
                      if (expanded) {
                        _expandedRequestCards.remove(cardId);
                      } else {
                        _expandedRequestCards.add(cardId);
                      }
                    }),
            child: ConstrainedBox(
              constraints: BoxConstraints(
                minHeight: Theme.of(context).platform == TargetPlatform.macOS
                    ? 36
                    : MozeStyle.touchTarget,
              ),
              child: Padding(
                padding:
                    const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
                child: MozeDisclosure(
                  expanded: expanded && detail.isNotEmpty,
                  headerBuilder: (context, phase) => Semantics(
                    expanded: detail.isEmpty ? null : expanded,
                    child: Column(
                      mainAxisSize: MainAxisSize.min,
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: [
                        Row(children: [
                          AppIcon(
                              isSkillCard
                                  ? Icons.auto_awesome_outlined
                                  : Icons.check_circle_outline,
                              size: 16,
                              color: isSkillCard
                                  ? scheme.primary
                                  : scheme.onSurfaceVariant),
                          const SizedBox(width: 8),
                          Expanded(
                              child: Text(title, style: textTheme.titleSmall)),
                          if (detail.isNotEmpty) ...[
                            const SizedBox(width: 4),
                            RotationTransition(
                              turns: Tween<double>(begin: 0, end: .5)
                                  .animate(phase),
                              child: AppIcon(Icons.expand_more,
                                  size: 18, color: scheme.onSurfaceVariant),
                            ),
                          ],
                        ]),
                        // A free-form answer can span paragraphs. Never let it
                        // compete with the title or disclosure for row width.
                        if (answeredText.isNotEmpty)
                          Padding(
                            padding: const EdgeInsetsDirectional.only(
                                start: 24, top: 4),
                            child: Text(answeredText,
                                style: textTheme.bodySmall
                                    ?.copyWith(color: scheme.onSurfaceVariant)),
                          ),
                      ],
                    ),
                  ),
                  child: SurfaceScope(
                    level: SurfaceLevel.card,
                    child: Padding(
                      padding: const EdgeInsets.only(top: 8),
                      child: ChatMarkdown(data: detail),
                    ),
                  ),
                ),
              ),
            ),
          ),
        ),
      );
    }

    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 4),
      child: Card(
          margin: EdgeInsets.zero,
          color: SurfaceLevel.card.colorOf(scheme),
          shape: AppShape.md,
          child: Padding(
              padding: const EdgeInsets.all(12),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Row(children: [
                    AppIcon(
                        isSkillCard
                            ? Icons.auto_awesome_outlined
                            : (approval
                                ? Icons.shield_outlined
                                : Icons.help_outline),
                        color: scheme.primary),
                    const SizedBox(width: 10),
                    Expanded(
                        child: Text(title,
                            style: Theme.of(context).textTheme.titleSmall)),
                  ]),
                  if (detail.isNotEmpty)
                    Padding(
                        padding: const EdgeInsets.only(top: 6),
                        child: SurfaceScope(
                            level: SurfaceLevel.card,
                            child: ChatMarkdown(data: detail))),
                  if (!answered && approval) ...[
                    const SizedBox(height: 12),
                    Wrap(spacing: 8, runSpacing: 6, children: [
                      ElasticPress(
                          child: FilledButton(
                              onPressed: () =>
                                  _respondCard(message, card, 'allow'),
                              child: Text(_text(context, 'Allow', '允许')))),
                      ElasticPress(
                          child: OutlinedButton(
                              onPressed: () => _respondCard(
                                  message, card, 'deny',
                                  answer: 'Denied by the user.'),
                              child: Text(_text(context, 'Deny', '拒绝')))),
                    ]),
                    if (card['allowKey'] != null ||
                        card['commandAllowlistCommand'] != null ||
                        card['allowSession'] == true)
                      ElasticPress(
                          child: TextButton(
                              onPressed: () => _respondCard(
                                  message, card, 'allow',
                                  always: card['allowKey'] == null &&
                                      card['commandAllowlistCommand'] == null &&
                                      card['allowSession'] == true,
                                  rememberCommand:
                                      card['commandAllowlistCommand'] != null),
                              child: Text(
                                  _text(context, 'Always allow', '始终允许')))),
                    if (widget.groupId.isEmpty)
                      ElasticPress(
                          child: TextButton(
                              onPressed: _stop,
                              child:
                                  Text(_text(context, 'Cancel turn', '取消本轮')))),
                  ],
                  if (!answered && !approval) ...[
                    for (final option in options)
                      Padding(
                          padding: const EdgeInsets.only(top: 6),
                          child: ElasticPress(
                              child: FilledButton.tonal(
                                  onPressed: () => _respondCard(
                                      message, card, 'answer', answer: option),
                                  child: Align(
                                      alignment: Alignment.centerLeft,
                                      child: Text(option))))),
                    if (card['fixedOptions'] != true)
                      _customCardAnswer(message, card),
                    if (widget.groupId.isEmpty &&
                        card['requestType'] == 'question')
                      ElasticPress(
                          child: TextButton(
                              onPressed: () => _dismissCard(message),
                              child: Text(_text(context, 'Not now', '暂不回答')))),
                  ],
                ],
              ))),
    );
  }

  Widget _customCardAnswer(
      Map<String, Object?> message, Map<String, Object?> card) {
    var custom = '';
    return StatefulBuilder(
        builder: (context, setLocal) => Padding(
            padding: const EdgeInsets.only(top: 8),
            child: Row(children: [
              Expanded(
                  child: TextField(
                      onChanged: (value) {
                        custom = value;
                        setLocal(() {});
                      },
                      decoration: InputDecoration(
                          hintText: _text(context, 'Your answer', '输入回答')),
                      onSubmitted: (value) {
                        if (value.trim().isNotEmpty) {
                          unawaited(_respondCard(message, card, 'answer',
                              answer: value.trim()));
                        }
                      })),
              ElasticPress(
                  child: IconButton.filledTonal(
                      onPressed: custom.trim().isEmpty
                          ? null
                          : () => _respondCard(message, card, 'answer',
                              answer: custom.trim()),
                      icon: const AppIcon(Icons.send))),
            ])));
  }

  bool _chatLayoutVisible(String id) =>
      MozeLayoutStore.shared.config.pages['chat']?.firstWhere(
          (row) => row['id'] == id,
          orElse: () => <String, Object?>{'visible': true})['visible'] !=
      false;

  Map<String, Widget> _chatToolbarActions(
          bool inChat, Map<String, Object?>? current,
          {required bool compact, required bool collapsed}) =>
      {
        'virtualScreens': IconButton(
          key: const ValueKey('chat-toolbar-virtual-screens'),
          tooltip: _text(context, 'Virtual screens', '虚拟屏'),
          visualDensity: VisualDensity.compact,
          constraints: const BoxConstraints(minWidth: 36, minHeight: 38),
          padding: EdgeInsets.zero,
          onPressed: () => unawaited(_pickScreen()),
          icon: const AppIcon(Icons.space_dashboard_outlined),
        ),
        if (inChat &&
            (_threads.where((thread) => thread['archived'] != true).length >
                    1 ||
                _threads.any((thread) => thread['archived'] == true)))
          'threads': PopupMenuButton<String>(
            key: const ValueKey('chat-toolbar-threads'),
            popUpAnimationStyle: MozeMotion.style(context),
            tooltip: _text(context, 'Conversations', '会话'),
            icon: const AppIcon(Icons.forum_outlined),
            padding: EdgeInsets.zero,
            constraints: const BoxConstraints(minWidth: 36, minHeight: 38),
            onSelected: (id) {
              if (id == '__archived__') {
                unawaited(_showArchivedThreads());
                return;
              }
              unawaited(_switchThread(id));
            },
            itemBuilder: (context) {
              final open =
                  _threads.where((thread) => thread['archived'] != true);
              final archived =
                  _threads.where((thread) => thread['archived'] == true).length;
              return [
                ...open.map((thread) => PopupMenuItem<String>(
                      value: '${thread['threadId']}',
                      child: Text(
                          _localizeThreadTitle(context, thread['title']),
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis),
                    )),
                if (archived > 0)
                  PopupMenuItem<String>(
                    value: '__archived__',
                    child: Text(_text(
                        context,
                        'Archived conversations ($archived)',
                        '已归档会话（$archived）')),
                  ),
              ];
            },
          ),
        if (inChat)
          'newThread': IconButton(
            key: const ValueKey('chat-toolbar-new-thread'),
            tooltip: _text(context, 'New conversation', '新建会话'),
            visualDensity: VisualDensity.compact,
            constraints: const BoxConstraints(minWidth: 36, minHeight: 38),
            padding: EdgeInsets.zero,
            onPressed: _newThread,
            icon: const AppIcon(Icons.add_comment_outlined),
          ),
        if (inChat)
          'threadActions': IconButton(
            key: const ValueKey('chat-toolbar-thread-actions'),
            tooltip: _text(context, 'Conversation actions', '会话操作'),
            icon: const AppIcon(Icons.edit_note_outlined),
            onPressed: current == null
                ? null
                : () => unawaited(_showThreadActions(current)),
          ),
        if (inChat)
          'tools': PopupMenuButton<String>(
            key: const ValueKey('chat-toolbar-tools'),
            popUpAnimationStyle: MozeMotion.style(context),
            tooltip: _text(context, 'Chat tools', '聊天工具'),
            icon: const AppIcon(Icons.more_vert),
            onSelected: (value) {
              if (value == 'newThread') unawaited(_newThread());
              if (value.startsWith('switch:')) {
                unawaited(_switchThread(value.substring(7)));
              }
              if (value == '__archived__') unawaited(_showArchivedThreads());
              if (value == 'virtualScreens') unawaited(_pickScreen());
              if (value == 'threadActions') {
                unawaited(_showThreadActions(current));
              }
              if (value == 'board') _selectScreen(_ChatScreen.board);
              if (value == 'remoteDesktop') {
                unawaited(_openRemoteDesktopFromChat());
              }
              if (value == 'activity') {
                unawaited(_setShowToolCalls(!_showToolCalls));
              }
              if (value == 'inspector') _showActivityInspector();
              if (value == 'find') _showFindInConversation();
              if (value == 'layout') unawaited(_editChatLayout());
            },
            itemBuilder: (context) => [
              if (collapsed && _chatLayoutVisible('newThread'))
                PopupMenuItem<String>(
                    value: 'newThread',
                    child: Text(_text(context, 'New conversation', '新建会话'))),
              if (_chatLayoutVisible('virtualScreens'))
                PopupMenuItem<String>(
                    value: 'virtualScreens',
                    child: Text(_text(context, 'Virtual screens', '虚拟屏'))),
              if (compact && _chatLayoutVisible('threadActions'))
                PopupMenuItem<String>(
                    value: 'threadActions',
                    child:
                        Text(_text(context, 'Conversation actions', '会话操作'))),
              if (_chatLayoutVisible('board'))
                PopupMenuItem<String>(
                    value: 'board',
                    child: Text(_text(context, 'Open board', '打开画板'))),
              PopupMenuItem<String>(
                  value: 'remoteDesktop',
                  child: Row(children: [
                    const AppIcon(Icons.desktop_mac_outlined, size: 18),
                    const SizedBox(width: 8),
                    Flexible(
                        child: Text(_text(context, 'Remote desktop', '远程桌面'))),
                  ])),
              CheckedPopupMenuItem<String>(
                  value: 'activity',
                  checked: _showToolCalls,
                  child: Text(
                      _text(context, 'Show tools and notices', '显示工具与运行提示'))),
              PopupMenuItem<String>(
                  value: 'inspector',
                  child: Text(_text(context, 'Conversation activity', '会话活动'))),
              PopupMenuItem<String>(
                  value: 'find',
                  child:
                      Text(_text(context, 'Find in conversation', '在会话中查找'))),
              PopupMenuItem<String>(
                  value: 'layout',
                  child: Text(_text(context, 'Edit chat layout', '编辑聊天布局'))),
              if (collapsed &&
                  _chatLayoutVisible('threads') &&
                  _threads.isNotEmpty) ...[
                const PopupMenuDivider(),
                for (final thread
                    in _threads.where((row) => row['archived'] != true))
                  PopupMenuItem<String>(
                      value: 'switch:${thread['threadId']}',
                      child: Text(
                          _localizeThreadTitle(context, thread['title']),
                          maxLines: 2,
                          overflow: TextOverflow.ellipsis)),
                if (_threads.any((row) => row['archived'] == true))
                  PopupMenuItem<String>(
                      value: '__archived__',
                      child: Text(
                          _text(context, 'Archived conversations', '已归档会话'))),
              ],
            ],
          ),
        if (inChat)
          'board': IconButton(
            key: const ValueKey('chat-toolbar-board'),
            tooltip: _text(context, 'Open board', '打开画板'),
            visualDensity: VisualDensity.compact,
            constraints: const BoxConstraints(minWidth: 36, minHeight: 38),
            padding: EdgeInsets.zero,
            onPressed: () => _selectScreen(_ChatScreen.board),
            icon: const AppIcon(Icons.dashboard_customize_outlined),
          ),
      };

  Future<void> _editChatLayout() async {
    await Navigator.of(context).push<void>(MaterialPageRoute(
      builder: (_) => const MozeLayoutEditorPage(
        pageId: 'chat',
        lockedIds: {'composerField', 'sendAction'},
      ),
    ));
    if (mounted) setState(() {});
  }

  void _setComposer(VoidCallback body) {
    if (mounted) setState(body);
  }
}
