import 'dart:async';
import 'dart:convert';
import 'dart:math';
import '../core/moze_bridge.dart';
import '../core/moze_diagnostics_log.dart';

export 'moze_delivery_status.dart';

typedef PhoneDeliveryRequest = Future<Map<String, Object?>> Function(
  String kind,
  Map<String, Object?> body,
);

enum PhoneDeliveryState { delivered, pending, refused }

class PhoneDeliveryException implements Exception {
  const PhoneDeliveryException({required this.retryable});
  final bool retryable;
}

/// The answer to "did an earlier attempt with this sendId reach the peer?"
/// [unknown] means the endpoint could not verify it (an older host or a
/// network failure); callers must keep the item pending instead of resending.
enum PhoneVerificationOutcome { confirmed, absent, unknown, conflict }

class PhoneVerificationResult {
  const PhoneVerificationResult.confirmed({this.messageId})
      : outcome = PhoneVerificationOutcome.confirmed;
  const PhoneVerificationResult.absent()
      : outcome = PhoneVerificationOutcome.absent,
        messageId = null;
  const PhoneVerificationResult.unknown()
      : outcome = PhoneVerificationOutcome.unknown,
        messageId = null;
  const PhoneVerificationResult.conflict()
      : outcome = PhoneVerificationOutcome.conflict,
        messageId = null;
  final PhoneVerificationOutcome outcome;
  final String? messageId;
}

typedef PhoneDeliveryVerify = Future<PhoneVerificationResult> Function(
  String kind,
  Map<String, Object?> item,
);

enum PhoneCancelOutcome { cancelled, notFound, notCancellable, failed, closed }

class PhoneCancelResult {
  const PhoneCancelResult(this.outcome, {this.text, this.messageId});
  final PhoneCancelOutcome outcome;
  final String? text;
  final String? messageId;
}

/// Opaque key for the server's existing sendId ledger. A new lease or relay
/// ticket is not a new message; the same id must reach the actual chat server.
String phoneDeliveryId() {
  final random = Random.secure();
  return 'moze_${List.generate(32, (_) => random.nextInt(256).toRadixString(16).padLeft(2, '0')).join()}';
}

/// A failed write must not appear to be queued. The mobile store scopes each
/// key to the current native pairing too; macOS scopes to the grant generation.
/// Both sides encrypt with authenticated scope data and enforce CAS on disk.
class PhoneDeliveryQueue {
  PhoneDeliveryQueue.forThread({
    required String deviceId,
    required String botId,
    required String threadId,
    required String grantId,
  }) : _scope = {
          'deviceId': deviceId,
          'botId': botId,
          'threadId': threadId,
          'grantId': grantId,
        } {
    if (!_id.hasMatch(deviceId) ||
        !_id.hasMatch(botId) ||
        !_id.hasMatch(threadId) ||
        (grantId != 'paired-mac' && !_grant.hasMatch(grantId))) {
      throw const FormatException('Invalid outbox scope');
    }
  }

  static final _id = RegExp(r'^[0-9a-zA-Z_-]{1,128}$');
  static final _grant = RegExp(
      r'^[0-9a-f]{8}-[0-9a-f]{4}-4[0-9a-f]{3}-[89ab][0-9a-f]{3}-[0-9a-f]{12}$');
  static final _client = RegExp(r'^moze_[0-9a-f]{64}$');
  static final _hash = RegExp(r'^[0-9a-f]{64}$');
  static final _busy = <String, Future<void>>{};
  static final _retired = <String, int>{};
  final Map<String, String> _scope;
  late final String _key = jsonEncode(_scope);
  List<Map<String, Object?>> _items = [];
  String? _storageId;
  String _rev = '';
  bool _closed = false;
  int get pendingCount => _items.length;
  bool get isPending => _items.isNotEmpty;
  bool get blocked => _items.any((row) => row['blocked'] == true);
  String? get pendingMessage => _items
      .where((row) => row['kind'] == 'chat.send' && row['blocked'] != true)
      .firstOrNull?['text'] as String?;
  String? get heldId =>
      _items.where((row) => row['blocked'] == true).firstOrNull?['id']
          as String?;
  String? get heldText =>
      _items.where((row) => row['blocked'] == true).firstOrNull?['text']
          as String?;
  String? get storageId => _storageId;
  List<Map<String, Object?>> get items => List.unmodifiable([
        for (final row in _items) Map<String, Object?>.unmodifiable(row),
      ]);
  Map<String, Object?>? item(String sendId) =>
      _items.where((row) => row['id'] == sendId).firstOrNull;
  String? get pendingMessageId => _items
      .where((row) => row['kind'] == 'chat.send' && row['blocked'] != true)
      .firstOrNull?['id'] as String?;
  Map<String, String> get scope => Map.unmodifiable(_scope);
  int get _now => DateTime.now().millisecondsSinceEpoch;
  static bool _validText(Object? value) =>
      value is String &&
      value.length <= 8192 &&
      !value.contains('\x00') &&
      utf8.encode(value).length <= 8192 &&
      utf8.decode(utf8.encode(value)) == value;

  Future<T> _locked<T>(Future<T> Function() work) async {
    final previous = _busy[_key];
    final gate = Completer<void>();
    _busy[_key] = gate.future;
    try {
      if (previous != null) await previous;
      return await work();
    } finally {
      if (identical(_busy[_key], gate.future)) _busy.remove(_key);
      gate.complete();
    }
  }

  Future<void> _load() async {
    final data = await mozeFrontendChannel.invokeMapMethod<String, Object?>(
      'readRelayOutbox',
      {'scope': _scope},
    ).timeout(const Duration(seconds: 6));
    final storage = data?['storageId'];
    final rev = data?['rev'];
    final value = data?['value'];
    if (storage is! String ||
        !_hash.hasMatch(storage) ||
        (_storageId != null && _storageId != storage) ||
        rev is! String ||
        (rev.isNotEmpty && !_hash.hasMatch(rev)) ||
        (rev.isEmpty != (value == null))) {
      throw const FormatException('Outbox record changed');
    }
    List<Map<String, Object?>> items = [];
    if (value != null) {
      if (value is! String ||
          value.length > 262144 ||
          utf8.encode(value).length > 262144) {
        throw const FormatException();
      }
      final decoded = jsonDecode(value);
      if (decoded is! Map ||
          decoded['v'] != 1 ||
          decoded['storageId'] != storage ||
          decoded['items'] is! List ||
          (decoded['items'] as List).isEmpty ||
          (decoded['items'] as List).length > 24) {
        throw const FormatException();
      }
      final ids = <String>{};
      for (final row in decoded['items'] as List) {
        if (row is! Map ||
            row['id'] is! String ||
            !_client.hasMatch(row['id'] as String) ||
            !ids.add(row['id'] as String) ||
            row['created'] is! int ||
            row['blocked'] is! bool ||
            !_validText(row['text']) ||
            (row['kind'] == 'chat.draft'
                ? !_validText(row['expectedDraft'])
                : row['kind'] != 'chat.send' ||
                    (row['text'] as String).trim().isEmpty)) {
          throw const FormatException();
        }
        items.add(Map<String, Object?>.from(row));
      }
    }
    _storageId = storage;
    _rev = rev;
    _items = items;
  }

  Future<void> _save(List<Map<String, Object?>> next) async {
    final value = next.isEmpty
        ? null
        : jsonEncode({'v': 1, 'storageId': _storageId, 'items': next});
    if (next.length > 24 ||
        (value != null && utf8.encode(value).length > 262144)) {
      throw StateError('Outbox full');
    }
    final rev =
        await mozeFrontendChannel.invokeMethod<String>('writeRelayOutbox', {
      'scope': _scope,
      'storageId': _storageId,
      'expected': _rev,
      'value': value,
    }).timeout(const Duration(seconds: 6));
    if (rev == null || (next.isEmpty ? rev.isNotEmpty : !_hash.hasMatch(rev))) {
      throw StateError('Outbox not saved');
    }
    _rev = rev;
    _items = next;
  }

  Future<void> restore() => _locked(() async {
        if (!_closed) await _load();
      });

  /// Revocation immediately stops new attempts, even when a request callback
  /// is still outstanding. Native authorization is checked again on delivery.
  Future<void> clear() {
    _closed = true;
    _retired[_key] = _now;
    if (_retired.length > 256) _retired.remove(_retired.keys.first);
    return _locked(() async {
      await _load();
      if (_items.isNotEmpty) await _save([]);
    });
  }

  /// A failed CAS, denied operation, or expired message never automatically
  /// becomes a fresh send. Only the user may remove held entries.
  Future<void> discardHeld() {
    final reviewed = heldId;
    return _locked(() async {
      if (_closed || reviewed == null) return;
      await _load();
      if (heldId != reviewed) throw StateError('Held item changed.');
      await _save(_items.where((row) => row['id'] != reviewed).toList());
    });
  }

  Future<PhoneDeliveryState> send(String text, PhoneDeliveryRequest request,
          {PhoneDeliveryVerify? verify,
          void Function(String sendId, String? messageId)? onConfirmed}) =>
      _append('chat.send', text, null, request,
          verify: verify, onConfirmed: onConfirmed);

  Future<PhoneDeliveryState> draft(
          String text, String expectedDraft, PhoneDeliveryRequest request) =>
      _append('chat.draft', text, expectedDraft, request);

  Future<PhoneDeliveryState> _append(String kind, String text, String? expected,
          PhoneDeliveryRequest request,
          {PhoneDeliveryVerify? verify,
          void Function(String sendId, String? messageId)? onConfirmed}) =>
      _locked(() async {
        if (_closed ||
            _retired.containsKey(_key) ||
            !_validText(text) ||
            (kind == 'chat.send' &&
                (text.trim().isEmpty ||
                    text.toLowerCase().contains('<attached-'))) ||
            (expected != null && !_validText(expected))) {
          return PhoneDeliveryState.refused;
        }
        try {
          await _load();
          if (_closed || _retired.containsKey(_key) || blocked) {
            return PhoneDeliveryState.refused;
          }
          final previous = _items.lastOrNull;
          String? freshId;
          // A repeated tap on an unresolved send or save must not append a new
          // server ID. A repeated send after a confirmed receipt is a new action.
          if (previous == null ||
              previous['kind'] != kind ||
              previous['text'] != text) {
            final entry = <String, Object?>{
              'kind': kind,
              'text': text,
              'blocked': false,
              'id': phoneDeliveryId(),
              'created': _now,
              if (expected != null) 'expectedDraft': expected,
            };
            // CAS writes are chained, not silently overwritten. An earlier
            // uncertain save can have reached the phone before the link failed.
            if (kind == 'chat.draft' && previous?['kind'] == 'chat.draft') {
              final chain = _items.reversed
                  .takeWhile((row) => row['kind'] == 'chat.draft');
              if (!chain.any((row) =>
                  row['expectedDraft'] == expected ||
                  row['text'] == expected)) {
                return PhoneDeliveryState.refused;
              }
              entry['expectedDraft'] = previous!['text'];
            }
            await _save([..._items, entry]);
            freshId = entry['id'] as String;
          }
          return await _drain(request,
              verify: verify, onConfirmed: onConfirmed, freshId: freshId);
        } catch (_) {
          // A rejected write must leave the editor intact.
          return PhoneDeliveryState.refused;
        }
      });

  Future<PhoneDeliveryState> flush(PhoneDeliveryRequest request,
          {PhoneDeliveryVerify? verify,
          void Function(String sendId, String? messageId)? onConfirmed}) =>
      _locked(() async {
        if (_closed || _retired.containsKey(_key)) {
          return PhoneDeliveryState.refused;
        }
        try {
          await _load();
          return await _drain(request, verify: verify, onConfirmed: onConfirmed);
        } catch (_) {
          return PhoneDeliveryState.refused;
        }
      });

  /// Removes one message that has not left this phone and returns its text so
  /// the caller may restore a draft. Serialized with delivery: a racing receipt
  /// either wins (the item is already gone) or leaves the item cancellable.
  Future<PhoneCancelResult> cancelPending(String sendId) => _locked(() async {
        if (_closed || _retired.containsKey(_key)) {
          return const PhoneCancelResult(PhoneCancelOutcome.closed);
        }
        try {
          await _load();
        } catch (_) {
          return const PhoneCancelResult(PhoneCancelOutcome.failed);
        }
        final index = _items.indexWhere((row) => row['id'] == sendId);
        if (index == -1) {
          return const PhoneCancelResult(PhoneCancelOutcome.notFound);
        }
        final first = _items[index];
        if (first['kind'] != 'chat.send' || first['blocked'] == true) {
          return PhoneCancelResult(PhoneCancelOutcome.notCancellable,
              text: first['text'] as String?);
        }
        final next = [..._items]..removeAt(index);
        try {
          await _save(next);
        } catch (_) {
          return const PhoneCancelResult(PhoneCancelOutcome.failed);
        }
        return PhoneCancelResult(PhoneCancelOutcome.cancelled,
            text: first['text'] as String);
      });

  /// Removes an item already present in the server transcript (a real receipt)
  /// without issuing any network request.
  Future<bool> resolveConfirmed(String sendId) => _locked(() async {
        if (_closed || _retired.containsKey(_key)) return false;
        try {
          await _load();
        } catch (_) {
          return false;
        }
        if (!_items.any((row) => row['id'] == sendId)) return false;
        try {
          await _save(_items.where((row) => row['id'] != sendId).toList());
          return true;
        } catch (_) {
          return false;
        }
      });

  Future<PhoneDeliveryState> _drain(PhoneDeliveryRequest request,
      {PhoneDeliveryVerify? verify,
      void Function(String sendId, String? messageId)? onConfirmed,
      String? freshId}) async {
    while (_items.isNotEmpty) {
      if (_closed || _retired.containsKey(_key)) {
        return PhoneDeliveryState.refused;
      }
      final first = _items.first;
      if (first['blocked'] == true) return PhoneDeliveryState.refused;
      final age = _now - (first['created'] as int);
      bool acked = false;
      if (age >= 0 && age < const Duration(hours: 24).inMilliseconds) {
        if (first['kind'] == 'chat.send' &&
            verify != null &&
            first['id'] != freshId) {
          PhoneVerificationResult check;
          try {
            check = await verify('chat.send', Map<String, Object?>.unmodifiable(first));
          } catch (_) {
            check = const PhoneVerificationResult.unknown();
          }
          if (_closed || _retired.containsKey(_key)) {
            return PhoneDeliveryState.refused;
          }
          if (check.outcome == PhoneVerificationOutcome.confirmed) {
            try {
              await _save(_items.skip(1).toList());
            } catch (_) {
              return PhoneDeliveryState.pending;
            }
            onConfirmed?.call(first['id'] as String, check.messageId);
            continue;
          }
          if (check.outcome == PhoneVerificationOutcome.conflict) {
            try {
              await _save([
                {...first, 'blocked': true},
                ..._items.skip(1)
              ]);
            } catch (_) {
              return PhoneDeliveryState.pending;
            }
            return PhoneDeliveryState.refused;
          }
          if (check.outcome == PhoneVerificationOutcome.unknown) {
            return PhoneDeliveryState.pending;
          }
        }
        final kind = first['kind'] as String;
        try {
          if (kind == 'chat.send' &&
              (first['text'] as String).toLowerCase().contains('<attached-')) {
            throw const PhoneDeliveryException(retryable: false);
          }
          final reply = await request(kind, {
            'botId': _scope['botId'],
            'threadId': _scope['threadId'],
            'text': first['text'],
            if (kind == 'chat.send') 'clientId': first['id'],
            if (kind == 'chat.draft') 'expectedDraft': first['expectedDraft'],
          });
          if (_closed || _retired.containsKey(_key)) {
            return PhoneDeliveryState.refused;
          }
          acked = reply.length == 1 &&
              reply[kind == 'chat.send' ? 'accepted' : 'saved'] == true;
        } on PhoneDeliveryException catch (err) {
          if (err.retryable) return PhoneDeliveryState.pending;
        } on TimeoutException {
          return PhoneDeliveryState.pending;
        } catch (e, st) {
          // A malformed receipt or unknown exception is not proof of an outage.
          mozeLog.warn('phone_delivery_queue', 'caught exception in phone_delivery_queue.containsKey', e, st);
        }
      }
      if (!acked) {
        await _save([
          {...first, 'blocked': true},
          ..._items.skip(1)
        ]);
        return PhoneDeliveryState.refused;
      }
      // Keep the original ID on disk if storage fails after an acceptance.
      // Retrying that ID is safe, unlike submitting the same text as new.
      try {
        await _save(_items.skip(1).toList());
      } catch (_) {
        return PhoneDeliveryState.pending;
      }
    }
    return PhoneDeliveryState.delivered;
  }
}
