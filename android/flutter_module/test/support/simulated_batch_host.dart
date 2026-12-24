import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:openmausbot_flutter/features/iui/iui_batch_action.dart';
import 'package:openmausbot_flutter/core/sha256_digest.dart';
import 'package:flutter/services.dart';

class SimulatedDiskState {
  SimulatedDiskState(this.rootDir);

  Directory rootDir;
  int epoch = 1;
  String mode = 'local';
  Object? workspaceId;
  bool workspaceSwitching = false;
  bool supportsLedger = true;
  bool failSaves = false;
  bool dropNextMutateReceipt = false;
  bool offline = false;
  int mutateCalls = 0;
  int reconcileCalls = 0;
  int getWidgetCalls = 0;
  int createTextCalls = 0;
  int openFileCalls = 0;
  List<String> openedPaths = [];
  Map<String, Object?>? emailStatus;
  Map<String, int> physicalWrites = {};
  Map<String, Map<String, Object?>> widgetState = {};

  FutureOr<void> Function(String op, String sourcePath)? onAfterMutate;

  static Future<void> storeSeed(SimulatedDiskState disk, String key, Map<String, Object?> item) async {
    disk.widgetState[key] = {
      'version': 1,
      'items': [jsonDecode(jsonEncode(item))],
    };
  }
}

class SimulatedBatchHost implements IuiBatchHost {
  SimulatedBatchHost(this.state);

  final SimulatedDiskState state;
  int _uuidCounter = 0;

  Directory get rootDir => state.rootDir;
  Directory get ledgerDir =>
      Directory('${rootDir.path}/.moze-action-receipts');
  Directory get trashDir => Directory('${rootDir.path}/.moze-trash');

  File _ledgerFile(String actionId) =>
      File('${ledgerDir.path}/$actionId.json');

  (int, int)? _version(String path) {
    final f = File(path);
    if (!f.existsSync() || FileSystemEntity.typeSync(path, followLinks: false) != FileSystemEntityType.file) {
      return null;
    }
    final st = f.statSync();
    return (st.size, st.modified.millisecondsSinceEpoch);
  }

  bool _insideRoot(String path) {
    if (!path.startsWith('${rootDir.path}/')) return false;
    final rel = path.substring(rootDir.path.length + 1);
    return !rel.split('/').any((p) => p.isEmpty || p == '..' || p.startsWith('.'));
  }

  void _checkWorkspace(Map<String, Object?> args) {
    if (state.workspaceSwitching ||
        state.mode != 'local' ||
        args['workspaceRoot'] != rootDir.path ||
        (args['workspaceEpoch'] != null && args['workspaceEpoch'] != state.epoch)) {
      throw PlatformException(code: 'workspace_changed', message: '工作区已切换');
    }
  }

  void _checkScopeGeneral() {
    if (state.workspaceSwitching || state.mode != 'local' || state.offline) {
      throw PlatformException(code: 'workspace_changed', message: '设备离线或工作区不可用');
    }
  }

  @override
  Future<Map<String, Object?>?> getActiveWorkspace() async {
    return {
      'id': state.workspaceId,
      'mode': state.mode,
      'label': 'Simulated',
      'workspaceEpoch': state.epoch,
      'workspaceSwitching': state.workspaceSwitching,
      'connected': !state.offline,
    };
  }

  @override
  Future<Map<String, Object?>?> getFilesSnapshot() async {
    if (state.workspaceSwitching || state.mode != 'local' || state.offline) {
      return {'loading': false, 'error': 'workspace offline', 'files': const []};
    }
    final rows = <Map<String, Object?>>[];
    void scan(Directory dir, int depth) {
      if (depth > 3) return;
      for (final entity in dir.listSync(followLinks: false)) {
        final name = entity.path.split('/').last;
        if (name.startsWith('.')) continue;
        if (entity is Directory) {
          scan(entity, depth + 1);
        } else if (entity is File) {
          final v = _version(entity.path)!;
          rows.add({
            'name': name,
            'path': entity.path,
            'origin': 'Moze Sim',
            'originKind': 'workspace',
            'size': v.$1,
            'modified': v.$2,
          });
        }
      }
    }

    scan(rootDir, 1);
    return {
      'loading': false,
      'error': null,
      'workspaceRoot': rootDir.path,
      'fileOps': [
        'copy',
        'move',
        'trash',
        'restore',
        if (state.supportsLedger) 'actionLedger',
      ],
      'fileActionProtocol': state.supportsLedger ? 1 : 0,
      'files': rows,
      'trashedFiles': const [],
    };
  }

  String _numberedTarget(String dirPath, String fileName) {
    final dot = fileName.lastIndexOf('.');
    final stem = dot > 0 ? fileName.substring(0, dot) : fileName;
    final ext = dot > 0 ? fileName.substring(dot) : '';
    for (var i = 0; i < 10000; i++) {
      final candidate = i == 0 ? fileName : '$stem ($i)$ext';
      final p = '$dirPath/$candidate';
      if (FileSystemEntity.typeSync(p, followLinks: false) == FileSystemEntityType.notFound) return p;
    }
    throw StateError('too many conflicts');
  }

  Map<String, Object?> _readLedger(String actionId) {
    final f = _ledgerFile(actionId);
    if (!f.existsSync()) return const {};
    return Map<String, Object?>.from(jsonDecode(f.readAsStringSync()) as Map);
  }

  void _writeLedger(Map<String, Object?> receipt) {
    if (!ledgerDir.existsSync()) ledgerDir.createSync(recursive: true);
    _ledgerFile(receipt['actionId'] as String)
        .writeAsStringSync(jsonEncode(receipt), flush: true);
  }

  File _intentFile(String actionId) =>
      File('${ledgerDir.path}/$actionId.intent.json');

  Map<String, Object?> _readIntent(String actionId) {
    final f = _intentFile(actionId);
    if (!f.existsSync()) return const {};
    return Map<String, Object?>.from(jsonDecode(f.readAsStringSync()) as Map);
  }

  void _writeIntent(Map<String, Object?> intent) {
    if (!ledgerDir.existsSync()) ledgerDir.createSync(recursive: true);
    _intentFile(intent['actionId'] as String)
        .writeAsStringSync(jsonEncode(intent), flush: true);
  }

  String? _sha256Of(String path) {
    final f = File(path);
    if (!f.existsSync() ||
        FileSystemEntity.typeSync(path, followLinks: false) !=
            FileSystemEntityType.file) {
      return null;
    }
    return sha256HexOfBytes(f.readAsBytesSync());
  }

  String _targetDirKey(String op, Map<String, Object?> args) {
    if (op == 'trash' || op == 'restore') return '';
    final dir = args['directory'] as String? ?? '';
    if (dir.endsWith('/') && dir.length > 1) return dir.substring(0, dir.length - 1);
    return dir;
  }

  bool _bindingMatches(Map<String, Object?> record, Map<String, Object?> args,
      {required bool isReceipt}) {
    final op = '${args['operation']}';
    final expectedSha = '${args['expectedSha256'] ?? ''}';
    if (record['operation'] != op || record['sourcePath'] != args['path']) {
      return false;
    }
    if (record['workspaceRoot'] != rootDir.path) return false;
    if ('${record['targetDirKey'] ?? ''}' != _targetDirKey(op, args)) return false;
    if ((record['expectedSize'] as num?)?.toInt() !=
            (args['expectedSize'] as num?)?.toInt() ||
        (record['expectedModified'] as num?)?.toInt() !=
            (args['expectedModified'] as num?)?.toInt()) {
      return false;
    }
    if ('${record['confirmationScope'] ?? ''}' !=
        '${args['confirmationScope'] ?? ''}') {
      return false;
    }
    if (expectedSha.isNotEmpty) {
      final actualExpected = isReceipt
          ? '${record['sha256'] ?? ''}'
          : '${record['sourceSha256'] ?? ''}';
      if (actualExpected != expectedSha) return false;
    }
    return true;
  }

  bool _receiptOnDisk(Map<String, Object?> receipt) {
    final p = receipt['path'] as String?;
    if (p == null || !_insideRoot(p)) return false;
    final v = _version(p);
    if (v == null ||
        v.$1 != (receipt['size'] as num).toInt() ||
        v.$2 != (receipt['modified'] as num).toInt()) return false;
    if (receipt['operation'] != 'copy' &&
        FileSystemEntity.typeSync(receipt['sourcePath'] as String, followLinks: false) !=
            FileSystemEntityType.notFound) return false;
    final sha = receipt['sha256'] as String?;
    if (sha != null && _sha256Of(p) != sha) return false;
    return true;
  }

  Map<String, Object?> _receiptResult(Map<String, Object?> r, bool dedup,
          {String? stateStr}) =>
      {
        'path': r['path'],
        'name': r['name'],
        'size': r['size'],
        'modified': r['modified'],
        'actionId': r['actionId'],
        'executionCount': r['executionCount'] ?? 1,
        'deduplicated': dedup,
        'verified': true,
        if (r['sha256'] != null) 'sha256': r['sha256'],
        if (stateStr != null) 'state': stateStr,
      };

  @override
  Future<Map<String, Object?>?> hashWorkspaceFile(
      Map<String, Object?> args) async {
    _checkWorkspace(args);
    final path = '${args['path']}';
    final sha = _sha256Of(path);
    final v = _version(path);
    if (sha == null || v == null) return null;
    return {'sha256': sha, 'size': v.$1, 'modified': v.$2};
  }

  Map<String, Object?> _buildIntent(String actionId, String op, String sourcePath,
          Map<String, Object?> args, String sourceSha, String? publishedPath) =>
      {
        'actionId': actionId,
        'operation': op,
        'workspaceRoot': rootDir.path,
        'sourcePath': sourcePath,
        'targetDirKey': _targetDirKey(op, args),
        'expectedSize': (args['expectedSize'] as num).toInt(),
        'expectedModified': (args['expectedModified'] as num).toInt(),
        'sourceSha256': sourceSha,
        'confirmationScope': '${args['confirmationScope'] ?? ''}',
        if (publishedPath != null) 'publishedPath': publishedPath,
      };

  String _resolveTargetDir(String op, String sourcePath, Map<String, Object?> args) {
    String targetDirPath;
    if (op == 'trash') {
      final bucket =
          '${trashDir.path}/bucket-${++_uuidCounter}-${DateTime.now().microsecondsSinceEpoch}';
      targetDirPath = bucket;
    } else if (op == 'restore') {
      final trashRel = sourcePath.substring('${trashDir.path}/'.length);
      final parts = trashRel.split('/');
      if (parts.length < 2) {
        throw PlatformException(code: 'file_action_failed', message: 'bad trash path');
      }
      final origRel = parts.sublist(1).join('/');
      targetDirPath = origRel.contains('/')
          ? '${rootDir.path}/${origRel.substring(0, origRel.lastIndexOf('/'))}'
          : rootDir.path;
    } else {
      targetDirPath = args['directory'] as String? ?? '';
    }
    return targetDirPath;
  }

  Map<String, Object?> _writeReceiptFromTarget(String actionId, String op,
      String sourcePath, String targetPath, Map<String, Object?> args, String sourceSha) {
    final tv = _version(targetPath)!;
    final receipt = <String, Object?>{
      'actionId': actionId,
      'operation': op,
      'workspaceRoot': rootDir.path,
      'sourcePath': sourcePath,
      'targetDirKey': _targetDirKey(op, args),
      'path': targetPath,
      'name': targetPath.split('/').last,
      'size': tv.$1,
      'modified': tv.$2,
      'expectedSize': (args['expectedSize'] as num).toInt(),
      'expectedModified': (args['expectedModified'] as num).toInt(),
      'sha256': _sha256Of(targetPath) ?? sourceSha,
      'sourceSha256': sourceSha,
      'confirmationScope': '${args['confirmationScope'] ?? ''}',
      'executionCount': 1,
      'committedAtMs': DateTime.now().millisecondsSinceEpoch,
    };
    _writeLedger(receipt);
    return receipt;
  }

  /// Simulates a process kill after the host rename landed and the pre-execution
  /// intent was persisted, but BEFORE the commit receipt could be written.
  Future<void> simulateCrashAfterPublishWithIntent(
      Map<String, Object?> args) async {
    _checkWorkspace(args);
    final actionId = args['actionId'] as String;
    final op = args['operation'] as String;
    final sourcePath = args['path'] as String;
    final sourceSha = _sha256Of(sourcePath)!;
    _writeIntent(_buildIntent(actionId, op, sourcePath, args, sourceSha, null));
    final targetDirPath = _resolveTargetDir(op, sourcePath, args);
    final targetPath = _numberedTarget(targetDirPath, sourcePath.split('/').last);
    if (!Directory(targetDirPath).existsSync()) {
      Directory(targetDirPath).createSync(recursive: true);
    }
    if (op == 'copy') {
      File(sourcePath).copySync(targetPath);
    } else {
      File(sourcePath).renameSync(targetPath);
    }
    _writeIntent(_buildIntent(actionId, op, sourcePath, args, sourceSha, targetPath));
    state.physicalWrites[actionId] = (state.physicalWrites[actionId] ?? 0) + 1;
  }

  @override
  Future<Map<String, Object?>> mutateWorkspaceFile(
      Map<String, Object?> args) async {
    state.mutateCalls++;
    _checkWorkspace(args);
    final op = args['operation'] as String;
    final sourcePath = args['path'] as String;
    final actionId = args['actionId'] as String?;
    if (actionId != null &&
        !RegExp(r'^[A-Za-z0-9_-]{1,80}$').hasMatch(actionId)) {
      throw PlatformException(code: 'invalid_action_id', message: 'bad action id');
    }
    if (actionId != null) {
      final existing = _readLedger(actionId);
      if (existing.isNotEmpty) {
        if (_bindingMatches(existing, args, isReceipt: true) &&
            _receiptOnDisk(existing)) {
          return _receiptResult(existing, true);
        }
        throw PlatformException(code: 'action_receipt_mismatch', message: '回执绑定或磁盘状态不一致');
      }
      final intent = _readIntent(actionId);
      if (intent.isNotEmpty) {
        if (!_bindingMatches(intent, args, isReceipt: false)) {
          throw PlatformException(code: 'action_receipt_mismatch', message: '动作 ID 绑定不一致');
        }
        final rec = await reconcileWorkspaceFileAction(args);
        if (rec['state'] == 'completed') return rec;
        throw PlatformException(code: 'action_unverified', message: '上次动作待核实，未自动重试');
      }
    }

    if (op != 'restore' && !_insideRoot(sourcePath)) {
      throw PlatformException(code: 'file_action_failed', message: 'outside');
    }
    final source = File(sourcePath);
    final v = _version(sourcePath);
    final sourceSha = _sha256Of(sourcePath);
    final expectedSha = '${args['expectedSha256'] ?? ''}';
    if (v == null ||
        v.$1 != (args['expectedSize'] as num).toInt() ||
        v.$2 != (args['expectedModified'] as num).toInt() ||
        (expectedSha.isNotEmpty && sourceSha != expectedSha) ||
        (actionId != null && expectedSha.isEmpty)) {
      throw PlatformException(code: 'file_version_conflict', message: '文件已修改或缺少确认内容摘要');
    }

    final targetDirPath = _resolveTargetDir(op, sourcePath, args);
    if (op != 'trash') {
      final d = Directory(targetDirPath);
      if (!d.existsSync() || (targetDirPath != rootDir.path && !_insideRoot('$targetDirPath/x'))) {
        throw PlatformException(code: 'file_action_failed', message: 'target dir missing');
      }
      if (op == 'move' && source.parent.path == targetDirPath) {
        throw PlatformException(code: 'file_action_failed', message: 'same dir');
      }
    }

    if (actionId != null) {
      _writeIntent(_buildIntent(actionId, op, sourcePath, args, sourceSha!, null));
    }
    final targetPath = _numberedTarget(targetDirPath, source.uri.pathSegments.last);
    try {
      if (!Directory(targetDirPath).existsSync()) {
        Directory(targetDirPath).createSync(recursive: true);
      }
      if (op == 'copy') {
        source.copySync(targetPath);
      } else {
        source.renameSync(targetPath);
      }
      if (actionId != null) {
        _writeIntent(_buildIntent(actionId, op, sourcePath, args, sourceSha!, targetPath));
      }
    } catch (_) {
      if (actionId != null && source.existsSync() && _sha256Of(sourcePath) == sourceSha) {
        _intentFile(actionId).deleteSync();
      }
      rethrow;
    }
    state.physicalWrites[actionId ?? 'no-action-${state.mutateCalls}'] =
        (state.physicalWrites[actionId ?? 'no-action-${state.mutateCalls}'] ?? 0) + 1;

    Map<String, Object?>? receipt;
    if (actionId != null) {
      receipt = _writeReceiptFromTarget(actionId, op, sourcePath, targetPath, args, sourceSha!);
    }

    await state.onAfterMutate?.call(op, sourcePath);

    if (state.dropNextMutateReceipt) {
      state.dropNextMutateReceipt = false;
      throw PlatformException(
          code: 'file_action_failed', message: 'simulated lost bridge receipt');
    }
    if (receipt != null) return _receiptResult(receipt, false);
    return {'path': targetPath, 'name': targetPath.split('/').last};
  }

  List<String> _candidates(String op, String sourcePath, int expectedSize, int expectedModified,
      String? directory) {
    if (op == 'copy') return const [];
    final name = sourcePath.split('/').last;
    final dot = name.lastIndexOf('.');
    final stem = dot > 0 ? name.substring(0, dot) : name;
    final ext = dot > 0 ? name.substring(dot) : '';
    bool nameMatches(String candidate) {
      if (candidate == name) return true;
      final re = RegExp('^${RegExp.escape(stem)} \\(([0-9]+)\\)${RegExp.escape(ext)}\$');
      return re.hasMatch(candidate);
    }

    bool versionMatches(String p) {
      final v = _version(p);
      return v != null && v.$1 == expectedSize && v.$2 == expectedModified;
    }

    final out = <String>[];
    if (op == 'trash') {
      void walk(Directory dir, int depth) {
        if (!dir.existsSync() || depth > 4) return;
        for (final e in dir.listSync(followLinks: false)) {
          if (e is Directory) {
            walk(e, depth + 1);
          } else if (e is File) {
            final fn = e.path.split('/').last;
            if (nameMatches(fn) && versionMatches(e.path)) out.add(e.path);
          }
        }
      }

      walk(trashDir, 1);
    } else if (directory != null) {
      final d = Directory(directory);
      if (d.existsSync()) {
        for (final e in d.listSync(followLinks: false)) {
          if (e is File && nameMatches(e.path.split('/').last) && versionMatches(e.path)) {
            out.add(e.path);
          }
        }
      }
    }
    return out;
  }

  @override
  Future<Map<String, Object?>> reconcileWorkspaceFileAction(
      Map<String, Object?> args) async {
    state.reconcileCalls++;
    _checkWorkspace(args);
    final actionId = args['actionId'] as String;
    final op = args['operation'] as String;
    final sourcePath = args['path'] as String;
    final expectedSize = (args['expectedSize'] as num).toInt();
    final expectedModified = (args['expectedModified'] as num).toInt();

    final existing = _readLedger(actionId);
    if (existing.isNotEmpty) {
      final matches = _bindingMatches(existing, args, isReceipt: true);
      if (matches && _receiptOnDisk(existing)) {
        return _receiptResult(existing, true, stateStr: 'completed');
      }
      return {'state': 'unverified', 'verified': false, 'actionId': actionId};
    }

    final sourceExists = FileSystemEntity.typeSync(sourcePath, followLinks: false) !=
        FileSystemEntityType.notFound;
    final candidates = _candidates(
        op, sourcePath, expectedSize, expectedModified, args['directory'] as String?);
    final sv = _version(sourcePath);
    final sourceUnchanged = sv != null &&
        sv.$1 == expectedSize &&
        sv.$2 == expectedModified &&
        ('${args['expectedSha256'] ?? ''}'.isEmpty ||
            _sha256Of(sourcePath) == args['expectedSha256']);

    final intent = _readIntent(actionId);
    if (intent.isEmpty) {
      if (op != 'copy' && sourceExists && sourceUnchanged && candidates.isEmpty) {
        return {'state': 'not_executed', 'verified': true, 'actionId': actionId};
      }
      return {
        'state': 'unverified',
        'verified': false,
        'actionId': actionId,
        'reason': 'missing_action_credential',
      };
    }

    if (!_bindingMatches(intent, args, isReceipt: false)) {
      return {'state': 'unverified', 'verified': false, 'actionId': actionId};
    }
    final sourceSha = '${intent['sourceSha256']}';
    if (sourceExists && _sha256Of(sourcePath) != sourceSha) {
      return {'state': 'unverified', 'verified': false, 'actionId': actionId};
    }
    final published = intent['publishedPath'] as String?;
    String? provenTarget;
    if (published != null && published.isNotEmpty) {
      if (File(published).existsSync() &&
          _sha256Of(published) == sourceSha &&
          _version(published)!.$1 == expectedSize &&
          (op == 'copy' || !sourceExists)) {
        provenTarget = published;
      }
    } else {
      final shaCandidates =
          candidates.where((p) => _sha256Of(p) == sourceSha).toList();
      if (op != 'copy' && sourceExists && shaCandidates.isEmpty && sourceUnchanged) {
        return {'state': 'not_executed', 'verified': true, 'actionId': actionId};
      }
    }
    if (provenTarget != null) {
      final receipt = _writeReceiptFromTarget(actionId, op, sourcePath, provenTarget, args, sourceSha);
      return {
        ..._receiptResult(receipt, true, stateStr: 'completed'),
        'recoveredWithoutReceipt': true,
      };
    }
    return {'state': 'unverified', 'verified': false, 'actionId': actionId};
  }

  @override
  Future<Map<String, Object?>?> getWidgetState(String key) async {
    state.getWidgetCalls++;
    final raw = state.widgetState[key];
    return raw == null ? <String, Object?>{} : jsonDecode(jsonEncode(raw)) as Map<String, Object?>;
  }

  @override
  Future<void> saveWidgetState(String key, Map<String, Object?> stateMap) async {
    if (state.failSaves) {
      throw PlatformException(code: 'save_failed', message: 'simulated disk full');
    }
    state.widgetState[key] = jsonDecode(jsonEncode(stateMap)) as Map<String, Object?>;
  }

  @override
  Future<Map<String, Object?>> createWorkspaceFileText(Map<String, Object?> args) async {
    state.createTextCalls++;
    _checkWorkspace(args);
    final dirPath = (args['directory'] as String?) ?? rootDir.path;
    final rawName = args['fileName'] as String;
    final text = args['text'] as String;
    final dot = rawName.lastIndexOf('.');
    final stem = dot > 0 ? rawName.substring(0, dot) : rawName;
    final ext = dot > 0 ? rawName.substring(dot) : '';
    if (!dirPath.startsWith(rootDir.path)) {
      throw PlatformException(code: 'file_create_failed', message: 'bad directory');
    }
    var targetPath = '$dirPath/$rawName';
    var i = 1;
    while (File(targetPath).existsSync() || Directory(targetPath).existsSync()) {
      targetPath = '$dirPath/$stem ($i)$ext';
      i++;
    }
    final f = File(targetPath);
    f.parent.createSync(recursive: true);
    f.writeAsStringSync(text, flush: true);
    final st = f.statSync();
    final sha = _sha256StubOrReal(text);
    final actionId = args['actionId'] as String?;
    if (actionId != null) {
      final receipt = {
        'actionId': actionId, 'operation': 'createText', 'sourcePath': targetPath,
        'path': targetPath, 'name': targetPath.split('/').last,
        'size': st.size, 'modified': st.modified.millisecondsSinceEpoch,
        'sha256': sha, 'executionCount': 1,
      };
      _writeLedger(receipt);
      return {...receipt, 'deduplicated': false, 'verified': true};
    }
    return {'path': targetPath, 'name': f.uri.pathSegments.last, 'size': st.size, 'sha256': sha};
  }

  String _sha256StubOrReal(String text) => sha256HexOfString(text);

  @override
  Future<String?> readFilePreview(Map<String, Object?> args) async {
    final path = args['path'] as String;
    final v = _version(path);
    if (v == null) throw PlatformException(code: 'file_unavailable', message: 'missing');
    if (args['expectedSize'] != null && (args['expectedSize'] as num).toInt() != v.$1) {
      throw PlatformException(code: 'file_unavailable', message: 'size mismatch');
    }
    if (args['expectedModified'] != null && (args['expectedModified'] as num).toInt() != v.$2) {
      throw PlatformException(code: 'file_unavailable', message: 'mtime mismatch');
    }
    final text = File(path).readAsStringSync();
    return text.length > 20000 ? text.substring(0, 20000) : text;
  }

  @override
  Future<bool> openWorkspaceFile(Map<String, Object?> args) async {
    state.openFileCalls++;
    final p = args['path'] as String;
    if (!File(p).existsSync()) return false;
    state.openedPaths.add(p);
    return true;
  }

  @override
  Future<Map<String, Object?>?> queryEmailAccounts() async {
    return state.emailStatus;
  }
}