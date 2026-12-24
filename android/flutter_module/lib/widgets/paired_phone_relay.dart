part of 'paired_phone_workspace.dart';

enum _Panel {
  chat(Icons.chat_bubble_outline, 'Chat', '会话'),
  files(Icons.folder_outlined, 'Files', '文件'),
  tasks(Icons.check_circle_outline, 'Tasks', '任务'),
  terminal(Icons.terminal, 'Terminal', '终端'),
  clipboard(Icons.content_paste, 'Clipboard', '剪贴板'),
  notices(Icons.notifications_none, 'Notifications', '通知与授权');

  const _Panel(this.icon, this.en, this.zh);
  final IconData icon;
  final String en, zh;
  String label(BuildContext context) => mozeT(context, en, zh);
  bool get canWatch => this == tasks || this == notices || this == terminal;
}

class _RelayPanel extends StatefulWidget {
  const _RelayPanel(
      {required super.key,
      required this.peer,
      required this.panel,
      required this.active,
      required this.onClose,
      required this.onRevoked,
      required this.onDelegated,
      required this.onPicker,
      this.onIndexShared,
      this.thread,
      this.initialQuery});
  final _Peer peer;
  final _Panel panel;
  final PairedPhoneRow? thread;
  final bool Function() active;
  final VoidCallback onClose;
  final ValueChanged<_Unavailable> onRevoked;
  final void Function(String grant, String scope) onDelegated;
  final ValueChanged<bool> onPicker;
  final void Function(String deviceId, String section, List<String> titles)?
      onIndexShared;
  final String? initialQuery;

  @override
  State<_RelayPanel> createState() => _RelayPanelState();
}

class _RelayPanelState extends State<_RelayPanel> {
  final _scroll = ScrollController();
  final _input = TextEditingController();
  final _query = TextEditingController();
  final _anchor = GlobalKey();
  final _composer = GlobalKey();
  int _serial = 0;
  bool _busy = false;
  bool _warning = false;
  String? _status;
  Timer? _renew, _watchNext, _watchEnd, _poll;
  bool _watch = false, _watchExpired = false;
  DateTime? _lastSnapshot;
  _Chat? _chat;
  String _original = '';
  String? _clip;
  List<_Folder> _path = [];
  List<_PhoneFile>? _files;
  _StagedFile? _upload, _download;
  List<_FeedItem>? _feed;
  _FeedItem? _notification;
  List<_Session>? _sessions;
  _Session? _session;
  String? _output;

  String t(String en, String zh) => mozeT(context, en, zh);
  bool get _active => mounted && widget.active();
  bool _valid(int serial) => _active && _serial == serial;
  bool get _composing =>
      _input.value.composing.isValid && !_input.value.composing.isCollapsed;
  bool _match(String text) =>
      text.toLowerCase().contains(_query.text.trim().toLowerCase());

  @override
  void initState() {
    super.initState();
    _query.text = widget.initialQuery ?? '';
    _renew = Timer(const Duration(minutes: 5), () {
      if (_active) widget.onClose();
    });
    _input.addListener(_inputChanged);
    unawaited(_health());
    _verifyRoster();
  }

  Timer? _monitor, _leaseEnd;
  String? _grantedId, _grantedScope;
  String? _scope(String kind) => switch (kind) {
        'chat.read' ||
        'chat.send' ||
        'chat.draft' ||
        'chat.anchor' ||
        'chat.attach' =>
          'chat',
        'file.list' || 'file.read' || 'file.write' => 'files',
        'task.list' || 'notice.list' => 'tasks',
        'terminal.read' => 'terminal',
        _ => null, // Approval decisions, terminal writes, photos, clipboard.
      };

  Future<String?> _grantFor(String kind) async {
    final scope = _scope(kind);
    if (scope == null) return null;
    final id = widget.peer.id;
    try {
      final lease = await MozeInlinePhoneController._leaseFor(id, scope: scope);
      if (!_active) throw _Unavailable.changed;
      if (_grantedId != null &&
          (lease.grant != _grantedId || scope != _grantedScope)) {
        throw _Unavailable.changed;
      }
      _grantedId = lease.grant;
      _grantedScope = scope;
      final left = lease.expiry - DateTime.now().millisecondsSinceEpoch;
      if (left <= 0) throw _Unavailable.expired;
      _leaseEnd?.cancel();
      _leaseEnd = Timer(Duration(milliseconds: left), () {
        if (_active) widget.onRevoked(_Unavailable.expired);
      });
      widget.onDelegated(lease.grant, scope);
      return lease.grant;
    } on _PhoneLink catch (reason) {
      // Manual consent is available before any persistent projection is
      // displayed. Never downgrade or replay a formerly delegated request.
      if (_grantedId == null && reason == _PhoneLink.needsGrant) return null;
      throw _Unavailable.changed;
    }
  }

  Future<bool> _sameLease(String? grant, int op) async {
    if (grant == null) return _valid(op);
    try {
      final current = await MozeInlinePhoneController._leaseFor(widget.peer.id,
          scope: _grantedScope!);
      if (current.grant == grant && grant == _grantedId) return _valid(op);
    } catch (e, st) {
          // Failure to revalidate is not a positive receipt.
          mozeLog.warn('paired_phone_relay', 'caught exception in paired_phone_relay._valid', e, st);
        }
    if (_valid(op)) widget.onRevoked(_Unavailable.changed);
    return false;
  }

  void _verifyRoster() {
    _monitor = Timer(const Duration(seconds: 5), () async {
      if (!_active) return;
      if (await _authorized() && _active) {
        unawaited(_health());
        _verifyRoster();
      }
    });
  }

  // Granting a preview never grants body access. A grant is also checked
  // before submitting a chat request, not only when the list was rendered.
  Future<bool> _authorized({bool verifyChat = false}) async {
    if (!_active) return false;
    try {
      final id = widget.peer.id;
      final peers = await _paired(lightweight: true);
      if (!_active) return false;
      if (!peers.any((p) => p.id == id)) throw _Unavailable.removed;
      if (verifyChat && widget.thread != null) {
        final snapshot = await _snapshot(id);
        if (!_active) return false;
        final old = widget.thread!;
        final matches = snapshot != null &&
            (_grantedId == null
                ? snapshot.rows.contains(old)
                : snapshot.rows.any((r) =>
                    r.kind == old.kind &&
                    r.id == old.id &&
                    r.deviceId == id &&
                    r.botId == old.botId));
        if (!matches) {
          throw _Unavailable.changed;
        }
      }
      return _active;
    } catch (error) {
      if (_active) {
        widget.onRevoked(error is _Unavailable ? error : _Unavailable.failed);
      }
      return false;
    }
  }

  @override
  void dispose() {
    _serial++;
    _monitor?.cancel();
    _leaseEnd?.cancel();
    _renew?.cancel();
    _poll?.cancel();
    _watchNext?.cancel();
    _watchEnd?.cancel();
    _scroll.dispose();
    _input.dispose();
    _query.dispose();
    super.dispose();
  }

  void _set(String? message, {bool warning = false}) {
    _status = message;
    _warning = warning;
  }

  void _finish(int op, String? value, {bool failed = false}) {
    if (!_valid(op)) return;
    setState(() {
      _busy = false;
      _set(value, warning: failed);
      if (failed) _endWatch();
    });
    if (_watch) {
      _watchNext?.cancel();
      _watchNext = Timer(const Duration(seconds: 3), () {
        if (_active && _watch) _refresh();
      });
    }
  }

  void _endWatch() {
    _watch = false;
    _watchNext?.cancel();
    _watchEnd?.cancel();
  }

  void _toggleWatch({bool expired = false}) {
    if (_watch) {
      setState(() {
        _endWatch();
        _poll?.cancel();
        _serial++;
        _busy = false;
        _watchExpired = expired;
        _set(expired
            ? t('The 60 s view ended. Refresh to see newer output.',
                '跟随已到 60 秒，当前为上次收到的快照。')
            : t('Live view stopped', '已停止跟随'));
      });
    } else if (!_busy) {
      setState(() {
        _watchExpired = false;
        _watch = true;
      });
      _watchEnd = Timer(const Duration(minutes: 1), () {
        if (_active && _watch) _toggleWatch(expired: true);
      });
      _refresh();
    }
  }

  // One in-flight operation per view. Polling fetches receipts only. The
  // original request, especially a write, is never resubmitted on timeout.
  Future<void> _request(
      String kind, _Body body, String Function(_Body) apply) async {
    if (!_active || _busy) return;
    final op = ++_serial;
    final id = widget.peer.id;
    setState(() {
      _busy = true;
      _set(t('Checking pairing…', '正在核对配对状态…'));
    });
    final String? grant;
    try {
      grant = await _grantFor(kind);
    } catch (_) {
      if (_valid(op)) widget.onRevoked(_Unavailable.changed);
      return;
    }
    if (!_valid(op) || !await _authorized(verifyChat: true) || !_valid(op)) {
      return;
    }
    final start = DateTime.now();
    final clock = Stopwatch()..start();
    bool expired() {
      final elapsed = DateTime.now().difference(start);
      return elapsed.isNegative ||
          elapsed.inSeconds >= 90 ||
          clock.elapsed.inSeconds >= 90;
    }

    void fail() => _finish(
        op,
        t('No confirmed result. Check the phone before retrying.',
            '未收到确认，请核对手机上的结果再重试。'),
        failed: true);
    try {
      final ack = _map(
          await mozeFrontendChannel.invokeMethod<Object?>('requestPhoneRelay', {
            'id': id,
            'kind': kind,
            'body': body,
            if (grant != null) 'grantId': grant
          }).timeout(_deadline),
          {'v', 'id'});
      if (!_valid(op)) return;
      final ticket = ack['id'];
      if (ack['v'] is! int ||
          ack['v'] != 1 ||
          ticket is! String ||
          !_ticketPattern.hasMatch(ticket)) {
        _invalid();
      }
      setState(() => _set(grant == null
          ? t('Waiting for phone approval · 90 s limit', '等待手机确认 · 90 秒内有效')
          : t('Syncing with phone…', '正在与手机同步…')));
      Future<void> poll() async {
        if (!_valid(op)) return;
        if (expired()) return fail();
        try {
          final waiting = Stopwatch()..start();
          final answer = _map(
              await mozeFrontendChannel.invokeMethod<Object?>('readPhoneRelay',
                  {'id': id, 'requestId': ticket}).timeout(_deadline),
              {'v', 'status', 'body'});
          if (!_valid(op)) return;
          if (expired()) return fail();
          if (answer['v'] is! int ||
              answer['v'] != 1 ||
              answer['body'] is! Map) {
            _invalid();
          }
          switch (answer['status']) {
            case 'pending':
              // A native long wait already throttles; pace old companions
              // only when they return an immediate pending receipt.
              _poll = Timer(
                  waiting.elapsedMilliseconds < 100
                      ? const Duration(milliseconds: 650)
                      : Duration.zero,
                  poll);
              return;
            case 'ok':
              if (!await _authorized(verifyChat: true) || !_valid(op)) return;
              if (!await _sameLease(grant, op)) return;
              if (expired()) return fail();
              final status =
                  apply(Map<String, Object?>.from(answer['body'] as Map));
              _finish(op, status);
              return;
            case 'denied':
              _finish(op, t('Declined on the phone', '手机已拒绝'), failed: true);
              return;
            case 'expired':
              _finish(
                  op,
                  t('Request expired. Check the phone before retrying.',
                      '请求已过期，请核对手机状态。'),
                  failed: true);
              return;
            case 'failed':
              _finish(
                  op,
                  t('Phone action failed. Check the selected item and refresh.',
                      '操作失败，请核对手机上的内容并刷新。'),
                  failed: true);
              return;
            default:
              _invalid();
          }
        } catch (_) {
          fail();
        }
      }

      await poll();
    } catch (_) {
      fail();
    }
  }

  void _refresh() {
    switch (widget.panel) {
      case _Panel.tasks:
      case _Panel.notices:
        _loadFeed();
      case _Panel.terminal:
        _readTerminal(_session);
      case _Panel.files:
        _browse(_path);
      case _Panel.chat:
        _loadChat();
      case _Panel.clipboard:
        _readClipboard();
    }
  }

  Future<void> _local(Future<String? Function()> Function() work) async {
    if (!_active || _busy) return;
    final op = ++_serial;
    setState(() {
      _busy = true;
      _set(null);
    });
    if (!await _authorized() || !_valid(op)) return;
    try {
      final apply = await work();
      if (_valid(op) && await _authorized() && _valid(op)) _finish(op, apply());
    } catch (_) {
      if (_valid(op)) {
        _finish(
            op,
            t('Could not use that file or text. Check its size and format.',
                '无法处理该文件或文字，请检查大小和格式。'),
            failed: true);
      }
    }
  }

  _Body get _room =>
      {'botId': widget.thread!.botId!, 'threadId': widget.thread!.id};
  void _loadChat() {
    final initial = _input.value;
    final preserve = _chat != null && (initial.text != _original || _composing);
    _request('chat.read', _room, (raw) {
      final chat = _chatResult(raw);
      final keep = preserve || initial != _input.value || _composing;
      _chat = chat;
      _original = chat.draft;
      if (!keep) {
        _input.value = TextEditingValue(
            text: _original,
            selection: TextSelection.collapsed(offset: _original.length));
      }
      if (chat.anchor != null) _reveal(_anchor);
      return keep
          ? t('Local edit kept. Compare the phone draft before saving.',
              '已保留当前编辑，保存前请核对手机草稿。')
          : t('Chat received', '已接续手机会话');
    });
  }

  void _reveal(GlobalKey key) {
    WidgetsBinding.instance.addPostFrameCallback((_) {
      final target = key.currentContext;
      if (_active && target == null && key == _composer && _scroll.hasClients) {
        _scroll.jumpTo(_scroll.position.maxScrollExtent);
        WidgetsBinding.instance.addPostFrameCallback((_) {
          final next = key.currentContext;
          if (_active && next != null) {
            Scrollable.ensureVisible(next, alignment: .2);
          }
        });
        return;
      }
      if (_active && target != null) {
        Scrollable.ensureVisible(target, alignment: .2);
      }
    });
  }

  void _resumeFrom(_RelayMessage message) {
    if (_chat?.messages.contains(message) != true) return;
    _request('chat.anchor', {..._room, 'messageId': message.id}, (body) {
      _receipt(body, 'saved');
      final previous = _chat!;
      _chat = (
        title: previous.title,
        messages: previous.messages,
        draft: previous.draft,
        attachmentNames: previous.attachmentNames,
        anchor: message.id
      );
      return t('Reading position saved on phone', '手机阅读位置已更新');
    });
  }

  void _pickFile() {
    _local(() async {
      widget.onPicker(true);
      try {
        final raw = await mozeFrontendChannel
            .invokeMethod<Object?>('pickPhoneRelayFile');
        final file = raw == null ? null : _fileBytes(raw);
        return () {
          _upload = file;
          return null;
        };
      } finally {
        if (mounted) widget.onPicker(false);
      }
    });
  }

  void _attach(_StagedFile file) {
    if (_upload != file || _chat == null) return;
    _request('chat.attach', {..._room, 'name': file.name, 'data': file.data},
        (body) {
      _receipt(body, 'saved');
      _upload = null;
      return t('Attachment saved to phone draft. Open it on the phone to send.',
          '附件已加入手机草稿，请在手机打开并发送。');
    });
  }

  void _submitChat(bool send) {
    if (_composing) return;
    final value = _input.text;
    if (!_fits(value, 8192) || (send && value.trim().isEmpty)) return;
    _request(send ? 'chat.send' : 'chat.draft', {
      ..._room,
      'text': value,
      if (!send) 'expectedDraft': _original
    }, (body) {
      _receipt(body, send ? 'accepted' : 'saved');
      if (send) {
        if (_input.text == value && !_composing) _input.clear();
        return t('Sent. Refresh to see the reply.', '已发送，刷新可查看回复。');
      }
      _original = value;
      return t('Draft saved on the phone', '草稿已存到手机');
    });
  }

  void _readClipboard() {
    _request('clipboard.read', {}, (body) {
      _clip = _plain(_map(body, {'text'})['text'], 16384);
      return t(
          'Preview received · Mac clipboard unchanged', '已接收预览，Mac 剪贴板保留原内容');
    });
  }

  void _pastePreview() {
    final previous = _input.value;
    if (_composing) return;
    _local(() async {
      final value = _plain(
          (await Clipboard.getData(Clipboard.kTextPlain))?.text,
          widget.panel == _Panel.clipboard ? 16384 : 8192);
      return () {
        if (previous != _input.value || _composing) {
          return t('Input changed', '输入内容已变化');
        }
        final selection = previous.selection.isValid
            ? previous.selection
            : TextSelection.collapsed(offset: previous.text.length);
        final text =
            previous.text.replaceRange(selection.start, selection.end, value);
        _input.value = TextEditingValue(
            text: text,
            selection: TextSelection.collapsed(
                offset: selection.start + value.length));
        return t('Preview before sending', '请核对发送内容');
      };
    });
  }

  void _index(String section, Iterable<String> labels) {
    if (!_active) return;
    final titles = labels.where((s) => s.trim().isNotEmpty).toSet().take(40);
    widget.onIndexShared
        ?.call(widget.peer.id, section, List.unmodifiable(titles));
  }

  void _browse(List<_Folder> path) {
    if (_upload != null || _busy) return;
    if (path.isEmpty) _index('files', const []);
    _request('file.list', {if (path.isNotEmpty) 'folderId': path.last.id},
        (body) {
      final entries = _fileResult(body);
      if (body.containsKey('truncated') && body['truncated'] is! bool) {
        _invalid();
      }
      _truncated = body['truncated'] == true;
      if (path.isEmpty) _index('files', entries.map((item) => item.name));
      if (_files != null && _path.lastOrNull?.id != path.lastOrNull?.id) {
        _query.clear();
      }
      _files = entries;
      _path = path;
      _download = null;
      return t('${entries.length} items', '${entries.length} 项');
    });
  }

  void _retrieve(_PhoneFile item) {
    _request('file.read', {'fileId': item.id}, (body) {
      final data = _fileBytes(body);
      if (data.name != item.name ||
          (item.size != null && data.size != item.size)) {
        _invalid();
      }
      _download = data;
      return t('Ready to save to Mac', '文件已就绪，请选择 Mac 保存位置');
    });
  }

  void _capture() {
    if (_download != null || _upload != null) return;
    _request('photo.capture', {}, (body) {
      final photo = _fileBytes(body);
      final bytes = base64Decode(photo.data);
      if (!RegExp(r'\.jpe?g$', caseSensitive: false).hasMatch(photo.name) ||
          bytes.length < 5 ||
          bytes[0] != 255 ||
          bytes[1] != 216 ||
          bytes[2] != 255 ||
          bytes[bytes.length - 2] != 255 ||
          bytes.last != 217) {
        _invalid();
      }
      _download = photo;
      return t('Photo received. Choose where to save it.', '照片已收到，请选择保存位置。');
    });
  }

  void _sendFile(_StagedFile file) {
    _request('file.write', {
      if (_path.isNotEmpty) 'folderId': _path.last.id,
      'name': file.name,
      'data': file.data
    }, (body) {
      if (_map(body, {'name', 'saved'})['saved'] != true) _invalid();
      final name = _filename(body['name']);
      _upload = null;
      return t('Saved on phone: $name', '手机已保存：$name');
    });
  }

  void _loadFeed() {
    final notices = widget.panel == _Panel.notices;
    if (!notices) _index('tasks', const []);
    _request(notices ? 'notice.list' : 'task.list', {}, (body) {
      final next = _feedResult(body, notices: notices);
      if (!notices) _index('tasks', next.map((item) => item.title));
      final old = _feed;
      if (_watch && old != null) {
        final change = next
            .where((item) => notices
                ? (item.state == 'approval' || item.state == 'new') &&
                    !old.contains(item)
                : item.state == 'idle' &&
                    old.any((prev) =>
                        prev.id == item.id && prev.state == 'running'))
            .firstOrNull;
        if (change != null) _notification = change;
      }
      if (!next.contains(_notification)) _notification = null;
      _feed = next;
      _lastSnapshot = DateTime.now();
      return t('${next.length} items received', '已接收 ${next.length} 项');
    });
  }

  void _decide(_FeedItem item, bool allow) {
    if (_watch || item.state != 'approval' || _feed?.contains(item) != true) {
      return;
    }
    _request('notice.decide', {
      'botId': item.bot!,
      'threadId': item.thread!,
      'requestId': item.id,
      'decision': allow ? 'allow' : 'deny',
      if (item.hash != null) 'reviewedSha256': item.hash
    }, (body) {
      _receipt(body, 'accepted');
      _feed = _feed?.where((row) => row != item).toList();
      _notification = null;
      return t('Decision confirmed on phone', '手机已确认本次决定');
    });
  }

  void _readTerminal(_Session? target) {
    if (_session != target && _input.text.isNotEmpty) {
      setState(() => _set(
          t('Clear this input before switching terminals.', '请清空当前输入再切换终端。'),
          warning: true));
      return;
    }
    _request('terminal.read', {if (target != null) 'sessionId': target.id},
        (body) {
      final sessions = _rows(_map(body, {'sessions', 'text'})['sessions'],
          {'id', 'label'}, (m, id) => (id: id, label: _label(m['label'])));
      final selected = sessions.where((s) => s.id == target?.id).firstOrNull;
      if (target != null && selected == null) _invalid();
      final text = target == null ? null : _plain(body['text'], 131072);
      _sessions = sessions;
      _session = selected;
      _output = text;
      _lastSnapshot = DateTime.now();
      return t('Terminal snapshot received', '已接收终端快照');
    });
  }

  bool? _connected;
  bool _checking = false;
  Future<void> _health() async {
    if (_checking || !_active) return;
    _checking = true;
    bool? status;
    try {
      final response = _map(
          await mozeFrontendChannel.invokeMethod<Object?>(
              'getPhoneRelayState', {'id': widget.peer.id}).timeout(_deadline),
          {
            'v',
            'deviceId',
            'connected',
            'paired',
            'delegated',
            'grantId',
            'expiresAt',
            'progress',
            'scopes'
          });
      if (response['v'] is! int ||
          response['v'] != 1 ||
          response['deviceId'] != widget.peer.id) {
        _invalid();
      }
      if (_grantedId != null &&
          MozeInlinePhoneController._parseLease(
                      widget.peer.id, response, _grantedScope!)
                  .grant !=
              _grantedId) {
        throw _Unavailable.changed;
      }
      status = response['connected'] as bool;
    } catch (_) {
      status = null;
    } finally {
      _checking = false;
    }
    if (!_active) return;
    if (_grantedId != null && status != true) {
      widget.onRevoked(_Unavailable.changed);
      return;
    }
    if (_watch && status != true && !_busy) _toggleWatch();
    if (_connected == true && status != true) {
      _index('files', const []);
      _index('tasks', const []);
    }
    if (_connected != status) setState(() => _connected = status);
  }

  Widget _button(String id, String title, VoidCallback? action,
      {bool primary = false, bool stop = false}) {
    final key = ValueKey('relay-$id');
    final callback = (_busy || _watch) && !stop ? null : action;
    return primary
        ? FilledButton(key: key, onPressed: callback, child: Text(title))
        : TextButton(key: key, onPressed: callback, child: Text(title));
  }

  Widget _editor(String label, {int limit = 8192, bool terminal = false}) {
    final tooLong = !_fits(_input.text, limit);
    return TextField(
      key: const ValueKey('relay-editor'),
      controller: _input,
      minLines: 1,
      maxLines: terminal ? 1 : 6,
      readOnly: _busy && widget.panel != _Panel.chat,
      autocorrect: !terminal,
      enableSuggestions: !terminal,
      decoration: InputDecoration(
        labelText: label,
        errorText: tooLong
            ? t('Limit: ${limit ~/ 1024} KiB', '上限 ${limit ~/ 1024} KiB')
            : null,
      ),
    );
  }

  Widget _searchBox() => MozeSearchField(
      controller: _query,
      hint: t('Search these results', '搜索当前列表'),
      onChanged: (_) => setState(() {}));

  Widget _reading(String text, {bool terminal = false}) => SettingsGroup(
        child: Padding(
          padding: const EdgeInsets.all(MozeStyle.inset),
          child: MozeSelectableText(text.isEmpty ? t('Empty', '空') : text,
              style: terminal
                  ? Theme.of(context)
                      .textTheme
                      .bodyMedium
                      ?.copyWith(fontFamily: 'monospace')
                  : null),
        ),
      );

  List<Widget> _conversation() {
    final chat = _chat;
    if (chat == null) {
      return [
        MozeSectionHeader(widget.thread!.title),
        MozeActionRow(children: [
          _button('read-chat', t('Request chat & draft', '接续对话和草稿'), _loadChat,
              primary: true)
        ]),
      ];
    }
    final upload = _upload;
    final usable = _fits(_input.text, 8192) && !_composing;
    return [
      MozeSectionHeader(chat.title.isEmpty ? widget.thread!.title : chat.title),
      MozeActionRow(children: [
        _button('read-chat', t('Refresh', '刷新'), _loadChat),
        if (chat.anchor != null)
          _button('anchor', t('Last read on phone', '手机阅读位置'),
              () => _reveal(_anchor)),
        _button('compose', t('Reply', '回复'), () => _reveal(_composer)),
      ]),
      if (chat.messages.isEmpty)
        MozeFeedback(title: t('No recent text messages', '近期没有文字消息')),
      if (chat.messages.isNotEmpty)
        Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
          for (final m in chat.messages)
            Padding(
              key: m.id == chat.anchor ? _anchor : ValueKey(m.id),
              padding: const EdgeInsets.symmetric(vertical: MozeStyle.gap),
              child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Row(children: [
                      Expanded(
                          child: MozeStatusLabel(
                              m.role == 'user'
                                  ? t('You', '你')
                                  : t('Assistant', '助手'),
                              tone: m.id == chat.anchor
                                  ? MozeTone.active
                                  : MozeTone.neutral,
                              detail: m.id == chat.anchor
                                  ? t('Last read on phone', '手机阅读位置')
                                  : null)),
                      IconButton(
                          key: ValueKey(('relay-resume', m.id)),
                          tooltip: t('Resume here on phone', '在手机从这里继续'),
                          onPressed: _busy || m.id == chat.anchor
                              ? null
                              : () => _resumeFrom(m),
                          icon: const AppIcon(Icons.smartphone_outlined,
                              size: MozeStyle.iconSize)),
                    ]),
                    const SizedBox(height: 4),
                    MozeSelectableText(m.text),
                  ]),
            ),
        ]),
      if (_original.isNotEmpty && _input.text != _original) ...[
        MozeSectionHeader(t('Draft on phone', '手机草稿')),
        _reading(_original),
      ],
      Padding(
          key: _composer,
          padding: const EdgeInsets.symmetric(vertical: MozeStyle.gap),
          child: _editor(t('Continue this conversation', '继续对话'))),
      if (upload != null) ...[
        MozeSettingRow(
            title: upload.name,
            subtitle: '${upload.size} B',
            icon: Icons.attach_file),
        MozeActionRow(children: [
          _button('discard-file', t('Remove', '移除'),
              () => setState(() => _upload = null)),
          _button('attach', t('Add to phone chat draft', '添加到手机对话草稿'),
              () => _attach(upload),
              primary: true)
        ]),
      ],
      MozeActionRow(children: [
        _button('paste', t('Paste', '粘贴'), _composing ? null : _pastePreview),
        if (upload == null)
          _button('pick-chat', t('Attach file…', '添加附件…'),
              _composing ? null : _pickFile),
        _button(
            'save-draft',
            t('Save draft on phone', '保存手机草稿'),
            usable && _input.text != _original
                ? () => _submitChat(false)
                : null),
        _button(
            'send',
            t('Send text via phone', '通过手机发送文字'),
            upload == null && usable && _input.text.trim().isNotEmpty
                ? () => _submitChat(true)
                : null,
            primary: true),
      ]),
      if (_busy) MozeStatusLabel(t('Waiting for phone approval', '等待手机确认')),
    ];
  }

  List<Widget> _clipboard() {
    final clip = _clip;
    final value = _input.text;
    return [
      MozeSectionHeader(t('Mac → Phone', 'Mac → 手机')),
      _editor(t('Text to share', '待分享文字'), limit: 16384),
      MozeActionRow(children: [
        _button('paste', t('Paste to preview', '粘贴预览'),
            _composing ? null : _pastePreview),
        _button(
            'offer',
            t('Send to phone', '发送到手机'),
            _composing || value.trim().isEmpty || !_fits(value, 16384)
                ? null
                : () {
                    _request('clipboard.offer', {'text': value}, (body) {
                      _receipt(body, 'accepted');
                      return t('Text copied on phone', '已写入手机剪贴板');
                    });
                  },
            primary: true),
      ]),
      MozeSectionHeader(t('Phone → Mac', '手机 → Mac'), divider: true),
      MozeActionRow(children: [
        _button('read-clipboard', t('Request preview', '请求预览'), _readClipboard),
        if (clip != null)
          _button(
              'copy',
              t('Copy to Mac', '复制到 Mac'),
              () => _local(() async {
                    await Clipboard.setData(ClipboardData(text: clip));
                    return () => t('Copied to Mac', '已复制到 Mac');
                  })),
      ]),
      if (clip != null) _reading(clip),
    ];
  }

  Widget _drop() {
    return MozeComposerDropTarget(
      scope: (widget.peer.id, _path.lastOrNull?.id, _serial),
      stageForPhone: true,
      enabled: !_busy && _upload == null,
      isCurrent: () async =>
          _active && !_busy && _upload == null && await _authorized(),
      onFailure: () {
        if (_active) {
          setState(() => _set(
              t('Choose a single file up to 256 KiB.', '请选择一个不超过 256 KiB 的文件。'),
              warning: true));
        }
      },
      onFiles: (items) {
        if (!_active || _busy || _upload != null) return;
        try {
          final file = _fileBytes(items.single);
          setState(() {
            _upload = file;
            _set(null);
          });
        } catch (_) {
          setState(
              () => _set(t('Unsupported file', '文件格式或大小不符合要求'), warning: true));
        }
      },
      child: SettingsGroup(
          child: MozeSettingRow(
        key: const ValueKey('relay-pick'),
        title: t('Choose or drop a file here', '选择文件或拖到这里'),
        icon: Icons.file_upload_outlined,
        subtitle: t('One file · up to 256 KiB', '单文件 · 上限 256 KiB'),
        enabled: !_busy,
        onTap: _pickFile,
      )),
    );
  }

  bool _truncated = false;
  List<Widget> _folder() {
    final upload = _upload;
    final download = _download;
    final files = _files?.where((item) => _match(item.name)).toList();
    return [
      MozeSectionHeader([
        t('Workspace', '工作区'),
        ..._path.map((item) => item.name)
      ].join(' › ')),
      if (upload != null) ...[
        MozeSettingRow(
            title: upload.name,
            subtitle: '${upload.size} B',
            icon: Icons.insert_drive_file_outlined),
        MozeActionRow(children: [
          _button('discard-file', t('Remove', '移除'),
              () => setState(() => _upload = null)),
          _button('upload', t('Upload here', '上传到此处'), () => _sendFile(upload),
              primary: true),
        ]),
      ] else ...[
        _drop(),
        MozeActionRow(children: [
          if (_path.isNotEmpty)
            _button('root', t('Root', '根目录'), () => _browse([])),
          if (_path.length > 1)
            _button('up', t('Parent folder', '上一级'),
                () => _browse(_path.sublist(0, _path.length - 1))),
          _button(
              'browse',
              files == null ? t('Browse files', '浏览文件') : t('Refresh', '刷新'),
              () => _browse(_path),
              primary: files == null),
          if (download == null)
            _button('camera', t('Request phone photo', '从手机拍照'), _capture),
        ]),
      ],
      if (download != null) ...[
        MozeSettingRow(
            title: download.name,
            subtitle: '${download.size} B',
            icon: Icons.download_outlined),
        MozeActionRow(children: [
          _button(
              'save-file',
              t('Save to Mac…', '存到 Mac…'),
              () => _local(() async {
                    final saved = await mozeFrontendChannel.invokeMethod<bool>(
                        'savePhoneRelayFile',
                        {'name': download.name, 'data': download.data});
                    return () {
                      if (saved != true) return t('Save cancelled', '已取消保存');
                      _download = null;
                      return t('Saved on Mac', '已保存至 Mac');
                    };
                  }),
              primary: true),
          _button('discard-download', t('Dismiss', '关闭'),
              () => setState(() => _download = null)),
        ]),
      ],
      if (files != null) ...[
        _searchBox(),
        const SizedBox(height: MozeStyle.gap),
        if (_truncated)
          MozeFeedback(
              title: t(
                  'Partial list · 256 KiB per file, 128 items per folder. Some folders may be unavailable.',
                  '列表不完整：单文件上限 256 KiB，每层最多 128 项，过深或不可访问的目录会略过。')),
        if (files.isEmpty && !_truncated)
          MozeFeedback(title: t('No matching files', '没有匹配的文件')),
        for (final item in files)
          MozeSettingRow(
              key: ValueKey(('relay-file', item.id)),
              enabled: !_busy && upload == null,
              title: item.name,
              icon: item.directory
                  ? Icons.folder_outlined
                  : Icons.insert_drive_file_outlined,
              subtitle: item.directory
                  ? t('Folder', '文件夹')
                  : item.size == null
                      ? null
                      : '${item.size} B',
              onTap: () => item.directory
                  ? _browse([..._path, (name: item.name, id: item.id)])
                  : _retrieve(item)),
      ],
    ];
  }

  List<Widget> _terminal() {
    final sessions = _sessions;
    final session = _session;
    final text = _input.text;
    final valid = !_composing &&
        text.trim().isNotEmpty &&
        _fits(text, 8192) &&
        !_unsafe.hasMatch(text);
    return [
      MozeActionRow(children: [
        _button('sessions', t('List phone terminals', '查看手机终端'),
            () => _readTerminal(null)),
        if (session != null)
          _button('output', t('Refresh output', '刷新输出'),
              () => _readTerminal(session)),
        if (session != null &&
            Theme.of(context).platform == TargetPlatform.macOS)
          IconButton(
              key: const ValueKey('relay-detach-terminal'),
              tooltip: t('Open in a separate window', '在独立窗口打开'),
              icon: const AppIcon(Icons.open_in_new, size: 18),
              onPressed: _busy || !_active
                  ? null
                  : () => mozeOpenDetached(
                      context,
                      MozeDeskTarget.terminal(
                          deviceId: widget.peer.id, sessionId: session.id))),
      ]),
      if (sessions != null && sessions.isEmpty)
        MozeFeedback(title: t('No running terminals', '暂无运行中的终端')),
      for (final item in sessions ?? const <_Session>[])
        MozeSettingRow(
            key: ValueKey(('relay-session', item.id)),
            title: item.label,
            selected: session?.id == item.id,
            icon: Icons.terminal,
            enabled: !_busy && !_watch,
            onTap: () => _readTerminal(item)),
      if (session != null) ...[
        MozeSectionHeader(
            t('Recent output · ${session.label}', '最近输出 · ${session.label}')),
        ConstrainedBox(
            constraints: const BoxConstraints(maxHeight: 320),
            child: SingleChildScrollView(
                reverse: true,
                primary: false,
                child: _reading(_output ?? '', terminal: true))),
        const SizedBox(height: MozeStyle.gap),
        _editor(t('Text only · no Return key', '仅发送文字，不附加回车'), terminal: true),
        MozeActionRow(children: [
          _button(
              'input',
              t('Request input', '请求输入'),
              valid
                  ? () {
                      _request('terminal.input',
                          {'sessionId': session.id, 'text': text}, (body) {
                        _receipt(body, 'accepted');
                        if (_input.text == text && !_composing) _input.clear();
                        return t('Input confirmed on phone', '手机已确认输入');
                      });
                    }
                  : null,
              primary: true),
        ]),
      ],
    ];
  }

  String _state(String raw) => switch (raw) {
        'idle' => t('Idle', '空闲'),
        'running' => t('Running', '运行中'),
        'new' => t('New', '未读'),
        'read' => t('Read', '已读'),
        'approval' => t('Approval needed', '等待授权'),
        _ => raw,
      };
  List<Widget> _activity() {
    final notices = widget.panel == _Panel.notices;
    final results = _feed
        ?.where((item) => _match('${item.title} ${_state(item.state)}'))
        .toList();
    final notification = _notification;
    return [
      MozeActionRow(children: [
        _button(
            'feed',
            notices
                ? t('Request notifications', '获取通知')
                : t('Request tasks', '获取任务'),
            _loadFeed,
            primary: results == null),
      ]),
      if (notification != null)
        SettingsGroup(
            child: MozeSettingRow(
          title: notification.title,
          icon: Icons.notifications_none,
          subtitle: _state(notification.state),
          onTap: () {
            if (_watch) _toggleWatch();
            setState(() {
              _query.text = notification.title;
              _notification = null;
            });
          },
        )),
      if (results != null) ...[
        _searchBox(),
        const SizedBox(height: MozeStyle.gap),
        if (results.isEmpty)
          MozeFeedback(title: t('No matching items', '暂无匹配内容')),
        for (final item in results)
          SettingsGroup(
              first: item == results.first,
              last: item == results.last,
              child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    if (item != results.first)
                      MozeStyle.divider(context,
                          indent: MozeStyle.rowTextStart),
                    MozeSettingRow(
                      title: item.title.isEmpty
                          ? t('Untitled', '未命名')
                          : item.title,
                      subtitle: _state(item.state),
                      icon: notices
                          ? Icons.notifications_none
                          : Icons.check_circle_outline,
                    ),
                    if (notices && item.state == 'approval')
                      Padding(
                          padding: const EdgeInsets.symmetric(
                              horizontal: MozeStyle.inset),
                          child: MozeActionRow(children: [
                            _button(
                                'deny-${item.id}',
                                t('Request denial', '请求拒绝'),
                                () => _decide(item, false)),
                            _button(
                                'allow-${item.id}',
                                t('Review on phone', '在手机确认授权'),
                                () => _decide(item, true)),
                          ])),
                  ])),
      ],
    ];
  }

  void _inputChanged() {
    if (_active) setState(() {});
  }

  @override
  Widget build(BuildContext context) {
    final panel = widget.panel;
    final name = widget.peer.name;
    final id = widget.peer.id;
    final suffix = id.substring(id.length > 6 ? id.length - 6 : 0);
    final status = _status;
    return ListView(
      controller: _scroll,
      primary: false,
      padding: const EdgeInsets.all(MozeStyle.gutter),
      key: ValueKey(('relay-body', id, panel.name)),
      children: [
        Row(children: [
          IconButton(
              key: const ValueKey('relay-close'),
              tooltip: t('Back to phone', '返回手机工作区'),
              icon: const AppIcon(Icons.arrow_back),
              onPressed: widget.onClose),
          Expanded(child: MozeSectionHeader(panel.label(context))),
          IconButton(
              key: const ValueKey('relay-recheck'),
              tooltip: t('Check connection', '检查连接'),
              icon: const AppIcon(Icons.refresh),
              onPressed: _busy ? null : _health),
        ]),
        MozeStatusLabel('${name.isEmpty ? t("Phone", "手机") : name} · $suffix',
            icon: Icons.smartphone_outlined,
            detail: switch (_connected) {
              true => t('Relay connected', '接力已连接'),
              false => t('Open Moze relay on phone', '请在手机打开接力页'),
              null => t('Connection unverified', '连接待核验'),
            }),
        MozeActionRow(children: [
          if (panel.canWatch && (panel != _Panel.terminal || _session != null))
            _button(
                'watch',
                _watch
                    ? t('Stop live view', '停止跟随')
                    : _watchExpired
                        ? t('Resume for 60 s', '继续跟随 60 秒')
                        : t('Watch for 60 s', '跟随 60 秒'),
                () => _toggleWatch(),
                stop: _watch),
        ]),
        if (_lastSnapshot case final time? when panel.canWatch)
          Text(t('Last update · ${time.toIso8601String().substring(11, 19)}',
              '上次更新 · ${time.toIso8601String().substring(11, 19)}'),
              style: MozeStyle.metadata(context)),
        if (_watch)
          MozeStatusLabel(
              t('Read-only · authorize live updates on the phone.',
                  '只读跟随，需在手机授权。'),
              tone: MozeTone.active),
        Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          if (_busy) const LinearProgressIndicator(),
          if (status != null)
            Semantics(
                liveRegion: true,
                child: MozeStatusLabel(status,
                    icon: _warning ? Icons.info_outline : null,
                    tone: _warning ? MozeTone.attention : MozeTone.neutral)),
        ]),
        const SizedBox(height: MozeStyle.gap),
        ...switch (panel) {
          _Panel.files => _folder(),
          _Panel.chat => _conversation(),
          _Panel.terminal => _terminal(),
          _Panel.clipboard => _clipboard(),
          _Panel.tasks || _Panel.notices => _activity(),
        },
      ],
    );
  }
}
