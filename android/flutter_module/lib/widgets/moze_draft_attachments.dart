import 'package:flutter/services.dart';

import '../core/moze_bridge.dart';
import '../core/moze_diagnostics_log.dart';

enum MozeAttachmentIssue { missing, permissionDenied, unreadable }

class MozeAttachmentStatus {
  const MozeAttachmentStatus.ok() : issue = null;
  const MozeAttachmentStatus.issue(this.issue);
  final MozeAttachmentIssue? issue;
  bool get ok => issue == null;
}

String mozeAttachmentKey(Map<String, Object?> attachment, int index) {
  final id = attachment['id'];
  if (id is String && id.trim().isNotEmpty && id.length <= 120) {
    return 'id:${id.trim()}';
  }
  final path = attachment['path'];
  if (path is String && path.trim().isNotEmpty) {
    return 'path:${path.trim().length > 100 ? path.trim().substring(0, 100) : path.trim()}:$index';
  }
  return 'index:$index';
}

bool mozeAttachmentIsImage(Map<String, Object?> attachment) {
  final kind = '${attachment['kind'] ?? ''}'.toLowerCase();
  final mime = '${attachment['mime'] ?? ''}'.toLowerCase();
  final name =
      '${attachment['name'] ?? attachment['path'] ?? ''}'.toLowerCase();
  return kind == 'image' ||
      mime.startsWith('image/') ||
      name.endsWith('.jpg') ||
      name.endsWith('.jpeg') ||
      name.endsWith('.png') ||
      name.endsWith('.webp') ||
      name.endsWith('.gif');
}

String mozeAttachmentIssueText(MozeAttachmentIssue issue,
        {required bool chinese}) =>
    switch (issue) {
      MozeAttachmentIssue.missing =>
        chinese ? '文件已移动或不存在' : 'File moved or missing',
      MozeAttachmentIssue.permissionDenied =>
        chinese ? '无法读取，权限已失效' : 'No read permission',
      MozeAttachmentIssue.unreadable =>
        chinese ? '文件暂时无法读取' : 'File unavailable',
    };

MozeAttachmentIssue? _issueFromState(Object? raw) => switch (raw) {
      'missing' || 'not_found' || 'deleted' => MozeAttachmentIssue.missing,
      'permission' || 'permission_denied' || 'denied' =>
        MozeAttachmentIssue.permissionDenied,
      'unreadable' || 'invalid' || 'error' => MozeAttachmentIssue.unreadable,
      _ => null,
    };

/// Checks each draft attachment independently and returns a status for every
/// attachment key. Failures to verify never drop the draft: unknown items stay
/// usable, while explicit per-item states mark only the affected item.
Future<Map<String, MozeAttachmentStatus>> validateMozeDraftAttachments({
  required String workspace,
  required String botId,
  required String groupId,
  required String threadId,
  required List<Map<String, Object?>> attachments,
}) async {
  final keys = [
    for (var i = 0; i < attachments.length; i++)
      mozeAttachmentKey(attachments[i], i),
  ];
  final result = <String, MozeAttachmentStatus>{
    for (final key in keys) key: const MozeAttachmentStatus.ok(),
  };
  if (attachments.isEmpty) return result;

  Map<String, MozeAttachmentStatus>? parsed;
  try {
    final raw = await mozeFrontendChannel.invokeMethod<Object?>(
      'checkChatAttachments',
      {
        'draftWorkspace': workspace,
        'botId': botId,
        'groupId': groupId,
        'threadId': threadId,
        'attachments': [
          for (var i = 0; i < attachments.length; i++)
            {
              'id': keys[i],
              'kind': attachments[i]['kind'],
              'name': attachments[i]['name'],
              'path': attachments[i]['path'],
            },
        ],
      },
    ).timeout(const Duration(seconds: 8));
    if (raw is List) {
      parsed = {...result};
      for (final row in raw) {
        if (row is! Map) continue;
        final id = row['id'];
        if (id is! String || !parsed.containsKey(id)) continue;
        final issue = _issueFromState(row['state']);
        if (issue != null) parsed[id] = MozeAttachmentStatus.issue(issue);
      }
    } else if (raw is Map) {
      final source = raw['statuses'] is Map ? raw['statuses'] as Map : raw;
      parsed = {...result};
      for (final entry in source.entries) {
        if (entry.key is! String || !parsed.containsKey(entry.key)) continue;
        final issue = _issueFromState(
            entry.value is Map ? (entry.value as Map)['state'] : entry.value);
        if (issue != null) {
          parsed[entry.key as String] = MozeAttachmentStatus.issue(issue);
        }
      }
    }
  } on PlatformException catch (error) {
    final code = error.code.toLowerCase();
    if (code.contains('permission') ||
        code.contains('denied') ||
        code.contains('revoked') ||
        code.contains('grant')) {
      return {
        for (final key in keys)
          key: const MozeAttachmentStatus.issue(
              MozeAttachmentIssue.permissionDenied),
      };
    }
  } on MissingPluginException {
    // Older host: fall back to the existing thumbnail probe for images below.
  } catch (e, st) {
          // Malformed or timed-out verification: fall back without dropping data.
          mozeLog.warn('moze_draft_attachments', 'caught exception in moze_draft_attachments.issue', e, st);
        }
  if (parsed != null) return parsed;

  // Fallback using only existing channel methods: images can be probed through
  // the draft thumbnail endpoint; other files stay unmarked until a host
  // implements checkChatAttachments.
  for (var i = 0; i < attachments.length; i++) {
    final attachment = attachments[i];
    final path = attachment['path'];
    if (!mozeAttachmentIsImage(attachment)) {
      if (path is! String || path.trim().isEmpty) {
        result[keys[i]] = const MozeAttachmentStatus.issue(
            MozeAttachmentIssue.missing);
      }
      continue;
    }
    if (path is! String || path.trim().isEmpty) {
      result[keys[i]] = const MozeAttachmentStatus.issue(
          MozeAttachmentIssue.missing);
      continue;
    }
    try {
      final bytes = await mozeFrontendChannel.invokeMethod<Uint8List>(
        'getChatDraftThumbnail',
        {'path': path},
      ).timeout(const Duration(seconds: 8));
      if (bytes == null || bytes.isEmpty) {
        result[keys[i]] = const MozeAttachmentStatus.issue(
            MozeAttachmentIssue.unreadable);
      }
    } on PlatformException catch (error) {
      final code = error.code.toLowerCase();
      result[keys[i]] = mozaAttachmentStatusForCode(code);
    } on MissingPluginException {
      // Cannot verify on this host; keep the attachment usable.
    } catch (_) {
      result[keys[i]] = const MozeAttachmentStatus.issue(
          MozeAttachmentIssue.unreadable);
    }
  }
  return result;
}

MozeAttachmentStatus mozaAttachmentStatusForCode(String code) {
  if (code.contains('permission') ||
      code.contains('denied') ||
      code.contains('revoked')) {
    return const MozeAttachmentStatus.issue(
        MozeAttachmentIssue.permissionDenied);
  }
  return const MozeAttachmentStatus.issue(MozeAttachmentIssue.unreadable);
}

/// Replaces one draft item with the first newly picked file while keeping the
/// remaining order and all other attachments. Extra picks append at the end.
List<Map<String, Object?>> mozeReplaceDraftAttachment(
  List<Map<String, Object?>> current,
  Map<String, Object?> target,
  List<Map<String, Object?>> picked,
) {
  if (picked.isEmpty) return List<Map<String, Object?>>.from(current);
  final index = current.indexWhere((row) => identical(row, target));
  final fallback = index >= 0 ? index : current.indexOf(target);
  if (fallback < 0) return [...current, ...picked];
  final next = List<Map<String, Object?>>.from(current);
  next[fallback] = picked.first;
  next.addAll(picked.skip(1));
  return next;
}
