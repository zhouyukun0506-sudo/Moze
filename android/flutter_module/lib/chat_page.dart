part of 'main.dart';

class FlutterChatPage extends StatefulWidget {
  const FlutterChatPage(
      {this.botId = '',
      this.groupId = '',
      this.threadId,
      this.initialTool,
      this.initialUrl,
      this.initialMessageId,
      this.initialSearchQuery,
      this.initialReadingAnchor,
      this.initialReadingFraction,
      this.onReadingPosition,
      this.onInputActivity,
      this.resumeScope,
      this.onLeave,
      this.embedded = false,
      this.onToggleSidebar,
      this.awayChangesController,
      super.key});
  final String botId;
  final String groupId;
  final String? threadId;

  /// A message to locate after the first snapshot loads. This may be outside
  /// the newest page of history; the page loads around it and highlights it.
  final String? initialMessageId;

  /// The search term that led here, when opened from search results.
  final String? initialSearchQuery;

  /// Optional reading scene restored after the first snapshot: a stable
  /// message anchor and/or progress fraction (0 = oldest, 1 = latest). When
  /// [initialMessageId] is also present, the explicit search target wins.
  final String? initialReadingAnchor;
  final double? initialReadingFraction;

  /// Reports the visible reading anchor and fraction so the workspace resume
  /// controller can persist the live position before leaving/switching.
  final void Function(String? messageId, double fraction)? onReadingPosition;

  /// Called when the person changes the composer (typing, IME composition,
  /// attachments) so older asynchronous restores or drafts are fenced off.
  final VoidCallback? onInputActivity;

  /// Workspace scope captured for [onLeave]; main passes its active scope so a
  /// closing chat is never persisted under a workspace that just changed.
  final String? resumeScope;

  /// Emitted once when this chat page is disposed with its final identity and
  /// reading position. Never sends, approves or modifies the conversation.
  final void Function(MozeChatLeaving leaving)? onLeave;

  /// A virtual screen to show on arrival (e.g. `browser` when the agent opens
  /// a page), and the URL that screen should load.
  final String? initialTool;
  final String? initialUrl;

  /// When true, renders inline inside [HomeShell]'s wide workspace pane
  /// instead of pushing a standalone full-screen route.
  final bool embedded;
  final VoidCallback? onToggleSidebar;

  /// Optional injected away-changes controller; falls back to [AwayChangesScope]
  /// above the page or a page-owned controller wrapping the shared ledger.
  final AwayChangesController? awayChangesController;

  /// The chat screen currently mounted, so the home shell can tell whether an
  /// agent request needs a new chat page.
  static ({String botId, String? threadId})? activeChat;

  /// Whether the currently open chat holds unsent text or attachments.
  static int activeDraftCount = 0;

  // Live composer/reading hooks for the workspace resume controller (507
  // items 13-17). The most recently mounted chat page is the active one.
  static final List<_FlutterChatPageState> _mountedStates =
      <_FlutterChatPageState>[];
  static _FlutterChatPageState? get _topState =>
      _mountedStates.isEmpty ? null : _mountedStates.last;
  static bool get activeComposing => _topState?._isComposing ?? false;
  static int get activeAttachmentCount =>
      _topState?._pendingAttachments.length ?? 0;
  static String get activeBotId => _topState?.widget.botId ?? '';
  static String get activeGroupId => _topState?.widget.groupId ?? '';
  static String? get activeThreadId => _topState?._threadId;
  static String? get activeReadingAnchor => _topState?._readingAnchorOut;
  static double get activeReadingFraction =>
      _topState?._readingFractionOut ?? 0;

  /// Persists the active chat's draft text and attachments before a switch.
  /// Resolves to false when the host rejected either write (or nothing is open).
  static Future<bool> saveActiveDraft() async {
    final state = _topState;
    if (state == null) return true;
    return state._saveDraftForSwitch();
  }

  @override
  State<FlutterChatPage> createState() => _FlutterChatPageState();
}

class _FlutterChatPageState extends State<FlutterChatPage>
    with WidgetsBindingObserver {
  final _composer = TextEditingController();
  final _composerFocus = FocusNode();
  bool _v070VoiceOpen = false;
  bool _v070ComposerSummaryExpanded = false;
  final _cameraThumbnail = GlobalKey();
  Object? _cameraAttachmentId;
  OverlayEntry? _cameraFlight;
  bool _cameraFlying = false;
  final _scroll = _TranscriptController();
  final _liveRevision = ValueNotifier<int>(0);
  final _liveKey = GlobalKey();
  final _iuiParseCache = <String, IuiIncrementalMessageCache>{};
  String? _retainedTurnId;
  bool _creatingThread = false;
  bool _modelPickerOpen = false;
  int _findGeneration = 0;
  String? _v070EvidenceSignature;
  bool _trackPhoneReading = false;
  String? _lastReadingMark;
  // Reading position restore + live anchor reporting (507 item 15, 602
  // items 07-11). The restore target stays separate from the last committed
  // reading position: programmatic alignment, first layout, keyboard metrics,
  // late image growth and rotation never overwrite the requested anchor, and
  // nothing is reported as a new saved position until the target has been laid
  // out and verified in the chat viewport.
  String? _resumeAnchorId;
  double _resumeFraction = 0;
  bool _readingRestorePending = false;
  bool _readingLocked = false;
  bool _readingRestoreVerified = false;
  bool _readingUnresolved = false;
  bool _readingAlignInFlight = false;
  int _readingRestoreGeneration = 0;
  String? _readingNotice;
  String? _readingAnchorOut;
  double _readingFractionOut = 0;
  bool _readingAlignScheduled = false;
  bool _isComposing = false;
  bool _offlineCachedReadOnly = false;
  String _lastNotifiedInputText = '';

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
  String? _resolvedWorkspaceScope;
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
  final Map<String, MozeAttachmentStatus> _attachmentStatuses = {};
  final Set<String> _chatIntakeIds = <String>{};
  MozeDeliveryLedger? _deliveryLedger;
  List<MozeDeliveryEntry> _threadDeliveryEntries = const [];
  List<Map<String, Object?>> _deliveryOutboxItems = const [];
  // Answer recovery (506 items 20-23): separate from delivery state above.
  AnswerStreamMerger? _recoveryMerger;
  AnswerRecoveryStatus? _recoveryStatus;
  bool _recoverySupported = true;
  bool _recoveryExplicitlyUnsupported = false;
  bool _recoveryResyncing = false;
  bool _recoveryContinuing = false;
  bool _recoveryQueryInFlight = false;
  bool _localStopRequested = false;
  String? _recoveryDismissedKey;
  String _recoveryPartial = '';
  String? _recoveryNotice;
  String? _recoveryContinueId;
  String? _recoveryContinueSourceTurnId;
  String? _recoveryTargetSendId;
  String? _recoveryTargetMessageId;
  int _recoveryGeneration = 0;
  String? _highlightedMessageId;
  String? _carryHighlightMessageId;
  String? _carryHighlightExcerpt;
  int? _carryHighlightStart;
  int _carryHighlightTick = 0;
  Timer? _carryHighlightTimer;
  Timer? _carryIntentTimer;
  final List<Map<String, Object?>> _pendingCarryIntents = [];
  Timer? _highlightTimer;
  bool _jumpLoading = false;
  bool _historyWindowActive = false;
  bool _historyHasMore = false;
  bool _historyLoadingOlder = false;
  String? _initialJumpThread;
  String? _pendingInitialMessageId;
  int _jumpLoadGeneration = 0;
  final Map<String, GlobalKey> _messageKeys = <String, GlobalKey>{};
  final Map<String, GlobalKey> _bubbleContentKeys = <String, GlobalKey>{};
  final Set<String> _humanizingMessageIds = <String>{};
  final Set<String> _revertingMessageIds = <String>{};
  final Set<String> _showOriginalMessageIds = <String>{};
  Map<String, Object?>? _replyTarget;
  final CarryAskStore _carryAskStore = CarryAskStore.shared;
  final ActionDraftStore _actionDraftStore = ActionDraftStore.shared;
  final AwayChangesController _ownedAwayController =
      AwayChangesController();
  late AwayChangesController _awayController;
  AwayChangesLedger get _awayLedger => _awayController.ledger;
  AwayChangeSummary? get _awaySummary => _awayController.summary;
  final Map<String, Map<String, Map<String, Object?>>> _carrySourceRowCache =
      <String, Map<String, Map<String, Object?>>>{};
  int _carryRefCounter = 0;
  Map<String, Object?> _fusion = {};
  String? _contextUsage;
  String? _modelInstanceId;
  String? _modelId;
  String? _modelVariant;
  String? _modelEffort;
  final Map<String, String> _modelLabels = {};
  Future<void>? _modelCatalogRequest;
  bool _modelCatalogAttempted = false;
  bool _modelCatalogLoaded = false;
  final ValueNotifier<int> _modelLabelRevision = ValueNotifier(0);
  bool _goalMode = false;
  // 0.6.0 feature state (F1-F6, UI 1-10, D05).
  String? _activeDocId;
  String? _activeDocVersionId;
  MozeCompareSessionState? _compareSession;
  bool _attachContextFolder = true;
  int _forkClientSeq = 0;
  final Map<String, String> _pendingForkClientIds = <String, String>{};
  String? _returnToDocId;
  int? _returnToDocParagraph;
  final List<String> _recentBranchThreadIds = <String>[];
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
  int _bottomPinGeneration = 0;
  Timer? _bottomPinTimer;
  bool _bottomPinOnNextLoad = false;
  final _composerCollapsed = ValueNotifier<bool>(false);
  final _topChromeHeight = ValueNotifier<double>(64.0);
  final _bottomExpandedHeight = ValueNotifier<double>(80.0);
  final _bottomCollapsedHeight = ValueNotifier<double>(64.0);
  bool _immersiveMobileActive = false;
  bool _showToolCalls = false;
  // Odd revisions denote a pending write. A snapshot started before or
  // during a write may carry an older value, even if it arrives last.
  int _toolPreferenceRevision = 0;
  final Set<String> _expandedRequestCards = <String>{};
  late ChatStreamBuffer _turn;
  LiveAnswerTracker? _liveTracker;
  int _lastLiveStructuralRevision = -1;
  int _lastLiveTrackerRevision = -1;
  final Map<String, int> _sseRowArrivalSeq = <String, int>{};
  int _sseArrivalCounter = 0;
  Timer? _postTurnLoadTimer;
  int _loadGeneration = 0;
  // 509: first-open recovery follows the real service state. The native bridge
  // may wait for the local harness before reading its snapshot; these fields
  // bound the total wait, coalesce wake-ups and cancel on dispose.
  static const _initialOpenTimeout = Duration(seconds: 35);
  DateTime? _initialOpenDeadline;
  Timer? _initialDeadlineTimer;
  Timer? _initialRetryTimer;
  bool _initialSettled = false;
  bool _initialLoadInProgress = false;
  bool _initialWake = false;
  int _initialRetryCount = 0;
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
    WidgetsBinding.instance.addObserver(this);
    final initial = widget.initialMessageId?.trim();
    _pendingInitialMessageId = initial != null &&
            initial.isNotEmpty &&
            initial.length <= 200 &&
            !RegExp(r'[\x00-\x1f\x7f]').hasMatch(initial)
        ? initial
        : null;
    final initialAnchor = widget.initialReadingAnchor?.trim();
    final cleanAnchor = initialAnchor != null &&
            initialAnchor.isNotEmpty &&
            initialAnchor.length <= 200 &&
            !RegExp(r'[\x00-\x1f\x7f]').hasMatch(initialAnchor)
        ? initialAnchor
        : null;
    final rawFraction = widget.initialReadingFraction;
    final cleanFraction = rawFraction != null && rawFraction.isFinite
        ? rawFraction.clamp(0.0, 1.0).toDouble()
        : 0.0;
    if (_pendingInitialMessageId == null &&
        (cleanAnchor != null || cleanFraction > 0)) {
      _resumeAnchorId = cleanAnchor;
      _resumeFraction = cleanFraction;
      _readingRestorePending = true;
    }
    FlutterChatPage._mountedStates.add(this);
    MozeOpenProcessTrace.instance.startIfNeeded(MozeOpenSource.attention);
    MozeOpenProcessTrace.instance.mark(MozeOpenProcessPhase.route);
    MozeOpenProcessTrace.instance.mark(MozeOpenProcessPhase.workspace);
    _draftWorkspace = _currentDraftWorkspace();
    unawaited(_draftWorkspace.then((scope) {
      if (!mounted || scope == null || scope.isEmpty) return;
      if (widget.resumeScope == null && scope != _resolvedWorkspaceScope) {
        setState(() => _resolvedWorkspaceScope = scope);
        MozeV070IntakeController.shared.setWorkspace(_activeWorkspaceScope);
      }
    }));
    unawaited(_loadDraft());
    // Subscribe before the first snapshot so a service-ready signal that
    // arrives during a slow read can wake it, and a signal that arrived early
    // is still observed by the retry deadline rather than lost.
    if (_threadId?.isNotEmpty == true) _connectEvents(_threadId!);
    _beginInitialOpen();
    _composer.addListener(_saveDraftSoon);
    _composerFocus.addListener(_onComposerFocusChanged);
    MozeCompareStagingController.shared.addListener(_onV060StoreChanged);
    MozeContextFolderStore.shared.addListener(_onV060StoreChanged);
    MozeEditableDocStore.shared.addListener(_onV060StoreChanged);
    MozeContinuationController.shared.addListener(_onV060StoreChanged);
    MozeFollowUpReminderStore.shared.addListener(_onV060StoreChanged);
    MozeV070IntakeController.shared.addListener(_onV060StoreChanged);
    _carryAskStore.addListener(_onCarryAskStoreChanged);
    MozePrivacyExclusions.shared.addListener(_onPrivacyForCarry801);
    unawaited(_carryAskStore.ensureLoaded());
    unawaited(_actionDraftStore.ensureLoaded());
    _awayController =
        widget.awayChangesController ?? _ownedAwayController;
    _awayController.addListener(_onAwayControllerChanged);
    unawaited(_awayController.restore().then((_) {
      if (mounted) setState(_recomputeAwayChanges);
    }));
    MozeV070IntakeController.shared
      ..setWorkspace(_activeWorkspaceScope)
      ..init(workspace: _activeWorkspaceScope);
    unawaited(MozeCompareStagingController.shared.ensureLoaded());
    unawaited(
        MozeContextFolderStore.shared.ensureLoaded(_activeWorkspaceScope));
    unawaited(MozeEditableDocStore.shared.loadWorkspace(_activeWorkspaceScope));
    unawaited(MozeFollowUpReminderStore.shared.ensureLoaded());
    _virtualScreens = _virtualScreenRequests.stream.listen(_onVirtualScreen);
    if (defaultTargetPlatform == TargetPlatform.android) {
      unawaited(_native.invokeMethod<void>(
          'setVirtualScreenActive', {'active': true, 'url': _webUrl}));
    }
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed && mounted) {
      if (_pendingAttachments.isNotEmpty) {
        unawaited(_validateDraftAttachments());
      }
      // Task 18: Refresh continuation inbox only when foreground, authorized,
      // and there is pending handoff work to verify.
      final hasPending = MozeContinuationController.shared.lastStatus ==
              MozeContinuationUiStatus.waitingPeer ||
          MozeContinuationController.shared.lastStatus ==
              MozeContinuationUiStatus.needsVerify ||
          MozeContinuationController.shared.incomingPending.isNotEmpty;
      if (_activeWorkspaceScope != 'local' && hasPending) {
        unawaited(MozeContinuationController.shared.refreshInbox(
          workspaceScope: _activeWorkspaceScope,
          deviceId: _activeDeviceId,
        ));
      }
      // ④ 切回前台只重新汇总展示，绝不推进已读游标（切前台 ≠ 已读完）。
      setState(_recomputeAwayChanges);
    }
  }

  @override
  void didChangeMetrics() {
    if (_readingLocked && _resumeAnchorId != null && !_readingUnresolved) {
      _scheduleReadingRealign();
    }
  }

  void _onAwayControllerChanged() {
    if (mounted) setState(() {});
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final scoped = AwayChangesScope.maybeOf(context);
    final next =
        widget.awayChangesController ?? scoped ?? _ownedAwayController;
    if (!identical(next, _awayController)) {
      _awayController.removeListener(_onAwayControllerChanged);
      _awayController = next;
      _awayController.addListener(_onAwayControllerChanged);
      _recomputeAwayChanges();
    }
  }

  @override
  void dispose() {
    _awayController.removeListener(_onAwayControllerChanged);
    _ownedAwayController.dispose();
    WidgetsBinding.instance.removeObserver(this);
    _bottomPinTimer?.cancel();
    _postTurnLoadTimer?.cancel();
    _initialDeadlineTimer?.cancel();
    _initialRetryTimer?.cancel();
    _initialSettled = true;
    if (_threadId != null && _threadId!.isNotEmpty) {
      try {
        widget.onLeave?.call(MozeChatLeaving(
          scope: widget.resumeScope,
          botId: widget.botId,
          groupId: widget.groupId,
          threadId: _threadId,
          messageId: _readingAnchorOut,
          fraction: _readingFractionOut,
        ));
      } catch (e, st) {
          // Persisting the leaving scene is best effort and never blocks close.
          mozeLog.warn('chat_page', 'caught exception in chat_page.MozeChatLeaving', e, st);
        }
    }
    FlutterChatPage._mountedStates.remove(this);
    _readingRestoreGeneration++;
    _highlightTimer?.cancel();
    _carryHighlightTimer?.cancel();
    _carryIntentTimer?.cancel();
    _jumpLoadGeneration++;
    _eventSubscription?.cancel();
    _syncRetainedTurnId(null);
    _liveRevision.dispose();
    _modelLabelRevision.dispose();
    _followBottom.dispose();
    _composerCollapsed.dispose();
    _topChromeHeight.dispose();
    _bottomExpandedHeight.dispose();
    _bottomCollapsedHeight.dispose();
    _flushDraft();
    _draftEpoch++;
    _recoveryGeneration++;
    _composer.removeListener(_saveDraftSoon);
    _composerFocus.removeListener(_onComposerFocusChanged);
    MozeCompareStagingController.shared.removeListener(_onV060StoreChanged);
    MozeContextFolderStore.shared.removeListener(_onV060StoreChanged);
    MozeEditableDocStore.shared.removeListener(_onV060StoreChanged);
    MozeContinuationController.shared.removeListener(_onV060StoreChanged);
    MozeFollowUpReminderStore.shared.removeListener(_onV060StoreChanged);
    MozeV070IntakeController.shared.removeListener(_onV060StoreChanged);
    _carryAskStore.removeListener(_onCarryAskStoreChanged);
    MozePrivacyExclusions.shared.removeListener(_onPrivacyForCarry801);
    MozeV070VoiceService.shared.onLeaveComposer();
    _composer.dispose();
    _composerFocus.dispose();
    _disposeChatIntakes();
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
    if (mozeIsComposing(_composer.value)) return;
    _lastDraftText = text;
    _composer.value = TextEditingValue(
      text: text,
      selection: TextSelection.collapsed(offset: text.length),
    );
  }

  void _disposeChatIntakes() {
    if (_chatIntakeIds.isEmpty) return;
    final ids = List<String>.from(_chatIntakeIds);
    _chatIntakeIds.clear();
    for (final id in ids) {
      unawaited(MozeV070IntakeController.shared.dismiss(id));
    }
  }

  void _trackChatIntake(int epoch, String eventId) {
    if (!_currentDraft(epoch)) {
      unawaited(MozeV070IntakeController.shared.dismiss(eventId));
      return;
    }
    _chatIntakeIds.add(eventId);
  }

  void _leaveDraft() {
    _flushDraft();
    _draftEpoch++;
    _disposeChatIntakes();
    _snapshotBound = false;
    _textRevision = 0;
    _attachmentRevision = 0;
    _replaceDraftText('');
    _pendingAttachments = [];
    _attachmentStatuses.clear();
    FlutterChatPage.activeDraftCount = 0;
    _isComposing = false;
    _lastNotifiedInputText = '';
    _readingRestoreGeneration++;
    _readingRestorePending = false;
    _readingLocked = false;
    _readingRestoreVerified = false;
    _readingUnresolved = false;
    _readingAlignInFlight = false;
    _resumeAnchorId = null;
    _resumeFraction = 0;
    _readingNotice = null;
    _readingAnchorOut = null;
    _readingFractionOut = 0;
    _readingAlignScheduled = false;
    _highlightedMessageId = null;
    _highlightTimer?.cancel();
    _highlightTimer = null;
    _jumpLoading = false;
    _jumpLoadGeneration++;
    _historyWindowActive = false;
    _historyHasMore = false;
    _historyLoadingOlder = false;
    _pendingInitialMessageId = null;
    _initialJumpThread = null;
    _threadDeliveryEntries = const [];
    _deliveryOutboxItems = const [];
    _replyTarget = null;
    _v070ComposerSummaryExpanded = false;
    _sending = false;
    _followUpMode = null;
    _goalMode = false;
    _loadRetries = 0;
    _loadedOnce = false;
    _error = null;
    _engine = null;
    _followBottom.value = true;
    _composerCollapsed.value = false;
    _scrollOnNextLoad = true;
    _findGeneration++;
    _messageKeys.clear();
    _showOriginalMessageIds.clear();
    _expandedRequestCards.clear();
    _humanizingMessageIds.clear();
    _revertingMessageIds.clear();
    _arrivals.clear();
    _scroll.forgetAnchor();
    _filteredSource = null;
    _v070EvidenceSignature = null;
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
      // Text and attachments restore independently: a damaged attachment
      // record must never discard the text, and a text failure must not drop
      // valid attachments.
      String? text;
      Object? attachments;
      var textFailed = false;
      var attachmentsFailed = false;
      try {
        text = await _native.invokeMethod<String>('getChatDraft', args);
      } catch (_) {
        textFailed = true;
      }
      if (!_currentDraft(epoch)) return;
      try {
        attachments = await _native.invokeListMethod<Object?>(
            'getChatAttachmentsDraft', args);
      } catch (_) {
        attachmentsFailed = true;
      }
      if (!mounted || !_currentDraft(epoch)) return;
      if (_textRevision == 0 &&
          text != null &&
          text != _composer.text &&
          !mozeIsComposing(_composer.value)) {
        _replaceDraftText(text);
      }
      if (_attachmentRevision == 0 &&
          attachments is List &&
          (attachments.isNotEmpty || _pendingAttachments.isNotEmpty)) {
        setState(() {
          _pendingAttachments = _maps(attachments);
          _attachmentStatuses.clear();
        });
        unawaited(_validateDraftAttachments());
      }
      if (textFailed || attachmentsFailed) {
        _notice(!attachmentsFailed
            ? _text(context, 'Could not restore this draft.', '无法读取这条草稿。')
            : _text(context, 'Some draft attachments could not be restored.',
                '部分草稿附件无法读取。'));
      }
    } catch (_) {
      if (mounted && _currentDraft(epoch)) {
        _notice(_text(context, 'Could not restore this draft.', '无法读取这条草稿。'));
      }
    }
  }

  MozeAttachmentStatus _attachmentStatusFor(
      Map<String, Object?> attachment, int index) {
    final key = mozeAttachmentKey(attachment, index);
    return _attachmentStatuses[key] ?? const MozeAttachmentStatus.ok();
  }

  Future<void> _validateDraftAttachments() async {
    final epoch = _draftEpoch;
    final attachments = [..._pendingAttachments];
    if (attachments.isEmpty) {
      if (mounted && _attachmentStatuses.isNotEmpty) {
        setState(_attachmentStatuses.clear);
      }
      return;
    }
    final workspace = await _draftWorkspace;
    if (!_currentDraft(epoch) || workspace == null) return;
    final ids = _ids;
    Map<String, MozeAttachmentStatus> statuses;
    try {
      statuses = await validateMozeDraftAttachments(
        workspace: workspace,
        botId: '${ids['botId'] ?? ''}',
        groupId: '${ids['groupId'] ?? ''}',
        threadId: '${ids['threadId'] ?? ''}',
        attachments: attachments,
      );
    } catch (_) {
      return;
    }
    if (!mounted || !_currentDraft(epoch)) return;
    final current = <String, MozeAttachmentStatus>{};
    for (var i = 0; i < _pendingAttachments.length; i++) {
      final key = mozeAttachmentKey(_pendingAttachments[i], i);
      if (statuses.containsKey(key)) current[key] = statuses[key]!;
    }
    setState(() {
      _attachmentStatuses
        ..clear()
        ..addAll(current);
    });
  }

  Future<void> _replaceChatAttachment(Map<String, Object?> attachment) async {
    final epoch = _draftEpoch;
    try {
      final added = await _native.invokeListMethod<Object?>(
        'pickChatAttachments',
        {'source': 'files'},
      );
      if (added == null || added.isEmpty || !_currentDraft(epoch)) return;
      final index =
          _pendingAttachments.indexWhere((row) => identical(row, attachment));
      if (index < 0 || !_pendingAttachments.contains(attachment)) return;
      final picked = _maps(added);
      setState(() {
        _pendingAttachments = mozeReplaceDraftAttachment(
            _pendingAttachments, _pendingAttachments[index], picked);
        _attachmentStatuses.clear();
      });
      await _saveAttachmentsDraft();
      if (_currentDraft(epoch)) unawaited(_validateDraftAttachments());
    } on PlatformException catch (error) {
      if (!mounted) return;
      _notice(switch (error.code) {
        'picker_busy' =>
          _text(context, 'A picker is already open.', '已有选择器正在打开。'),
        _ => _text(context, 'Could not replace the attachment.', '无法重新选择附件。'),
      });
    }
  }

  Future<bool> _writeDraft(String method, Map<String, Object?> args,
      {bool quiet = false}) {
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
        .then<bool>((_) => true)
        .catchError((Object _) {
      if (!quiet && mounted && _currentDraft(epoch)) {
        _notice(_text(context, 'Could not save this draft.', '草稿保存失败。'));
      }
      return false;
    });
    final gate = write.then<void>((_) {});
    _draftWrites[key] = gate;
    return write.whenComplete(() {
      if (identical(_draftWrites[key], gate)) _draftWrites.remove(key);
    });
  }

  Future<void> _saveAttachmentsDraft() {
    _attachmentRevision++;
    widget.onInputActivity?.call();
    return _writeDraft('saveChatAttachmentsDraft', {
      ..._ids,
      'attachments': [..._pendingAttachments],
    });
  }

  /// Saves exactly what is in the editor (including an in-progress IME
  /// composition) and the pending attachments before a workspace switch.
  /// Returns false when the host rejected a write so the switch can stop and
  /// keep the original scene intact.
  Future<bool> _saveDraftForSwitch() async {
    _draftTimer?.cancel();
    _pendingDraftWrite = null;
    if (_threadId == null || _threadId!.isEmpty) return true;
    final ids = _ids;
    final workspace = await _draftWorkspace;
    if (workspace == null) return false;
    final text = _composer.text;
    _lastDraftText = text;
    _lastNotifiedInputText = text;
    final textOk =
        await _writeDraft('saveChatDraft', {...ids, 'text': text}, quiet: true);
    final attachmentsOk = _pendingAttachments.isEmpty
        ? true
        : await _writeDraft(
            'saveChatAttachmentsDraft',
            {
              ...ids,
              'attachments': [..._pendingAttachments],
            },
            quiet: true);
    _isComposing = mozeIsComposing(_composer.value);
    if (textOk && attachmentsOk && _textRevision == 0) {
      // The saved text now matches the editor; keep a clean revision baseline.
      _textRevision = 1;
    }
    return textOk && attachmentsOk;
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

  Future<String?> _verifiedIntakeWorkspace(int epoch) async {
    final draft = await _draftWorkspace;
    if (!_currentDraft(epoch)) return null;
    final current = await _currentDraftWorkspace();
    if (!_currentDraft(epoch)) return null;
    if (draft != null && current != null && draft != current) return null;
    final resolved = draft ?? current;
    if (widget.resumeScope != null &&
        resolved != null &&
        widget.resumeScope != resolved) {
      return null;
    }
    final scope = widget.resumeScope ?? resolved ?? 'local';
    if (widget.resumeScope == null &&
        resolved != null &&
        resolved != _resolvedWorkspaceScope &&
        mounted) {
      setState(() => _resolvedWorkspaceScope = resolved);
      MozeV070IntakeController.shared.setWorkspace(scope);
    }
    return scope;
  }

  Future<void> _addChatAttachments(String source) async {
    final epoch = _draftEpoch;
    try {
      final added = await _native.invokeListMethod<Object?>(
        'pickChatAttachments',
        {'source': source},
      );
      if (added == null || added.isEmpty || !_currentDraft(epoch)) return;
      final workspace = await _verifiedIntakeWorkspace(epoch);
      if (workspace == null || !_currentDraft(epoch)) return;
      final rows = _maps(added);
      setState(() => _pendingAttachments.addAll(rows));
      await _saveAttachmentsDraft();
      if (!_currentDraft(epoch)) return;
      unawaited(MozeV070IntakeController.shared.ingestAttachmentRows(
        workspace,
        rows,
        source: source == 'camera' ? 'camera' : 'attachment',
        onCreated: (id) => _trackChatIntake(epoch, id),
      ));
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
    final composing = mozeIsComposing(_composer.value);
    _isComposing = composing;
    FlutterChatPage.activeDraftCount = (_composer.text.trim().isNotEmpty ||
            _pendingAttachments.isNotEmpty ||
            composing)
        ? 1
        : 0;
    if (_composerCollapsed.value && (_composer.text.isNotEmpty || composing)) {
      _composerCollapsed.value = false;
    }
    if (composing) {
      // Uncommitted IME pinyin stays in the editor only: never persist raw
      // composition text, but tell the resume controller newer input exists so
      // a late old draft or restore cannot overwrite it.
      if (_composer.text != _lastNotifiedInputText) {
        _lastNotifiedInputText = _composer.text;
        widget.onInputActivity?.call();
      }
      return;
    }
    if (_composer.text == _lastDraftText) return;
    _lastDraftText = _composer.text;
    _textRevision++;
    _scheduleDraftSave();
    widget.onInputActivity?.call();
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
          find != _findGeneration) {
        return;
      }
      final target = _scroll.position.minScrollExtent;
      if ((_scroll.offset - target).abs() < 0.5) {
        _reportReadingPosition(force: true);
        return;
      }
      if (animate && !MediaQuery.disableAnimationsOf(context)) {
        unawaited(_scroll.animateTo(
          target,
          duration: const Duration(milliseconds: 240),
          curve: MozeMotion.spatialCurve,
        ));
      } else {
        _scroll.jumpTo(target);
        _reportReadingPosition(force: true);
      }
    });
  }

  /// 用户主动发送或“回到最新”时的强制贴底：取消一切旧阅读锚点恢复，
  /// 不被惯性/键盘滚动或旧 phoneReadingAnchor 书签拦截，并在布局稳定窗口内复核。
  void _pinChatToBottom({bool pinAfterLoad = false}) {
    final gen = ++_bottomPinGeneration;
    _bottomPinTimer?.cancel();
    _cancelReadingRestore();
    _resumeAnchorId = null;
    _readingRestorePending = false;
    _findGeneration++;
    _followBottom.value = true;
    _composerCollapsed.value = false;
    _bottomPinOnNextLoad = pinAfterLoad;
    _scheduleBottomPinAttempt(gen, 0);
  }

  void _scheduleBottomPinAttempt(int gen, int attempt) {
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted ||
          gen != _bottomPinGeneration ||
          !_scroll.hasClients ||
          !_followBottom.value) {
        return;
      }
      final target = _scroll.position.minScrollExtent;
      if ((_scroll.position.pixels - target).abs() > 0.5) {
        _scroll.jumpTo(target);
      }
      _reportReadingPosition(force: true);
      if (attempt < 3) {
        _bottomPinTimer?.cancel();
        _bottomPinTimer = Timer(Duration(milliseconds: 80 + attempt * 60), () {
          if (mounted && gen == _bottomPinGeneration && _followBottom.value) {
            _scheduleBottomPinAttempt(gen, attempt + 1);
          }
        });
      }
    });
  }

  void _beginInitialOpen() {
    _initialOpenDeadline = DateTime.now().add(_initialOpenTimeout);
    _armInitialDeadline();
    unawaited(_load(initial: true));
  }

  void _armInitialDeadline() {
    final deadline = _initialOpenDeadline;
    if (deadline == null) return;
    _initialDeadlineTimer?.cancel();
    final remaining = deadline.difference(DateTime.now()).inMilliseconds;
    _initialDeadlineTimer =
        Timer(Duration(milliseconds: remaining < 0 ? 0 : remaining), () {
      if (!mounted || _initialSettled) return;
      if (_initialLoadInProgress) {
        // The in-flight request is bounded by the native wait; its own failure
        // path sees the expired deadline. Do not start a second overlapping
        // read just because the watchdog fired first.
        _initialWake = true;
      } else {
        _settleInitialFailure(null);
      }
    });
  }

  bool _initialReadStillAllowed(DateTime now) {
    final deadline = _initialOpenDeadline;
    return deadline != null && now.isBefore(deadline);
  }

  void _settleInitialSuccess() {
    _initialSettled = true;
    _initialDeadlineTimer?.cancel();
    _initialDeadlineTimer = null;
    _initialRetryTimer?.cancel();
    _initialRetryTimer = null;
    _initialWake = false;
  }

  void _settleInitialFailure(String? message) {
    if (!mounted) return;
    _initialSettled = true;
    _initialDeadlineTimer?.cancel();
    _initialDeadlineTimer = null;
    _initialRetryTimer?.cancel();
    _initialRetryTimer = null;
    _initialWake = false;
    setState(() {
      _error = message ??
          _text(
              context, 'This conversation could not be loaded.', '这个对话暂时加载不了。');
      _loading = false;
      _loadedOnce = true;
    });
  }

  void _scheduleInitialRetry() {
    if (!mounted || _initialSettled) return;
    if (!_initialReadStillAllowed(DateTime.now())) {
      _settleInitialFailure(_error);
      return;
    }
    if (_initialRetryTimer?.isActive == true) return;
    _initialRetryCount++;
    final exponent = (_initialRetryCount - 1).clamp(0, 3);
    final delayMs = math.min(1800, 250 * (1 << exponent));
    _initialRetryTimer = Timer(Duration(milliseconds: delayMs), () {
      if (!mounted || _initialSettled) return;
      if (_initialLoadInProgress) {
        _initialWake = true;
        return;
      }
      unawaited(_load(initial: true, silent: true));
    });
  }

  bool _isTransientSnapshotError(Map<String, Object?>? value) {
    if (value == null) return true;
    final code = '${value['errorCode'] ?? ''}'.toLowerCase();
    if (const {
      'service_starting',
      'workspace_loading',
      'target_not_ready',
      'chat_not_ready',
      'chat_timeout',
      'timeout',
      'offline',
    }.contains(code)) {
      return true;
    }
    final message = '${value['error'] ?? ''}'.toLowerCase();
    return message.contains('not ready') ||
        message.contains('starting') ||
        message.contains('temporarily unavailable') ||
        message.contains('unavailable') ||
        message.contains('timed out') ||
        message.contains('timeout') ||
        message.contains('offline') ||
        message.contains('正在启动') ||
        message.contains('尚未就绪') ||
        message.contains('暂不可用') ||
        message.contains('超时');
  }

  Future<void> _load({bool silent = false, bool initial = false}) async {
    if (!initial) {
      await _loadBody(silent: silent, initial: false);
      return;
    }
    if (_initialSettled) return;
    if (_initialLoadInProgress) {
      _initialWake = true;
      return;
    }
    _initialRetryTimer?.cancel();
    _initialRetryTimer = null;
    _initialWake = false;
    _initialLoadInProgress = true;
    try {
      await _loadBody(silent: silent, initial: true);
    } finally {
      _initialLoadInProgress = false;
      if (_initialWake &&
          mounted &&
          !_initialSettled &&
          !_initialLoadInProgress) {
        _initialWake = false;
        if (_initialReadStillAllowed(DateTime.now())) {
          unawaited(_load(initial: true, silent: true));
        } else {
          _settleInitialFailure(_error);
        }
      }
    }
  }

  void _retryInitialLoad() {
    if (!mounted) return;
    _initialOpenDeadline = DateTime.now().add(_initialOpenTimeout);
    _initialSettled = false;
    _initialRetryCount = 0;
    _initialWake = false;
    _initialRetryTimer?.cancel();
    _initialRetryTimer = null;
    _armInitialDeadline();
    setState(() {
      _error = null;
      _loadedOnce = false;
      _loadRetries = 0;
      _loading = true;
    });
    unawaited(_load(initial: true));
  }

  Future<void> _loadBody({bool silent = false, bool initial = false}) async {
    if (MozePrivacyExclusions.shared.isRevokedThread(_threadId)) {
      _purgeRevokedCurrentThread();
      return;
    }
    if (_loading && _loadedOnce) return;
    if (!silent) _historyWindowActive = false;
    if (!silent && mounted) setState(() => _loading = true);
    final oldThreadId = _threadId;
    final generation = ++_loadGeneration;
    final startSseArrival = _sseArrivalCounter;
    final toolRevision = _toolPreferenceRevision;
    final startTurn = _turn;
    final startRevision = _turn.revision;
    try {
      final request = <String, Object?>{..._ids};
      if (initial) {
        final deadline = _initialOpenDeadline;
        final remaining =
            (deadline?.difference(DateTime.now()).inMilliseconds ?? 0) +
                800; // leave room for the bridge to return an error
        request['waitForServiceMs'] = remaining.clamp(0, 30000).toInt();
      }
      final value = await _native.invokeMapMethod<String, Object?>(
          'getChatSnapshot', request);
      if (!mounted) return;
      if (generation != _loadGeneration) return;
      final nextThread = value?['threadId'] as String?;
      final snapshotError = value?['error']?.toString();
      // An explicit service error is classified before target/thread
      // comparison: error snapshots often omit threadId, and treating that
      // as a target mismatch would turn a terminal failure into a retry loop
      // until the 35 s deadline.
      if (initial && snapshotError != null && snapshotError.isNotEmpty) {
        if (_isTransientSnapshotError(value)) {
          if (_initialReadStillAllowed(DateTime.now())) {
            setState(() {
              _loading = true;
              _error = null;
            });
            _scheduleInitialRetry();
          } else {
            _settleInitialFailure(snapshotError);
          }
        } else {
          _settleInitialFailure(snapshotError);
        }
        return;
      }
      final targetMismatch = value == null ||
          (value['botId'] != null && value['botId'] != widget.botId) ||
          (value['groupId'] != null && value['groupId'] != widget.groupId) ||
          (oldThreadId?.isNotEmpty == true && nextThread != oldThreadId);
      if (initial && targetMismatch) {
        if (_initialReadStillAllowed(DateTime.now())) {
          setState(() {
            _loading = true;
            _error = null;
          });
          _scheduleInitialRetry();
        } else {
          _settleInitialFailure(snapshotError ??
              _text(context, 'Reopen this conversation.', '请重新打开此会话。'));
        }
        return;
      }
      if (targetMismatch) {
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
        if (!_turn.runStateKnown ||
            (!_turn.busy &&
                value['busy'] == true &&
                _turn.phase == 'idle' &&
                identical(startTurn, _turn) &&
                _turn.revision == startRevision)) {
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
      await _awayLedger.restore();
      if (!mounted || generation != _loadGeneration) return;
      setState(() {
        _title = '${value['ownerName'] ?? 'Chat'}';
        _botProfile = value['botProfile'] is Map
            ? Map<String, Object?>.from(value['botProfile'] as Map)
            : null;
        if (resolvedThread != oldThreadId && oldThreadId != null) _leaveDraft();
        _threadId = resolvedThread;
        _snapshotBound =
            nextThread?.isNotEmpty == true && value['error'] == null;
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
        if (resolvedThread != null) {
          _liveTracker = _liveAnswersByThread.putIfAbsent(resolvedThread,
              () => LiveAnswerTracker(threadId: resolvedThread));
        }
        final snapshotRows = _maps(value['messages']);
        final sseMerged = _mergeSnapshotWithSseRows(snapshotRows, startSseArrival);
        final next = _mergePreservingOlderRows(_messages, sseMerged);
        final keptOlderPrefix = next.length > sseMerged.length;
        _arrivals.clear();
        if (_loadedOnce &&
            _followBottom.value &&
            next.length > _messages.length &&
            _messages.isNotEmpty &&
            _messages.last['id'] != null &&
            next[_messages.length - 1]['id'] == _messages.last['id']) {
          for (final item
              in next.skip(math.max(_messages.length, next.length - 3))) {
            final itemId = '${item['id']}';
            if (item['id'] != null &&
                !(_liveTracker?.liveKeyByRowId.containsKey(itemId) ?? false)) {
              _arrivals.add(itemId);
            }
          }
        }
        _messages = next;
        _recomputeAwayChanges();
        _historyHasMore = keptOlderPrefix
            ? _historyHasMore
            : (value['hasMore'] == true);
        _historyWindowActive = keptOlderPrefix;
        // Atomic handoff: live items whose persisted row is now in `_messages`
        // leave live rendering in this very same frame and keep their row key.
        _liveTracker?.reconcileWithMessages(_messages);
        // Retain only mounted anchors; rebuilding a detached row gets a new key.
        _messageKeys.removeWhere((_, key) => key.currentContext == null);
        _threads = _maps(value['threads']);
        final snapshotLabel =
            '${value['modelLabel'] ?? value['modelName'] ?? ''}'.trim();
        final snapshotEngine =
            '${value['engine'] ?? value['model'] ?? ''}'.trim();
        _engine = snapshotLabel.isNotEmpty
            ? snapshotLabel
            : (snapshotEngine.isNotEmpty ? snapshotEngine : null);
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
        _offlineCachedReadOnly = false;
        _loading = false;
        _loadedOnce = true;
        _loadRetries = 0;
      });
      final activeThreadMeta = resolvedThread == null || resolvedThread.isEmpty
          ? null
          : _threads.cast<Map<String, Object?>?>().firstWhere(
                (t) => t?['threadId'] == resolvedThread,
                orElse: () => null,
              );
      final serverIncognito =
          activeThreadMeta != null && activeThreadMeta['incognito'] != null;
      if (resolvedThread != null &&
          resolvedThread.isNotEmpty &&
          value['error'] == null) {
        if (serverIncognito) {
          MozePrivacyExclusions.shared.markPrivate(resolvedThread);
          unawaited(MozeOfflineThreadCache.shared.evictByThreadId(resolvedThread));
        } else if (!MozePrivacyExclusions.shared.isPrivateThread(resolvedThread)) {
          unawaited(MozeOfflineThreadCache.shared.record(
            workspaceScope: _activeWorkspaceScope,
            botId: widget.botId,
            groupId: widget.groupId,
            threadId: resolvedThread,
            title: _title,
            messages: _messages,
            isIncognito: false,
          ));
        }
      }
      if (_modelId?.trim().isNotEmpty == true) {
        unawaited(_resolveLoadedModelLabel(_draftEpoch));
      }
      if (initial) _settleInitialSuccess();
      if (initial) {
        final processTrace = MozeOpenProcessTrace.instance;
        processTrace.mark(MozeOpenProcessPhase.serviceReady);
        processTrace.mark(MozeOpenProcessPhase.assistantVisible);
        processTrace.mark(MozeOpenProcessPhase.snapshot);
        WidgetsBinding.instance.addPostFrameCallback((_) {
          if (!mounted) return;
          processTrace.mark(MozeOpenProcessPhase.anchor);
          processTrace.mark(MozeOpenProcessPhase.interactive);
          processTrace.finish();
        });
      }
      if (resolvedThread?.isNotEmpty == true &&
          _recoveryMerger != null &&
          _recoveryMerger!.threadId != resolvedThread) {
        _resetRecoveryState();
      }
      _reconcileRecoveryWithLoadedSnapshot();
      _reconcileFollowUpReminders();
      if (_snapshotBound &&
          resolvedThread?.isNotEmpty == true &&
          !_recoveryExplicitlyUnsupported &&
          !_recoveryQueryInFlight &&
          _hasUnresolvedAnswerFor(_messages, busy: _busy || _turn.busy) &&
          _recoveryStatus?.state != AnswerRunState.generating) {
        // Authoritative answer check (read-only, zero inference) after a load
        // or app restart. On an old host it falls back to the plain snapshot.
        unawaited(_recoverAnswer(silent: true, fallbackLoad: false));
      }
      unawaited(_refreshDeliveryStatus());
      if (_snapshotBound && !_busy && !_sending && widget.groupId.isEmpty) {
        final captured = _sendTarget;
        final visit = _draftEpoch;
        unawaited(_ChatDelivery.resumePairedOutbox(captured, _draftWorkspace,
            () => _sameTarget(visit, captured), _deliveryNotice, context,
            onChanged: () => unawaited(_refreshDeliveryStatus())));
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
      if (_bottomPinOnNextLoad) {
        _bottomPinOnNextLoad = false;
        _scrollOnNextLoad = false;
        _pinChatToBottom();
      } else if (_scrollOnNextLoad) {
        _bottomPinOnNextLoad = false;
        _scrollOnNextLoad = false;
        if (_readingRestorePending && _pendingInitialMessageId == null) {
          _readingRestorePending = false;
          _startReadingRestore();
        } else if (_pendingInitialMessageId == null) {
          _pinChatToBottom();
        }
      }
      final initialTarget = _pendingInitialMessageId;
      if (initialTarget != null &&
          resolvedThread?.isNotEmpty == true &&
          _initialJumpThread != resolvedThread) {
        _initialJumpThread = resolvedThread;
        WidgetsBinding.instance.addPostFrameCallback((_) {
          if (!mounted ||
              !_currentDraft(_draftEpoch) ||
              _threadId != resolvedThread) {
            return;
          }
          unawaited(_jumpToSearchMessage(initialTarget, highlight: true));
        });
      }
    } on PlatformException catch (error) {
      if (!mounted || generation != _loadGeneration) return;
      if (initial) {
        if (const {
          'message_not_found',
          'chat_access_revoked',
          'chat_deleted',
          'forbidden',
          'not_found',
        }.contains(error.code)) {
          if (error.code == 'chat_access_revoked') {
            final revokedTid = _threadId;
            if (revokedTid != null && revokedTid.isNotEmpty) {
              unawaited(mozeRevokeSourceEverywhere(
                privacy: MozePrivacyExclusions.shared,
                folders: MozeContextFolderStore.shared,
                workspace: _activeWorkspaceScope,
                threadId: revokedTid,
                reason: '会话访问权限已撤销',
              ));
            }
          }
          _settleInitialFailure(error.message ??
              _text(context, 'This conversation is no longer available.',
                  '这个对话已不可用。'));
          return;
        }
        if (_initialReadStillAllowed(DateTime.now())) {
          setState(() {
            _loading = true;
            _error = null;
          });
          _scheduleInitialRetry();
        } else {
          _settleInitialFailure(error.message ??
              _text(context, 'This conversation could not be loaded.',
                  '这个对话暂时加载不了。'));
        }
        return;
      }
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
      final fallbackThread = _threadId ?? '';
      await MozeOfflineThreadCache.shared.ensureLoaded();
      final cached = fallbackThread.isEmpty ||
              MozePrivacyExclusions.shared.isPrivateThread(fallbackThread)
          ? null
          : MozeOfflineThreadCache.shared.lookup(
              workspaceScope: _activeWorkspaceScope,
              botId: widget.botId,
              groupId: widget.groupId,
              threadId: fallbackThread,
            );
      if (!mounted || generation != _loadGeneration) return;
      setState(() {
        if (cached != null && _messages.isEmpty) {
          _messages = cached.messages;
          if (cached.title.isNotEmpty) _title = cached.title;
          _offlineCachedReadOnly = true;
          _error = null;
        } else {
          _error = error.message;
        }
        _loading = false;
        _loadedOnce = true;
      });
    }
  }

  void _connectEvents(String thread) {
    _sseRowArrivalSeq.clear();
    _eventSubscription?.cancel();
    _turn = _chatTurnsByThread.putIfAbsent(
        _turnKey(thread), () => ChatStreamBuffer()..reset(thread));
    _liveTracker = _liveAnswersByThread.putIfAbsent(
        thread, () => LiveAnswerTracker(threadId: thread));
    _liveTracker!.reconcileWithMessages(_messages);
    _lastTurnRevision = -1;
    _lastLiveStructuralRevision = _liveTracker!.structuralRevision;
    _lastLiveTrackerRevision = _liveTracker!.revision;
    final capturedThread = thread;
    _eventSubscription = _chatEventHub.stream.listen((frame) {
      if (!mounted || _threadId != capturedThread) return;
      final kind = '${frame['kind'] ?? ''}';
      if (kind == 'connection') {
        if (frame['connected'] == true) {
          if (!_initialSettled) {
            MozeOpenProcessTrace.instance
                .mark(MozeOpenProcessPhase.serviceReady);
            _initialWake = true;
            if (!_initialLoadInProgress) {
              unawaited(_load(initial: true, silent: true));
            }
          }
          // Reconnect: read the authoritative snapshot first; if the host cannot
          // verify the answer it falls back to the plain transcript snapshot.
          if (_snapshotBound) unawaited(_recoverAnswer(silent: true));
        }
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
        if (MozePrivacyExclusions.shared.isRevokedThread(eventThread)) return;
        _consumeRecoveryFrame(frame);
        final eventType = '${event['type'] ?? ''}';
        if (eventType == 'turn.started') _localStopRequested = false;
        if ((eventType == 'turn.completed' && event['ok'] == false) ||
            (eventType == 'runtime.error' && event['terminal'] == true) ||
            eventType == 'session.exited') {
          // Keep the received partial text and offer resync / continue / keep.
          // A person's Stop is recorded as stopped, never auto-resumed.
          _noteLocalInterruption();
        }
        final turn = _chatTurnsByThread[eventThread];
        final tracker = _liveAnswersByThread[eventThread] ?? _liveTracker;
        if (tracker != null) tracker.reconcileWithMessages(_messages);
        final nextBusy = tracker != null
            ? (tracker.busy || (turn?.busy ?? false))
            : (turn?.busy ?? _busy);
        final structural = tracker != null &&
            tracker.structuralRevision != _lastLiveStructuralRevision;
        final trackerChanged =
            tracker != null && tracker.revision != _lastLiveTrackerRevision;
        final busyChanged = nextBusy != _busy;
        if (turn != null) _turn = turn;
        if (tracker != null) {
          _lastLiveStructuralRevision = tracker.structuralRevision;
          _lastLiveTrackerRevision = tracker.revision;
        } else if (turn != null) {
          if (_lastTurnRevision == turn.revision &&
              event['type'] != 'turn.opening') {
            return;
          }
          _lastTurnRevision = turn.revision;
        }
        if (trackerChanged || busyChanged || turn?.changed == true) {
          _holdReadingPosition(liveOnly: eventType == 'content.delta');
          if (structural || busyChanged || tracker == null) {
            setState(() {
              if (eventType != 'turn.opening') _busy = nextBusy;
            });
          } else {
            // Ordinary token growth wakes only the active bubble and status
            // slot; the page, list delegate and settled rows do not rebuild.
            _liveRevision.value++;
          }
        }
        if (eventType == 'turn.completed' ||
            (eventType == 'runtime.error' && event['terminal'] == true) ||
            eventType == 'session.exited') {
          _scheduleQuietPostTurnLoad();
        }
      } else if (kind == 'message.patch' &&
          '${frame['threadId'] ?? ''}' == capturedThread) {
        if (MozePrivacyExclusions.shared.isRevokedThread(capturedThread)) {
          return;
        }
        final rawPatched = frame['message'];
        if (rawPatched is Map) {
          final patched = Map<String, Object?>.from(rawPatched);
          _recoveryMerger?.upsertMessage(patched);
          final patchedId = '${patched['id'] ?? ''}';
          final idx =
              _messages.indexWhere((m) => '${m['id'] ?? ''}' == patchedId);
          if (idx != -1 && patchedId.isNotEmpty) {
            _holdReadingPosition();
            _recordSseRowArrival(patchedId);
            setState(() {
              final next = List<Map<String, Object?>>.from(_messages);
              next[idx] = patched;
              _messages = next;
              _liveTracker?.reconcileWithMessages(_messages);
              _recomputeAwayChanges();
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
        if (MozePrivacyExclusions.shared.isRevokedThread(capturedThread)) {
          return;
        }
        final rawMessage = frame['message'];
        if (rawMessage is Map) {
          final incoming = Map<String, Object?>.from(rawMessage);
          _recoveryMerger?.upsertMessage(incoming);
          final id = '${incoming['id'] ?? ''}';
          final parentId = '${incoming['parentId'] ?? ''}';
          final lastId =
              _messages.isEmpty ? '' : '${_messages.last['id'] ?? ''}';
          final atTail =
              parentId.isEmpty || parentId == lastId || _messages.isEmpty;
          if (id.isNotEmpty) {
            final idx = _messages.indexWhere((m) => '${m['id'] ?? ''}' == id);
            if (idx != -1) {
              _recordSseRowArrival(id);
              _holdReadingPosition();
              setState(() {
                final next = List<Map<String, Object?>>.from(_messages);
                next[idx] = incoming;
                _messages = next;
                _liveTracker?.reconcileWithMessages(_messages);
                _recomputeAwayChanges();
              });
              return;
            }
            if (atTail) {
              _recordSseRowArrival(id);
              _holdReadingPosition();
              setState(() {
                if (_followBottom.value) _arrivals.add(id);
                _messages = <Map<String, Object?>>[
                  ..._messages,
                  incoming,
                ];
                _liveTracker?.reconcileWithMessages(_messages);
                _recomputeAwayChanges(freshMessageIds: {id});
              });
              if (_followBottom.value) _scrollToBottom(animate: false);
              return;
            }
          }
        }
        unawaited(_load(silent: true));
      } else if (kind == 'thread' &&
          '${frame['threadId'] ?? ''}' == capturedThread) {
        _sseRowArrivalSeq.clear();
        unawaited(_load(silent: true));
      }
    }, onError: (_) {
      // ChatApi.Events reconnects with its last cursor; surface data remains readable.
    });
  }

  Future<Map<String, Object?>?> _pickIncognitoOptions({
    required String title,
    required String confirmLabel,
  }) async {
    int? ttlMs;
    var localOnly = false;
    return showDialog<Map<String, Object?>>(
      context: context,
      builder: (dialogCtx) => StatefulBuilder(
        builder: (ctx, setDialogState) => AlertDialog(
          title: Text(title),
          content: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                _text(ctx, 'Auto-destroy timing', '自动销毁期限'),
                style: Theme.of(ctx).textTheme.labelLarge,
              ),
              const SizedBox(height: 8),
              Wrap(
                spacing: 8,
                runSpacing: 8,
                children: [
                  for (final option in <(String, int?)>[
                    (_text(ctx, 'On restart (default)', '重启后销毁（默认）'), null),
                    (_text(ctx, '5 min', '5 分钟'), 5 * 60 * 1000),
                    (_text(ctx, '1 hour', '1 小时'), 60 * 60 * 1000),
                    (_text(ctx, '24 hours', '24 小时'), 24 * 60 * 60 * 1000),
                  ])
                    ChoiceChip(
                      label: Text(option.$1),
                      selected: ttlMs == option.$2,
                      onSelected: (_) => setDialogState(() => ttlMs = option.$2),
                    ),
                ],
              ),
              const SizedBox(height: 12),
              SwitchListTile(
                contentPadding: EdgeInsets.zero,
                title: Text(_text(ctx, 'Local-only inference', '仅本地推理')),
                subtitle: Text(_text(
                  ctx,
                  'Blocks sending unless a local engine is active.',
                  '未配置本地引擎时将直接阻止发送，避免离开本机。',
                )),
                value: localOnly,
                onChanged: (v) => setDialogState(() => localOnly = v),
              ),
            ],
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(dialogCtx),
              child: Text(_text(ctx, 'Cancel', '取消')),
            ),
            FilledButton(
              onPressed: () => Navigator.pop(dialogCtx, <String, Object?>{
                if (ttlMs != null) 'ttlMs': ttlMs,
                'localOnly': localOnly,
              }),
              child: Text(confirmLabel),
            ),
          ],
        ),
      ),
    );
  }

  Future<void> _newThread({Map<String, Object?>? incognito}) async {
    if (_creatingThread) return;
    _creatingThread = true;
    final epoch = _draftEpoch;
    try {
      final response = await _native.invokeMethod<Object?>('createChatThread', {
        'botId': widget.botId,
        'groupId': widget.groupId,
        if (incognito != null && widget.groupId.isEmpty) 'incognito': incognito,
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
      if (incognito != null && widget.groupId.isEmpty) {
        MozePrivacyExclusions.shared.markPrivate(created);
        await MozeOfflineThreadCache.shared.evictByThreadId(created);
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
      _resetRecoveryState();
      _threadId = id;
      _recentBranchThreadIds.remove(id);
      _recentBranchThreadIds.insert(0, id);
      if (_recentBranchThreadIds.length > 8) {
        _recentBranchThreadIds.removeRange(8, _recentBranchThreadIds.length);
      }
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

  Future<void> _send({bool skipStatusShortcut = false}) async {
    if (mozeIsComposing(_composer.value)) return;
    if (_offlineCachedReadOnly) {
      _deliveryNotice(_text(
          context,
          'Offline read-only snapshot. Reconnect before sending; your draft is kept.',
          '当前为离线只读快照，请恢复连接后再发送；草稿已保留。'));
      return;
    }
    final text = _composer.text.trim();
    if (!skipStatusShortcut &&
        _pendingAttachments.isEmpty &&
        RegExp(r'^(刚才那件事怎么样了|那件事怎么样了|这件事怎么样了|这事怎么样了)[？?]?$').hasMatch(text)) {
      await _showInChatStatusQuery(
          initialQuery: text,
          onSendToModel: () {
            Navigator.of(context).pop();
            unawaited(_send(skipStatusShortcut: true));
          });
      return;
    }
    if ((text.isEmpty &&
            _pendingAttachments.isEmpty &&
            _carryAskStore.itemsFor(_threadId ?? '').isEmpty) ||
        _threadId?.isNotEmpty != true ||
        _sending) {
      return;
    }
    for (var i = 0; i < _pendingAttachments.length; i++) {
      if (!_attachmentStatusFor(_pendingAttachments[i], i).ok) {
        _deliveryNotice(_text(
            context,
            'Replace or remove unavailable attachments before sending.',
            '请先替换或移除失效附件再发送。'));
        return;
      }
    }
    final epoch = _draftEpoch;
    final target = _sendTarget;
    final followUp = _followUpMode;
    final goal = _goalMode;
    if (!_snapshotBound || (_busy && followUp == null)) {
      _deliveryNotice(
          _text(context, 'Check the current conversation first.', '请先确认当前会话。'));
      return;
    }
    if (followUp != null && !_busy) {
      setState(() => _followUpMode = null);
      _deliveryNotice(_text(context, 'The run ended. Send as a new message?',
          '本轮已结束，请确认是否作为新消息发送。'));
      return;
    }
    final revision = _textRevision;
    final sentAttachments = [..._pendingAttachments];
    final reply = _replyTarget;
    final contextPrefix = _resolveValidatedFolderContextText();
    if (contextPrefix == null) {
      // Blocked/over-limit folder items stop send cleanly without wiping draft.
      return;
    }
    // ① 发送前实时核验引用来源（版本/存在性/撤权/私密跨会话/工作区）：不通过绝不静默发送。
    final carryDraftKey = _threadId ?? '';
    final carrySnapshot = _carryAskStore.itemsFor(carryDraftKey);
    var sentCarryItems = const <CarryRefItem>[];
    var carryBlock = '';
    if (carrySnapshot.isNotEmpty) {
      final confirmedCarry =
          await _validateCarryBeforeSend(carrySnapshot, carryDraftKey, text);
      if (!mounted || confirmedCarry == null) return;
      if (!_sameTarget(epoch, target)) return;
      sentCarryItems = confirmedCarry;
      if (sentCarryItems.isNotEmpty) {
        carryBlock = CarryAskStore.buildOutgoingBlock(
          sentCarryItems,
          chinese: _isZh801,
        );
      }
    }
    final attachmentTags = sentAttachments.map((attachment) {
      final kind =
          attachment['kind'] == 'image' ? 'attached-image' : 'attached-file';
      final name = _attachmentTagValue('${attachment['name'] ?? 'Attachment'}');
      final path = _attachmentTagValue('${attachment['path'] ?? ''}');
      return '<$kind path="$path" name="$name" />';
    }).toList();
    final body = carryBlock.isEmpty
        ? (<String>[
            if (contextPrefix.isNotEmpty) contextPrefix,
            if (text.isNotEmpty) text,
            ...attachmentTags,
          ]).join('\n\n')
        : (<String>[
            CarryAskStore.composeBody(carryBlock, contextPrefix, text),
            ...attachmentTags,
          ].where((s) => s.isNotEmpty)).join('\n\n');
    _historyWindowActive = false;
    _historyHasMore = false;
    setState(() => _sending = true);
    _pinChatToBottom(pinAfterLoad: true);
    unawaited(HapticFeedback.lightImpact());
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
      if (receipt == _ChatReceipt.queued) {
        _deliveryNotice(followUp == 'steer'
            ? _text(context, 'Steering unavailable. The message was queued.',
                '本次无法引导，消息已排队。')
            : _text(context, 'Message queued.', '消息已排队。'));
      } else if (receipt == _ChatReceipt.steeringUnknown) {
        _deliveryNotice(_text(
            context,
            'Message accepted. Check the conversation for steering status.',
            '消息已接收，引导结果请在会话中核对。'));
      } else if (receipt == _ChatReceipt.steered) {
        _deliveryNotice(
            _text(context, 'Follow-up recorded for this run.', '本轮已记录追加指令。'));
      } else if (receipt == _ChatReceipt.awaitingConfirmation) {
        _deliveryNotice(_text(
            context,
            'Send result pending confirmation. Check the conversation before retrying.',
            '发送结果待确认，请先核对会话，不要重复发送。'));
      } else if (followUp != null) {
        _deliveryNotice(
            _text(context, 'Received as a new message.', '已按新消息接收。'));
      }
      final nextPendingAttachments = <Map<String, Object?>>[
        for (final a in _pendingAttachments)
          if (!sentAttachments.contains(a)) a,
      ];
      final sentIntakeIds = sentAttachments.isEmpty
          ? const <String>[]
          : mozeChatIntakeIdsToDismissAfterSend(
              workspaceIntakes: MozeV070IntakeController.shared
                  .pendingFor(_activeWorkspaceScope),
              trackedIds: Set<String>.from(_chatIntakeIds),
              sentAttachments: sentAttachments,
              remainingAttachments: nextPendingAttachments,
            );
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
        _v070ComposerSummaryExpanded = false;
      });
      _pinChatToBottom(pinAfterLoad: true);
      if (sentIntakeIds.isNotEmpty) {
        _chatIntakeIds.removeAll(sentIntakeIds);
        for (final id in sentIntakeIds) {
          unawaited(MozeV070IntakeController.shared.dismiss(id));
        }
      }
      if (sentCarryItems.isNotEmpty) {
        _carryAskStore.removeSentSnapshot(carryDraftKey, sentCarryItems);
      }
      if (mounted && _currentDraft(epoch)) _resetRecoveryState();
      unawaited(_load(silent: true));
    } on _SendIssue catch (issue) {
      final inlineStatus = issue == _SendIssue.refused;
      if (_currentDraft(epoch) && !inlineStatus)
        _deliveryNotice(_text(context, issue.en, issue.zh));
    } finally {
      if (_currentDraft(epoch)) setState(() => _sending = false);
      if (_currentDraft(epoch)) unawaited(_refreshDeliveryStatus());
    }
  }

  void _showDeliveryBoundaryNotice() {
    _deliveryNotice(_text(
        context,
        'This message already left this phone or its state is unknown. Only further delivery attempts can be stopped; check the conversation.',
        '这条消息已离开本机或状态未知，只能停止后续尝试；请在会话中核对结果。'));
  }

  void _showCancelledDraftNotice(String text) {
    final available = MediaQuery.sizeOf(context).height -
        MediaQuery.viewInsetsOf(context).bottom;
    final bottom = available > 340 ? 94.0 : 8.0;
    ScaffoldMessenger.of(context)
      ..removeCurrentSnackBar()
      ..showSnackBar(SnackBar(
        behavior: SnackBarBehavior.floating,
        margin: EdgeInsets.fromLTRB(12, 0, 12, bottom),
        duration: const Duration(seconds: 6),
        content: Text(_text(
            context,
            'Message cancelled. Your current draft was kept.',
            '已撤回消息，当前输入内容已保留。')),
        action: SnackBarAction(
          label: _text(context, 'Append', '追加'),
          onPressed: () {
            if (!mounted) return;
            final current = _composer.text;
            final next = current.trim().isEmpty ? text : '$current\n\n$text';
            _composer.value = TextEditingValue(
              text: next,
              selection: TextSelection.collapsed(offset: next.length),
            );
            _flushDraft();
          },
        ),
      ));
  }

  // ---- Answer recovery (506 items 20-23) ----

  String? _lastUserId() {
    for (final item in _messages.reversed) {
      if (item['role'] == 'user' &&
          item['kind'] == 'text' &&
          '${item['text'] ?? ''}'.trim().isNotEmpty) {
        final id = item['id'];
        return id is String && id.isNotEmpty ? id : null;
      }
    }
    return null;
  }

  String? _lastUserSendId() {
    for (final item in _messages.reversed) {
      if (item['role'] == 'user' &&
          item['kind'] == 'text' &&
          '${item['text'] ?? ''}'.trim().isNotEmpty) {
        final id = item['sendId'];
        return id is String && id.isNotEmpty ? id : null;
      }
    }
    return null;
  }

  bool _hasUnresolvedAnswerFor(List<Map<String, Object?>> rows,
      {required bool busy}) {
    int lastUser = -1;
    for (var i = 0; i < rows.length; i++) {
      final row = rows[i];
      if (row['role'] == 'user' &&
          row['kind'] == 'text' &&
          '${row['text'] ?? ''}'.trim().isNotEmpty) {
        lastUser = i;
      }
    }
    if (lastUser < 0) return false;
    if (busy) {
      for (var i = rows.length - 1; i > lastUser; i--) {
        final row = rows[i];
        if (row['role'] == 'bot' &&
            row['kind'] == 'text' &&
            row['turnSucceeded'] == true) {
          return false;
        }
      }
      return true;
    }
    for (var i = rows.length - 1; i > lastUser; i--) {
      final row = rows[i];
      if (row['role'] != 'bot') continue;
      if (row['kind'] == 'text') {
        if (row['turnSucceeded'] == false) return true;
        // A failure or stop row after the last reply means it did not finish cleanly.
        for (var j = i + 1; j < rows.length; j++) {
          final later = rows[j];
          final tool = later['tool'];
          if (later['role'] == 'bot' &&
              later['kind'] == 'activity' &&
              tool is Map) {
            final name = '${tool['name'] ?? ''}';
            if (name.startsWith('stopped:') || name.startsWith('error:')) {
              return true;
            }
          }
        }
        return false;
      }
      if (row['kind'] == 'activity') {
        final tool = row['tool'];
        final name = tool is Map ? '${tool['name'] ?? ''}' : '';
        if (name.startsWith('stopped:') || name.startsWith('error:')) {
          return true;
        }
      }
    }
    return true;
  }

  AnswerStreamMerger _ensureRecoveryMerger(String thread) {
    final existing = _recoveryMerger;
    if (existing != null && existing.threadId == thread) return existing;
    final created = AnswerStreamMerger(
      thread,
      sendId: _recoveryTargetSendId ?? _lastUserSendId(),
      messageId: _recoveryTargetMessageId ?? _lastUserId(),
    );
    _recoveryMerger = created;
    return created;
  }

  void _resetRecoveryState() {
    _recoveryGeneration++;
    _recoveryMerger = null;
    _recoveryStatus = null;
    _recoverySupported = true;
    _recoveryExplicitlyUnsupported = false;
    _recoveryResyncing = false;
    _recoveryContinuing = false;
    _recoveryQueryInFlight = false;
    _localStopRequested = false;
    _recoveryDismissedKey = null;
    _recoveryPartial = '';
    _recoveryNotice = null;
    _recoveryContinueId = null;
    _recoveryContinueSourceTurnId = null;
    _recoveryTargetSendId = null;
    _recoveryTargetMessageId = null;
  }

  String? _recoveryDismissKey(AnswerRecoveryStatus? status) {
    if (status == null) {
      return _recoveryExplicitlyUnsupported
          ? 'unsupported:${_threadId ?? ''}'
          : null;
    }
    return '${status.state.name}:${status.runId ?? ''}:${status.requestMessageId ?? ''}';
  }

  bool get _shouldShowRecoveryCard {
    final thread = _threadId;
    if (thread == null || thread.isEmpty) return false;
    if (_recoveryExplicitlyUnsupported && !_recoverySupported) {
      return _hasUnresolvedAnswerFor(_messages, busy: _busy || _turn.busy) &&
          _recoveryDismissedKey != 'unsupported:$thread';
    }
    final status = _recoveryStatus;
    if (status == null) return false;
    if (status.state == AnswerRunState.completed ||
        status.state == AnswerRunState.generating) {
      return false;
    }
    return _recoveryDismissedKey != _recoveryDismissKey(status);
  }

  void _reconcileRecoveryWithLoadedSnapshot() {
    final thread = _threadId;
    if (thread == null || thread.isEmpty) return;
    final merger = _recoveryMerger;
    if (merger != null && !_historyWindowActive) {
      merger.applyLocalSnapshot(_messages, busy: _busy || _turn.busy);
    }
    final unresolved =
        _hasUnresolvedAnswerFor(_messages, busy: _busy || _turn.busy);
    if (!unresolved) {
      _recoveryStatus = null;
      _recoveryPartial = '';
      _recoveryDismissedKey = null;
      _recoveryNotice = null;
      _recoveryContinueId = null;
      _recoveryContinueSourceTurnId = null;
      return;
    }
    final status = _recoveryStatus;
    final lastUserId = _lastUserId();
    if (status != null &&
        status.state != AnswerRunState.generating &&
        status.requestMessageId != null &&
        lastUserId != null &&
        status.requestMessageId != lastUserId) {
      _recoveryStatus = null;
      _recoveryPartial = '';
      _recoveryDismissedKey = null;
      _recoveryNotice = null;
      _recoveryContinueId = null;
      _recoveryContinueSourceTurnId = null;
    }
  }

  void _recoverySetState(VoidCallback update) {
    if (!mounted) return;
    setState(update);
  }

  Future<void> _recoverAnswer({
    bool silent = false,
    bool manual = false,
    bool fallbackLoad = true,
  }) async {
    final thread = _threadId;
    if (thread == null || thread.isEmpty || !mounted) return;
    if (_recoveryQueryInFlight && !manual) return;
    if (_recoveryExplicitlyUnsupported && !manual) {
      if (fallbackLoad) await _load(silent: true);
      return;
    }
    final epoch = _draftEpoch;
    final target = _sendTarget;
    final generation = ++_recoveryGeneration;
    _recoveryQueryInFlight = true;
    if (manual) {
      _recoverySetState(() {
        _recoveryResyncing = true;
        _recoveryNotice = null;
        _recoveryDismissedKey = null;
      });
    }
    try {
      final workspace = await _chatWorkspace();
      if (workspace == null ||
          !mounted ||
          !_currentDraft(epoch) ||
          _threadId != thread ||
          _sendTarget != target ||
          generation != _recoveryGeneration) {
        return;
      }
      if (_recoveryExplicitlyUnsupported) {
        if (fallbackLoad || manual) await _load(silent: true);
        return;
      }
      final merger = _ensureRecoveryMerger(thread);
      final sendId = _recoveryTargetSendId ?? _lastUserSendId();
      final messageId = _recoveryTargetMessageId ?? _lastUserId();
      final result = await AnswerRecoveryApi.recover(
        workspace: workspace,
        botId: target.bot,
        groupId: target.group,
        threadId: thread,
        sendId: sendId,
        messageId: messageId,
        includeSnapshot: true,
      );
      if (!mounted ||
          !_currentDraft(epoch) ||
          _threadId != thread ||
          _sendTarget != target ||
          generation != _recoveryGeneration) {
        return;
      }
      if (await _chatWorkspace() != workspace ||
          !mounted ||
          !_currentDraft(epoch) ||
          _threadId != thread ||
          _sendTarget != target ||
          generation != _recoveryGeneration) {
        // Workspace switched while the old answer was in flight: discard it.
        return;
      }
      if (!result.supported) {
        if (result.explicitlyUnsupported ||
            result.errorCode == 'unsupported_host') {
          _recoverySetState(() {
            _recoverySupported = false;
            _recoveryExplicitlyUnsupported = true;
            _recoveryResyncing = false;
            _recoveryStatus = null;
            _recoveryNotice = null;
            _recoveryPartial = merger.preservedText.isNotEmpty
                ? merger.preservedText
                : _recoveryPartial;
          });
          if (fallbackLoad) {
            await _load(silent: true);
          } else {
            _reconcileRecoveryWithLoadedSnapshot();
            _reconcileFollowUpReminders();
          }
          return;
        }
        if (_currentDraft(epoch) && _threadId == thread) {
          _recoverySetState(() {
            _recoveryResyncing = false;
            if (manual || !silent) {
              _recoveryNotice = _text(
                  context,
                  'Could not check the answer. Check your connection and try again.',
                  '无法核对回答，请检查网络后重试。');
            }
          });
        }
        return;
      }
      merger.applyResult(result);
      final status = result.status;
      final capabilities = result.capabilities;
      final supported = capabilities.answerStatus || capabilities.snapshot;
      final partial = merger.preservedText;
      final finalText = merger.finalReplyText;
      final finalId = merger.finalReplyMessageId;
      if (!mounted || !_currentDraft(epoch) || _threadId != thread) return;
      _recoverySetState(() {
        _recoverySupported = supported;
        _recoveryExplicitlyUnsupported = false;
        _recoveryStatus = status;
        _recoveryResyncing = false;
        _recoveryNotice = null;
        _recoveryPartial = partial;
        if (manual) _recoveryDismissedKey = null;
        if (result.hasSnapshot && !_historyWindowActive) {
          final rows = <String, Map<String, Object?>>{
            for (final row in result.messages)
              if ('${row['id'] ?? ''}'.isNotEmpty)
                '${row['id']}': Map<String, Object?>.from(row),
          };
          final order = <String>[
            for (final row in result.messages)
              if ('${row['id'] ?? ''}'.isNotEmpty) '${row['id']}',
          ];
          if (finalId != null &&
              finalId.isNotEmpty &&
              finalText != null &&
              finalText.isNotEmpty) {
            rows[finalId] = <String, Object?>{
              ...?rows[finalId],
              'id': finalId,
              'role': 'bot',
              'kind': 'text',
              'text': finalText,
              if (status?.runId != null) 'turnId': status!.runId,
              if (status?.requestMessageId != null)
                'requestMessageId': status!.requestMessageId,
              'turnTerminal': true,
              'turnSucceeded': true,
            };
            if (!order.contains(finalId)) order.add(finalId);
          }
          _messages = [for (final id in order) rows[id]!];
          _messageKeys.removeWhere((_, key) => key.currentContext == null);
        } else if (finalId != null &&
            finalId.isNotEmpty &&
            finalText != null &&
            finalText.isNotEmpty) {
          final idx =
              _messages.indexWhere((m) => '${m['id'] ?? ''}' == finalId);
          final row = <String, Object?>{
            ...?idx >= 0 ? _messages[idx] : null,
            'id': finalId,
            'role': 'bot',
            'kind': 'text',
            'text': finalText,
            if (status?.runId != null) 'turnId': status!.runId,
            if (status?.requestMessageId != null)
              'requestMessageId': status!.requestMessageId,
            'turnTerminal': true,
            'turnSucceeded': true,
          };
          if (idx >= 0) {
            final next = List<Map<String, Object?>>.from(_messages);
            next[idx] = row;
            _messages = next;
          } else {
            _messages = [..._messages, row];
          }
        }
        if (status != null) {
          if (status.state == AnswerRunState.generating) {
            _busy = true;
            if (_turn.text.isEmpty && partial.isNotEmpty) {
              _turn.text = partial;
              _turn.busy = true;
              _turn.runStateKnown = true;
              _turn.phase = 'executing';
              _turn.revision++;
            } else {
              _turn.rehydrateFromSnapshot(
                  busy: true, busySince: status.startedAt, activity: 'working');
            }
            _recoveryPartial = partial;
          } else {
            _busy = false;
            if (_turn.busy || _turn.text.isNotEmpty || _turn.phase != 'idle') {
              _turn.finishFromSnapshot();
            }
            if (status.state == AnswerRunState.completed) {
              _recoveryPartial = '';
              _recoveryStatus = null;
              _recoveryDismissedKey = null;
            } else {
              _recoveryPartial = partial;
              _recoveryDismissedKey = null;
            }
          }
        }
      });
      if (manual && mounted && _currentDraft(epoch) && _threadId == thread) {
        if (status?.state == AnswerRunState.generating) {
          _deliveryNotice(_text(context,
              'Still generating. Following this run.', '仍在生成，正在继续接收本轮内容。'));
        } else if (status?.state == AnswerRunState.completed) {
          _deliveryNotice(_text(
              context,
              'Answer filled in from the conversation snapshot.',
              '已从会话快照补齐回答。'));
        }
      }
    } finally {
      _recoveryQueryInFlight = false;
    }
  }

  void _consumeRecoveryFrame(Map<String, Object?> frame) {
    final merger = _recoveryMerger;
    if (merger == null) return;
    final event = AnswerRecoveryEvent.fromFrame(frame);
    if (event.type.isEmpty) return;
    if (!merger.consumeEvent(event)) return;
    if (merger.state == AnswerRunState.completed) {
      _recoveryPartial = '';
      return;
    }
    final partial = merger.preservedText;
    if (partial.isNotEmpty) _recoveryPartial = partial;
  }

  void _noteLocalInterruption() {
    final partial = _recoveryMerger?.preservedText ?? _recoveryPartial;
    if (!mounted) return;
    final thread = _threadId;
    if (thread == null || thread.isEmpty) return;
    final stopped = _localStopRequested;
    final existing = _recoveryStatus;
    if (existing?.state == AnswerRunState.stopped) return;
    if (existing?.state == AnswerRunState.interrupted &&
        !stopped &&
        partial.isEmpty) {
      return;
    }
    if (partial.isEmpty && !_hasUnresolvedAnswerFor(_messages, busy: false)) {
      return;
    }
    _recoverySetState(() {
      _recoveryPartial = partial;
      _recoverySupported = true;
      _recoveryExplicitlyUnsupported = false;
      _recoveryStatus = AnswerRecoveryStatus(
        state: stopped ? AnswerRunState.stopped : AnswerRunState.interrupted,
        reason: stopped ? 'user_stopped' : 'run_interrupted',
        capabilities:
            existing?.capabilities ?? AnswerRecoveryCapabilities.unsupported,
        runId: existing?.runId ?? _recoveryMerger?.currentTurnId,
        requestMessageId: existing?.requestMessageId ?? _lastUserId(),
        partialText: partial,
        startedAt: existing?.startedAt,
        updatedAt: DateTime.now().millisecondsSinceEpoch,
      );
      _recoveryDismissedKey = null;
      _recoveryNotice = null;
    });
  }

  void _keepRecoveryAsIs() {
    if (!mounted) return;
    setState(() {
      final status = _recoveryStatus;
      if (!_recoverySupported && _recoveryExplicitlyUnsupported) {
        _recoveryDismissedKey = 'unsupported:${_threadId ?? ''}';
      } else {
        _recoveryDismissedKey = _recoveryDismissKey(status);
      }
      _recoveryNotice = null;
    });
  }

  void _viewRecoveryConversation() {
    if (!mounted) return;
    setState(() {
      final status = _recoveryStatus;
      if (!_recoverySupported && _recoveryExplicitlyUnsupported) {
        _recoveryDismissedKey = 'unsupported:${_threadId ?? ''}';
      } else {
        _recoveryDismissedKey = _recoveryDismissKey(status);
      }
    });
    _scrollToBottom(animate: false);
  }

  Future<void> _resyncAnswer() async {
    if (_recoveryResyncing || _recoveryContinuing) return;
    if (_recoveryExplicitlyUnsupported) {
      await _load(silent: true);
      if (!mounted) return;
      _reconcileRecoveryWithLoadedSnapshot();
      _reconcileFollowUpReminders();
      return;
    }
    await _recoverAnswer(manual: true);
  }

  Future<void> _continueAnswer() async {
    final status = _recoveryStatus;
    final thread = _threadId;
    if (status == null ||
        !status.canOfferContinue ||
        thread == null ||
        thread.isEmpty ||
        _recoveryContinuing) {
      return;
    }
    final epoch = _draftEpoch;
    final target = _sendTarget;
    final workspace = await _chatWorkspace();
    if (workspace == null ||
        !mounted ||
        !_currentDraft(epoch) ||
        _threadId != thread ||
        _sendTarget != target) {
      return;
    }
    _recoverySetState(() {
      _recoveryContinuing = true;
      _recoveryNotice = null;
    });
    final confirmed = await showContinueAnswerConfirmDialog(context);
    if (confirmed != true) {
      if (mounted && _currentDraft(epoch) && _threadId == thread) {
        _recoverySetState(() => _recoveryContinuing = false);
      }
      return;
    }
    if (!mounted ||
        !_currentDraft(epoch) ||
        _threadId != thread ||
        _sendTarget != target ||
        await _chatWorkspace() != workspace) {
      if (mounted && _currentDraft(epoch) && _threadId == thread) {
        _recoverySetState(() => _recoveryContinuing = false);
      }
      return;
    }
    final sourceKey = '${status.runId}|${status.requestMessageId}';
    if (_recoveryContinueSourceTurnId != sourceKey ||
        _recoveryContinueId == null) {
      _recoveryContinueId = AnswerRecoveryApi.newContinueId();
      _recoveryContinueSourceTurnId = sourceKey;
    }
    final result = await AnswerRecoveryApi.continueAnswer(
      workspace: workspace,
      botId: target.bot,
      groupId: target.group,
      threadId: thread,
      continueId: _recoveryContinueId!,
      sendId: _recoveryTargetSendId ?? _lastUserSendId(),
      messageId: _recoveryTargetMessageId ?? _lastUserId(),
      turnId: status.runId,
    );
    if (!mounted ||
        !_currentDraft(epoch) ||
        _threadId != thread ||
        _sendTarget != target ||
        await _chatWorkspace() != workspace) {
      return;
    }
    if (result.unsupported) {
      _recoverySetState(() {
        _recoveryContinuing = false;
        _recoverySupported = false;
        _recoveryExplicitlyUnsupported = true;
        _recoveryNotice = _text(
            context,
            'Safe continue is unavailable. Recovery is read-only.',
            '当前不支持安全继续，仅可只读恢复。');
      });
      return;
    }
    if (result.accepted) {
      _recoverySetState(() {
        _recoveryContinuing = false;
        _recoveryNotice = null;
        _recoveryDismissedKey = null;
        _recoveryStatus = null;
        _recoveryPartial = '';
      });
      if (!mounted) return;
      _deliveryNotice(result.replayed
          ? _text(
              context,
              'This answer was already continued. Re-syncing to follow that turn.',
              '这条回答已经继续过，正在重新同步以跟进那一轮。')
          : _text(
              context,
              'Started a new turn continuing this answer. It may use credits.',
              '已新开一轮继续这条回答，可能产生费用。'));
      await _load(silent: true);
      if (!mounted || !_currentDraft(epoch) || _threadId != thread) return;
      unawaited(_recoverAnswer(silent: true, fallbackLoad: false));
      return;
    }
    if (result.alreadyContinued) {
      _recoverySetState(() {
        _recoveryContinuing = false;
        _recoveryDismissedKey = null;
        _recoveryNotice = _text(
            context,
            'Another device already continued this answer. Re-syncing instead of starting another request.',
            '另一台设备已经继续了这条回答，将重新同步而不会再次发起请求。');
      });
      await _load(silent: true);
      if (!mounted || !_currentDraft(epoch) || _threadId != thread) return;
      unawaited(_recoverAnswer(silent: true, fallbackLoad: false));
      return;
    }
    if (result.unconfirmed) {
      _recoverySetState(() {
        _recoveryContinuing = false;
        _recoveryNotice = _text(
            context,
            'Continue result unknown. Re-sync before trying again; no promise about charges.',
            '继续请求的结果未知，请先重新同步再决定，无法保证没有计费。');
      });
      return;
    }
    _recoverySetState(() {
      _recoveryContinuing = false;
      _recoveryNotice = result.code == 'answer_stopped'
          ? _text(context, 'A stopped answer is not continued.', '已停止的回答不会继续。')
          : _text(
              context,
              'The answer could not be continued. Re-syncing to check its state.',
              '无法继续这条回答，将重新同步核对状态。');
    });
    await _load(silent: true);
    if (!mounted || !_currentDraft(epoch) || _threadId != thread) return;
    unawaited(_recoverAnswer(silent: true, fallbackLoad: false));
  }

  Future<void> _refreshDeliveryStatus() async {
    final epoch = _draftEpoch;
    final workspace = await _draftWorkspace;
    if (workspace == null || !mounted || !_currentDraft(epoch)) return;
    final target = _sendTarget;
    final ledger = MozeDeliveryLedger.forWorkspace(workspace);
    await ledger.ensureLoaded();
    if (!mounted || !_currentDraft(epoch)) return;
    final awaitingBefore = ledger
        .forThread(
          botId: target.bot,
          groupId: target.group,
          threadId: target.thread,
        )
        .where((entry) =>
            entry.status == MozeSendStatus.awaitingConfirmation &&
            entry.fingerprint != null)
        .toList();
    await ledger.reconcileSnapshot(_messages);
    if (!mounted || !_currentDraft(epoch)) return;
    // A persisted pending entry keeps no body. Without in-memory text it
    // cannot call send-status; only a matching sendId row confirms it, and
    // otherwise it stays pending confirmation with params_missing.
    for (final entry in awaitingBefore) {
      final now = ledger.bySendId(entry.sendId);
      if (now?.status == MozeSendStatus.awaitingConfirmation &&
          now?.text == null) {
        await _ChatDelivery.reconcilePersistedPending(
          ledger: ledger,
          sendId: entry.sendId,
          snapshotMessages: _messages,
        );
        if (!mounted || !_currentDraft(epoch)) return;
      }
    }
    var outboxItems = const <Map<String, Object?>>[];
    if (defaultTargetPlatform == TargetPlatform.android &&
        workspace.startsWith('mac:') &&
        target.group.isEmpty &&
        _validChatTarget(target)) {
      outboxItems = await _ChatDelivery.outboxItems(workspace, target);
      if (!mounted || !_currentDraft(epoch)) return;
      final confirmed = <String>{};
      for (final row in outboxItems) {
        final id = row['id'];
        if (id is! String) continue;
        if (_messages.any((message) => message['sendId'] == id)) {
          confirmed.add(id);
        }
      }
      if (confirmed.isNotEmpty) {
        for (final id in confirmed) {
          if (await _ChatDelivery.resolveOutboxConfirmed(
              workspace, target, id)) {
            await ledger.markDelivered(id);
          }
        }
        if (!mounted || !_currentDraft(epoch)) return;
        outboxItems = await _ChatDelivery.outboxItems(workspace, target);
        if (!mounted || !_currentDraft(epoch)) return;
      }
    }
    for (final row in outboxItems) {
      final id = row['id'];
      if (id is! String) continue;
      final text = row['text'] is String ? row['text'] as String : null;
      final status = row['blocked'] == true
          ? MozeSendStatus.failed
          : MozeSendStatus.queuedOnPhone;
      final existing = ledger.bySendId(id);
      if (existing == null ||
          (existing.status != MozeSendStatus.awaitingConfirmation &&
              existing.status != status)) {
        await ledger.record(
          MozeDeliveryEntry(
            sendId: id,
            workspace: workspace,
            botId: target.bot,
            groupId: target.group,
            threadId: target.thread,
            status: status,
            createdAt: existing?.createdAt ?? DateTime.now(),
          ),
          text: text ?? existing?.text,
        );
      } else if (existing.text == null && text != null) {
        await ledger.record(existing, text: text);
      }
    }
    if (!mounted || !_currentDraft(epoch)) return;
    // After a restart, a transcript row with the same sendId proves the
    // earlier pending send arrived. Never leave the identical draft armed to
    // be sent again as a second message; user-typed changes stay untouched.
    if (!mozeIsComposing(_composer.value) && _composer.text.trim().isNotEmpty) {
      for (final entry in awaitingBefore) {
        final now = ledger.bySendId(entry.sendId);
        if (now?.status != MozeSendStatus.delivered) continue;
        final draftFingerprint = mozeDeliveryFingerprint(
          workspace: workspace,
          botId: target.bot,
          groupId: target.group,
          threadId: target.thread,
          text: _composer.text.trim(),
        );
        if (draftFingerprint == entry.fingerprint) {
          _composer.clear();
          _flushDraft();
          break;
        }
      }
    }
    final entries = ledger.forThread(
      botId: target.bot,
      groupId: target.group,
      threadId: target.thread,
    );
    if (!mounted || !_currentDraft(epoch)) return;
    setState(() {
      _deliveryLedger = ledger;
      _threadDeliveryEntries = entries;
      _deliveryOutboxItems = outboxItems;
    });
  }

  Future<void> _cancelPendingDelivery(MozeDeliveryEntry entry) async {
    if (!entry.cancellable) {
      _showDeliveryBoundaryNotice();
      return;
    }
    final epoch = _draftEpoch;
    final target = _sendTarget;
    final workspace = await _draftWorkspace;
    if (workspace == null || !mounted || !_currentDraft(epoch)) return;
    final outcome =
        await _ChatDelivery.cancelQueued(workspace, target, entry.sendId);
    if (!mounted || !_currentDraft(epoch)) return;
    final ledger = MozeDeliveryLedger.forWorkspace(workspace);
    switch (outcome.outcome) {
      case PhoneCancelOutcome.cancelled:
        await ledger.remove(entry.sendId);
        final text = outcome.text ?? entry.text ?? '';
        if (!mounted || !_currentDraft(epoch)) return;
        if (text.isEmpty) {
          await _refreshDeliveryStatus();
          return;
        }
        final composing = mozeIsComposing(_composer.value);
        if (_composer.text.trim().isEmpty && !composing) {
          // Restore through the controller so the draft is persisted.
          _composer.value = TextEditingValue(
            text: text,
            selection: TextSelection.collapsed(offset: text.length),
          );
          _flushDraft();
          await _refreshDeliveryStatus();
          if (!mounted) return;
          if (_currentDraft(epoch)) {
            _deliveryNotice(_text(
                context,
                'Message cancelled and restored as a draft.',
                '已撤回消息，内容已恢复到草稿。'));
            _composerFocus.requestFocus();
          }
        } else {
          // Never overwrite text the person is currently typing or composing.
          await _refreshDeliveryStatus();
          if (_currentDraft(epoch)) _showCancelledDraftNotice(text);
        }
      case PhoneCancelOutcome.notFound:
        // A receipt won the race. Verified delivery wins; do not restore a draft.
        await ledger.markDelivered(entry.sendId);
        await _refreshDeliveryStatus();
        if (!mounted) return;
        if (_currentDraft(epoch)) {
          _deliveryNotice(_text(context,
              'Already delivered. The receipt was kept.', '消息已送达，已保留送达结果。'));
        }
      case PhoneCancelOutcome.notCancellable:
        await ledger.markStatus(entry.sendId, MozeSendStatus.failed,
            reason: 'paused');
        await _refreshDeliveryStatus();
        if (_currentDraft(epoch)) _showDeliveryBoundaryNotice();
      case PhoneCancelOutcome.failed:
      case PhoneCancelOutcome.closed:
        if (_currentDraft(epoch)) {
          _deliveryNotice(_text(
              context,
              'Could not cancel this message. Check the conversation.',
              '无法撤回这条消息，请核对会话。'));
        }
    }
  }

  MozeSendStatus? _deliveryStatusForMessage(Map<String, Object?> item) {
    final sendId = item['sendId'];
    if (sendId is String && sendId.isNotEmpty) {
      // A transcript row from the server is a real receipt.
      return MozeSendStatus.delivered;
    }
    final messageId = '${item['id'] ?? ''}';
    if (messageId.isEmpty) return null;
    for (final entry in _threadDeliveryEntries) {
      if (entry.messageId == messageId) return entry.status;
    }
    return null;
  }

  List<MozeDeliveryEntry> _localPendingEntries() {
    final serverSendIds = <String>{
      for (final message in _messages)
        if (message['sendId'] is String) message['sendId'] as String,
    };
    final rows = <MozeDeliveryEntry>[];
    final seen = <String>{};
    for (final entry in _threadDeliveryEntries) {
      if (entry.status == MozeSendStatus.delivered) continue;
      if (serverSendIds.contains(entry.sendId)) continue;
      if (!seen.add(entry.sendId)) continue;
      rows.add(entry);
    }
    for (final row in _deliveryOutboxItems) {
      final id = row['id'];
      if (id is! String || serverSendIds.contains(id) || !seen.add(id))
        continue;
      rows.add(MozeDeliveryEntry(
        sendId: id,
        workspace: _deliveryLedger?.workspace ?? '',
        botId: widget.botId,
        groupId: widget.groupId,
        threadId: _threadId ?? '',
        status: row['blocked'] == true
            ? MozeSendStatus.failed
            : MozeSendStatus.queuedOnPhone,
        createdAt: row['created'] is int
            ? DateTime.fromMillisecondsSinceEpoch(row['created'] as int)
            : null,
        text: row['text'] is String ? row['text'] as String : null,
      ));
    }
    rows.sort((a, b) => (a.createdAt?.millisecondsSinceEpoch ?? 0)
        .compareTo(b.createdAt?.millisecondsSinceEpoch ?? 0));
    return rows;
  }

  Future<void> _stop() async {
    final epoch = _draftEpoch;
    _localStopRequested = true;
    if (_turn.text.isNotEmpty && _recoveryPartial.isEmpty) {
      _recoveryPartial = _turn.text;
    }
    try {
      validateStopChat(_ids);
      await _native.invokeMethod<void>('stopChat', _ids);
      if (!mounted || !_currentDraft(epoch)) return;
      setState(() => _turn.opening = null);
      await _load();
      if (!mounted || !_currentDraft(epoch)) return;
      unawaited(_recoverAnswer(silent: true, fallbackLoad: false));
    } on PlatformException catch (error) {
      _localStopRequested = false;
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
                MozePageRoute(builder: (_) => const LocalLlmPage()),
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

  /// Restores the original text of a rewritten message. Failure keeps the
  /// rewritten text in place and tells the person without discarding anything.
  Future<void> _revertHumanizeMessage(Map<String, Object?> item) async {
    final epoch = _draftEpoch;
    final msgId = '${item['id'] ?? ''}';
    final threadId = _threadId ?? '';
    if (msgId.isEmpty ||
        threadId.isEmpty ||
        _revertingMessageIds.contains(msgId)) {
      return;
    }
    setState(() => _revertingMessageIds.add(msgId));
    try {
      final res = await _mozeBoardChannel.invokeMapMethod<String, Object?>(
        'localLlmRevertMessage',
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
      _notice(error.message ??
          _text(context, 'Could not restore the original text. Try again.',
              '恢复原文失败，请重试。'));
    } catch (_) {
      if (mounted && _currentDraft(epoch)) {
        _notice(_text(context,
            'Could not restore the original text. Try again.', '恢复原文失败，请重试。'));
      }
    } finally {
      if (_currentDraft(epoch)) {
        setState(() => _revertingMessageIds.remove(msgId));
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
      sheetAnimationStyle: MozeMotion.sheetStyle(context),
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
          current: () =>
              mounted && _currentDraft(epoch) && thread == _threadId);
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
      final payload = <String, Object?>{
        ..._ids,
        if (threadId != null) 'threadId': threadId,
        'action': action,
        'title': title ?? _title,
        'pinned': pinned ?? false,
        if (action == 'fork') 'latest': true,
      };
      if (action == 'fork') {
        validateChatThreadAction(payload);
      }
      final result = await _native.invokeMapMethod<String, Object?>(
          'chatThreadAction', payload);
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

  void _rememberModelOption(Map<String, Object?> row) {
    String firstText(List<Object?> values) {
      for (final value in values) {
        final text = '${value ?? ''}'.trim();
        if (text.isNotEmpty) return text;
      }
      return '';
    }

    final label = firstText([
      row['modelLabel'],
      row['modelName'],
      row['label'],
      row['modelId'],
    ]);
    final model = firstText([row['modelId'], row['model']]);
    if (label.isEmpty || model.isEmpty) return;
    final instance = firstText([row['instanceId']]);
    final tail = model.split('/').last;
    _modelLabels['$instance|$model'] = label;
    _modelLabels['$instance|$tail'] = label;
    _modelLabels['*|$model'] = label;
    _modelLabels['*|$tail'] = label;
  }

  void _rememberModelOptions(Iterable<Map<String, Object?>> rows) {
    for (final row in rows) {
      _rememberModelOption(row);
    }
    if (mounted) _modelLabelRevision.value++;
  }

  Future<void> _ensureModelCatalog({bool force = false}) {
    if (_modelCatalogLoaded) return Future<void>.value();
    final active = _modelCatalogRequest;
    if (active != null) return active;
    if (_modelCatalogAttempted && !force) return Future<void>.value();
    _modelCatalogAttempted = true;
    late final Future<void> request;
    request = () async {
      try {
        final rows = _maps(await _native
            .invokeListMethod<Object?>('getChatModels')
            .timeout(const Duration(seconds: 8)));
        _rememberModelOptions(rows);
        _modelCatalogLoaded = true;
      } catch (e, st) {
          // Older hosts/tests may not implement the catalog, or the request may // be slow. Keep the snapshot label/engine fallback and allow an // explicit later retry without ever blocking the transcript.
          mozeLog.warn('chat_page', 'caught exception in chat_page._rememberModelOptions', e, st);
        } finally {
        if (identical(_modelCatalogRequest, request)) {
          _modelCatalogRequest = null;
        }
      }
    }();
    _modelCatalogRequest = request;
    return request;
  }

  String? _cachedModelLabel(String? instance, String? model) {
    final id = model?.trim() ?? '';
    if (id.isEmpty) return null;
    final inst = instance?.trim() ?? '';
    final tail = id.split('/').last;
    return _modelLabels['$inst|$id'] ??
        _modelLabels['$inst|$tail'] ??
        _modelLabels['*|$id'] ??
        _modelLabels['*|$tail'];
  }

  String _readableModelLabel(String raw) {
    final value = raw.trim();
    if (value.isEmpty) return '';
    final parts = value.split('/').where((part) => part.isNotEmpty).toList();
    if (parts.isNotEmpty && parts.length >= 2) {
      final instance = parts.first;
      final rest = parts.sublist(1).join('/');
      final known = _cachedModelLabel(instance, rest) ??
          _cachedModelLabel(instance, parts.last);
      if (known != null) return known;
    }
    return _cachedModelLabel(null, parts.last) ??
        (parts.isEmpty ? value : parts.last);
  }

  Future<void> _resolveLoadedModelLabel(int epoch) async {
    final instance = _modelInstanceId;
    final model = _modelId;
    if (model == null || model.trim().isEmpty) return;
    var label = _cachedModelLabel(instance, model);
    if (label == null) {
      await _ensureModelCatalog();
      if (!mounted || !_currentDraft(epoch)) return;
      label = _cachedModelLabel(instance, model);
    }
    if (!mounted || !_currentDraft(epoch)) return;
    if (_modelInstanceId != instance || _modelId != model) return;
    if (label != null && label != _engine) {
      setState(() => _engine = label);
    }
  }

  void _refreshModelLabels({bool force = false}) {
    unawaited(_ensureModelCatalog(force: force).then((_) {
      if (!mounted) return;
      unawaited(_resolveLoadedModelLabel(_draftEpoch));
    }));
  }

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
      _rememberModelOptions(models);
      if (!mounted || !_currentDraft(epoch)) return;
      final resolved = _cachedModelLabel(_modelInstanceId, _modelId);
      if (resolved != null && resolved != _engine) {
        setState(() => _engine = resolved);
      }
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
                top: false,
                child: ConstrainedBox(
                  constraints: BoxConstraints(
                      maxHeight: MediaQuery.sizeOf(sheetContext).height * .76),
                  child: ListView(
                    padding: const EdgeInsets.only(top: 4, bottom: 8),
                    shrinkWrap: true,
                    children: [
                      Center(
                        child: Container(
                          width: 36,
                          height: 4,
                          margin: const EdgeInsets.only(bottom: 8),
                          decoration: BoxDecoration(
                            color: Theme.of(sheetContext)
                                .colorScheme
                                .onSurfaceVariant
                                .withValues(alpha: .38),
                            borderRadius: BorderRadius.circular(999),
                          ),
                        ),
                      ),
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
          builder: (dialogContext) {
            final scheme = Theme.of(dialogContext).colorScheme;
            return Dialog(
              alignment: Alignment.topCenter,
              insetPadding: const EdgeInsets.fromLTRB(16, 64, 16, 16),
              backgroundColor: Colors.transparent,
              elevation: 0,
              child: ConstrainedBox(
                constraints: const BoxConstraints(maxWidth: 510),
                child: MozeLiquidSurface(
                  shape: AppShape.xl,
                  color: SurfaceLevel.floatingOf(scheme).colorOf(scheme),
                  style: mozeGlassStyle(scheme, menu: true),
                  shadows: [
                    BoxShadow(
                      color: scheme.shadow.withValues(alpha: .12),
                      blurRadius: 28,
                      offset: const Offset(0, 8),
                    ),
                  ],
                  child: panel(dialogContext),
                ),
              ),
            );
          },
        );
      } else {
        await showModalBottomSheet<void>(
          context: context,
          isScrollControlled: true,
          showDragHandle: false,
          backgroundColor: Colors.transparent,
          elevation: 0,
          sheetAnimationStyle: MozeMotion.sheetStyle(context),
          constraints: const BoxConstraints(maxWidth: 560),
          builder: (sheetContext) {
            final scheme = Theme.of(sheetContext).colorScheme;
            return Padding(
              padding: EdgeInsets.only(
                  bottom: MediaQuery.viewInsetsOf(sheetContext).bottom),
              child: MozeLiquidSurface(
                shape: const RoundedSuperellipseBorder(
                  borderRadius: BorderRadius.vertical(top: Radius.circular(28)),
                ),
                color: SurfaceLevel.floatingOf(scheme).colorOf(scheme),
                style: mozeGlassStyle(scheme, menu: true),
                child: panel(sheetContext),
              ),
            );
          },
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

  bool get _isZh801 =>
      Localizations.localeOf(context).languageCode.startsWith('zh');

  void _onCarryAskStoreChanged() {
    if (mounted) setState(() {});
  }

  void _onPrivacyForCarry801() {
    final privacy = MozePrivacyExclusions.shared;
    for (final tid in privacy.revokedThreadIds) {
      _carrySourceRowCache.remove(tid);
      _carryAskStore.purgeRevokedSource(
        workspace: _activeWorkspaceScope,
        threadId: tid,
      );
      unawaited(_actionDraftStore.markThreadRevoked(_activeWorkspaceScope, tid));
    }
    if (privacy.isRevokedThread(_threadId)) {
      _purgeRevokedCurrentThread();
      return;
    }
    if (mounted) {
      setState(() {
        _messages = <Map<String, Object?>>[
          for (final m in _messages)
            if (!privacy.isRevokedThread('${m['threadId'] ?? _threadId ?? ''}'))
              m,
        ];
        _recomputeAwayChanges();
      });
    }
  }

  /// 撤权 / 来源权限撤销立即生效：清空本机可见消息、当前流式正文与后台缓存，
  /// 丢弃已积压的流式回合缓冲，后续迟到 delta / 历史拉取也不会把内容重新带回屏幕。
  void _purgeRevokedCurrentThread() {
    final tid = _threadId;
    if (tid != null && tid.isNotEmpty) {
      _liveAnswersByThread[tid]?.reset();
      final fresh = LiveAnswerTracker(threadId: tid);
      _liveAnswersByThread[tid] = fresh;
      _liveTracker = fresh;
      _chatTurnsByThread[_turnKey(tid)]?.reset(tid);
      _awayController.purgeThread(tid, notify: false);
    } else {
      _liveTracker?.reset();
    }
    _lastLiveStructuralRevision = _liveTracker?.structuralRevision ?? 0;
    _lastLiveTrackerRevision = _liveTracker?.revision ?? 0;
    _awayController.clearSummary(notify: false);
    _carrySourceRowCache.clear();
    if (mounted) {
      setState(() {
        _messages = <Map<String, Object?>>[];
        _busy = false;
        _localStopRequested = false;
        _recomputeAwayChanges();
      });
    }
  }

  /// ④ 按本地单调游标汇总上次读过之后的变化（按 messageId 去重，不按时间戳）。
  /// 只读/重算展示状态，绝不推进已读游标；游标只由「读到这里 / 全部已读」推进。
  void _recomputeAwayChanges({Set<String>? freshMessageIds}) {
    if (!mounted) {
      _awayController.clearSummary(notify: false);
      return;
    }
    _awayController.recompute(
      threadId: _threadId,
      messages: _messages,
      isZh: _isZh801,
      isRevoked: MozePrivacyExclusions.shared.isRevokedThread,
      freshMessageIds: freshMessageIds,
      notify: false,
    );
  }

  /// 实时拉取指定来源会话当前存活行（不受分页窗口限制）；返回 null 表示不可读/撤权。
  Future<Map<String, Map<String, Object?>>?> _fetchCarrySourceRows(
    String sourceThreadId,
    List<CarryRefItem> group,
  ) async {
    if (sourceThreadId.isEmpty) return null;
    if (MozePrivacyExclusions.shared.isRevokedThread(sourceThreadId)) {
      return const <String, Map<String, Object?>>{};
    }
    final result = <String, Map<String, Object?>>{};
    if (sourceThreadId == _threadId) {
      for (final m in _messages) {
        final id = '${m['id'] ?? ''}';
        if (id.isNotEmpty) result[id] = m;
      }
    }
    final cached = _carrySourceRowCache[sourceThreadId];
    if (cached != null) result.addAll(cached);

    // 以宿主实时快照核实来源（防止本地分页缓存未反映另一端的删除/修改/撤权）：
    // 非满页窗口且不含目标 sourceId → 确认已丢失（清除旧缓存，报 missing）；
    // 含目标 sourceId 但 text 已变 → 覆盖进 result，validate 指纹比对报 changed。
    final probeList =
        <String>{for (final item in group) item.sourceId}.take(8).toList();
    for (final mid in probeList) {
      try {
        final raw = await _native.invokeMapMethod<String, Object?>(
          'loadChatMessages',
          <String, Object?>{
            ..._ids,
            'threadId': sourceThreadId,
            'around': mid,
            'limit': 25,
          },
        ).timeout(const Duration(seconds: 6));
        if (raw == null || raw['messages'] is! List) {
          return null;
        }
        final rawMsgs = raw['messages'] as List;
        final fetched = <String, Map<String, Object?>>{};
        for (final m in rawMsgs) {
          if (m is Map) {
            final row = Map<String, Object?>.from(m);
            final id = '${row['id'] ?? ''}';
            if (id.isNotEmpty) fetched[id] = row;
          }
        }
        if (!fetched.containsKey(mid)) {
          if (rawMsgs.length < 25) {
            result.remove(mid);
            _carrySourceRowCache[sourceThreadId]?.remove(mid);
            continue;
          }
        }
        result.addAll(fetched);
        final cache = _carrySourceRowCache.putIfAbsent(
            sourceThreadId, () => <String, Map<String, Object?>>{});
        cache.addAll(fetched);
      } on MissingPluginException {
        if (!result.containsKey(mid)) return null;
      } catch (_) {
        return null;
      }
    }
    return result;
  }

  /// 发送前校验：来源丢失/变化/撤权/私密跨会话/跨工作区时弹出「重选 / 移除失效项 / 取消」。
  Future<List<CarryRefItem>?> _validateCarryBeforeSend(
    List<CarryRefItem> snapshot,
    String draftKey,
    String typedText,
  ) async {
    final bySourceThread = <String, List<CarryRefItem>>{};
    for (final item in snapshot) {
      bySourceThread.putIfAbsent(item.sourceThreadId, () => []).add(item);
    }
    final rowsByThread = <String, Map<String, Map<String, Object?>>?>{};
    for (final entry in bySourceThread.entries) {
      rowsByThread[entry.key] =
          await _fetchCarrySourceRows(entry.key, entry.value);
      if (!mounted) return null;
    }
    final issues = <CarryIssue>[
      ..._carryAskStore.validate(
        currentWorkspace: _activeWorkspaceScope,
        draftKey: draftKey,
        rowsLookup: (tid) => rowsByThread[tid],
        candidates: snapshot,
      ),
    ];
    // 额外保护：若目标草稿桶本身是私密会话，非私密来源可以带入；但若来源本身是私密会话
    // 且目标桶不同 thread（跨会话），CarryAskStore.validate 与 privateCrossThread 会拦截。
    if (issues.isEmpty) return snapshot;

    if (!mounted) return null;
    final choice = await showDialog<String>(
      context: context,
      builder: (d) => AlertDialog(
        key: const ValueKey('carry-send-blocked-dialog'),
        title: Text(_isZh801 ? '部分引用不能原样发送' : 'Quotes need review'),
        content: SizedBox(
          width: 420,
          child: SingleChildScrollView(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                for (final issue in issues)
                  Padding(
                    padding: const EdgeInsets.only(bottom: 8),
                    child: Text(
                      '• 「${_shortExcerpt801(issue.item.excerpt, 28)}」（${_isZh801 ? issue.reasonZh() : issue.reasonEn()}）',
                      style: const TextStyle(fontSize: 13),
                    ),
                  ),
                Text(
                  _isZh801
                      ? '为避免带着过期或失效引用误发，本次未发送。你的输入文字与引用草稿均已保留。'
                      : 'Not sent. Your draft text and quotes are preserved.',
                  style: TextStyle(
                      fontSize: 12, color: Theme.of(d).colorScheme.outline),
                ),
              ],
            ),
          ),
        ),
        actions: [
          TextButton(
            key: const ValueKey('carry-blocked-reselect'),
            onPressed: () => Navigator.pop(d, 'reselect'),
            child: Text(_isZh801 ? '返回来源重选' : 'Re-select at source'),
          ),
          TextButton(
            key: const ValueKey('carry-blocked-cancel'),
            onPressed: () => Navigator.pop(d, 'cancel'),
            child: Text(_isZh801 ? '保留草稿，暂不发送' : 'Keep draft & cancel'),
          ),
          FilledButton(
            key: const ValueKey('carry-blocked-drop'),
            onPressed: () => Navigator.pop(d, 'drop'),
            child: Text(_isZh801 ? '移除失效项后发送' : 'Drop invalid & send'),
          ),
        ],
      ),
    );
    if (!mounted || choice == null || choice == 'cancel') return null;
    if (choice == 'reselect') {
      await _jumpToCarrySource(issues.first.item);
      return null;
    }
    // 'drop'：只移除明确失效的项，保留仍有效引用。
    final badIds = <String>{for (final e in issues) e.item.refId};
    final valid = <CarryRefItem>[
      for (final e in snapshot)
        if (!badIds.contains(e.refId)) e
    ];
    for (final id in badIds) {
      _carryAskStore.remove(draftKey, id);
    }
    if (valid.isEmpty && typedText.isEmpty && _pendingAttachments.isEmpty) {
      _deliveryNotice(_isZh801
          ? '失效引用已移除，无正文可发送。'
          : 'Invalid quotes removed; nothing to send.');
      return null;
    }
    return valid;
  }

  String _shortExcerpt801(String raw, int maxChars) {
    final t = raw.trim().replaceAll(RegExp(r'\s+'), ' ');
    return t.length <= maxChars ? t : '${t.substring(0, maxChars)}…';
  }

  Future<void> _scheduleSelectionAsTodo(
    Map<String, Object?> item,
    String selected, {
    int? rangeStart,
    int? rangeEnd,
    String? sourceText,
  }) async {
    final clean = selected.trim();
    if (clean.isEmpty || !mounted) return;
    final ws = _activeWorkspaceScope;
    final nowMs = DateTime.now().millisecondsSinceEpoch;
    final tz = DateTime.now().timeZoneOffset.inMinutes;
    final privacy = MozePrivacyExclusions.shared;
    final isPrivate = privacy.isPrivateThread(_threadId);
    final msgId = '${item['id'] ?? ''}'.trim();
    final draft = mozeBuildActionDraftFromSelection(
      excerpt: clean,
      workspaceScope: ws,
      nowMs: nowMs,
      tzOffsetMinutes: tz,
      threadId: _threadId,
      messageId: msgId.isEmpty ? null : msgId,
      rangeStart: rangeStart,
      rangeEnd: rangeEnd,
      privateSource: isPrivate,
    );
    final ref = CarryRefItem.create(
      workspace: ws,
      sourceThreadId: _threadId ?? '',
      sourceId: msgId,
      excerpt: clean,
      fullContext: sourceText ?? clean,
      kind: CarryRefKind.text,
      sourceLabel: '',
      rangeStart: rangeStart,
      rangeEnd: rangeEnd,
    );
    await showAndRunActionDraftPreview(
      context,
      draft: draft,
      store: _actionDraftStore,
      onJumpToSource: () async {
        if (!mounted || msgId.isEmpty) return false;
        final sameThread =
            ref.sourceThreadId.isEmpty || ref.sourceThreadId == _threadId;
        if (sameThread) {
          final found = _messages.any((m) => '${m['id'] ?? ''}' == msgId);
          if (!found) return false;
        }
        await _jumpToCarrySource(ref);
        return true;
      },
    );
    if (mounted) setState(() {});
  }

  Future<void> _buildActionDraftFromCarryItems() async {
    final items = _carryAskStore.itemsFor(_threadId ?? '');
    if (items.isEmpty || !mounted) return;
    final ws = _activeWorkspaceScope;
    final nowMs = DateTime.now().millisecondsSinceEpoch;
    final tz = DateTime.now().timeZoneOffset.inMinutes;
    final first = items.first;
    final draft = mozeBuildActionDraftFromSelection(
      excerpt: first.excerpt,
      extraExcerpts: [for (final e in items.skip(1)) e.excerpt],
      workspaceScope: ws,
      nowMs: nowMs,
      tzOffsetMinutes: tz,
      threadId: first.sourceThreadId.isEmpty ? _threadId : first.sourceThreadId,
      messageId: first.sourceId.isEmpty ? null : first.sourceId,
      rangeStart: first.rangeStart,
      rangeEnd: first.rangeEnd,
      privateSource: first.privateThread || MozePrivacyExclusions.shared.isPrivateThread(first.sourceThreadId),
    );
    final draftKey = _threadId ?? '';
    final res = await showAndRunActionDraftPreview(
      context,
      draft: draft,
      store: _actionDraftStore,
      onJumpToSource: () async {
        await _jumpToCarrySource(first);
        return true;
      },
    );
    if (!mounted || res == null || !res.confirmed) return;
    for (final item in items) {
      _carryAskStore.remove(draftKey, item.refId);
    }
    setState(() {});
  }

  List<Widget> _buildActionDraftReceipts(Map<String, Object?> item) {
    final msgId = '${item['id'] ?? ''}';
    if (msgId.isEmpty) return const [];
    final store = _actionDraftStore;
    final ws = _activeWorkspaceScope;
    return [
      ListenableBuilder(
        listenable: store,
        builder: (context, _) {
          final drafts = store.forSourceMessage(ws, msgId);
          if (drafts.isEmpty) return const SizedBox.shrink();
          return Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            mainAxisSize: MainAxisSize.min,
            children: [
              for (final d in drafts)
                ActionDraftReceiptStrip(
                  key: ValueKey('action-draft-strip-host-${d.draftId}'),
                  draftId: d.draftId,
                  store: store,
                  currentWorkspaceId: ws,
                  sourceAvailable: !d.sourceRevoked,
                  onJumpToSource: () async {
                    if (!mounted || d.sourceRevoked) return false;
                    if (_threadId != d.threadId) return false;
                    final found =
                        _messages.any((m) => '${m['id'] ?? ''}' == msgId);
                    if (!found) return false;
                    Map<String, Object?>? srcRow;
                    for (final m in _messages) {
                      if ('${m['id'] ?? ''}' == msgId) {
                        srcRow = m;
                        break;
                      }
                    }
                    final fullText = '${srcRow?['text'] ?? d.excerpt}';
                    final exc = d.excerpt.isNotEmpty
                        ? d.excerpt
                        : (fullText.length <= 24
                            ? fullText
                            : fullText.substring(0, 24));
                    await _jumpToCarrySource(CarryRefItem.create(
                      workspace: d.workspaceId,
                      sourceThreadId: d.threadId ?? '',
                      sourceId: msgId,
                      excerpt: exc,
                      fullContext: fullText,
                      kind: CarryRefKind.text,
                      sourceLabel: '',
                      rangeStart: d.sourceRangeStart,
                      rangeEnd: d.sourceRangeEnd,
                    ));
                    return true;
                  },
                ),
            ],
          );
        },
      ),
    ];
  }

  Future<void> _addCarryFromMessageExcerpt(
    Map<String, Object?> item,
    String excerpt, {
    CarryRefKind kind = CarryRefKind.text,
    int? rangeStart,
    int? rangeEnd,
    String? sourceText,
  }) async {
    final clean = excerpt.trim();
    if (clean.isEmpty) return;
    final tid = _threadId ?? '';
    final msgId = '${item['id'] ?? ''}'.trim();
    if (tid.isEmpty || msgId.isEmpty) {
      // 未持久化：保留精确选段意图，受控轮询待真实 msgId 出现后自动补挂，绝不静默引用全文。
      final dup = _pendingCarryIntents.any((e) => e['clean'] == clean);
      if (!dup) {
        _pendingCarryIntents.add({
          'excerpt': excerpt,
          'clean': clean,
          'kind': kind,
          'rangeStart': rangeStart,
          'rangeEnd': rangeEnd,
          'sourceText': sourceText,
          'sourcePreview': '${item['text'] ?? ''}',
          'ticks': 0,
        });
      }
      _startCarryIntentTimer();
      _deliveryNotice(_isZh801
          ? '这段内容尚未落盘，已保留选区引用意图，落盘后自动加入（不会引用全文）。'
          : 'Message not saved yet; selection intent kept until persisted (never full text).');
      return;
    }
    final full = '${item['text'] ?? clean}';
    final isPrivate = MozePrivacyExclusions.shared.isPrivateThread(tid);
    int? effStart;
    if (rangeStart != null) {
      final src = sourceText;
      final base =
          (src != null && src.isNotEmpty) ? math.max(0, full.indexOf(src)) : 0;
      effStart = resolveCarryStartWithHint(full, clean, rangeStart + base) ??
          (rangeStart + base).clamp(0, full.length);
    } else {
      effStart = resolveCarryStartWithHint(full, clean, null);
    }
    final ref = CarryRefItem.create(
      workspace: _activeWorkspaceScope,
      sourceThreadId: tid,
      sourceId: msgId,
      excerpt: clean,
      fullContext: full,
      kind: kind,
      sourceLabel: _title.trim().isEmpty
          ? (_isZh801 ? '当前会话' : 'Current chat')
          : _title.trim(),
      privateThread: isPrivate,
      rangeStart: effStart,
    );
    _carrySourceRowCache.putIfAbsent(
        tid, () => <String, Map<String, Object?>>{})[msgId] = item;

    // 跨会话需明确选目标草稿：若其它草稿桶已有引用，弹出目标草稿选择。
    final otherBuckets = _carryAskStore.draftKeysWithItems(
      workspace: _activeWorkspaceScope,
      excluding: tid,
    );
    if (otherBuckets.isNotEmpty) {
      final targetTid = otherBuckets.first;
      if (!mounted) return;
      final targetCount = _carryAskStore.itemsFor(targetTid).length;
      final picked = await showModalBottomSheet<String>(
        context: context,
        showDragHandle: true,
        builder: (bctx) => SafeArea(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Padding(
                padding: const EdgeInsets.fromLTRB(16, 0, 16, 8),
                child: Text(
                  _isZh801
                      ? '这段引用放进哪个草稿？'
                      : 'Which draft should receive this quote?',
                  style: const TextStyle(
                      fontWeight: FontWeight.w600, fontSize: 15),
                ),
              ),
              ListTile(
                key: const ValueKey('carry-target-existing'),
                leading: const Icon(Icons.merge_type_outlined),
                title: Text(_isZh801
                    ? '并入另一会话已有草稿（$targetCount 段引用）并返回'
                    : 'Merge into existing draft ($targetCount quotes) & return'),
                onTap: () => Navigator.pop(bctx, 'existing'),
              ),
              ListTile(
                key: const ValueKey('carry-target-current'),
                leading: const Icon(Icons.chat_bubble_outline),
                title: Text(_isZh801
                    ? '放进当前会话「${(_title.isEmpty ? '当前会话' : _title)}」草稿'
                    : 'Keep in current draft'),
                onTap: () => Navigator.pop(bctx, 'current'),
              ),
              const SizedBox(height: 8),
            ],
          ),
        ),
      );
      if (!mounted || picked == null) return;
      if (picked == 'existing') {
        final added = _carryAskStore.addItem(
          targetTid,
          ref,
          allowCrossThread: true,
        );
        if (added) {
          _deliveryNotice(
              _isZh801 ? '已并入目标草稿引用（未发送）。' : 'Added to target draft.');
        }
        await _switchThread(targetTid);
        return;
      }
    }

    try {
      final added = _carryAskStore.addItem(tid, ref);
      _deliveryNotice(added
          ? (_isZh801 ? '已加入引用（未发送，可继续补充）' : 'Added to quotes (not sent)')
          : (_isZh801 ? '这段引用已在列表中' : 'Quote already in list'));
    } on StateError catch (e) {
      _deliveryNotice(e.message == 'private_thread_cannot_cross'
          ? (_isZh801 ? '私密会话片段不能跨会话引用。' : 'Private quote cannot cross threads')
          : (_isZh801 ? '跨会话引用需先明确选择目标草稿。' : 'Choose a target draft first.'));
    }
  }

  void _startCarryIntentTimer() {
    if (_carryIntentTimer?.isActive == true) return;
    _carryIntentTimer = Timer.periodic(const Duration(milliseconds: 700), (_) {
      _flushPendingCarryIntents();
    });
  }

  Future<void> _flushPendingCarryIntents() async {
    if (!mounted) {
      _carryIntentTimer?.cancel();
      return;
    }
    if (_pendingCarryIntents.isEmpty) {
      _carryIntentTimer?.cancel();
      return;
    }
    final ready = <Map<String, Object?>>[];
    final still = <Map<String, Object?>>[];
    var expiredCount = 0;
    for (final intent in _pendingCarryIntents) {
      final clean = '${intent['clean'] ?? ''}';
      final ticks = ((intent['ticks'] as int?) ?? 0) + 1;
      intent['ticks'] = ticks;
      Map<String, Object?>? found;
      for (final m in _messages) {
        final mid = '${m['id'] ?? ''}'.trim();
        if (mid.isEmpty) continue;
        final mt = '${m['text'] ?? ''}';
        if (mt.contains(clean)) {
          found = m;
          break;
        }
      }
      if (found != null && '${found['id'] ?? ''}'.trim().isNotEmpty) {
        ready.add({'intent': intent, 'item': found});
      } else if (ticks >= 40) {
        expiredCount++;
      } else {
        still.add(intent);
      }
    }
    _pendingCarryIntents
      ..clear()
      ..addAll(still);
    if (_pendingCarryIntents.isEmpty) _carryIntentTimer?.cancel();
    for (final r in ready) {
      final intent = Map<String, Object?>.from(r['intent'] as Map);
      final item = Map<String, Object?>.from(r['item'] as Map);
      await _addCarryFromMessageExcerpt(
        item,
        '${intent['excerpt']}',
        kind: (intent['kind'] as CarryRefKind?) ?? CarryRefKind.text,
        rangeStart: intent['rangeStart'] as int?,
        rangeEnd: intent['rangeEnd'] as int?,
        sourceText: intent['sourceText'] as String?,
      );
    }
    if (expiredCount > 0 && mounted) {
      _deliveryNotice(_isZh801
          ? '有选段消息长时间未落盘，未生成引用（原文未改动，可稍后重选）。'
          : 'Some messages were not persisted; no full-text fallback used.');
    }
  }

  Future<void> _jumpToCarrySource(CarryRefItem ref) async {
    if (!mounted) return;
    if (ref.sourceThreadId.isNotEmpty && ref.sourceThreadId != _threadId) {
      await _switchThread(ref.sourceThreadId);
    }
    if (!mounted) return;
    Map<String, Object?>? targetMsg;
    for (final m in _messages) {
      if ('${m['id'] ?? ''}' == ref.sourceId) {
        targetMsg = m;
        break;
      }
    }
    final msgText =
        targetMsg != null ? '${targetMsg['text'] ?? ''}' : ref.fullContext;
    final effStart =
        resolveCarryStartWithHint(msgText, ref.excerpt, ref.rangeStart) ??
            ref.rangeStart;
    _carryHighlightTimer?.cancel();
    setState(() {
      _carryHighlightMessageId = ref.sourceId;
      _carryHighlightExcerpt = ref.excerpt;
      _carryHighlightStart = effStart;
      _carryHighlightTick++;
    });
    _carryHighlightTimer = Timer(const Duration(milliseconds: 3000), () {
      if (!mounted) return;
      setState(() {
        _carryHighlightMessageId = null;
        _carryHighlightExcerpt = null;
        _carryHighlightStart = null;
      });
    });
    _jumpToSearchMessage(ref.sourceId, highlight: true);
  }

  /// ② 阅读岔路：基于真实分支身份 fork 追问；主页 `_threadId`、`_composer`、滚动位置完全不动。
  Future<void> _openBranchFollowup(Map<String, Object?> item) async {
    final originTid = _threadId;
    final msgId = '${item['id'] ?? ''}';
    final text = '${item['text'] ?? ''}'.trim();
    if (originTid == null || originTid.isEmpty || msgId.isEmpty || text.isEmpty)
      return;
    final originTitle = _title.isEmpty ? '当前会话' : _title;
    final workspaceScope = _activeWorkspaceScope;
    final botId = widget.botId;
    final groupId = widget.groupId;
    final baseIds = Map<String, Object?>.from(_ids)..['threadId'] = originTid;
    final zh = _isZh801;
    final counter = ++_carryRefCounter;

    final panel = Builder(builder: (sheetCtx) {
      return BranchFollowupPanel(
        originThreadId: originTid,
        originMessageId: msgId,
        excerpt: text.length > 180 ? '${text.substring(0, 180)}…' : text,
        originPresent: () => _messages.any((m) => '${m['id'] ?? ''}' == msgId),
        findExistingBranch: () {
          try {
            final nodes =
                _currentBranchTree().branchesAtMessage(originTid, msgId);
            final candidates = <BranchOriginCandidate>[
              for (final n in nodes)
                BranchOriginCandidate(
                  threadId: n.threadId,
                  originThreadId: n.originThreadId ?? originTid,
                  originMessageId: n.originMessageId,
                ),
            ];
            return findExistingBranchThreadId(candidates, msgId,
                excludeThreadId: originTid);
          } catch (_) {
            return null;
          }
        },
        onFork: (clientRequestId) async {
          final res = await _native.invokeMapMethod<String, Object?>(
            'chatThreadAction',
            buildForkThreadAction(
              botId: botId,
              groupId: groupId,
              threadId: originTid,
              messageId: msgId,
              branchLeafId: msgId,
              title: _shortExcerpt801(text, 24),
              clientRequestId: clientRequestId,
            ),
          );
          final id = res?['threadId'];
          return id is String && id.isNotEmpty ? id : null;
        },
        onSendQuestion: (branchThreadId, question) async {
          await _ChatDelivery.send(
            target: (bot: botId, group: groupId, thread: branchThreadId),
            workspace: workspaceScope,
            reviewContext: context,
            current: () => mounted,
            text: question,
          );
        },
        onLoadBranchBotMessages: (branchThreadId) async {
          try {
            final raw = await _native.invokeMapMethod<String, Object?>(
              'loadChatMessages',
              <String, Object?>{
                ...baseIds,
                'threadId': branchThreadId,
                'limit': 40,
              },
            ).timeout(const Duration(seconds: 6));
            final out = <Map<String, Object?>>[];
            final rows = raw?['messages'];
            if (rows is List) {
              for (final r in rows) {
                if (r is Map && '${r['role'] ?? ''}' != 'user') {
                  final m = Map<String, Object?>.from(r);
                  if ('${m['text'] ?? ''}'.trim().isNotEmpty) out.add(m);
                }
              }
            }
            for (final m in out) {
              _carrySourceRowCache.putIfAbsent(branchThreadId,
                  () => <String, Map<String, Object?>>{})['${m['id']}'] = m;
            }
            return out;
          } catch (_) {
            return const <Map<String, Object?>>[];
          }
        },
        onAdoptToMainDraft:
            (answerText, branchThreadId, branchMessageId) async {
          if (!mounted) return false;
          // 明确目标草稿（主线会话草稿）+ 预览 + 二次确认；采纳的是引用，不自动发送。
          final confirmed = await showDialog<bool>(
            context: context,
            builder: (d) => AlertDialog(
              key: const ValueKey('branch-adopt-target-dialog'),
              title: Text(zh ? '采纳到主线草稿引用' : 'Adopt as draft quote'),
              content: SingleChildScrollView(
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(zh
                        ? '目标草稿：会话「$originTitle」（仅写入草稿引用，不自动发送）\n来源：岔路回答 ${branchMessageId.isEmpty ? '' : branchMessageId}'
                        : 'Target draft: $originTitle (not auto-sent)'),
                    const Divider(height: 20),
                    Text(answerText, style: const TextStyle(fontSize: 13)),
                  ],
                ),
              ),
              actions: [
                TextButton(
                  key: const ValueKey('branch-adopt-cancel'),
                  onPressed: () => Navigator.pop(d, false),
                  child: Text(zh ? '取消' : 'Cancel'),
                ),
                FilledButton(
                  key: const ValueKey('branch-adopt-confirm'),
                  onPressed: () => Navigator.pop(d, true),
                  child: Text(zh ? '确认加入草稿' : 'Add to draft'),
                ),
              ],
            ),
          );
          if (!mounted || confirmed != true) return false;
          final isPrivate =
              MozePrivacyExclusions.shared.isPrivateThread(originTid);
          final ref = CarryRefItem.create(
            workspace: workspaceScope,
            sourceThreadId: branchThreadId,
            sourceId: branchMessageId.isEmpty
                ? 'ans-$counter-$branchMessageId'
                : branchMessageId,
            excerpt: answerText,
            fullContext: answerText,
            kind: CarryRefKind.answer,
            sourceLabel: zh ? '岔路回答' : 'Branch answer',
            privateThread: isPrivate,
          );
          _carrySourceRowCache.putIfAbsent(branchThreadId,
                  () => <String, Map<String, Object?>>{})[ref.sourceId] =
              <String, Object?>{
            'id': ref.sourceId,
            'text': answerText,
            'role': 'assistant'
          };
          try {
            _carryAskStore.addItem(originTid, ref, allowCrossThread: true);
            return true;
          } catch (_) {
            return false;
          }
        },
        onCloseAndReturnToOrigin: () {
          if (Navigator.of(sheetCtx).canPop()) {
            Navigator.of(sheetCtx).pop('origin');
          }
        },
        onCloseOnly: () {
          if (Navigator.of(sheetCtx).canPop()) {
            Navigator.of(sheetCtx).pop('close');
          }
        },
        onOpenFullBranch: (branchTid) {
          if (Navigator.of(sheetCtx).canPop())
            Navigator.of(sheetCtx).pop('full');
          Future<void>.microtask(() async {
            if (mounted) await _switchThread(branchTid);
          });
        },
        onOpenBranchTree: () {
          if (Navigator.of(sheetCtx).canPop())
            Navigator.of(sheetCtx).pop('tree');
          Future<void>.microtask(() {
            if (mounted) _openBranchTreeSheet();
          });
        },
      );
    });

    final String? result;
    if (Theme.of(context).platform == TargetPlatform.macOS) {
      // Mac：右侧停靠阅读面板（复用非模态视觉规格，不破坏 Mac 主分栏）。
      result = await showDialog<String>(
        context: context,
        barrierColor: Colors.black26,
        builder: (dctx) => Align(
          alignment: Alignment.centerRight,
          child: Padding(
            padding: const EdgeInsets.all(16),
            child: Material(
              elevation: 6,
              borderRadius: BorderRadius.circular(14),
              clipBehavior: Clip.antiAlias,
              child: SizedBox(
                width: 440,
                height:
                    (MediaQuery.sizeOf(dctx).height - 32).clamp(240.0, 900.0),
                child: panel,
              ),
            ),
          ),
        ),
      );
    } else {
      result = await showModalBottomSheet<String>(
        context: context,
        isScrollControlled: true,
        showDragHandle: false,
        builder: (bctx) => Padding(
          padding:
              EdgeInsets.only(bottom: MediaQuery.viewInsetsOf(bctx).bottom),
          child: SizedBox(
            height: (MediaQuery.sizeOf(bctx).height * 0.78).clamp(260.0, 820.0),
            child: panel,
          ),
        ),
      );
    }
    if (!mounted) return;
    if (result == 'origin') {
      // 回到原段：原会话本来就没切走；若分支面板中打开过完整分支再回来，也确保在原会话定位。
      if (_threadId != originTid) {
        await _switchThread(originTid);
      }
      if (mounted) _jumpToMessage(msgId, highlight: true);
    }
  }

  /// ③ 采纳某个方案到新草案：只写草稿文本，绝不自动发送、不改原安排。
  Future<void> _adoptCompareToDraft(String text) async {
    await _adoptCompareDraftCore(text);
  }

  Future<bool> _adoptCompareDraftCore(String text,
      {String? diffSummary}) async {
    final clean = text.trim();
    if (clean.isEmpty || !mounted) return false;
    final summaryText = (diffSummary ?? '').trim();
    _selectScreen(_ChatScreen.chat);
    final existing = _composer.text.trim();
    String action = 'replace-empty';
    if (existing.isNotEmpty) {
      final choice = await showDialog<String>(
        context: context,
        builder: (d) => AlertDialog(
          key: const ValueKey('compare-adopt-draft-dialog'),
          title: Text(_isZh801 ? '写入草稿草案' : 'Adopt into draft'),
          content: SingleChildScrollView(
            child: Text(_isZh801
                ? '当前草稿已有内容，选择写入方式（仅写入草稿，不会自动发送）：${summaryText.isNotEmpty ? '\n\n$summaryText' : ''}'
                : 'Current draft is not empty. Choose how to place the adopted text:'),
          ),
          actions: [
            TextButton(
              key: const ValueKey('compare-adopt-cancel'),
              onPressed: () => Navigator.pop(d, 'cancel'),
              child: Text(_isZh801 ? '取消' : 'Cancel'),
            ),
            TextButton(
              key: const ValueKey('compare-adopt-append'),
              onPressed: () => Navigator.pop(d, 'append'),
              child: Text(_isZh801 ? '追加到草稿末尾' : 'Append to draft'),
            ),
            FilledButton(
              key: const ValueKey('compare-adopt-replace'),
              onPressed: () => Navigator.pop(d, 'replace'),
              child: Text(_isZh801 ? '替换为新草案' : 'Replace draft'),
            ),
          ],
        ),
      );
      if (!mounted || choice == null || choice == 'cancel') return false;
      action = choice;
    }
    if (!mounted) return false;
    final next = action == 'append' ? '$existing\n\n$clean' : clean;
    _replaceDraftText(next);
    _composer.selection =
        TextSelection.collapsed(offset: _composer.text.length);
    _saveDraftSoon();
    _composerCollapsed.value = false;
    try {
      unawaited(mozeFrontendChannel.invokeMethod<void>('saveWidgetState', {
        'key': 'compare-adopt_last_receipt_v1',
        'state': {
          'mode': summaryText.isNotEmpty ? 'partial' : 'full',
          'action': action,
          'newPlan': clean,
          'diffSummary': summaryText,
          'writtenAtMs': DateTime.now().millisecondsSinceEpoch,
        },
      }));
    } catch (e, st) {
          mozeLog.warn('chat_page', 'caught exception in chat_page.now', e, st);
        }
    _deliveryNotice(summaryText.isNotEmpty
        ? (_isZh801
            ? '已确认只采纳部分变化并写入新草案（未发送，差异摘要已生成）'
            : 'Selected changes written to draft (not sent)')
        : (_isZh801 ? '已写入新草案（未发送，确认后再发）' : 'Draft updated (not sent)'));
    return true;
  }

  void _quoteMessage(Map<String, Object?> item) {
    setState(() {
      _replyTarget = item;
      _v070ComposerSummaryExpanded = false;
    });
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
    final msgId = '${item['id'] ?? ''}';
    final humanizedMeta = item['humanized'];
    final isHumanized = humanizedMeta is Map &&
        '${humanizedMeta['originalText'] ?? ''}'.trim().isNotEmpty;
    final humanizing =
        msgId.isNotEmpty && _humanizingMessageIds.contains(msgId);
    final reverting = msgId.isNotEmpty && _revertingMessageIds.contains(msgId);
    final canHumanize = !user &&
        !_hasRichCardContent(text) &&
        msgId.isNotEmpty &&
        (_threadId ?? '').isNotEmpty;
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
        action(
          'carry_ask',
          _text(context, 'Ask with this', '带着问（引用这段）'),
          Icons.format_quote_outlined,
        ),
        if (!user)
          action(
            'branch_followup',
            _text(context, 'Follow up this passage', '追问这段（阅读岔路）'),
            Icons.call_split_outlined,
          ),
        if (user)
          action('edit', _text(context, 'Edit as new', '编辑后重发'),
              Icons.edit_outlined),
        if (retry != null)
          action('retry', _text(context, 'Retry in composer', '重新编辑提问'),
              Icons.refresh),
        if (canHumanize)
          action(
            'humanize',
            humanizing
                ? _text(context, 'Rewriting…', '润色中…')
                : isHumanized
                    ? _text(context, 'Re-humanize', '再说人话')
                    : _text(context, 'Humanize', '说人话'),
            Icons.auto_awesome_outlined,
          ),
        if (isHumanized)
          action(
            'toggleOriginal',
            _showOriginalMessageIds.contains(msgId)
                ? _text(context, 'Show humanized', '看人话')
                : _text(context, 'Show original', '看原文'),
            Icons.swap_horiz,
          ),
        if (isHumanized && !reverting)
          action('revert', _text(context, 'Undo rewrite', '撤销改写'), Icons.undo),
        action('followup', _text(context, 'Follow up', '跟进这件事'),
            Icons.fact_check_outlined),
        if ('${item['id'] ?? ''}'.isNotEmpty)
          action('branch', _text(context, 'Branch from here', '从这里分支'),
              Icons.alt_route_rounded),
        if (!user &&
            item['requestPending'] != true &&
            !(item['turnId'] != null && item['turnTerminal'] == false))
          action('compare', _text(context, 'Compare answer', '加入对照'),
              Icons.compare_arrows_rounded),
        action('folder', _text(context, 'Save to folder', '收进资料夹'),
            Icons.folder_copy_outlined),
        action('doc', _text(context, 'Turn into doc', '转为可编辑文稿'),
            Icons.edit_document),
        action('remind', _text(context, 'Remind me later', '稍后提醒'),
            Icons.alarm_add_outlined),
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
      case 'carry_ask':
        unawaited(_addCarryFromMessageExcerpt(item, '${item['text'] ?? ''}'));
      case 'branch_followup':
        unawaited(_openBranchFollowup(item));
      case 'followup':
        final created = item['createdAt'] is num
            ? (item['createdAt'] as num).toInt()
            : (item['at'] is num
                ? (item['at'] as num).toInt()
                : DateTime.now().millisecondsSinceEpoch);
        await openMozeV070FollowUpForMessage(
          context,
          workspace: _activeWorkspaceScope,
          botId: widget.botId.isEmpty ? null : widget.botId,
          threadId: _threadId,
          messageId: msgId.isEmpty ? null : msgId,
          text: text,
          receivedAtMs: created,
          tzOffsetMinutes: DateTime.now().timeZoneOffset.inMinutes,
        );
      case 'branch':
        await _forkFromMessage(item);
      case 'compare':
        _stageOrCompareMessage(item);
      case 'folder':
        await _saveMessageToContextFolder(item);
      case 'doc':
        await _turnMessageIntoDoc(item);
      case 'remind':
        await _openSetReminderForMessage(item);
      case 'humanize':
        if (canHumanize && !humanizing) {
          await _humanizeMessage(item);
        }
      case 'toggleOriginal':
        if (isHumanized && msgId.isNotEmpty && mounted) {
          setState(() {
            if (!_showOriginalMessageIds.remove(msgId)) {
              _showOriginalMessageIds.add(msgId);
            }
          });
        }
      case 'revert':
        if (isHumanized && !reverting) {
          await _revertHumanizeMessage(item);
        }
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
    final events = _messages.where(_isActivityRecord).toList();
    final activePlans = MozeAssistant700Store.shared
        .plansFor(_activeWorkspaceScope)
        .where((p) => p.status != 'done' && p.status != 'cancelled')
        .toList(growable: false);
    final pendingDeliveries = _localPendingEntries();
    final running = _busy || _sending;
    final hasLiveState =
        running || activePlans.isNotEmpty || pendingDeliveries.isNotEmpty;
    showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      showDragHandle: true,
      builder: (sheetContext) {
        final reduced = MediaQuery.disableAnimationsOf(sheetContext);
        final sheetScheme = Theme.of(sheetContext).colorScheme;
        return SafeArea(
          child: SizedBox(
            height: MediaQuery.sizeOf(sheetContext).height * .72,
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Padding(
                  padding: const EdgeInsets.fromLTRB(24, 8, 24, 12),
                  child: Text(
                      _text(sheetContext, 'Conversation activity', '会话活动'),
                      style: Theme.of(sheetContext).textTheme.titleLarge),
                ),
                if (running)
                  Padding(
                    padding: const EdgeInsets.fromLTRB(16, 0, 16, 8),
                    child: Material(
                      color: SurfaceLevel.card.colorOf(sheetScheme),
                      shape: AppShape.lg,
                      child: ListTile(
                        leading: reduced
                            ? AppIcon(Icons.sync,
                                size: 20, color: sheetScheme.primary)
                            : SizedBox.square(
                                dimension: 20,
                                child: CircularProgressIndicator(
                                  strokeWidth: 2,
                                  color: sheetScheme.primary,
                                ),
                              ),
                        title: Text(_activePhaseLabel(sheetContext)),
                        subtitle: Text(
                          _chatLayoutVisible('timer') &&
                                  _turn.thinkingElapsedMs >= 1000
                              ? '${(_turn.thinkingElapsedMs / 1000).floor()}s'
                              : _text(sheetContext, 'Current turn active',
                                  '当前对话轮次进行中'),
                        ),
                        trailing: _busy
                            ? OutlinedButton(
                                onPressed: () {
                                  Navigator.pop(sheetContext);
                                  unawaited(_stop());
                                },
                                child: Text(_text(sheetContext, 'Stop', '停止')),
                              )
                            : null,
                      ),
                    ),
                  ),
                for (final plan in activePlans)
                  Padding(
                    padding: const EdgeInsets.fromLTRB(16, 0, 16, 8),
                    child: Material(
                      color: SurfaceLevel.card.colorOf(sheetScheme),
                      shape: AppShape.lg,
                      child: ListTile(
                        leading: const AppIcon(Icons.devices_other_outlined,
                            size: 20),
                        title: Text(plan.title,
                            maxLines: 1, overflow: TextOverflow.ellipsis),
                        subtitle: Text(
                          '${plan.steps.length} ${_text(sheetContext, 'steps', '步')} · ${plan.status}',
                        ),
                        trailing: const AppIcon(Icons.chevron_right, size: 18),
                        onTap: () {
                          Navigator.pop(sheetContext);
                          _openV070DelegationFromChat();
                        },
                      ),
                    ),
                  ),
                if (pendingDeliveries.isNotEmpty)
                  Padding(
                    padding: const EdgeInsets.fromLTRB(16, 0, 16, 8),
                    child: Material(
                      color: SurfaceLevel.card.colorOf(sheetScheme),
                      shape: AppShape.lg,
                      child: ListTile(
                        leading: const AppIcon(Icons.schedule_send_outlined,
                            size: 20),
                        title: Text(_text(
                          sheetContext,
                          'Pending messages (${pendingDeliveries.length})',
                          '待发送消息（${pendingDeliveries.length}）',
                        )),
                        trailing: const AppIcon(Icons.chevron_right, size: 18),
                        onTap: () {
                          Navigator.pop(sheetContext);
                          _returnToLatest();
                        },
                      ),
                    ),
                  ),
                Expanded(
                  child: events.isEmpty
                      ? Center(
                          child: Padding(
                            padding: const EdgeInsets.symmetric(horizontal: 24),
                            child: Text(
                              hasLiveState
                                  ? _text(sheetContext, 'No tool activity yet',
                                      '暂无工具执行记录')
                                  : _text(sheetContext, 'No activity recorded',
                                      '暂无运行活动'),
                              textAlign: TextAlign.center,
                              style: Theme.of(sheetContext)
                                  .textTheme
                                  .bodyMedium
                                  ?.copyWith(
                                    color: sheetScheme.onSurfaceVariant,
                                  ),
                            ),
                          ),
                        )
                      : ListView.builder(
                          itemCount: events.length,
                          itemBuilder: (context, index) =>
                              _messageDetail(events[index]),
                        ),
                ),
              ],
            ),
          ),
        );
      },
    );
  }

  bool _isActivityRecord(Map<String, Object?> message) {
    if (_neverShowMessage(message)) return false;
    final role = '${message['role'] ?? ''}'.toLowerCase();
    final kind = '${message['kind'] ?? 'text'}'.toLowerCase();
    final text = '${message['text'] ?? ''}'.trim();
    if (_looksLikeLeakedHarness(text)) return false;
    if (_isOrchestrationPrompt(role, text)) return false;
    if (kind == 'activity' ||
        kind == 'tool' ||
        kind == 'routine.run' ||
        kind == 'routine' ||
        kind == 'digest' ||
        kind == 'notice' ||
        kind == 'status') {
      return true;
    }
    final tool = message['tool'];
    if (tool is Map
        ? tool.isNotEmpty
        : (tool != null && '$tool'.trim().isNotEmpty)) {
      return true;
    }
    if ('${message['toolSummary'] ?? ''}'.trim().isNotEmpty ||
        '${message['toolName'] ?? ''}'.trim().isNotEmpty ||
        '${message['toolOutput'] ?? ''}'.trim().isNotEmpty ||
        message['toolError'] == true) {
      return true;
    }
    if (message['diagnostic'] == true ||
        _maps(message['diagnosticGroup']).isNotEmpty) {
      return true;
    }
    final card = message['card'];
    if (card is Map && '${card['tool'] ?? ''}'.trim().isNotEmpty) {
      return true;
    }
    if (text.startsWith('[digest]') ||
        text.startsWith("This run didn't finish:") ||
        isInternalBotNotice(role, text, kind: kind) ||
        isInternalRoutineTranscriptMarker(text)) {
      return true;
    }
    if (role != 'user' && role != 'bot' && role != 'assistant') {
      return text.isNotEmpty;
    }
    return false;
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
      final toolName = '${toolMap['name'] ?? ''}';
      final failed = toolMap['ok'] == false || toolName.startsWith('error');
      // Rescue notices, stop notices and failed turns are conversation outcomes, not
      // tool noise: with tool logs hidden they must still show (a stopped or silent
      // turn that prints nothing otherwise looks identical to the app ignoring you).
      final isRescue = toolMap['rescue'] is Map;
      final isStop =
          toolName.startsWith('stopped:') || message['stoppedBy'] != null;
      // A Super-Brain review row is conversation state, not a tool log line:
      // it stays visible whichever way "Show tools and notices" is set.
      if (messageCarriesSuperBrain(toolMap)) return true;
      final hasInternalActivity = kind == 'activity' ||
          kind == 'routine.run' ||
          kind == 'digest' ||
          toolMap.isNotEmpty ||
          message['toolSummary'] != null ||
          message['toolName'] != null;
      if (!_showToolCalls && hasInternalActivity) {
        if (kind == 'routine.run' || kind == 'digest') return false;
        if (toolName.startsWith('Same call repeated') ||
            text.startsWith('Same call repeated')) {
          return false;
        }
        final isTurnOutcomeError =
            toolName.startsWith('error:') || text.startsWith('error:');
        if (failed &&
            !isRescue &&
            !isStop &&
            !isTurnOutcomeError &&
            (toolMap.isNotEmpty || kind == 'activity')) {
          return false;
        }
        return failed || isRescue || isStop;
      }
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
        _notice(_text(
            context, 'Could not save chat display settings.', '聊天显示设置保存失败。'));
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

  Future<void> _toggleCurrentPrivateSession() async {
    final tid = _threadId;
    if (tid == null || tid.isEmpty) return;
    if (widget.groupId.isNotEmpty || widget.botId.isEmpty) {
      if (mounted) {
        _deliveryNotice(_text(
          context,
          'Group conversations do not support incognito mode yet.',
          '群聊暂不支持无痕私密会话。',
        ));
      }
      return;
    }
    final ws = _activeWorkspaceScope;
    final turningOff = MozePrivacyExclusions.shared.isPrivateThread(tid);
    final turningOn = !turningOff;
    Map<String, Object?>? incognitoOptions;
    if (turningOn) {
      incognitoOptions = await _pickIncognitoOptions(
        title: _text(context, 'Enable incognito mode', '开启无痕私密会话'),
        confirmLabel: _text(context, 'Enable', '开启'),
      );
      if (incognitoOptions == null || !mounted) return;
    }
    try {
      final rawRes = await mozeFrontendChannel.invokeMethod<Object?>('chatThreadAction', {
        'action': 'incognito',
        'botId': widget.botId,
        'groupId': widget.groupId,
        'threadId': tid,
        'incognito': turningOn ? incognitoOptions : null,
      });
      if (rawRes is Map) {
        final returnedInc = rawRes['incognito'];
        final confirmed = turningOn ? returnedInc != null : returnedInc == null;
        if (!confirmed) {
          if (mounted) {
            _deliveryNotice(_text(
              context,
              'Server did not confirm the requested private mode state.',
              '服务端未确认私密状态变更，请稍后重试。',
            ));
          }
          return;
        }
      }
    } on MissingPluginException {
      // Pure widget tests without a native host channel continue locally.
    } catch (e) {
      if (mounted) {
        _deliveryNotice(_text(
            context,
            'Could not update private mode on the server: $e',
            '无法同步更新服务端私密状态：$e'));
      }
      return;
    }
    if (turningOff) {
      MozePrivacyExclusions.shared.unmarkPrivate(tid);
      await MozePrivacyExclusions.shared.unawaitedSave();
      if (mounted) {
        setState(() {});
        _deliveryNotice(_text(
            context,
            'Private mode off for this conversation. Only new messages can be indexed and remembered again.',
            '已取消本会话私密标记。仅此后新发送的消息恢复普通检索与记忆（原私密消息与已清空的摘录不会恢复检索）。'));
      }
    } else {
      await MozeOfflineThreadCache.shared.evictByThreadId(tid);
      await mozeRevokeSourceEverywhere(
        privacy: MozePrivacyExclusions.shared,
        folders: MozeContextFolderStore.shared,
        workspace: ws,
        threadId: tid,
        privateSession: true,
      );
      if (mounted) {
        setState(() {});
        _deliveryNotice(mozePrivateSessionBoundaryText());
      }
    }
  }

  Future<void> _showInChatStatusQuery({
    String? initialQuery,
    VoidCallback? onSendToModel,
  }) async {
    await MozeAssistant700Store.shared.ensureLoaded(_activeWorkspaceScope);
    if (!mounted) return;
    await showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      useSafeArea: true,
      showDragHandle: true,
      builder: (sheetContext) => Padding(
        padding: EdgeInsets.only(
            bottom: MediaQuery.viewInsetsOf(sheetContext).bottom),
        child: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Padding(
                padding: const EdgeInsets.symmetric(horizontal: 16),
                child: Text('事项进展（本地可验证记录）',
                    style: Theme.of(sheetContext).textTheme.titleMedium),
              ),
              MozeStatusQueryPanel(
                workspaceScope: _activeWorkspaceScope,
                initialQuery: initialQuery ?? '刚才那件事怎么样了',
                onSendToModel: onSendToModel,
              ),
            ],
          ),
        ),
      ),
    );
  }

  Future<void> _sendPrompt(String prompt, {bool reportToBoard = false}) async {
    if (_offlineCachedReadOnly) {
      _deliveryNotice(_text(
          context,
          'Offline read-only snapshot. Reconnect before sending.',
          '当前为离线只读快照，请恢复连接后再发送。'));
      return;
    }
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
        if (!origin.mounted)
          throw PlatformException(
              code: 'moze_send_${issue.name}', message: issue.en);
        throw issue.error(origin);
      }
      if (mounted && _currentDraft(epoch))
        _deliveryNotice(_text(context, issue.en, issue.zh));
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
    final kind = '${detail['kind'] ?? ''}'.toLowerCase();
    final text = '${detail['text'] ?? ''}'.trim();
    final tool = detail['tool'];
    final toolMap = tool is Map ? Map<String, Object?>.from(tool) : null;
    final superBrain = toolMap?['superBrain'];
    final card = detail['card'];
    final failed = detail['toolError'] == true ||
        toolMap?['ok'] == false ||
        text.startsWith("This run didn't finish:") ||
        '${toolMap?['name'] ?? ''}'.startsWith('error');
    final running = !failed && toolMap?['partial'] == true;
    String? rawLabel;
    if (superBrain is Map) {
      rawLabel = _text(context, 'Super Brain review', '超级大脑复核');
    } else {
      final candidate = toolMap?['summary'] ??
          toolMap?['stepTitle'] ??
          toolMap?['label'] ??
          toolMap?['name'] ??
          detail['toolSummary'] ??
          detail['toolName'] ??
          (tool is String ? tool : null);
      if (candidate != null && '$candidate'.trim().isNotEmpty) {
        rawLabel = '$candidate'.trim();
      } else if (kind == 'digest' || text.startsWith('[digest]')) {
        rawLabel = _text(context, 'Run summary', '运行摘要');
      } else if (detail['diagnostic'] == true ||
          _maps(detail['diagnosticGroup']).isNotEmpty) {
        rawLabel = _text(context, 'Run details', '运行详情');
      } else if (text.startsWith("This run didn't finish:")) {
        rawLabel = _text(context, 'Run interrupted', '本轮未完成');
      } else if (kind == 'routine.run' ||
          kind == 'routine' ||
          isInternalBotNotice('${detail['role'] ?? ''}', text, kind: kind) ||
          isInternalRoutineTranscriptMarker(text)) {
        rawLabel = _text(context, 'Schedule notice', '计划提示');
      } else if (card is Map && '${card['title'] ?? ''}'.trim().isNotEmpty) {
        rawLabel = '${card['title']}'.trim();
      }
    }
    final label = (rawLabel != null && rawLabel.isNotEmpty)
        ? rawLabel
        : _text(context, 'Tool activity', '工具活动');
    final detailBody = text.isNotEmpty
        ? text
        : [
            if (toolMap?['input'] != null &&
                '${toolMap?['input']}'.trim().isNotEmpty)
              '${_text(context, 'Input', '输入')}:\n${toolMap?['input']}',
            if ((toolMap?['output'] ?? detail['toolOutput']) != null &&
                '${toolMap?['output'] ?? detail['toolOutput']}'
                    .trim()
                    .isNotEmpty)
              '${_text(context, 'Output', '输出')}:\n${toolMap?['output'] ?? detail['toolOutput']}',
          ].join('\n\n');
    final subtitleText = text.startsWith('[digest]')
        ? text.replaceFirst(RegExp(r'^\[digest\]\s*[\u00b7:|-]?\s*'), '').trim()
        : text;
    final scheme = Theme.of(context).colorScheme;
    return ElasticPress(
      child: ListTile(
        dense: true,
        leading: AppIcon(
          failed
              ? Icons.error_outline
              : running
                  ? Icons.sync
                  : toolMap?['ok'] == true
                      ? Icons.check_circle_outline
                      : Icons.bolt_outlined,
          color: failed
              ? scheme.error
              : running
                  ? scheme.primary
                  : null,
        ),
        title: Text(label, maxLines: 2, overflow: TextOverflow.ellipsis),
        subtitle: subtitleText.isEmpty
            ? null
            : Text(subtitleText, maxLines: 3, overflow: TextOverflow.ellipsis),
        trailing: (superBrain is Map || detailBody.isNotEmpty)
            ? const AppIcon(Icons.chevron_right, size: 16)
            : null,
        onTap: superBrain is Map
            ? () => unawaited(
                _showSuperBrainDetails(Map<String, Object?>.from(superBrain)))
            : detailBody.isNotEmpty
                ? () => _showActivityDetail(label, detailBody, failed: failed)
                : null,
      ),
    );
  }

  String get _iuiStateScope =>
      '$_activeWorkspaceScope|${widget.botId}|${widget.groupId ?? ''}|${_threadId ?? ''}';

  bool _hasRichCardContent(String text) {
    if (!hasRichIuiContent(text)) return false;
    return parseIuiMessageBlocks(text, isStreaming: true)
        .any((s) => s is! IuiMarkdownSegment);
  }

  Widget _buildIuiCardWidget(
    Map<String, Object?> spec,
    Map<String, Object?> message,
    int cardIndex,
  ) {
    final msgId = '${message['id'] ?? ''}';
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 4),
      child: FlutterIuiCard(
        key: ValueKey('iui-$msgId-$cardIndex'),
        messageId: msgId,
        cardIndex: cardIndex,
        stateScope: _iuiStateScope,
        persistState: msgId.isNotEmpty,
        settledText: message['settledText'] as String?,
        allowFileActions: msgId.isNotEmpty &&
            message['streaming'] != true &&
            message['role'] != 'user' &&
            message['readonly'] != true &&
            message['settledText'] == null,
        root: spec,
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

  List<IuiMessageSegment> _cachedIuiSegments(
    String msgId,
    String text,
    bool isStreaming,
  ) {
    final cache = _iuiParseCache.putIfAbsent(
      msgId,
      () => IuiIncrementalMessageCache(),
    );
    if (_iuiParseCache.length > 64) {
      _iuiParseCache.remove(_iuiParseCache.keys.first);
    }
    return cache.parse(
      text,
      isStreaming: isStreaming,
      defaultHtmlTitle: _text(context, 'Interactive page', '交互页面'),
    );
  }

  Widget _intelligenceFence(
    String text,
    Map<String, Object?> message, {
    bool isStreaming = false,
    bool compact = false,
    List<IuiMessageSegment>? parsed,
  }) {
    final msgId = '${message['id'] ?? ''}';
    final segments = parsed ??
        (msgId.isNotEmpty
            ? _cachedIuiSegments(msgId, text, isStreaming)
            : parseIuiMessageBlocks(
                text,
                isStreaming: isStreaming,
                defaultHtmlTitle: _text(context, 'Interactive page', '交互页面'),
              ));
    if (segments.length == 1 && segments.first is IuiMarkdownSegment) {
      return ChatMarkdown(
        data: (segments.first as IuiMarkdownSegment).text,
        compact: compact,
        streaming: isStreaming && !compact,
        highlightExcerpt:
            _carryHighlightMessageId == msgId ? _carryHighlightExcerpt : null,
        highlightStart:
            _carryHighlightMessageId == msgId ? _carryHighlightStart : null,
        highlightTick: _carryHighlightTick,
        onCarryAsk: (selected, {rangeStart, rangeEnd, sourceText}) => unawaited(
            _addCarryFromMessageExcerpt(message, selected,
                rangeStart: rangeStart,
                rangeEnd: rangeEnd,
                sourceText: sourceText)),
        onScheduleAsk: (selected, {rangeStart, rangeEnd, sourceText}) =>
            unawaited(_scheduleSelectionAsTodo(message, selected,
                rangeStart: rangeStart,
                rangeEnd: rangeEnd,
                sourceText: sourceText)),
      );
    }
    final children = <Widget>[];
    for (var i = 0; i < segments.length; i++) {
      final seg = segments[i];
      switch (seg) {
        case IuiMarkdownSegment(:final text):
          children.add(ChatMarkdown(
            data: text,
            compact: compact,
            streaming: isStreaming && !compact && i == segments.length - 1,
            highlightExcerpt: _carryHighlightMessageId == msgId
                ? _carryHighlightExcerpt
                : null,
            highlightStart:
                _carryHighlightMessageId == msgId ? _carryHighlightStart : null,
            highlightTick: _carryHighlightTick,
            onCarryAsk: (selected, {rangeStart, rangeEnd, sourceText}) =>
                unawaited(_addCarryFromMessageExcerpt(message, selected,
                    rangeStart: rangeStart,
                    rangeEnd: rangeEnd,
                    sourceText: sourceText)),
            onScheduleAsk: (selected, {rangeStart, rangeEnd, sourceText}) =>
                unawaited(_scheduleSelectionAsTodo(message, selected,
                    rangeStart: rangeStart,
                    rangeEnd: rangeEnd,
                    sourceText: sourceText)),
          ));
        case IuiSpecSegment(:final slot, :final spec):
          children.add(_buildIuiCardWidget(spec, message, slot));
        case IuiStreamingSegment():
          children.add(const IuiStreamingPlaceholder());
        case IuiBrokenSegment(:final raw):
          children.add(IuiBrokenCard(raw: raw));
      }
    }
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: children,
    );
  }

  Future<void> _showSuperBrainDetails(Map<String, Object?> activity) async {
    // Never block the sheet on a network catalog request. A cached label is
    // used immediately; a slow/missing catalog updates the open sheet later
    // or leaves the readable model tail without exposing the raw path.
    _refreshModelLabels(force: !_modelCatalogLoaded);
    await showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      showDragHandle: true,
      builder: (sheetContext) => ValueListenableBuilder<int>(
        valueListenable: _modelLabelRevision,
        builder: (context, _, __) => SuperBrainDetailSheet(
          activity: activity,
          modelLabelFor: _readableModelLabel,
        ),
      ),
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
    return AwayChangesScope(
        controller: _awayController,
        child: CallbackShortcuts(
        bindings: {
          if (inChat) ...{
            if (Theme.of(context).platform == TargetPlatform.macOS)
              const SingleActivator(LogicalKeyboardKey.keyL,
                  meta: true,
                  includeRepeats: false): _composerFocus.requestFocus,
            const SingleActivator(LogicalKeyboardKey.keyF,
                meta: true, includeRepeats: false): _showFindInConversation,
            const SingleActivator(LogicalKeyboardKey.keyF,
                control: true, includeRepeats: false): _showFindInConversation,
          },
          const SingleActivator(LogicalKeyboardKey.escape,
              includeRepeats: false): _unwindEscape,
        },
        child: Focus(
            autofocus: Theme.of(context).platform == TargetPlatform.macOS,
            skipTraversal: true,
            child: PopScope(
              canPop: !_pairOpen,
              onPopInvokedWithResult: (didPop, _) {
                if (!didPop) _unwindEscape();
              },
              child: PredictiveBackStep(
                // A drag on the paired tool closes the split with the finger; the
                // PopScope above stays for button backs, which cannot be dragged.
                enabled: _pairOpen,
                onBack: _unwindEscape,
                builder: (context, drag) => _buildChatPage(
                    context, scheme, current,
                    inChat: inChat, pairBackDrag: drag),
              ),
            ))));
  }

  /// D09: Unified unwind order: active input/IME focus -> panel/sheet -> page.
  void _unwindEscape() {
    if (mozeIsComposing(_composer.value)) return;
    final primaryFocus = FocusManager.instance.primaryFocus;
    if (_composerFocus.hasFocus &&
        primaryFocus == _composerFocus &&
        _pairOpen) {
      _composerFocus.unfocus();
      return;
    }
    if (_pairOpen) {
      if (_screen == _ChatScreen.doc && _activeDocId != null) {
        unawaited(MozeEditableDocStore.shared
            .persistWorkspace(_activeWorkspaceScope, docId: _activeDocId));
      }
      _selectScreen(_ChatScreen.chat);
      if (Theme.of(context).platform == TargetPlatform.macOS) {
        WidgetsBinding.instance.addPostFrameCallback((_) {
          if (mounted) _composerFocus.requestFocus();
        });
      }
    }
  }

  void _onComposerFocusChanged() {
    if (!mounted) return;
    if (_composerFocus.hasFocus && _composerCollapsed.value) {
      _composerCollapsed.value = false;
    }
  }

  void _setTopChromeHeight(double value) {
    if (!mounted) return;
    if ((value - _topChromeHeight.value).abs() > 0.5) {
      _topChromeHeight.value = value;
    }
  }

  void _setBottomExpandedHeight(double value) {
    if (!mounted || value <= 0) return;
    if ((value - _bottomExpandedHeight.value).abs() > 0.5) {
      _bottomExpandedHeight.value = value;
    }
  }

  void _setBottomCollapsedHeight(double value) {
    if (!mounted) return;
    if ((value - _bottomCollapsedHeight.value).abs() > 0.5) {
      _bottomCollapsedHeight.value = value;
    }
  }

  bool _hasPendingRequestCard() => _messages.any((m) {
        final card = m['card'];
        if (card is! Map) return false;
        return card['answered'] == null && m['answered'] == null;
      });

  String? _firstPendingRequestMessageId() {
    for (final m in _messages) {
      final card = m['card'];
      if (card is Map && card['answered'] == null && m['answered'] == null) {
        final id = '${m['id'] ?? ''}';
        if (id.isNotEmpty) return id;
      }
    }
    return null;
  }

  bool _hasActiveDelegationPlan() =>
      MozeAssistant700Store.shared.plansFor(_activeWorkspaceScope).any(
            (p) => p.status != 'done' && p.status != 'cancelled',
          );

  bool _hasImportantComposerState() {
    if (!_immersiveMobileActive) return true;
    if (_composerFocus.hasFocus ||
        _composer.text.isNotEmpty ||
        mozeIsComposing(_composer.value) ||
        _pendingAttachments.isNotEmpty ||
        _replyTarget != null ||
        _v070VoiceOpen ||
        MozeV070VoiceService.shared.active ||
        _goalMode ||
        _followUpMode != null ||
        _sending ||
        _shouldShowRecoveryCard) {
      return true;
    }
    if (_attachContextFolder) {
      final folder =
          MozeContextFolderStore.shared.activeFolderFor(_activeWorkspaceScope);
      if (folder != null && folder.items.any((item) => item.selected)) {
        return true;
      }
    }
    if (MozeV070IntakeController.shared
        .pendingFor(_activeWorkspaceScope)
        .isNotEmpty) {
      return true;
    }
    if (_hasActiveDelegationPlan() ||
        _localPendingEntries().isNotEmpty ||
        _hasPendingRequestCard()) {
      return true;
    }
    return false;
  }

  void _syncComposerCollapseAfterMutation() {
    if (_composerCollapsed.value && _hasImportantComposerState()) {
      _composerCollapsed.value = false;
    }
  }

  void _expandComposerAndFocus() {
    _composerCollapsed.value = false;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted && !_composerCollapsed.value) {
        _composerFocus.requestFocus();
      }
    });
    WidgetsBinding.instance.scheduleFrame();
  }

  String _activePhaseLabel(BuildContext context) {
    if (_turn.phase == 'thinking') {
      if (_chatLayoutVisible('timer') && _turn.thinkingElapsedMs >= 1000) {
        return '${_text(context, 'Thinking', '思考中')} · ${(_turn.thinkingElapsedMs / 1000).floor()}s';
      }
      return _text(context, 'Thinking', '思考中');
    }
    final opening = _turn.opening?.text.trim();
    if (opening != null && opening.isNotEmpty) return opening;
    if (_turn.text.isNotEmpty) {
      return _text(context, 'Writing reply', '正在回复');
    }
    return _text(context, 'Working', '处理中');
  }

  _ChatLiveStatusInfo? _computeLiveChatStatus(
    BuildContext context,
    Map<String, Object?>? current,
  ) {
    final pendingCardId = _firstPendingRequestMessageId();
    if (pendingCardId != null) {
      return _ChatLiveStatusInfo(
        label: _text(context, 'Needs confirmation', '等待确认'),
        icon: Icons.help_outline,
        tone: MozeTone.attention,
        onTap: () => _jumpToMessage(pendingCardId, highlight: true),
      );
    }
    final isBusy = _busy || current?['busy'] == true;
    if (isBusy || _sending) {
      return _ChatLiveStatusInfo(
        label: _activePhaseLabel(context),
        icon: Icons.sync,
        tone: MozeTone.active,
        spinning: true,
        onTap: _showActivityInspector,
        onStop: isBusy ? _stop : null,
      );
    }
    final activePlans = MozeAssistant700Store.shared
        .plansFor(_activeWorkspaceScope)
        .where((p) => p.status != 'done' && p.status != 'cancelled')
        .toList(growable: false);
    if (activePlans.isNotEmpty) {
      final needsUser = activePlans.any((p) =>
          p.status == 'needsVerify' ||
          p.steps.any((s) =>
              s.status == MozeDelegationStepStatus.awaitingUser ||
              s.status == MozeDelegationStepStatus.awaitingVerify));
      final runningPlan = activePlans.any((p) => p.status == 'running');
      return _ChatLiveStatusInfo(
        label: needsUser
            ? _text(context, 'Needs confirmation', '等待确认')
            : _text(context, 'Task running', '跨设备任务'),
        icon: needsUser ? Icons.help_outline : Icons.devices_other_outlined,
        tone: needsUser ? MozeTone.attention : MozeTone.active,
        spinning: !needsUser && runningPlan,
        onTap: _openV070DelegationFromChat,
      );
    }
    final intakes =
        MozeV070IntakeController.shared.pendingFor(_activeWorkspaceScope);
    if (intakes.any((i) => i.analyzing)) {
      return _ChatLiveStatusInfo(
        label: _text(context, 'Reading attachment', '识别附件中'),
        icon: Icons.sync,
        tone: MozeTone.active,
        spinning: true,
        onTap: _returnToLatest,
      );
    }
    if (intakes.any((i) => i.prepared)) {
      return _ChatLiveStatusInfo(
        label: _text(context, 'Review attachment', '待确认解析'),
        icon: Icons.fact_check_outlined,
        tone: MozeTone.attention,
        onTap: _returnToLatest,
      );
    }
    if (_v070VoiceOpen || MozeV070VoiceService.shared.active) {
      return _ChatLiveStatusInfo(
        label: _text(context, 'Voice active', '语音输入中'),
        icon: Icons.mic_none,
        tone: MozeTone.active,
        onTap: _returnToLatest,
      );
    }
    final localPending = _localPendingEntries();
    if (localPending.isNotEmpty) {
      return _ChatLiveStatusInfo(
        label: _text(
          context,
          'Pending (${localPending.length})',
          '待发送 ${localPending.length}',
        ),
        icon: Icons.schedule_send_outlined,
        tone: MozeTone.attention,
        onTap: _returnToLatest,
      );
    }
    if (_shouldShowRecoveryCard) {
      return _ChatLiveStatusInfo(
        label: _text(context, 'Reply interrupted', '回复中断'),
        icon: Icons.info_outline,
        tone: MozeTone.attention,
        onTap: _returnToLatest,
      );
    }
    return null;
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
      final isMacPlatform =
          Theme.of(context).platform == TargetPlatform.macOS ||
              defaultTargetPlatform == TargetPlatform.macOS;
      final macChat = isMacPlatform && inChat && !_pairOpen;
      final immersiveMobile = !widget.embedded &&
          inChat &&
          !_pairOpen &&
          !isMacPlatform &&
          bounds.maxWidth < 840;
      _immersiveMobileActive = immersiveMobile;
      if (immersiveMobile &&
          _composerCollapsed.value &&
          _hasImportantComposerState()) {
        WidgetsBinding.instance.addPostFrameCallback((_) {
          if (mounted &&
              _immersiveMobileActive &&
              _composerCollapsed.value &&
              _hasImportantComposerState()) {
            _composerCollapsed.value = false;
          }
        });
      }
      final headerActions =
          (immersiveMobile || macChat) && _chatLayoutVisible('toolbar')
              ? [
                  if (_chatLayoutVisible('tools'))
                    for (final id in ordered)
                      if (primary.contains(id) &&
                          actions.containsKey(id) &&
                          _chatLayoutVisible(id))
                        actions[id]!,
                ]
              : const <Widget>[];
      final liveStatus = (immersiveMobile || macChat)
          ? _computeLiveChatStatus(context, current)
          : null;
      final floatingHeader = immersiveMobile
          ? ValueListenableBuilder<bool>(
              valueListenable: _composerCollapsed,
              builder: (context, composerCollapsed, _) =>
                  _MobileFloatingChatHeader(
                name: _title,
                profile: _botProfile,
                model: model,
                onChooseModel: widget.botId.isNotEmpty && widget.groupId.isEmpty
                    ? _chooseModel
                    : null,
                onBack: () => unawaited(Navigator.of(context).maybePop()),
                actionWidgets: headerActions,
                status: liveStatus,
                showStopInHeader: composerCollapsed,
              ),
            )
          : null;
      return Scaffold(
        backgroundColor:
            macChat ? scheme.surface : SurfaceLevel.page.colorOf(scheme),
        appBar: immersiveMobile
            ? null
            : macChat
                ? _MacChatHeader(
                    height: math.max(60, _TranscriptTitle.height(context)),
                    name: _title,
                    profile: _botProfile,
                    model: model,
                    choose: widget.botId.isNotEmpty && widget.groupId.isEmpty
                        ? _chooseModel
                        : null,
                    leading: !widget.embedded
                        ? const BackButton()
                        : widget.onToggleSidebar == null
                            ? null
                            : IconButton(
                                tooltip: _text(context, 'Show sidebar', '展开侧栏'),
                                onPressed: widget.onToggleSidebar,
                                icon: const AppIcon(Icons.view_sidebar_outlined,
                                    size: 19)),
                    actions: headerActions,
                    status: liveStatus,
                    find: _showFindInConversation,
                  )
                : AppBar(
                    automaticallyImplyLeading: false,
                    centerTitle: false,
                    toolbarHeight: _TranscriptTitle.height(context),
                    scrolledUnderElevation: 0,
                    elevation: 0,
                    surfaceTintColor: Colors.transparent,
                    systemOverlayStyle:
                        mozeSystemOverlayStyle(scheme.brightness),
                    backgroundColor: SurfaceLevel.page.colorOf(scheme),
                    leading: _pairOpen
                        ? BackButton(
                            onPressed: () => _selectScreen(_ChatScreen.chat))
                        : widget.embedded
                            ? (widget.onToggleSidebar != null
                                ? IconButton(
                                    tooltip:
                                        _text(context, 'Show sidebar', '展开侧栏'),
                                    onPressed: widget.onToggleSidebar,
                                    icon: const AppIcon(Icons.menu),
                                  )
                                : null)
                            : const BackButton(),
                    titleSpacing: widget.embedded &&
                            widget.onToggleSidebar == null &&
                            !_pairOpen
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
                            onChooseModel: widget.botId.isNotEmpty &&
                                    widget.groupId.isEmpty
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
                                  dimension: Theme.of(context).platform ==
                                          TargetPlatform.macOS
                                      ? 40
                                      : 48,
                                  child: actions[id])
                        ] else
                          MozeConfiguredToolbar(
                            pageId: 'chat',
                            compactWidth: math.min(
                                286, math.max(80, bounds.maxWidth - 350)),
                            expandedWidth: 336,
                            actions: actions,
                          ),
                      const SizedBox(width: 4),
                    ],
                  ),
        body: _pairedTool == _ChatScreen.compare &&
                _compareSession != null &&
                MediaQuery.sizeOf(context).width >= 860
            ? _toolPane(_ChatScreen.compare)
            : ChatVirtualSplit(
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
                chat: _chatBody(
                  current,
                  immersiveMobile: immersiveMobile,
                  floatingHeader: floatingHeader,
                ),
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
        _ChatScreen.compare => _compareSession != null
            ? MozeComparePane(
                session: _compareSession!,
                showInternalBackButton: false,
                onAdoptDraft: (text) => unawaited(_adoptCompareToDraft(text)),
                onAdoptPartial: (text, diff) =>
                    _adoptCompareDraftCore(text, diffSummary: diff),
                onClose: () => _selectScreen(_ChatScreen.chat),
                onJumpToSource: (c) {
                  if (c.threadId != _threadId) {
                    unawaited(_switchThread(c.threadId).then((_) {
                      if (mounted) _jumpToMessage(c.messageId, highlight: true);
                    }));
                  } else {
                    _jumpToMessage(c.messageId, highlight: true);
                  }
                },
                onCreateEditableDoc: (left, right, segs) async {
                  final scope = _activeWorkspaceScope;
                  await MozeEditableDocStore.shared.loadWorkspace(scope);
                  final doc = MozeEditableDocStore.shared.createFromSegments(
                    workspace: scope,
                    title: _title,
                    segments: segs
                        .map((s) => (text: s.markdown, source: s.source))
                        .toList(growable: false),
                    origin: left.toSourceRef(),
                  );
                  await MozeEditableDocStore.shared
                      .persistWorkspace(scope, docId: doc.id);
                  if (!mounted) return;
                  setState(() {
                    _activeDocId = doc.id;
                    _activeDocVersionId = null;
                  });
                  _selectScreen(_ChatScreen.doc);
                },
                onSaveToContextFolder: (md, segs) async {
                  final scope = _activeWorkspaceScope;
                  await MozeContextFolderStore.shared.ensureLoaded(scope);
                  if (!mounted) return;
                  var folder =
                      MozeContextFolderStore.shared.activeFolderFor(scope);
                  folder ??= MozeContextFolderStore.shared.createFolder(
                      scope, _text(context, 'Collected', '整理资料夹'));
                  MozeContextFolderStore.shared.addItem(
                    workspace: scope,
                    folderId: folder.id,
                    kind: MozeContextItemKind.excerpt,
                    title: _title,
                    content: md,
                    source: segs.isNotEmpty
                        ? segs.first.source
                        : _messageSourceRef(const {}),
                  );
                  if (mounted) {
                    _notice(_text(
                        context, 'Saved synthesis to folder', '综合稿已收进资料夹'));
                  }
                },
                onPickReplacement: (replaceLeft) {
                  final sess = _compareSession;
                  if (sess == null) return;
                  final kept = replaceLeft ? sess.right : sess.left;
                  MozeCompareStagingController.shared.stageFirst(kept);
                  _selectScreen(_ChatScreen.chat);
                  _notice(_text(
                    context,
                    'Pick another settled reply to replace the other side.',
                    '请在会话里再选一条已完成的回复以替换另一侧。',
                  ));
                },
              )
            : Center(
                child: MozeFeedback(
                  title: _text(context, 'Pick 2 replies to compare',
                      '请先后在两条消息上点击“加入对照”'),
                ),
              ),
        _ChatScreen.doc => _buildDocToolPane(),
      };

  Widget _renderBoardInteractive(BoardData data) => FlutterIuiCard(
        key: ValueKey('board-card-${data['id'] ?? data.hashCode}'),
        messageId: '${data['messageId'] ?? data['id'] ?? ''}',
        stateScope: _iuiStateScope,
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
        context: origin,
        threadId: thread,
        prompt: prompt,
        workspace: workspace,
        current: current,
        threads: rows,
        bots: const [],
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
      await Navigator.of(context).push<void>(MozePageRoute(
        builder: (_) => FlutterChatPage(groupId: groupId, threadId: threadId),
      ));
    }
  }

  Widget _chatBody(
    Map<String, Object?>? current, {
    bool immersiveMobile = false,
    Widget? floatingHeader,
  }) {
    final scheme = Theme.of(context).colorScheme;
    final displayMessages = _combinedDisplayMessages;
    final slotByKey = <String, int>{
      for (var i = 0; i < displayMessages.length; i++)
        _rowKeyFor(displayMessages[i], i): i,
    };
    final lastUserIndex = displayMessages.lastIndexWhere(
      (m) => '${m['role'] ?? ''}'.toLowerCase() == 'user',
    );
    final isBusy = _busy || current?['busy'] == true;
    final turnActive = isBusy || _sending || _turn.busy || (_liveTracker?.busy ?? false);
    var latestAssistantIndex = -1;
    for (var i = displayMessages.length - 1; i >= 0; i--) {
      final m = displayMessages[i];
      final role = '${m['role'] ?? ''}'.toLowerCase();
      final kind = '${m['kind'] ?? 'text'}';
      final text = '${m['text'] ?? ''}'.trim();
      final matches = role != 'user' &&
          m['localLive'] != true &&
          kind != '__thought_clouds__' &&
          kind != 'activity' &&
          kind != 'digest' &&
          m['tool'] == null &&
          m['card'] == null &&
          m['diagnostic'] != true &&
          _maps(m['diagnosticGroup']).isEmpty &&
          text.isNotEmpty &&
          m['streaming'] != true;
      if (!matches) continue;
      // Segments of the running turn must not get actions early, even after an
      // early segment is persisted before the turn finishes.
      if (turnActive && _rowInActiveTurn(m, index: i, lastUserIndex: lastUserIndex)) continue;
      latestAssistantIndex = i;
      break;
    }
    final hasLatestAssistantActions = latestAssistantIndex > lastUserIndex;
    final localPending = _localPendingEntries();
    final pendingCount = localPending.length;
    final tailMessage = _messages.lastWhere(
      (item) =>
          item['kind'] == 'text' &&
          (item['role'] == 'user' ||
              item['role'] == 'bot' ||
              item['role'] == 'assistant'),
      orElse: () => const <String, Object?>{},
    );
    final waiting = (_sending || isBusy || _liveTracker?.busy == true) &&
        _turn.text.isEmpty &&
        !(_liveTracker?.hasLiveText ?? false);
    final tailSuperBrainRunning = displayMessages.isNotEmpty &&
        displayMessages.last['tool'] is Map &&
        ((displayMessages.last['tool'] as Map)['superBrain'] is Map) &&
        '${((displayMessages.last['tool'] as Map)['superBrain'] as Map)['phase'] ?? ''}' ==
            'running';
    return LayoutBuilder(builder: (context, viewport) {
      final narrow = viewport.maxWidth < 360;
      final macChat = Theme.of(context).platform == TargetPlatform.macOS;
      final macSideInset = viewport.maxWidth.isFinite
          ? math.max(14.0, (viewport.maxWidth - kMozeMacReadingMaxWidth) / 2)
          : 14.0;
      final horizontalPad = immersiveMobile
          ? (narrow ? 10.0 : 12.0)
          : macChat
              ? macSideInset
              : 16.0;
      final floatingOuterV = mozeComposerOuterVerticalGap(
        viewport.maxHeight,
        floating: true,
      );
      final floatingOuterH = narrow ? 12.0 : 14.0;
      final topBanners = <Widget>[
        if (_offlineCachedReadOnly)
          Material(
            color: scheme.secondaryContainer,
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 8),
              child: Row(children: [
                AppIcon(Icons.cloud_off_outlined,
                    size: 16, color: scheme.onSecondaryContainer),
                const SizedBox(width: 8),
                Expanded(
                  child: Text(
                    AppLocalizations.of(context).offlineReadOnlyBanner,
                    style: Theme.of(context)
                        .textTheme
                        .labelMedium
                        ?.copyWith(color: scheme.onSecondaryContainer),
                  ),
                ),
              ]),
            ),
          ),
        ..._buildV060TopBanners(context),
        if (_awaySummary != null && !_awaySummary!.isEmpty)
          AwayChangesBanner(
            summary: _awaySummary!,
            onLocate: (entry) {
              _awayController.captureInitialAnchor(_readingAnchorOut,
                  notify: false);
              if (mounted) _jumpToMessage(entry.messageId, highlight: true);
            },
            onReadUpTo: (cursor) async {
              final s = _awaySummary;
              await _awayController.markReadUpTo(
                  s?.threadId ?? _threadId ?? '', cursor);
              if (mounted) setState(_recomputeAwayChanges);
            },
            onReadAll: () async {
              final s = _awaySummary;
              if (s != null) {
                await _awayController.markAllRead();
              }
              if (mounted) setState(_recomputeAwayChanges);
            },
            onBackToAnchor: () {
              final anchor = _awayController.initialAnchorId;
              if (mounted && anchor != null && anchor.isNotEmpty) {
                _jumpToMessage(anchor, highlight: false);
              }
            },
          ),
        if (_error != null && _messages.isNotEmpty)
          Material(
              color: scheme.errorContainer,
              child: ElasticPress(
                  child: ListTile(
                      leading: AppIcon(Icons.info_outline,
                          color: scheme.onErrorContainer),
                      title: Text(
                          _text(context, 'Some messages could not be loaded',
                              '部分消息无法加载'),
                          style: TextStyle(color: scheme.onErrorContainer)),
                      trailing: IconButton(
                          tooltip: _text(context, 'Try again', '重试'),
                          onPressed: () => unawaited(_load()),
                          icon: const AppIcon(Icons.refresh))))),
        if (_jumpLoading)
          Semantics(
            label: _text(context, 'Loading message', '正在加载消息'),
            liveRegion: true,
            child: const LinearProgressIndicator(minHeight: 2),
          ),
      ];
      final readingNoticeBanner = _readingNotice != null
          ? Material(
              key: const ValueKey('reading-position-notice'),
              color: scheme.secondaryContainer,
              shape: immersiveMobile ? AppShape.lg : null,
              clipBehavior: immersiveMobile ? Clip.antiAlias : Clip.none,
              child: Padding(
                padding: const EdgeInsets.fromLTRB(12, 6, 4, 6),
                child: Row(children: [
                  AppIcon(Icons.bookmark_outline,
                      size: 18, color: scheme.onSecondaryContainer),
                  const SizedBox(width: 8),
                  Expanded(
                    child: Text(
                      _readingNotice!,
                      style: Theme.of(context)
                          .textTheme
                          .bodySmall
                          ?.copyWith(color: scheme.onSecondaryContainer),
                    ),
                  ),
                  IconButton(
                    tooltip: _text(context, 'Dismiss', '关闭'),
                    visualDensity: VisualDensity.compact,
                    onPressed: () => setState(() => _readingNotice = null),
                    icon: AppIcon(Icons.close,
                        size: 18, color: scheme.onSecondaryContainer),
                  ),
                ]),
              ),
            )
          : null;

      Widget buildScrollableList(EdgeInsets listPadding) =>
          NotificationListener<ScrollMetricsNotification>(
            onNotification: (metrics) {
              if (metrics.depth == 0 &&
                  _readingLocked &&
                  _resumeAnchorId != null) {
                _scheduleReadingRealign();
              }
              return false;
            },
            child: NotificationListener<ScrollNotification>(
              onNotification: (notification) {
                if (notification.depth != 0) return false;
                if (notification is ScrollStartNotification &&
                    notification.dragDetails != null) {
                  _bottomPinGeneration++;
                  _bottomPinTimer?.cancel();
                  _bottomPinOnNextLoad = false;
                  _findGeneration++;
                  _trackPhoneReading = true;
                  // A person's drag owns the position:
                  // cancel any restore/realign at once.
                  _releaseReadingLockForUserScroll();
                }
                if (notification is UserScrollNotification) {
                  MozeFollowUpReminderStore.shared.clearArrived();
                  if (notification.direction != ScrollDirection.idle &&
                      !_trackPhoneReading) {
                    // Wheel, keyboard or fling scroll
                    // also takes ownership from restore and bottom-pin timers.
                    _bottomPinTimer?.cancel();
                    _bottomPinGeneration++;
                    _bottomPinOnNextLoad = false;
                    _findGeneration++;
                    _releaseReadingLockForUserScroll();
                  }
                }
                if (notification is ScrollEndNotification &&
                    _trackPhoneReading) {
                  _trackPhoneReading = false;
                  _rememberPhoneReading();
                }
                if (notification is ScrollUpdateNotification ||
                    notification is ScrollEndNotification) {
                  final m = notification.metrics;
                  final nearBottom = m.extentBefore < 24;
                  if (nearBottom != _followBottom.value) {
                    if (nearBottom) {
                      _scroll.forgetAnchor();
                    }
                    _followBottom.value = nearBottom;
                  }
                  if (nearBottom) {
                    if (_composerCollapsed.value) {
                      _composerCollapsed.value = false;
                    }
                  } else if (immersiveMobile &&
                      !_readingAlignInFlight &&
                      m.maxScrollExtent > 72 &&
                      m.extentBefore >= 64 &&
                      !_hasImportantComposerState()) {
                    if (!_composerCollapsed.value) {
                      _composerCollapsed.value = true;
                    }
                  }
                  if (notification is ScrollUpdateNotification &&
                      m.axis == Axis.vertical &&
                      m.extentAfter < 700 &&
                      _historyHasMore &&
                      !_historyLoadingOlder &&
                      !_loading &&
                      !_readingLocked) {
                    unawaited(_loadOlderHistory());
                  }
                  _reportReadingPosition();
                }
                return false;
              },
              child: SizedBox(
                  width: double.infinity,
                  height: double.infinity,
                  child: ListView.builder(
                    scrollCacheExtent: displayMessages.length >= 100 &&
                            defaultTargetPlatform == TargetPlatform.android
                        ? const ScrollCacheExtent.pixels(120)
                        : (displayMessages.length <= 24
                            ? const ScrollCacheExtent.pixels(480)
                            : null),
                    shrinkWrap: false,
                    key: ValueKey('transcript:$_threadId'),
                    controller: _scroll,
                    reverse: true,
                    padding: listPadding,
                    itemCount: displayMessages.length + 1 + pendingCount,
                    findChildIndexCallback: (key) {
                      if (key is! ValueKey<String>) {
                        return null;
                      }
                      if (key.value == 'live-tail') {
                        return pendingCount;
                      }
                      if (key.value.startsWith('delivery:')) {
                        final sendId = key.value.substring('delivery:'.length);
                        final pendingIndex = localPending
                            .indexWhere((entry) => entry.sendId == sendId);
                        return pendingIndex < 0
                            ? null
                            : pendingCount - 1 - pendingIndex;
                      }
                      final index = slotByKey[key.value];
                      return index == null
                          ? null
                          : pendingCount + (displayMessages.length - index);
                    },
                    itemBuilder: (context, distanceFromEnd) {
                      Widget rail(Key key, Widget child) => Center(
                            key: key,
                            child: ConstrainedBox(
                              constraints:
                                  BoxConstraints(maxWidth: macChat ? 756 : 760),
                              child: SizedBox(
                                  width: double.infinity, child: child),
                            ),
                          );
                      if (distanceFromEnd < pendingCount) {
                        final entry =
                            localPending[pendingCount - 1 - distanceFromEnd];
                        return rail(
                          ValueKey('delivery:${entry.sendId}'),
                          MozeMessageArrival(
                            animate: true,
                            child: MozeLocalDeliveryRow(
                              key: ValueKey('local-delivery-${entry.sendId}'),
                              entry: entry,
                              onCancel: () =>
                                  unawaited(_cancelPendingDelivery(entry)),
                            ),
                          ),
                        );
                      }
                      if (distanceFromEnd == pendingCount) {
                        return rail(
                          const ValueKey('live-tail'),
                          _MeasuredTail(
                              key: _liveKey,
                              child: ValueListenableBuilder<int>(
                                valueListenable: _liveRevision,
                                builder: (_, revision, child) => _liveTail(
                                    current,
                                    tailMessage,
                                    tailSuperBrainRunning),
                              )),
                        );
                      }
                      final index = displayMessages.length -
                          (distanceFromEnd - pendingCount);
                      final item = displayMessages[index];
                      final prev =
                          index > 0 ? displayMessages[index - 1] : null;
                      final showHeader = prev == null ||
                          '${prev['role'] ?? ''}'.toLowerCase() == 'user' ||
                          prev['senderName'] != item['senderName'];
                      final rowKeyValue = _rowKeyFor(item, index);
                      if (_messageKeys.length >= 96) {
                        _messageKeys.removeWhere(
                            (_, key) => key.currentContext == null);
                        _bubbleContentKeys.removeWhere(
                            (_, key) => key.currentContext == null);
                      }
                      final key =
                          _messageKeys.putIfAbsent(rowKeyValue, GlobalKey.new);
                      final bubbleKey = _bubbleContentKeys.putIfAbsent(
                          rowKeyValue, GlobalKey.new);
                      final isLiveRow = item['localLive'] == true;
                      final disableAnimations =
                          MediaQuery.disableAnimationsOf(context);
                      final initialFadeBegin = (isLiveRow &&
                              item['liveDelivery'] == 'final' &&
                              !disableAnimations)
                          ? 0.72
                          : 1.0;
                      Widget buildBody(Map<String, Object?> effective) =>
                          MozeMessageHighlight(
                            key: ValueKey(
                                'message-highlight-${effective['id'] ?? item['id'] ?? index}'),
                            active: _highlightedMessageId != null &&
                                '${effective['id'] ?? ''}' ==
                                    _highlightedMessageId,
                            highlightKey: ValueKey(
                                'message-highlight-area-${effective['id'] ?? item['id'] ?? index}'),
                            // Stable GlobalKey reparents the bubble subtree into
                            // the persisted wrapper on handoff, so ChatMarkdown's
                            // Element and _StreamingBlocks state never remount.
                            child: KeyedSubtree(
                              key: bubbleKey,
                              child: _message(
                                effective,
                                showHeader: showHeader,
                                isLatestAssistant: !hasLatestAssistantActions
                                    ? false
                                    : index == latestAssistantIndex,
                                inFlightTurn: _rowInActiveTurn(
                                    effective,
                                    index: index,
                                    lastUserIndex: lastUserIndex),
                              ),
                            ),
                          );
                      Widget wrapFade(Widget child) =>
                          TweenAnimationBuilder<double>(
                            tween:
                                Tween<double>(begin: initialFadeBegin, end: 1),
                            duration: MozeMotion.release,
                            curve: Curves.easeOut,
                            builder: (_, opacity, c) => Opacity(
                              opacity: opacity,
                              alwaysIncludeSemantics: true,
                              child: c!,
                            ),
                            child: child,
                          );
                      if (item['kind'] == '__thought_clouds__') {
                        return rail(
                          ValueKey(rowKeyValue),
                          KeyedSubtree(key: key, child: _buildCloudRow(item)),
                        );
                      }
                      final prebuilt =
                          isLiveRow ? null : wrapFade(buildBody(item));
                      return rail(
                          ValueKey(rowKeyValue),
                          MozeMessageArrival(
                            animate: _arrivals.remove('${item['id'] ?? ''}'),
                            child: GestureDetector(
                              key: key,
                              behavior: HitTestBehavior.translucent,
                              onLongPressStart: (details) {
                                if (item['localLive'] == true ||
                                    item['kind'] == '__thought_clouds__') return;
                                _showMessageActions(
                                    item, details.globalPosition);
                              },
                              onSecondaryTapDown: (details) {
                                if (item['localLive'] == true ||
                                    item['kind'] == '__thought_clouds__') return;
                                _showMessageActions(
                                    item, details.globalPosition);
                              },
                              child: ValueListenableBuilder<int>(
                                valueListenable: _liveRevision,
                                child: prebuilt,
                                builder: (_, __, prebuiltChild) {
                                  if (!isLiveRow) return prebuiltChild!;
                                  final fresh =
                                      _liveRowByKey('${item['liveKey'] ?? ''}');
                                  return wrapFade(buildBody(fresh));
                                },
                              ),
                            ),
                          ));
                    },
                  )),
            ),
          );

      Widget buildTranscriptBody({required bool withMist}) {
        if (MozePrivacyExclusions.shared.isRevokedThread(_threadId)) {
          return Center(
            key: const ValueKey('revoked-thread-body'),
            child: Padding(
              padding: const EdgeInsets.all(24),
              child: Text(
                _text(
                  context,
                  'Access to this conversation was revoked. Local content has been cleared.',
                  '该会话来源权限已撤销，本机显示的内容已立即清除。',
                ),
                textAlign: TextAlign.center,
              ),
            ),
          );
        }
        if (!_chatLayoutVisible('messages')) {
          return Center(
              child: TextButton.icon(
                  onPressed: () => Navigator.of(context).push<void>(
                      MozePageRoute(
                          builder: (_) =>
                              const MozeLayoutEditorPage(pageId: 'chat'))),
                  icon: const AppIcon(Icons.tune),
                  label: Text(
                      _text(context, 'Conversation is hidden', '会话内容已隐藏'))));
        }
        if (_loading && _messages.isEmpty) {
          return Semantics(
            label: _text(context, 'Loading conversation', '加载会话'),
            liveRegion: true,
            child: const MozeChatSkeleton(),
          );
        }
        if (displayMessages.isEmpty && !waiting && localPending.isEmpty) {
          if (_error != null) {
            return Center(
              child: SingleChildScrollView(
                padding: const EdgeInsets.all(24),
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    AppIcon(Icons.cloud_off_outlined,
                        size: 34, color: scheme.error),
                    const SizedBox(height: 10),
                    Text(
                        _text(context, 'This conversation could not be loaded.',
                            '这个对话暂时加载不了。'),
                        textAlign: TextAlign.center),
                    const SizedBox(height: 10),
                    TextButton.icon(
                        onPressed: _retryInitialLoad,
                        icon: const AppIcon(Icons.refresh),
                        label: Text(_text(context, 'Try again', '重试'))),
                  ],
                ),
              ),
            );
          }
          return ChatEmptyWelcome(
            title: _title,
            avatar: _botProfile != null
                ? BotIdentity(bot: _botProfile!, size: 60)
                : null,
            subtitle: _text(
              context,
              'Type a message or start with a prompt below.',
              '输入消息，或从下方的示例开始。',
            ),
            onSelectPrompt: _promptAction,
          );
        }
        if (!withMist) {
          return Stack(children: [
            buildScrollableList(EdgeInsets.fromLTRB(horizontalPad,
                macChat ? 16 : 14, horizontalPad, macChat ? 18 : 14)),
            Positioned(
              right: 16,
              bottom: 12,
              child: ValueListenableBuilder<bool>(
                valueListenable: _followBottom,
                builder: (context, following, _) => ChatScrollToBottomButton(
                  visible: !following,
                  streaming: _busy || _turn.text.isNotEmpty,
                  newReplyCount: !following && _awaySummary != null
                      ? _awaySummary!.entries.length
                      : 0,
                  onPressed: _returnToLatest,
                ),
              ),
            ),
          ]);
        }
        final listChild = ListenableBuilder(
          listenable:
              Listenable.merge([_topChromeHeight, _bottomExpandedHeight]),
          builder: (context, _) => buildScrollableList(
            EdgeInsets.fromLTRB(
              horizontalPad,
              _topChromeHeight.value + 16,
              horizontalPad,
              _bottomExpandedHeight.value + 16,
            ),
          ),
        );
        return ListenableBuilder(
          listenable: Listenable.merge([
            _topChromeHeight,
            _composerCollapsed,
            _bottomExpandedHeight,
            _bottomCollapsedHeight,
          ]),
          child: listChild,
          builder: (context, child) => _ChatEdgeMistFade(
            enabled: true,
            topInset: _topChromeHeight.value,
            bottomInset: _composerCollapsed.value
                ? _bottomCollapsedHeight.value
                : _bottomExpandedHeight.value,
            child: child!,
          ),
        );
      }

      if (!immersiveMobile) {
        return Column(children: [
          ...topBanners,
          Expanded(child: buildTranscriptBody(withMist: false)),
          if (_shouldShowRecoveryCard)
            AnswerRecoveryCard(
              key: const ValueKey('answer-recovery-panel'),
              state: _recoveryExplicitlyUnsupported && !_recoverySupported
                  ? AnswerRunState.unknown
                  : (_recoveryStatus?.state ?? AnswerRunState.unknown),
              supported: _recoverySupported && !_recoveryExplicitlyUnsupported,
              canContinue: _recoveryStatus?.canOfferContinue == true,
              resyncing: _recoveryResyncing,
              continuing: _recoveryContinuing,
              onResync: () => unawaited(_resyncAnswer()),
              onContinue: _recoveryStatus?.canOfferContinue == true
                  ? () => unawaited(_continueAnswer())
                  : null,
              onKeep: _keepRecoveryAsIs,
              onViewConversation: _viewRecoveryConversation,
              capabilities: _recoveryStatus?.capabilities ??
                  AnswerRecoveryCapabilities.unsupported,
              notice: _recoveryNotice,
            ),
          if (readingNoticeBanner != null) readingNoticeBanner,
          ..._buildV060ComposerTopBar(context),
          _composerBar(scheme,
              availableHeight: viewport.maxHeight, floating: macChat),
        ]);
      }

      final persistentComposer = _MeasuredBoxHeight(
        onChanged: _setBottomExpandedHeight,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            if (_shouldShowRecoveryCard)
              Padding(
                padding: const EdgeInsets.fromLTRB(12, 0, 12, 6),
                child: AnswerRecoveryCard(
                  key: const ValueKey('answer-recovery-panel'),
                  state: _recoveryExplicitlyUnsupported && !_recoverySupported
                      ? AnswerRunState.unknown
                      : (_recoveryStatus?.state ?? AnswerRunState.unknown),
                  supported:
                      _recoverySupported && !_recoveryExplicitlyUnsupported,
                  canContinue: _recoveryStatus?.canOfferContinue == true,
                  resyncing: _recoveryResyncing,
                  continuing: _recoveryContinuing,
                  onResync: () => unawaited(_resyncAnswer()),
                  onContinue: _recoveryStatus?.canOfferContinue == true
                      ? () => unawaited(_continueAnswer())
                      : null,
                  onKeep: _keepRecoveryAsIs,
                  onViewConversation: _viewRecoveryConversation,
                  capabilities: _recoveryStatus?.capabilities ??
                      AnswerRecoveryCapabilities.unsupported,
                  notice: _recoveryNotice,
                ),
              ),
            ..._buildV060ComposerTopBar(context),
            _composerBar(
              scheme,
              availableHeight: viewport.maxHeight,
              floating: true,
              busyOverride: isBusy,
              hideActionTooltipListenable: _composerCollapsed,
              trailingReserveListenable: _followBottom,
              invertTrailingReserve: true,
            ),
          ],
        ),
      );
      final showNonScrollOverlays = !_chatLayoutVisible('messages') ||
          (_loading && _messages.isEmpty) ||
          (_messages.isEmpty &&
              !waiting &&
              _turn.text.isEmpty &&
              localPending.isEmpty);
      final reduced = MediaQuery.disableAnimationsOf(context);
      return ColoredBox(
        color: SurfaceLevel.page.colorOf(scheme),
        child: Stack(
          fit: StackFit.expand,
          children: [
            if (showNonScrollOverlays)
              ListenableBuilder(
                listenable:
                    Listenable.merge([_topChromeHeight, _bottomExpandedHeight]),
                builder: (context, child) => Padding(
                  padding: EdgeInsets.only(
                    top: _topChromeHeight.value,
                    bottom: _bottomExpandedHeight.value,
                  ),
                  child: child,
                ),
                child: buildTranscriptBody(withMist: false),
              )
            else
              buildTranscriptBody(withMist: true),
            if (!showNonScrollOverlays)
              Positioned(
                top: 0,
                left: 0,
                right: 0,
                child: ListenableBuilder(
                  listenable: _topChromeHeight,
                  builder: (context, _) {
                    final guardHeight = math.min(
                      _topChromeHeight.value,
                      MediaQuery.paddingOf(context).top + 56.0,
                    );
                    return SizedBox(
                      height: guardHeight,
                      child: _ChromeScrollableTapShield(controller: _scroll),
                    );
                  },
                ),
              ),
            if (!showNonScrollOverlays)
              Positioned(
                left: 0,
                right: 0,
                bottom: 0,
                child: ListenableBuilder(
                  listenable: Listenable.merge([
                    _composerCollapsed,
                    _bottomExpandedHeight,
                    _bottomCollapsedHeight,
                  ]),
                  builder: (context, _) {
                    final guardHeight = _composerCollapsed.value
                        ? _bottomCollapsedHeight.value
                        : _bottomExpandedHeight.value;
                    return SizedBox(
                      height: guardHeight,
                      child: _ChromeScrollableTapShield(controller: _scroll),
                    );
                  },
                ),
              ),
            Positioned(
              top: 0,
              left: 0,
              right: 0,
              child: _MeasuredBoxHeight(
                onChanged: _setTopChromeHeight,
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    if (floatingHeader != null)
                      AnnotatedRegion<SystemUiOverlayStyle>(
                        value: mozeSystemOverlayStyle(
                          Theme.of(context).colorScheme.brightness,
                        ),
                        child: floatingHeader!,
                      ),
                    for (final banner in topBanners)
                      Padding(
                        padding: const EdgeInsets.fromLTRB(12, 0, 12, 6),
                        child: ClipRSuperellipse(
                          borderRadius: AppRadius.lg,
                          child: banner,
                        ),
                      ),
                    if (readingNoticeBanner != null)
                      Padding(
                        padding: const EdgeInsets.fromLTRB(12, 0, 12, 6),
                        child: readingNoticeBanner,
                      ),
                  ],
                ),
              ),
            ),
            Positioned(
              left: 0,
              right: 0,
              bottom: 0,
              child: ValueListenableBuilder<bool>(
                valueListenable: _composerCollapsed,
                child: persistentComposer,
                builder: (context, collapsed, composerChild) {
                  final streaming = isBusy || _turn.text.isNotEmpty;
                  return Stack(
                    alignment: Alignment.bottomCenter,
                    children: [
                      ExcludeSemantics(
                        excluding: collapsed,
                        child: ExcludeFocus(
                          excluding: collapsed,
                          child: IgnorePointer(
                            ignoring: collapsed,
                            child: AnimatedOpacity(
                              duration:
                                  reduced ? Duration.zero : MozeMotion.exit,
                              curve: Curves.easeOutCubic,
                              opacity: collapsed ? 0 : 1,
                              child: AnimatedAlign(
                                duration: reduced
                                    ? Duration.zero
                                    : MozeMotion.release,
                                curve: Curves.easeOutCubic,
                                alignment: Alignment.bottomCenter,
                                heightFactor: collapsed ? 0.0 : 1.0,
                                child: ClipRect(
                                  clipBehavior:
                                      collapsed ? Clip.hardEdge : Clip.none,
                                  child: composerChild,
                                ),
                              ),
                            ),
                          ),
                        ),
                      ),
                      if (collapsed)
                        _MeasuredBoxHeight(
                          onChanged: _setBottomCollapsedHeight,
                          child: SafeArea(
                            top: false,
                            child: Padding(
                              padding: EdgeInsets.fromLTRB(
                                floatingOuterH,
                                floatingOuterV,
                                floatingOuterH,
                                floatingOuterV,
                              ),
                              child: LayoutBuilder(
                                builder: (context, rowBounds) {
                                  final scrollBtnWidth =
                                      streaming ? 112.0 : 48.0;
                                  final estimatedPillWidth = 118.0;
                                  final centeredRight = (rowBounds.maxWidth +
                                          estimatedPillWidth) /
                                      2;
                                  final buttonLeft =
                                      rowBounds.maxWidth - scrollBtnWidth;
                                  final needsShift =
                                      centeredRight + 10 > buttonLeft;
                                  return Padding(
                                    padding: EdgeInsetsDirectional.only(
                                      end: needsShift ? scrollBtnWidth + 10 : 0,
                                    ),
                                    child: Center(
                                      child: ChatCollapsedComposerPill(
                                        key: const ValueKey(
                                            'chat-collapsed-composer-pill'),
                                        onTap: _expandComposerAndFocus,
                                      ),
                                    ),
                                  );
                                },
                              ),
                            ),
                          ),
                        ),
                    ],
                  );
                },
              ),
            ),
            ListenableBuilder(
              listenable: Listenable.merge([
                _followBottom,
                _composerCollapsed,
              ]),
              builder: (context, _) {
                final following = _followBottom.value;
                final collapsed = _composerCollapsed.value;
                final bottomOffset =
                    MediaQuery.paddingOf(context).bottom + floatingOuterV;
                return AnimatedPositionedDirectional(
                  duration: reduced ? Duration.zero : MozeMotion.release,
                  curve: Curves.easeOutCubic,
                  end: floatingOuterH,
                  bottom: bottomOffset,
                  child: ChatScrollToBottomButton(
                    key: const ValueKey('chat-scroll-to-bottom'),
                    visible: !following,
                    streaming: isBusy || _turn.text.isNotEmpty,
                    compact: !collapsed,
                    newReplyCount: !following && _awaySummary != null
                        ? _awaySummary!.entries.length
                        : 0,
                    compactBadge: true,
                    onPressed: _returnToLatest,
                  ),
                );
              },
            ),
          ],
        ),
      );
    });
  }

  void _returnToLatest() {
    _cancelReadingRestore();
    _findGeneration++;
    _jumpLoadGeneration++;
    _scroll.forgetAnchor();
    _followBottom.value = true;
    _composerCollapsed.value = false;
    if (_historyWindowActive) {
      _historyWindowActive = false;
      _historyHasMore = false;
      unawaited(_load());
      return;
    }
    if (!_scroll.hasClients) return;
    final target = _scroll.position.minScrollExtent;
    if (MediaQuery.disableAnimationsOf(context)) {
      _scroll.jumpTo(target);
      _reportReadingPosition(force: true);
    } else {
      unawaited(_scroll.animateTo(target,
          duration: const Duration(milliseconds: 165),
          curve: Curves.easeOutCubic));
    }
  }

  void _cancelReadingRestore() {
    _readingRestoreGeneration++;
    _readingRestorePending = false;
    _readingLocked = false;
    _readingRestoreVerified = false;
    _readingUnresolved = false;
    _readingAlignInFlight = false;
    _resumeAnchorId = null;
    _readingNotice = null;
    _readingAlignScheduled = false;
  }

  /// A person's drag, fling, wheel or keyboard scroll takes ownership away
  /// from any programmatic restore/realign immediately. Late alignment loops
  /// notice the bumped generation and stop before touching the new position.
  void _releaseReadingLockForUserScroll() {
    _readingRestoreGeneration++;
    _readingLocked = false;
    _readingRestoreVerified = false;
    _readingUnresolved = false;
    _readingAlignInFlight = false;
    _resumeAnchorId = null;
    _readingNotice = null;
    _readingAlignScheduled = false;
  }

  void _nextReadingFrame(VoidCallback step) {
    WidgetsBinding.instance.addPostFrameCallback((_) => step());
    // scheduleFrame() is ignored while post-frame callbacks are running, so
    // defer it to a microtask to get the next layout-stability frame.
    Future<void>.microtask(() {
      if (mounted) WidgetsBinding.instance.scheduleFrame();
    });
  }

  String? _visibleReadingAnchor() {
    if (!_scroll.hasClients) return null;
    final start = _scroll.offset;
    final far = start + _scroll.position.viewportDimension;
    final activeBottom = _composerCollapsed.value
        ? _bottomCollapsedHeight.value
        : _bottomExpandedHeight.value;
    var safeStart = start + (_immersiveMobileActive ? activeBottom : 0.0);
    var safeFar = far - (_immersiveMobileActive ? _topChromeHeight.value : 0.0);
    if (safeFar <= safeStart + 24) {
      safeStart = start;
      safeFar = far;
    }
    String? topId;
    var topEdge = double.negativeInfinity;
    for (final row in _messageKeys.entries) {
      if (!row.key.startsWith('id:')) continue;
      final edge = _rowAnchor(row.value);
      if (edge == null) continue;
      if (edge >= safeStart - 4 && edge <= safeFar + 4 && edge > topEdge) {
        topEdge = edge;
        topId = row.key.substring(3);
      }
    }
    return topId;
  }

  Rect? _chatViewportRect() {
    if (!_scroll.hasClients) return null;
    final ctx = _scroll.position.context.notificationContext ??
        _scroll.position.context.storageContext;
    final box = ctx.findRenderObject();
    if (box is! RenderBox || !box.attached || !box.hasSize) return null;
    final raw = box.localToGlobal(Offset.zero) & box.size;
    if (!_immersiveMobileActive) return raw;
    final topInset = _topChromeHeight.value;
    final bottomInset = _composerCollapsed.value
        ? _bottomCollapsedHeight.value
        : _bottomExpandedHeight.value;
    if (topInset + bottomInset >= raw.height - 80) return raw;
    return Rect.fromLTRB(
      raw.left,
      raw.top + topInset,
      raw.right,
      raw.bottom - bottomInset,
    );
  }

  /// Where the restored message should sit inside the chat viewport. Short
  /// messages are shown whole with room around them; long messages return to
  /// their first readable segment instead of their tail.
  double _desiredReadingTop(Rect viewport, double height) {
    if (height <= viewport.height * 0.45) {
      // Leave room for one neighbor above while keeping the whole message
      // inside the viewport.
      var desired =
          viewport.top + math.max(height + 16, viewport.height * 0.12);
      final maxTop = viewport.bottom - height - 12;
      if (desired > maxTop) desired = maxTop;
      if (desired < viewport.top + 6) desired = viewport.top + 6;
      return desired;
    }
    return viewport.top + math.min(56.0, viewport.height * 0.08);
  }

  bool _readingRectReadable(Rect viewport, Rect rect) {
    if (rect.height <= 0) return false;
    final short = rect.height <= viewport.height * 0.45;
    if (short) {
      return rect.top >= viewport.top - 1 &&
          rect.bottom <= viewport.bottom + 1 &&
          rect.height <= viewport.height + 1;
    }
    // Long message: its first readable segment must be visible near the top.
    final visible = math.min(rect.bottom, viewport.bottom) -
        math.max(rect.top, viewport.top);
    return rect.top >= viewport.top - 1 &&
        rect.top <= viewport.top + viewport.height * 0.35 &&
        visible >= math.min(120.0, viewport.height * 0.3);
  }

  double? _alignedReadingOffset(Rect viewport, Rect rect, double height) {
    if (!_scroll.hasClients) return null;
    final pos = _scroll.position;
    final desiredTop = _desiredReadingTop(viewport, height);
    final delta = rect.top - desiredTop;
    final axisUp = pos.axisDirection == AxisDirection.up;
    // Reverse lists move content down as the offset grows; ordinary lists
    // move content up. Jump once to the offset that puts the target at the
    // desired reading line, clamped to the real scroll extent.
    final deltaOffset = axisUp ? -delta : delta;
    return (pos.pixels + deltaOffset)
        .clamp(pos.minScrollExtent, pos.maxScrollExtent)
        .toDouble();
  }

  void _reportReadingPosition({bool force = false}) {
    if (!mounted || !_scroll.hasClients) return;
    // Nothing is committed while the first restore is pending or while a
    // requested target is still being laid out/realigned.
    if (_readingRestorePending) return;
    if (_readingLocked && !_readingRestoreVerified) return;
    final pos = _scroll.position;
    final fraction = mozeReadingFractionForOffset(
        offset: _scroll.offset, maxScrollExtent: pos.maxScrollExtent);
    String? anchor;
    if (_readingLocked) {
      // The verified/locked target owns the saved anchor. Reporting another
      // row that merely shares the viewport would make the next launch drift
      // away from what the person was reading.
      anchor = _resumeAnchorId ?? _visibleReadingAnchor();
    } else {
      final atLatest = pos.extentBefore < 24;
      if (atLatest && _followBottom.value && _readingNotice == null) {
        anchor = null;
        if (!force &&
            anchor == _readingAnchorOut &&
            (1.0 - _readingFractionOut).abs() < 0.005) {
          return;
        }
        _readingAnchorOut = anchor;
        _readingFractionOut = 1.0;
        widget.onReadingPosition?.call(anchor, 1.0);
        return;
      }
      anchor = _visibleReadingAnchor() ?? _resumeAnchorId;
    }
    if (!force &&
        anchor == _readingAnchorOut &&
        (fraction - _readingFractionOut).abs() < 0.005) {
      return;
    }
    _readingAnchorOut = anchor;
    _readingFractionOut = fraction;
    widget.onReadingPosition?.call(anchor, fraction);
  }

  void _lockNearbyReadingAnchor() {
    final anchor = _visibleReadingAnchor();
    _resumeAnchorId = anchor;
    _readingLocked = anchor != null;
  }

  /// Re-aligns the locked reading anchor after a layout-only change (late
  /// image, wrapped text, rotation, keyboard or text scale) without fighting
  /// a drag and without ever replacing the saved target with another row.
  void _scheduleReadingRealign() {
    if (_readingAlignScheduled || _readingAlignInFlight) return;
    if (!_readingLocked || _resumeAnchorId == null || _readingUnresolved) {
      return;
    }
    _readingAlignScheduled = true;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      _readingAlignScheduled = false;
      if (!mounted || !_readingLocked || _resumeAnchorId == null) return;
      if (_readingUnresolved || _readingAlignInFlight) return;
      if (_followBottom.value && _readingNotice == null) {
        _readingLocked = false;
        _resumeAnchorId = null;
        return;
      }
      final anchor = _resumeAnchorId!;
      _restoreReadingAnchor(anchor, generation: ++_readingRestoreGeneration);
    });
    WidgetsBinding.instance.scheduleFrame();
  }

  /// Restores a reading scene after the first snapshot (507 item 15, 602
  /// items 07-09). Locates the stable anchor (loading history around it when
  /// needed), distinguishes a positively deleted target from offline or
  /// partially loaded history, waits for layout to settle and verifies the
  /// target inside the chat viewport before committing it. It never sends,
  /// approves or controls.
  void _startReadingRestore() {
    final anchor = _resumeAnchorId;
    final fraction = _resumeFraction;
    if (anchor == null && fraction <= 0) {
      _scrollToBottom(animate: false);
      return;
    }
    final epoch = _draftEpoch;
    final thread = _threadId;
    final generation = ++_readingRestoreGeneration;
    _followBottom.value = false;
    _readingRestoreVerified = false;
    _readingUnresolved = false;
    _readingAlignInFlight = false;
    bool stillCurrent() =>
        mounted &&
        _currentDraft(epoch) &&
        _threadId == thread &&
        generation == _readingRestoreGeneration;
    bool readable(String id) =>
        _displayMessages.any((m) => '${m['id'] ?? ''}' == id);
    unawaited(() async {
      if (anchor == null) {
        _restoreReadingFraction(fraction, generation: generation);
        return;
      }
      if (!readable(anchor)) {
        var loadFailed = false;
        var historyExhausted = false;
        try {
          final around = await _loadChatHistoryPage(around: anchor);
          if (!stillCurrent()) return;
          if (around == null) {
            loadFailed = true;
          } else if (around.messages.any((m) => '${m['id'] ?? ''}' == anchor)) {
            _applyHistoryWindow(around);
          } else {
            // Some hosts ignore around and paginate backwards instead.
            var cursor =
                _messages.isNotEmpty ? '${_messages.first['id'] ?? ''}' : '';
            var hasMore =
                around.hasMore || _historyHasMore || _messages.isNotEmpty;
            var pages = 0;
            var found = false;
            while (!found && cursor.isNotEmpty && hasMore && pages < 40) {
              pages++;
              final older = await _loadChatHistoryPage(before: cursor);
              if (!stillCurrent()) return;
              if (older == null) {
                loadFailed = true;
                break;
              }
              if (older.messages.isEmpty) {
                if (!older.hasMore) historyExhausted = true;
                break;
              }
              final known = {for (final m in _messages) '${m['id'] ?? ''}'};
              final fresh = older.messages
                  .where((m) => !known.contains('${m['id'] ?? ''}'))
                  .toList();
              if (fresh.isEmpty) {
                if (!older.hasMore) historyExhausted = true;
                break;
              }
              if (older.messages.any((m) => '${m['id'] ?? ''}' == anchor)) {
                _prependHistory(older.messages, hasMore: older.hasMore);
                found = true;
                break;
              }
              _prependHistory(fresh, hasMore: older.hasMore);
              cursor = '${fresh.first['id'] ?? ''}';
              hasMore = older.hasMore;
            }
            if (!found && !loadFailed) {
              // Deletion is only concluded when history search completed and
              // the host states there is nothing older left to load.
              historyExhausted = !hasMore ||
                  historyExhausted ||
                  (pages == 0 && !around.hasMore);
            }
          }
        } catch (_) {
          loadFailed = true;
        }
        if (!stillCurrent()) return;
        if (!readable(anchor)) {
          final nearby = fraction > 0 && fraction < 1 ? fraction : 0.5;
          if (!loadFailed && historyExhausted) {
            // Positively absent from fully loaded history: nearby readable
            // position + notice, never repeatedly snap back to the bottom.
            setState(() => _readingNotice = _text(
                context,
                'The original reading position is no longer in this conversation. Showing a nearby position.',
                '原来的阅读位置已不在此会话中，已显示附近位置。'));
            _restoreReadingFraction(nearby, generation: generation);
          } else {
            // Offline, slow or partially loaded history: never claim the
            // message was deleted and keep the original anchor for the next
            // online attempt; show a temporary nearby position.
            setState(() => _readingNotice = _text(
                context,
                'The original reading position is not available yet. Showing a nearby position.',
                '原来的阅读位置暂时无法确认，已显示附近位置。'));
            _restoreReadingFraction(nearby,
                generation: generation, fallbackAnchorId: anchor);
          }
          return;
        }
      }
      if (readable(anchor)) {
        _restoreReadingAnchor(anchor, generation: generation);
      }
    }());
  }

  void _restoreReadingAnchor(String anchor, {required int generation}) {
    final epoch = _draftEpoch;
    final thread = _threadId;
    _resumeAnchorId = anchor;
    _readingLocked = true;
    _readingRestoreVerified = false;
    _readingUnresolved = false;
    _readingAlignInFlight = true;
    _followBottom.value = false;
    double? lastTop;
    double? lastHeight;
    double? lastMax;
    double? lastOffset;
    var stableFrames = 0;
    var tries = 0;
    var waits = 0;
    var estimateJumps = 0;
    var alignJumps = 0;
    var stuck = 0;
    bool current() =>
        mounted &&
        _currentDraft(epoch) &&
        _threadId == thread &&
        generation == _readingRestoreGeneration &&
        _readingLocked &&
        _resumeAnchorId == anchor;
    void finish() {
      if (generation == _readingRestoreGeneration) {
        _readingAlignInFlight = false;
      }
    }

    void commit() {
      _readingRestoreVerified = true;
      finish();
      if (_immersiveMobileActive &&
          _scroll.hasClients &&
          _scroll.position.maxScrollExtent > 72 &&
          _scroll.offset >= 64 &&
          !_hasImportantComposerState()) {
        _composerCollapsed.value = true;
      }
      _reportReadingPosition(force: true);
    }

    void step() {
      if (!current()) {
        if (generation == _readingRestoreGeneration) {
          _readingAlignInFlight = false;
        }
        return;
      }
      if (!_scroll.hasClients) {
        if (waits++ < 40) {
          _nextReadingFrame(step);
        } else {
          finish();
        }
        return;
      }
      if (tries++ > 90) {
        finish();
        return;
      }
      final key = 'id:$anchor';
      final target = _messageKeys[key]?.currentContext;
      if (target == null) {
        final index = _visibleIndices[key];
        if (index == null) {
          // Not in the build yet (setState/history page still on its way).
          _nextReadingFrame(step);
          return;
        }
        final viewport = _scroll.position;
        final length = _filteredMessages.length;
        if (length <= 0) {
          finish();
          return;
        }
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
        if (estimateJumps++ >= 24) {
          finish();
          return;
        }
        final next = (relative ?? (length - index) * estimate)
            .clamp(viewport.minScrollExtent, viewport.maxScrollExtent);
        _scroll.jumpTo(next);
        _nextReadingFrame(step);
        return;
      }
      final box = target.findRenderObject();
      final viewport = _chatViewportRect();
      if (box is! RenderBox || !box.hasSize || viewport == null) {
        _nextReadingFrame(step);
        return;
      }
      final rect = box.localToGlobal(Offset.zero) & box.size;
      final height = rect.height;
      final pos = _scroll.position;
      final max = pos.maxScrollExtent;
      final offset = pos.pixels;
      if (lastTop != null &&
          (rect.top - lastTop!).abs() < 0.5 &&
          (height - lastHeight!).abs() < 0.5 &&
          (max - lastMax!).abs() < 0.5 &&
          (offset - lastOffset!).abs() < 0.5) {
        stableFrames++;
      } else {
        stableFrames = 0;
      }
      lastTop = rect.top;
      lastHeight = height;
      lastMax = max;
      lastOffset = offset;
      if (stableFrames < 1) {
        // Wait for the initial measurement, sliver corrections and any late
        // layout growth to settle before touching the scroll offset.
        _nextReadingFrame(step);
        return;
      }
      final desiredTop = _desiredReadingTop(viewport, height);
      final atDesired = (rect.top - desiredTop).abs() <= 2.0;
      final readable = _readingRectReadable(viewport, rect);
      final next = _alignedReadingOffset(viewport, rect, height);
      final canMove = next != null && (next - pos.pixels).abs() > 0.5;
      if (readable && (atDesired || !canMove)) {
        commit();
        return;
      }
      if (canMove && alignJumps < 12) {
        alignJumps++;
        _scroll.jumpTo(next);
        stableFrames = 0;
        _nextReadingFrame(step);
        return;
      }
      if (readable || alignJumps >= 12) {
        // Already visible/clamped at a real scroll extent.
        commit();
        return;
      }
      if (!canMove) {
        if (++stuck > 3) finish();
      }
      _nextReadingFrame(step);
    }

    _nextReadingFrame(step);
    WidgetsBinding.instance.scheduleFrame();
  }

  void _restoreReadingFraction(double fraction,
      {required int generation, String? fallbackAnchorId}) {
    final epoch = _draftEpoch;
    final thread = _threadId;
    _resumeAnchorId = fallbackAnchorId;
    _readingLocked = true;
    _readingRestoreVerified = false;
    _readingUnresolved = fallbackAnchorId != null;
    _readingAlignInFlight = true;
    _followBottom.value = false;
    double? lastMax;
    var stableFrames = 0;
    var frames = 0;
    var waits = 0;
    bool current() =>
        mounted &&
        _currentDraft(epoch) &&
        _threadId == thread &&
        generation == _readingRestoreGeneration &&
        _readingLocked;
    void finish() {
      if (generation == _readingRestoreGeneration) {
        _readingAlignInFlight = false;
      }
    }

    void step() {
      if (!current()) {
        if (generation == _readingRestoreGeneration) {
          _readingAlignInFlight = false;
        }
        return;
      }
      if (!_scroll.hasClients) {
        if (waits++ < 40) {
          _nextReadingFrame(step);
        } else {
          finish();
        }
        return;
      }
      if (frames++ > 60) {
        finish();
        return;
      }
      final pos = _scroll.position;
      if (!pos.hasContentDimensions || !pos.hasViewportDimension) {
        _nextReadingFrame(step);
        return;
      }
      final max = pos.maxScrollExtent;
      if (lastMax != null && (max - lastMax!).abs() < 0.5) {
        stableFrames++;
      } else {
        stableFrames = 0;
      }
      lastMax = max;
      if (stableFrames < 2) {
        _nextReadingFrame(step);
        return;
      }
      final offset =
          mozeScrollOffsetForFraction(fraction: fraction, maxScrollExtent: max)
              .clamp(pos.minScrollExtent, max)
              .toDouble();
      _scroll.jumpTo(offset);
      _followBottom.value = fraction >= 0.99 && offset < 24;
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (!current()) {
          if (generation == _readingRestoreGeneration) {
            _readingAlignInFlight = false;
          }
          return;
        }
        if (fallbackAnchorId != null) {
          // Keep the original anchor for the next attempt; the fallback
          // fraction is only the temporary visual position.
          _resumeAnchorId = fallbackAnchorId;
          _readingLocked = true;
          _readingUnresolved = true;
          _readingRestoreVerified = true;
        } else if (_followBottom.value && _readingNotice == null) {
          _readingLocked = false;
          _resumeAnchorId = null;
          _readingRestoreVerified = true;
        } else {
          _lockNearbyReadingAnchor();
          _readingRestoreVerified = true;
        }
        finish();
        if (_immersiveMobileActive &&
            !_followBottom.value &&
            max > 72 &&
            offset >= 64 &&
            !_hasImportantComposerState()) {
          _composerCollapsed.value = true;
        }
        _reportReadingPosition(force: true);
      });
      WidgetsBinding.instance.scheduleFrame();
    }

    _nextReadingFrame(step);
    WidgetsBinding.instance.scheduleFrame();
  }

  void _rememberPhoneReading() {
    if (defaultTargetPlatform != TargetPlatform.android ||
        !_scroll.hasClients ||
        widget.groupId.isNotEmpty ||
        _threadId == null) {
      return;
    }
    final visit = _draftEpoch;
    final thread = _threadId!;
    final start = _scroll.offset;
    final far = start + _scroll.position.viewportDimension;
    final activeBottom = _composerCollapsed.value
        ? _bottomCollapsedHeight.value
        : _bottomExpandedHeight.value;
    var safeStart = start + (_immersiveMobileActive ? activeBottom : 0.0);
    var safeFar = far - (_immersiveMobileActive ? _topChromeHeight.value : 0.0);
    if (safeFar <= safeStart + 24) {
      safeStart = start;
      safeFar = far;
    }
    String? selected;
    var best = double.infinity;
    for (final row in _messageKeys.entries) {
      if (!row.key.startsWith('id:')) continue;
      final edge = _rowAnchor(row.value);
      if (edge != null &&
          edge >= safeStart &&
          edge <= safeFar &&
          edge - safeStart < best) {
        selected = row.key.substring(3);
        best = edge - safeStart;
      }
    }
    final message = selected;
    if (message == null || _lastReadingMark == '$thread:$message') return;
    _lastReadingMark = '$thread:$message';
    unawaited(() async {
      try {
        final workspace = await _draftWorkspace;
        if (!_currentDraft(visit) ||
            _threadId != thread ||
            workspace != 'local') return;
        await _native.invokeMethod<bool>('rememberLocalPhoneReadingAnchor', {
          'botId': widget.botId,
          'threadId': thread,
          'messageId': message,
        });
      } catch (e, st) {
          /* A local bookmark is best effort; no new retries. */
          mozeLog.warn('chat_page', 'caught exception in chat_page._currentDraft', e, st);
        }
    }());
  }

  String _rowKeyFor(Map<String, Object?> row, int index) {
    final lk = row['liveKey'] as String?;
    if (lk != null && lk.isNotEmpty) return 'livekey:$lk';
    final id = '${row['id'] ?? ''}';
    final persistedLk = id.isEmpty ? null : _liveTracker?.liveKeyByRowId[id];
    if (persistedLk != null && persistedLk.isNotEmpty) {
      return 'livekey:$persistedLk';
    }
    return _rowId(row, index);
  }

  Map<String, Object?> _liveRowByKey(String liveKey) {
    final tracker = _liveTracker;
    final it = tracker?.itemByKey(liveKey);
    if (it == null || tracker == null) {
      return const <String, Object?>{
        'role': 'bot',
        'kind': 'text',
        'text': '',
        'localLive': true,
        'liveKey': '',
      };
    }
    final firstVisible = tracker.items.indexWhere((e) => e.text.isNotEmpty);
    final idx = tracker.items.indexWhere((e) => e.key == liveKey);
    final showReasoning = idx >= 0 && idx == firstVisible;
    final reasoningText =
        tracker.reasoning.isNotEmpty ? tracker.reasoning : _turn.reasoning;
    return it.toRow(
      reasoning: showReasoning ? reasoningText : '',
      reasoningMs: _turn.reasoningMs,
    );
  }

  /// While an answer-recovery session has an authoritative non-terminal
  /// snapshot applied, the recovery merger assembles prefix + seq-ordered SSE
  /// deltas and owns answer text. Tracker items stay in the hub's memory but
  /// never render a competing bubble until recovery releases ownership.
  bool get _recoveryOwnsAnswerText {
    final merger = _recoveryMerger;
    final status = _recoveryStatus;
    if (merger == null || status == null) return false;
    if (merger.state == AnswerRunState.completed) return false;
    if (_recoveryDismissedKey != null &&
        _recoveryDismissKey(status) == _recoveryDismissedKey) {
      return false;
    }
    return true;
  }

  List<Map<String, Object?>> get _combinedDisplayMessages {
    final base = _displayMessages;
    if (_recoveryOwnsAnswerText) return base;
    final tracker = _liveTracker;
    var raw = base;
    if (tracker != null && tracker.items.isNotEmpty) {
      final extra = <Map<String, Object?>>[];
      for (final it in tracker.items) {
        if (it.text.isEmpty) continue;
        final pid = it.persistedId;
        if (pid != null && _messages.any((m) => '${m['id'] ?? ''}' == pid)) {
          continue;
        }
        extra.add(_liveRowByKey(it.key));
      }
      if (extra.isNotEmpty) raw = <Map<String, Object?>>[...base, ...extra];
    }
    return _foldTurnThoughtsIntoClouds(raw);
  }

  bool get _hasActiveHeroCloudRow => _combinedDisplayMessages
      .any((m) => m['kind'] == '__thought_clouds__' && m['cloudConverged'] == false);

  Widget _buildCloudRow(Map<String, Object?> row) {
    final settledList = (row['cloudSettled'] as List?)
            ?.whereType<ThoughtCloudItem>()
            .toList(growable: false) ??
        const <ThoughtCloudItem>[];
    return Padding(
      padding: const EdgeInsets.fromLTRB(4, 4, 32, 12),
      child: ThoughtCloudCluster(
        settled: settledList,
        active: row['cloudActive'] as ThoughtCloudItem?,
        converged: row['cloudConverged'] == true,
        summaryLabel: '${row['cloudSummary'] ?? ''}',
        maxWidth: math.max(220.0, MediaQuery.sizeOf(context).width - 76),
      ),
    );
  }

  static bool _isFoldableAssistantText(Map<String, Object?> m) {
    final role = '${m['role'] ?? ''}'.toLowerCase();
    final kind = '${m['kind'] ?? 'text'}';
    return role != 'user' &&
        kind == 'text' &&
        '${m['text'] ?? ''}'.trim().isNotEmpty &&
        m['tool'] == null &&
        m['card'] == null &&
        m['localLive'] != true &&
        m['diagnostic'] != true;
  }

  static bool _isHiddenToolNoise(Map<String, Object?> m) {
    final tmap = m['tool'] is Map ? m['tool'] as Map : const {};
    final name = '${tmap['name'] ?? m['toolName'] ?? ''}';
    final text = '${m['text'] ?? ''}';
    if (name.startsWith('Same call repeated') ||
        text.startsWith('Same call repeated')) {
      return true;
    }
    final failed = tmap['ok'] == false ||
        '${m['toolError'] ?? ''}' == 'true' ||
        m['toolError'] == true;
    final outcomeErr = name.startsWith('error:') ||
        text.startsWith('error:') ||
        m['stoppedBy'] != null ||
        tmap['rescue'] != null;
    return failed && !outcomeErr && tmap.isNotEmpty;
  }

  List<Map<String, Object?>> _foldTurnThoughtsIntoClouds(
      List<Map<String, Object?>> raw) {
    var hasTurnId = false;
    for (final row in raw) {
      if ('${row['turnId'] ?? ''}'.isNotEmpty) {
        hasTurnId = true;
        break;
      }
    }
    if (!hasTurnId) return raw;
    final turnActive =
        _sending || _turn.busy || (_liveTracker?.busy ?? false);
    final activeTurnId = _liveTracker?.activeTurnId ?? '';
    var lastUserRaw = -1;
    for (var i = 0; i < raw.length; i++) {
      if ('${raw[i]['role'] ?? ''}'.toLowerCase() == 'user') lastUserRaw = i;
    }
    final out = <Map<String, Object?>>[];
    var chunkStart = -1;
    final chunk = <Map<String, Object?>>[];
    void flush() {
      if (chunk.isEmpty) return;
      out.addAll(_foldOneTurnChunk(
        List<Map<String, Object?>>.from(chunk),
        startRawIndex: chunkStart,
        afterLastUser: chunkStart > lastUserRaw,
        turnActive: turnActive,
        activeTurnId: activeTurnId,
      ));
      chunk.clear();
      chunkStart = -1;
    }

    for (var i = 0; i < raw.length; i++) {
      final row = raw[i];
      if ('${row['role'] ?? ''}'.toLowerCase() == 'user') {
        flush();
        out.add(row);
      } else {
        if (chunk.isEmpty) chunkStart = i;
        chunk.add(row);
      }
    }
    flush();
    return out;
  }

  List<Map<String, Object?>> _foldOneTurnChunk(
    List<Map<String, Object?>> chunk, {
    required int startRawIndex,
    required bool afterLastUser,
    required bool turnActive,
    required String activeTurnId,
  }) {
    var blockTurnId = '';
    for (final r in chunk) {
      final t = '${r['turnId'] ?? ''}';
      if (t.isNotEmpty) {
        blockTurnId = t;
        break;
      }
    }
    final turnKey =
        blockTurnId.isEmpty ? 'seg-$startRawIndex' : blockTurnId;
    final isActive = turnActive &&
        activeTurnId.isNotEmpty &&
        blockTurnId == activeTurnId;

    final textPos = <int>[];
    for (var i = 0; i < chunk.length; i++) {
      // Only rows that explicitly share a real turnId are segments of one turn;
      // untagged assistant messages stay independent, selectable messages.
      if (blockTurnId.isNotEmpty &&
          '${chunk[i]['turnId'] ?? ''}' == blockTurnId &&
          _isFoldableAssistantText(chunk[i])) {
        textPos.add(i);
      }
    }
    final hasLiveText = chunk.any((r) =>
        r['localLive'] == true && '${r['text'] ?? ''}'.trim().isNotEmpty);

    final foldPos = <int>[];
    if (isActive) {
      if (hasLiveText) {
        foldPos.addAll(textPos);
      } else if (textPos.length >= 2) {
        foldPos.addAll(textPos.sublist(0, textPos.length - 1));
      }
    } else if (textPos.length >= 2) {
      foldPos.addAll(textPos.sublist(0, textPos.length - 1));
    }

    if (!isActive && foldPos.isEmpty) return chunk;
    final hasNoise = chunk.any(_isHiddenToolNoise);
    if (isActive && foldPos.isEmpty && !hasNoise) return chunk;

    final zh = Localizations.localeOf(context).languageCode == 'zh';
    final settled = <ThoughtCloudItem>[
      for (final pos in foldPos)
        ThoughtCloudItem(
          id: 'tc-${chunk[pos]['id'] ?? pos}',
          gist: _cloudGistFromText('${chunk[pos]['text']}', zh: zh),
          detail: '${chunk[pos]['text']}',
        ),
      if (hasNoise)
        ThoughtCloudItem(
          id: 'cloud-detour-$turnKey',
          gist: zh ? '换了个方法' : 'Switched approach',
          detail: zh
              ? '中途有接口或调用卡住了，助手换了个方式继续处理。'
              : 'A call stalled midway, so the assistant switched approach.',
          tone: ThoughtCloudTone.detour,
        ),
    ];
    final hero = isActive
        ? ThoughtCloudItem(
            id: 'cloud-hero-$turnKey',
            gist: _activeCloudHeroGist(chunk, zh: zh),
          )
        : null;
    if (!isActive && settled.isEmpty) return chunk;

    final foldSet = foldPos.toSet();
    final insertAt = foldPos.isNotEmpty
        ? foldPos.first
        : (textPos.isNotEmpty ? textPos.first : chunk.length);
    final cloudRow = <String, Object?>{
      'id': 'thought-clouds-$turnKey',
      'kind': '__thought_clouds__',
      'role': 'bot',
      'text': '',
      'turnId': blockTurnId,
      'cloudSettled': settled,
      'cloudActive': hero,
      'cloudConverged': !isActive,
      'cloudSummary': zh
          ? '想了一会儿 · ${settled.length} 个小念头'
          : 'Thought for a moment · ${settled.length} thoughts',
    };

    final result = <Map<String, Object?>>[];
    for (var i = 0; i < chunk.length; i++) {
      if (i == insertAt) result.add(cloudRow);
      if (foldSet.contains(i)) continue;
      if (i == (textPos.isNotEmpty ? textPos.last : -1) &&
          foldPos.isNotEmpty) {
        result.add({...chunk[i], '_cloudFoldedTurn': true});
      } else {
        result.add(chunk[i]);
      }
    }
    if (insertAt >= chunk.length) result.add(cloudRow);
    return result;
  }

  Widget _thinkingCloud({
    Key? key,
    required String reasoning,
    required bool running,
    required String idPrefix,
  }) {
    final zh = Localizations.localeOf(context).languageCode == 'zh';
    final items = _reasoningCloudItems(reasoning, zh: zh, prefix: idPrefix);
    final maxWidth = math.max(220.0, MediaQuery.sizeOf(context).width - 76);
    if (running) {
      final active = items.isNotEmpty
          ? ThoughtCloudItem(
              id: '$idPrefix-hero-${items.length - 1}',
              gist: items.last.gist,
            )
          : ThoughtCloudItem(
              id: '$idPrefix-hero',
              gist: zh ? '正在梳理思路' : 'Thinking it through',
            );
      final settled = items.length > 1
          ? items.sublist(0, items.length - 1)
          : const <ThoughtCloudItem>[];
      return Padding(
        padding: const EdgeInsets.only(top: 2, bottom: 6),
        child: ThoughtCloudCluster(
          key: key,
          settled: settled,
          active: active,
          converged: false,
          summaryLabel: '',
          maxWidth: maxWidth,
        ),
      );
    }
    if (items.isEmpty) {
      if (reasoning.trim().isEmpty) return const SizedBox.shrink();
      return Padding(
        padding: const EdgeInsets.only(top: 2, bottom: 6),
        child: ThoughtCloudCluster(
          key: key,
          settled: const <ThoughtCloudItem>[],
          active: null,
          converged: true,
          summaryLabel: zh ? '已完成思考' : 'Finished thinking',
          maxWidth: maxWidth,
        ),
      );
    }
    return Padding(
      padding: const EdgeInsets.only(top: 2, bottom: 6),
      child: ThoughtCloudCluster(
        key: key,
        settled: items,
        active: null,
        converged: true,
        summaryLabel: zh
            ? '想了一会儿 · ${items.length} 个小念头'
            : 'Thought for a moment · ${items.length} thoughts',
        maxWidth: maxWidth,
      ),
    );
  }

  static final RegExp _scaffoldLeakRe = RegExp(
    r'(?:agents(?:\.md|\s+system)|developer\s+(?:message|instruction)|token\s+budget|skill\.md|tool[_\s]?call|big\s+v\d+\s+answer)',
    caseSensitive: false,
  );

  static List<String> _splitReasoningThoughts(String raw) {
    final text = raw.replaceAll('\r\n', '\n').replaceAll('\r', '\n').trim();
    if (text.isEmpty) return const <String>[];
    final clean = <String>[];
    for (final rawLine in text.split('\n')) {
      var line = rawLine.trim();
      if (line.isEmpty || line.startsWith('```')) continue;
      line = line
          .replaceFirst(
              RegExp(r'^(?:[#>\-*•]+|\(?\d+\)?[.、):：]|step\s*\d+[:.\s]*)\s*',
                  caseSensitive: false),
              '')
          .replaceAll('**', '')
          .replaceAll('__', '')
          .trim();
      if (line.isEmpty) continue;
      if (_scaffoldLeakRe.hasMatch(line)) continue;
      final hasCjk = RegExp(r'[\u3400-\u9fff]').hasMatch(line);
      if (RegExp(r'^\d+$').hasMatch(line)) continue;
      if (!hasCjk && line.runes.length < 4) continue;
      if (line.runes.length < 2) continue;
      if (RegExp(r'^[\s`{}\[\](),;:.\-–—_/|]+$').hasMatch(line)) continue;
      clean.add(line);
    }
    var pieces = clean;
    if (pieces.length <= 1 && text.runes.length > 48) {
      final rawSentences = text
          .replaceAll('**', '')
          .replaceAll('__', '')
          .split(RegExp(r'(?<=[。！？!?；;])|(?<=[.!?])\s+'));
      pieces = <String>[
        for (final part in rawSentences)
          if (part.trim().runes.length >= 4 &&
              !_scaffoldLeakRe.hasMatch(part.trim()) &&
              !RegExp(r'^\d+$').hasMatch(part.trim()) &&
              !RegExp(r'^[\s`{}\[\](),;:.\-–—_/|]+$').hasMatch(part.trim()))
            part.trim(),
      ];
    }
    const maxSegments = 4;
    if (pieces.length > maxSegments) {
      final rest = pieces.sublist(maxSegments - 1).join('；');
      pieces = <String>[...pieces.sublist(0, maxSegments - 1), rest];
    }
    return pieces;
  }

  List<ThoughtCloudItem> _reasoningCloudItems(String reasoning,
      {required bool zh, required String prefix}) {
    final pieces = _splitReasoningThoughts(reasoning);
    final out = <ThoughtCloudItem>[];
    final seenGists = <String>{};
    for (var i = 0; i < pieces.length; i++) {
      final gist = _reasoningCloudGist(pieces[i], zh: zh);
      if (gist.isEmpty) continue;
      if (!seenGists.add(gist)) continue;
      out.add(ThoughtCloudItem(
        id: '$prefix-thought-$i',
        gist: gist,
        detail: pieces[i],
      ));
    }
    return out;
  }

  static String _stripReasoningLeadIns(String input) {
    var s = input.trim();
    const zhLead = <String>[
      r'^用户(?:说|问|想|希望|需要|在)?[，,:：\s]*',
      r'^我(?:先|来|要|想|应该|需要|得|会|可以|试试|看看)[，,:：\s]*',
      r'^让我[，,:：\s]*',
      r'^先[，,:：\s]*',
      r'^好的?[，,:：\s]*',
      r'^嗯+[，,:：\s]*',
      r'^那么?[，,:：\s]*',
      r'^接下来[，,:：\s]*',
      r'^另外[，,:：\s]*',
      r'^还有[，,:：\s]*',
      r'^然后[，,:：\s]*',
      r'^首先[，,:：\s]*',
      r'^可能[，,:：\s]*',
      r'^也许[，,:：\s]*',
    ];
    const enLead = <String>[
      r'^ok(?:ay)?\b[\s,.:;—–-]*',
      r'^alright\b[\s,.:;—–-]*',
      r'^well\b[\s,.:;—–-]*',
      r'^so\b[\s,.:;—–-]*',
      r'^now\b[\s,.:;—–-]*',
      r'^wait\b[\s,.:;—–-]*',
      r'^hmm+\b[\s,.:;—–-]*',
      r'^also\b[\s,.:;—–-]*',
      r'^and\b[\s,.:;—–-]*',
      r'^but\b[\s,.:;—–-]*',
      r'^then\b[\s,.:;—–-]*',
      r'^first\b[\s,.:;—–-]*',
      r'^next\b[\s,.:;—–-]*',
      r'^actually\b[\s,.:;—–-]*',
      r'^perhaps\b[\s,.:;—–-]*',
      r'^maybe\b[\s,.:;—–-]*',
      r'^note(?:\s+that)?\b[\s,.:;—–-]*',
      r'^remember\b[\s,.:;—–-]*',
      r"^(?:the\s+)?user\b(?:\s+(?:says?|said|asks?|asked|wants?|wanted|needs?|needed|seems?|is|wrote|writes?|greets?|greeted?|told))?[\s,.:;'—–-]*",
      r'^let\s+me\s+',
      r"^let's\s+",
      r"^i'll\s+",
      r'^i\s+will\s+',
      r"^i'm\s+going\s+to\s+",
      r'^i\s+am\s+going\s+to\s+',
      r'^i\s+should\s+',
      r'^i\s+need\s+to\s+',
      r'^i\s+want\s+to\s+',
      r'^i\s+have\s+to\s+',
      r'^i\s+can\s+',
      r'^i\s+think\s+',
      r'^i\s+guess\s+',
      r'^i\s+suppose\s+',
      r'^i\s+see\s+',
      r'^i\s+mean\s+',
      r'^i\s+',
      r"^i'm\s+",
      r"^i've\s+",
    ];
    final patterns = <String>[...enLead, ...zhLead];
    for (var round = 0; round < 3; round++) {
      final before = s;
      for (final pat in patterns) {
        final next =
            s.replaceFirst(RegExp(pat, caseSensitive: false), '').trim();
        if (next.isNotEmpty && next != s) s = next;
      }
      if (s == before) break;
    }
    return s;
  }

  String _reasoningCloudGist(String segment, {required bool zh}) {
    var s = segment
        .replaceAll('`', '')
        .replaceAll('**', '')
        .replaceAll('__', '')
        .replaceAll(RegExp(r'\s+'), ' ')
        .trim();
    const leadJunk = <String>['>', '"', "'", '“', '”', '‘', '’', '「', '」', ' '];
    while (s.isNotEmpty && leadJunk.any(s.startsWith)) {
      s = s.substring(1);
    }
    final lead = _stripReasoningLeadIns(s);
    if (lead.isNotEmpty && lead.runes.length >= 2) s = lead;
    while (s.isNotEmpty && leadJunk.any(s.startsWith)) {
      s = s.substring(1);
    }
    if (s.isEmpty) return '';
    if (_scaffoldLeakRe.hasMatch(s)) return '';
    final cjkCount = RegExp(r'[\u3400-\u9fff]').allMatches(s).length;
    final latinCount = RegExp(r'[A-Za-z]').allMatches(s).length;
    final useZh = cjkCount > 0 && cjkCount >= latinCount;
    if (useZh) {
      final cut = s.indexOf(RegExp(r'[：:。；;！!？?，,—–]'));
      if (cut >= 4) s = s.substring(0, cut);
      s = s.replaceFirst(RegExp(r'[，,。.；;：:、\s"”」]+$'), '');
      const maxLen = 12;
      final chars = s.runes.toList();
      if (chars.isEmpty || RegExp(r'^\d+$').hasMatch(s)) return '';
      if (chars.length > maxLen) {
        return '${String.fromCharCodes(chars.take(maxLen))}…';
      }
      return s;
    }
    final cut = s.indexOf(RegExp(r'[,.;:!?()\[\]—–]'));
    if (cut >= 3) s = s.substring(0, cut);
    s = s.trim();
    if (s.isEmpty) return '';
    const stopWords = <String>{
      'a', 'an', 'the', 'this', 'that', 'these', 'those', 'it', 'its', "it's",
      'i', 'me', 'my', 'we', 'our', 'us', 'you', 'your', 'he', 'she', 'they',
      'them', 'his', 'her', 'their', 'there', 'here', 'if', 'then', 'than', 'so',
      'but', 'and', 'or', 'nor', 'for', 'of', 'to', 'in', 'on', 'at', 'by',
      'with', 'from', 'as', 'is', 'are', 'was', 'were', 'be', 'been', 'being',
      'am', 'do', 'does', 'did', 'have', 'has', 'had', 'will', 'would', 'can',
      'could', 'should', 'shall', 'may', 'might', 'must', 'about', 'into', 'onto',
      'over', 'under', 'between', 'through', 'during', 'before', 'after', 'above',
      'below', 'again', 'further', 'once', 'any', 'some', 'all', 'each', 'few',
      'more', 'most', 'other', 'such', 'no', 'not', 'only', 'own', 'same', 'too',
      'very', 'just', 'also', 'now', 'up', 'down', 'out', 'off', 'why', 'how',
      'what', 'when', 'where', 'which', 'who', 'whom', 'whose', 'whether',
    };
    final words = s
        .split(RegExp(r'\s+'))
        .map((w) => w.replaceAll(RegExp(r'^[^A-Za-z0-9]+|[^A-Za-z0-9]+$'), ''))
        .where((w) => w.isNotEmpty && !stopWords.contains(w.toLowerCase()))
        .toList();
    if (words.isEmpty) return '';
    if (words.length == 1 &&
        (RegExp(r'^\d+$').hasMatch(words.first) || words.first.length <= 4)) {
      return '';
    }
    final picked = <String>[];
    var len = 0;
    for (final w in words) {
      if (picked.length >= 3) break;
      final nextLen = len == 0 ? w.length : len + 1 + w.length;
      if (picked.isNotEmpty && nextLen > 18) break;
      picked.add(w);
      len = nextLen;
    }
    if (picked.isEmpty) picked.add(words.first);
    var gist = picked.join(' ');
    final truncated = picked.length < words.length;
    final first = String.fromCharCode(gist.runes.first);
    final up = first.toUpperCase();
    if (up != first) gist = '$up${String.fromCharCodes(gist.runes.skip(1))}';
    if (truncated) gist = '$gist…';
    return gist;
  }

  String _cloudGistFromText(String rawText, {required bool zh}) {
    var line = rawText
        .split('\n')
        .map((l) => l.trim())
        .firstWhere((l) => l.isNotEmpty, orElse: () => '');
    line = line.replaceFirst(RegExp(r'^[#>*\-\s]+'), '');
    line = line.replaceFirst(
        RegExp(r'^(?:嘻+|哈哈+|嘿嘿+|好的?|好嘞|嗯+|行吧?|ok(?:ay)?|查到了|搞定了?)[,，。~～\s:：]+',
            caseSensitive: false),
        '');
    if (line.isEmpty) return zh ? '继续处理' : 'Working on it';
    final cut = line.indexOf(RegExp(r'[：:。；;！!？?]'));
    if (cut >= 4) line = line.substring(0, cut);
    final maxLen = zh ? 12 : 28;
    final chars = line.runes.toList();
    if (chars.length > maxLen) {
      return String.fromCharCodes(chars.take(maxLen));
    }
    return line;
  }

  String _activeCloudHeroGist(List<Map<String, Object?>> chunk,
      {required bool zh}) {
    if (chunk.any(_isHiddenToolNoise)) {
      return zh ? '卡了一下，换个方法试试' : 'Retrying a different way';
    }
    for (final r in chunk.reversed) {
      final tmap = r['tool'] is Map ? r['tool'] as Map : const {};
      final rawName = '${tmap['name'] ?? r['toolName'] ?? ''}'.trim();
      if (rawName.isEmpty) continue;
      final n = rawName.toLowerCase();
      if (n.startsWith('same call repeated')) return zh ? '卡了一下，换个方法试试' : 'Adjusting approach';
      if (n.contains('browser') || n.contains('click') || n.contains('navigate')) {
        return zh ? '正在网页里找内容' : 'Looking through pages';
      }
      if (n.contains('search') || n.contains('web') || n.contains('query')) {
        return zh ? '正在搜索资料' : 'Searching sources';
      }
      if (n.contains('bash') || n.contains('shell') || n.contains('terminal')) {
        return zh ? '正在跑命令查证' : 'Checking via commands';
      }
      if (n.contains('read') || n.contains('file') || n.contains('pdf')) {
        return zh ? '正在读文件和正文' : 'Reading files';
      }
      if (n.contains('write') || n.contains('edit') || n.contains('save')) {
        return zh ? '正在整理写入内容' : 'Writing it down';
      }
      return zh ? '正在调用工具处理' : 'Working with tools';
    }
    final thinking = _turn.phase == 'thinking' ||
        _liveTracker?.phase == 'thinking' ||
        (_turn.reasoning.isNotEmpty && _liveTracker?.hasLiveText != true);
    return zh
        ? (thinking ? '正在梳理思路' : '正在想下一步怎么做')
        : (thinking ? 'Thinking it through' : 'Planning the next step');
  }

  void _recordSseRowArrival(String id) {
    if (id.isEmpty) return;
    _sseRowArrivalSeq[id] = ++_sseArrivalCounter;
    if (_sseRowArrivalSeq.length > 512) {
      final floor = _sseArrivalCounter - 512;
      _sseRowArrivalSeq.removeWhere((_, seq) => seq < floor);
    }
  }

  /// A snapshot read started before SSE rows arrived can return after them over
  /// a slower HTTP round-trip. Never drop or overwrite those newer SSE rows.
  List<Map<String, Object?>> _mergeSnapshotWithSseRows(
    List<Map<String, Object?>> snapshot,
    int startArrival,
  ) {
    if (_sseRowArrivalSeq.isEmpty || _messages.isEmpty) return snapshot;
    final localNewer = <String, Map<String, Object?>>{};
    final missingLocal = <Map<String, Object?>>[];
    final snapIds = <String>{
      for (final m in snapshot) '${m['id'] ?? ''}',
    };
    for (final m in _messages) {
      final id = '${m['id'] ?? ''}';
      if (id.isEmpty || !_sseRowArrivalSeq.containsKey(id)) continue;
      final arrival = _sseRowArrivalSeq[id]!;
      if (snapIds.contains(id)) {
        // Only override snapshot fields with SSE rows that arrived AFTER
        // the snapshot read began.
        if (arrival > startArrival) localNewer[id] = m;
      } else {
        // An SSE-delivered row missing from a delayed/stale read must never
        // vanish from the screen.
        missingLocal.add(m);
      }
    }
    if (localNewer.isEmpty && missingLocal.isEmpty) return snapshot;
    return <Map<String, Object?>>[
      for (final m in snapshot) localNewer['${m['id'] ?? ''}'] ?? m,
      ...missingLocal,
    ];
  }

  void _scheduleQuietPostTurnLoad() {
    _postTurnLoadTimer?.cancel();
    _postTurnLoadTimer = Timer(const Duration(milliseconds: 180), () {
      _postTurnLoadTimer = null;
      if (!mounted) return;
      unawaited(_load(silent: true));
    });
  }

  void _holdReadingPosition({bool liveOnly = false}) {
    if (_followBottom.value || !_scroll.hasClients) return;
    // Live answer bubbles now grow inside displayMessages rather than inside
    // _MeasuredTail. Anchor the nearest visible message row for both paths so
    // growth anywhere above the reader is compensated before paint.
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
    final tracker = _liveTracker;
    final lastUserIdx = _messages.lastIndexWhere(
        (m) => '${m['role'] ?? ''}'.toLowerCase() == 'user');
    final activeTurnRows = lastUserIdx >= 0
        ? _messages.sublist(lastUserIdx + 1)
        : _messages;
    final hasActiveTurnReasoning = activeTurnRows.any((m) =>
        '${m['role'] ?? ''}'.toLowerCase() != 'user' &&
        ('${m['reasoning'] ?? ''}'.trim().isNotEmpty ||
            m['kind'] == '__thought_clouds__'));
    bool overlapsActiveAssistant(String candidate) {
      final norm = candidate.trim();
      if (norm.isEmpty) return false;
      final prefixLen = math.min(24, norm.length);
      final head = norm.substring(0, prefixLen);
      return activeTurnRows.any((m) {
        if ('${m['role'] ?? ''}'.toLowerCase() == 'user') return false;
        final existing = '${m['text'] ?? ''}'.trim();
        if (existing.isEmpty) return false;
        return existing == norm ||
            existing.startsWith(head) ||
            norm.startsWith(existing.substring(0, math.min(24, existing.length)));
      });
    }
    final alreadyShown = <String>{
      for (final m in _messages)
        if ('${m['role'] ?? ''}' != 'user' &&
            '${m['kind'] ?? 'text'}' == 'text' &&
            '${m['text'] ?? ''}'.trim().isNotEmpty)
          '${m['text'] ?? ''}'.trim(),
    };

    if (_recoveryOwnsAnswerText) {
      final merger = _recoveryMerger!;
      final mergedText = merger.state == AnswerRunState.generating &&
              merger.streamingText.isNotEmpty
          ? merger.streamingText
          : '';
      if (mergedText.isNotEmpty &&
          !alreadyShown.contains(mergedText.trim()) &&
          !overlapsActiveAssistant(mergedText)) {
        if (tail['role'] != 'user' && tail['text'] == mergedText) {
          return const SizedBox.shrink();
        }
        return _message({
          'role': 'bot',
          'kind': 'text',
          'text': mergedText,
          if (!hasActiveTurnReasoning && _turn.reasoning.isNotEmpty)
            'reasoning': _turn.reasoning,
          if (_turn.reasoningMs != null) 'reasoningMs': _turn.reasoningMs,
          'streaming': true,
        });
      }
      if (_recoveryPartial.isNotEmpty &&
          !alreadyShown.contains(_recoveryPartial.trim()) &&
          !overlapsActiveAssistant(_recoveryPartial) &&
          !_busy &&
          _recoveryStatus?.state != AnswerRunState.generating) {
        return _message({
          'role': 'bot',
          'kind': 'text',
          'text': _recoveryPartial,
          'streaming': false,
        });
      }
    } else if (tracker != null && tracker.hasLiveText) {
      // Live answer bubbles render inside displayMessages under stable keys.
      return const SizedBox.shrink();
    } else if (tracker == null || tracker.items.isEmpty) {
      if (_recoveryPartial.isNotEmpty &&
          !alreadyShown.contains(_recoveryPartial.trim()) &&
          !overlapsActiveAssistant(_recoveryPartial) &&
          !_busy &&
          _recoveryStatus?.state != AnswerRunState.generating) {
        return _message({
          'role': 'bot',
          'kind': 'text',
          'text': _recoveryPartial,
          'streaming': false,
        });
      }
      final liveText = _turn.text;
      if (liveText.trim().isNotEmpty &&
          !alreadyShown.contains(liveText.trim()) &&
          !overlapsActiveAssistant(liveText)) {
        if (tail['role'] != 'user' && tail['text'] == liveText) {
          return const SizedBox.shrink();
        }
        return _message({
          'role': 'bot',
          'kind': 'text',
          'text': liveText,
          if (!hasActiveTurnReasoning && _turn.reasoning.isNotEmpty)
            'reasoning': _turn.reasoning,
          if (_turn.reasoningMs != null) 'reasoningMs': _turn.reasoningMs,
          'streaming': true,
        });
      }
    }
    if (!(_sending ||
        _busy ||
        current?['busy'] == true ||
        tracker?.busy == true)) {
      return const SizedBox.shrink();
    }
    if (_hasActiveHeroCloudRow || hasActiveTurnReasoning) {
      return const SizedBox.shrink();
    }
    final opening = _turn.opening;
    final line = tail['role'] == 'user' && tail['id'] == opening?.messageId
        ? opening?.text
        : null;
    final reasoningText = (tracker != null && tracker.reasoning.isNotEmpty)
        ? tracker.reasoning
        : _turn.reasoning;
    final isThinking =
        _turn.phase == 'thinking' || tracker?.phase == 'thinking';
    final hasReasoning = reasoningText.trim().isNotEmpty;
    if (hasReasoning) {
      return _thinkingCloud(
        key: const ValueKey('live-tail-thinking-cloud'),
        reasoning: reasoningText,
        running: true,
        idPrefix: 'live-tail',
      );
    }
    if (!_immersiveMobileActive &&
        (_turn.busy || tracker?.busy == true) &&
        isThinking) {
      return ThinkingBrainCapsule(
        reasoning: '',
        elapsedMs: _turn.thinkingElapsedMs,
        elapsedProvider: () => _turn.thinkingElapsedMs,
        startedAtMs: _turn.reasoningStartedAt,
        opening: line,
        running: true,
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
      await Navigator.of(context).push<void>(MozePageRoute(
          builder: (_) => FlutterChatPage(botId: botId, threadId: threadId)));
    }
    if (mounted && defaultTargetPlatform == TargetPlatform.android) {
      unawaited(_native.invokeMethod<void>(
          'setVirtualScreenActive', {'active': true, 'url': _webUrl}));
    }
  }

  Widget _dockActivityPane() {
    final events = _messages.where(_isActivityRecord).toList();
    if (events.isEmpty) {
      return Center(
          child: Text(_text(context, 'No activity recorded', '暂无运行活动')));
    }
    return ListView.builder(
        padding: const EdgeInsets.fromLTRB(8, 8, 8, 12),
        itemCount: events.length,
        itemBuilder: (context, index) => _messageDetail(events[index]));
  }

  void _highlightMessage(String id) {
    _highlightTimer?.cancel();
    if (_highlightedMessageId != id) {
      setState(() => _highlightedMessageId = id);
    }
    _highlightTimer = Timer(const Duration(milliseconds: 1800), () {
      if (!mounted || _highlightedMessageId != id) return;
      setState(() => _highlightedMessageId = null);
    });
  }

  void _applyHistoryWindow(MozeHistoryPage page) {
    setState(() {
      _messages = page.messages;
      _recomputeAwayChanges();
      _historyWindowActive = true;
      _historyHasMore = page.hasMore;
      _filteredSource = null;
      _messageKeys.removeWhere((_, key) => key.currentContext == null);
    });
  }

  void _prependHistory(List<Map<String, Object?>> older,
      {required bool hasMore}) {
    if (!mounted) return;
    final known = {for (final m in _messages) '${m['id'] ?? ''}'};
    final fresh = [
      for (final row in older)
        if (!known.contains('${row['id'] ?? ''}')) row,
    ];
    _holdReadingPosition();
    setState(() {
      if (fresh.isNotEmpty) _messages = [...fresh, ..._messages];
      _recomputeAwayChanges();
      _historyWindowActive = true;
      _historyHasMore = hasMore;
      _filteredSource = null;
    });
  }

  String _firstHistoryCursorId() {
    for (final m in _messages) {
      if (m['localLive'] == true) continue;
      final id = '${m['id'] ?? ''}';
      if (id.isNotEmpty) return id;
    }
    return '';
  }

  Future<void> _loadOlderHistory() async {
    if (_historyLoadingOlder || _loading || !_loadedOnce || !_historyHasMore) {
      return;
    }
    if (MozePrivacyExclusions.shared.isRevokedThread(_threadId)) return;
    final thread = _threadId;
    final cursor = _firstHistoryCursorId();
    if (thread == null || thread.isEmpty || cursor.isEmpty) return;
    _historyLoadingOlder = true;
    try {
      final page = await _loadChatHistoryPage(before: cursor);
      if (!mounted || _threadId != thread || page == null) return;
      _prependHistory(page.messages, hasMore: page.hasMore);
    } catch (e, st) {
          // Quiet on transient older-page failures; next upward scroll retries.
          mozeLog.warn('chat_page', 'caught exception in chat_page._prependHistory', e, st);
        } finally {
      _historyLoadingOlder = false;
    }
  }

  List<Map<String, Object?>> _mergePreservingOlderRows(
      List<Map<String, Object?>> current, List<Map<String, Object?>> snapshotRows) {
    if (current.isEmpty || snapshotRows.isEmpty) return snapshotRows;
    final snapIds = <String>{
      for (final r in snapshotRows)
        if ('${r['id'] ?? ''}'.isNotEmpty) '${r['id']}'
    };
    final cut = current.indexWhere((r) {
      final id = '${r['id'] ?? ''}';
      return id.isNotEmpty && snapIds.contains(id);
    });
    if (cut <= 0) return snapshotRows;
    final olderKept = <Map<String, Object?>>[];
    for (var i = 0; i < cut; i++) {
      final id = '${current[i]['id'] ?? ''}';
      if (id.isNotEmpty && !snapIds.contains(id)) olderKept.add(current[i]);
    }
    if (olderKept.isEmpty) return snapshotRows;
    return <Map<String, Object?>>[...olderKept, ...snapshotRows];
  }

  bool _isUnsupportedHistoryError(Object error) {
    if (error is MissingPluginException) return true;
    if (error is PlatformException) {
      final code = error.code.toLowerCase();
      return code == 'missingplugin' ||
          code == 'not_implemented' ||
          code == 'unimplemented' ||
          code == 'not_supported' ||
          code == 'unsupported';
    }
    return false;
  }

  Future<MozeHistoryPage?> _loadChatHistoryPage({
    String? before,
    String? around,
  }) async {
    final args = <String, Object?>{
      ..._ids,
      'limit': 120,
      if (before != null) 'before': before,
      if (around != null) 'around': around,
    };
    Object? raw;
    try {
      raw = await _native
          .invokeMethod<Object?>('loadChatMessages', args)
          .timeout(const Duration(seconds: 12));
    } catch (error) {
      if (!_isUnsupportedHistoryError(error)) rethrow;
      try {
        raw = await _native
            .invokeMapMethod<String, Object?>('getChatSnapshot', args)
            .timeout(const Duration(seconds: 12));
      } on MissingPluginException {
        return null;
      }
    }
    if (raw == null) return null;
    if (raw is! Map) throw const FormatException('malformed_history');
    final error = raw['error'];
    if (error != null) {
      final code = '${raw['errorCode'] ?? ''}'.isNotEmpty
          ? '${raw['errorCode']}'
          : '$error';
      throw PlatformException(code: code, message: '$error');
    }
    final rows = raw['messages'];
    if (rows is! List) throw const FormatException('malformed_history');
    final messages = _maps(rows);
    return MozeHistoryPage(
      messages: messages,
      hasMore: raw['hasMore'] == true,
      activeLeafId:
          raw['activeLeafId'] is String ? raw['activeLeafId'] as String : null,
    );
  }

  Future<void> _jumpToSearchMessage(String id, {bool highlight = true}) async {
    if (!mounted || id.isEmpty) return;
    if (_messages.any((m) => '${m['id'] ?? ''}' == id)) {
      _jumpToMessage(id, highlight: highlight);
      return;
    }
    await _locateAndJumpToMessage(id, highlight: highlight);
  }

  Future<void> _locateAndJumpToMessage(String id,
      {bool highlight = true}) async {
    if (!mounted) return;
    _cancelReadingRestore();
    final epoch = _draftEpoch;
    final thread = _threadId;
    if (thread == null || thread.isEmpty) return;
    final generation = ++_jumpLoadGeneration;
    setState(() => _jumpLoading = true);
    MozeSearchIssue? issue;
    var found = false;
    try {
      final around = await _loadChatHistoryPage(around: id);
      if (!mounted ||
          !_currentDraft(epoch) ||
          _threadId != thread ||
          generation != _jumpLoadGeneration) {
        return;
      }
      if (around == null) {
        issue = const MozeSearchIssue(MozeSearchIssueKind.hostUnsupported);
      } else if (around.messages.any((m) => '${m['id'] ?? ''}' == id)) {
        _applyHistoryWindow(around);
        found = true;
      } else {
        // Some hosts only paginate backwards from the oldest loaded message.
        var cursor =
            _messages.isNotEmpty ? '${_messages.first['id'] ?? ''}' : '';
        var hasMore = _historyHasMore || _messages.isNotEmpty;
        var pages = 0;
        while (!found && cursor.isNotEmpty && hasMore && pages < 40) {
          pages++;
          final older = await _loadChatHistoryPage(before: cursor);
          if (!mounted ||
              !_currentDraft(epoch) ||
              _threadId != thread ||
              generation != _jumpLoadGeneration) {
            return;
          }
          if (older == null) {
            issue = const MozeSearchIssue(MozeSearchIssueKind.hostUnsupported);
            break;
          }
          if (older.messages.isEmpty) {
            hasMore = false;
            break;
          }
          final known = {for (final m in _messages) '${m['id'] ?? ''}'};
          final fresh = older.messages
              .where((m) => !known.contains('${m['id'] ?? ''}'))
              .toList();
          if (fresh.isEmpty) {
            // An older host ignored the cursor and returned the same page.
            issue = const MozeSearchIssue(MozeSearchIssueKind.hostUnsupported);
            break;
          }
          if (older.messages.any((m) => '${m['id'] ?? ''}' == id)) {
            _prependHistory(older.messages, hasMore: older.hasMore);
            found = true;
            break;
          }
          _prependHistory(fresh, hasMore: older.hasMore);
          cursor = '${fresh.first['id'] ?? ''}';
          hasMore = older.hasMore;
        }
        if (!found && issue == null) {
          issue = const MozeSearchIssue(MozeSearchIssueKind.messageDeleted);
        }
      }
    } catch (error) {
      issue = mozeSearchIssueFromError(error);
    } finally {
      if (mounted &&
          _currentDraft(epoch) &&
          _threadId == thread &&
          generation == _jumpLoadGeneration) {
        setState(() => _jumpLoading = false);
      }
    }
    if (!mounted ||
        !_currentDraft(epoch) ||
        _threadId != thread ||
        generation != _jumpLoadGeneration) {
      return;
    }
    if (found) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (!mounted || !_currentDraft(epoch) || _threadId != thread) return;
        _jumpToMessage(id, highlight: highlight);
      });
      WidgetsBinding.instance.scheduleFrame();
    } else if (issue != null) {
      final chinese = Localizations.localeOf(context)
          .languageCode
          .toLowerCase()
          .startsWith('zh');
      _deliveryNotice(mozeSearchIssueText(issue, chinese: chinese));
    }
  }

  void _jumpToMessage(String id, {bool highlight = false}) {
    _selectScreen(_ChatScreen.chat);
    _cancelReadingRestore();
    if (highlight) _highlightMessage(id);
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

  bool _rowInActiveTurn(Map<String, Object?> row, {int? index, int? lastUserIndex}) {
    final turnActive = _sending || _busy || _turn.busy || (_liveTracker?.busy ?? false);
    if (!turnActive) return false;
    if (row['localLive'] == true) return true;
    final rowTurn = '${row['turnId'] ?? ''}';
    final activeTurn = _liveTracker?.activeTurnId ?? '';
    if (rowTurn.isNotEmpty) {
      if (activeTurn.isNotEmpty) return rowTurn == activeTurn;
      if (index != null && lastUserIndex != null && index > lastUserIndex) return true;
    }
    return false;
  }

  Widget _message(
    Map<String, Object?> item, {
    bool showHeader = true,
    bool isLatestAssistant = true,
    bool inFlightTurn = false,
  }) {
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
      final rawToolName = '${toolMap?['name'] ?? ''}';
      final rescueMap = toolMap?['rescue'] is Map
          ? Map<String, Object?>.from(toolMap!['rescue'] as Map)
          : null;
      final isRescue = rescueMap != null;
      final isStop =
          rawToolName.startsWith('stopped:') || item['stoppedBy'] != null;
      final rescueOver = rescueMap != null && rescueMap['over'] == true;
      final rescueWaiting =
          rescueMap != null && !rescueOver && rescueMap['settled'] != true;
      var summary =
          '${rawSummary ?? (text.isNotEmpty ? text : _text(context, 'Working', '工具正在运行'))}';
      // Protocol contract for phones: print the words after `notice: ` / `stopped:`.
      // A "didn't hear back" notice is a warning, never a green success check.
      if (isRescue && summary.startsWith('notice: ')) {
        summary = summary.substring('notice: '.length);
      } else if (isStop && rawToolName.startsWith('stopped:')) {
        final rest = rawToolName.substring('stopped:'.length).trim();
        summary = (item['stoppedBy'] != null || rest == 'You stopped this.')
            ? _text(context, 'You stopped this.', '你已停止本轮回复')
            : (rest.isEmpty || rest == 'Stopped'
                ? _text(context, 'Stopped', '本轮已停止')
                : rest);
      }
      final failed = item['toolError'] == true || toolMap?['ok'] == false;
      final displayFailed = failed || rescueOver;
      final running = !displayFailed && !isStop && toolMap?['partial'] == true;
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
            : () =>
                _showActivityDetail(summary, toolDetail, failed: displayFailed),
        child: ConstrainedBox(
          constraints: BoxConstraints(
              minHeight:
                  Theme.of(context).platform == TargetPlatform.macOS ? 34 : 48),
          child: Row(children: [
            AppIcon(
                displayFailed
                    ? Icons.error_outline
                    : isStop
                        ? Icons.stop_circle_outlined
                        : rescueWaiting
                            ? Icons.hourglass_top
                            : running
                                ? Icons.sync
                                : toolMap?['ok'] == true
                                    ? Icons.check_circle_outline
                                    : Icons.build_outlined,
                size: 17,
                color: displayFailed
                    ? scheme.error
                    : isStop
                        ? scheme.onSurfaceVariant
                        : rescueWaiting || running
                            ? scheme.primary
                            : scheme.onSurfaceVariant),
            const SizedBox(width: 8),
            Expanded(
                child: Text(summary.trim(),
                    maxLines: 2,
                    overflow: TextOverflow.ellipsis,
                    style: MozeStyle.metadata(context).copyWith(
                        color: displayFailed
                            ? scheme.error
                            : scheme.onSurfaceVariant))),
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
          stateScope: _iuiStateScope,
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
    final isStreaming = item['streaming'] == true || inFlightTurn;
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
        final padding = narrow ? 12.0 : 15.0;
        final deliveryStatus = _deliveryStatusForMessage(item);
        final dark = color.brightness == Brightness.dark;
        final bubbleColor = dark
            ? Color.alphaBlend(
                color.primary.withValues(alpha: .18),
                SurfaceLevel.card.colorOf(color),
              )
            : Color.alphaBlend(
                color.primary.withValues(alpha: .10),
                color.surfaceContainerLowest,
              );
        return Padding(
          padding: EdgeInsets.only(
            top: _immersiveMobileActive ? 8 : 10,
            bottom: _immersiveMobileActive ? 6 : 8,
          ),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.end,
            mainAxisSize: MainAxisSize.min,
            children: [
              Row(mainAxisAlignment: MainAxisAlignment.end, children: [
                if (displayedText.isNotEmpty && bounds.maxWidth >= 190)
                  Builder(
                      builder: (anchor) => IconButton(
                            tooltip: _text(context, 'Message actions', '消息操作'),
                            key: ValueKey('message-actions:$msgId'),
                            alignment: AlignmentDirectional.centerEnd,
                            padding: const EdgeInsetsDirectional.only(end: 6),
                            color: color.onSurfaceVariant.withValues(
                              alpha: _immersiveMobileActive
                                  ? (dark ? .18 : .14)
                                  : (dark ? .40 : .32),
                            ),
                            onPressed: () {
                              final box = anchor.findRenderObject();
                              if (box is RenderBox && box.attached) {
                                unawaited(_showMessageActions(
                                    item,
                                    box.localToGlobal(
                                        box.size.center(Offset.zero))));
                              }
                            },
                            icon: AppIcon(
                              Icons.more_horiz,
                              size: _immersiveMobileActive ? 14 : 15,
                            ),
                          )),
                Flexible(
                    child: ConstrainedBox(
                  constraints: BoxConstraints(
                      maxWidth: math.min(
                          bounds.maxWidth * (narrow ? .90 : .82), 560)),
                  child: DecoratedBox(
                    decoration: ShapeDecoration(
                      color: bubbleColor,
                      shape: const RoundedSuperellipseBorder(
                          borderRadius: BorderRadius.only(
                              topLeft: Radius.circular(AppCorner.xl),
                              topRight: Radius.circular(AppCorner.xl),
                              bottomLeft: Radius.circular(AppCorner.xl),
                              bottomRight: Radius.circular(6))),
                    ),
                    child: Padding(
                      padding: EdgeInsets.symmetric(
                          horizontal: padding, vertical: 10),
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          if (displayedText.isNotEmpty)
                            if (hasRichCard)
                              _intelligenceFence(displayedText, item,
                                  compact: true)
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
              if (deliveryStatus != null)
                Padding(
                  padding: const EdgeInsets.only(top: 3),
                  child: MozeMessageDeliveryStatus(
                    key: ValueKey('message-delivery-$msgId'),
                    status: deliveryStatus,
                  ),
                ),
            ],
          ),
        );
      });
    }
    final hasReasoning = _chatLayoutVisible('messages') &&
        item['_cloudFoldedTurn'] != true &&
        '${item['reasoning'] ?? ''}'.trim().isNotEmpty;
    // Keep native answers and lessons on the same reading surface. Tables and controls
    // keep their full width, even when adjacent to a lesson.
    final parsed = hasRichCard && displayedText.isNotEmpty
        ? parseIuiMessageBlocks(
            displayedText,
            isStreaming: isStreaming,
            defaultHtmlTitle: _text(context, 'Interactive page', '交互页面'),
          )
        : null;
    const inlineKinds = {'study-steps', 'answer'};
    final inlineReply = parsed != null &&
        parsed.any((s) =>
            s is IuiSpecSegment && inlineKinds.contains(s.spec['kind'])) &&
        parsed.every((s) =>
            s is IuiMarkdownSegment ||
            s is IuiStreamingSegment ||
            s is IuiSpecSegment && inlineKinds.contains(s.spec['kind']));
    final assistantBody = <Widget>[
      if (execution is Map && execution['instanceId'] is String)
        Padding(
          padding: const EdgeInsets.only(bottom: 4),
          child: Text(
            [
              if (execution['mode'] == 'local') _text(context, 'Local', '本机'),
              if (execution['mode'] == 'auto') _text(context, 'Auto', '自动'),
              if (execution['mode'] == 'pinned') _text(context, 'Pinned', '指定'),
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
      if (hasReasoning)
        _thinkingCloud(
          key: ValueKey('msg-thinking-cloud-$msgId'),
          reasoning: '${item['reasoning']}',
          running: isStreaming && displayedText.trim().isEmpty,
          idPrefix: 'reason-$msgId',
        ),
      if (displayedText.isNotEmpty)
        if (hasRichCard)
          _intelligenceFence(displayedText, item,
              isStreaming: isStreaming, parsed: parsed)
        else
          ChatMarkdown(
            data: displayedText,
            streaming: isStreaming,
            highlightExcerpt: _carryHighlightMessageId != null &&
                    _carryHighlightMessageId == '${item['id'] ?? ''}'
                ? _carryHighlightExcerpt
                : null,
            highlightStart: _carryHighlightMessageId != null &&
                    _carryHighlightMessageId == '${item['id'] ?? ''}'
                ? _carryHighlightStart
                : null,
            highlightTick: _carryHighlightTick,
            onCarryAsk: (selected, {rangeStart, rangeEnd, sourceText}) =>
                unawaited(_addCarryFromMessageExcerpt(item, selected,
                    rangeStart: rangeStart,
                    rangeEnd: rangeEnd,
                    sourceText: sourceText)),
            onScheduleAsk: (selected, {rangeStart, rangeEnd, sourceText}) =>
                unawaited(_scheduleSelectionAsTodo(item, selected,
                    rangeStart: rangeStart,
                    rangeEnd: rangeEnd,
                    sourceText: sourceText)),
          ),
      for (final attachment in attachments)
        Align(
            alignment: Alignment.centerLeft, child: attachmentTile(attachment)),
    ];
    final desktopReply = Theme.of(context).platform == TargetPlatform.macOS;
    final useReadingSurface = (_immersiveMobileActive || desktopReply) &&
        (!hasRichCard || inlineReply) &&
        (displayedText.isNotEmpty || attachments.isNotEmpty || hasReasoning);
    final Widget replyView;
    if (!useReadingSurface) {
      replyView = Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: assistantBody,
      );
    } else {
      final dark = color.brightness == Brightness.dark;
      final highContrast = MediaQuery.highContrastOf(context);
      final surfaceColor = (dark || highContrast)
          ? SurfaceLevel.card.colorOf(color)
          : color.surfaceContainerLowest;
      final surfaceSide = highContrast
          ? BorderSide(color: color.onSurface, width: 1.0)
          : dark
              ? BorderSide(
                  color: color.onSurface.withValues(alpha: 0.09),
                  width: 0.75,
                )
              : BorderSide.none;
      replyView = LayoutBuilder(
        builder: (context, bounds) {
          final compactWidth = bounds.maxWidth < 340;
          final wide = desktopReply && bounds.maxWidth >= 570;
          final cardPadH = compactWidth
              ? 12.0
              : wide
                  ? 22.0
                  : 18.0;
          final cardPadV = compactWidth
              ? 14.0
              : wide
                  ? 18.0
                  : 16.0;
          final heading = desktopReply &&
              !hasReasoning &&
              execution == null &&
              RegExp(r'^#{1,3}\s').hasMatch(displayedText.trimLeft());
          return SurfaceScope(
            level: SurfaceLevel.card,
            child: DecoratedBox(
              decoration: ShapeDecoration(
                color: surfaceColor,
                shape: RoundedSuperellipseBorder(
                  borderRadius: BorderRadius.circular(22),
                  side: surfaceSide,
                ),
              ),
              child: Padding(
                padding: EdgeInsets.fromLTRB(cardPadH,
                    heading ? cardPadV - 8 : cardPadV, cardPadH, cardPadV),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: assistantBody,
                ),
              ),
            ),
          );
        },
      );
    }
    final reply = SizedBox(
      width: double.infinity,
      child: Padding(
        padding: EdgeInsets.only(
          top: _immersiveMobileActive
              ? (showHeader ? 8 : 4)
              : (showHeader ? 12 : 6),
          bottom: _immersiveMobileActive && !isLatestAssistant ? 2 : 6,
        ),
        child:
            Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
          replyView,
          ..._buildActionDraftReceipts(item),
          if (!isStreaming && text.isNotEmpty)
            if (!_immersiveMobileActive || isLatestAssistant)
              _MacActionVisibility(
                  enabled: desktopReply &&
                      !isLatestAssistant &&
                      !isHumanized &&
                      !isStreamingHumanize &&
                      !_humanizingMessageIds.contains(msgId),
                  child: Padding(
                    padding: EdgeInsets.symmetric(
                        horizontal: useReadingSurface ? 4 : 0),
                    child: ChatMessageActionRow(
                      text: displayedText,
                      calmCompact: _immersiveMobileActive,
                      desktopIcons: desktopReply,
                      onReply: () => _quoteMessage(item),
                      onRetry: msgId.isEmpty
                          ? null
                          : () {
                              final prompt = _previousPrompt(item);
                              if (prompt == null) {
                                _notice(_text(
                                    context,
                                    'No text prompt for this reply.',
                                    '这条回复没有可重发的提问。'));
                              } else {
                                unawaited(_preparePrompt(prompt));
                              }
                            },
                      humanizing: isStreamingHumanize ||
                          (msgId.isNotEmpty &&
                              _humanizingMessageIds.contains(msgId)),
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
                      reverting: msgId.isNotEmpty &&
                          _revertingMessageIds.contains(msgId),
                      onRevert: isHumanized &&
                              msgId.isNotEmpty &&
                              (_threadId ?? '').isNotEmpty
                          ? () => unawaited(_revertHumanizeMessage(item))
                          : null,
                      onMore: (pos) =>
                          unawaited(_showMessageActions(item, pos)),
                    ),
                  ))
            else
              Align(
                alignment: AlignmentDirectional.centerStart,
                child: Builder(
                  builder: (anchor) => Semantics(
                    button: true,
                    label: _text(context, 'Message actions', '消息操作'),
                    child: Tooltip(
                      message: _text(context, 'Message actions', '消息操作'),
                      child: InkWell(
                        key: msgId.isNotEmpty
                            ? ValueKey('message-actions:$msgId')
                            : null,
                        customBorder: AppShape.full,
                        onTap: () {
                          final box = anchor.findRenderObject();
                          if (box is RenderBox && box.attached) {
                            unawaited(_showMessageActions(
                              item,
                              box.localToGlobal(box.size.center(Offset.zero)),
                            ));
                          }
                        },
                        child: ConstrainedBox(
                          constraints: const BoxConstraints(
                            minWidth: MozeStyle.touchTarget,
                            minHeight: 34,
                          ),
                          child: Padding(
                            padding: EdgeInsetsDirectional.fromSTEB(
                                useReadingSurface ? 8 : 0, 1, 10, 2),
                            child: Column(
                              mainAxisSize: MainAxisSize.min,
                              mainAxisAlignment: MainAxisAlignment.start,
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                Row(
                                  mainAxisSize: MainAxisSize.min,
                                  children: [
                                    AppIcon(
                                      Icons.more_horiz,
                                      size: 15,
                                      color: color.onSurfaceVariant.withValues(
                                        alpha:
                                            color.brightness == Brightness.dark
                                                ? 0.30
                                                : 0.24,
                                      ),
                                    ),
                                    if (isHumanized) ...[
                                      const SizedBox(width: 6),
                                      Text(
                                        showingOriginal
                                            ? _text(context, 'Original', '原文')
                                            : _text(
                                                context, 'Humanized', '已润色'),
                                        style: MozeStyle.metadata(context)
                                            .copyWith(
                                          color: color.onSurfaceVariant
                                              .withValues(alpha: 0.65),
                                        ),
                                      ),
                                    ],
                                  ],
                                ),
                              ],
                            ),
                          ),
                        ),
                      ),
                    ),
                  ),
                ),
              ),
          if (msgId.isNotEmpty)
            Builder(builder: (chipCtx) {
              final childBranches = _currentBranchTree()
                  .branchesAtMessage(_threadId ?? '', msgId);
              if (childBranches.isEmpty) return const SizedBox.shrink();
              return Padding(
                padding: const EdgeInsets.only(top: 6),
                child: MozeBranchIndicatorChip(
                  branches: childBranches,
                  onSelectBranch: (node) =>
                      unawaited(_switchThread(node.threadId)),
                  onCreateBranch: () => unawaited(_forkFromMessage(item)),
                ),
              );
            }),
        ]),
      ),
    );
    return desktopReply && !isLatestAssistant
        ? _MacReplyHover(child: reply)
        : reply;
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
    final rawTitle =
        '${card['title'] ?? (approval ? 'Approval needed' : 'A question for you')}';
    final isSkillCard = rawTitle.toLowerCase().contains('skill') ||
        '${card['requestType'] ?? ''}'.toLowerCase().contains('skill') ||
        '${card['tool'] ?? ''}' == 'stage_skill';
    final title =
        isSkillCard ? _localizeSkillCardTitle(context, rawTitle) : rawTitle;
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

  PopupMenuItem<String> _chatMenuEntry(
    BuildContext context,
    String value,
    IconData icon,
    String label, {
    bool selected = false,
  }) {
    final scheme = Theme.of(context).colorScheme;
    return PopupMenuItem<String>(
      value: value,
      child: Row(children: [
        SizedBox(
          width: 24,
          child: AppIcon(
            icon,
            size: 18,
            color: selected ? scheme.primary : scheme.onSurfaceVariant,
          ),
        ),
        const SizedBox(width: 10),
        Expanded(
          child: Text(
            label,
            maxLines: 2,
            overflow: TextOverflow.ellipsis,
            style: Theme.of(context).textTheme.bodyMedium,
          ),
        ),
        if (selected) ...[
          const SizedBox(width: 6),
          AppIcon(Icons.check, size: 18, color: scheme.primary),
        ],
      ]),
    );
  }

  Future<void> _showThreadPickerMenu(BuildContext anchor) async {
    final open = _threads.where((row) => row['archived'] != true).toList();
    final archivedCount =
        _threads.where((row) => row['archived'] == true).length;
    if (open.isEmpty && archivedCount == 0) return;
    final items = <PopupMenuEntry<String>>[
      for (final thread in open)
        _chatMenuEntry(
          context,
          'switch:${thread['threadId']}',
          Icons.forum_outlined,
          _localizeThreadTitle(context, thread['title']),
          selected: '${thread['threadId']}' == _threadId,
        ),
      if (archivedCount > 0) ...[
        const PopupMenuDivider(height: 9),
        _chatMenuEntry(
          context,
          '__archived__',
          Icons.archive_outlined,
          _text(
            context,
            'Archived conversations ($archivedCount)',
            '已归档会话（$archivedCount）',
          ),
        ),
      ],
    ];
    final value = await showMozeAnchoredMenu<String>(
      context: anchor,
      semanticLabel: _text(context, 'Conversations', '会话'),
      items: items,
    );
    if (!mounted || value == null) return;
    if (value == '__archived__') {
      unawaited(_showArchivedThreads());
    } else if (value.startsWith('switch:')) {
      unawaited(_switchThread(value.substring(7)));
    }
  }

  Future<void> _showChatToolsMenu(
    BuildContext anchor,
    Map<String, Object?>? current, {
    required bool compact,
    required bool collapsed,
  }) async {
    final entries = <PopupMenuEntry<String>>[];
    final primary = <PopupMenuEntry<String>>[];
    if (collapsed && _chatLayoutVisible('newThread')) {
      primary.add(_chatMenuEntry(
          context,
          'newThread',
          Icons.add_comment_outlined,
          _text(context, 'New conversation', '新建会话')));
    }
    if (_chatLayoutVisible('virtualScreens')) {
      primary.add(_chatMenuEntry(
          context,
          'virtualScreens',
          Icons.space_dashboard_outlined,
          _text(context, 'Virtual screens', '虚拟屏')));
    }
    if (compact && _chatLayoutVisible('threadActions')) {
      primary.add(_chatMenuEntry(
          context,
          'threadActions',
          Icons.edit_note_outlined,
          _text(context, 'Conversation actions', '会话操作')));
    }
    if (primary.isNotEmpty) {
      entries.addAll(primary);
      entries.add(const PopupMenuDivider(height: 9));
    }
    if (_chatLayoutVisible('board')) {
      entries.add(_chatMenuEntry(
          context,
          'board',
          Icons.dashboard_customize_outlined,
          _text(context, 'Open board', '打开画板')));
    }
    entries.add(_chatMenuEntry(context, 'remoteDesktop',
        Icons.desktop_mac_outlined, _text(context, 'Remote desktop', '远程桌面')));
    entries.add(_chatMenuEntry(
        context,
        'v070Assistant',
        Icons.auto_awesome_outlined,
        _text(context, 'Assistant planner', '助理安排与跟进')));
    if (_threadId != null && _threadId!.isNotEmpty) {
      final isPriv = MozePrivacyExclusions.shared.isPrivateThread(_threadId);
      entries.add(_chatMenuEntry(
        context,
        'statusQuery',
        Icons.query_stats_outlined,
        _text(context, 'How is that task going?', '问进展：刚才那件事怎么样了？'),
      ));
      if (widget.groupId.isEmpty && widget.botId.isNotEmpty) {
        entries.add(_chatMenuEntry(
          context,
          'newIncognitoThread',
          Icons.visibility_off_outlined,
          _text(context, 'New incognito conversation', '新建无痕私密会话（可选期限/仅本地）'),
        ));
        entries.add(_chatMenuEntry(
          context,
          'privateSession',
          isPriv ? Icons.lock_rounded : Icons.lock_open_outlined,
          isPriv
              ? _text(context, 'Unmark private conversation', '取消私密会话（仅新消息恢复检索）')
              : _text(context, 'Mark as private session', '设为私密会话（可选期限/仅本地）'),
          selected: isPriv,
        ));
      } else {
        entries.add(_chatMenuEntry(
          context,
          'privateSessionUnsupported',
          Icons.lock_outline,
          _text(context, 'Incognito unavailable in group chat', '群聊暂不支持无痕私密会话'),
        ));
      }
    }
    entries.add(const PopupMenuDivider(height: 9));
    entries.add(_chatMenuEntry(
      context,
      'activity',
      _showToolCalls ? Icons.check_circle_outline : Icons.build_outlined,
      _text(context, 'Show tools and notices', '显示工具与运行提示'),
      selected: _showToolCalls,
    ));
    entries.add(_chatMenuEntry(context, 'inspector', Icons.article_outlined,
        _text(context, 'Conversation activity', '会话活动')));
    entries.add(_chatMenuEntry(context, 'find', Icons.search,
        _text(context, 'Find in conversation', '在会话中查找')));
    entries.add(_chatMenuEntry(context, 'layout', Icons.tune,
        _text(context, 'Edit chat layout', '编辑聊天布局')));
    if (collapsed && _chatLayoutVisible('threads') && _threads.isNotEmpty) {
      entries.add(const PopupMenuDivider(height: 9));
      for (final thread in _threads.where((row) => row['archived'] != true)) {
        entries.add(_chatMenuEntry(
          context,
          'switch:${thread['threadId']}',
          Icons.forum_outlined,
          _localizeThreadTitle(context, thread['title']),
          selected: '${thread['threadId']}' == _threadId,
        ));
      }
      if (_threads.any((row) => row['archived'] == true)) {
        entries.add(_chatMenuEntry(
            context,
            '__archived__',
            Icons.archive_outlined,
            _text(context, 'Archived conversations', '已归档会话')));
      }
    }
    final value = await showMozeAnchoredMenu<String>(
      context: anchor,
      semanticLabel: _text(context, 'Chat tools', '聊天工具'),
      items: entries,
    );
    if (!mounted || value == null) return;
    switch (value) {
      case 'newThread':
        unawaited(_newThread());
      case 'virtualScreens':
        unawaited(_pickScreen());
      case 'threadActions':
        unawaited(_showThreadActions(current));
      case 'board':
        _selectScreen(_ChatScreen.board);
      case 'remoteDesktop':
        unawaited(_openRemoteDesktopFromChat());
      case 'activity':
        unawaited(_setShowToolCalls(!_showToolCalls));
      case 'inspector':
        _showActivityInspector();
      case 'find':
        _showFindInConversation();
      case 'statusQuery':
        unawaited(_showInChatStatusQuery());
      case 'newIncognitoThread':
        unawaited(() async {
          final opts = await _pickIncognitoOptions(
            title: _text(context, 'New incognito conversation', '新建无痕私密会话'),
            confirmLabel: _text(context, 'Create', '创建'),
          );
          if (opts != null && mounted) await _newThread(incognito: opts);
        }());
      case 'privateSessionUnsupported':
        _deliveryNotice(_text(
          context,
          'Group conversations do not support incognito mode yet.',
          '群聊暂不支持无痕私密会话。',
        ));
      case 'privateSession':
        unawaited(_toggleCurrentPrivateSession());
      case 'v070Assistant':
        unawaited(Navigator.of(context).push<void>(
          MozePageRoute(
            builder: (_) => MozeV070AssistantPage(
              workspaceScope: _activeWorkspaceScope,
            ),
          ),
        ));
      case 'layout':
        unawaited(_editChatLayout());
      case '__archived__':
        unawaited(_showArchivedThreads());
      default:
        if (value.startsWith('switch:')) {
          unawaited(_switchThread(value.substring(7)));
        }
    }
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
          'threads': Builder(
            builder: (anchor) => IconButton(
              key: const ValueKey('chat-toolbar-threads'),
              tooltip: _text(context, 'Conversations', '会话'),
              visualDensity: VisualDensity.compact,
              constraints: const BoxConstraints(minWidth: 36, minHeight: 38),
              padding: EdgeInsets.zero,
              icon: const AppIcon(Icons.forum_outlined),
              onPressed: () => unawaited(_showThreadPickerMenu(anchor)),
            ),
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
          'tools': Builder(
            builder: (anchor) => IconButton(
              key: const ValueKey('chat-toolbar-tools'),
              tooltip: _text(context, 'Chat tools', '聊天工具'),
              icon: const AppIcon(Icons.more_vert),
              onPressed: () => unawaited(_showChatToolsMenu(
                anchor,
                current,
                compact: compact,
                collapsed: collapsed,
              )),
            ),
          ),
        if (inChat)
          'branches': IconButton(
            key: const ValueKey('chat-toolbar-branches'),
            tooltip: _text(context, 'Branches', '支线树'),
            visualDensity: VisualDensity.compact,
            constraints: const BoxConstraints(minWidth: 36, minHeight: 38),
            padding: EdgeInsets.zero,
            onPressed: _openBranchTreeSheet,
            icon: const AppIcon(Icons.alt_route_rounded),
          ),
        if (inChat)
          'handoff': MozeHandoffTriggerChip(
            controller: MozeContinuationController.shared,
            workspaceScope: _activeWorkspaceScope,
            deviceId: _activeDeviceId,
            onOpenSheet: () => unawaited(_openContinuationHandoffSheet()),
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
    await Navigator.of(context).push<void>(MozePageRoute(
      builder: (_) => const MozeLayoutEditorPage(
        pageId: 'chat',
        lockedIds: {'composerField', 'sendAction'},
      ),
    ));
    if (mounted) setState(() {});
  }

  void _setComposer(VoidCallback body) {
    if (!mounted) return;
    setState(body);
    _syncComposerCollapseAfterMutation();
  }

  // ── 0.6.0 F1–F6, UI 1–10 integration helpers ──────────────────────────────

  String get _activeWorkspaceScope =>
      widget.resumeScope ?? _resolvedWorkspaceScope ?? 'local';

  String get _activeDeviceId => _activeWorkspaceScope.startsWith('mac:')
      ? _activeWorkspaceScope.substring(4)
      : 'local';

  void _onV060StoreChanged() {
    // UI 05: Auto-turn off folder attach flag when the last item is unchecked.
    if (_attachContextFolder) {
      final active =
          MozeContextFolderStore.shared.activeFolderFor(_activeWorkspaceScope);
      if (active != null &&
          active.items.isNotEmpty &&
          active.items.every((i) => !i.selected)) {
        _attachContextFolder = false;
      }
    }
    _syncComposerCollapseAfterMutation();
    if (mounted) setState(() {});
  }

  MozeBranchTree _currentBranchTree() {
    final previews = <String, String>{};
    for (final m in _messages) {
      final id = '${m['id'] ?? ''}';
      final txt = '${m['text'] ?? ''}'.trim();
      if (id.isNotEmpty && txt.isNotEmpty) {
        previews[id] = mozeSummarizeKeptExcerpt(txt, maxChars: 80);
      }
    }
    return MozeBranchTree.build(_threads, messagePreviews: previews);
  }

  MozeSourceRef _messageSourceRef(Map<String, Object?> item) {
    final text = '${item['text'] ?? ''}';
    final msgId = '${item['id'] ?? ''}';
    final created = item['createdAt'] is num
        ? (item['createdAt'] as num).toInt()
        : DateTime.now().millisecondsSinceEpoch;
    return MozeSourceRef(
      workspace: _activeWorkspaceScope,
      deviceId: _activeDeviceId,
      botId: widget.botId.isEmpty ? null : widget.botId,
      groupId: widget.groupId.isEmpty ? null : widget.groupId,
      threadId: _threadId,
      messageId: msgId.isEmpty ? null : msgId,
      contentDigest: mozeSha256Hex(text),
      displayTitle: _title,
      createdAtMs: created,
    );
  }

  List<Widget> _buildV060TopBanners(BuildContext context) {
    final out = <Widget>[];
    final staged = MozeCompareStagingController.shared.first;
    if (staged != null) {
      out.add(MozeCompareStagingBar(
        staged: staged,
        onClear: MozeCompareStagingController.shared.clear,
        onJumpToStaged: () {
          if (staged.threadId.isNotEmpty && staged.threadId != _threadId) {
            unawaited(_switchThread(staged.threadId).then((_) {
              if (mounted && staged.messageId.isNotEmpty) {
                _jumpToMessage(staged.messageId, highlight: true);
              }
            }));
          } else if (staged.messageId.isNotEmpty) {
            _jumpToMessage(staged.messageId, highlight: true);
          }
        },
      ));
    }
    final activeRemId = MozeFollowUpReminderStore.shared.activeReturnReminderId;
    final activeRem = activeRemId == null
        ? null
        : MozeFollowUpReminderStore.shared.byId(activeRemId);
    if (activeRem != null) {
      out.add(MozeReminderArrivalBadge(
        reminder: activeRem,
        onComplete: () => unawaited(
            MozeFollowUpReminderStore.shared.complete(activeRem.reminderId)),
        onSnoozeOneHour: () => unawaited(MozeFollowUpReminderStore.shared
            .snooze(activeRem.reminderId, const Duration(hours: 1))),
        onDismiss: MozeFollowUpReminderStore.shared.clearArrived,
      ));
    }
    final pendingIncoming =
        MozeContinuationController.shared.incomingPending.firstOrNull;
    if (pendingIncoming != null &&
        pendingIncoming.workspaceScope == _activeWorkspaceScope) {
      out.add(MozeIncomingHandoffBanner(
        item: pendingIncoming,
        workspaceScope: _activeWorkspaceScope,
        controller: MozeContinuationController.shared,
        isComposing: mozeIsComposing(_composer.value),
        onAccepted: (accepted) {
          final targetThread = accepted.location['threadId'] as String?;
          final targetMsg = accepted.location['messageId'] as String?;
          if (targetThread != null &&
              targetThread.isNotEmpty &&
              targetThread != _threadId) {
            unawaited(_switchThread(targetThread).then((_) {
              if (mounted && targetMsg != null && targetMsg.isNotEmpty) {
                _jumpToMessage(targetMsg, highlight: true);
              }
            }));
          } else if (targetMsg != null && targetMsg.isNotEmpty) {
            _jumpToMessage(targetMsg, highlight: true);
          }
          if (accepted.draftText != null && accepted.draftText!.isNotEmpty) {
            final key =
                '$_activeWorkspaceScope:${targetThread ?? accepted.handoffId}';
            final indDraft =
                MozeContinuationController.shared.independentDraftFor(key);
            if (indDraft != null && _composer.text.trim().isEmpty) {
              _replaceDraftText(indDraft);
            } else {
              _notice(_text(
                context,
                'Received handoff draft saved separately; current draft was kept.',
                '已接收对方草稿（单独保存，未覆盖你正在输入的内容）。',
              ));
            }
          }
        },
      ));
    }
    if (_returnToDocId != null) {
      final pNum = _returnToDocParagraph ?? 1;
      out.add(Material(
        color: Theme.of(context)
            .colorScheme
            .surfaceContainerHighest
            .withValues(alpha: 0.6),
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 6),
          child: Row(
            children: [
              const Icon(Icons.north_west_rounded, size: 16),
              const SizedBox(width: 8),
              Expanded(
                child: Text(
                  _text(context, 'From doc · para $pNum', '回到第 $pNum 段文稿'),
                  style: Theme.of(context).textTheme.bodySmall,
                ),
              ),
              TextButton(
                onPressed: () {
                  setState(() {
                    _activeDocId = _returnToDocId;
                    _returnToDocId = null;
                  });
                  _selectScreen(_ChatScreen.doc);
                },
                child: Text(_text(context, 'Back to doc', '回到文稿')),
              ),
            ],
          ),
        ),
      ));
    }
    return out;
  }

  List<Widget> _buildV060ComposerTopBar(BuildContext context) {
    final scope = _activeWorkspaceScope;
    return [
      Align(
        heightFactor: 1,
        alignment: Alignment.bottomCenter,
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: kMozeMacReadingMaxWidth),
          child: MozeV070NowIsland(
            workspaceScope: scope,
            margin: Theme.of(context).platform == TargetPlatform.macOS
                ? const EdgeInsets.fromLTRB(14, 4, 14, 0)
                : const EdgeInsets.fromLTRB(12, 4, 12, 4),
          ),
        ),
      ),
    ];
  }

  String? _resolveValidatedFolderContextText() {
    if (!_attachContextFolder) return '';
    final scope = _activeWorkspaceScope;
    final folder = MozeContextFolderStore.shared.activeFolderFor(scope);
    if (folder == null) return '';
    final anySelected = folder.items.any((i) => i.selected);
    if (!anySelected) return '';
    final preview = MozeContextFolderStore.shared.buildSendPreview(
      workspace: scope,
      folderId: folder.id,
      recipientAssistant: _title,
      recipientModelOrUnknown: _modelId,
    );
    if (!preview.hasSendable) {
      if (preview.blockedItems.isNotEmpty) {
        _deliveryNotice(_text(
          context,
          'Some checked folder items are outdated or revoked. Review them before sending.',
          '资料夹中有失效或已变更的勾选项，请检查或取消勾选后再发送（草稿已保留）。',
        ));
      } else if (preview.overLimit) {
        _deliveryNotice(_text(
          context,
          'Selected folder context exceeds limit; nothing was truncated.',
          '所选参考材料超出单次发送上限，未自动截断；请缩减勾选后再发送。',
        ));
      }
      return null;
    }
    return MozeContextFolderStore.shared.buildOutboundContextText(preview);
  }

  Widget _buildDocToolPane() {
    final scope = _activeWorkspaceScope;
    final store = MozeEditableDocStore.shared;
    final docs = store.docsFor(scope);
    final docId = _activeDocId ?? (docs.isNotEmpty ? docs.first.id : null);
    if (docId == null) {
      return Center(
        child: MozeFeedback(
          title: _text(context, 'No editable documents yet', '还没有可编辑文稿'),
          message: _text(
            context,
            'Create a blank document or choose “Turn into doc” on any reply.',
            '可新建空白文稿，或在任意回复上点击“转为文稿”。',
          ),
          actionLabel: _text(context, 'New blank doc', '新建空稿'),
          onAction: () => unawaited(_createBlankDoc()),
        ),
      );
    }
    return MozeEditableDocView(
      store: store,
      workspaceScope: scope,
      docId: docId,
      highlightVersionId: _activeDocVersionId,
      onClose: () => _selectScreen(_ChatScreen.chat),
      onCreateBlankDoc: () => unawaited(_createBlankDoc()),
      onOpenDoc: (nextDocId) => setState(() {
        _activeDocId = nextDocId;
        _activeDocVersionId = null;
      }),
      onContinueOnDevice: (doc) {
        setState(() => _activeDocId = doc.id);
        unawaited(_openContinuationHandoffSheet());
      },
      onRemindDocVersion: (doc, version) =>
          unawaited(_openSetReminderForDoc(doc, version)),
      onJumpToSourceWithPara: (src, paraNum) {
        setState(() {
          _returnToDocId = docId;
          _returnToDocParagraph = paraNum;
        });
        _selectScreen(_ChatScreen.chat);
        if (src.threadId != null &&
            src.threadId!.isNotEmpty &&
            src.threadId != _threadId) {
          unawaited(_switchThread(src.threadId!).then((_) {
            if (mounted && src.messageId != null && src.messageId!.isNotEmpty) {
              _jumpToMessage(src.messageId!, highlight: true);
            }
          }));
        } else if (src.messageId != null && src.messageId!.isNotEmpty) {
          _jumpToMessage(src.messageId!, highlight: true);
        }
      },
      onRestoreSuccessBanner: () => _notice(_text(
          context, 'Restored paragraph into new version', '已将旧版段落恢复为新版本')),
    );
  }

  Future<void> _forkFromMessage(Map<String, Object?> item) async {
    final msgId = '${item['id'] ?? ''}'.trim();
    final threadId = _threadId ?? '';
    if (msgId.isEmpty || threadId.isEmpty) return;
    final text = '${item['text'] ?? ''}'.trim();
    final suggested = mozeSummarizeKeptExcerpt(text, maxChars: 24);
    await showModalBottomSheet<bool>(
      context: context,
      isScrollControlled: true,
      showDragHandle: true,
      builder: (_) => MozeForkConfirmSheet(
        keptExcerpt: text,
        suggestedTitle:
            suggested.isEmpty ? _text(context, 'Branch', '新支线') : suggested,
        onConfirm: (title) async {
          final intentKey = '$threadId:$msgId';
          final clientReqId = _pendingForkClientIds.putIfAbsent(
            intentKey,
            () => mozeNewForkClientRequestId(threadId, msgId, ++_forkClientSeq),
          );
          try {
            final res = await _native
                .invokeMapMethod<String, Object?>('chatThreadAction',
                    buildForkThreadAction(
                      botId: widget.botId,
                      groupId: widget.groupId,
                      threadId: threadId,
                      messageId: msgId,
                      branchLeafId: msgId,
                      title: title.isEmpty ? 'Branch' : title,
                      clientRequestId: clientReqId,
                    ));
            _pendingForkClientIds.remove(intentKey);
            final newThreadId = res?['threadId'] as String?;
            if (newThreadId != null && newThreadId.isNotEmpty) {
              await _load(silent: true);
              await _switchThread(newThreadId);
            }
          } on PlatformException catch (e) {
            if (!mounted) rethrow;
            final msg = switch (e.code) {
              'fork_message_unsupported' => _text(
                  context,
                  'This host only supports older full-thread fork; cannot silently fork at message.',
                  '当前连接的端版本不支持按指定消息分叉，无法静默改成整段分叉。',
                ),
              'message_not_settled' => _text(
                  context,
                  'Wait until this message or tool run finishes before branching.',
                  '当前消息或工具调用仍在运行中，请等结果稳定后再分支。',
                ),
              'message_not_found_in_branch' => _text(
                  context,
                  'That message is not part of this branch anymore.',
                  '所选消息已不在此分支中。',
                ),
              _ => e.message ?? _text(context, 'Could not branch', '创建支线失败'),
            };
            throw StateError(msg);
          }
        },
      ),
    );
  }

  Future<void> _openBranchTreeSheet() async {
    final tree = _currentBranchTree();
    final visibleIds = _messages
        .map((m) => '${m['id'] ?? ''}')
        .where((s) => s.isNotEmpty)
        .toSet();
    await showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      showDragHandle: true,
      builder: (sheetCtx) => SizedBox(
        height: MediaQuery.sizeOf(sheetCtx).height * 0.72,
        child: MozeBranchTreeSheet(
          tree: tree,
          currentThreadId: _threadId ?? '',
          visibleMessageIds: visibleIds,
          recentThreadIds: _recentBranchThreadIds,
          onSelectThread: (node) {
            Navigator.of(sheetCtx).pop();
            unawaited(_switchThread(node.threadId));
          },
          onJumpToOrigin: (node) {
            Navigator.of(sheetCtx).pop();
            final targetThread = node.originThreadId ?? node.threadId;
            if (targetThread != _threadId) {
              unawaited(_switchThread(targetThread).then((_) {
                if (mounted && node.originMessageId != null) {
                  _jumpToMessage(node.originMessageId!, highlight: true);
                }
              }));
            } else if (node.originMessageId != null) {
              _jumpToMessage(node.originMessageId!, highlight: true);
            }
          },
          onRenameThread: (node, nextTitle) => _performThreadAction(
            'rename',
            threadId: node.threadId,
            title: nextTitle,
          ),
          onDeleteThread: (node) => _performThreadAction(
            'delete',
            threadId: node.threadId,
          ),
        ),
      ),
    );
  }

  void _stageOrCompareMessage(Map<String, Object?> item) {
    final msgId = '${item['id'] ?? ''}'.trim();
    final text = '${item['text'] ?? ''}';
    final candidate = MozeCompareCandidate(
      id: msgId.isEmpty ? '${text.hashCode}' : msgId,
      workspace: _activeWorkspaceScope,
      botId: widget.botId.isEmpty ? null : widget.botId,
      groupId: widget.groupId.isEmpty ? null : widget.groupId,
      threadId: _threadId ?? '',
      messageId: msgId,
      threadTitle: _title,
      assistantName: '${item['senderLabel'] ?? _title}',
      modelName: _modelId,
      timestampMs: item['createdAt'] is num
          ? (item['createdAt'] as num).toInt()
          : DateTime.now().millisecondsSinceEpoch,
      text: text,
    );
    final staging = MozeCompareStagingController.shared;
    if (!staging.hasFirst) {
      staging.stageFirst(candidate);
      return;
    }
    final first = staging.first!;
    if (first.workspace != candidate.workspace) {
      _notice(_text(
        context,
        'Cannot compare replies across different workspaces; re-staged this reply.',
        '不能跨工作区直接对照，已重新暂存当前回复。',
      ));
      staging.stageFirst(candidate);
      return;
    }
    staging.clear();
    setState(() {
      _compareSession = MozeCompareSessionState(left: first, right: candidate);
    });
    _selectScreen(_ChatScreen.compare);
  }

  Future<void> _saveMessageToContextFolder(Map<String, Object?> item) async {
    final scope = _activeWorkspaceScope;
    await MozeContextFolderStore.shared.ensureLoaded(scope);
    if (!mounted) return;
    var folder = MozeContextFolderStore.shared.activeFolderFor(scope);
    folder ??= MozeContextFolderStore.shared
        .createFolder(scope, _text(context, 'Selected materials', '资料夹'));
    final text = '${item['text'] ?? ''}';
    final res = MozeContextFolderStore.shared.addItem(
      workspace: scope,
      folderId: folder.id,
      kind: MozeContextItemKind.excerpt,
      title: mozeSummarizeKeptExcerpt(text, maxChars: 40),
      content: text,
      source: _messageSourceRef(item),
    );
    setState(() => _attachContextFolder = true);
    if (!mounted) return;
    ScaffoldMessenger.of(context)
      ..removeCurrentSnackBar()
      ..showSnackBar(SnackBar(
        content: Text(res.duplicate
            ? _text(context, 'Already in ${folder.name}', '已在「${folder.name}」里')
            : _text(context, 'Saved to ${folder.name}', '已收进「${folder.name}」')),
        action: res.duplicate
            ? null
            : SnackBarAction(
                label: _text(context, 'Undo', '撤销'),
                onPressed: () {
                  MozeContextFolderStore.shared.removeItem(
                    scope,
                    res.folder.id,
                    res.item.id,
                  );
                },
              ),
      ));
  }

  Future<void> _openContextFolderSheet() async {
    final scope = _activeWorkspaceScope;
    await MozeContextFolderStore.shared.ensureLoaded(scope);
    if (!mounted) return;
    await showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      showDragHandle: true,
      builder: (sheetCtx) => SizedBox(
        height: MediaQuery.sizeOf(sheetCtx).height * 0.75,
        child: MozeContextFolderSheet(
          store: MozeContextFolderStore.shared,
          workspaceScope: scope,
          assistantName: _title,
          modelName: _modelId,
          onConfirmSend: (preview) async {
            if (mounted && preview.hasSendable) {
              setState(() => _attachContextFolder = true);
            }
          },
        ),
      ),
    );
  }

  Future<void> _turnMessageIntoDoc(Map<String, Object?> item) async {
    final scope = _activeWorkspaceScope;
    await MozeEditableDocStore.shared.loadWorkspace(scope);
    final text = '${item['text'] ?? ''}';
    final src = _messageSourceRef(item);
    final doc = MozeEditableDocStore.shared.createFromSegments(
      workspace: scope,
      title: _title,
      segments: [(text: text, source: src)],
      origin: src,
    );
    await MozeEditableDocStore.shared.persistWorkspace(scope, docId: doc.id);
    if (!mounted) return;
    setState(() {
      _activeDocId = doc.id;
      _activeDocVersionId = null;
    });
    _selectScreen(_ChatScreen.doc);
  }

  Future<void> _createBlankDoc() async {
    final scope = _activeWorkspaceScope;
    final defaultTitle = _text(context, 'Untitled draft', '未命名文稿');
    await MozeEditableDocStore.shared.loadWorkspace(scope);
    final doc = MozeEditableDocStore.shared.createFromSegments(
      workspace: scope,
      title: defaultTitle,
      segments: const [(text: '', source: null)],
    );
    await MozeEditableDocStore.shared.persistWorkspace(scope, docId: doc.id);
    if (!mounted) return;
    setState(() {
      _activeDocId = doc.id;
      _activeDocVersionId = null;
    });
    _selectScreen(_ChatScreen.doc);
  }

  Future<void> _openSetReminderForDoc(
    MozeEditableDoc doc,
    MozeDocVersion? version,
  ) async {
    await MozeFollowUpReminderStore.shared.ensureLoaded();
    if (!mounted) return;
    final src = MozeSourceRef(
      workspace: _activeWorkspaceScope,
      deviceId: _activeDeviceId,
      docId: doc.id,
      docVersionId: version?.versionId,
      displayTitle: doc.title,
      createdAtMs: doc.updatedAtMs,
    );
    await showModalBottomSheet<MozeFollowUpReminder>(
      context: context,
      isScrollControlled: true,
      showDragHandle: true,
      builder: (_) => MozeSetReminderSheet(
        store: MozeFollowUpReminderStore.shared,
        workspace: _activeWorkspaceScope,
        deviceId: _activeDeviceId,
        targetKind: MozeReminderTargetKind.docVersion,
        source: src,
        defaultTitle:
            version == null ? doc.title : '${doc.title} (${version.label})',
      ),
    );
  }

  Future<void> _openContinuationHandoffSheet() async {
    final scope = _activeWorkspaceScope;
    var deviceId = _activeDeviceId;
    var deviceLabel = 'Mac';
    var hasSharedAccess = false;
    final availableDevices =
        <({String id, String label, bool hasSharedAccess})>[];
    try {
      if (defaultTargetPlatform == TargetPlatform.macOS) {
        final phoneState = await _native
            .invokeMapMethod<String, Object?>('getPhoneAccessState');
        final phones = (phoneState?['pairedPhones'] as List?)
                ?.whereType<Map>()
                .where((p) => p['pending'] != true)
                .toList() ??
            const [];
        for (final p in phones) {
          availableDevices.add((
            id: '${p['id'] ?? ''}',
            label: '${p['label'] ?? 'Phone'}',
            hasSharedAccess: p['continuationHandoffAccess'] == true,
          ));
        }
        if (availableDevices.isNotEmpty) {
          deviceId = availableDevices.first.id;
          deviceLabel = availableDevices.first.label;
          hasSharedAccess = availableDevices.first.hasSharedAccess;
        }
      } else {
        final computers =
            (await _native.invokeListMethod<Object?>('getComputerConnections'))
                    ?.whereType<Map>()
                    .toList() ??
                const [];
        for (final c in computers) {
          final cid = '${c['id'] ?? ''}';
          if (cid.isEmpty) continue;
          final allow = c['continuationHandoffAccess'] == true;
          availableDevices.add((
            id: cid,
            label: '${c['label'] ?? c['serverName'] ?? 'Mac'}',
            hasSharedAccess: allow,
          ));
        }
        if (availableDevices.isNotEmpty) {
          final currentMac = availableDevices.firstWhere(
            (c) => c.id == deviceId,
            orElse: () => availableDevices.first,
          );
          deviceId = currentMac.id;
          deviceLabel = currentMac.label;
          hasSharedAccess = currentMac.hasSharedAccess;
        }
      }
    } catch (e, st) {
          mozeLog.warn('chat_page', 'caught exception in chat_page.firstWhere', e, st);
        }
    if (hasSharedAccess) {
      unawaited(MozeContinuationController.shared.refreshInbox(
        workspaceScope: scope,
        deviceId: deviceId,
      ));
    }
    if (!mounted) return;
    final activeDoc = _activeDocId == null
        ? null
        : MozeEditableDocStore.shared.docById(scope, _activeDocId!);
    final validDocCopy = activeDoc == null
        ? null
        : <String, Object?>{
            'docId': activeDoc.id,
            'title': activeDoc.title.trim().isEmpty
                ? 'Document'
                : activeDoc.title.trim(),
            'markdown': activeDoc.paragraphs.map((p) => p.text).join('\n\n'),
            if (activeDoc.versions.isNotEmpty)
              'versionLabel': activeDoc.versions.last.label,
          };
    final validAttachments = <Map<String, Object?>>[];
    for (final raw in _pendingAttachments) {
      final id = '${raw['id'] ?? raw['attachmentId'] ?? ''}'.trim();
      final name = '${raw['name'] ?? raw['fileName'] ?? ''}'.trim();
      final sizeRaw = raw['size'] ?? raw['bytes'];
      final size = sizeRaw is num ? sizeRaw.toInt() : -1;
      final sha = raw['sha256'];
      if (id.isEmpty || name.isEmpty || size < 0) continue;
      validAttachments.add({
        'id': id,
        'name': name,
        'size': size,
        if (sha is String && sha.length == 64) 'sha256': sha,
      });
    }
    final safeCursor = _composer.selection.isValid
        ? _composer.selection.baseOffset.clamp(0, 1000000)
        : 0;
    await showModalBottomSheet<bool>(
      context: context,
      isScrollControlled: true,
      showDragHandle: true,
      builder: (_) => MozeContinueOnDeviceSheet(
        controller: MozeContinuationController.shared,
        deviceId: deviceId,
        deviceLabel: deviceLabel,
        workspaceScope: scope,
        hasSharedWorkspaceAccess: hasSharedAccess,
        availableDevices: availableDevices,
        location: {
          'kind': activeDoc != null ? 'doc' : 'chat',
          if (widget.botId.isNotEmpty) 'botId': widget.botId,
          if (widget.groupId.isNotEmpty) 'groupId': widget.groupId,
          if (_threadId != null && _threadId!.isNotEmpty) 'threadId': _threadId,
          if (_readingAnchorOut != null && _readingAnchorOut!.isNotEmpty)
            'messageId': _readingAnchorOut,
          if (activeDoc != null) 'docId': activeDoc.id,
          'cursorOffset': safeCursor,
          'title': _title.trim().isEmpty ? 'Chat' : _title.trim(),
        },
        draftText: _composer.text.trim(),
        docCopy: validDocCopy,
        attachments: validAttachments.isEmpty ? null : validAttachments,
      ),
    );
  }

  Future<void> _openSetReminderForMessage(Map<String, Object?> item) async {
    await MozeFollowUpReminderStore.shared.ensureLoaded();
    if (!mounted) return;
    final text = '${item['text'] ?? ''}';
    await showModalBottomSheet<MozeFollowUpReminder>(
      context: context,
      isScrollControlled: true,
      showDragHandle: true,
      builder: (_) => MozeSetReminderSheet(
        store: MozeFollowUpReminderStore.shared,
        workspace: _activeWorkspaceScope,
        deviceId: _activeDeviceId,
        targetKind: MozeReminderTargetKind.message,
        source: _messageSourceRef(item),
        defaultTitle: mozeSummarizeKeptExcerpt(text, maxChars: 48),
      ),
    );
  }

  void _reconcileFollowUpReminders() {
    final threadId = _threadId;
    if (threadId == null || threadId.isEmpty) return;
    unawaited(MozeFollowUpReminderStore.shared.reconcileReplies(
      workspace: _activeWorkspaceScope,
      threadId: threadId,
      settledThreadMessages: _messages,
    ));
    unawaited(_syncV070FollowUpEvidence());
  }

  /// Feeds settled chat messages into the v070 follow-up evaluator. Assistant
  /// replies are recorded as chat evidence and can never satisfy an external
  /// confirmation condition; legacy `cancelIfReplied` remains explicit only
  /// on old records. Repeated snapshots with the same tail do no work.
  Future<void> _syncV070FollowUpEvidence() async {
    final threadId = _threadId;
    if (threadId == null || threadId.isEmpty) return;
    final workspace = _activeWorkspaceScope;
    final last = _messages.isEmpty ? null : _messages.last;
    final signature =
        '$workspace|$threadId|${_messages.length}|${last?['id'] ?? ''}|${last?['text']?.hashCode ?? 0}';
    if (signature == _v070EvidenceSignature) return;
    final store = MozeAssistant700Store.shared;
    final loaded = await store.ensureLoaded(workspace);
    if (!loaded ||
        !mounted ||
        _activeWorkspaceScope != workspace ||
        _threadId != threadId) {
      return;
    }
    final openCases = store
        .casesFor(workspace)
        .where((c) =>
            (c.sourceThreadId == threadId ||
                c.counterpartThreadId == threadId) &&
            c.status != MozeFollowUpStatus.cancelled &&
            c.status != MozeFollowUpStatus.fulfilled)
        .toList(growable: false);
    if (openCases.isEmpty) {
      _v070EvidenceSignature = signature;
      return;
    }
    final events = <MozeEvidenceEvent>[];
    for (final message in _messages) {
      if (message['tool'] != null || message['card'] != null) continue;
      final id = '${message['id'] ?? ''}'.trim();
      final text = '${message['text'] ?? ''}'.trim();
      final atMs = message['createdAt'] is num
          ? (message['createdAt'] as num).toInt()
          : (message['at'] is num ? (message['at'] as num).toInt() : 0);
      if (id.isEmpty || text.isEmpty || atMs <= 0) continue;
      final role = '${message['role'] ?? ''}'.toLowerCase();
      events.add(MozeEvidenceEvent(
        id: id,
        kind: 'chat_message',
        atMs: atMs,
        workspace: workspace,
        threadId: threadId,
        senderName: '${message['senderName'] ?? ''}',
        fromAssistant: role == 'bot' || role == 'assistant',
        text: text,
        sourceId: id,
      ));
    }
    if (events.isNotEmpty) {
      for (final item in openCases) {
        try {
          await store.applyFollowUpEvidence(workspace, item.id, events);
        } catch (e, st) {
          // A save failure stays visible in the store and will be retried on // a later snapshot; chat rendering must not be interrupted.
          mozeLog.warn('chat_page', 'caught exception in chat_page.applyFollowUpEvidence', e, st);
        }
      }
    }
    _v070EvidenceSignature = signature;
  }
}
