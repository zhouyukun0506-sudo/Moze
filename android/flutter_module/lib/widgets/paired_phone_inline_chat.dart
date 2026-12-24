part of 'paired_phone_workspace.dart';

// Snapshot IDs rotate on every heartbeat and are not message revisions.
typedef _ReplyActivity = ({bool busy, int? stamp});
typedef _ReadingMark = ({String id, _ReplyActivity? latest});

/// Main-pane and detached phone chats share this editor. A room key includes
/// the issuing grant, so a re-pair can never inherit text, a selection or an
/// in-flight delivery. The Mac chat store is intentionally never opened here.
class _InlineChat extends StatefulWidget {
  const _InlineChat({
    required super.key,
    required this.controller,
    required this.room,
    required this.visit,
    this.onClose,
  });
  final MozeInlinePhoneController controller;
  final _PhoneRoom room;
  final int visit;
  final VoidCallback? onClose;

  @override
  State<_InlineChat> createState() => _InlineChatState();
}

class _InlineChatState extends State<_InlineChat> {
  final _input = TextEditingController();
  final _focus = FocusNode();
  final _scroll = ScrollController(keepScrollOffset: false);
  final _transfer = PhoneTransferController();
  final _waits = <Completer<void>, Timer>{};
  final _marks = <String, GlobalKey>{};
  final _viewport = GlobalKey();
  final _tools = GlobalKey<PhoneTransferToolsState>();
  final _arrivals = <String>{};
  String? _manualAnchor;
  late final _owner = widget.controller;
  late final _room = widget.room;
  late final _token = widget.visit;
  late final Future<bool> Function() _flush = _beforeDetach;
  late final PhoneDeliveryQueue _queue;
  Timer? _next, _typing, _anchorDebounce;
  Future<bool>? _draftWrite;
  _Chat? _chat;
  _CachedRoom? _preview;
  final _progress = ValueNotifier<_PhoneProgress?>(null);
  String? _revision, _stopping;
  Timer? _watchTimer, _bookmarkTimer;
  String? _bookmarked;
  // A terminal event can arrive before the persistence transaction. Hold
  // only its visible answer in this room (never in SWR, drafts or search).
  _PhoneProgress? _finishing;
  int _settleAttempts = 0, _bookmarkEpoch = 0;
  bool _watching = false, _watchNow = false, _reloadDue = false;
  int _failures = 0, _startChecks = 0;
  _ReplyActivity? _observed;
  bool get _running => _owner._canProgress && _progress.value?.busy == true;
  bool get _supported => _active && _owner._canProgress;

  String _baseline = '';
  PhoneMacTarget? _engine;
  TextEditingValue _parkedPhone = TextEditingValue.empty;
  bool get _mac => _engine != null;
  bool get _awaitChoice => !_mac && _candidate != null;
  String? _candidate, _inAnchor, _info;
  _ReplyActivity? _readActivity;
  _ReadingMark? _lastMarked, _failedMarker;
  String? _lastMarkedText;
  _ReplyActivity? get _activity {
    final row = _owner.selectedThread;
    return row == null ? null : (busy: row.busy, stamp: row.updatedAt);
  }

  (String, String, bool)? _confirmDraft;
  bool _reading = false, _readError = false, _storageError = false;
  bool _disposed = false, _setting = false, _dirty = false;
  bool _sending = false, _syncing = false, _jumpVisible = false;
  bool _anchorRetry = false, _sendingFailed = false;
  int _mutation = 0;

  String t(String en, String zh) => mozeT(context, en, zh);
  bool get _active => mounted && !_disposed && _owner._bound(_room, _token);
  bool get _foreground =>
      _active &&
      _owner._focused &&
      ModalRoute.isCurrentOf(context) != false &&
      TickerMode.valuesOf(context).enabled;
  bool get _composing => mozeIsComposing(_input.value);
  bool get _editingBlocked => _storageError || _queue.isPending || _syncing;
  _Body get _ids => {'botId': _room.bot, 'threadId': _room.thread};

  @override
  void initState() {
    super.initState();
    _queue = _owner._queues.putIfAbsent(
        _room,
        () => PhoneDeliveryQueue.forThread(
            deviceId: _room.device,
            grantId: _room.grant,
            botId: _room.bot,
            threadId: _room.thread));
    _owner._save = _flush;
    _observed = _activity;
    _preview = _owner._previewFor(_room, _token);
    if (_preview case final cached?) {
      for (final message in cached.chat.messages) {
        _marks[message.id] = GlobalKey();
      }
    }
    _input.addListener(_changed);
    _scroll.addListener(_scrolled);
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!_active) return;
      if (_preview != null && _scroll.hasClients) {
        final anchor = _owner._focusMessage ?? _preview!.chat.anchor;
        if (anchor != null && _marks[anchor]?.currentContext != null) {
          _reveal(anchor);
        } else {
          _bottom();
        }
      }
      unawaited(_load());
    });
  }

  @override
  void didUpdateWidget(_InlineChat old) {
    super.didUpdateWidget(old);
    if (!_supported) {
      _watchTimer?.cancel();
      _preview = null;
      _revision = null;
      _startChecks = 0;
      _stopping = null;
      _finishing = null;
      _progress.value = null;
      if (_active && !_reading && _next?.isActive != true) _schedule();
    } else if (_observed != _activity || _progress.value == null) {
      _wakeProgress();
    }
    _observed = _activity;
  }

  @override
  void dispose() {
    _disposed = true;
    if (identical(_owner._save, _flush)) {
      _owner._projection = const [];
      _owner._save = null;
    }
    _next?.cancel();
    _watchTimer?.cancel();
    _bookmarkTimer?.cancel();
    _progress.dispose();
    _preview = null;
    _typing?.cancel();
    _anchorDebounce?.cancel();
    for (final pair in _waits.entries) {
      pair.value.cancel();
      pair.key.complete();
    }
    _waits.clear();
    _transfer.dispose();
    _scroll.dispose();
    _input.dispose();
    _focus.dispose();
    super.dispose();
  }

  Future<void> _pending() {
    final gate = Completer<void>();
    _waits[gate] = Timer(Duration(milliseconds: _supported ? 80 : 650), () {
      _waits.remove(gate);
      gate.complete();
    });
    return gate.future;
  }

  // Only explicit photo and file picks take the existing one-shot
  // approval route. A missing or stale grant is never a one-shot fallback.
  Future<_Body> _request(String kind, _Body body,
      {bool Function()? stillVisible}) async {
    const allowed = {
      'chat.read',
      'chat.progress',
      'chat.stop',
      'chat.anchor',
      'chat.draft',
      'chat.send',
      'chat.attach',
      'chat.file',
      'photo.recent',
      'chat.photo'
    };
    const denied = PhoneDeliveryException(retryable: false);
    const interrupted = PhoneDeliveryException(retryable: true);
    final realtime = kind == 'chat.progress' || kind == 'chat.stop';
    final manual =
        kind == 'photo.recent' || kind == 'chat.photo' || kind == 'chat.file';
    if (!_active) throw interrupted;
    if (!allowed.contains(kind) ||
        (realtime && !_supported) ||
        (kind == 'photo.recent'
            ? body.isNotEmpty
            : body['botId'] != _room.bot || body['threadId'] != _room.thread)) {
      throw denied;
    }
    final start = DateTime.now();
    final clock = Stopwatch()..start();
    void check() {
      final elapsed = DateTime.now().difference(start);
      if (!_active ||
          realtime && (!_supported || elapsed.inSeconds >= 12) ||
          elapsed.isNegative ||
          elapsed.inSeconds >= 90 ||
          clock.elapsed.inSeconds >= 90) {
        throw interrupted;
      }
    }

    try {
      await _owner._validate(_room, _token, requireProgress: realtime);
      if (!_active) throw interrupted;
      if (stillVisible?.call() == false) throw denied;
      final ack = _map(
          await mozeFrontendChannel.invokeMethod<Object?>('requestPhoneRelay', {
            'id': _room.device,
            'kind': kind,
            'body': body,
            if (!manual) 'grantId': _room.grant,
          }).timeout(_deadline),
          {'v', 'id'});
      check();
      final ticket = ack['id'];
      if (ack['v'] is! int ||
          ack['v'] != 1 ||
          ticket is! String ||
          !_ticketPattern.hasMatch(ticket)) {
        _invalid();
      }
      while (true) {
        check();
        final waiting = Stopwatch()..start();
        final reply = _map(
            await mozeFrontendChannel.invokeMethod<Object?>('readPhoneRelay',
                {'id': _room.device, 'requestId': ticket}).timeout(_deadline),
            {'v', 'status', 'body'});
        check();
        if (reply['v'] is! int || reply['v'] != 1 || reply['body'] is! Map) {
          _invalid();
        }
        switch (reply['status']) {
          case 'pending':
            // Native long-poll already waited. Pace legacy immediate replies only.
            if (waiting.elapsedMilliseconds < 100) await _pending();
            continue;
          case 'ok':
            await _owner._validate(_room, _token, requireProgress: realtime);
            check();
            return Map<String, Object?>.from(reply['body'] as Map);
          case 'denied':
            if (_active && (kind == 'chat.read' || kind == 'chat.progress')) {
              _owner._deny(_PhoneLink.noIndex);
            }
            throw denied;
          case 'failed':
          case 'expired':
            // The action may have been rejected by the CAS/consent policy;
            // only a confirmed transport interruption permits auto-retry.
            throw denied;
          default:
            _invalid();
        }
      }
    } on TimeoutException {
      throw interrupted;
    } on PlatformException {
      // Bridge failures do not imply offline. Probe rather than replay a
      // permanent refusal as a new operation.
      if (!_active) throw interrupted;
      await _owner._validate(_room, _token);
      throw denied;
    }
  }

  void _schedule([Duration delay = const Duration(seconds: 3)]) {
    _next?.cancel();
    if (_active) {
      _next = Timer(delay, () {
        if (_active) unawaited(_load());
      });
    }
  }

  // Exactly one cursor exchange at a time. Pulses from the sidebar, the
  // submit receipt and the toolbar coalesce instead of forking polling loops.
  void _wakeProgress([Duration delay = Duration.zero]) {
    if (!_supported) return;
    if (_watching) {
      if (delay == Duration.zero) _watchNow = true;
      return;
    }
    _watchTimer?.cancel();
    _watchTimer = Timer(delay, () {
      if (_supported) unawaited(_watch());
    });
  }

  Future<_PhoneProgress> _frame(_PhoneProgress? base) async {
    final data = await _request(
        'chat.progress', {..._ids, 'cursor': base?.cursor ?? ''},
        stillVisible: () => _foreground);
    return _PhoneProgress.read(data, base);
  }

  bool _replacesTail(_PhoneProgress? live, _RelayMessage? tail) =>
      live != null &&
      live.busy &&
      live.text.isNotEmpty &&
      tail != null &&
      tail.role == 'assistant' &&
      (live.message == tail.id ||
          (live.message.isEmpty && live.text == tail.text));

  void _project(_PhoneProgress? next) {
    if (!_active) return;
    final previous = _progress.value;
    if (previous?.cursor == next?.cursor &&
        previous?.revision == next?.revision &&
        previous?.busy == next?.busy) {
      // The second counter has its own clock; network heartbeats must not
      // rebuild an entire Markdown/ITUI subtree just to advance elapsedMs.
      return;
    }
    final tail = _chat?.messages.lastOrNull;
    final structural = previous?.busy != next?.busy ||
        previous?.run != next?.run ||
        _replacesTail(previous, tail) != _replacesTail(next, tail);
    final follow = _manualAnchor == null &&
        (!_scroll.hasClients || _scroll.position.extentAfter < 48);
    _progress.value = next;
    if (structural) {
      setState(() {
        if (_stopping != next?.run || next?.busy != true) _stopping = null;
        if (next == null || next.busy) _finishing = null;
        _arrivals.clear();
      });
    }
    if (next?.busy != true) return;
    _owner._recent.remove(_room);
    if (previous?.cursor == next?.cursor) return;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!_active || !_scroll.hasClients || _progress.value != next) return;
      // No animated jump or reset while a reader inspects earlier messages.
      if (follow &&
          _manualAnchor == null &&
          !_scroll.position.isScrollingNotifier.value) {
        _bottom();
      } else {
        _scrolled();
      }
    });
  }

  Future<void> _watch() async {
    if (!_supported || _watching) return;
    if (!_foreground || _reading || _sending || _syncing) {
      _wakeProgress(Duration(milliseconds: _foreground ? 80 : 650));
      return;
    }
    if (_chat == null) {
      await _load();
      return;
    }
    _watching = true;
    _watchNow = false;
    final stamp = _mutation;
    final indexStamp = _owner.selectedThread?.updatedAt;
    final before = _progress.value;
    final clock = Stopwatch()..start();
    try {
      final update = await _frame(before);
      if (!_supported ||
          !_foreground ||
          stamp != _mutation ||
          _progress.value != before) {
        return;
      }
      _failures = 0;
      _owner._showProgress(_room, _token, indexStamp, update.busy);
      if (update.busy) _startChecks = 0;
      final finished = !update.busy && before?.busy == true;
      if (finished) {
        // Hold the painted suffix until the authoritative final history
        // arrives. Never replace it with a temporarily blank transcript.
        await _load(settled: update);
      } else {
        _project(update);
        if (!update.busy &&
            (_revision != update.revision ||
                (_finishing != null && _awaitingPhoneSave(_settleAttempts)) ||
                _readError ||
                _queue.isPending ||
                _storageError)) {
          await _load();
        } else if (_readError && _active) {
          setState(() => _readError = false);
        } else if (!update.busy && _active && _chat != null) {
          if (_finishing == null) {
            _owner._rememberRoom(_room, _token, _chat!, _revision);
          }
          if (_readActivity != _activity || _anchorRetry) {
            _readActivity = _activity;
            _readingPosition();
          }
        }
      }
    } catch (e) {
      if (!_supported || stamp != _mutation) return;
      _failures++;
      _owner._recent.remove(_room);
      // Never carry forward an invalid suffix or present an unverified
      // control. The next request explicitly asks for a complete snapshot.
      if (e is FormatException || _failures >= 2) {
        _owner._showProgress(_room, _token, indexStamp, null);
        _project(null);
        if (!_readError) setState(() => _readError = true);
      }
    } finally {
      _watching = false;
      if (_supported) {
        // The phone itself holds an unchanged active frame briefly.
        int wait;
        if (_watchNow) {
          wait = 0;
        } else if (_failures > 0) {
          wait = (200 * _failures).clamp(200, 3000);
        } else if (_running || _stopping != null) {
          wait = (80 - clock.elapsedMilliseconds).clamp(2, 80);
        } else if (_startChecks > 0) {
          // A send receipt can precede the busy transition. Avoid the
          // normal idle delay, without replaying the write or chat.read.
          wait = 120 << (4 - _startChecks--);
        } else if (_finishing != null && _awaitingPhoneSave(_settleAttempts)) {
          wait = 250 << _settleAttempts;
        } else {
          wait = 1500;
        }
        _wakeProgress(Duration(milliseconds: wait));
      }
    }
  }

  Future<void> _stop() async {
    final run = _progress.value?.run;
    if (!_foreground ||
        !_running ||
        _mac ||
        _stopping != null ||
        run == null ||
        run.isEmpty) {
      return;
    }
    bool current() => _foreground && _running && _progress.value?.run == run;
    setState(() => _stopping = run);
    try {
      final reply = await _request('chat.stop', {..._ids, 'runId': run},
          stillVisible: current);
      _receipt(reply, 'accepted');
      // An acknowledgement is not a terminal frame. Keep the editor and
      // next draft intact and wait for the same turn to settle on the phone.
    } catch (_) {
      if (_active && _stopping == run && _progress.value?.run == run) {
        setState(() => _stopping = null);
        if (mounted && _foreground) {
          showMozeNotice(context,
              t('Stop not confirmed. Check the phone.', '停止未确认，请核对手机。'));
        }
      }
    } finally {
      if (_supported) _wakeProgress();
    }
  }

  // A delayed read that began before a successful write must not put the
  // previous draft back into the editor or present it as a new conflict.
  Future<void> _load({_PhoneProgress? settled}) async {
    if (!_active) return;
    if (_reading) {
      _reloadDue = true;
      return;
    }
    if (!_foreground || _sending || _syncing || _draftWrite != null) {
      _schedule(_supported
          ? const Duration(milliseconds: 220)
          : const Duration(seconds: 3));
      return;
    }
    _reading = true;
    var warmHit = false;
    _reloadDue = false;
    _next?.cancel();
    _watchTimer?.cancel();
    try {
      if (_chat == null || _storageError || _queue.isPending) {
        await _recover();
        if (!_active) return;
      }
      final mutation = _mutation;
      final bookmarkEpoch = _bookmarkEpoch;
      final activity = _activity;
      final cached = _preview;
      _Chat? confirmed;
      String? revision;
      if (_supported && cached != null && _foreground && !_queue.isPending) {
        final fresh = await _frame(null);
        if (!_supported || !_foreground || mutation != _mutation) return;
        _project(fresh);
        if (!fresh.busy && cached.revision == fresh.revision) {
          warmHit = true;
          confirmed = cached.chat;
          revision = cached.revision;
        }
      }
      if (confirmed == null) {
        final response = await _request('chat.read', _ids);
        confirmed = _chatResult(response);
        revision = response['revision'] as String?;
      }
      final data = bookmarkEpoch != _bookmarkEpoch && _lastMarked != null
          ? _withPhoneAnchor(confirmed, _lastMarked!.id)
          : confirmed;
      if (!_active ||
          mutation != _mutation ||
          _sending ||
          _draftWrite != null) {
        if (_active && _supported) _reloadDue = true;
        return;
      }
      _revision = revision;
      _preview = null;
      final previousTail = _chat?.messages.lastOrNull;
      final tail = data.messages.lastOrNull;
      final held = _finishing;
      final wasWaiting = _awaitingPhoneSave(_settleAttempts);
      if (settled != null && _supported) {
        final live = _progress.value;
        if (live != null &&
            live.busy &&
            live.text.isNotEmpty &&
            _stopping != live.run &&
            previousTail == tail &&
            (tail?.role != 'assistant' || tail?.text != live.text)) {
          _finishing = live;
          _settleAttempts = 0;
        }
        _project(settled);
      } else if (held != null) {
        _settleAttempts++;
        if (tail != previousTail || !_supported) _finishing = null;
      }
      if (!_running && _finishing == null) {
        _owner._rememberRoom(_room, _token, data, revision);
      }
      // Use a fresh transcript spanning one stable activity revision. A
      // heartbeat that races this read needs another poll before promotion.
      _readActivity = activity == _activity ? activity : null;
      final initial = _chat == null;
      final previous = _chat;
      final follow = !_scroll.hasClients || _scroll.position.extentAfter < 48;
      final changed = previous == null ||
          previous.title != data.title ||
          previous.draft != data.draft ||
          previous.anchor != data.anchor ||
          !listEquals(previous.messages, data.messages) ||
          !listEquals(previous.attachmentNames, data.attachmentNames);
      final redraw = changed ||
          _readError ||
          held != _finishing ||
          wasWaiting != _awaitingPhoneSave(_settleAttempts);
      if (redraw) {
        setState(() {
          _readError = false;
          _chat = data;
          _arrivals.clear();
          if (previous != null) {
            final known = previous.messages.map((m) => m.id).toSet();
            _arrivals.addAll(data.messages
                .map((m) => m.id)
                .where((id) => !known.contains(id)));
          }
          if (!data.messages.any((m) => m.id == _manualAnchor)) {
            _manualAnchor = null;
          }
          _mergeDraft(data.draft, initial: initial);
          _marks.removeWhere((id, _) => !data.messages.any((m) => m.id == id));
          for (final m in data.messages) {
            _marks.putIfAbsent(m.id, () => GlobalKey());
          }
        });
        _owner._projection = List<Map<String, Object?>>.unmodifiable(
            data.messages.map((m) => Map<String, Object?>.unmodifiable({
                  'deviceId': _room.device,
                  'grantId': _room.grant,
                  ..._ids,
                  'id': m.id,
                  'messageId': m.id,
                  'role': m.role,
                  'title': data.title,
                  'text': m.text,
                })));
      }
      if (initial ||
          changed ||
          _anchorRetry ||
          _owner.selectedThread?.unread == true) {
        // An unchanged reply reuses the displayed lists. The fresh decoded
        // record itself is unequal by list identity even for identical text.
        final displayed = _chat;
        WidgetsBinding.instance.addPostFrameCallback((_) {
          if (!_active || _chat != displayed || !_scroll.hasClients) return;
          if (initial) {
            final search = _owner._focusMessage;
            _owner._focusMessage = null;
            final target = search ?? data.anchor;
            if (target != null && _marks[target]?.currentContext != null) {
              _reveal(target);
            } else {
              if (search != null) {
                _note(t('This result is outside the recent messages.',
                    '该结果超出手机共享的最近消息范围。'));
              }
              _bottom();
            }
          } else if (changed && follow && _manualAnchor == null) {
            _bottom();
          }
          _readingPosition();
        });
      }
    } catch (_) {
      if (_active) {
        _owner._recent.remove(_room);
        _preview = null;
        if (!_readError) setState(() => _readError = true);
      }
    } finally {
      _reading = false;
      if (_active) {
        if (_reloadDue) {
          _schedule(Duration.zero);
        } else if (!_supported || _chat == null) {
          _schedule();
        } else if (!_watching) {
          _wakeProgress(_readError
              ? const Duration(milliseconds: 600)
              : warmHit
                  ? const Duration(milliseconds: 1500)
                  : Duration.zero);
        }
      }
    }
  }

  Future<void> _recover() async {
    if (!_active || _syncing) return;
    _syncing = true;
    final previous = (_queue.pendingCount, _queue.blocked, _storageError);
    try {
      await _queue.restore();
      if (!_active) return;
      _storageError = false;
      if (_queue.isPending && !_queue.blocked) {
        final pending = _queue.pendingMessage;
        final ack = await _queue.flush(_request);
        if (!_active) return;
        if (ack == PhoneDeliveryState.delivered && pending != null) {
          final cache = _owner._edits[_room];
          if (cache?.text == pending) _owner._edits.remove(_room);
          if (!_mac && _input.text == pending && !_composing) _setInput('');
          _note(t('Phone received your queued message.', '手机已收到暂存的消息。'));
        }
      }
    } catch (_) {
      if (_active) _storageError = true;
    } finally {
      _syncing = false;
      if (_active &&
          previous != (_queue.pendingCount, _queue.blocked, _storageError)) {
        setState(() {});
      }
    }
  }

  void _note(String? text) {
    if (_active && _info != text) setState(() => _info = text);
  }

  void _setInput(String text) {
    if (_composing || text == _input.text) return;
    _setting = true;
    try {
      _input.value = TextEditingValue(
          text: text, selection: TextSelection.collapsed(offset: text.length));
    } finally {
      _setting = false;
    }
  }

  void _mergeDraft(String incoming, {required bool initial}) {
    final cache = _owner._edits[_room];
    if (initial) {
      _baseline = incoming;
      if (cache != null) {
        _setInput(cache.text);
        _dirty = cache.text != incoming;
        _candidate = _dirty && (cache.conflict || incoming != cache.original)
            ? incoming
            : null;
        if (!_dirty) _owner._edits.remove(_room);
        if (_dirty && _candidate == null) _scheduleSave();
      } else if (incoming.isNotEmpty) {
        _candidate = incoming;
      }
      return;
    }
    if (incoming == _baseline) return;
    _confirmDraft = null;
    if (_mac) {
      _baseline = incoming;
      _candidate = _parkedPhone.text == incoming ? null : incoming;
      if (_dirty) {
        _owner._edits[_room] = (
          text: _parkedPhone.text,
          original: incoming,
          conflict: _candidate != null
        );
      }
      return;
    }
    _baseline = incoming;
    if (_input.text == incoming && !_composing) {
      _candidate = null;
      _dirty = false;
      _owner._edits.remove(_room);
    } else {
      // Never overwrite pending Chinese composition, a selection, or local
      // text on a background refresh. Consuming a remote draft is explicit.
      _candidate = incoming;
      _typing?.cancel();
      if (_dirty) _remember();
    }
  }

  void _remember() {
    if (!_active) return;
    if (_dirty) {
      _owner._edits[_room] = (
        text: _input.text,
        original: _baseline,
        conflict: _candidate != null
      );
    } else {
      _owner._edits.remove(_room);
    }
  }

  void _rememberMac() {
    final engine = _engine;
    if (engine == null || !_active || _composing) return;
    final identity = (_room, engine.bot, engine.thread);
    if (_input.text.isEmpty) {
      _owner._macEdits.remove(identity);
    } else {
      _owner._macEdits[identity] = _input.value;
    }
  }

  // A local Mac execution and a phone execution have different recipients.
  // Never autosave Mac-only text to the phone or silently move a phone draft
  // into a local model's composer. Keep an independent caret for each target.
  void _toolsChanged() {
    if (!_active) return;
    final next = _transfer.target;
    if (_engine != next) {
      if (_composing || _sending || _syncing) {
        final previous = _engine;
        if (previous == null) {
          _transfer.reset();
        } else {
          _transfer.select(previous);
        }
        return;
      }
      _typing?.cancel();
      if (_mac) {
        _rememberMac();
      } else {
        _parkedPhone = _input.value;
        _remember();
      }
      _engine = next;
      _setting = true;
      try {
        _input.value = next == null
            ? _parkedPhone
            : _owner._macEdits[(_room, next.bot, next.thread)] ??
                TextEditingValue.empty;
      } finally {
        _setting = false;
      }
      if (!_mac) {
        _dirty = _input.text != _baseline &&
            (_candidate == null || _input.text.isNotEmpty);
        _remember();
        _scheduleSave();
      }
    }
    _mutation++;
    setState(() {
      _info = null;
      _sendingFailed = false;
    });
    _schedule(const Duration(milliseconds: 140));
  }

  void _changed() {
    if (!_active || _setting) return;
    _typing?.cancel();
    if (_composing) return;
    if (_confirmDraft?.$1 != _input.text) _confirmDraft = null;
    if (_mac) {
      _rememberMac();
      return;
    }
    final previous = _owner._edits[_room]?.text;
    if (_input.text == previous ||
        (!_dirty && _input.text.isEmpty && _candidate != null)) {
      if (_dirty) _scheduleSave();
      return;
    }
    _dirty = _input.text != _baseline;
    if (_input.text == _candidate) {
      setState(() => _candidate = null);
    }
    _remember();
    _scheduleSave();
  }

  void _scheduleSave() {
    _typing?.cancel();
    if (_mac || _transfer.isMac) return;
    if (!_active ||
        !_dirty ||
        _composing ||
        _candidate != null ||
        _editingBlocked ||
        _sending) {
      return;
    }
    _typing = Timer(
        const Duration(milliseconds: 850), () => unawaited(_flushEdits()));
  }

  Future<bool> _beforeDetach() async {
    final persisted = await _flushEdits();
    if (!_active || !persisted) return false;
    if (_owner._macEdits.keys.any((k) => k.$1 == _room)) {
      _note(t('Finish the Mac-only draft before leaving.', '请先处理仅存于 Mac 的草稿。'));
      return false;
    }
    return true;
  }

  Future<bool> _flushEdits() async {
    _typing?.cancel();
    if (!_active ||
        _composing ||
        _sending ||
        _editingBlocked ||
        _chat == null) {
      return false;
    }
    if (_mac || _transfer.isMac) return !_dirty && _draftWrite == null;
    if (_candidate != null) return !_dirty;
    if (!_dirty) return true;
    final pending = _draftWrite;
    if (pending != null) return pending;
    final value = _input.text;
    if (!_fits(value, 8192)) {
      _note(t('Draft exceeds 8 KB. Shorten it to sync.', '草稿超过 8 KB，缩短后可同步。'));
      return false;
    }
    final saving = _saveText(value);
    _draftWrite = saving;
    try {
      return await saving;
    } finally {
      _draftWrite = null;
      if (_active && _dirty && _input.text != value) _scheduleSave();
    }
  }

  Future<bool> _saveText(String value) async {
    _mutation++;
    final outcome = await _queue.draft(value, _baseline, _request);
    if (!_active) return false;
    _mutation++;
    if (outcome == PhoneDeliveryState.delivered) {
      _baseline = value;
      if (_mac) {
        _dirty = _parkedPhone.text != value;
        if (!_dirty) _owner._edits.remove(_room);
        return !_dirty;
      }
      _dirty = _input.text != value || _composing;
      _remember();
      if (_info != null) _note(null);
      return !_dirty;
    }
    setState(() {
      _info = outcome == PhoneDeliveryState.pending
          ? t('Draft waiting for connection', '草稿等待重连')
          : t('Draft not saved. Check changes on the phone.',
              '草稿未同步，请核对手机上的修改。');
    });
    _schedule(const Duration(seconds: 1));
    return false;
  }

  void _resume({required bool phone}) {
    final incoming = _candidate;
    if (!_active ||
        incoming == null ||
        _composing ||
        _sending ||
        _draftWrite != null) {
      return;
    }
    final choice = (_input.text, incoming, phone);
    if (_input.text != incoming &&
        (phone ? _input.text.isNotEmpty : incoming.isNotEmpty) &&
        _confirmDraft != choice) {
      // Keep confirmation in the scoped editor, so a revoked connection
      // cannot leave an independent dialog showing the previously shared text.
      setState(() => _confirmDraft = choice);
      return;
    }
    _confirmDraft = null;
    _chooseDraft(phone ? incoming : _input.text);
  }

  void _chooseDraft(String value) {
    _setInput(value);
    setState(() {
      _candidate = null;
      _dirty = value != _baseline;
      _info = null;
    });
    _remember();
    _scheduleSave();
    _focus.requestFocus();
  }

  // Use the normal chat keyboard/IME policy. A message in transit captures
  // exactly one value + destination. Editing the next message stays possible.
  Future<void> _send() async {
    if (!_foreground ||
        _composing ||
        _sending ||
        (!_mac && (_running || (_supported && _readError))) ||
        _editingBlocked ||
        _awaitChoice ||
        _chat == null ||
        _input.text.trim().isEmpty) {
      return;
    }
    final text = _input.text;
    if (!_fits(text, 8192)) {
      _note(
          t('Message exceeds 8 KB. Shorten it to send.', '消息超过 8 KB，缩短后可发送。'));
      return;
    }
    if (_engine != _transfer.target) return;
    final mac = _mac;
    final target = _transfer.targetTitle;
    _typing?.cancel();
    _mutation++;
    setState(() {
      _sending = true;
      _info = null;
      _sendingFailed = false;
    });
    try {
      if (_draftWrite != null) await _draftWrite;
      if (!_active ||
          _composing ||
          _editingBlocked ||
          mac != _transfer.isMac ||
          target != _transfer.targetTitle) {
        return;
      }
      if (mac) await _owner._validate(_room, _token);
      if (!_active) return;
      final outcome = mac
          ? await _transfer.sendOnMac(text, active: () => _active)
          : await _queue.send(text, _request);
      if (!_active) return;
      if (outcome == PhoneDeliveryState.delivered) {
        final matches = _input.text == text && !_composing;
        if (matches) _setInput('');
        // Never clear a phone-only draft after a local execution. For phone
        // sends use compare-and-set, not an unconditional empty store.
        if (mac) {
          _rememberMac();
          _info =
              t('Sent to Mac · ${target ?? ""}', '已发往 Mac · ${target ?? ""}');
          return;
        }
        if (_baseline.isNotEmpty && _chat!.attachmentNames.isEmpty) {
          final cleared = await _queue.draft('', _baseline, _request);
          if (!_active) return;
          if (cleared == PhoneDeliveryState.delivered) {
            _baseline = '';
          } else {
            _candidate = _baseline;
            _info = t(
                'Sent. The phone draft may have changed.', '消息已发送，手机草稿可能已更改。');
          }
        } else if (_baseline.isNotEmpty && matches) {
          _candidate = _baseline;
        }
        _finishing = null;
        if (_supported) _startChecks = 4;
        _dirty = !_composing && _input.text != _baseline && _candidate == null;
        _remember();
        _bottom();
        unawaited(_owner.refresh());
      } else if (outcome == PhoneDeliveryState.refused) {
        _sendingFailed = true;
        _info = t('Delivery not confirmed. Check the target before retrying.',
            '发送未确认，请核对目标会话再重试。');
      } else {
        _info = mac
            ? t('Check the selected Mac chat before retrying.',
                '请核对选中的 Mac 对话再重试。')
            : t('Queued. Will retry on this phone only.', '消息已暂存，仅向这台手机重试。');
      }
    } catch (_) {
      if (_active) {
        _sendingFailed = true;
        _info = t('No receipt. Verify delivery first.', '未收到回执，请核对发送结果。');
      }
    } finally {
      _mutation++;
      if (_active) {
        setState(() => _sending = false);
        if (!_sendingFailed) _scheduleSave();
        if (_supported && !mac) {
          _owner._recent.remove(_room);
          _schedule(Duration.zero);
          _wakeProgress();
        } else {
          _schedule(const Duration(milliseconds: 140));
        }
      }
    }
  }

  bool _showHeld = false;
  Future<void> _discard() async {
    if (!_active || _sending || !_showHeld || !_queue.blocked || _syncing) {
      return;
    }
    setState(() => _syncing = true);
    try {
      await _queue.discardHeld();
      if (!_active) return;
      _showHeld = false;
      _info = null;
      _sendingFailed = false;
      _schedule(const Duration(milliseconds: 80));
    } catch (_) {
      if (_active) _storageError = true;
    } finally {
      if (_active) setState(() => _syncing = false);
    }
  }

  void _scrolled() {
    if (!_active || !_scroll.hasClients) return;
    final jump = _scroll.position.extentAfter > 72;
    if (_jumpVisible != jump) setState(() => _jumpVisible = jump);
    _readingPosition();
  }

  void _bottom() {
    _manualAnchor = null;
    if (!_active || !_scroll.hasClients) return;
    final end = _scroll.position.maxScrollExtent;
    if (_scroll.position.pixels != end) _scroll.jumpTo(end);
    _readingPosition();
  }

  void _reveal(String id) {
    final item = _marks[id]?.currentContext;
    if (item == null || !_active) return;
    final latest = _chat?.messages.lastOrNull?.id == id;
    if (latest) {
      _bottom();
    } else {
      unawaited(Scrollable.ensureVisible(item, alignment: .28));
    }
  }

  // Only record what is actually visible after layout. In particular, reading
  // an older message must not clear the badge for new replies below it.
  String? _visibleAnchor() {
    if (!_foreground || !_scroll.hasClients || _chat == null) return null;
    final box = _viewport.currentContext?.findRenderObject();
    if (box is! RenderBox ||
        !box.attached ||
        !box.hasSize ||
        box.size.isEmpty) {
      return null;
    }
    final atEnd = _scroll.position.extentAfter <= 2;
    final last = _chat!.messages.lastOrNull?.id;
    String? visible;
    for (final message in _chat!.messages.reversed) {
      final child = _marks[message.id]?.currentContext?.findRenderObject();
      if (child is! RenderBox ||
          !child.attached ||
          !child.hasSize ||
          child.size.isEmpty) {
        continue;
      }
      final top = child.localToGlobal(Offset.zero, ancestor: box).dy;
      final bottom = top + child.size.height;
      if (!top.isFinite || bottom <= 0 || top >= box.size.height) continue;
      if (message.id == last && !atEnd) continue;
      if (message.id == _manualAnchor) return message.id;
      if (_manualAnchor != null) continue;
      visible = message.id;
      if (bottom <= box.size.height + 1) break;
    }
    return visible;
  }

  _ReadingMark? _visibleMark() {
    final id = _visibleAnchor();
    if (id == null) return null;
    final last = _chat!.messages.lastOrNull;
    if (last?.id != id || last?.role != 'assistant') {
      return (id: id, latest: null);
    }
    // Never let an idle status promote a stale, in-flight transcript.
    if (_running ||
        _finishing != null ||
        _readError ||
        _readActivity == null ||
        _readActivity != _activity) {
      return null;
    }
    return (id: id, latest: _readActivity);
  }

  void _readingPosition() {
    _anchorDebounce?.cancel();
    _anchorDebounce = Timer(const Duration(milliseconds: 450), () {
      if (!_foreground || _inAnchor != null || _chat == null) return;
      final mark = _visibleMark();
      if (mark == null || (_failedMarker?.id == mark.id && !_anchorRetry)) {
        return;
      }
      _owner._rememberVisible(_room, _token, mark.id);
      final unread = _owner.selectedThread?.unread == true;
      final latest = mark.latest;
      final text = latest == null ? null : _chat!.messages.last.text;
      if (mark.id == _lastMarked?.id) {
        // A busy receipt bookmarks a position, not a completed reply. Only
        // promote the visible, stable, settled tail once; manual unread or
        // a republished index alone cannot cause a new receipt.
        if (!unread || latest == null || (latest.stamp ?? 0) <= 0) return;
        if (latest.busy) {
          _lastMarked = mark;
          return;
        }
        final previous = _lastMarked?.latest;
        if (previous == null || (latest.stamp ?? 0) < (previous.stamp ?? 0)) {
          return;
        }
        if (!previous.busy &&
            (previous.stamp == latest.stamp || _lastMarkedText == text)) {
          return;
        }
      }
      if (mark.id == _chat!.anchor && _lastMarked == null && !unread) {
        _lastMarked = mark;
        _lastMarkedText = text;
        return;
      }
      unawaited(_saveAnchor(mark, text));
    });
  }

  Future<void> _saveAnchor(_ReadingMark mark, String? text,
      {bool explicit = false}) async {
    final id = mark.id;
    bool visible() =>
        _foreground &&
        _visibleMark() == mark &&
        (mark.latest == null || _chat?.messages.lastOrNull?.text == text);
    if (_inAnchor != null || !visible()) return;
    _inAnchor = id;
    _anchorRetry = false;
    try {
      final reply = await _request('chat.anchor', {..._ids, 'messageId': id},
          stillVisible: visible);
      _receipt(reply, 'saved');
      if (!_active) return;
      _lastMarked = mark;
      _lastMarkedText = text;
      _bookmarkEpoch++;
      final chat = _chat;
      if (chat != null) {
        final amended = _withPhoneAnchor(chat, id);
        _chat = amended;
        if (!_running && _finishing == null && !_readError) {
          _owner._rememberRoom(_room, _token, amended, _revision);
        }
      }
      _failedMarker = null;
      if (explicit && visible() && mounted) {
        // A global overlay outlives the selected conversation. Keep the
        // receipt on the exact action instead, clearing it on room disposal.
        _bookmarkTimer?.cancel();
        setState(() => _bookmarked = id);
        _bookmarkTimer = Timer(const Duration(seconds: 3), () {
          if (_active) setState(() => _bookmarked = null);
        });
      }
      // Only the phone's own projection controls the unread badge.
      if (_owner.selectedThread?.unread == true && mark.latest != null) {
        unawaited(_owner.refresh());
      }
    } catch (error) {
      if (_active && visible()) {
        // One retry for interrupted transport, none on refusal or conflict.
        _anchorRetry = error is PhoneDeliveryException &&
            error.retryable &&
            _failedMarker?.id != id;
        _failedMarker = mark;
        if (explicit && mounted) {
          _manualAnchor = null;
          showMozeNotice(context,
              t('Could not confirm the reading position.', '手机未确认阅读锚点。'));
        }
      }
    } finally {
      _inAnchor = null;
      if (_foreground && !_anchorRetry && _visibleAnchor() != id) {
        _readingPosition();
      }
    }
  }

  bool _canUse(_RelayMessage message) =>
      _active && (_chat?.messages.contains(message) ?? false);

  bool _addDraft(_RelayMessage message, String value, {bool quote = false}) {
    if (!_foreground || !_canUse(message)) return false;
    if (_mac ||
        _engine != _transfer.target ||
        _awaitChoice ||
        _editingBlocked ||
        _sending ||
        _composing ||
        _readError) {
      showMozeNotice(
          context,
          _mac
              ? t('Switch to the phone model to edit this draft.',
                  '切回手机模型后可编辑此草稿。')
              : t('Finish the current edit or sync first.', '请先完成当前编辑或同步。'));
      return false;
    }
    final old = _input.text;
    final next = quote
        ? '${value.split('\n').map((line) => '> $line').join('\n')}\n\n$old'
        : old.isEmpty
            ? value
            : '$old\n$value';
    if (!_fits(next, 8192)) {
      showMozeNotice(
          context,
          t('Draft exceeds 8 KB. Copy a shorter section.',
              '草稿超过 8 KB，请复制较短的段落。'));
      return false;
    }
    _input.value = TextEditingValue(
        text: next, selection: TextSelection.collapsed(offset: next.length));
    _focus.requestFocus();
    return true;
  }

  _RelayMessage? _previousPrompt(
      _RelayMessage message, List<_RelayMessage> messages) {
    final index = messages.indexWhere((item) => item.id == message.id);
    if (index < 1) return null;
    for (var i = index - 1; i >= 0; i--) {
      final candidate = messages[i];
      if (candidate.role != 'user') continue;
      if (candidate.text.trim().isNotEmpty) return candidate;
    }
    return null;
  }

  Future<void> _retry(_RelayMessage message, _RelayMessage prompt) async {
    if (!_foreground || !_canUse(message) || !_canUse(prompt) || _mac) return;
    final text = prompt.text.trim();
    if (text.isEmpty) return;
    if (_composing ||
        _sending ||
        _editingBlocked ||
        _awaitChoice ||
        _readError) {
      showMozeNotice(
          context, t('Finish the current edit or sync first.', '请先完成当前编辑或同步。'));
      return;
    }
    final old = _input.text;
    if (old.isNotEmpty && old != text) {
      final append = await showDialog<bool>(
        context: context,
        builder: (ctx) => AlertDialog(
          title: Text(t('Add to your draft?', '追加到现有草稿？')),
          content: Text(text, maxLines: 4, overflow: TextOverflow.ellipsis),
          actions: [
            TextButton(
                onPressed: () => Navigator.pop(ctx, false),
                child: Text(t('Cancel', '取消'))),
            TextButton(
                onPressed: () => Navigator.pop(ctx, true),
                child: Text(t('Append', '追加'))),
          ],
        ),
      );
      if (append != true ||
          !mounted ||
          !_foreground ||
          !_canUse(message) ||
          !_canUse(prompt)) {
        return;
      }
    }
    final next = old.isEmpty || old == text ? text : '$old\n\n$text';
    if (!_fits(next, 8192)) {
      showMozeNotice(
          context,
          t('Draft exceeds 8 KB. Copy a shorter section.',
              '草稿超过 8 KB，请复制较短的段落。'));
      return;
    }
    _input.value = TextEditingValue(
        text: next, selection: TextSelection.collapsed(offset: next.length));
    _focus.requestFocus();
  }

  Future<void> _pasteFromClipboard() async {
    if (_mac || !_foreground || _sending || _editingBlocked || _awaitChoice) {
      return;
    }
    final handled = await _tools.currentState?.pasteClipboard() ?? false;
    if (!mounted ||
        handled ||
        _mac ||
        !_foreground ||
        _sending ||
        _editingBlocked ||
        _awaitChoice ||
        _composing) {
      return;
    }
    final ClipboardData? data;
    try {
      data = await Clipboard.getData(Clipboard.kTextPlain);
    } on PlatformException {
      return;
    }
    if (!mounted || data?.text == null) return;
    final text = data!.text!;
    if (text.isEmpty) return;
    if (!_foreground ||
        _sending ||
        _editingBlocked ||
        _awaitChoice ||
        _composing) {
      return;
    }
    final value = _input.value;
    final selection = value.selection;
    final start = selection.isValid ? selection.start : value.text.length;
    final end = selection.isValid ? selection.end : value.text.length;
    final next = value.text.replaceRange(start, end, text);
    if (!_fits(next, 8192)) {
      showMozeNotice(
          context,
          t('Draft exceeds 8 KB. Copy a shorter section.',
              '草稿超过 8 KB，请复制较短的段落。'));
      return;
    }
    _input.value = TextEditingValue(
        text: next,
        selection: TextSelection.collapsed(offset: start + text.length),
        composing: TextRange.empty);
    _focus.requestFocus();
  }

  Future<void> _actions(_RelayMessage message, Offset point) async {
    if (!_foreground || !_canUse(message)) return;
    final previous = _mac
        ? null
        : _previousPrompt(message, _chat?.messages ?? const <_RelayMessage>[]);
    PopupMenuItem<String> option(String action, IconData icon, String label) =>
        PopupMenuItem(
          value: action,
          child: Row(children: [
            AppIcon(icon, size: 18),
            const SizedBox(width: 10),
            Flexible(child: Text(label)),
          ]),
        );
    final picked = await showMozeAnchoredMenu<String>(
      context: context,
      globalPosition: point,
      semanticLabel: t('Message actions', '消息操作'),
      items: [
        option('copy', Icons.copy_outlined, t('Copy source', '复制源码')),
        option('quote', Icons.reply, t('Quote reply', '引用回复')),
        if (previous != null)
          option('retry', Icons.refresh_rounded, t('Retry', '重试')),
        option(
            'export',
            Icons.ios_share,
            _atRelayLimit(message)
                ? t('Export visible text', '仅导出已显示的内容')
                : t('Export message', '导出单条')),
        option('anchor', Icons.bookmark_border,
            t('Bookmark on phone', '设为手机阅读锚点')),
      ],
    );
    if (picked == null || !_foreground || !_canUse(message)) return;
    try {
      await _owner._validate(_room, _token);
      if (!mounted || !_foreground || !_canUse(message)) return;
      switch (picked) {
        case 'copy':
          await Clipboard.setData(ClipboardData(text: message.text));
          if (mounted && _canUse(message)) {
            showMozeNotice(context, t('Source copied', '已复制源码'));
          }
        case 'quote':
          _addDraft(message, message.text, quote: true);
        case 'retry':
          if (previous != null) await _retry(message, previous);
        case 'export':
          await showMozeDocumentExport(context,
              title: _atRelayLimit(message)
                  ? t('Export visible text only', '仅导出已显示的内容')
                  : t('Export message', '导出单条'),
              current: () => _canUse(message),
              singleMessage: true,
              task: () async {
                await _owner._validate(_room, _token);
                if (!_canUse(message)) throw const FormatException();
                return message.text;
              });
        case 'anchor':
          if (_readError || _inAnchor != null) {
            showMozeNotice(
                context, t('Retry after the phone syncs.', '待手机同步后重试。'));
            return;
          }
          _reveal(message.id);
          _anchorDebounce?.cancel();
          _manualAnchor = message.id;
          final mark = _visibleMark();
          if (mark == null || mark.id != message.id) {
            _manualAnchor = null;
            showMozeNotice(
                context, t('Refresh the chat and try again.', '刷新对话后重试。'));
            return;
          }
          _owner._rememberVisible(_room, _token, mark.id);
          await _saveAnchor(mark, mark.latest == null ? null : message.text,
              explicit: true);
      }
    } catch (_) {
      if (mounted && _foreground && _canUse(message)) {
        showMozeNotice(context, t('Could not complete this action.', '操作未完成。'));
      }
    }
  }

  Widget _bar(String label,
      {List<Widget> actions = const [], bool error = false}) {
    final colors = Theme.of(context).colorScheme;
    return Wrap(
        crossAxisAlignment: WrapCrossAlignment.center,
        spacing: 6,
        children: [
          Text(label,
              maxLines: 2,
              overflow: TextOverflow.ellipsis,
              style: AppTextStyle.footnote.of(context).copyWith(
                  color: error ? colors.error : colors.onSurfaceVariant)),
          ...actions,
        ]);
  }

  Widget _retryButton() => TextButton(
      onPressed: () => unawaited(_load()), child: Text(t('Refresh', '刷新')));

  Widget _draftBanner(String incoming) {
    final empty = incoming.isEmpty;
    final summary = empty
        ? t('The phone draft was cleared.', '手机草稿已清空。')
        : t('Phone draft: ', '手机草稿：') + incoming.replaceAll(_unsafe, ' ');
    return ValueListenableBuilder<TextEditingValue>(
      valueListenable: _input,
      builder: (context, value, _) {
        final can = !_sending && !_syncing && !mozeIsComposing(value);
        final consent = _confirmDraft;
        if (consent != null &&
            consent.$1 == value.text &&
            consent.$2 == incoming) {
          return _bar(
              consent.$3
                  ? t('Replace the Mac draft?', '替换 Mac 上的草稿？')
                  : t('Replace the phone draft?', '替换手机上的草稿？'),
              actions: [
                TextButton(
                    onPressed: () => setState(() => _confirmDraft = null),
                    child: Text(t('Cancel', '取消'))),
                TextButton(
                    key: const ValueKey('inline-confirm-draft'),
                    onPressed: can ? () => _resume(phone: consent.$3) : null,
                    child: Text(t('Replace', '替换'))),
              ]);
        }
        return _bar(summary, actions: [
          TextButton(
              key: const ValueKey('inline-resume'),
              onPressed: can ? () => _resume(phone: true) : null,
              child:
                  Text(empty ? t('Clear here', '同步清空') : t('Continue', '接着写'))),
          if (_dirty && value.text != incoming)
            TextButton(
                key: const ValueKey('inline-keep'),
                onPressed: can ? () => _resume(phone: false) : null,
                child: Text(t('Keep Mac draft', '保留 Mac 草稿'))),
        ]);
      },
    );
  }

  Widget _heldBanner() {
    final text = _queue.heldText;
    return Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          if (_showHeld && text != null)
            MozeSelectableText(text, style: AppTextStyle.footnote.of(context)),
          _bar(
              t('Delivery paused. Check the phone before discarding.',
                  '队列已暂停，丢弃前请核对手机上的结果。'),
              error: true,
              actions: [
                TextButton(
                    onPressed: _syncing
                        ? null
                        : () => setState(() => _showHeld = !_showHeld),
                    child:
                        Text(_showHeld ? t('Keep', '保留') : t('Review', '查看'))),
                if (_showHeld)
                  TextButton(
                      onPressed: _syncing ? null : () => unawaited(_discard()),
                      child: Text(t('Discard held item', '丢弃暂停项'))),
              ]),
        ]);
  }

  Widget _editor(double availableHeight) {
    final stop = !_mac && _running;
    final stopping = _stopping != null;
    final unbound = stop && (_progress.value?.run.isEmpty ?? true);
    final commands = MozeComposerCommands(
        controller: _input,
        hasAttachments: false,
        hasThread: _chat != null,
        busy: stop,
        sending: _sending ||
            _editingBlocked ||
            _awaitChoice ||
            (!_mac && _supported && _readError),
        followUp: false,
        onSend: () => unawaited(_send()),
        onFiles: () => _tools.currentState?.pickFile(),
        onPaste: _mac ? null : _pasteFromClipboard,
        onStop: () => unawaited(_stop()));
    final names = _chat!.attachmentNames;
    final tools = PhoneTransferTools(
      key: _tools,
      asMenu: true,
      deviceId: _room.device,
      botId: _room.bot,
      threadId: _room.thread,
      controller: _input,
      active: () => _active,
      request: _request,
      onChanged: _toolsChanged,
      enabled: !_sending && !_editingBlocked && !_awaitChoice,
      transfer: _transfer,
    );
    return ChatComposerLayout(
      availableHeight: availableHeight,
      focusNode: _focus,
      slotOrder: const ['tools', 'field', 'action'],
      tools: tools,
      contextRows: [
        if (_awaitChoice) _draftBanner(_candidate!),
        if (!_mac && names.isNotEmpty)
          _bar(t('Attachments saved on the phone · send there: ',
                  '附件已存入手机草稿，请在手机发送：') +
              names.join(' · ')),
        if (_storageError)
          _bar(t('Unlock the secure outbox to send.', '请解锁安全队列以发送。'),
              error: true, actions: [_retryButton()])
        else if (_queue.blocked)
          _heldBanner()
        else if (_info != null)
          _bar(_info!, error: _sendingFailed)
        else if (_queue.isPending)
          _bar(t('Waiting for connection', '等待重连'))
        else if (_sending)
          _bar(t('Sending…', '发送中…')),
      ],
      field: Padding(
          padding: const EdgeInsetsDirectional.only(start: 10),
          child: MozeComposerField(
              commands: commands,
              focusNode: _focus,
              availableHeight: availableHeight)),
      action: stop && (stopping || unbound)
          ? Tooltip(
              message: stopping
                  ? t('Stopping…', '正在停止…')
                  : t('Waiting for the phone to start', '等待手机开始生成'),
              child: SizedBox.square(
                key: const ValueKey('inline-progress-wait'),
                dimension: MozeStyle.desktopTarget,
                child: Center(
                    child: AppIcon(stopping ? Icons.stop : Icons.schedule,
                        size: 18,
                        color: Theme.of(context).colorScheme.onSurfaceVariant)),
              ))
          : MozeComposerActions(commands: commands),
    );
  }

  Widget _header(bool compact) {
    final colors = Theme.of(context).colorScheme;
    final row = _owner.selectedThread!;
    final bot = _owner._rows
        .where((b) => b.kind == 'bot' && b.id == _room.bot)
        .firstOrNull
        ?.title;
    final busy = _progress.value?.busy ?? row.busy;
    final title = _mac
        ? 'Mac · ${_engine!.title}'
        : (bot == null || bot.isEmpty ? row.title : bot);
    final subtitle = [
      if (_owner._label.isNotEmpty) _owner._label,
      _mac ? t('Mac model', 'Mac 模型') : t('Phone model', '手机模型'),
      if (busy) t('Running', '运行中'),
    ].join(' · ');
    final threads = _owner._threadsOf(_room.bot);
    final canChoose =
        _chat != null && !_sending && !_editingBlocked && !_awaitChoice;
    return Column(mainAxisSize: MainAxisSize.min, children: [
      Padding(
          padding: EdgeInsetsDirectional.fromSTEB(
              14, compact ? 2 : 6, 6, compact ? 2 : 6),
          child: Row(children: [
            if (!compact) ...[
              _PhoneIdentity(name: bot, busy: busy, stale: _readError),
              const SizedBox(width: 10),
            ],
            Expanded(
                child: Tooltip(
                    message: _mac
                        ? t('Switch to phone model', '切回手机模型')
                        : t('Use Mac model', '借用 Mac 模型'),
                    child: InkWell(
                        key: const ValueKey('inline-engine'),
                        onTap: canChoose
                            ? () => _tools.currentState?.chooseEngine()
                            : null,
                        child: Column(
                            mainAxisSize: MainAxisSize.min,
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Text(title,
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                  style: MozeStyle.title(context)),
                              if (!compact)
                                Row(mainAxisSize: MainAxisSize.min, children: [
                                  Flexible(
                                      child: Text(subtitle,
                                          maxLines: 1,
                                          overflow: TextOverflow.ellipsis,
                                          style: MozeStyle.metadata(context))),
                                  if (canChoose) ...[
                                    const SizedBox(width: 2),
                                    AppIcon(Icons.expand_more,
                                        size: 15,
                                        color: colors.onSurfaceVariant),
                                  ],
                                ]),
                            ])))),
            if (threads.length > 1)
              PopupMenuButton<String>(
                key: const ValueKey('inline-conversations'),
                tooltip: t('Conversations', '会话'),
                padding: EdgeInsets.zero,
                constraints: const BoxConstraints(minWidth: 36, minHeight: 38),
                icon: const AppIcon(Icons.forum_outlined),
                onSelected: (id) {
                  _owner.openThread(
                      deviceId: _room.device, botId: _room.bot, threadId: id);
                },
                itemBuilder: (context) => [
                  for (final thread in threads)
                    PopupMenuItem<String>(
                        value: thread.id,
                        child: Row(children: [
                          Expanded(
                              child: Text(thread.title,
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis)),
                          if (thread.id == _room.thread)
                            AppIcon(Icons.check,
                                size: 18, color: colors.primary),
                        ])),
                ],
              ),
            IconButton(
                key: const ValueKey('inline-reload'),
                tooltip: t('Refresh messages', '刷新消息'),
                visualDensity: VisualDensity.compact,
                constraints: const BoxConstraints(minWidth: 36, minHeight: 38),
                padding: EdgeInsets.zero,
                onPressed: () => unawaited(_load()),
                icon: const AppIcon(Icons.refresh, size: 18)),
            if (widget.onClose != null)
              IconButton(
                  key: const ValueKey('inline-close'),
                  tooltip: t('Close chat', '关闭对话'),
                  visualDensity: VisualDensity.compact,
                  constraints:
                      const BoxConstraints(minWidth: 36, minHeight: 38),
                  padding: EdgeInsets.zero,
                  onPressed: widget.onClose,
                  icon: const AppIcon(Icons.close, size: 18)),
          ])),
      MozeStyle.divider(context),
    ]);
  }

  Widget _message(_RelayMessage message, _Chat data, bool streaming) {
    final previous = message.role == 'assistant' && !_mac
        ? _previousPrompt(message, data.messages)
        : null;
    return _InlineMessage(
        key: _marks[message.id],
        message: message,
        bookmarked: _bookmarked == message.id,
        arriving: _arrivals.contains(message.id),
        streaming: streaming,
        onMenu: (point) => unawaited(_actions(message, point)),
        onQuote: () => _addDraft(message, message.text, quote: true),
        onRetry: previous == null
            ? null
            : () => unawaited(_retry(message, previous)),
        onUseDraft: (value) => _addDraft(message, value));
  }

  Widget _messages(_Chat data) {
    if (data.messages.isEmpty && !_running && _finishing == null) {
      return _InlineNoContent(text: t('Send the first message', '发送第一条消息'));
    }
    // The phone projects recent, plain messages; retain actual item
    // keys rather than approximating a scroll offset from text length. Do not
    // embed external images, clickable URLs or commands from the phone.
    return Stack(children: [
      Positioned.fill(
          child: SizedBox.expand(
              key: _viewport,
              child: NotificationListener<UserScrollNotification>(
                  onNotification: (event) {
                    if (event.depth == 0 && _manualAnchor != null) {
                      _manualAnchor = null;
                      _readingPosition();
                    }
                    return false;
                  },
                  child: SingleChildScrollView(
                    key: const ValueKey('inline-transcript'),
                    controller: _scroll,
                    primary: false,
                    padding: const EdgeInsets.fromLTRB(18, 8, 18, 18),
                    child: Center(
                        child: ConstrainedBox(
                            constraints: const BoxConstraints(maxWidth: 752),
                            child: SelectionArea(
                              child: Column(
                                  crossAxisAlignment:
                                      CrossAxisAlignment.stretch,
                                  children: [
                                    if (data.messages.isNotEmpty)
                                      Text(
                                          t('Recent shared messages only',
                                              '仅显示手机最近共享的消息'),
                                          style: MozeStyle.metadata(context)),
                                    for (final message in data.messages)
                                      if (message != data.messages.last ||
                                          !_replacesTail(
                                              _finishing ?? _progress.value,
                                              message))
                                        _message(
                                            message,
                                            data,
                                            (_progress.value?.busy ??
                                                        _activity?.busy) ==
                                                    true &&
                                                message == data.messages.last),
                                    if (_running)
                                      _InlineRun(
                                          key: const ValueKey('inline-live'),
                                          progress: _progress)
                                    else if (_finishing case final tail?) ...[
                                      MozePairedMessageContent(
                                        key: const ValueKey('inline-finishing'),
                                        messageId: tail.message.isEmpty
                                            ? 'live_${tail.run}'
                                            : tail.message,
                                        own: false,
                                        text: tail.text,
                                      ),
                                      Padding(
                                        padding: const EdgeInsets.only(
                                            top: MozeStyle.gap),
                                        child: _awaitingPhoneSave(
                                                _settleAttempts)
                                            ? Text(
                                                t('Waiting for the saved reply',
                                                    '等待手机同步最终回复'),
                                                style:
                                                    MozeStyle.metadata(context))
                                            : Wrap(
                                                crossAxisAlignment:
                                                    WrapCrossAlignment.center,
                                                children: [
                                                    Text(
                                                        t('Saved reply unconfirmed · preview only',
                                                            '手机未确认保存，当前为预览'),
                                                        style:
                                                            MozeStyle.metadata(
                                                                context)),
                                                    TextButton(
                                                        key: const ValueKey(
                                                            'inline-confirm-final'),
                                                        onPressed: () {
                                                          if (!_active ||
                                                              _reading ||
                                                              _finishing !=
                                                                  tail) return;
                                                          setState(() =>
                                                              _settleAttempts =
                                                                  0);
                                                          unawaited(_load());
                                                        },
                                                        child: Text(t(
                                                            'Check again',
                                                            '重新查询'))),
                                                  ]),
                                      ),
                                    ]
                                  ]),
                            ))),
                  )))),
      if (_jumpVisible)
        PositionedDirectional(
            end: 16,
            bottom: 8,
            child: Material(
                shape: const CircleBorder(),
                color: SurfaceLevel.card.colorOf(Theme.of(context).colorScheme),
                child: ElasticPress(
                    child: IconButton(
                        key: const ValueKey('inline-latest'),
                        onPressed: _bottom,
                        tooltip: t('Latest message', '回到最新消息'),
                        icon: const AppIcon(Icons.arrow_downward, size: 18))))),
    ]);
  }

  @override
  Widget build(BuildContext context) {
    if (!_active) return const SizedBox.shrink();
    final chat = _chat;
    final colors = Theme.of(context).colorScheme;
    return Material(
        key: const ValueKey('inline-phone-chat'),
        color: SurfaceLevel.page.colorOf(colors),
        child: SafeArea(
            bottom: false,
            child: LayoutBuilder(builder: (context, box) {
              final compact = box.maxHeight < 330 ||
                  box.maxWidth < 280 ||
                  MediaQuery.textScalerOf(context).scale(15) > 23;
              final showBar = box.maxHeight >= 156;
              final banner = _readError && chat != null && box.maxHeight >= 265;
              final bannerHeight = banner ? 48.0 : 0.0;
              final room = (box.maxHeight -
                      bannerHeight -
                      (showBar ? (compact ? 58 : 86) : 0) -
                      48)
                  .clamp(48.0, 1400.0);
              return Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    if (showBar) _header(compact),
                    if (banner)
                      SizedBox(
                          height: bannerHeight,
                          child: Material(
                              key: const ValueKey('inline-stale'),
                              color: colors.secondaryContainer
                                  .withValues(alpha: .40),
                              child: Row(children: [
                                const SizedBox(width: 14),
                                AppIcon(Icons.sync_problem_outlined,
                                    size: 18, color: colors.onSurfaceVariant),
                                const SizedBox(width: 8),
                                Expanded(
                                    child: Text(
                                        t('Showing last synced messages',
                                            '显示上次同步的消息'),
                                        style: MozeStyle.metadata(context),
                                        maxLines: 1,
                                        overflow: TextOverflow.ellipsis)),
                                ElasticPress(
                                    child: IconButton(
                                        tooltip: t('Retry', '重试'),
                                        onPressed: () => unawaited(_load()),
                                        icon: const AppIcon(Icons.refresh,
                                            size: 18))),
                              ]))),
                    Expanded(
                        child: chat != null
                            ? _messages(chat)
                            : _preview != null && _supported
                                ? IgnorePointer(
                                    key: const ValueKey('inline-cache-preview'),
                                    child: ExcludeFocus(
                                        child: _messages(_preview!.chat)))
                                : _readError
                                    ? _InlineNoContent(
                                        text: t('Could not open this chat.',
                                            '无法打开这条对话。'),
                                        retry: () => unawaited(_load()))
                                    : const MozeChatSkeleton()),
                    if (chat != null)
                      ConstrainedBox(
                          constraints: BoxConstraints(
                              maxHeight: (box.maxHeight -
                                      bannerHeight -
                                      (showBar ? 72 : 0))
                                  .clamp(0.0, 620.0)),
                          child: _editor(room)),
                  ]);
            })));
  }
}

class _InlineMessage extends StatelessWidget {
  const _InlineMessage({
    required this.message,
    required this.arriving,
    required this.bookmarked,
    required this.onMenu,
    required this.onQuote,
    this.onRetry,
    required this.onUseDraft,
    required this.streaming,
    required super.key,
  });
  final _RelayMessage message;
  final bool arriving, streaming, bookmarked;
  final ValueChanged<Offset> onMenu;
  final VoidCallback onQuote;
  final VoidCallback? onRetry;
  final bool Function(String) onUseDraft;

  @override
  Widget build(BuildContext context) {
    final own = message.role == 'user';
    final colors = Theme.of(context).colorScheme;
    final body = MozePairedMessageContent(
        key: ValueKey(('inline-message', message.id)),
        messageId: message.id,
        text: message.text,
        own: own,
        onUseDraft: onUseDraft);
    final menu = Builder(
        builder: (anchor) => ElasticPress(
            child: IconButton(
                key: ValueKey(('inline-menu', message.id)),
                tooltip: mozeT(context, 'Message actions', '消息操作'),
                onPressed: () {
                  final box = anchor.findRenderObject();
                  if (box is RenderBox && box.attached && box.hasSize) {
                    onMenu(box.localToGlobal(box.size.center(Offset.zero)));
                  }
                },
                icon: bookmarked
                    ? Semantics(
                        liveRegion: true,
                        label: mozeT(context, 'Phone reading position saved.',
                            '已设为手机阅读锚点。'),
                        child: const AppIcon(Icons.bookmark_added_outlined,
                            key: ValueKey('inline-bookmark-receipt'), size: 18))
                    : const AppIcon(Icons.more_horiz, size: 18),
                color: bookmarked
                    ? MozeStyle.color(context, MozeTone.active)
                    : colors.onSurfaceVariant)));
    return MozeMessageArrival(
      animate: arriving,
      child: GestureDetector(
        behavior: HitTestBehavior.translucent,
        onSecondaryTapDown: (d) => onMenu(d.globalPosition),
        onLongPressStart: (d) => onMenu(d.globalPosition),
        child: Semantics(
          label: own
              ? mozeT(context, 'You', '你')
              : mozeT(context, 'Assistant', '助手'),
          child: Padding(
            padding: EdgeInsets.symmetric(vertical: own ? 7 : 5),
            child: own
                ? LayoutBuilder(builder: (_, bounds) {
                    final narrow = bounds.maxWidth < 460;
                    return Row(
                        mainAxisAlignment: MainAxisAlignment.end,
                        children: [
                          if (bounds.maxWidth >= 160) menu,
                          Flexible(
                              child: ConstrainedBox(
                                  constraints: BoxConstraints(
                                      maxWidth: (bounds.maxWidth * (narrow ? .90 : .82))
                                          .clamp(0, 560)
                                          .toDouble()),
                                  child: DecoratedBox(
                                      decoration: ShapeDecoration(
                                          color: Color.alphaBlend(
                                              colors.primary.withValues(
                                                  alpha: colors.brightness ==
                                                          Brightness.dark
                                                      ? .18
                                                      : .09),
                                              SurfaceLevel.card
                                                  .colorOf(colors)),
                                          shape: const RoundedSuperellipseBorder(
                                              borderRadius: BorderRadius.only(
                                                  topLeft: Radius.circular(AppCorner.lg),
                                                  topRight: Radius.circular(AppCorner.lg),
                                                  bottomLeft: Radius.circular(AppCorner.lg),
                                                  bottomRight: Radius.circular(AppCorner.sm)))),
                                      child: Padding(padding: EdgeInsets.symmetric(horizontal: narrow ? 12 : 15, vertical: 9), child: body)))),
                        ]);
                  })
                : Column(
                    mainAxisSize: MainAxisSize.min,
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                        body,
                        if (!streaming && _atRelayLimit(message))
                          Text(
                              mozeT(
                                  context,
                                  'This reply may be incomplete. Check the original on your phone.',
                                  '回复可能未显示完整，全文请在手机上查看。'),
                              style: MozeStyle.metadata(context)),
                        if (!streaming)
                          Row(children: [
                            Flexible(
                                child: ChatMessageActionRow(
                                    text: message.text,
                                    onReply: onQuote,
                                    onRetry: onRetry)),
                            menu,
                          ])
                        else
                          Align(
                              alignment: AlignmentDirectional.centerStart,
                              child: menu),
                      ]),
          ),
        ),
      ),
    );
  }
}

/// Snapshots include the assistant's label but not an avatar URL. Use its
/// first grapheme and the same verified-presence indicator as local chats.
class _PhoneIdentity extends StatelessWidget {
  const _PhoneIdentity(
      {required this.name, required this.busy, required this.stale});
  final String? name;
  final bool busy, stale;
  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    final initial = name?.trim().characters.firstOrNull;
    return SizedBox.square(
      dimension: 34,
      child: Stack(children: [
        Positioned.fill(
            child: DecoratedBox(
                decoration: ShapeDecoration(
                    shape: AppShape.all(12), color: colors.secondaryContainer),
                child: Center(
                    child: initial == null
                        ? AppIcon(Icons.smartphone_outlined,
                            size: 18, color: colors.onSecondaryContainer)
                        : FittedBox(
                            child: Text(initial,
                                style: AppTextStyle.subheadline
                                    .of(context, emphasized: true)
                                    .copyWith(
                                        color:
                                            colors.onSecondaryContainer)))))),
        if (!stale)
          PositionedDirectional(
              end: 0,
              bottom: 0,
              child: MozePresenceMark(
                  key: ValueKey(busy),
                  running: busy,
                  compact: true,
                  label: busy
                      ? mozeT(context, 'Running', '运行中')
                      : mozeT(context, 'Connected', '已连接'),
                  background: SurfaceLevel.page.colorOf(colors))),
      ]),
    );
  }
}
