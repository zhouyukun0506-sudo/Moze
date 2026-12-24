import 'package:material_ui/material_ui.dart';

import '../../core/moze_bridge.dart';
import '../../widgets/moze_product_components.dart';

/// D11 / 0.6.1 Tasks 01–04: Workspace-vs-device storage breakdown & safe allowlisted cache cleaner.
class MozeStorageSettingsPage extends StatefulWidget {
  const MozeStorageSettingsPage({
    super.key,
    required this.workspaceScope,
  });

  final String workspaceScope;

  @override
  State<MozeStorageSettingsPage> createState() =>
      _MozeStorageSettingsPageState();
}

class _Bucket {
  const _Bucket({
    required this.bytes,
    required this.count,
    required this.status,
  });

  final int bytes;
  final int count;
  final String status; // ok | empty | unreadable | restricted | unknown_remote | unknown
}

class _CacheEntry {
  const _CacheEntry({
    required this.id,
    required this.labelEn,
    required this.labelZh,
    required this.bytes,
    required this.count,
    required this.status,
  });

  final String id;
  final String labelEn;
  final String labelZh;
  final int bytes;
  final int count;
  final String status;
}

class _MozeStorageSettingsPageState extends State<MozeStorageSettingsPage> {
  bool _loading = true;
  bool _clearing = false;
  bool _loadFailed = false;
  int _loadSeq = 0;

  // Current workspace scope
  _Bucket _wsDocs = const _Bucket(bytes: 0, count: 0, status: 'empty');
  _Bucket _wsHandoffs = const _Bucket(bytes: 0, count: 0, status: 'empty');
  _Bucket _wsFiles = const _Bucket(bytes: 0, count: 0, status: 'empty');

  // Device / app scope
  _Bucket _docs = const _Bucket(bytes: 0, count: 0, status: 'empty');
  _Bucket _attachments = const _Bucket(bytes: 0, count: 0, status: 'empty');
  _Bucket _models = const _Bucket(bytes: 0, count: 0, status: 'empty');
  _Bucket _userFiles = const _Bucket(bytes: 0, count: 0, status: 'empty');
  _Bucket _cache = const _Bucket(bytes: 0, count: 0, status: 'empty');
  int _protectedCacheBytes = 0;
  int _totalBytes = 0;

  List<_CacheEntry> _candidates = const [];
  List<_CacheEntry> _skipped = const [];
  String? _statusMessage;
  MozeFeedbackKind _statusKind = MozeFeedbackKind.partial;

  @override
  void initState() {
    super.initState();
    _load();
  }

  @override
  void didUpdateWidget(covariant MozeStorageSettingsPage oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.workspaceScope != widget.workspaceScope) {
      _statusMessage = null;
      _load();
    }
  }

  Future<void> _load() async {
    final seq = ++_loadSeq;
    final scope = widget.workspaceScope;
    setState(() {
      _loading = true;
      _loadFailed = false;
    });
    try {
      final res = await mozeFrontendChannel.invokeMapMethod<String, Object?>(
        'getWorkspaceStorageSummary',
        {'workspace': scope},
      );
      if (!mounted || seq != _loadSeq || scope != widget.workspaceScope) return;
      final wsMap = res?['workspaceStats'] is Map
          ? Map<Object?, Object?>.from(res!['workspaceStats'] as Map)
          : const <Object?, Object?>{};
      final devMap = res?['deviceStats'] is Map
          ? Map<Object?, Object?>.from(res!['deviceStats'] as Map)
          : const <Object?, Object?>{};

      final docs = _readBucket(devMap, 'docs', fallbackMap: res);
      final attachments = _readBucket(devMap, 'attachments', fallbackMap: res);
      final models = _readBucket(devMap, 'models');
      final userFiles = _readBucket(devMap, 'userFiles', fallbackMap: res);
      final cache = _readBucket(
        devMap,
        'rebuildableCache',
        fallbackMap: res,
        legacyKey: 'cache',
      );
      final protectedBytes = _intVal(devMap['protectedCacheBytes']);
      final total = res != null && res.containsKey('totalBytes')
          ? _intVal(res['totalBytes'])
          : docs.bytes +
              attachments.bytes +
              models.bytes +
              userFiles.bytes +
              cache.bytes +
              protectedBytes;

      setState(() {
        _wsDocs = _readBucket(wsMap, 'docs');
        _wsHandoffs = _readBucket(wsMap, 'handoffs');
        _wsFiles = _readBucket(wsMap, 'workspaceFiles');
        _docs = docs;
        _attachments = attachments;
        _models = models;
        _userFiles = userFiles;
        _cache = cache;
        _protectedCacheBytes = protectedBytes;
        _totalBytes = total;
        _candidates = _parseEntries(res?['candidates']);
        _skipped = _parseEntries(res?['skippedCategories']);
        _loading = false;
      });
    } catch (_) {
      if (!mounted || seq != _loadSeq) return;
      setState(() {
        _loading = false;
        _loadFailed = true;
      });
    }
  }

  Future<void> _clearCache() async {
    if (_clearing || !_hasSafeCandidate) return;
    final seq = _loadSeq;
    setState(() {
      _clearing = true;
      _statusMessage = null;
    });
    try {
      final res = await mozeFrontendChannel.invokeMapMethod<String, Object?>(
        'clearAppRebuildableCache',
      );
      final freed = res != null && res.containsKey('clearedBytes')
          ? _intVal(res['clearedBytes'])
          : _intVal(res?['freedBytes']);
      final skipped = _intVal(res?['skippedCount']);
      final failed = _intVal(res?['failedCount']);
      final status = '${res?['status'] ?? 'ok'}';
      await _load();
      if (!mounted || seq + 1 != _loadSeq) {
        if (mounted) setState(() => _clearing = false);
        return;
      }
      setState(() {
        _clearing = false;
        if (failed > 0) {
          _statusKind = MozeFeedbackKind.error;
          _statusMessage = mozeT(
            context,
            'Cleared ${_formatBytes(freed)}; skipped $skipped active/protected item(s); $failed item(s) could not be removed. You can retry safely.',
            '已释放 ${_formatBytes(freed)}；跳过 $skipped 项受保护或使用中内容；$failed 项未能移除，可稍后重试。',
          );
        } else if (status == 'restricted') {
          _statusKind = MozeFeedbackKind.error;
          _statusMessage = mozeT(
            context,
            'Cache path was rejected for safety (symlink or invalid root). Nothing was deleted.',
            '缓存目录存在异常链接或越界风险，已安全跳过，未删除任何内容。',
          );
        } else {
          _statusKind = MozeFeedbackKind.partial;
          _statusMessage = mozeT(
            context,
            'Cleared ${_formatBytes(freed)} of rebuildable cache (${skipped > 0 ? "$skipped skipped, " : ""}documents and workspace files were kept).',
            '已清理 ${_formatBytes(freed)} 可重建缓存${skipped > 0 ? "，跳过 $skipped 项" : ""}，文稿、附件与工作区文件保持不变。',
          );
        }
      });
    } catch (_) {
      if (!mounted) return;
      setState(() {
        _clearing = false;
        _statusKind = MozeFeedbackKind.error;
        _statusMessage = mozeT(
          context,
          'Cleanup could not complete. Your documents and workspace files were kept.',
          '清理未能完成，你的文稿与工作区文件保持不变。',
        );
      });
    }
  }

  bool get _hasSafeCandidate => _cache.bytes > 0 && _cache.count > 0;

  _Bucket _readBucket(
    Map<Object?, Object?> map,
    String prefix, {
    Map<String, Object?>? fallbackMap,
    String? legacyKey,
  }) {
    final src = map.containsKey('${prefix}Bytes')
        ? map
        : (fallbackMap ?? const <String, Object?>{});
    final hasNew = src.containsKey('${prefix}Bytes');
    final hasLegacy = legacyKey != null && src.containsKey('${legacyKey}Bytes');
    if (!hasNew && !hasLegacy) {
      return const _Bucket(bytes: 0, count: 0, status: 'unknown');
    }
    final bytes = hasNew
        ? _intVal(src['${prefix}Bytes'])
        : _intVal(src['${legacyKey}Bytes']);
    final count = _intVal(src['${prefix}Count']);
    final status = (src['${prefix}Status'] as String?) ??
        (bytes == 0 ? 'empty' : 'ok');
    return _Bucket(bytes: bytes, count: count, status: status);
  }

  List<_CacheEntry> _parseEntries(Object? raw) {
    if (raw is! List) return const [];
    final out = <_CacheEntry>[];
    for (final row in raw) {
      if (row is! Map) continue;
      out.add(_CacheEntry(
        id: '${row['id'] ?? ''}',
        labelEn: '${row['labelEn'] ?? row['id'] ?? ''}',
        labelZh: '${row['labelZh'] ?? row['labelEn'] ?? row['id'] ?? ''}',
        bytes: _intVal(row['bytes']),
        count: _intVal(row['count']),
        status: '${row['status'] ?? 'ok'}',
      ));
    }
    return out;
  }

  int _intVal(Object? v) => v is num ? v.toInt() : 0;

  String _formatBucket(BuildContext context, _Bucket b) {
    return switch (b.status) {
      'unknown_remote' => mozeT(context, 'Remote', '远端未统计'),
      'unreadable' => mozeT(context, 'Unreadable', '读取失败'),
      'restricted' => mozeT(context, 'Restricted', '访问受限'),
      'unknown' => mozeT(context, 'Unknown', '未知'),
      'empty' => '0B',
      _ => _formatBytes(b.bytes),
    };
  }

  String _formatBytes(int bytes) {
    if (bytes < 1024) return '${bytes}B';
    if (bytes < 1024 * 1024) return '${(bytes / 1024).toStringAsFixed(1)}KB';
    return '${(bytes / (1024 * 1024)).toStringAsFixed(1)}MB';
  }

  @override
  Widget build(BuildContext context) {
    final safeBtnEnabled = !_clearing && _hasSafeCandidate;
    return Scaffold(
      appBar: AppBar(
        title: Text(mozeT(context, 'Storage & Cache', '存储与缓存')),
      ),
      body: _loading
          ? const Center(child: CircularProgressIndicator())
          : _loadFailed
              ? Center(
                  child: Padding(
                    padding: const EdgeInsets.all(MozeStyle.gutter),
                    child: MozeFeedback(
                      kind: MozeFeedbackKind.error,
                      title: mozeT(
                        context,
                        'Could not read storage usage',
                        '无法读取存储占用',
                      ),
                      actionLabel: mozeT(context, 'Retry', '重试'),
                      onAction: _load,
                    ),
                  ),
                )
              : ListView(
                  padding: const EdgeInsets.all(MozeStyle.gutter),
                  children: [
                    MozeSectionHeader(
                      mozeT(context, 'Current workspace', '当前工作区'),
                    ),
                    const SizedBox(height: MozeStyle.gap),
                    ListTile(
                      title: Text(mozeT(context, 'Editable documents', '可编辑文稿')),
                      subtitle: Text(mozeT(context, 'This workspace only', '仅当前工作区')),
                      trailing: Text(_formatBucket(context, _wsDocs)),
                    ),
                    ListTile(
                      title: Text(mozeT(context, 'Handoff records', '跨端接力记录')),
                      trailing: Text(_formatBucket(context, _wsHandoffs)),
                    ),
                    ListTile(
                      title: Text(mozeT(context, 'Workspace files', '工作区文件')),
                      trailing: Text(_formatBucket(context, _wsFiles)),
                    ),
                    MozeStyle.divider(context),
                    const SizedBox(height: MozeStyle.gap),
                    MozeSectionHeader(
                      mozeT(context, 'This device · this app', '本设备 · 此应用'),
                    ),
                    const SizedBox(height: MozeStyle.gap),
                    ListTile(
                      title: Text(mozeT(context, 'All editable docs & exports', '全部文稿与导出')),
                      subtitle: Text(mozeT(context, 'Kept during cleanup', '清理缓存时保留')),
                      trailing: Text(_formatBucket(context, _docs)),
                    ),
                    ListTile(
                      title: Text(mozeT(context, 'Other exports & handoffs', '其他导出与交接')),
                      subtitle: Text(mozeT(context, 'Kept during cleanup', '清理缓存时保留')),
                      trailing: Text(_formatBucket(context, _attachments)),
                    ),
                    ListTile(
                      title: Text(mozeT(context, 'Local models', '本地模型')),
                      subtitle: Text(mozeT(context, 'Kept during cleanup', '清理缓存时保留')),
                      trailing: Text(_formatBucket(context, _models)),
                    ),
                    ListTile(
                      title: Text(mozeT(context, 'Workspace files (read-only)', '工作区文件（只读统计）')),
                      subtitle: Text(mozeT(context, 'Never deleted by cache cleanup', '不会被缓存清理删除')),
                      trailing: Text(_formatBucket(context, _userFiles)),
                    ),
                    ListTile(
                      title: Text(mozeT(context, 'Protected runtime & staging', '受保护运行与暂存目录')),
                      subtitle: Text(mozeT(context, 'Active temp, backups, camera, updates', '运行临时、备份、拍照与更新暂存')),
                      trailing: Text(_formatBytes(_protectedCacheBytes)),
                    ),
                    ListTile(
                      title: Text(mozeT(context, 'Safe rebuildable cache', '可安全清理缓存')),
                      subtitle: Text(
                        _hasSafeCandidate
                            ? mozeT(context, 'Only allowlisted app cache', '仅限白名单应用缓存')
                            : mozeT(context, 'No clearable cache right now', '暂无可清理缓存'),
                      ),
                      trailing: Text(_formatBucket(context, _cache)),
                    ),
                    if (_candidates.isNotEmpty) ...[
                      const SizedBox(height: MozeStyle.gap),
                      MozeSectionHeader(
                        mozeT(context, 'Will clear', '拟清理项'),
                      ),
                      for (final c in _candidates)
                        ListTile(
                          dense: true,
                          title: Text(mozeT(context, c.labelEn, c.labelZh)),
                          trailing: Text(_formatBytes(c.bytes)),
                        ),
                    ],
                    if (_skipped.isNotEmpty) ...[
                      const SizedBox(height: MozeStyle.gap),
                      MozeSectionHeader(
                        mozeT(context, 'Kept (never deleted)', '保留项（不会删除）'),
                      ),
                      for (final s in _skipped)
                        ListTile(
                          dense: true,
                          title: Text(mozeT(context, s.labelEn, s.labelZh)),
                          trailing: Text(_formatBytes(s.bytes)),
                        ),
                    ],
                    MozeStyle.divider(context),
                    ListTile(
                      title: Text(
                        mozeT(context, 'Total tracked', '合计'),
                        style: const TextStyle(fontWeight: FontWeight.w600),
                      ),
                      trailing: Text(
                        _formatBytes(_totalBytes),
                        style: const TextStyle(fontWeight: FontWeight.w600),
                      ),
                    ),
                    const SizedBox(height: MozeStyle.gutter),
                    FilledButton.icon(
                      key: const ValueKey('storage-clear-cache-button'),
                      onPressed: safeBtnEnabled ? _clearCache : null,
                      icon: _clearing
                          ? const SizedBox(
                              width: 16,
                              height: 16,
                              child: CircularProgressIndicator(strokeWidth: 2),
                            )
                          : const Icon(Icons.cleaning_services_outlined, size: 18),
                      label: Text(
                        _hasSafeCandidate
                            ? mozeT(context, 'Clear rebuildable cache', '清理可重建缓存')
                            : mozeT(context, 'No clearable cache right now', '暂无可清理缓存'),
                      ),
                    ),
                    if (_statusMessage != null) ...[
                      const SizedBox(height: MozeStyle.inset),
                      MozeFeedback(
                        kind: _statusKind,
                        title: _statusMessage!,
                      ),
                    ],
                  ],
                ),
    );
  }
}
