import 'package:flutter/services.dart';

import '../v060/context_folder.dart';
import 'privacy_exclusions_080.dart';
import 'project_context_080.dart';

/// Entry point for native-pushed permission revocation events on the frontend
/// method channel. Applies the same shared exclusion, context-folder purge and
/// durable persistence used by in-app revocation flows.
Future<bool> handleMozePrivacyRevocationEvent(MethodCall call) async {
  const handled = {
    'sourceAccessRevoked',
    'chatAccessRevoked',
    'privacyRevokeSource',
    'workspaceRootRevoked',
  };
  if (!handled.contains(call.method)) return false;
  final raw = call.arguments is Map
      ? Map<String, Object?>.from(call.arguments as Map)
      : <String, Object?>{};
  String? nonEmpty(String key) {
    final v = raw[key];
    return v is String && v.trim().isNotEmpty ? v.trim() : null;
  }

  final threadId = nonEmpty('threadId');
  final botId = nonEmpty('botId');
  final rootPath = nonEmpty('rootPath') ??
      nonEmpty('directory') ??
      nonEmpty('path');
  final reason = nonEmpty('reason') ?? '来源权限已撤销';
  final privateSession = raw['privateSession'] == true || raw['private'] == true;
  final workspace = nonEmpty('workspace') ?? 'local';

  final folders = MozeContextFolderStore.shared;
  await folders.ensureLoaded(workspace);
  await mozeRevokeSourceEverywhere(
    privacy: MozePrivacyExclusions.shared,
    folders: folders,
    workspace: workspace,
    threadId: threadId,
    botId: botId,
    rootPath: rootPath,
    privateSession: privateSession,
    reason: reason,
  );
  return true;
}
