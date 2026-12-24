// Moze 0.7.0 F4 read-only follow-up source discovery.
//
// Reuses the already authenticated connected-apps bridge and message search.
// It never connects a service, sends mail, or treats an unavailable source as
// proof that the other person did not reply.
import 'dart:convert';

import 'package:flutter/services.dart';

import '../../core/moze_bridge.dart';

class MozeV070ConnectedMailAccount {
  const MozeV070ConnectedMailAccount({
    required this.service,
    required this.id,
    required this.label,
    required this.status,
    required this.active,
    required this.supportsAutoCheck,
  });

  final String service; // gmail | outlook | imap
  final String id;
  final String label;
  final String status;
  final bool active;
  final bool supportsAutoCheck;
}

class MozeV070OriginalMessageHit {
  const MozeV070OriginalMessageHit({
    required this.botId,
    required this.threadId,
    required this.messageId,
    required this.title,
    required this.snippet,
  });

  final String botId;
  final String threadId;
  final String messageId;
  final String title;
  final String snippet;
}

class MozeV070MailAccountLoad {
  const MozeV070MailAccountLoad({
    required this.accounts,
    required this.unavailableSources,
  });

  final List<MozeV070ConnectedMailAccount> accounts;
  final List<String> unavailableSources;
}

class _SourceFailure implements Exception {
  const _SourceFailure(this.code);
  final String code;
}

class MozeV070FollowUpSourceReader {
  MozeV070FollowUpSourceReader._();
  static final MozeV070FollowUpSourceReader shared =
      MozeV070FollowUpSourceReader._();

  Future<Map<String, Object?>> _connectedApps(String operation) async {
    final raw = await mozeFrontendChannel.invokeMethod<String>(
      'connectedAppsAction',
      {'operation': operation, 'arguments': '{}'},
    );
    if (raw == null || raw.trim().isEmpty) {
      throw const _SourceFailure('unavailable');
    }
    final decoded = jsonDecode(raw);
    if (decoded is! Map) throw const _SourceFailure('unavailable');
    if (decoded['ok'] != true) {
      throw _SourceFailure(decoded['code'] is String
          ? decoded['code'] as String
          : 'unavailable');
    }
    final data = decoded['data'];
    if (data is! Map) return const {};
    return Map<String, Object?>.from(data);
  }

  Future<MozeV070MailAccountLoad> loadMailAccounts() async {
    final accounts = <MozeV070ConnectedMailAccount>[];
    final unavailable = <String>[];

    Future<Map<String, Object?>?> read(
      String operation,
      String unavailableLabel,
    ) async {
      try {
        return await _connectedApps(operation).timeout(
          const Duration(seconds: 8),
        );
      } on MissingPluginException {
        unavailable.add(unavailableLabel);
        return null;
      } on PlatformException {
        unavailable.add(unavailableLabel);
        return null;
      } on _SourceFailure {
        unavailable.add(unavailableLabel);
        return null;
      } catch (_) {
        unavailable.add(unavailableLabel);
        return null;
      }
    }

    final results = await Future.wait([
      read('inventory', 'Gmail / Outlook'),
      read('email', 'IMAP / SMTP'),
    ]);
    final inventory = results[0];
    final directMail = results[1];

    String firstString(
      Map<Object?, Object?> row,
      List<String> keys, [
      String fallback = '',
    ]) {
      for (final key in keys) {
        final value = row[key];
        if (value is String && value.trim().isNotEmpty) return value.trim();
      }
      return fallback;
    }

    if (inventory != null) {
      final services = inventory['services'];
      if (services is Map) {
        for (final serviceEntry in services.entries) {
          final service = '${serviceEntry.key}'.toLowerCase();
          if (service != 'gmail' && service != 'outlook') continue;
          final serviceRow = serviceEntry.value;
          if (serviceRow is! Map) continue;
          final rawAccounts = serviceRow['accounts'];
          if (rawAccounts is! List) continue;
          for (final raw in rawAccounts) {
            if (raw is! Map) continue;
            final row = Map<Object?, Object?>.from(raw);
            final id = firstString(row, ['id', 'accountId']);
            if (id.isEmpty) continue;
            final status = firstString(
              row,
              ['status', 'state'],
              serviceRow['connected'] == true ? 'ACTIVE' : '',
            );
            final active = status.isEmpty
                ? serviceRow['connected'] == true
                : status.toUpperCase() == 'ACTIVE';
            final label = firstString(
              row,
              ['alias', 'label', 'email', 'address', 'name'],
              id,
            );
            accounts.add(MozeV070ConnectedMailAccount(
              service: service,
              id: id,
              label: label,
              status: status.isEmpty ? (active ? 'ACTIVE' : 'UNKNOWN') : status,
              active: active,
              supportsAutoCheck: true,
            ));
          }
        }
      }
    }

    if (directMail != null) {
      final rawAccounts = directMail['accounts'];
      if (rawAccounts is List) {
        for (final raw in rawAccounts) {
          if (raw is! Map) continue;
          final row = Map<Object?, Object?>.from(raw);
          final address = firstString(row, ['address', 'email']);
          if (address.isEmpty) continue;
          final problem = firstString(row, ['problem', 'sendingProblem']);
          final active = problem.isEmpty && directMail['state'] == 'connected';
          accounts.add(MozeV070ConnectedMailAccount(
            service: 'imap',
            id: address,
            label: address,
            status:
                active ? 'ACTIVE' : (problem.isEmpty ? 'UNKNOWN' : 'PROBLEM'),
            active: active,
            supportsAutoCheck: false,
          ));
        }
      }
    }

    accounts.sort((a, b) {
      if (a.active != b.active) return a.active ? -1 : 1;
      final service = a.service.compareTo(b.service);
      if (service != 0) return service;
      return a.label.toLowerCase().compareTo(b.label.toLowerCase());
    });
    return MozeV070MailAccountLoad(
      accounts: List.unmodifiable(accounts),
      unavailableSources: List.unmodifiable(unavailable),
    );
  }

  Future<List<MozeV070OriginalMessageHit>> searchOriginalMessages(
      String query) async {
    final trimmed = query.trim();
    if (trimmed.isEmpty) return const [];
    final raw = await mozeFrontendChannel.invokeMethod<Object?>(
      'searchMessages',
      {'query': trimmed},
    );
    if (raw is! List) throw const _SourceFailure('search_unavailable');
    final out = <MozeV070OriginalMessageHit>[];
    for (final item in raw) {
      if (item is! Map) continue;
      final row = Map<Object?, Object?>.from(item);
      String text(String key) {
        final value = row[key];
        return value is String ? value.trim() : '';
      }

      final threadId = text('threadId');
      final messageId = text('messageId');
      if (threadId.isEmpty && messageId.isEmpty) continue;
      out.add(MozeV070OriginalMessageHit(
        botId: text('botId'),
        threadId: threadId,
        messageId: messageId,
        title: text('title'),
        snippet: text('snippet'),
      ));
    }
    return out;
  }
}
