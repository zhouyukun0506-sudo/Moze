import 'dart:async';

import 'package:flutter/services.dart';

import 'dart:convert';

import '../../core/moze_bridge.dart';
import '../../core/sha256_digest.dart';
import '../actions/host_action_journal.dart';

abstract interface class IuiBatchHost {
  Future<Map<String, Object?>?> getActiveWorkspace();
  Future<Map<String, Object?>?> getFilesSnapshot();
  Future<Map<String, Object?>?> hashWorkspaceFile(Map<String, Object?> args);
  Future<Map<String, Object?>> mutateWorkspaceFile(Map<String, Object?> args);
  Future<Map<String, Object?>> reconcileWorkspaceFileAction(
      Map<String, Object?> args);
  Future<Map<String, Object?>?> getWidgetState(String key);
  Future<void> saveWidgetState(String key, Map<String, Object?> state);
  Future<Map<String, Object?>> createWorkspaceFileText(Map<String, Object?> args);
  Future<String?> readFilePreview(Map<String, Object?> args);
  Future<bool> openWorkspaceFile(Map<String, Object?> args);
  Future<Map<String, Object?>?> queryEmailAccounts();
}

class ChannelIuiBatchHost implements IuiBatchHost {
  const ChannelIuiBatchHost();

  @override
  Future<Map<String, Object?>?> getActiveWorkspace() async {
    try {
      return await mozeFrontendChannel
          .invokeMapMethod<String, Object?>('getActiveWorkspace')
          .timeout(const Duration(seconds: 8));
    } on MissingPluginException {
      return null;
    }
  }

  @override
  Future<Map<String, Object?>?> getFilesSnapshot() async {
    try {
      return await mozeFrontendChannel.invokeMapMethod<String, Object?>(
          'getSurfaceSnapshot', {'surface': 'files', 'waitFresh': true})
          .timeout(const Duration(seconds: 15));
    } on MissingPluginException {
      return null;
    }
  }

  @override
  Future<Map<String, Object?>?> hashWorkspaceFile(
      Map<String, Object?> args) async {
    try {
      return await mozeFrontendChannel
          .invokeMapMethod<String, Object?>('sha256WorkspaceFile', args)
          .timeout(const Duration(seconds: 12));
    } on MissingPluginException {
      return null;
    }
  }

  @override
  Future<Map<String, Object?>> mutateWorkspaceFile(
      Map<String, Object?> args) async {
    final res = await mozeFrontendChannel
        .invokeMapMethod<String, Object?>('mutateWorkspaceFile', args)
        .timeout(const Duration(seconds: 25));
    return res ?? const {};
  }

  @override
  Future<Map<String, Object?>> reconcileWorkspaceFileAction(
      Map<String, Object?> args) async {
    final res = await mozeFrontendChannel
        .invokeMapMethod<String, Object?>(
            'reconcileWorkspaceFileAction', args)
        .timeout(const Duration(seconds: 15));
    return res ?? const {};
  }

  @override
  Future<Map<String, Object?>?> getWidgetState(String key) async {
    try {
      return await mozeFrontendChannel
          .invokeMapMethod<String, Object?>('getWidgetState', {'key': key})
          .timeout(const Duration(seconds: 8));
    } on MissingPluginException {
      return null;
    }
  }

  @override
  Future<void> saveWidgetState(
      String key, Map<String, Object?> state) async {
    await mozeFrontendChannel.invokeMethod<void>('saveWidgetState', {
      'key': key,
      'state': state,
    }).timeout(const Duration(seconds: 8));
  }

  @override
  Future<Map<String, Object?>> createWorkspaceFileText(
      Map<String, Object?> args) async {
    final res = await mozeFrontendChannel
        .invokeMapMethod<String, Object?>('createWorkspaceFileText', args)
        .timeout(const Duration(seconds: 25));
    return res ?? const {};
  }

  @override
  Future<String?> readFilePreview(Map<String, Object?> args) {
    return mozeFrontendChannel
        .invokeMethod<String>('readFilePreview', args)
        .timeout(const Duration(seconds: 15));
  }

  @override
  Future<bool> openWorkspaceFile(Map<String, Object?> args) async {
    try {
      await mozeFrontendChannel
          .invokeMethod<void>('openFile', args)
          .timeout(const Duration(seconds: 12));
      return true;
    } on PlatformException {
      return false;
    } on MissingPluginException {
      return false;
    }
  }

  @override
  Future<Map<String, Object?>?> queryEmailAccounts() async {
    try {
      final raw = await mozeFrontendChannel.invokeMethod<String>(
          'connectedAppsAction', {'operation': 'email', 'arguments': '{}'})
          .timeout(const Duration(seconds: 12));
      final decoded = jsonDecode(raw ?? '{}');
      if (decoded is! Map || decoded['ok'] != true || decoded['data'] is! Map) {
        return null;
      }
      return Map<String, Object?>.from(decoded['data'] as Map);
    } catch (_) {
      return null;
    }
  }
}

class HostWidgetStateStore implements HostActionStore {
  HostWidgetStateStore(this.host);

  final IuiBatchHost host;

  @override
  Future<Map<String, Object?>?> load(String key) => host.getWidgetState(key);

  @override
  Future<void> save(String key, Map<String, Object?> value) =>
      host.saveWidgetState(key, value);
}

String stableIuiHashHex(String input) {
  final units = input.codeUnits;
  var h1 = 0x811c9dc5;
  var h2 = 0x9e3779b9;
  for (var i = 0; i < units.length; i++) {
    h1 ^= units[i];
    h1 = (h1 * 0x01000193) & 0xFFFFFFFF;
    h2 ^= units[units.length - 1 - i];
    h2 = (h2 * 0x85ebca6b) & 0xFFFFFFFF;
  }
  return h1.toRadixString(16).padLeft(8, '0') +
      h2.toRadixString(16).padLeft(8, '0');
}

String batchJournalStorageKey(String contextKey) =>
    'iuiB080${stableIuiHashHex(contextKey)}';

String fileBatchActionId(
  String storageKey,
  String sourcePath,
  int size,
  int modified, {
  String? operation,
  String? directory,
  String? workspaceRoot,
  String? expectedSha256,
  String? confirmationScope,
}) =>
    'ab${sha256HexOfString(jsonEncode({
      'scope': storageKey,
      'op': operation ?? '',
      'path': sourcePath,
      'size': size,
      'modified': modified,
      'directory': directory ?? '',
      'workspaceRoot': workspaceRoot ?? '',
      'sha256': expectedSha256 ?? '',
      'confirmationScope': confirmationScope ?? '',
    })).substring(0, 28)}';

class IuiBatchFileEntry {
  const IuiBatchFileEntry({
    required this.name,
    required this.path,
    required this.size,
    required this.modified,
  });

  final String name;
  final String path;
  final int size;
  final int modified;

  String relativeTo(String root) =>
      path.startsWith('$root/') ? path.substring(root.length + 1) : path;
}

class IuiBatchEnvironment {
  const IuiBatchEnvironment({
    required this.supported,
    required this.reason,
    this.workspaceRoot,
    this.workspaceEpoch,
    this.files = const [],
    this.folders = const [],
  });

  final bool supported;
  final String reason;
  final String? workspaceRoot;
  final int? workspaceEpoch;
  final List<IuiBatchFileEntry> files;
  final List<String> folders;

  static Future<IuiBatchEnvironment> load(IuiBatchHost host) async {
    try {
      final ws = await host.getActiveWorkspace();
      if (ws == null) {
        return const IuiBatchEnvironment(
            supported: false, reason: '未获取到当前工作区状态，仅可预览。');
      }
      final local = ws['mode'] == 'local' &&
          (ws['id'] == null || ws['id'] == '') &&
          ws['workspaceSwitching'] != true;
      if (!local) {
        return const IuiBatchEnvironment(
            supported: false,
            reason: '当前不是本机工作区（或设备离线/远程目标），批量整理已降级为仅预览。');
      }
      final snap = await host.getFilesSnapshot();
      if (snap == null || snap['error'] is String && (snap['error'] as String).isNotEmpty) {
        return const IuiBatchEnvironment(
            supported: false, reason: '工作区文件列表不可用，仅可预览。');
      }
      final root = snap['workspaceRoot'];
      final fileOps = (snap['fileOps'] as List? ?? const [])
          .map((e) => '$e')
          .toSet();
      final protocol = (snap['fileActionProtocol'] as num?)?.toInt() ?? 0;
      if (root is! String || root.isEmpty ||
          !(fileOps.contains('actionLedger') || protocol >= 1)) {
        return IuiBatchEnvironment(
            supported: false,
            workspaceRoot: root is String ? root : null,
            reason: '当前客户端版本不支持可核对逐项批量执行（缺少动作台账），已降级为仅预览，未修改文件。');
      }
      final files = <IuiBatchFileEntry>[];
      for (final raw in snap['files'] is List ? snap['files'] as List : const []) {
        if (raw is! Map || raw['originKind'] != 'workspace') continue;
        final path = raw['path'];
        final name = raw['name'];
        if (path is! String || name is! String || !path.startsWith('$root/')) {
          continue;
        }
        final rel = path.substring(root.length + 1);
        final parts = rel.split('/');
        if (parts.isEmpty || parts.length > 3 ||
            parts.any((p) => p.isEmpty || p.startsWith('.'))) {
          continue;
        }
        files.add(IuiBatchFileEntry(
          name: name,
          path: path,
          size: (raw['size'] as num?)?.toInt() ?? 0,
          modified: (raw['modified'] as num?)?.toInt() ?? 0,
        ));
      }
      files.sort((a, b) => a.relativeTo(root).compareTo(b.relativeTo(root)));
      final folders = <String>{root};
      for (final f in files) {
        final rel = f.relativeTo(root);
        final parts = rel.split('/');
        for (var depth = 1; depth < parts.length && depth <= 2; depth++) {
          folders.add('$root/${parts.sublist(0, depth).join('/')}');
        }
      }
      final folderList = folders.toList()..sort();
      final epoch = (ws['workspaceEpoch'] as num?)?.toInt();
      return IuiBatchEnvironment(
        supported: true,
        reason: '',
        workspaceRoot: root,
        workspaceEpoch: epoch,
        files: List.unmodifiable(files),
        folders: List.unmodifiable(folderList),
      );
    } on PlatformException catch (e) {
      return IuiBatchEnvironment(
          supported: false, reason: '读取工作区失败（${e.code}），仅可预览。');
    } catch (_) {
      return const IuiBatchEnvironment(
          supported: false, reason: '读取工作区超时或异常，仅可预览。');
    }
  }

  IuiBatchFileEntry? findFile(String? path) {
    if (path == null || path.isEmpty) return null;
    for (final f in files) {
      if (f.path == path) return f;
    }
    return null;
  }
}

/// Suggestion only. A model-supplied path/name never authorizes a write: the
/// user still sees the concrete binding and confirms exact version and target.
String? suggestBatchBinding(Map<String, Object?> specItem, String? workspaceRoot,
    List<IuiBatchFileEntry> files) {
  final rawPath = iuiBatchNonEmptyString(
      specItem['path'] ?? specItem['file'] ?? specItem['sourcePath']);
  if (rawPath != null) {
    for (final f in files) {
      if (f.path == rawPath) return f.path;
    }
    if (workspaceRoot != null && !rawPath.startsWith('/')) {
      final candidate = '$workspaceRoot/$rawPath';
      for (final f in files) {
        if (f.path == candidate) return f.path;
      }
    }
  }
  final label = iuiBatchNonEmptyString(specItem['name'] ?? specItem['label']);
  if (label != null && !label.contains('->')) {
    final matches = [for (final f in files) if (f.name == label) f.path];
    if (matches.length == 1) return matches.first;
  }
  return null;
}

String? iuiBatchNonEmptyString(Object? raw) =>
    raw is String && raw.trim().isNotEmpty ? raw.trim() : null;

class IuiBatchFileAdapter implements HostActionAdapter {
  IuiBatchFileAdapter({
    required this.host,
    required this.environment,
    this.extraScopeCheck,
  });

  final IuiBatchHost host;
  IuiBatchEnvironment environment;
  final Future<void> Function()? extraScopeCheck;

  @override
  bool get supportsUndo => true;

  @override
  Future<void> preflight() async {
    await extraScopeCheck?.call();
    IuiBatchEnvironment fresh;
    try {
      fresh = await IuiBatchEnvironment.load(host);
    } on TimeoutException {
      throw const HostActionFailure('workspace_unavailable', '工作区状态查询超时，已停止执行。', fatalBatch: true);
    }
    final root = environment.workspaceRoot;
    if (!fresh.supported || fresh.workspaceRoot != root || root == null) {
      throw HostActionFailure(
          fresh.reason.contains('工作区') || fresh.reason.contains('远程') ||
                  fresh.reason.contains('本机')
              ? 'workspace_changed'
              : 'permission_revoked',
          fresh.supported ? '工作区已切换，批量整理已停止。' : fresh.reason,
          fatalBatch: true);
    }
    environment = fresh;
  }

  Map<String, Object?> _baseArgs(HostActionItem item) => {
        'workspaceRoot': environment.workspaceRoot,
        if (environment.workspaceEpoch != null)
          'workspaceEpoch': environment.workspaceEpoch,
        'operation': item.operation,
        'path': item.sourcePath,
        'expectedSize': item.expectedSize,
        'expectedModified': item.expectedModified,
        'confirmationScope': item.confirmationScope,
        if (item.expectedSha256 != null && item.expectedSha256!.isNotEmpty)
          'expectedSha256': item.expectedSha256,
        if (item.directory != null && item.operation != 'trash')
          'directory': item.directory,
      };

  @override
  Future<Map<String, Object?>> execute(HostActionItem item) async {
    try {
      var sha = item.expectedSha256;
      if (sha == null || sha.isEmpty) {
        final digest = await host.hashWorkspaceFile({
          'workspaceRoot': environment.workspaceRoot,
          'path': item.sourcePath,
        });
        sha = digest?['sha256'] as String?;
        final dSize = (digest?['size'] as num?)?.toInt();
        final dMod = (digest?['modified'] as num?)?.toInt();
        if (dSize != null && dSize != item.expectedSize ||
            dMod != null && dMod != item.expectedModified) {
          throw const HostActionFailure('file_version_conflict', '文件在确认后已被修改。');
        }
      }
      if (sha == null || sha.isEmpty) {
        throw const HostActionFailure('file_version_conflict', '无法确认源文件内容摘要，未执行写入。');
      }
      final res = await host.mutateWorkspaceFile({
        ..._baseArgs(item),
        'expectedSha256': sha,
        'actionId': item.actionId,
      });
      if (res.isEmpty) {
        throw const HostActionFailure('file_action_failed', '宿主未返回有效执行结果。');
      }
      return res;
    } on TimeoutException {
      throw const HostActionFailure('receipt_timeout', '执行后未收到回执（超时），将按原动作 ID 核对。');
    } on PlatformException catch (e) {
      throw classifyError(e);
    }
  }

  @override
  Future<HostReconcileResult> reconcile(HostActionItem item) async {
    if (item.actionId.isEmpty || environment.workspaceRoot == null) {
      return HostReconcileResult.unverified('missing_action_id');
    }
    try {
      final res = await host.reconcileWorkspaceFileAction({
        ..._baseArgs(item),
        'actionId': item.actionId,
      });
      final state = res['state'] as String?;
      if (state == 'completed' && res['verified'] != false) {
        final path = res['path'];
        if (path is String &&
            path.startsWith('${environment.workspaceRoot}/') &&
            res['actionId'] == item.actionId) {
          return HostReconcileResult.completed(jsonSafeMap(res));
        }
        return HostReconcileResult.unverified('receipt_shape_mismatch');
      }
      if (state == 'not_executed') return HostReconcileResult.notExecuted();
      return HostReconcileResult.unverified(res['reason'] as String?);
    } catch (_) {
      return HostReconcileResult.unverified('reconcile_unreachable');
    }
  }

  @override
  HostActionFailure classifyError(Object error) {
    if (error is HostActionFailure) return error;
    if (error is PlatformException) {
      final msg = error.message ?? '文件操作未能确认。';
      switch (error.code) {
        case 'file_version_conflict':
          return HostActionFailure(error.code, '文件在确认后已被修改。');
        case 'action_unverified':
          return HostActionFailure(error.code, msg);
        case 'workspace_changed':
        case 'workspace_unavailable':
          return HostActionFailure(error.code, msg, fatalBatch: true);
        case 'permission_revoked':
          return HostActionFailure(error.code, msg, fatalBatch: true);
        case 'action_receipt_mismatch':
        case 'invalid_action_id':
          return HostActionFailure(error.code, msg, fatalBatch: true);
        default:
          return HostActionFailure(error.code, msg);
      }
    }
    if (error is TimeoutException) {
      return const HostActionFailure('receipt_timeout', '操作超时，结果待核对。');
    }
    return const HostActionFailure('file_action_failed', '操作未完成。');
  }

  @override
  Future<Map<String, Object?>> undo(HostActionItem item) async {
    await preflight();
    final receipt = item.receipt;
    final resultPath = receipt?['path'];
    final size = (receipt?['size'] as num?)?.toInt();
    final modified = (receipt?['modified'] as num?)?.toInt();
    if (resultPath is! String || size == null || modified == null) {
      throw const HostActionFailure('undo_unavailable', '缺少可核实的原完成回执，无法撤销。');
    }
    final String undoOp;
    String? undoDir;
    if (item.operation == 'trash') {
      undoOp = 'restore';
    } else if (item.operation == 'move') {
      undoOp = 'move';
      final cut = item.sourcePath.lastIndexOf('/');
      undoDir = cut > 0 ? item.sourcePath.substring(0, cut) : environment.workspaceRoot;
    } else {
      undoOp = 'trash';
    }
    final undoId = 'u${item.actionId}';
    final args = <String, Object?>{
      'workspaceRoot': environment.workspaceRoot,
      if (environment.workspaceEpoch != null)
        'workspaceEpoch': environment.workspaceEpoch,
      'operation': undoOp,
      'path': resultPath,
      'expectedSize': size,
      'expectedModified': modified,
      if (undoDir != null) 'directory': undoDir,
      if (receipt?['sha256'] is String) 'expectedSha256': receipt?['sha256'],
      'confirmationScope': 'undo:${item.confirmationScope}',
      'actionId': undoId,
    };
    try {
      await host.mutateWorkspaceFile(args);
    } on PlatformException catch (e) {
      throw classifyError(e);
    } on TimeoutException {
      throw const HostActionFailure('undo_unverified', '撤销请求超时，正在核对撤销结果。');
    }
    try {
      final rec = await host.reconcileWorkspaceFileAction(args);
      if (rec['state'] == 'completed' && rec['verified'] != false) {
        return jsonSafeMap(rec);
      }
      throw const HostActionFailure('undo_unverified', '撤销后未能从文件系统核实结果。');
    } on PlatformException catch (e) {
      throw classifyError(e);
    }
  }
}
