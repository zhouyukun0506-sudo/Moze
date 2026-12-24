// Moze 0.7.0 F4 bounded external-confirmation checks.
//
// Uses only the explicitly bound authorized account + thread. Results are
// evidence candidates; mozeEvaluateFollowUpCase remains the single owner of
// completion rules. No model, sending or mailbox mutation is involved.
import 'assistant_store_700.dart';
import 'followup_watch_700.dart';
import 'v070_followup_sources.dart';
import 'v070_platform.dart';

class MozeV070FollowUpCheckOutcome {
  const MozeV070FollowUpCheckOutcome({
    required this.caseId,
    required this.status,
    required this.message,
    required this.checkedSource,
    this.code,
  });

  final String caseId;
  final MozeFollowUpStatus status;
  final String message;
  final bool checkedSource;
  final String? code;
}

class MozeV070FollowUpEvidenceChecker {
  MozeV070FollowUpEvidenceChecker._();
  static final MozeV070FollowUpEvidenceChecker shared =
      MozeV070FollowUpEvidenceChecker._();

  final Map<String, Future<List<MozeV070FollowUpCheckOutcome>>> _inFlight = {};

  bool _eligible(MozeFollowUpCase item) =>
      item.category == MozeFollowUpCategory.waitingThem &&
      item.evidenceKind == 'external_confirmation' &&
      item.status != MozeFollowUpStatus.suggested &&
      item.status != MozeFollowUpStatus.fulfilled &&
      item.status != MozeFollowUpStatus.cancelled;

  String? _clean(String? raw) {
    final value = raw?.trim();
    return value == null || value.isEmpty ? null : value;
  }

  String? _accountOf(MozeFollowUpCase item) =>
      _clean(item.counterpartAccountId ?? item.allowedAccounts.firstOrNull);

  String? _threadOf(MozeFollowUpCase item) =>
      _clean(item.counterpartThreadId ?? item.allowedThreadIds.firstOrNull);

  bool _autoReply(String subject, String text) {
    final sample = '$subject\n$text';
    return RegExp(
      r'自动回复|自动答复|外出回复|不在办公室|休假中|'
      r'\bauto(?:matic(?:ally)?)?[- ]?reply\b|\bout of (?:the )?office\b|'
      r'\baway from (?:the )?office\b|\bauto[- ]?submitted\b|'
      r'\bdo not reply\b|\bvacation reply\b',
      caseSensitive: false,
    ).hasMatch(sample);
  }

  String _normalizeAddress(String? raw) {
    if (raw == null) return '';
    final value = raw.trim();
    final match = RegExp(r'<([^<>\s]+@[^<>\s]+)>').firstMatch(value);
    return (match?.group(1) ?? value).trim().toLowerCase();
  }

  List<MozeEvidenceEvent> _eventsFromResponse(
    MozeFollowUpCase item, {
    required String accountId,
    required String threadId,
    required Map<String, Object?> response,
    required int nowMs,
  }) {
    final mailboxAddress =
        _normalizeAddress(response['mailboxAddress'] as String?);
    final rawMessages = response['messages'];
    if (rawMessages is! List) return const [];
    final out = <MozeEvidenceEvent>[];
    for (final raw in rawMessages) {
      if (raw is! Map) continue;
      final row = Map<String, Object?>.from(raw);
      final id = row['id'] is String ? (row['id'] as String).trim() : '';
      final messageThread =
          row['threadId'] is String ? (row['threadId'] as String).trim() : '';
      final at = row['at'] is num ? (row['at'] as num).toInt() : 0;
      if (id.isEmpty ||
          messageThread != threadId ||
          at <= 0 ||
          at < item.createdAtMs ||
          at > nowMs + 5 * 60 * 1000) {
        continue;
      }
      final from = row['from'] is String ? (row['from'] as String).trim() : '';
      final senderAddress = _normalizeAddress(
        row['senderAddress'] is String ? row['senderAddress'] as String : from,
      );
      final subject =
          row['subject'] is String ? (row['subject'] as String).trim() : '';
      final textPrimary =
          row['text'] is String ? (row['text'] as String).trim() : '';
      final preview =
          row['preview'] is String ? (row['preview'] as String).trim() : '';
      final text = textPrimary.isNotEmpty ? textPrimary : preview;
      final cc = row['cc'] is String ? (row['cc'] as String).trim() : '';
      final fromMailbox = mailboxAddress.isNotEmpty &&
          senderAddress.isNotEmpty &&
          senderAddress == mailboxAddress;
      out.add(MozeEvidenceEvent(
        id: 'email:$accountId:$id',
        kind: 'email',
        atMs: at,
        workspace: item.workspace,
        accountId: accountId,
        threadId: messageThread,
        senderName: from,
        senderAddress: senderAddress,
        fromAssistant: fromMailbox,
        autoReply: _autoReply(subject, text),
        // Conservative: a message that explicitly carries other CC recipients
        // is never auto-accepted as the bound external party's confirmation.
        isCc: cc.isNotEmpty,
        subject: subject,
        text: [subject, text].where((s) => s.isNotEmpty).join('\n'),
        sourceId: id,
      ));
    }
    return out;
  }

  MozeEvidenceEvent _unavailableEvidence(
    MozeFollowUpCase item, {
    required String accountId,
    required String threadId,
    required int nowMs,
    required bool revoked,
  }) =>
      MozeEvidenceEvent(
        id: 'source:${item.id}:$nowMs',
        kind: 'email',
        atMs: nowMs,
        workspace: item.workspace,
        accountId: accountId,
        threadId: threadId,
        revoked: revoked,
        offline: !revoked,
      );

  Future<List<MozeV070FollowUpCheckOutcome>> checkWorkspace(
    String workspace, {
    int? nowMs,
    String? caseId,
  }) {
    final key = '$workspace|${caseId ?? '*'}';
    final running = _inFlight[key];
    if (running != null) return running;
    final future = _checkWorkspace(workspace, nowMs: nowMs, caseId: caseId);
    _inFlight[key] = future;
    return future.whenComplete(() {
      if (identical(_inFlight[key], future)) _inFlight.remove(key);
    });
  }

  Future<List<MozeV070FollowUpCheckOutcome>> _checkWorkspace(
    String workspace, {
    int? nowMs,
    String? caseId,
  }) async {
    final store = MozeAssistant700Store.shared;
    await store.ensureLoaded(workspace);
    final now = nowMs ?? DateTime.now().millisecondsSinceEpoch;
    final cases = store
        .casesFor(workspace)
        .where(
            (item) => _eligible(item) && (caseId == null || item.id == caseId))
        .toList(growable: false);
    if (cases.isEmpty) return const [];

    final accounts =
        await MozeV070FollowUpSourceReader.shared.loadMailAccounts();
    final byId = <String, List<MozeV070ConnectedMailAccount>>{};
    for (final account in accounts.accounts) {
      (byId[account.id] ??= []).add(account);
    }
    final inventoryUnavailable =
        accounts.unavailableSources.contains('Gmail / Outlook');
    final outcomes = <MozeV070FollowUpCheckOutcome>[];
    for (final item in cases) {
      final accountId = _accountOf(item);
      final threadId = _threadOf(item);
      if (accountId == null || threadId == null) {
        outcomes.add(MozeV070FollowUpCheckOutcome(
          caseId: item.id,
          status: item.status,
          message: '账号或线程尚未绑定完整，保持无法核实',
          checkedSource: false,
          code: 'incomplete_binding',
        ));
        continue;
      }
      final records = byId[accountId] ?? const <MozeV070ConnectedMailAccount>[];
      final candidates = records
          .where((account) => account.supportsAutoCheck && account.active)
          .toList(growable: false);
      if (candidates.isEmpty) {
        final directOnly = records.any((account) => !account.supportsAutoCheck);
        final inactiveAuto = records
            .any((account) => account.supportsAutoCheck && !account.active);
        final code = directOnly
            ? 'manual_only'
            : inactiveAuto
                ? 'source_revoked'
                : inventoryUnavailable
                    ? 'source_unavailable'
                    : 'account_not_connected';
        final revoked = code == 'source_revoked';
        final updated = await store.applyFollowUpEvidence(
          workspace,
          item.id,
          [
            _unavailableEvidence(
              item,
              accountId: accountId,
              threadId: threadId,
              nowMs: now,
              revoked: revoked,
            ),
          ],
        );
        outcomes.add(MozeV070FollowUpCheckOutcome(
          caseId: item.id,
          status: updated?.status ?? item.status,
          message: directOnly
              ? '这个邮箱目前只支持手动核对，不能自动判定完成'
              : (revoked
                  ? '授权账号已不可用，保持无法核实'
                  : (code == 'account_not_connected'
                      ? '绑定的邮箱账号当前未连接，保持无法核实'
                      : '邮箱来源暂不可用，保持无法核实')),
          checkedSource: false,
          code: code,
        ));
        continue;
      }
      final account = candidates.first;
      final response = await MozeV070Native.instance.followUpMail(
        service: account.service,
        accountId: account.id,
        threadId: threadId,
        sinceMs: item.createdAtMs,
      );
      if (response['ok'] != true) {
        final code = response['code'] is String
            ? response['code'] as String
            : 'source_unavailable';
        final revoked = code == 'source_revoked';
        final updated = await store.applyFollowUpEvidence(
          workspace,
          item.id,
          [
            _unavailableEvidence(
              item,
              accountId: accountId,
              threadId: threadId,
              nowMs: now,
              revoked: revoked,
            ),
          ],
        );
        outcomes.add(MozeV070FollowUpCheckOutcome(
          caseId: item.id,
          status: updated?.status ?? item.status,
          message: revoked ? '授权来源不可用或已撤权，仍无法核实' : '邮箱来源当前离线或暂不可用，仍无法核实',
          checkedSource: false,
          code: code,
        ));
        continue;
      }
      // Never guess whether a message is our own reply. If the host cannot
      // name the mailbox that was read, external confirmation cannot be
      // verified safely and stays inconclusive.
      if (_normalizeAddress(response['mailboxAddress'] as String?).isEmpty) {
        final updated = await store.applyFollowUpEvidence(
          workspace,
          item.id,
          [
            _unavailableEvidence(
              item,
              accountId: accountId,
              threadId: threadId,
              nowMs: now,
              revoked: false,
            ),
          ],
        );
        outcomes.add(MozeV070FollowUpCheckOutcome(
          caseId: item.id,
          status: updated?.status ?? item.status,
          message: '无法核对邮箱自身地址，保持无法核实',
          checkedSource: false,
          code: 'mailbox_identity_unavailable',
        ));
        continue;
      }
      final events = _eventsFromResponse(
        item,
        accountId: accountId,
        threadId: threadId,
        response: response,
        nowMs: now,
      );
      if (events.isEmpty) {
        outcomes.add(MozeV070FollowUpCheckOutcome(
          caseId: item.id,
          status: item.status,
          message: '已核对来源，暂未发现新的邮件证据',
          checkedSource: true,
        ));
        continue;
      }
      final evaluation = mozeEvaluateFollowUpCase(item, events);
      final updated = await store.applyFollowUpEvidence(
        workspace,
        item.id,
        events,
      );
      final status = updated?.status ?? evaluation.status;
      final message = switch (status) {
        MozeFollowUpStatus.fulfilled =>
          updated?.completionReason?.isNotEmpty == true
              ? updated!.completionReason!
              : evaluation.reason,
        MozeFollowUpStatus.newReply => '有新回复，但还没有满足完成条件',
        MozeFollowUpStatus.unknown => '来源证据不足或暂不可用，保持无法核实',
        _ => '已核对来源，尚未确认完成',
      };
      outcomes.add(MozeV070FollowUpCheckOutcome(
        caseId: item.id,
        status: status,
        message: message,
        checkedSource: true,
        code: evaluation.reason,
      ));
    }
    return outcomes;
  }
}
