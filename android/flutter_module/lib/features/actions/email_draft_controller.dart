import 'package:flutter/foundation.dart';
import 'dart:async';
import 'dart:convert';
import 'dart:io';

import '../../core/sha256_digest.dart';
import '../iui/iui_batch_action.dart';
import 'host_action_journal.dart';
import '../../core/moze_diagnostics_log.dart';

class EmailDraftData {
  EmailDraftData({
    this.account = '',
    List<String>? to,
    List<String>? cc,
    this.subject = '',
    this.body = '',
    List<Map<String, Object?>>? attachments,
  })  : to = List<String>.from(to ?? const []),
        cc = List<String>.from(cc ?? const []),
        attachments = [
          for (final a in attachments ?? const <Map<String, Object?>>[])
            Map<String, Object?>.from(a),
        ];

  String account;
  List<String> to;
  List<String> cc;
  String subject;
  String body;
  List<Map<String, Object?>> attachments;

  factory EmailDraftData.fromSpec(Map<String, Object?> spec) {
    List<String> strList(Object? v) {
      if (v is String && v.trim().isNotEmpty) {
        return [for (final s in v.split(',')) if (s.trim().isNotEmpty) s.trim()];
      }
      if (v is List) return [for (final e in v) if ('$e'.trim().isNotEmpty) '$e'.trim()];
      return <String>[];
    }

    List<Map<String, Object?>> attList(Object? v) {
      if (v is List) {
        return [
          for (final e in v)
            if (e is Map)
              Map<String, Object?>.from(e)
            else
              {'name': '$e'},
        ];
      }
      return [];
    }

    return EmailDraftData(
      account: '${spec['account'] ?? spec['from'] ?? ''}',
      to: strList(spec['to']),
      cc: strList(spec['cc']),
      subject: '${spec['subject'] ?? ''}',
      body: '${spec['body'] ?? spec['after'] ?? ''}',
      attachments: attList(spec['attachments']),
    );
  }

  factory EmailDraftData.fromJson(Map<String, Object?> map) => EmailDraftData(
        account: '${map['account'] ?? ''}',
        to: [for (final e in (map['to'] as List? ?? const [])) '$e'],
        cc: [for (final e in (map['cc'] as List? ?? const [])) '$e'],
        subject: '${map['subject'] ?? ''}',
        body: '${map['body'] ?? ''}',
        attachments: [
          for (final e in (map['attachments'] as List? ?? const []))
            if (e is Map) Map<String, Object?>.from(e),
        ],
      );

  Map<String, Object?> toJson() => {
        'account': account,
        'to': List<String>.from(to),
        'cc': List<String>.from(cc),
        'subject': subject,
        'body': body,
        'attachments': [
          for (final a in attachments) jsonSafeMap(a),
        ],
      };

  String get digest {
    final m = toJson();
    final ordered = <String, Object?>{
      'account': m['account'],
      'to': m['to'],
      'cc': m['cc'],
      'subject': m['subject'],
      'body': m['body'],
      'attachments': m['attachments'],
    };
    return sha256HexOfString(jsonEncode(ordered));
  }

  String fullTextForCopy() {
    final b = StringBuffer();
    b.writeln('From: $account');
    b.writeln('To: ${to.join(', ')}');
    if (cc.isNotEmpty) b.writeln('Cc: ${cc.join(', ')}');
    b.writeln('Subject: $subject');
    if (attachments.isNotEmpty) {
      b.writeln('Attachments: ${attachments.map((a) => a['name'] ?? a['path'] ?? '').join(', ')}');
    }
    b.writeln();
    b.write(body);
    return b.toString();
  }
}

class EmailAccountInfo {
  const EmailAccountInfo({
    required this.address,
    required this.canSend,
    this.sendingProblem = '',
  });

  final String address;
  final bool canSend;
  final String sendingProblem;

  static List<EmailAccountInfo> parseList(Object? raw) {
    if (raw is! List) return const [];
    final out = <EmailAccountInfo>[];
    for (final item in raw) {
      if (item is! Map) continue;
      final address = '${item['address'] ?? ''}'.trim();
      if (address.isEmpty) continue;
      final smtp = item['smtpHost'];
      final problem = '${item['sendingProblem'] ?? ''}'.trim();
      out.add(EmailAccountInfo(
        address: address,
        canSend: smtp is String && smtp.isNotEmpty && problem.isEmpty,
        sendingProblem: problem,
      ));
    }
    return out;
  }
}

abstract interface class MailTransportAdapter {
  String get evidenceLabel;
  Future<Map<String, Object?>> sendMessage(EmailDraftData draft, String actionId);
  Future<Map<String, Object?>?> readSentMessage(String messageId);
  Future<Map<String, Object?>?> findByActionId(String actionId);
}

class MailTransportFailure implements Exception {
  const MailTransportFailure(this.code, this.message, {this.explicitRejection = false});
  final String code;
  final String message;
  final bool explicitRejection;
  @override
  String toString() => '$code: $message';
}

/// HTTP adapter restricted to loopback mailbox simulators. It can never point
/// at a real remote SMTP/mailbox host, so tests exercise real HTTP round-trips
/// without touching external accounts.
class LoopbackMailAdapter implements MailTransportAdapter {
  LoopbackMailAdapter({required Uri baseUri, this.evidence = '隔离邮箱适配器回读通过'})
      : baseUri = baseUri {
    if (baseUri.scheme != 'http' ||
        (baseUri.host != '127.0.0.1' && baseUri.host != 'localhost')) {
      throw ArgumentError('LoopbackMailAdapter only allows http://127.0.0.1 or localhost');
    }
  }

  final Uri baseUri;
  final String evidence;

  @override
  String get evidenceLabel => evidence;

  Future<Map<String, Object?>> _request(
      String method, String path, Map<String, Object?>? body) async {
    final client = HttpClient()..connectionTimeout = const Duration(seconds: 8);
    try {
      final req = await client
          .openUrl(method, baseUri.resolve(path))
          .timeout(const Duration(seconds: 8));
      req.headers.contentType = ContentType.json;
      if (body != null) {
        req.write(jsonEncode(body));
      }
      final res = await req.close().timeout(const Duration(seconds: 12));
      final text = await utf8.decodeStream(res);
      final decoded = text.isEmpty ? <String, Object?>{} : jsonDecode(text);
      final map = decoded is Map ? Map<String, Object?>.from(decoded) : <String, Object?>{};
      if (res.statusCode < 200 || res.statusCode >= 300) {
        throw MailTransportFailure(
          '${map['code'] ?? 'http_${res.statusCode}'}',
          '${map['error'] ?? map['message'] ?? '邮件接口返回错误 ${res.statusCode}'}',
          explicitRejection: res.statusCode >= 400 && res.statusCode < 500,
        );
      }
      return map;
    } on TimeoutException {
      rethrow;
    } finally {
      client.close(force: true);
    }
  }

  @override
  Future<Map<String, Object?>> sendMessage(EmailDraftData draft, String actionId) {
    return _request('POST', '/send', {
      'actionId': actionId,
      'draft': draft.toJson(),
      'digest': draft.digest,
    });
  }

  @override
  Future<Map<String, Object?>?> readSentMessage(String messageId) {
    return _request('GET', '/messages/${Uri.encodeComponent(messageId)}', null)
        .then((v) => v['message'] is Map ? Map<String, Object?>.from(v['message'] as Map) : null)
        .catchError((_) => null);
  }

  @override
  Future<Map<String, Object?>?> findByActionId(String actionId) {
    return _request('GET', '/by-action/${Uri.encodeComponent(actionId)}', null)
        .then((v) => v['message'] is Map ? Map<String, Object?>.from(v['message'] as Map) : null)
        .catchError((_) => null);
  }
}


bool _deepValueEquals(Object? a, Object? b) {
  if (a is List && b is List) {
    if (a.length != b.length) return false;
    for (var i = 0; i < a.length; i++) {
      if (!_deepValueEquals(a[i], b[i])) return false;
    }
    return true;
  }
  if (a is Map && b is Map) {
    if (a.length != b.length) return false;
    for (final entry in a.entries) {
      if (!b.containsKey(entry.key) || !_deepValueEquals(entry.value, b[entry.key])) {
        return false;
      }
    }
    return true;
  }
  return a == b;
}

bool _sameDraftFields(EmailDraftData a, EmailDraftData b) =>
    a.account == b.account &&
    a.subject == b.subject &&
    a.body == b.body &&
    _deepValueEquals(a.to, b.to) &&
    _deepValueEquals(a.cc, b.cc) &&
    _deepValueEquals(a.attachments, b.attachments);

class EmailDraftController extends ChangeNotifier {
  EmailDraftController({
    required this.host,
    required this.storageKey,
    required Map<String, Object?> spec,
    this.adapter,
  }) : draft = EmailDraftData.fromSpec(spec);

  final IuiBatchHost host;
  final String storageKey;
  final MailTransportAdapter? adapter;
  EmailDraftData draft;

  List<EmailAccountInfo> accounts = [];
  bool accountQueryOk = false;
  bool restored = false;
  bool busy = false;
  HostItemStatus status = HostItemStatus.pending;
  String message = '';
  Map<String, Object?>? receipt;
  int? localDraftSavedAtMs;
  String? _savedVerifiedDigest;
  Future<bool>? _sendFuture;

  /// True only while current body/to/subject/account/attachments match the exact
  /// draft snapshot that was persisted and verified by field-level readback.
  bool get isCurrentDraftSavedLocally =>
      localDraftSavedAtMs != null &&
      _savedVerifiedDigest != null &&
      status == HostItemStatus.pending &&
      draft.digest == _savedVerifiedDigest;

  bool get canSendViaAdapter => adapter != null && draft.account.isNotEmpty;

  EmailAccountInfo? get currentAccount {
    for (final a in accounts) {
      if (a.address == draft.account) return a;
    }
    return null;
  }

  bool get accountVerifiedSendable =>
      accountQueryOk && (currentAccount?.canSend ?? false);

  String get currentDigest => draft.digest;

  Future<void> init() async {
    if (restored) return;
    restored = true;
    try {
      final saved = await host.getWidgetState(storageKey);
      final draftMap = saved?['draft'];
      var restoredSavedVerified = false;
      if (draftMap is Map) {
        final candidate = EmailDraftData.fromJson(Map<String, Object?>.from(draftMap));
        final savedDigest = saved?['localDraftDigest'] as String?;
        final hasRequiredKeys = const ['account', 'to', 'subject', 'body', 'attachments']
            .every((k) => (draftMap).containsKey(k));
        if (saved != null && saved['status'] == 'local_draft_unsent' &&
            hasRequiredKeys && savedDigest != null &&
            candidate.digest == savedDigest &&
            saved['body'] == candidate.body &&
            saved['subject'] == candidate.subject &&
            saved['to'] == candidate.to.join(', ')) {
          draft = candidate;
          _savedVerifiedDigest = savedDigest;
          restoredSavedVerified = true;
        }
      }
      if (saved != null && saved.isNotEmpty) {
        status = saved['status'] == 'local_draft_unsent'
            ? HostItemStatus.pending
            : hostItemStatusFromName('${saved['status'] ?? 'pending'}');
        message = restoredSavedVerified
            ? '${saved['message'] ?? ''}'
            : (saved['status'] == 'local_draft_unsent'
                ? '本机保存草稿回读校验不一致，未标记为已保存。'
                : '${saved['message'] ?? ''}');
        localDraftSavedAtMs = restoredSavedVerified
            ? (saved['localDraftSavedAtMs'] as num?)?.toInt()
            : null;
        if (saved['receipt'] is Map) {
          receipt = Map<String, Object?>.from(saved['receipt'] as Map);
        }
        if (status == HostItemStatus.running || status == HostItemStatus.queued) {
          status = HostItemStatus.unverified;
          message = '上次发送会话中断，重启后仅核对发件记录，不自动重发。';
          final actionId = '${saved['actionId'] ?? ''}';
          await _reconcileByActionId(actionId);
          return;
        }
      }
      notifyListeners();
    } catch (e, st) {
          // Account refresh still proceeds with spec draft.
          mozeLog.warn('email_draft_controller', 'caught exception in email_draft_controller.notifyListeners', e, st);
        }
    await refreshAccounts();
  }

  Future<void> refreshAccounts() async {
    final res = await host.queryEmailAccounts();
    if (res == null) {
      accountQueryOk = false;
      accounts = const [];
      notifyListeners();
      return;
    }
    accountQueryOk = true;
    accounts = EmailAccountInfo.parseList(res['accounts']);
    if (draft.account.isEmpty && accounts.isNotEmpty && _savedVerifiedDigest == null) {
      draft = EmailDraftData.fromJson(draft.toJson())..account = accounts.first.address;
    } else if (draft.account.isNotEmpty &&
        accounts.every((a) => a.address != draft.account)) {
      // Keep spec account visible but flag unverified; user may pick a real one.
    }
    notifyListeners();
  }

  Future<bool> _persist(Map<String, Object?> extra) async {
    try {
      await host.saveWidgetState(storageKey, {
        'version': 1,
        'draft': draft.toJson(),
        'status': status.name,
        'message': message,
        'body': draft.body,
        'to': draft.to.join(', '),
        'subject': draft.subject,
        'localDraftDigest': draft.digest,
        if (receipt != null) 'receipt': jsonSafeMap(receipt!),
        if (localDraftSavedAtMs != null) 'localDraftSavedAtMs': localDraftSavedAtMs,
        ...extra,
      });
      return true;
    } catch (_) {
      return false;
    }
  }

  void selectAccount(String address) {
    if (busy) return;
    draft.account = address;
    _invalidateIfNeeded('发信账户已切换，旧确认失效，请重新确认。');
    notifyListeners();
  }

  void editDraft({String? to, String? subject, String? body, List<Map<String, Object?>>? attachments}) {
    if (busy) return;
    if (to != null) {
      draft.to = [
        for (final s in to.split(',')) if (s.trim().isNotEmpty) s.trim(),
      ];
    }
    if (subject != null) draft.subject = subject;
    if (body != null) draft.body = body;
    if (attachments != null) draft.attachments = List.from(attachments);
    _invalidateIfNeeded('草稿正文、收件人或附件已修改，旧确认已失效，需重新确认。');
    notifyListeners();
  }

  void _invalidateIfNeeded(String notice) {
    if (status == HostItemStatus.running) return;
    if (status == HostItemStatus.completed && receipt != null) {
      message = '上一版已核实发出（记录保留）；当前修改属于新版本，未发送。';
      status = HostItemStatus.pending;
      return;
    }
    status = HostItemStatus.pending;
    message = notice;
  }

  Future<bool> saveLocalDraft() async {
    if (busy) return false;
    busy = true;
    notifyListeners();
    final snapshot = EmailDraftData.fromJson(draft.toJson());
    final snapshotDigest = snapshot.digest;
    final savedAtMs = DateTime.now().millisecondsSinceEpoch;
    try {
      await host.saveWidgetState(storageKey, {
        'version': 1,
        'draft': snapshot.toJson(),
        'status': 'local_draft_unsent',
        'message': '草稿已保存在本机并回读核实（邮件未发送）',
        'body': snapshot.body,
        'to': snapshot.to.join(', '),
        'subject': snapshot.subject,
        'savedAtMs': savedAtMs,
        'localDraftSavedAtMs': savedAtMs,
        'localDraftDigest': snapshotDigest,
      });
      final back = await host.getWidgetState(storageKey);
      final backDraftMap = back?['draft'];
      var verified = false;
      if (back != null && backDraftMap is Map &&
          back['status'] == 'local_draft_unsent' &&
          back['localDraftDigest'] == snapshotDigest) {
        final parsedBack = EmailDraftData.fromJson(Map<String, Object?>.from(backDraftMap));
        verified = parsedBack.digest == snapshotDigest &&
            _sameDraftFields(parsedBack, snapshot) &&
            back['body'] == parsedBack.body &&
            back['subject'] == parsedBack.subject &&
            back['to'] == parsedBack.to.join(', ');
      }
      status = HostItemStatus.pending;
      if (verified) {
        localDraftSavedAtMs = savedAtMs;
        _savedVerifiedDigest = snapshotDigest;
        message = '草稿已保存在本机并回读核实（邮件未发送）';
      } else {
        _savedVerifiedDigest = null;
        message = '本机草稿回读不一致，保存未确认（邮件未发送）';
      }
      return verified;
    } catch (_) {
      status = HostItemStatus.pending;
      _savedVerifiedDigest = null;
      message = '本机草稿保存失败（邮件未发送）';
      return false;
    } finally {
      busy = false;
      notifyListeners();
    }
  }

  Future<bool> confirmAndSend(String expectedDigest, String expectedAccount) {
    if (_sendFuture != null) return _sendFuture!;
    final f = _runSend(expectedDigest, expectedAccount);
    _sendFuture = f;
    return f.whenComplete(() {
      if (identical(_sendFuture, f)) _sendFuture = null;
    });
  }

  Future<bool> _runSend(String expectedDigest, String expectedAccount) async {
    final mailAdapter = adapter;
    if (mailAdapter == null || busy) {
      message = '当前没有可用的邮箱发送适配器，只能保存或复制草稿。';
      status = HostItemStatus.pending;
      notifyListeners();
      return false;
    }
    // 1. Re-check confirmed snapshot vs current fields and live attachments.
    if (draft.digest != expectedDigest || draft.account != expectedAccount) {
      message = '确认后草稿内容或账户发生变化，旧确认已失效，未发送。';
      status = HostItemStatus.pending;
      notifyListeners();
      return false;
    }
    if (draft.to.isEmpty) {
      message = '收件人为空，未发送。';
      status = HostItemStatus.failed;
      notifyListeners();
      return false;
    }
    await refreshAccounts();
    if (!accountVerifiedSendable) {
      final p = currentAccount?.sendingProblem;
      message = p != null && p.isNotEmpty
          ? '该账户不可发信（$p），未发送；仅可保存草稿。'
          : '未能核实账户 $expectedAccount 的发信能力，未发送；仅可保存草稿。';
      status = HostItemStatus.failed;
      notifyListeners();
      return false;
    }
    final attOk = await _attachmentsStillCurrent();
    if (!attOk) {
      message = '附件在确认后发生变化或缺失，旧确认失效，未发送。';
      status = HostItemStatus.conflict;
      notifyListeners();
      return false;
    }

    busy = true;
    status = HostItemStatus.running;
    message = '正在交给邮箱适配器并等待回执…';
    final actionId =
        'mail${sha256HexOfString('$storageKey|${draft.account}|$expectedDigest').substring(0, 16)}';
    final persisted = await _persist({'actionId': actionId});
    notifyListeners();
    if (!persisted) {
      busy = false;
      status = HostItemStatus.pending;
      message = '本地状态落盘失败，未调用邮箱发送。';
      notifyListeners();
      return false;
    }

    Map<String, Object?>? sendReceipt;
    Object? sendError;
    try {
      sendReceipt = await mailAdapter.sendMessage(draft, actionId)
          .timeout(const Duration(seconds: 20));
    } catch (e) {
      sendError = e;
    }

    Map<String, Object?>? stored;
    String messageId = '${sendReceipt?['messageId'] ?? ''}';
    if (messageId.isNotEmpty) {
      stored = await mailAdapter.readSentMessage(messageId);
    }
    if (stored == null) {
      // Lost receipt or missing direct lookup: reconcile by original actionId first.
      final found = await mailAdapter.findByActionId(actionId);
      if (found != null) {
        stored = found;
        messageId = '${found['messageId'] ?? messageId}';
      }
    }

    if (sendError != null &&
        sendError is MailTransportFailure &&
        sendError.explicitRejection &&
        stored == null) {
      status = HostItemStatus.failed;
      message = '邮箱服务器明确拒绝（未发出）：${sendError.message}';
      await _persist({'actionId': actionId});
      busy = false;
      notifyListeners();
      return false;
    }

    final matches = stored != null && _storedMatchesDraft(stored, draft, actionId);
    if (matches && messageId.isNotEmpty) {
      final accepted = [for (final e in (sendReceipt?['accepted'] as List? ?? const [])) '$e'];
      final rejected = [for (final e in (sendReceipt?['rejected'] as List? ?? const [])) '$e'];
      if (sendReceipt != null &&
          rejected.isNotEmpty &&
          !draft.to.every((t) => accepted.contains(t))) {
        status = HostItemStatus.failed;
        message = '部分收件人被拒，已送出的外部邮件不可撤回（accepted: ${accepted.join(', ')}; rejected: ${rejected.join(', ')})';
        receipt = {
          ...jsonSafeMap(sendReceipt),
          'digest': expectedDigest,
          'evidence': mailAdapter.evidenceLabel,
        };
      } else {
        status = HostItemStatus.completed;
        receipt = {
          if (sendReceipt != null) ...jsonSafeMap(sendReceipt),
          'messageId': messageId,
          'digest': expectedDigest,
          'verifiedReadback': true,
          'evidence': mailAdapter.evidenceLabel,
        };
        message = sendError != null
            ? '原发送回执丢失，已按原动作 ID 回查到发件记录并核对正文一致，未重复发送（${mailAdapter.evidenceLabel}）'
            : '已回读核实发出内容一致（${mailAdapter.evidenceLabel}，Message-ID $messageId）';
      }
    } else {
      status = HostItemStatus.unverified;
      message = '未查到可核实的已发记录，保持待核实；未自动重发，避免重复邮件。';
      receipt = receipt == null ? null : jsonSafeMap(receipt!);
    }
    await _persist({'actionId': actionId});
    busy = false;
    notifyListeners();
    return status == HostItemStatus.completed;
  }

  Future<bool> _reconcileByActionId(String actionId) async {
    if (actionId.isEmpty || adapter == null) {
      status = HostItemStatus.unverified;
      notifyListeners();
      return false;
    }
    final found = await adapter!.findByActionId(actionId);
    if (found != null && _storedMatchesDraft(found, draft, actionId)) {
      status = HostItemStatus.completed;
      final mid = '${found['messageId'] ?? ''}';
      receipt = {
        'messageId': mid,
        'digest': draft.digest,
        'verifiedReadback': true,
        'evidence': adapter!.evidenceLabel,
      };
      message = '重启后按原动作 ID 核对到已发记录（未重复发送，${adapter!.evidenceLabel}）';
      await _persist({'actionId': actionId});
      notifyListeners();
      return true;
    }
    status = HostItemStatus.unverified;
    message = '重启后未能核对到原动作发件记录，保持待核实（未自动重发）。';
    await _persist({'actionId': actionId});
    notifyListeners();
    return false;
  }

  Future<void> manualReconcile() async {
    final saved = await host.getWidgetState(storageKey);
    final actionId = '${saved?['actionId'] ?? ''}';
    if (status == HostItemStatus.unverified) {
      await _reconcileByActionId(actionId);
    }
  }

  bool _storedMatchesDraft(
      Map<String, Object?> stored, EmailDraftData expected, String actionId) {
    final storedDraft = stored['draft'] is Map
        ? Map<String, Object?>.from(stored['draft'] as Map)
        : stored;
    final parsed = EmailDraftData.fromJson(storedDraft);
    List<String> sorted(List<String> l) => [...l]..sort();
    String attSig(Map<String, Object?> a) =>
        '${a['name'] ?? ''}|${a['size'] ?? ''}|${a['sha256'] ?? ''}';
    final att1 = sorted([for (final a in parsed.attachments) attSig(a)]);
    final att2 = sorted([for (final a in expected.attachments) attSig(a)]);
    if (stored['actionId'] != null && stored['actionId'] != actionId) return false;
    return parsed.account == expected.account &&
        parsed.subject == expected.subject &&
        parsed.body == expected.body &&
        sorted(parsed.to).join('|') == sorted(expected.to).join('|') &&
        sorted(parsed.cc).join('|') == sorted(expected.cc).join('|') &&
        att1.join('~~') == att2.join('~~');
  }

  Future<bool> _attachmentsStillCurrent() async {
    final paths = [
      for (final a in draft.attachments)
        if (a['path'] is String && a['expectedSize'] != null) a['path'] as String,
    ];
    if (paths.isEmpty) return true;
    final snap = await host.getFilesSnapshot();
    if (snap == null || snap['files'] is! List) return false;
    final rows = [
      for (final r in snap['files'] as List)
        if (r is Map) r,
    ];
    for (final a in draft.attachments) {
      final p = a['path'];
      final expectedSize = a['expectedSize'];
      if (p is String && expectedSize != null) {
        final matches = [for (final r in rows) if (r['path'] == p) r];
        if (matches.length != 1 ||
            (matches.first['size'] as num?)?.toInt() != (expectedSize as num).toInt()) {
          return false;
        }
      }
    }
    return true;
  }
}
