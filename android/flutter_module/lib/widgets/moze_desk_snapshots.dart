part of 'moze_desktop_tools.dart';

/// Only read operations are offered from a second pane or detached PTY.
/// Every poll revalidates the original device + grant. No "manual" fallback.
abstract final class MozeDeskRead {
  static bool validGrant(Map<String, Object?> status, String id, String scope,
      {String? grantId, int? now}) {
    final expiry = status['expiresAt'],
        scopes = status['scopes'],
        grant = status['grantId'];
    return status['v'] is int &&
        status['v'] == 1 &&
        status['deviceId'] == id &&
        status['connected'] == true &&
        status['delegated'] == true &&
        scopes is List &&
        scopes.every((s) => s is String) &&
        scopes.contains(scope) &&
        grant is String &&
        _uuid.hasMatch(grant) &&
        (grantId == null || grantId == grant) &&
        expiry is int &&
        expiry > (now ?? DateTime.now().millisecondsSinceEpoch);
  }

  static Future<String> lease(MozeDeskTarget target,
      {void Function(int)? onExpiry}) async {
    final id = target.deviceId;
    if (!PrimaryCore.validPeerId(id) ||
        !(target.isTerminal || target.isPhone) ||
        (target.isTerminal && !MozeDeskTarget.valid(target.sessionId))) {
      throw const FormatException();
    }
    final state = await mozeFrontendChannel
        .invokeMapMethod<String, Object?>('getPhoneAccessState')
        .timeout(_deadline);
    final peers = state?['pairedPhones'];
    if (state == null ||
        state['supported'] != true ||
        state['enabled'] != true ||
        state['tls'] != true ||
        state['devicesUnreadable'] == true ||
        peers is! List ||
        peers.length > 20 ||
        peers.where((p) => p is Map && p['id'] == id).length != 1 ||
        !peers
            .any((p) => p is Map && p['id'] == id && p['connected'] == true)) {
      throw const FormatException();
    }
    final status = await mozeFrontendChannel.invokeMapMethod<String, Object?>(
        'getPhoneRelayState', {'id': id}).timeout(_deadline);
    if (status == null ||
        !validGrant(status, id, target.isTerminal ? 'terminal' : 'chat',
            grantId: target.grantId.isEmpty ? null : target.grantId)) {
      throw const FormatException();
    }
    onExpiry?.call(status['expiresAt'] as int);
    return status['grantId'] as String;
  }

  static Future<Map<String, Object?>> _read(MozeDeskTarget target,
      bool Function() alive, void Function(int) onExpiry) async {
    if (target.kind == 'chat') {
      final result = await mozeFrontendChannel.invokeMapMethod<String, Object?>(
          'getChatSnapshot', {
        'botId': target.botId,
        'groupId': target.groupId,
        'threadId': target.threadId
      }).timeout(_deadline);
      if (!alive() ||
          result == null ||
          result['error'] != null ||
          result['threadId'] != target.threadId ||
          (result['botId'] != null && result['botId'] != target.botId) ||
          (result['groupId'] != null && result['groupId'] != target.groupId)) {
        throw const FormatException();
      }
      return result;
    }
    if (target.grantId.isEmpty) throw const FormatException();
    final grant = await lease(target, onExpiry: onExpiry);
    if (!alive()) throw const FormatException();
    final ack = await mozeFrontendChannel
        .invokeMapMethod<String, Object?>('requestPhoneRelay', {
      'id': target.deviceId,
      'kind': target.isTerminal ? 'terminal.read' : 'chat.read',
      'grantId': grant,
      'body': target.isTerminal
          ? {'sessionId': target.sessionId}
          : {'botId': target.botId, 'threadId': target.threadId},
    }).timeout(_deadline);
    final ticket = ack?['id'];
    if (!alive() ||
        ack?['v'] is! int ||
        ack?['v'] != 1 ||
        ticket is! String ||
        !_uuid.hasMatch(ticket)) {
      throw const FormatException();
    }
    final watch = Stopwatch()..start();
    while (alive() && watch.elapsed < const Duration(seconds: 8)) {
      final result = await mozeFrontendChannel.invokeMapMethod<String, Object?>(
          'readPhoneRelay',
          {'id': target.deviceId, 'requestId': ticket}).timeout(_deadline);
      if (!alive() ||
          result == null ||
          result['v'] is! int ||
          result['v'] != 1 ||
          result['body'] is! Map) {
        throw const FormatException();
      }
      if (result['status'] == 'pending') {
        await Future<void>.delayed(const Duration(milliseconds: 550));
        continue;
      }
      if (result['status'] != 'ok' ||
          watch.elapsed >= const Duration(seconds: 8)) {
        throw const FormatException();
      }
      await lease(target, onExpiry: onExpiry);
      if (!alive()) throw const FormatException();
      return Map<String, Object?>.from(result['body'] as Map);
    }
    throw TimeoutException('No relay receipt');
  }

  static Future<List<({String role, String text})>> snapshot(
      MozeDeskTarget target,
      {required bool Function() alive,
      required void Function(int) onExpiry,
      void Function(String?)? recordId}) async {
    final body = await _read(target, alive, onExpiry);
    if (!alive()) throw const FormatException();
    if (target.isTerminal) {
      final sessions = body['sessions'], text = body['text'];
      if (sessions is! List ||
          sessions.length > 16 ||
          text is! String ||
          text.length > 131072 ||
          text.contains('\u0000') ||
          sessions
                  .where((s) => s is Map && s['id'] == target.sessionId)
                  .length !=
              1 ||
          body.keys.any((k) => k != 'sessions' && k != 'text')) {
        throw const FormatException();
      }
      return [(role: 'terminal', text: text)];
    }
    final messages = body['messages'];
    if (messages is! List || (target.isPhone && messages.length > 64)) {
      throw const FormatException();
    }
    final output = <({String role, String text})>[];
    for (final message in messages) {
      if (message is! Map) throw const FormatException();
      final role = message['role'], text = message['text'];
      if ((role != 'user' && role != 'assistant') || text is! String) {
        if (target.isPhone) throw const FormatException();
        continue;
      }
      if (target.isPhone && (text.length > 32768 || text.contains('\u0000'))) {
        throw const FormatException();
      }
      if (text.isNotEmpty) {
        final id = message['id'];
        recordId?.call(id is String && MozeDeskTarget.valid(id) ? id : null);
        output.add((role: role as String, text: text));
      }
    }
    return output;
  }
}

class _Mirror extends StatefulWidget {
  const _Mirror({required this.target, this.onClose, super.key});
  final MozeDeskTarget target;
  final VoidCallback? onClose;
  @override
  State<_Mirror> createState() => _MirrorState();
}

class _MirrorState extends State<_Mirror> with WidgetsBindingObserver {
  Timer? _next, _expiry, _stale;
  List<({String role, String text})>? _rows;
  List<String> _ids = const [];
  bool _loading = false, _failed = false, _hidden = false;
  int _generation = 0;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    unawaited(_load());
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    final hidden = state == AppLifecycleState.paused ||
        state == AppLifecycleState.hidden ||
        state == AppLifecycleState.detached;
    if (_hidden == hidden) return;
    _hidden = hidden;
    if (_hidden) {
      _clear(false);
    } else {
      unawaited(_load());
    }
  }

  void _clear(bool failed) {
    _generation++;
    _next?.cancel();
    _expiry?.cancel();
    _stale?.cancel();
    if (mounted) {
      setState(() {
        _rows = null;
        _ids = const [];
        _loading = false;
        _failed = failed;
      });
    }
  }

  Future<void> _load() async {
    if (!mounted || _hidden || _loading) return;
    _loading = true;
    _next?.cancel();
    final step = ++_generation;
    bool current() => mounted && !_hidden && step == _generation;
    try {
      final ids = <String>[];
      final rows = await MozeDeskRead.snapshot(widget.target,
          alive: current,
          recordId: (id) => ids.add(id ?? 'preview:$step:${ids.length}'),
          onExpiry: (expires) {
            if (!current()) return;
            _expiry?.cancel();
            _expiry = Timer(
                Duration(
                    milliseconds:
                        expires - DateTime.now().millisecondsSinceEpoch),
                () => _clear(true));
          });
      if (!current()) return;
      setState(() {
        _rows = rows;
        _ids = ids;
        _failed = false;
        _loading = false;
      });
      if (widget.target.kind != 'chat') {
        _stale?.cancel();
        _stale = Timer(const Duration(seconds: 12), () => _clear(true));
      }
      _next = Timer(Duration(seconds: widget.target.isTerminal ? 2 : 5),
          () => unawaited(_load()));
    } catch (_) {
      if (current()) _clear(true);
    }
  }

  @override
  void dispose() {
    _next?.cancel();
    _expiry?.cancel();
    _stale?.cancel();
    WidgetsBinding.instance.removeObserver(this);
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final list = _rows;
    final target = widget.target;
    return Column(children: [
      Padding(
          padding: const EdgeInsetsDirectional.only(start: 12, end: 4),
          child: Row(children: [
            if (!target.isTerminal) ...[
              Tooltip(
                  message: mozeT(context, 'Read-only comparison', '只读对照'),
                  child: AppIcon(
                      target.isPhone
                          ? Icons.phone_android
                          : Icons.chrome_reader_mode_outlined,
                      color: Theme.of(context).colorScheme.onSurfaceVariant,
                      size: 17)),
              const SizedBox(width: 8),
            ],
            Expanded(
                child: Text(
                    target.isTerminal
                        ? mozeT(context, 'Terminal · Read only', '终端 · 只读')
                        : target.isPhone && list == null
                            ? mozeT(context, 'Phone chat', '手机对话')
                            : target.title,
                    style: MozeStyle.title(context),
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis)),
            _DeckButton(
                action: () => unawaited(_load()),
                tooltip: mozeT(context, 'Refresh', '刷新'),
                icon: Icons.refresh),
            if (widget.onClose != null)
              _DeckButton(
                  action: widget.onClose,
                  tooltip: mozeT(context, 'Close', '关闭'),
                  icon: Icons.close),
          ])),
      MozeStyle.divider(context),
      Expanded(
          child: _failed
              ? Center(
                  child: TextButton(
                      onPressed: () => unawaited(_load()),
                      child: Text(mozeT(context, 'Source unavailable · Retry',
                          '来源不可用 · 重试'))))
              : list == null
                  ? const Center(child: CircularProgressIndicator())
                  : list.isEmpty
                      ? Center(
                          child: Text(mozeT(context, 'No messages', '暂无消息')))
                      : _MirrorTranscript(
                          rows: list, ids: _ids, terminal: target.isTerminal))
    ]);
  }
}

/// Keep parallel conversations aligned at their first line when short.
/// Long conversations and PTYs keep the original virtualized tail-first
/// scrolling. No mirrored content can launch a link, image or remote action.
class _MirrorTranscript extends StatelessWidget {
  const _MirrorTranscript(
      {required this.rows, required this.ids, required this.terminal});
  final List<String> ids;
  final List<({String role, String text})> rows;
  final bool terminal;

  @override
  Widget build(BuildContext context) {
    final top = !terminal &&
        rows.length <= 8 &&
        rows.fold<int>(0, (sum, row) => sum + row.text.length) <= 6400;
    return Align(
        alignment: Alignment.topCenter,
        child: ListView.separated(
            primary: false,
            reverse: true,
            shrinkWrap: top,
            padding: EdgeInsets.all(terminal ? 14 : 16),
            separatorBuilder: (context, index) =>
                SizedBox(height: terminal ? 12 : 18),
            itemCount: rows.length,
            itemBuilder: (context, index) {
              final slot = rows.length - index - 1;
              final row = rows[slot];
              if (terminal) {
                return MozeSelectableText(row.text,
                    style: const TextStyle(
                        fontFamily: 'monospace', fontSize: 13, height: 1.45));
              }
              final user = row.role == 'user';
              final colors = Theme.of(context).colorScheme;
              // The enclosing mirror is keyed by the exact target instance
              // (including device, room and grant), not by a reusable title.
              final text = SelectionArea(
                  child: MozePairedMessageContent(
                      key: ValueKey((slot, ids[slot], row.role)),
                      messageId: ids[slot],
                      text: row.text,
                      own: user));
              return Semantics(
                container: true,
                label: user
                    ? mozeT(context, 'You', '你')
                    : mozeT(context, 'Assistant', '助手'),
                child: user
                    ? Align(
                        alignment: AlignmentDirectional.centerEnd,
                        child: Padding(
                            padding:
                                const EdgeInsetsDirectional.only(start: 24),
                            child: DecoratedBox(
                                decoration: ShapeDecoration(
                                    shape: AppShape.md,
                                    color: colors.primary.withValues(
                                        alpha:
                                            colors.brightness == Brightness.dark
                                                ? 0.18
                                                : 0.09)),
                                child: Padding(
                                    padding: const EdgeInsets.symmetric(
                                        horizontal: 14, vertical: 9),
                                    child: text))))
                    : text,
              );
            }));
  }
}
