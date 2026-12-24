import 'package:fl_clash/ui/shape.dart';
import 'package:fl_clash/ui/surface.dart';
import 'widgets/moze_product_components.dart';
import 'widgets/moze_product_motion.dart';
import 'app_icon.dart';
import 'package:fl_clash/ui/color.dart';
import 'dart:async';

import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';
import 'moze_selectable_text.dart';
import 'core/moze_diagnostics_log.dart';

const _board = MethodChannel('com.openmausbot.android/moze-board');
const _frontend = MethodChannel('com.openmausbot.android/frontend');
const _exampleVpsEndpoint = 'https://vps.example.invalid';

typedef _VpsMap = Map<String, Object?>;

_VpsMap _asMap(Object? value) =>
    value is Map ? Map<String, Object?>.from(value) : <String, Object?>{};

List<_VpsMap> _asList(Object? value) =>
    value is List ? value.whereType<Map>().map(_asMap).toList() : const [];

String _label(BuildContext context, String en, String zh) =>
    Localizations.localeOf(context).languageCode == 'zh' ? zh : en;

class VpsSitesPage extends StatefulWidget {
  const VpsSitesPage({this.embedded = false, super.key});

  final bool embedded;

  @override
  State<VpsSitesPage> createState() => _VpsSitesPageState();
}

class _VpsSitesPageState extends State<VpsSitesPage> {
  _VpsMap _config = const {};
  _VpsMap _overview = const {};
  _VpsMap? _activeWorkspace;
  bool _loading = true;
  String? _error;
  final Set<String> _busySlugs = {};

  @override
  void initState() {
    super.initState();
    unawaited(_loadWorkspace());
    unawaited(_load());
  }

  Future<void> _loadWorkspace() async {
    try {
      final rawWs = await _frontend
          .invokeMapMethod<String, Object?>('getActiveWorkspace');
      if (mounted && rawWs != null) {
        setState(() => _activeWorkspace = _asMap(rawWs));
      }
    } catch (e, st) {
          mozeLog.warn('vps_sites_page', 'caught exception in vps_sites_page._asMap', e, st);
        }
  }

  Future<void> _load() async {
    setState(() {
      _loading = true;
      _error = null;
    });
    try {
      final cfgRes = _asMap(await _board.invokeMapMethod<String, Object?>('vpsConfig'));
      final cfg = _asMap(cfgRes['config']);
      _VpsMap overview = const {};
      String? loadError;
      if (cfg['configured'] == true) {
        try {
          overview = _asMap(
              await _board.invokeMapMethod<String, Object?>('vpsOverview'));
        } on PlatformException catch (error) {
          if (!mounted) return;
          loadError = error.message ??
              _label(context, 'Could not reach VPS.', '暂时连不上 VPS。');
        }
      }
      if (!mounted) return;
      setState(() {
        _config = cfg;
        _overview = overview;
        _error = loadError;
        _loading = false;
      });
    } on PlatformException catch (error) {
      if (!mounted) return;
      setState(() {
        _error = error.message ??
            _label(context, 'Failed to load VPS settings.', '读取 VPS 配置失败。');
        _loading = false;
      });
    }
  }

  Future<void> _editConfig() async {
    final endpointCtl = TextEditingController(
      text: '${_config['endpoint'] ?? ''}'.isNotEmpty
          ? '${_config['endpoint']}'
          : '',
    );
    final labelCtl = TextEditingController(
      text: '${_config['label'] ?? ''}'.isNotEmpty
          ? '${_config['label']}'
          : '',
    );
    final tokenCtl = TextEditingController();
    final hasToken = _config['hasToken'] == true;

    final saved = await showDialog<bool>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: Text(_label(dialogContext, 'VPS connection', 'VPS 连接设置')),
        content: SingleChildScrollView(
          child: Column(mainAxisSize: MainAxisSize.min, children: [
            TextField(
              controller: endpointCtl,
              decoration: InputDecoration(
                labelText: _label(dialogContext, 'Control Endpoint URL', '托管控制地址'),
                hintText: _exampleVpsEndpoint,
              ),
            ),
            const SizedBox(height: 12),
            TextField(
              controller: labelCtl,
              decoration: InputDecoration(
                labelText: _label(dialogContext, 'Label', '备注名称'),
              ),
            ),
            const SizedBox(height: 12),
            TextField(
              controller: tokenCtl,
              obscureText: true,
              decoration: InputDecoration(
                labelText: hasToken
                    ? _label(dialogContext, 'Bearer Token (leave blank to keep)',
                        '控制 Token（留空保持不变）')
                    : _label(dialogContext, 'Bearer Token', '控制 Token'),
              ),
            ),
          ]),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(dialogContext, false),
            child: Text(_label(dialogContext, 'Cancel', '取消')),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(dialogContext, true),
            child: Text(_label(dialogContext, 'Save', '保存')),
          ),
        ],
      ),
    );
    if (saved != true || !mounted) return;
    try {
      final token = tokenCtl.text.trim();
      await _board.invokeMapMethod<String, Object?>('saveVpsConfig', {
        'payload': {
          'endpoint': endpointCtl.text.trim(),
          'label': labelCtl.text.trim(),
          if (token.isNotEmpty) 'token': token,
        },
      });
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(
        content: Text(_label(context, 'VPS connection saved', '已保存 VPS 配置')),
      ));
      await _load();
    } on PlatformException catch (error) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(
        content: Text(error.message ??
            _label(context, 'Could not save VPS configuration.', '保存失败。')),
      ));
    }
  }

  Future<void> _siteAction(String slug, String action) async {
    if (_busySlugs.contains(slug)) return;
    setState(() => _busySlugs.add(slug));
    try {
      await _board.invokeMapMethod<String, Object?>('vpsSiteAction', {
        'slug': slug,
        'payload': {'action': action},
      });
      await _load();
    } on PlatformException catch (error) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(SnackBar(
          content: Text(error.message ??
              _label(context, 'Action failed.', '操作失败。')),
        ));
      }
    } finally {
      if (mounted) setState(() => _busySlugs.remove(slug));
    }
  }

  Future<void> _deleteSite(String slug, String title) async {
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: Text(_label(dialogContext, 'Delete site?', '删除网站？')),
        content: Text(_label(
          dialogContext,
          'Remove "$title" ($slug) from the VPS permanently?',
          '确定从 VPS 永久移除「$title」（$slug）吗？',
        )),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(dialogContext, false),
            child: Text(_label(dialogContext, 'Cancel', '取消')),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(dialogContext, true),
            child: Text(_label(dialogContext, 'Delete', '删除')),
          ),
        ],
      ),
    );
    if (confirmed != true || !mounted) return;
    setState(() => _busySlugs.add(slug));
    try {
      await _board.invokeMapMethod<String, Object?>('vpsSiteDelete', {
        'slug': slug,
      });
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(SnackBar(
          content: Text(_label(context, 'Site deleted', '站点已删除')),
        ));
      }
      await _load();
    } on PlatformException catch (error) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(SnackBar(
          content: Text(error.message ??
              _label(context, 'Could not delete site.', '删除失败。')),
        ));
      }
    } finally {
      if (mounted) setState(() => _busySlugs.remove(slug));
    }
  }

  Future<void> _showLogs(String slug, String title) async {
    String logs = '';
    String? err;
    try {
      final res = _asMap(await _board.invokeMapMethod<String, Object?>(
        'vpsSiteLogs',
        {'slug': slug, 'lines': 100},
      ));
      logs = '${res['logs'] ?? ''}';
    } on PlatformException catch (error) {
      if (!mounted) return;
      err = error.message ?? _label(context, 'Failed to read logs.', '读取日志失败。');
    }
    if (!mounted) return;
    await showModalBottomSheet<void>(
      sheetAnimationStyle: MozeMotion.sheetStyle(context),
      context: context,
      showDragHandle: true,
      isScrollControlled: true,
      builder: (sheetContext) => DraggableScrollableSheet(
        expand: false,
        initialChildSize: 0.65,
        minChildSize: 0.35,
        maxChildSize: 0.92,
        builder: (_, controller) => Padding(
          padding: const EdgeInsets.fromLTRB(16, 4, 16, 20),
          child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            Text('$title · ${_label(sheetContext, 'Logs', '运行日志')}',
                maxLines: 2, overflow: TextOverflow.ellipsis,
                style: MozeStyle.title(sheetContext)),
            const SizedBox(height: 10),
            Expanded(
              child: Container(
                width: double.infinity,
                padding: const EdgeInsets.all(12),
                decoration: ShapeDecoration(
                  color: SurfaceLevel.inset.colorOf(Theme.of(sheetContext).colorScheme),
                  shape: AppShape.md,
                ),
                child: SingleChildScrollView(
                  controller: controller,
                  child: MozeSelectableText(
                    err ?? (logs.trim().isEmpty ? '(no logs)' : logs),
                    style: Theme.of(sheetContext)
                        .textTheme
                        .bodySmall
                        ?.copyWith(fontFamily: 'monospace'),
                  ),
                ),
              ),
            ),
          ]),
        ),
      ),
    );
  }

  Future<void> _openUrl(String url) async {
    try {
      await _board.invokeMethod<void>('openLink', {'url': url});
    } on PlatformException catch (error) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(SnackBar(
          content: Text(error.message ?? url),
        ));
      }
    }
  }

  Widget _meter(BuildContext context, String label, num used, num total,
      String unit) {
    final scheme = Theme.of(context).colorScheme;
    final ratio = total > 0 ? (used / total).clamp(0.0, 1.0).toDouble() : 0.0;
    final color = ratio >= 0.9
        ? scheme.error
        : ratio >= 0.78
            ? scheme.warning
            : scheme.primary;
    return Padding(
      padding: const EdgeInsets.only(bottom: 10),
      child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        SizedBox(
          width: double.infinity,
          child: Wrap(
            alignment: WrapAlignment.spaceBetween,
            crossAxisAlignment: WrapCrossAlignment.center,
            spacing: MozeStyle.gap, runSpacing: 2,
            children: [
              Text(label, style: MozeStyle.metadata(context)),
              Text('${used is double ? used.toStringAsFixed(1) : used} / ${total is double ? total.toStringAsFixed(1) : total} $unit',
                  style: MozeStyle.time(context).copyWith(color: scheme.onSurface)),
            ],
          ),
        ),
        const SizedBox(height: 4),
        LinearProgressIndicator(
          value: ratio,
          color: color,
          backgroundColor: SurfaceLevel.inset.colorOf(scheme),
          borderRadius: AppRadius.full,
        ),
      ]),
    );
  }

  Widget _hostCard(BuildContext context) {
    final host = _asMap(_overview['host']);
    final limits = _asMap(_overview['limits']);
    final scheme = Theme.of(context).colorScheme;
    if (host.isEmpty) return const SizedBox.shrink();

    final memTotal = (host['memTotalMb'] as num?) ?? 0;
    final memUsed = (host['memUsedMb'] as num?) ?? 0;
    final swapTotal = (host['swapTotalMb'] as num?) ?? 0;
    final swapUsed = (host['swapUsedMb'] as num?) ?? 0;
    final diskTotal = (host['diskTotalGb'] as num?) ?? 0;
    final diskAvail = (host['diskAvailGb'] as num?) ?? 0;
    final diskUsed = (diskTotal - diskAvail).clamp(0, diskTotal);
    final runningDyn = (limits['runningDynamicCount'] as num?) ?? 0;
    final maxDyn = (limits['maxRunningDynamic'] as num?) ?? 2;
    final dynCapMb = (limits['dynamicMemoryMaxMb'] as num?) ?? 128;
    final loadAvg = (host['loadAvg'] as List?)?.join(' / ') ?? '-';

    return Card(
      elevation: 0,
      color: context.raisedSurfaceLevel.colorOf(scheme),
      shape: AppShape.lg,
      margin: const EdgeInsets.only(bottom: 12),
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Row(children: [
            const Icon(Icons.dns_outlined, size: 20),
            const SizedBox(width: 8),
            Expanded(
              child: Text(
                '${_config['label'] ?? ''}'.trim().isNotEmpty
                    ? '${_config['label']}'
                    : '${_overview['domain'] ?? 'VPS'}',
                style: Theme.of(context).textTheme.titleMedium,
              ),
            ),
            Flexible(child: Container(
              padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
              decoration: ShapeDecoration(
                color: SurfaceLevel.block.colorOf(scheme),
                shape: AppShape.full,
              ),
              child: Text(
                _label(context, 'Dynamic $runningDyn/$maxDyn',
                    '动态运行 $runningDyn/$maxDyn'),
                style: MozeStyle.metadata(context),
              ),
            )),
          ]),
          const SizedBox(height: 12),
          _meter(context, _label(context, 'Memory', '内存'), memUsed, memTotal, 'MB'),
          if (swapTotal > 0)
            _meter(context, _label(context, 'Swap cushion', 'Swap 兜底'),
                swapUsed, swapTotal, 'MB'),
          _meter(context, _label(context, 'Disk', '磁盘'), diskUsed, diskTotal, 'GB'),
          Text(
            _label(
              context,
              'Load: $loadAvg · Per-app guard: ${dynCapMb}MB RAM / 25% CPU',
              '负载: $loadAvg · 单动态站上限: ${dynCapMb}MB 内存 / 25% CPU',
            ),
            style: Theme.of(context)
                .textTheme
                .bodySmall
                ?.copyWith(color: scheme.onSurfaceVariant),
          ),
        ]),
      ),
    );
  }

  Widget _siteCard(BuildContext context, _VpsMap site) {
    final scheme = Theme.of(context).colorScheme;
    final slug = '${site['slug'] ?? ''}';
    final title = '${site['title'] ?? slug}';
    final type = '${site['type'] ?? 'static'}';
    final isDynamic = type == 'dynamic';
    final status = '${site['status'] ?? (isDynamic ? 'stopped' : 'active')}';
    final url = '${site['url'] ?? ''}';
    final runtime = '${site['runtime'] ?? ''}';
    final rssMb = site['rssMb'] as num?;
    final diskKb = site['diskKb'] as num?;
    final busy = _busySlugs.contains(slug);

    final (dotColor, statusText) = switch (status) {
      'active' || 'running' => (
          scheme.success,
          _label(context, isDynamic ? 'Running' : 'Online',
              isDynamic ? '运行中' : '已上线'),
        ),
      'failed' => (scheme.error, _label(context, 'Failed', '异常')),
      'starting' => (scheme.warning, _label(context, 'Starting', '启动中')),
      _ => (scheme.outline, _label(context, 'Stopped', '已停止')),
    };

    return Card(
      elevation: 0,
      color: context.raisedSurfaceLevel.colorOf(scheme),
      shape: AppShape.lg,
      margin: const EdgeInsets.only(bottom: 10),
      child: Padding(
        padding: const EdgeInsets.fromLTRB(16, 12, 12, 10),
        child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Row(children: [
            Container(
              width: 9,
              height: 9,
              margin: const EdgeInsets.only(right: 8),
              decoration: BoxDecoration(color: dotColor, shape: BoxShape.circle),
            ),
            Expanded(
              child: Text(title,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: Theme.of(context).textTheme.titleSmall),
            ),
            Flexible(child: Container(
              padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 2),
              decoration: ShapeDecoration(
                color: SurfaceLevel.block.colorOf(scheme),
                shape: AppShape.full,
              ),
              child: Text(
                isDynamic
                    ? '${_label(context, 'Dynamic', '动态')} · $runtime'
                    : _label(context, 'Static', '静态'),
                style: MozeStyle.metadata(context),
              ),
            )),
          ]),
          const SizedBox(height: 6),
          Wrap(spacing: 10, runSpacing: 4, children: [
            Text(statusText,
                style: Theme.of(context)
                    .textTheme
                    .bodySmall
                    ?.copyWith(color: dotColor, fontWeight: FontWeight.w600)),
            if (rssMb != null)
              Text('${rssMb}MB RAM',
                  style: Theme.of(context).textTheme.bodySmall),
            if (diskKb != null)
              Text(
                  diskKb >= 1024
                      ? '${(diskKb / 1024).toStringAsFixed(1)} MB'
                      : '$diskKb KB',
                  style: Theme.of(context).textTheme.bodySmall),
          ]),
          if (url.isNotEmpty) ...[
            const SizedBox(height: 6),
            InkWell(
              onTap: () => _openUrl(url),
              child: Text(
                url,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: Theme.of(context)
                    .textTheme
                    .bodySmall
                    ?.copyWith(color: scheme.primary),
              ),
            ),
          ],
          const SizedBox(height: 8),
          Wrap(spacing: 6, runSpacing: 4, children: [
            if (url.isNotEmpty)
              ActionChip(
                avatar: const AppIcon(Icons.open_in_new, size: 16),
                label: Text(_label(context, 'Open', '打开')),
                onPressed: () => _openUrl(url),
              ),
            if (url.isNotEmpty)
              ActionChip(
                avatar: const AppIcon(Icons.copy_rounded, size: 16),
                label: Text(_label(context, 'Copy', '复制')),
                onPressed: () {
                  unawaited(Clipboard.setData(ClipboardData(text: url)));
                  ScaffoldMessenger.of(context).showSnackBar(SnackBar(
                    content: Text(_label(context, 'URL copied', '链接已复制')),
                  ));
                },
              ),
            if (isDynamic && status != 'running')
              ActionChip(
                avatar: const AppIcon(Icons.play_arrow, size: 16),
                label: Text(_label(context, 'Start', '启动')),
                onPressed: busy ? null : () => _siteAction(slug, 'start'),
              ),
            if (isDynamic && status == 'running') ...[
              ActionChip(
                avatar: const AppIcon(Icons.stop, size: 16),
                label: Text(_label(context, 'Stop', '停止')),
                onPressed: busy ? null : () => _siteAction(slug, 'stop'),
              ),
              ActionChip(
                avatar: const AppIcon(Icons.restart_alt, size: 16),
                label: Text(_label(context, 'Restart', '重启')),
                onPressed: busy ? null : () => _siteAction(slug, 'restart'),
              ),
            ],
            if (isDynamic)
              ActionChip(
                avatar: const AppIcon(Icons.article_outlined, size: 16),
                label: Text(_label(context, 'Logs', '日志')),
                onPressed: busy ? null : () => _showLogs(slug, title),
              ),
            ActionChip(
              avatar: Icon(Icons.delete_outline, size: 16, color: scheme.error),
              label: Text(_label(context, 'Delete', '删除'),
                  style: TextStyle(color: scheme.error)),
              onPressed: busy ? null : () => _deleteSite(slug, title),
            ),
          ]),
        ]),
      ),
    );
  }

  Widget _buildBody(BuildContext context) {
    final configured = _config['configured'] == true;
    final sites = _asList(_overview['sites']);
    if (_loading && _overview.isEmpty && _config.isEmpty) {
      return const Center(child: CircularProgressIndicator());
    }
    return RefreshIndicator(
      onRefresh: _load,
      child: ListView(
        padding: EdgeInsets.fromLTRB(
            16,
            widget.embedded ? 6 : 12,
            16,
            28 + MediaQuery.paddingOf(context).bottom),
        children: [
          if (widget.embedded)
            Padding(
              padding: const EdgeInsets.only(bottom: 8),
              child: Row(children: [
                const Icon(Icons.public_outlined, size: 19),
                const SizedBox(width: 8),
                Expanded(
                  child: Text(
                    _label(context, 'VPS Web Hosting', 'VPS 网站托管'),
                    style: Theme.of(context)
                        .textTheme
                        .titleMedium
                        ?.copyWith(fontWeight: FontWeight.w700),
                  ),
                ),
                IconButton(
                  tooltip: _label(
                      context, 'VPS connection settings', 'VPS 连接设置'),
                  onPressed: _editConfig,
                  icon: const Icon(Icons.tune, size: 20),
                ),
                IconButton(
                  tooltip: _label(context, 'Refresh', '刷新'),
                  onPressed: _loading ? null : _load,
                  icon: const AppIcon(Icons.refresh, size: 20),
                ),
              ]),
            ),
          if (_activeWorkspace != null)
            Padding(
              padding: const EdgeInsets.only(bottom: 10),
              child: Row(children: [
                Icon(
                  _activeWorkspace?['mode'] == 'mac'
                      ? Icons.laptop_mac_outlined
                      : Icons.smartphone_outlined,
                  size: 16,
                  color: Theme.of(context).colorScheme.onSurfaceVariant,
                ),
                const SizedBox(width: 6),
                Expanded(
                  child: Text(
                    _activeWorkspace?['mode'] == 'mac'
                        ? _label(
                            context,
                            'Workspace: Mac (${_activeWorkspace?['label'] ?? 'Mac'}) · Proxied to Mac',
                            '当前工作区：Mac（${_activeWorkspace?['label'] ?? 'Mac'}）· 托管配置与站点操作由电脑代理',
                          )
                        : _label(
                            context,
                            'Workspace: This device',
                            '当前工作区：本机',
                          ),
                    style: Theme.of(context).textTheme.bodySmall?.copyWith(
                          color: Theme.of(context).colorScheme.onSurfaceVariant,
                        ),
                  ),
                ),
              ]),
            ),
          if (!configured)
            Card(
              elevation: 0,
              child: Padding(
                padding: const EdgeInsets.all(16),
                child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                          _label(context, 'Connect your VPS',
                              '连接你的 VPS 建站托管'),
                          style: Theme.of(context).textTheme.titleMedium),
                      const SizedBox(height: 6),
                      Text(_label(
                        context,
                        'Save your VPS hosting endpoint and control token so bots can safely deploy static & sandboxed dynamic sites.',
                        '填入 VPS 托管地址和控制 Token 后，机器人即可在对话中一键发布静态页面或受限动态服务。',
                      )),
                      const SizedBox(height: 12),
                      FilledButton.icon(
                        onPressed: _editConfig,
                        icon: const Icon(Icons.settings),
                        label: Text(_label(context, 'Configure VPS', '配置连接')),
                      ),
                    ]),
              ),
            )
          else ...[
            if (_error != null)
              Card(
                color: Theme.of(context).colorScheme.errorContainer,
                child: ListTile(
                  title: Text(_error!,
                      style: TextStyle(
                          color: Theme.of(context)
                              .colorScheme
                              .onErrorContainer)),
                  trailing: IconButton(
                    onPressed: _load,
                    icon: const AppIcon(Icons.refresh),
                  ),
                ),
              ),
            _hostCard(context),
            if (sites.isEmpty && _error == null)
              Card(
                elevation: 0,
                child: Padding(
                  padding: const EdgeInsets.all(20),
                  child: Column(children: [
                    const Icon(Icons.public_outlined, size: 36),
                    const SizedBox(height: 10),
                    Text(_label(
                        context, 'No websites deployed yet', '还没有已发布的网站')),
                    const SizedBox(height: 6),
                    Text(
                      _label(
                        context,
                        'Ask eMoze or any bot in chat to publish a static page or lightweight Node/Python app to your VPS.',
                        '在聊天里直接让 eMoze 或其他机器人帮你部署静态网页或轻量 Node/Python 动态站即可。',
                      ),
                      textAlign: TextAlign.center,
                      style: Theme.of(context).textTheme.bodySmall,
                    ),
                  ]),
                ),
              )
            else
              for (final site in sites) _siteCard(context, site),
          ],
        ],
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final body = _buildBody(context);
    if (widget.embedded) return body;
    return Scaffold(
      appBar: AppBar(
        title: Text(_label(context, 'VPS Web Hosting', 'VPS 网站托管')),
        actions: [
          IconButton(
            tooltip: _label(context, 'VPS connection settings', 'VPS 连接设置'),
            onPressed: _editConfig,
            icon: const Icon(Icons.tune),
          ),
          IconButton(
            tooltip: _label(context, 'Refresh', '刷新'),
            onPressed: _loading ? null : _load,
            icon: const AppIcon(Icons.refresh),
          ),
        ],
      ),
      body: body,
    );
  }
}
