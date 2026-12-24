import 'dart:async';

import 'package:fl_clash/ui/shape.dart';
import 'package:fl_clash/ui/surface.dart';
import 'package:material_ui/material_ui.dart';

import '../app_icon.dart';
import '../core/moze_bridge.dart';
import 'moze_product_components.dart';
import '../core/moze_diagnostics_log.dart';

/// Delivery facts are separate from the assistant's answer. Only a real
/// receipt (a server transcript row or an explicit send-status confirmation)
/// may move an entry to [MozeSendStatus.delivered].
enum MozeSendStatus { queuedOnPhone, delivered, awaitingConfirmation, failed }

String mozeSendStatusText(MozeSendStatus status, {required bool chinese}) =>
    switch (status) {
      MozeSendStatus.queuedOnPhone =>
        chinese ? '已存入本机待发' : 'Saved on this phone',
      MozeSendStatus.delivered => chinese ? '已送达' : 'Delivered',
      MozeSendStatus.awaitingConfirmation =>
        chinese ? '发送结果待确认' : 'Pending confirmation',
      MozeSendStatus.failed => chinese ? '未送达' : 'Not delivered',
    };

IconData mozeSendStatusIcon(MozeSendStatus status) => switch (status) {
      MozeSendStatus.queuedOnPhone => Icons.schedule_send_outlined,
      MozeSendStatus.delivered => Icons.check_circle_outline,
      MozeSendStatus.awaitingConfirmation => Icons.help_outline,
      MozeSendStatus.failed => Icons.error_outline,
    };

MozeTone mozeSendStatusTone(MozeSendStatus status) => switch (status) {
      MozeSendStatus.queuedOnPhone => MozeTone.active,
      MozeSendStatus.delivered => MozeTone.neutral,
      MozeSendStatus.awaitingConfirmation => MozeTone.attention,
      MozeSendStatus.failed => MozeTone.error,
    };

/// A stable, non-cryptographic digest used for local keys and payload
/// matching. It never replaces authentication or server-side identity checks.
String mozeStableDigest(String value) {
  var a = 0x811c9dc5;
  var b = 0x9e3779b9;
  for (final unit in value.codeUnits) {
    a = ((a ^ unit) * 0x01000193) & 0xffffffff;
    b = ((b ^ (unit ^ 0x5bd1e995)) * 0x85ebca6b) & 0xffffffff;
    b = ((b << 13) | (b >> 19)) & 0xffffffff;
  }
  String hex(int v) => (v & 0xffffffff).toRadixString(16).padLeft(8, '0');
  return '${hex(a)}${hex(b)}${hex(a ^ b)}${hex((a + b) & 0xffffffff)}';
}

String mozeDeliveryFingerprint({
  required String workspace,
  required String botId,
  required String groupId,
  required String threadId,
  required String text,
  String? replyToId,
  bool goal = false,
  String? followUp,
}) =>
    mozeStableDigest(
        [workspace, botId, groupId, threadId, text, replyToId ?? '', goal ? 'g' : 'c', followUp ?? '']
            .join('\u0000'));

class MozeDeliveryEntry {
  const MozeDeliveryEntry({
    required this.sendId,
    required this.workspace,
    required this.botId,
    required this.groupId,
    required this.threadId,
    required this.status,
    this.messageId,
    this.createdAt,
    this.fingerprint,
    this.reason,
    this.text,
  });

  final String sendId;
  final String workspace;
  final String botId;
  final String groupId;
  final String threadId;
  final MozeSendStatus status;
  final String? messageId;
  final DateTime? createdAt;
  final String? fingerprint;
  final String? reason;

  /// Preview only in this process's memory. It is deliberately never written
  /// to the persisted delivery ledger, so a restart or another workspace
  /// cannot recover message bodies from that record.
  final String? text;

  bool get isPending => status != MozeSendStatus.delivered;
  bool get cancellable => status == MozeSendStatus.queuedOnPhone;

  String get threadKey => '$botId|$groupId|$threadId';

  MozeDeliveryEntry copyWith({
    MozeSendStatus? status,
    String? messageId,
    String? reason,
    String? text,
  }) =>
      MozeDeliveryEntry(
        sendId: sendId,
        workspace: workspace,
        botId: botId,
        groupId: groupId,
        threadId: threadId,
        status: status ?? this.status,
        messageId: messageId ?? this.messageId,
        createdAt: createdAt,
        fingerprint: fingerprint,
        reason: reason ?? this.reason,
        text: text ?? this.text,
      );

  Map<String, Object?> toRecord() => {
        'sendId': sendId,
        'status': switch (status) {
          MozeSendStatus.queuedOnPhone => 'queued',
          MozeSendStatus.delivered => 'delivered',
          MozeSendStatus.awaitingConfirmation => 'awaiting',
          MozeSendStatus.failed => 'failed',
        },
        if (messageId != null) 'messageId': messageId,
        if (createdAt != null) 'at': createdAt!.millisecondsSinceEpoch,
        if (fingerprint != null) 'fingerprint': fingerprint,
        if (reason != null) 'reason': reason,
      };

  static MozeSendStatus? _parseStatus(Object? raw) => switch (raw) {
        'queued' => MozeSendStatus.queuedOnPhone,
        'delivered' => MozeSendStatus.delivered,
        'awaiting' => MozeSendStatus.awaitingConfirmation,
        'failed' => MozeSendStatus.failed,
        _ => null,
      };

  static MozeDeliveryEntry? fromRecord(
      Object? raw, String workspace, String botId, String groupId, String threadId) {
    if (raw is! Map) return null;
    final sendId = raw['sendId'];
    final status = _parseStatus(raw['status']);
    if (sendId is! String ||
        !RegExp(r'^[A-Za-z0-9_-]{4,120}$').hasMatch(sendId) ||
        status == null) {
      return null;
    }
    final at = raw['at'];
    final messageId = raw['messageId'];
    final fingerprint = raw['fingerprint'];
    final reason = raw['reason'];
    return MozeDeliveryEntry(
      sendId: sendId,
      workspace: workspace,
      botId: botId,
      groupId: groupId,
      threadId: threadId,
      status: status,
      messageId: messageId is String && messageId.isNotEmpty && messageId.length <= 200
          ? messageId
          : null,
      createdAt: at is int && at > 0 ? DateTime.fromMillisecondsSinceEpoch(at) : null,
      fingerprint: fingerprint is String && fingerprint.length == 32 ? fingerprint : null,
      reason: reason is String && reason.length <= 40 ? reason : null,
    );
  }
}

/// Durable, workspace-scoped delivery ledger. Only identifiers, states and a
/// one-way payload digest are stored through the existing local state channel;
/// message bodies stay in memory or in the encrypted relay outbox.
class MozeDeliveryLedger {
  MozeDeliveryLedger._(this.workspace);

  final String workspace;
  // Each widget-test body (and each production isolate) runs in one zone;
  // keying by zone keeps independent tests from sharing in-memory state.
  static final _byZone = Expando<Map<String, MozeDeliveryLedger>>('mozeDeliveryLedgers');
  static Map<String, MozeDeliveryLedger> get _byWorkspace =>
      _byZone[Zone.current] ??= <String, MozeDeliveryLedger>{};
  static final _maxEntries = 48;
  static const _maxAge = Duration(days: 7);

  final _entries = <String, MozeDeliveryEntry>{};
  Future<void>? _loading;
  Future<void> _writing = Future<void>.value();
  bool _loaded = false;

  static String storageKeyFor(String workspace) =>
      'moze_dlv_${mozeStableDigest('ws:$workspace')}';

  static MozeDeliveryLedger forWorkspace(String workspace) =>
      _byWorkspace.putIfAbsent(workspace, () => MozeDeliveryLedger._(workspace));

  /// Test-only: clear cached ledgers so widget tests do not share delivery
  /// state across independent scenarios.
  static void resetForTesting() {
    final ledgers = _byZone[Zone.current];
    if (ledgers == null) return;
    for (final ledger in ledgers.values) {
      ledger._entries.clear();
      ledger._loaded = false;
      ledger._loading = null;
      ledger._writing = Future<void>.value();
    }
    ledgers.clear();
  }

  String get storageKey => storageKeyFor(workspace);

  Future<void> ensureLoaded() {
    if (_loaded) return Future<void>.value();
    return _loading ??= _load();
  }

  Future<void> _load() async {
    try {
      final raw = await mozeFrontendChannel.invokeMapMethod<String, Object?>(
        'getWidgetState',
        {'key': storageKey},
      ).timeout(const Duration(seconds: 5));
      if (raw == null || raw.isEmpty) return;
      if (raw['v'] != 1 || raw['workspace'] != workspace) return;
      final rows = raw['entries'];
      if (rows is! List) return;
      final parsed = <String, MozeDeliveryEntry>{};
      for (final row in rows) {
        if (row is! Map) continue;
        final entry = MozeDeliveryEntry.fromRecord(
            row,
            workspace,
            '${row['botId'] ?? ''}',
            '${row['groupId'] ?? ''}',
            '${row['threadId'] ?? ''}');
        if (entry == null) continue;
        if (entry.botId.length > 120 ||
            entry.groupId.length > 120 ||
            entry.threadId.length > 120 ||
            entry.botId.contains('|') ||
            entry.groupId.contains('|') ||
            entry.threadId.contains('|')) {
          continue;
        }
        parsed[entry.sendId] = entry;
      }
      // In-memory text/preview or newer state recorded before load finished
      // wins for the same id.
      for (final entry in _entries.values) {
        final old = parsed[entry.sendId];
        parsed[entry.sendId] = entry.copyWith(
          text: entry.text ?? old?.text,
        );
      }
      _entries
        ..clear()
        ..addAll(parsed);
      _prune();
    } catch (e, st) {
          // Missing plugin, old host or a malformed record: keep in-memory state.
          mozeLog.warn('moze_delivery_status', 'caught exception in moze_delivery_status._prune', e, st);
        } finally {
      _loaded = true;
      _loading = null;
    }
  }

  void _prune() {
    final now = DateTime.now();
    _entries.removeWhere((_, entry) {
      final at = entry.createdAt;
      if (at != null && now.difference(at) > _maxAge) return true;
      return false;
    });
    if (_entries.length <= _maxEntries) return;
    final ordered = _entries.values.toList()
      ..sort((a, b) {
        final ap = a.isPending ? 0 : 1;
        final bp = b.isPending ? 0 : 1;
        if (ap != bp) return ap.compareTo(bp);
        return (a.createdAt?.millisecondsSinceEpoch ?? 0)
            .compareTo(b.createdAt?.millisecondsSinceEpoch ?? 0);
      });
    final keep = ordered.skip(ordered.length - _maxEntries).map((e) => e.sendId).toSet();
    _entries.removeWhere((id, _) => !keep.contains(id));
  }

  Future<void> _persist() {
    final snapshot = _entries.values.map((entry) {
      final row = entry.toRecord();
      return {
        ...row,
        'botId': entry.botId,
        'groupId': entry.groupId,
        'threadId': entry.threadId,
      };
    }).toList(growable: false);
    final state = <String, Object?>{
      'v': 1,
      'workspace': workspace,
      'entries': snapshot,
    };
    final next = _writing.then((_) async {
      try {
        await mozeFrontendChannel.invokeMethod<void>(
          'saveWidgetState',
          {'key': storageKey, 'state': state},
        ).timeout(const Duration(seconds: 5));
      } catch (e, st) {
          // Persistence is best effort; the visible state remains accurate for // this process and server receipts still reconcile on next load.
          mozeLog.warn('moze_delivery_status', 'caught exception in moze_delivery_status.Duration', e, st);
        }
    });
    _writing = next;
    return next;
  }

  List<MozeDeliveryEntry> get entries => List.unmodifiable(_entries.values);
  List<MozeDeliveryEntry> get pendingEntries =>
      List.unmodifiable(_entries.values.where((e) => e.isPending));

  MozeDeliveryEntry? bySendId(String sendId) => _entries[sendId];

  List<MozeDeliveryEntry> forThread({
    required String botId,
    required String groupId,
    required String threadId,
  }) =>
      List.unmodifiable(_entries.values.where((e) =>
          e.botId == botId && e.groupId == groupId && e.threadId == threadId));

  MozeDeliveryEntry? pendingByFingerprint(String fingerprint) {
    for (final entry in _entries.values) {
      if (entry.status == MozeSendStatus.awaitingConfirmation &&
          entry.fingerprint == fingerprint) {
        return entry;
      }
    }
    return null;
  }

  Future<void> record(MozeDeliveryEntry entry, {String? text}) async {
    if (entry.workspace != workspace) return;
    await ensureLoaded();
    final existing = _entries[entry.sendId];
    _entries[entry.sendId] = entry.copyWith(text: text ?? existing?.text);
    _prune();
    await _persist();
  }

  Future<void> markDelivered(String sendId, {String? messageId}) async {
    await ensureLoaded();
    final existing = _entries[sendId];
    if (existing == null) return;
    _entries[sendId] = existing.copyWith(
      status: MozeSendStatus.delivered,
      messageId: messageId,
    );
    await _persist();
  }

  Future<void> markStatus(String sendId, MozeSendStatus status,
      {String? messageId, String? reason}) async {
    await ensureLoaded();
    final existing = _entries[sendId];
    if (existing == null) return;
    _entries[sendId] = existing.copyWith(
      status: status,
      messageId: messageId,
      reason: reason,
    );
    await _persist();
  }

  Future<void> remove(String sendId) async {
    await ensureLoaded();
    if (_entries.remove(sendId) == null) return;
    await _persist();
  }

  Future<void> reconcileSnapshot(List<Map<String, Object?>> messages) async {
    await ensureLoaded();
    var changed = false;
    for (final message in messages) {
      final sendId = message['sendId'];
      if (sendId is! String || sendId.isEmpty) continue;
      final existing = _entries[sendId];
      if (existing == null ||
          existing.status == MozeSendStatus.delivered) {
        continue;
      }
      final id = message['id'];
      _entries[sendId] = existing.copyWith(
        status: MozeSendStatus.delivered,
        messageId: id is String && id.isNotEmpty ? id : existing.messageId,
      );
      changed = true;
    }
    if (changed) {
      _prune();
      await _persist();
    }
  }

  static Future<List<MozeDeliveryEntry>> loadPendingForWorkspace(
      String workspace) async {
    final ledger = forWorkspace(workspace);
    await ledger.ensureLoaded();
    return ledger.pendingEntries;
  }
}

String _statusText(BuildContext context, String en, String zh) =>
    Localizations.localeOf(context).languageCode.toLowerCase().startsWith('zh')
        ? zh
        : en;

/// Compact status line under a message or inside a pending delivery row.
class MozeMessageDeliveryStatus extends StatelessWidget {
  const MozeMessageDeliveryStatus({
    super.key,
    required this.status,
    this.detail,
    this.onCancel,
    this.cancelLabel,
    this.cancelTooltip,
    this.text,
    this.alignment = MainAxisAlignment.end,
  });

  final MozeSendStatus status;
  final String? detail;
  final VoidCallback? onCancel;
  final String? cancelLabel;
  final String? cancelTooltip;
  final String? text;
  final MainAxisAlignment alignment;

  @override
  Widget build(BuildContext context) {
    final chinese =
        Localizations.localeOf(context).languageCode.toLowerCase().startsWith('zh');
    final label = text ?? mozeSendStatusText(status, chinese: chinese);
    final color = MozeStyle.color(context, mozeSendStatusTone(status));
    final children = <Widget>[
      AppIcon(mozeSendStatusIcon(status),
          size: 15, color: color, semanticLabel: label),
      const SizedBox(width: 5),
      Text(
        detail == null || detail!.isEmpty ? label : '$label · ${detail!}',
        maxLines: 2,
        overflow: TextOverflow.ellipsis,
        style: MozeStyle.metadata(context).copyWith(
          color: status == MozeSendStatus.delivered
              ? Theme.of(context).colorScheme.onSurfaceVariant
              : color,
          fontWeight: status == MozeSendStatus.delivered
              ? FontWeight.w400
              : FontWeight.w600,
        ),
      ),
    ];
    final cancel = onCancel == null
        ? null
        : TextButton(
            onPressed: onCancel,
            style: TextButton.styleFrom(
              minimumSize: const Size(48, 40),
              padding: const EdgeInsets.symmetric(horizontal: 8),
              tapTargetSize: MaterialTapTargetSize.padded,
              visualDensity: VisualDensity.compact,
            ),
            child: Tooltip(
              message: cancelTooltip ?? cancelLabel ?? label,
              child: Text(cancelLabel ?? _statusText(context, 'Cancel', '撤回')),
            ),
          );
    return Semantics(
      container: true,
      label: detail == null || detail!.isEmpty ? label : '$label, ${detail!}',
      child: ExcludeSemantics(
        child: Row(
          mainAxisAlignment: alignment,
          mainAxisSize: MainAxisSize.min,
          children: [
            Flexible(child: Wrap(
              crossAxisAlignment: WrapCrossAlignment.center,
              alignment: WrapAlignment.end,
              children: children,
            )),
            if (cancel != null) ...[const SizedBox(width: 2), cancel],
          ],
        ),
      ),
    );
  }
}

/// A message that is visible because this phone still holds it (queued,
/// awaiting confirmation or explicitly failed). It mirrors the user bubble
/// shape and adds the delivery state beneath it.
class MozeLocalDeliveryRow extends StatelessWidget {
  const MozeLocalDeliveryRow({
    super.key,
    required this.entry,
    this.onCancel,
    this.cancelLabel,
    this.cancelTooltip,
  });

  final MozeDeliveryEntry entry;
  final VoidCallback? onCancel;
  final String? cancelLabel;
  final String? cancelTooltip;

  @override
  Widget build(BuildContext context) {
    final chinese =
        Localizations.localeOf(context).languageCode.toLowerCase().startsWith('zh');
    final color = Theme.of(context).colorScheme;
    final preview = entry.text?.trim();
    final status = mozeSendStatusText(entry.status, chinese: chinese);
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 7),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.end,
        children: [
          ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 560),
            child: DecoratedBox(
              decoration: ShapeDecoration(
                color: Color.alphaBlend(
                    color.primary.withValues(
                        alpha: color.brightness == Brightness.dark ? .18 : .09),
                    SurfaceLevel.card.colorOf(color)),
                shape: const RoundedSuperellipseBorder(
                    borderRadius: BorderRadius.only(
                        topLeft: Radius.circular(AppCorner.lg),
                        topRight: Radius.circular(AppCorner.lg),
                        bottomLeft: Radius.circular(AppCorner.lg),
                        bottomRight: Radius.circular(AppCorner.sm))),
              ),
              child: Padding(
                padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 9),
                child: preview == null || preview.isEmpty
                    ? Text(
                        status,
                        style: MozeStyle.metadata(context).copyWith(
                          color: MozeStyle.color(context, mozeSendStatusTone(entry.status)),
                        ),
                      )
                    : Semantics(
                        label: preview,
                        child: ExcludeSemantics(
                          child: RichText(
                            maxLines: 4,
                            overflow: TextOverflow.ellipsis,
                            text: TextSpan(
                              text: preview,
                              style: Theme.of(context).textTheme.bodyMedium,
                            ),
                          ),
                        ),
                      ),
              ),
            ),
          ),
          const SizedBox(height: 3),
          MozeMessageDeliveryStatus(
            key: ValueKey('delivery-status-${entry.sendId}'),
            status: entry.status,
            onCancel: onCancel,
            cancelLabel: cancelLabel,
            cancelTooltip: cancelTooltip,
          ),
        ],
      ),
    );
  }
}
