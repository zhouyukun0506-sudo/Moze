import 'dart:async';
import 'dart:convert';

import 'package:fl_clash/ui/typography.dart';
import 'package:flutter/foundation.dart' show defaultTargetPlatform;
import 'package:flutter/services.dart' show PlatformException;
import 'package:material_ui/material_ui.dart';

import '../app_icon.dart';
import '../core/moze_bridge.dart';
import '../primary_core.dart';
import '../workspace_scope.dart';
import 'moze_product_components.dart';
import 'moze_product_motion.dart';
import 'phone_collaboration.dart';
import 'phone_share_photos.dart';
import '../core/moze_diagnostics_log.dart';

typedef PhoneRelayApproval = Future<Map> Function(
    String macId, String requestId, String kind, Map<String, Object?> body);

/// One foreground visit to one paired Mac. Opening this page permits polling,
/// not execution. Native code owns the credential and the immutable lease.
class PhoneRelayPage extends StatefulWidget {
  const PhoneRelayPage({
    required this.computer,
    required this.onApprove,
    this.onClose,
    super.key,
  });

  final Map<String, Object?> computer;
  final PhoneRelayApproval onApprove;
  final VoidCallback? onClose;

  @override
  State<PhoneRelayPage> createState() => _PhoneRelayPageState();
}

enum _End { closed, changed, expired, incompatible, uncertain, cleared }

enum _Outcome { ok, denied, failed }

final _identifier = RegExp(r'^[A-Za-z0-9_-]{1,128}$');
final _leaseId = RegExp(
    r'^[a-fA-F\d]{8}-[a-fA-F\d]{4}-4[a-fA-F\d]{3}-[89abAB][a-fA-F\d]{3}-[a-fA-F\d]{12}$');
final _invisible = RegExp(
    r'[\x00-\x08\x0b-\x1f\x7f-\x9f\u061c\u200b\u200e\u200f\u2028-\u202e\u2066-\u2069\ufeff]');

String _visible(String value) => value.replaceAllMapped(_invisible,
    (m) => '\\u${m[0]!.codeUnitAt(0).toRadixString(16).padLeft(4, '0')}');

// Keep the disclosure and the dispatch allowlist in one place. Unknown fields
// cannot affect an operation without being explicitly included in its review.
const _fields = <String, List<String>>{
  'chat.read': ['botId', 'threadId'],
  'chat.anchor': ['botId', 'threadId', 'messageId'],
  'chat.attach': ['botId', 'threadId', 'name', 'data'],
  'chat.draft': ['botId', 'threadId', 'expectedDraft', 'text'],
  'chat.send': ['botId', 'threadId', 'text', 'clientId?'],
  'photo.recent': [],
  'chat.photo': ['botId', 'threadId', 'photoId', 'text', 'clientId'],
  'chat.file': ['botId', 'threadId', 'name', 'data', 'text', 'clientId'],
  'search.read': ['query'],
  'file.list': ['folderId?'],
  'file.read': ['fileId'],
  'file.write': ['folderId?', 'name', 'data'],
  'clipboard.offer': ['text'],
  'clipboard.read': [],
  'photo.capture': [],
  'task.list': [],
  'terminal.read': ['sessionId?'],
  'terminal.input': ['sessionId', 'text'],
  'notice.list': [],
  'notice.decide': [
    'botId',
    'threadId',
    'requestId',
    'decision',
    'reviewedSha256?'
  ],
};

class _Request {
  const _Request(this.id, this.kind, this.body, this.lifetime, this.fileBytes,
      this.fileLabel);

  final String id;
  final String kind;
  final Map<String, String> body;
  final Duration lifetime;
  final int? fileBytes;
  final String? fileLabel;
  bool get unresolvedFile =>
      fileLabel == null &&
      (kind == 'file.read' || body.containsKey('folderId'));
  bool get canMirror =>
      const {'task.list', 'notice.list', 'terminal.read'}.contains(kind);
  bool matches(_Request other) =>
      canMirror &&
      kind == other.kind &&
      body['sessionId'] == other.body['sessionId'];

  factory _Request.parse(Object? value) {
    if (value is! Map ||
        value.length != (value.containsKey('fileLabel') ? 5 : 4)) {
      throw const FormatException();
    }
    final label = value['fileLabel'];
    final id = value['id'], kind = value['kind'], ms = value['remainingMs'];
    final source = value['body'];
    final fields = _fields[kind];
    if (id is! String ||
        !_leaseId.hasMatch(id) ||
        kind is! String ||
        fields == null ||
        (label != null &&
            (!kind.startsWith('file.') ||
                label is! String ||
                label.trim().isEmpty ||
                label.length > 550 ||
                _invisible.hasMatch(label))) ||
        source is! Map ||
        ms is! int ||
        ms < 1 ||
        ms > 90000) {
      throw const FormatException();
    }
    final body = <String, String>{};
    int? bytes;
    for (final field in fields) {
      final key = field.replaceFirst('?', '');
      if (field.endsWith('?') && !source.containsKey(key)) continue;
      final text = source[key];
      if (text is! String) throw const FormatException();
      switch (key) {
        case 'text':
        case 'expectedDraft':
          final limit = kind == 'clipboard.offer' ? 16384 : 8192;
          if (text.length > limit ||
              utf8.encode(text).length > limit ||
              text.contains('\x00') ||
              (text.isEmpty &&
                  !const {'chat.draft', 'chat.photo', 'chat.file'}
                      .contains(kind)) ||
              (kind == 'chat.send' && text.trim().isEmpty)) {
            throw const FormatException();
          }
        case 'clientId':
          if (!RegExp(r'^moze_[a-f0-9]{64}$').hasMatch(text)) {
            throw const FormatException();
          }
        case 'photoId':
          if (!_leaseId.hasMatch(text)) throw const FormatException();
        case 'query':
          if (text.isEmpty ||
              text != text.trim() ||
              text.length > 120 ||
              utf8.encode(text).length > 480 ||
              _invisible.hasMatch(text) ||
              RegExp(r'[\x00-\x1f]').hasMatch(text)) {
            throw const FormatException();
          }
        case 'decision':
          if (text != 'allow' && text != 'deny') throw const FormatException();
        case 'reviewedSha256':
          if (!RegExp(r'^[a-fA-F0-9]{64}$').hasMatch(text)) {
            throw const FormatException();
          }
        case 'name':
          if (text.trim().isEmpty ||
              text != text.trim() ||
              text.length > 180 ||
              text == '.' ||
              text == '..' ||
              text.contains(RegExp(r'[\\/\x00-\x1f]')) ||
              _invisible.hasMatch(text)) {
            throw const FormatException();
          }
        case 'data':
          if (text.length > 349528) throw const FormatException();
          final decoded = base64Decode(text);
          if (decoded.length > 262144 || base64Encode(decoded) != text) {
            throw const FormatException();
          }
          bytes = decoded.length;
        default:
          if (!_identifier.hasMatch(text)) throw const FormatException();
      }
      body[key] = text;
    }
    if (body.length != source.length) throw const FormatException();
    return _Request(id, kind, Map.unmodifiable(body),
        Duration(milliseconds: ms), bytes, label as String?);
  }
}

// A one-minute read grant never slides on use. Terminal listings and each
// terminal's output are distinct scopes even when the Mac is the same.
class _ReadGrant {
  _ReadGrant(this.item, VoidCallback onExpire)
      : expiry = Timer(const Duration(minutes: 1), onExpire);
  final _Request item;
  final Timer expiry;
  final _age = Stopwatch()..start();
  bool get active =>
      expiry.isActive && _age.elapsed < const Duration(minutes: 1);
}

class _PhoneRelayPageState extends State<PhoneRelayPage>
    with WidgetsBindingObserver {
  static const _channel = mozeFrontendChannel;
  static const _timeout = Duration(seconds: 15);
  static const _pollInterval = Duration(milliseconds: 1500);
  final _seen = <String>{};
  late final Map<String, Object?> _peer;
  late final PhoneRelayApproval _approve;
  late final VoidCallback? _release;
  late final int _visit;
  final _grants = <String, _ReadGrant>{};
  bool _disconnecting = false;
  ModalRoute<dynamic>? _route;
  WorkspaceTicket? _ticket;
  Timer? _next;
  Timer? _expiry;
  Stopwatch? _age;
  _Request? _request;
  _Outcome? _outcome;
  _End? _ended;
  String? _pollError;
  bool _busy = false;
  bool _contacted = false;
  bool _connected = false;
  bool _executing = false;
  bool _nativeReviewOpen = false;

  bool _usesNativeReview(_Request request) =>
      request.kind == 'photo.capture' || request.kind == 'notice.decide';

  Future<void> _awaitNativeReviewFocus() async {
    // A same-Activity native Dialog moves Flutter to inactive. Never send
    // the receipt while focus is away. Paused/hidden still revoke immediately.
    final timer = Stopwatch()..start();
    while (mounted &&
        _ended == null &&
        WidgetsBinding.instance.lifecycleState == AppLifecycleState.inactive &&
        timer.elapsed < const Duration(milliseconds: 850)) {
      await Future<void>.delayed(const Duration(milliseconds: 25));
    }
    _check();
  }

  String get _id => _peer['id'] as String;
  String _t(String en, String zh) => mozeT(context, en, zh);

  bool get _validPeer {
    final id = _peer['id'], phone = _peer['deviceId'], at = _peer['pairedAt'];
    return id is String &&
        PrimaryCore.validPeerId(id) &&
        phone is String &&
        _identifier.hasMatch(phone) &&
        at is int &&
        at > 0 &&
        _peer['state'] == 'connected' &&
        _peer['online'] == true &&
        _peer['tls'] == true &&
        _peer['revoked'] != true &&
        _peer['paired'] != false;
  }

  bool get _samePeer => const [
        'id',
        'deviceId',
        'pairedAt',
        'address',
        'label',
        'serverName',
        'state',
        'online',
        'tls',
        'paired',
        'revoked'
      ].every((key) => widget.computer[key] == _peer[key]);

  @override
  void initState() {
    super.initState();
    // Eagerly pin the original identity, visit and callbacks before any await.
    _peer = Map.unmodifiable(widget.computer);
    _visit = WorkspaceScope.epoch;
    _approve = widget.onApprove;
    _release = widget.onClose;
    WidgetsBinding.instance.addObserver(this);
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted && _ended == null) unawaited(_start());
    });
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _route = ModalRoute.of(context);
    if (_route?.isCurrent != true) _end(_End.closed, rebuild: false);
  }

  @override
  void didUpdateWidget(PhoneRelayPage oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (!_samePeer) _end(_End.changed, rebuild: false);
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.inactive &&
        _executing &&
        _nativeReviewOpen) {
      // Only the two exact, already authorized native review flows. Drop
      // every standing read grant while focus is in the native window.
      for (final grant in _grants.values) {
        grant.expiry.cancel();
      }
      _grants.clear();
      return;
    }
    if (state != AppLifecycleState.resumed) _end(_End.closed);
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _end(_End.closed, rebuild: false);
    super.dispose();
  }

  Future<void> _disconnect() async {
    if (_busy || _ended != null || !_connected) return;
    try {
      _check();
      _disconnecting = true;
      _end(_End.closed);
      final cleared = await _channel.invokeMethod<bool>(
          'disconnectPhoneRelay', {'id': _id}).timeout(_timeout);
      _ended = cleared == true ? _End.cleared : _End.uncertain;
    } catch (_) {
      _end(_End.changed);
      _ended = _End.uncertain;
    } finally {
      _disconnecting = false;
      if (_contacted) unawaited(_revoke());
      if (mounted) setState(() {});
    }
  }

  Future<void> _revoke() async {
    if (!_contacted) return;
    _contacted = false;
    try {
      await _channel.invokeMethod<bool>('closePhoneRelay', {'id': _id});
    } catch (e, st) {
          // Drop local authority even if the native channel is already detached.
          mozeLog.warn('phone_relay_page', 'caught exception in phone_relay_page._revoke', e, st);
        }
  }

  void _end(_End reason, {bool rebuild = true}) {
    if (_ended != null) {
      if (_disconnecting && _contacted && reason == _End.closed) {
        unawaited(_revoke());
      }
      return;
    }
    _ended = _executing ? _End.uncertain : reason;
    _next?.cancel();
    _expiry?.cancel();
    _request = null;
    _ticket = null;
    _seen.clear();
    for (final grant in _grants.values) {
      grant.expiry.cancel();
    }
    _grants.clear();
    if (_contacted && !_disconnecting) unawaited(_revoke());
    _release?.call();
    if (mounted && rebuild) setState(() {});
  }

  void _check() {
    if (!mounted ||
        _ended != null ||
        _route?.isCurrent != true ||
        WidgetsBinding.instance.lifecycleState != AppLifecycleState.resumed ||
        defaultTargetPlatform != TargetPlatform.android ||
        !_samePeer ||
        WorkspaceScope.epoch != _visit ||
        WorkspaceScope.switching ||
        (_ticket != null && !_ticket!.isCurrent)) {
      throw _End.changed;
    }
  }

  Future<void> _verify() async {
    _check();
    if (await _ticket?.verify() != true) throw _End.changed;
    _check();
  }

  Future<void> _start() async {
    try {
      _check();
      if (!_validPeer) throw _End.changed;
      final ticket = await WorkspaceScope.capture();
      _check();
      if (ticket == null || !ticket.isLocal || ticket.nativeEpoch == null) {
        throw _End.changed;
      }
      _ticket = ticket;
      await _poll();
    } catch (_) {
      _end(_End.changed);
    }
  }

  void _schedule() {
    _next?.cancel();
    _next = Timer(_pollInterval, () => unawaited(_poll()));
  }

  Future<void> _poll() async {
    try {
      await _verify();
      _check();
      final elapsed = Stopwatch()..start();
      _contacted = true;
      final envelope = await _channel.invokeMapMethod<String, Object?>(
          'pollPhoneRelay', {'id': _id}).timeout(_timeout);
      await _verify();
      _check();
      if (envelope == null ||
          envelope.length != 3 ||
          envelope['v'] is! int ||
          envelope['v'] != 1 ||
          envelope['deviceId'] != _peer['deviceId'] ||
          !envelope.containsKey('request')) {
        throw _End.incompatible;
      }
      final raw = envelope['request'];
      if (raw == null) {
        if (!_connected) setState(() => _connected = true);
        _schedule();
        return;
      }
      final request = _Request.parse(raw);
      if (!_seen.add(request.id)) throw _End.incompatible;
      final remaining = request.lifetime - elapsed.elapsed;
      if (remaining <= Duration.zero) throw _End.expired;
      _age = elapsed;
      _expiry = Timer(remaining, () => _end(_End.expired));
      setState(() {
        _connected = true;
        _outcome = null;
        _request = request;
      });
      if (request.unresolvedFile) {
        await _decide(request, false);
        return;
      }
      final grant = _grants[request.kind];
      if (grant != null && grant.active && request.matches(grant.item)) {
        await _decide(request, true, grant: grant);
      }
    } on _End catch (reason) {
      _end(reason);
    } on FormatException {
      _end(_End.incompatible);
    } on PlatformException catch (error) {
      _pollError = error.message ?? error.code;
      _end(_End.changed);
    } catch (error) {
      _pollError = '$error';
      _end(_End.changed);
    }
  }

  void _stopReading(String kind) {
    final grant = _grants.remove(kind);
    if (grant == null) return;
    grant.expiry.cancel();
    if (mounted) setState(() {});
  }

  void _startReading(_Request request) {
    if (!request.canMirror ||
        _busy ||
        _ended != null ||
        !identical(_request, request)) {
      return;
    }
    _grants.remove(request.kind)?.expiry.cancel();
    final grant = _ReadGrant(request, () => _stopReading(request.kind));
    _grants[request.kind] = grant;
    unawaited(_decide(request, true, grant: grant));
  }

  Future<void> _decide(_Request request, bool allow,
      {_ReadGrant? grant}) async {
    if (_busy || _ended != null || !identical(_request, request)) return;
    void checkConsent() {
      _check();
      if (_age!.elapsed >= request.lifetime) throw _End.expired;
      if (grant != null &&
          (!grant.active ||
              !request.matches(grant.item) ||
              !identical(_grants[request.kind], grant))) {
        throw _End.expired;
      }
    }

    setState(() => _busy = true);
    try {
      await _verify();
      checkConsent();
      final identity = {'id': _id, 'requestId': request.id};
      var outcome = request.unresolvedFile ? _Outcome.failed : _Outcome.denied;
      Map result = const {};
      if (allow && !request.unresolvedFile) {
        final confirmed = await _channel
            .invokeMethod<bool>('confirmPhoneRelay', identity)
            .timeout(_timeout);
        if (confirmed != true) throw _End.expired;
        await _verify();
        checkConsent();
        _executing = true;
        _nativeReviewOpen = _usesNativeReview(request);
        try {
          result = await _approve(_id, request.id, request.kind, request.body)
              .timeout(const Duration(seconds: 60));
          outcome = _Outcome.ok;
        } catch (_) {
          // Never send local error payloads or retry an uncertain mutation.
          outcome = _Outcome.failed;
        }
        try {
          if (_nativeReviewOpen) await _awaitNativeReviewFocus();
        } finally {
          _nativeReviewOpen = false;
        }
        await _verify();
        checkConsent();
      }
      final receipt = await _channel.invokeMapMethod<String, Object?>(
          'finishPhoneRelay', {
        ...identity,
        'status': outcome.name,
        'body': result
      }).timeout(_timeout);
      _check();
      if (receipt == null ||
          receipt.length != 2 ||
          receipt['v'] is! int ||
          receipt['v'] != 1 ||
          receipt['accepted'] != true) {
        throw _End.uncertain;
      }
      _executing = false;
      if (grant != null && outcome != _Outcome.ok) _stopReading(request.kind);
      _expiry?.cancel();
      setState(() {
        _request = null;
        _outcome = outcome;
        _busy = false;
      });
      _schedule();
    } on _End catch (reason) {
      _end(reason);
    } catch (_) {
      _end(_End.uncertain);
    }
  }

  String _action(_Request item) => switch (item.kind) {
        'chat.read' => _t('Share messages and draft', '分享会话消息与草稿'),
        'photo.recent' =>
          _t('Share thumbnails of selected photos', '分享已选照片的缩略图'),
        'chat.photo' =>
          _t('Send a selected photo to this assistant', '向助手发送已选照片'),
        'chat.file' => _t('Send a file to this assistant', '向助手发送文件'),
        'search.read' =>
          _t('Search phone messages, files and tasks', '搜索手机消息、文件和任务'),
        'chat.draft' => _t('Replace the phone draft', '替换手机草稿'),
        'chat.anchor' => _t('Save a reading position', '同步手机阅读位置'),
        'chat.attach' => _t('Add a file to the phone draft', '添加到手机对话草稿'),
        'chat.send' => _t('Send a message from this phone', '从手机发送消息'),
        'file.list' => _t('List the phone folder', '查看手机目录'),
        'file.read' => _t('Send a file to Mac', '把文件发送到 Mac'),
        'file.write' => _t('Save a file on this phone', '保存文件到手机'),
        'clipboard.offer' => _t('Replace the phone clipboard', '替换手机剪贴板'),
        'clipboard.read' => _t('Send clipboard text to Mac', '发送手机剪贴板文字到 Mac'),
        'photo.capture' => _t('Take and send a photo to Mac', '在手机拍照并发送到 Mac'),
        'task.list' => _t('Share phone tasks', '分享手机任务'),
        'terminal.read' => item.body.containsKey('sessionId')
            ? _t('Share terminal output', '分享终端输出')
            : _t('List terminal sessions', '查看终端会话列表'),
        'terminal.input' => _t('Send input to the phone terminal', '向手机终端输入文字'),
        'notice.list' => _t(
            'Share notification titles, read status, and approvals',
            '分享通知标题、已读状态和待审批事项'),
        'notice.decide' => item.body['decision'] == 'allow'
            ? _t('Approve a tool request', '批准工具调用')
            : _t('Reject a tool request', '拒绝工具调用'),
        _ => throw StateError('Unknown request'),
      };

  String _field(String key) => switch (key) {
        'clientId' => _t('Submission ID', '发送编号'),
        'photoId' => _t('Selected photo', '已选照片编号'),
        'query' => _t('Search text', '搜索内容'),
        'botId' => _t('Assistant', '助手'),
        'threadId' => _t('Conversation', '会话'),
        'messageId' => _t('Message', '消息'),
        'expectedDraft' => _t('Draft to replace', '待替换的草稿'),
        'text' => _t('Exact text', '完整内容'),
        'folderId' => _t('Folder', '目录'),
        'name' => _t('File name', '文件名'),
        'data' => _t('File size', '文件大小'),
        'fileId' => _t('File', '文件'),
        'sessionId' => _t('Terminal', '终端'),
        'requestId' => _t('Approval', '审批单'),
        'decision' => _t('Decision', '决定'),
        'reviewedSha256' => 'SHA-256',
        _ => throw StateError('Unknown field'),
      };

  Widget _review(_Request item) {
    final warning = switch (item.kind) {
      'chat.send' ||
      'chat.photo' ||
      'chat.file' =>
        _t('This may use your model credits.', '发送可能消耗模型额度。'),
      'terminal.input' =>
        _t('This may run a command immediately.', '输入可能立即执行命令。'),
      'photo.capture' => _t(
          'The camera requires a shutter tap and a final preview confirmation.',
          '相机需要你亲自按快门，并确认预览后才发送。'),
      'clipboard.read' || 'terminal.read' => _t(
          'Check for passwords and private content before sharing.',
          '分享前请检查密码和私人内容。'),
      'notice.decide' =>
        _t('Check the original tool request on this phone.', '请核对手机上的原始工具请求。'),
      _ => null,
    };
    return MozeMessageArrival(
      key: ValueKey(item.id),
      animate: true,
      child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
        MozeSectionHeader(_t('Review on phone', '在手机上确认'), divider: true),
        Semantics(
            liveRegion: true,
            child:
                Text(_action(item), style: AppTextStyle.headline.of(context))),
        if (warning != null) ...[
          const SizedBox(height: MozeStyle.gap),
          MozeStatusLabel(warning, tone: MozeTone.attention),
        ],
        if (item.fileLabel != null) ...[
          const SizedBox(height: MozeStyle.inset),
          Text(
              item.kind == 'file.read'
                  ? _t('Phone file', '手机文件')
                  : _t('Phone folder', '手机目录'),
              style: MozeStyle.metadata(context)),
          Text(item.fileLabel!, style: AppTextStyle.body.of(context)),
        ] else if ((item.kind == 'file.write' || item.kind == 'file.list') &&
            !item.body.containsKey('folderId'))
          Text(_t('Phone workspace root', '手机工作区根目录')),
        for (final entry in item.body.entries) ...[
          const SizedBox(height: MozeStyle.inset),
          Text(_field(entry.key), style: MozeStyle.metadata(context)),
          Text(
              entry.key == 'data'
                  ? '${item.fileBytes} B'
                  : entry.value.isEmpty
                      ? _t('(empty)', '（空）')
                      : _visible(entry.value),
              style: AppTextStyle.body.of(context)),
        ],
        const SizedBox(height: MozeStyle.gutter),
        if (_busy)
          MozeStatusLabel(_t('Processing…', '正在处理…'), tone: MozeTone.active)
        else
          MozeActionRow(children: [
            OutlinedButton(
                key: const ValueKey('relay-deny'),
                onPressed: () => _decide(item, false),
                child: Text(_t('Deny', '拒绝'))),
            FilledButton(
                key: const ValueKey('relay-allow'),
                onPressed: () => _decide(item, true),
                child: Text(_t('Allow once', '仅允许这次'))),
            if (item.canMirror)
              TextButton(
                  key: const ValueKey('relay-read-minute'),
                  onPressed: () => _startReading(item),
                  child: Text(
                      _t('Share these updates for 60 s', '连续分享此项更新 60 秒'))),
          ]),
      ]),
    );
  }

  @override
  Widget build(BuildContext context) {
    final end = _ended, item = _request;
    final label = _peer['label'];
    final name = label is String && label.trim().isNotEmpty
        ? _visible(String.fromCharCodes(label.trim().runes.take(80)))
        : 'Mac';
    return PopScope(
      canPop: !_disconnecting,
      onPopInvokedWithResult: (popped, _) {
        if (popped) _end(_End.closed, rebuild: false);
      },
      child: Scaffold(
        appBar: AppBar(
          title: Text(_t('Phone relay', '手机协同'),
              maxLines: 1, overflow: TextOverflow.ellipsis),
          actions: [
            IconButton(
              key: const ValueKey('relay-stop'),
              tooltip: _t('Close session', '结束协同'),
              icon: const AppIcon(Icons.close),
              onPressed: _disconnecting
                  ? null
                  : () {
                      _end(_End.closed);
                      Navigator.of(context).maybePop();
                    },
            ),
          ],
        ),
        body: SafeArea(
            child: SingleChildScrollView(
          key: ValueKey(item?.id),
          padding: const EdgeInsets.all(MozeStyle.gutter),
          child:
              Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
            if (end != null)
              MozeFeedback(
                title: _t('Session closed', '协同已结束'),
                error: end != _End.closed && end != _End.cleared,
                message: _disconnecting
                    ? _t('Clearing the Mac queue…', '正在清理 Mac 请求队列…')
                    : switch (end) {
                        _End.cleared => _t(
                            'Mac queue cleared. Pairing retained.',
                            'Mac 队列已清空，配对已保留。'),
                        _End.closed => _t(
                            'Reopen from the workspace switcher to reconnect.',
                            '可从工作区切换面板重新连接。'),
                        _End.expired => _t(
                            'Request expired. Ask the Mac to request it again.',
                            '请求已过期，请在 Mac 上重新发起。'),
                        _End.changed => _t(
                            'Check the phone workspace and the selected Mac connection.${_pollError != null ? '\n($_pollError)' : ''}',
                            '请检查手机本机工作区和所选 Mac 的连接。${_pollError != null ? '\n($_pollError)' : ''}'),
                        _End.incompatible => _t(
                            'Invalid request. Check both app versions.',
                            '请求无效，请核对双端版本。'),
                        _End.uncertain => _t(
                            'Check the result on both devices before trying again.',
                            '结果待核实，请核对双端记录后再操作。'),
                      },
              )
            else ...[
              MozeStatusLabel(
                _connected
                    ? _t('Active · foreground only', '协同中 · 仅限前台')
                    : _t('Connecting…', '正在连接…'),
                tone: MozeTone.active,
                icon: Icons.laptop_mac,
              ),
              const SizedBox(height: MozeStyle.gap),
              Text(name, style: MozeStyle.title(context)),
              if (_validPeer) Text(_id, style: MozeStyle.metadata(context)),
              const SizedBox(height: MozeStyle.inset),
              Text(
                  _t('Review individual requests here. Device access is managed separately.',
                      '单次请求在此确认，持续协同由设备授权单独管理。'),
                  style: AppTextStyle.subheadline.of(context)),
              const SizedBox(height: MozeStyle.gutter),
              for (final grant in _grants.values) ...[
                MozeStatusLabel(_t('Live for up to 60 s', '连续分享中 · 最长 60 秒'),
                    tone: MozeTone.active, detail: _action(grant.item)),
                if (grant.item.body['sessionId'] case final String session)
                  Text(session),
                MozeActionRow(children: [
                  OutlinedButton(
                      key: ValueKey('relay-revoke-${grant.item.kind}'),
                      onPressed: () => _stopReading(grant.item.kind),
                      child: Text(_t('Stop sharing', '停止分享'))),
                ]),
              ],
              if (item != null)
                _review(item)
              else if (_connected)
                MozeFeedback(
                  title: switch (_outcome) {
                    null => _t('Waiting for a Mac request', '等待 Mac 请求'),
                    _Outcome.denied => _t('Request denied', '已拒绝请求'),
                    _Outcome.ok => _t('Result delivered', '结果已送达'),
                    _Outcome.failed => _t(
                        'Check the result before trying again',
                        '操作结果待核实，请检查后再试'),
                  },
                  error: _outcome == _Outcome.failed,
                ),
              if (_connected && !_busy) ...[
                const SizedBox(height: MozeStyle.gutter),
                MozeStyle.divider(context),
                MozeActionRow(children: [
                  TextButton(
                      key: const ValueKey('relay-disconnect'),
                      onPressed: _disconnect,
                      child: Text(_t('Clear one-time requests', '清空单次请求'))),
                ]),
              ],
            ],
            if (_samePeer &&
                _peer['id'] is String &&
                PrimaryCore.validPeerId(_id) &&
                defaultTargetPlatform == TargetPlatform.android) ...[
              if (_validPeer && item == null && end == null && _connected)
                PhoneSharePhotoButton(macId: _id),
              PhoneCollaborationPanel(
                key: ValueKey('ongoing-$_id-$end'),
                computer: _peer,
                canStart: _validPeer &&
                    !_busy &&
                    item == null &&
                    WidgetsBinding.instance.lifecycleState ==
                        AppLifecycleState.resumed,
              ),
            ],
          ]),
        )),
      ),
    );
  }
}
