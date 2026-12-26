import 'dart:async';

import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';
import 'package:fl_clash/ui/shape.dart';
import 'package:fl_clash/ui/surface.dart';
import 'widgets/moze_product_motion.dart';
import 'widgets/moze_settings_layout.dart';
import 'design_system/moze_style.dart';

import 'app_icon.dart';
import 'companion_files.dart';
import 'device_contact.dart';
import 'android_window.dart';
import 'connection_preflight.dart';
import 'connection_retry.dart';
import 'fusion_tile.dart';
import 'features/iui/iui_card.dart';
import 'moze_selectable_text.dart';
import 'remote_desktop_page.dart';
import 'widgets/moze_connection_preflight.dart';
import 'widgets/moze_device_contact.dart';
import 'widgets/moze_remote_theme_guard.dart';
import 'app/moze_error_boundary.dart';

const _frontend = MethodChannel('com.openmausbot.android/frontend');

String _t(BuildContext context, String english, String chinese) =>
    Localizations.localeOf(context).languageCode.toLowerCase().startsWith('zh')
        ? chinese
        : english;

String _clock(int millis) {
  if (millis <= 0) return '';
  final date = DateTime.fromMillisecondsSinceEpoch(millis);
  String two(int value) => value.toString().padLeft(2, '0');
  return '${two(date.month)}-${two(date.day)} ${two(date.hour)}:${two(date.minute)}:${two(date.second)}';
}

/// The paired Mac's real workspace, reached through the Companion's allowlisted
/// proxy. Every number and row here is read from the Mac at the moment of the
/// refresh. File transfers and the diagnostic conversation each require a
/// separate explicit action; refreshing never transfers files.
class ComputerWorkspacePage extends StatefulWidget {
  const ComputerWorkspacePage({
    required this.computer,
    this.embedded = false,
    this.renderMarkdown,
    this.autoRetryOnTransient = false,
    super.key,
  });

  final Map<String, Object?> computer;
  final bool embedded;
  final Widget Function(String text)? renderMarkdown;

  /// Production pages may retry transient read failures with bounded backoff.
  /// Tests and offline previews keep this off unless they inject a scheduler.
  final bool autoRetryOnTransient;

  @override
  State<ComputerWorkspacePage> createState() => _ComputerWorkspacePageState();
}

class _ComputerWorkspacePageState extends State<ComputerWorkspacePage>
    with WidgetsBindingObserver {
  final TextEditingController _title = TextEditingController();
  late final MozeConnectionRetryCoordinator _retry = MozeConnectionRetryCoordinator();
  Map<String, Object?> _workspace = const {};
  Map<String, Object?> _desktop = const {};
  bool _loading = true;
  String? _errorCode;
  String? _errorText;
  String _selectedBotId = '';
  bool _checkBusy = false;
  bool _undoBusy = false;
  Map<String, Object?>? _check;
  String? _checkMessage;
  bool _checkFailed = false;
  int _workspaceLoad = 0;
  int _visit = 0;

  String get _computerId => '${widget.computer['id'] ?? ''}';
  String get _retryKey => 'computer:$_computerId';

  MozeConnectionResult _outcomeForFailure(String? code, String? message) {
    if (code == null) return MozeConnectionResult.confirmed;
    final c = code.toLowerCase();
    final m = message ?? '';
    if (c.contains('revoked') ||
        c.contains('expired') ||
        c.contains('unpaired')) {
      return MozeConnectionResult.revoked;
    }
    if (m.contains('安全证书') || m.toLowerCase().contains('certificate')) {
      return MozeConnectionResult.identityMismatch;
    }
    if (c.contains('permission') || m.contains('拒绝')) {
      return MozeConnectionResult.permissionDenied;
    }
    if (c.contains('unsupported') || c.contains('too_old')) {
      return MozeConnectionResult.unsupported;
    }
    return MozeConnectionResult.transient;
  }

  Future<MozeConnectionResult> _retryAttempt() async {
    if (!mounted) return MozeConnectionResult.revoked;
    await _load(fromRetry: true);
    if (!mounted) return MozeConnectionResult.revoked;
    return _outcomeForFailure(_errorCode, _errorText);
  }
  String get _label => '${widget.computer['label'] ?? widget.computer['serverName'] ?? 'Mac'}';
  List<Map<String, Object?>> get _bots => _maps(_workspace['bots']);
  List<Map<String, Object?>> get _threads => _maps(_workspace['threads']);
  bool get _connected => _workspace['state'] == 'connected' && _errorText == null;

  @override
  void initState() {
    super.initState();
    if (widget.autoRetryOnTransient) {
      WidgetsBinding.instance.addObserver(this);
    }
    unawaited(_load());
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (!widget.autoRetryOnTransient) return;
    if (state == AppLifecycleState.resumed) {
      _retry
        ..onForeground()
        ..onNetworkAvailable();
    } else if (state == AppLifecycleState.paused ||
        state == AppLifecycleState.hidden) {
      _retry.onBackground();
    }
  }

  @override
  void didUpdateWidget(covariant ComputerWorkspacePage oldWidget) {
    super.didUpdateWidget(oldWidget);
    if ('${oldWidget.computer['id'] ?? ''}' != _computerId) {
      _visit++;
      _workspace = const {};
      _desktop = const {};
      _selectedBotId = '';
      _check = null;
      _checkMessage = null;
      _checkBusy = _undoBusy = _checkFailed = false;
      _title.clear();
      unawaited(_load());
    }
  }

  @override
  void dispose() {
    if (widget.autoRetryOnTransient) {
      WidgetsBinding.instance.removeObserver(this);
    }
    _retry.dispose();
    _title.dispose();
    super.dispose();
  }

  static List<Map<String, Object?>> _maps(Object? value) => value is List
      ? value
          .whereType<Map>()
          .map((row) => Map<String, Object?>.from(row))
          .toList(growable: false)
      : const [];

  String _reasonLabel(String? code) {
    switch (code) {
      case 'computer_revoked':
        return _t(context, 'Pairing was revoked on the Mac', '配对已在 Mac 上被撤销');
      case 'computer_expired':
        return _t(context, 'The saved pairing is no longer readable', '本机保存的配对已失效');
      case 'computer_offline':
        return _t(context, 'The Mac is not reachable', '连不上这台 Mac');
      case 'computer_permission':
        return _t(context, 'The Mac refused this operation', 'Mac 拒绝了这项操作');
      case 'computer_unsupported':
        return _t(context, 'This Mac Companion is too old for the operation', 'Mac 上的 Companion 版本不支持该操作');
      default:
        return _t(context, 'The operation failed', '操作失败');
    }
  }

  Future<void> _load({bool fromRetry = false}) async {
    final revision = ++_workspaceLoad;
    final id = _computerId;
    bool current() => mounted && revision == _workspaceLoad && id == _computerId;
    setState(() {
      _loading = true;
      _errorCode = null;
      _errorText = null;
    });
    try {
      final value = await _frontend.invokeMapMethod<String, Object?>(
          'getComputerWorkspace', {'id': id});
      if (!current()) return;
      if (value == null || value['id'] != id || id.isEmpty) {
        throw PlatformException(code: 'computer_changed');
      }
      MozeDeviceContactTrace.instance.markWorkspaceRead(
        id,
        MozeDeviceContact.millis(value['readAt']) ?? DateTime.now(),
      );
      setState(() {
        _workspace = value;
        _loading = false;
        final bots = _maps(_workspace['bots']);
        if (bots.isNotEmpty &&
            !bots.any((bot) => '${bot['id']}' == _selectedBotId)) {
          _selectedBotId = '${bots.first['id']}';
        }
        final desktop = _workspace['desktop'];
        if (desktop is Map) {
          _desktop = Map<String, Object?>.from(desktop);
        }
      });
      if (widget.autoRetryOnTransient) {
        _retry.noteResult(_retryKey, MozeConnectionResult.confirmed);
      }
    } on PlatformException catch (error) {
      if (!current() || !mounted) return;
      final message = error.message ??
          _t(context, 'The Mac workspace could not be read.',
              '无法读取 Mac 工作区。');
      setState(() {
        _workspace = const {};
        _desktop = const {};
        _loading = false;
        _errorCode = error.code;
        _errorText = message;
      });
      if (widget.autoRetryOnTransient && !fromRetry) {
        final outcome = _outcomeForFailure(error.code, message);
        if (outcome == MozeConnectionResult.transient) {
          _retry.defer(_retryKey, _retryAttempt);
        } else {
          _retry.noteResult(_retryKey, outcome);
        }
      }
    }
  }

  Future<void> _refresh() async {
    await _load();
  }

  Future<void> _runCheck() async {
    if (_checkBusy || _selectedBotId.isEmpty || !_connected) return;
    final visit = _visit;
    setState(() {
      _checkBusy = true;
      _check = null;
      _checkMessage = null;
      _checkFailed = false;
    });
    try {
      final value = await _frontend.invokeMapMethod<String, Object?>(
        'runComputerCheck',
        {
          'id': _computerId,
          'botId': _selectedBotId,
          'title': _title.text.trim(),
        },
      );
      if (!mounted || visit != _visit) return;
      setState(() {
        _check = value;
        _checkMessage = value?['verified'] == true
            ? _t(
                context,
                'The Mac created the conversation and the phone read it back. It is now visible on the Mac side.',
                'Mac 已创建这个会话，手机已回读确认；它现在会出现在 Mac 的工作区里。')
            : _t(
                context,
                'The Mac answered, but the read-back did not find the new conversation. Refresh before relying on it.',
                'Mac 已返回，但回读时没有找到新会话；请刷新后确认。');
        _title.clear();
      });
      await _load();
    } on PlatformException catch (error) {
      if (!mounted || visit != _visit) return;
      setState(() {
        _checkFailed = true;
        _checkMessage = '${_reasonLabel(error.code)}：${error.message ?? ''}';
      });
    } finally {
      if (mounted && visit == _visit) setState(() => _checkBusy = false);
    }
  }

  Future<void> _undoCheck() async {
    final check = _check;
    if (_undoBusy || check == null) return;
    final visit = _visit;
    setState(() {
      _undoBusy = true;
      _checkMessage = null;
      _checkFailed = false;
    });
    try {
      final value = await _frontend.invokeMapMethod<String, Object?>(
        'undoComputerCheck',
        {
          'id': _computerId,
          'botId': '${check['botId'] ?? ''}',
          'threadId': '${check['threadId'] ?? ''}',
        },
      );
      if (!mounted || visit != _visit) return;
      setState(() {
        _check = null;
        _checkMessage = value?['verifiedGone'] == true
            ? _t(context, 'Deleted and confirmed gone from the Mac workspace.',
                '已删除，并回读确认它从 Mac 工作区消失。')
            : _t(context, 'Delete was sent; refresh the Mac list to confirm.',
                '删除请求已发送；请刷新 Mac 列表确认。');
      });
      await _load();
    } on PlatformException catch (error) {
      if (!mounted || visit != _visit) return;
      setState(() {
        _checkFailed = true;
        _checkMessage = '${_reasonLabel(error.code)}：${error.message ?? ''}';
      });
    } finally {
      if (mounted && visit == _visit) setState(() => _undoBusy = false);
    }
  }

  Future<void> _openDesktop() async {
    if (await openAndroidWindow('remote', {'computer': windowComputer(widget.computer)}) || !mounted) {
      if (mounted) unawaited(_load());
      return;
    }
    await Navigator.of(context).push<void>(MozePageRoute(
      builder: (_) => MozeProtectedRemote(child: RemoteDesktopPage(computer: widget.computer)),
    ));
    if (mounted) unawaited(_load());
  }

  Future<void> _openThread({
    required String botId,
    required String botName,
    required String threadId,
    required String title,
  }) async {
    if (botId.isEmpty || threadId.isEmpty) return;
    if (await openAndroidWindow('mac-thread', {
      'computer': windowComputer(widget.computer), 'botId': botId, 'botName': botName,
      'threadId': threadId, 'title': title,
    }) || !mounted) {
      if (mounted) unawaited(_load());
      return;
    }
    await Navigator.of(context).push<void>(MozePageRoute(
      builder: (_) => RemoteMacThreadPage(
        computer: widget.computer,
        botId: botId,
        botName: botName,
        threadId: threadId,
        title: title,
        renderMarkdown: widget.renderMarkdown,
      ),
    ));
    if (mounted) unawaited(_load());
  }

  Future<void> _checkConnection() async {
    if (_checkBusy) return;
    setState(() => _checkBusy = true);
    try {
      final raw = await _frontend.invokeMapMethod<String, Object?>(
          'checkComputerConnection', {'id': _computerId});
      if (!mounted) return;
      final report = MozeConnectionPreflight.fromBridge(raw);
      await showMozeConnectionPreflight(context, preflight: report);
    } on PlatformException catch (error) {
      if (!mounted) return;
      await showMozeConnectionPreflight(
          context, preflight: MozeConnectionPreflight.fromBridge(null));
      if (mounted && error.message != null) _notice(error.message!);
    } finally {
      if (mounted) setState(() => _checkBusy = false);
    }
  }

  Future<void> _requestDesktopPermissions() async {
    final visit = _visit;
    try {
      final result = await _frontend.invokeMapMethod<String, Object?>(
          'requestComputerDesktopPermissions', {'id': _computerId});
      if (!mounted || visit != _visit) return;
      _notice('${result?['hint'] ?? _t(context, 'Permission prompt sent to the Mac.', '已让 Mac 弹出授权请求。')}');
      await _load();
    } on PlatformException catch (error) {
      if (!mounted || visit != _visit) return;
      _notice(error.message ??
          _t(context, 'The Mac could not show the permission request.',
              '无法让 Mac 弹出授权请求。'));
    }
  }

  void _notice(String text) {
    if (!mounted) return;
    ScaffoldMessenger.maybeOf(context)
        ?.showSnackBar(SnackBar(content: Text(text)));
  }

  Future<void> _copy(String value) async {
    await Clipboard.setData(ClipboardData(text: value));
    if (!mounted) return;
    _notice(_t(context, 'Copied', '已复制'));
  }

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final body = RefreshIndicator(
      onRefresh: _refresh,
      child: SettingsPaneList(
        children: [
          if (_errorText != null) _errorCard(context, scheme),
          if (_loading)
            const Padding(
              padding: EdgeInsets.symmetric(vertical: 18),
              child: LinearProgressIndicator(minHeight: 2),
            ),
          if (_connected) ...[
            _connectionCard(context, scheme),
            const SizedBox(height: 12),
            _workspaceCard(context, scheme),
            const SizedBox(height: 12),
            _desktopCard(context, scheme),
            const SizedBox(height: 12),
            _operationCard(context, scheme),
          ],
          const SizedBox(height: 14),
          Text(
            _t(
                context,
                'The phone keeps its own data. This page reads and acts on the paired Mac directly via Companion.',
                '手机数据仍以手机为主，本页通过 Companion 直接读取并操作已配对的 Mac。'),
            style: Theme.of(context)
                .textTheme
                .bodySmall
                ?.copyWith(color: scheme.onSurfaceVariant),
          ),
          const SizedBox(height: 14),
          MozeDeviceContactStrip(
            contact: MozeDeviceContact.forComputer(
              widget.computer,
              workspace: _workspace.isEmpty ? null : _workspace,
              workspaceFailed: _errorText != null || _errorCode != null,
              trace: MozeDeviceContactTrace.instance,
              now: DateTime.now(),
            ),
            showNote: true,
          ),
        ],
      ),
    );
    if (widget.embedded) return body;
    return Scaffold(
      appBar: AppBar(
        leading: const BackButton(),
        title: Text('$_label · ${_t(context, 'Mac workspace', 'Mac 工作区')}'),
        actions: [
          IconButton(
            tooltip: _t(context, 'Refresh from the Mac', '从 Mac 刷新'),
            onPressed: _loading ? null : () => unawaited(_refresh()),
            icon: const AppIcon(Icons.refresh),
          ),
        ],
      ),
      body: body,
    );
  }

  Widget _errorCard(BuildContext context, ColorScheme scheme) {
    return Card(
      color: scheme.errorContainer,
      child: Padding(
        padding: const EdgeInsets.fromLTRB(16, 14, 12, 12),
        child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Row(children: [
            AppIcon(Icons.error_outline, color: scheme.onErrorContainer),
            const SizedBox(width: 10),
            Expanded(
              child: Text(_reasonLabel(_errorCode),
                  style: Theme.of(context).textTheme.titleMedium?.copyWith(
                      color: scheme.onErrorContainer)),
            ),
          ]),
          const SizedBox(height: 6),
          Text(_errorText ?? '',
              style: TextStyle(color: scheme.onErrorContainer)),
          const SizedBox(height: 6),
          Text(
            _t(
                context,
                'Only reading the Mac workspace failed here. Device online, file access and desktop control are separate capabilities and stay as shown above.',
                '这里仅工作区读取未完成；设备在线、文件可访问、桌面可控分别核实，仍以上方状态为准。'),
            key: const ValueKey('computer-workspace-scope-note'),
            style: Theme.of(context)
                .textTheme
                .bodySmall
                ?.copyWith(color: scheme.onErrorContainer),
          ),
          const SizedBox(height: 8),
          Wrap(spacing: 8, children: [
            FilledButton.tonalIcon(
              onPressed: _loading ? null : () => unawaited(_refresh()),
              icon: const AppIcon(Icons.refresh, size: 18),
              label: Text(_t(context, 'Retry', '重试')),
            ),
            TextButton.icon(
              key: const ValueKey('workspace-check-connection'),
              onPressed: _checkBusy ? null : () => unawaited(_checkConnection()),
              icon: const AppIcon(Icons.network_check, size: 18),
              label: Text(_t(context, 'Check connection', '检查连接')),
            ),
            if (_errorCode == 'computer_revoked' ||
                _errorCode == 'computer_expired')
              TextButton(
                onPressed: () => Navigator.of(context).maybePop(),
                child: Text(_t(context, 'Pair again from Settings', '回设置里重新配对')),
              ),
          ]),
        ]),
      ),
    );
  }

  Widget _connectionCard(BuildContext context, ColorScheme scheme) {
    final version = '${_workspace['version'] ?? ''}'.trim();
    final pid = (_workspace['harness'] as Map?)?['pid'];
    final timestamp = _clock((_workspace['readAt'] as num?)?.toInt() ?? 0);
    final delay = _workspace['latencyMs'];
    final runtime = [
      if (version.isNotEmpty) version,
      if (pid != null && '$pid'.isNotEmpty) '(pid $pid)',
    ].join(' ');
    final sample = [
      if (timestamp.isNotEmpty) timestamp,
      if (delay is num && delay.isFinite && delay >= 0) '$delay ms',
    ].join(' · ');
    return Card(
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
            AppIcon(Icons.check_circle, color: scheme.primary, size: 20),
            const SizedBox(width: 8),
            Expanded(
              child: Text(
                  '${_workspace['serverName'] ?? _label} · ${_t(context, 'Connected via Companion', '已连接 · 经 Companion 读取')}',
                  style: MozeStyle.title(context)),
            ),
          ]),
          const SizedBox(height: 10),
          _infoRow(context, _t(context, 'Mac harness', 'Mac 服务版本'),
              runtime.isEmpty ? '—' : runtime),
          _infoRow(context, _t(context, 'Companion address', 'Companion 地址'),
              '${_workspace['address'] ?? widget.computer['address'] ?? ''}',
              mono: true),
          _infoRow(context, _t(context, 'Read at', '读取时间'),
              sample.isEmpty ? '—' : sample),
        ]),
      ),
    );
  }

  Widget _workspaceCard(BuildContext context, ColorScheme scheme) {
    final bots = _bots;
    final threads = _threads;
    // A missing value in a partial snapshot must not look like a measured 0.
    String count(String key) => '${_workspace[key] ?? '—'}';
    final engines = count('engineCount');
    final ready = count('readyEngines');
    return Card(
      child: Padding(
        padding: const EdgeInsets.fromLTRB(16, 14, 16, 14),
        child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Text(_t(context, 'The Mac workspace, right now', 'Mac 上的真实工作区'),
              style: Theme.of(context).textTheme.titleMedium),
          const SizedBox(height: 10),
          LayoutBuilder(builder: (context, bounds) {
            final scale = MediaQuery.textScalerOf(context).scale(12) / 12;
            final columns = bounds.maxWidth >= 384 * scale
                ? 4
                : bounds.maxWidth >= 192 * scale
                    ? 2
                    : 1;
            final metrics = [
              (count('botCount'), _t(context, 'Bots', '机器人')),
              (count('threadCount'), _t(context, 'Conversations', '会话')),
              (count('unreadCount'), _t(context, 'Unread', '未读')),
              (ready == '—' && engines == '—' ? '—' : '$ready/$engines',
                  _t(context, 'Engines ready', '引擎可用')),
            ];
            return Wrap(
              runSpacing: 10,
              children: [
                for (final (value, label) in metrics)
                  SizedBox(
                    width: bounds.maxWidth / columns,
                    child: _stat(context, value, label),
                  ),
              ],
            );
          }),
          if (!_loading)
            CompanionSendButton(
              key: ValueKey(_computerId),
              id: _computerId,
              label: _label,
            ),
          if (bots.isNotEmpty) ...[
            const Divider(height: 24),
            for (final bot in bots.take(8))
              InkWell(
                customBorder: AppShape.md,
                onTap: '${bot['lastThreadId'] ?? ''}'.isEmpty
                    ? null
                    : () => unawaited(_openThread(
                          botId: '${bot['id'] ?? ''}',
                          botName: '${bot['name'] ?? 'Bot'}',
                          threadId: '${bot['lastThreadId'] ?? ''}',
                          title: '${bot['lastThreadTitle'] ?? bot['name'] ?? ''}',
                        )),
                child: Padding(
                  padding: const EdgeInsets.symmetric(vertical: 6, horizontal: 2),
                  child: Row(children: [
                    AppIcon(Icons.smart_toy_outlined,
                        size: 18, color: scheme.onSurfaceVariant),
                    const SizedBox(width: 8),
                    Expanded(
                      child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text('${bot['name'] ?? 'Bot'}',
                                style: Theme.of(context).textTheme.bodyMedium),
                            if ('${bot['lastThreadTitle'] ?? ''}'.isNotEmpty)
                              Text(
                                '${bot['threadCount']} ${_t(context, 'conversations', '个会话')} · ${bot['lastThreadTitle']}',
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: Theme.of(context)
                                    .textTheme
                                    .bodySmall
                                    ?.copyWith(color: scheme.onSurfaceVariant),
                              ),
                          ]),
                    ),
                    if (bot['busy'] == true)
                      Chip(
                          label: Text(_t(context, 'Working', '运行中')),
                          visualDensity: VisualDensity.compact)
                    else if (bot['unread'] == true)
                      Chip(
                          label: Text(_t(context, 'Unread', '未读')),
                          visualDensity: VisualDensity.compact)
                    else if ('${bot['lastThreadId'] ?? ''}'.isNotEmpty)
                      AppIcon(Icons.chevron_right,
                          size: 18, color: scheme.onSurfaceVariant),
                  ]),
                ),
              ),
          ] else
            Text(_t(context, 'This Mac workspace has no bots yet.',
                '这个 Mac 工作区还没有机器人。')),
          if (threads.isNotEmpty) ...[
            const Divider(height: 22),
            Text(_t(context, 'Recent Mac conversations', 'Mac 最近会话（点击接续）'),
                style: Theme.of(context).textTheme.labelLarge),
            const SizedBox(height: 6),
            for (final thread in threads.take(8))
              InkWell(
                key: ValueKey('mac-thread-${thread['threadId']}'),
                customBorder: AppShape.md,
                onTap: () => unawaited(_openThread(
                  botId: '${thread['botId'] ?? ''}',
                  botName: '${thread['botName'] ?? 'Bot'}',
                  threadId: '${thread['threadId'] ?? ''}',
                  title: '${thread['title'] ?? ''}',
                )),
                child: Padding(
                  padding: const EdgeInsets.symmetric(vertical: 6, horizontal: 2),
                  child: Row(children: [
                    AppIcon(Icons.forum_outlined,
                        size: 17, color: scheme.primary),
                    const SizedBox(width: 8),
                    Expanded(
                      child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text(
                              '${thread['title'] ?? 'New conversation'}',
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: Theme.of(context).textTheme.bodyMedium,
                            ),
                            Text(
                              '${thread['botName'] ?? 'Bot'}',
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: Theme.of(context)
                                  .textTheme
                                  .bodySmall
                                  ?.copyWith(color: scheme.onSurfaceVariant),
                            ),
                          ]),
                    ),
                    if (thread['busy'] == true)
                      Chip(
                          label: Text(_t(context, 'Working', '运行中')),
                          visualDensity: VisualDensity.compact)
                    else if (thread['unread'] == true)
                      Chip(
                          label: Text(_t(context, 'Unread', '未读')),
                          visualDensity: VisualDensity.compact),
                    const SizedBox(width: 4),
                    AppIcon(Icons.chevron_right,
                        size: 18, color: scheme.onSurfaceVariant),
                  ]),
                ),
              ),
          ],
        ]),
      ),
    );
  }

  Widget _operationCard(BuildContext context, ColorScheme scheme) {
    final bots = _bots;
    final check = _check;
    return Card(
      clipBehavior: Clip.antiAlias,
      child: ExpansionTile(
        key: const ValueKey('computer-diagnostics-tile'),
        initiallyExpanded: check != null || _checkMessage != null,
        leading: const AppIcon(Icons.build_circle_outlined, size: 20),
        title: Text(_t(context, 'Diagnostics & write verification', '连接诊断与写入验证'),
            style: Theme.of(context).textTheme.titleSmall),
        subtitle: Text(
          _t(context, 'Optional safe write/undo check on this Mac',
              '可选：新建并撤销一个空会话以验证双向通信'),
          style: Theme.of(context).textTheme.bodySmall,
        ),
        childrenPadding: const EdgeInsets.fromLTRB(16, 0, 16, 14),
        children: [
          Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            if (bots.isEmpty)
              Padding(
                padding: const EdgeInsets.only(top: 6),
                child: Text(_t(context, 'No bot is available to create a conversation under.',
                    '没有可用于新建会话的机器人。')),
              )
            else ...[
              const SizedBox(height: 4),
              Text(_t(context, 'Bot', '机器人'),
                  style: Theme.of(context).textTheme.labelMedium),
              const SizedBox(height: 6),
              Wrap(
                spacing: 8,
                runSpacing: 4,
                children: [
                  for (final bot in bots.take(6))
                    ChoiceChip(
                      label: Text('${bot['name'] ?? 'Bot'}'),
                      selected: _selectedBotId == '${bot['id']}',
                      onSelected: _checkBusy
                          ? null
                          : (_) => setState(
                              () => _selectedBotId = '${bot['id']}'),
                    ),
                ],
              ),
              const SizedBox(height: 10),
              TextField(
                controller: _title,
                enabled: !_checkBusy,
                maxLength: 60,
                decoration: InputDecoration(
                  labelText: _t(context, 'Conversation title (optional)', '会话标题（可选）'),
                  hintText: _t(context, 'Moze phone check · now', 'Moze 手机验收 · 当前时间'),
                  border: const OutlineInputBorder(),
                  counterText: '',
                ),
              ),
              const SizedBox(height: 6),
              FilledButton.icon(
                key: const ValueKey('run-computer-check'),
                onPressed: _checkBusy || !_connected ? null : () => unawaited(_runCheck()),
                icon: _checkBusy
                    ? const SizedBox(
                        width: 16,
                        height: 16,
                        child: CircularProgressIndicator(strokeWidth: 2))
                    : const AppIcon(Icons.play_arrow_rounded, size: 18),
                label: Text(_checkBusy
                    ? _t(context, 'Asking the Mac…', '正在让 Mac 执行…')
                    : _t(context, 'Create the check conversation on the Mac',
                        '在 Mac 新建验收会话')),
              ),
            ],
            if (check != null) ...[
              const SizedBox(height: 12),
              Container(
                width: double.infinity,
                padding: const EdgeInsets.all(12),
                decoration: ShapeDecoration(
                  color: SurfaceLevel.block.colorOf(scheme),
                  shape: AppShape.md,
                ),
                child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                  Row(children: [
                    AppIcon(Icons.check_circle_outline,
                        color: scheme.primary, size: 18),
                    const SizedBox(width: 8),
                    Expanded(
                      child: Text(
                        _t(context, 'The Mac answered: conversation created',
                            'Mac 已返回：会话已创建'),
                        style: Theme.of(context).textTheme.titleSmall,
                      ),
                    ),
                  ]),
                  const SizedBox(height: 6),
                  Text('${check['title'] ?? ''}',
                      style: Theme.of(context).textTheme.bodyMedium),
                  const SizedBox(height: 2),
                  MozeSelectableText('threadId: ${check['threadId'] ?? ''}',
                      style: Theme.of(context)
                          .textTheme
                          .bodySmall
                          ?.copyWith(color: scheme.onSurfaceVariant)),
                  Text(
                    '${_t(context, 'Mac created at', 'Mac 创建时间')} ${_clock((check['createdAt'] as num?)?.toInt() ?? 0)} · '
                    '${check['verified'] == true ? _t(context, 'read back from the Mac', '已从 Mac 回读确认') : _t(context, 'read-back pending', '回读待确认')}',
                    style: Theme.of(context)
                        .textTheme
                        .bodySmall
                        ?.copyWith(color: scheme.onSurfaceVariant),
                  ),
                  const SizedBox(height: 8),
                  Wrap(spacing: 8, children: [
                    OutlinedButton.icon(
                      key: const ValueKey('undo-computer-check'),
                      onPressed: _undoBusy ? null : () => unawaited(_undoCheck()),
                      icon: _undoBusy
                          ? const SizedBox(
                              width: 16,
                              height: 16,
                              child: CircularProgressIndicator(strokeWidth: 2))
                          : const AppIcon(Icons.delete_outline, size: 18),
                      label: Text(_undoBusy
                          ? _t(context, 'Deleting…', '正在删除…')
                          : _t(context, 'Undo: delete this conversation',
                              '撤销：删除这个会话')),
                    ),
                    TextButton(
                      onPressed: () => unawaited(_copy('${check['threadId'] ?? ''}')),
                      child: Text(_t(context, 'Copy ID', '复制会话号')),
                    ),
                  ]),
                ]),
              ),
            ],
            if (_checkMessage != null)
              Padding(
                padding: const EdgeInsets.only(top: 10),
                child: Semantics(
                  liveRegion: true,
                  child: Text(
                    _checkMessage!,
                    key: const ValueKey('computer-check-status'),
                    style: TextStyle(
                        color: _checkFailed
                            ? scheme.error
                            : scheme.onSurfaceVariant),
                  ),
                ),
              ),
          ]),
        ],
      ),
    );
  }

  Widget _desktopCard(BuildContext context, ColorScheme scheme) {
    final desktop = _desktop;
    final available = desktop['available'] == true;
    final running = desktop['running'] == true;
    final screenGranted = desktop['screenRecording'] == true;
    final accessibilityGranted = desktop['accessibility'] == true;
    final width = (desktop['width'] as num?)?.toInt() ?? 0;
    final height = (desktop['height'] as num?)?.toInt() ?? 0;
    return Card(
      child: Padding(
        padding: const EdgeInsets.fromLTRB(16, 14, 16, 14),
        child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Row(children: [
            AppIcon(Icons.desktop_windows_outlined, color: scheme.primary, size: 20),
            const SizedBox(width: 8),
            Expanded(
              child: Text(_t(context, 'This Mac’s desktop — right here in Moze',
                      '这台 Mac 的桌面——就在 Moze 里'),
                  style: Theme.of(context).textTheme.titleMedium),
            ),
          ]),
          const SizedBox(height: 6),
          Text(
            _t(
                context,
                'The Mac app captures its own screen and applies clicks and keys. The picture is shown here, inside Moze; there is no separate remote-control app and no extra download.',
                'Mac 应用自己捕获屏幕并执行点击/按键，画面直接显示在 Moze 里；不需要另装远控 App，也没有额外下载按钮。'),
            style: Theme.of(context).textTheme.bodySmall,
          ),
          const SizedBox(height: 8),
          if (!available)
            Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                AppIcon(Icons.info_outline, size: 18,
                    color: MozeStyle.color(context, MozeTone.attention)),
                const SizedBox(width: MozeStyle.gap),
                Expanded(child: Text(
                  _t(context,
                      'The Mac desktop service is not answering. Open Moze on the Mac and turn on Allow phone control, then refresh.',
                      'Mac 桌面服务没有响应。请在 Mac 上打开 Moze 并开启“允许手机控制”，然后刷新本页。'),
                  style: MozeStyle.metadata(context),
                )),
              ],
            )
          else ...[
            _infoRow(context, _t(context, 'Screen', '屏幕'),
                width > 0 && height > 0 ? '$width × $height' : _t(context, 'unknown', '未知')),
            _infoRow(
                context,
                _t(context, 'Screen Recording', '屏幕录制'),
                screenGranted
                    ? _t(context, 'granted to Moze', '已授予 Moze')
                    : _t(context, 'not granted', '未授予')),
            _infoRow(
                context,
                _t(context, 'Accessibility', '辅助功能'),
                accessibilityGranted
                    ? _t(context, 'granted to Moze', '已授予 Moze')
                    : _t(context, 'not granted', '未授予')),
            if (!screenGranted || !accessibilityGranted) ...[
              const SizedBox(height: 6),
              Text(
                _t(context,
                    'On the Mac: System Settings → Privacy & Security → Screen Recording and Accessibility → turn on Moze. Then quit and reopen Moze once; the permission only takes effect after a restart.',
                    '在 Mac 上：系统设置 → 隐私与安全性 → 屏幕录制 和 辅助功能 → 打开 Moze。然后在 Mac 上退出并重新打开一次 Moze，权限才会生效。'),
                style: Theme.of(context).textTheme.bodySmall?.copyWith(
                    color: scheme.error),
              ),
            ],
            const SizedBox(height: 10),
            Wrap(spacing: 8, runSpacing: 8, children: [
              FilledButton.icon(
                key: const ValueKey('open-mac-desktop'),
                onPressed: running ? () => unawaited(_openDesktop()) : null,
                icon: const AppIcon(Icons.screen_share_outlined, size: 18),
                label: Text(_t(context, 'Open the Mac desktop', '打开 Mac 桌面')),
              ),
              if (!screenGranted || !accessibilityGranted)
                OutlinedButton.icon(
                  onPressed: () => unawaited(_requestDesktopPermissions()),
                  icon: const AppIcon(Icons.privacy_tip_outlined, size: 18),
                  label: Text(_t(context, 'Ask the Mac for permission', '让 Mac 弹授权请求')),
                ),
              TextButton.icon(
                onPressed: () => unawaited(_load()),
                icon: const AppIcon(Icons.refresh, size: 18),
                label: Text(_t(context, 'Refresh', '刷新')),
              ),
            ]),
            if (!running)
              Padding(
                padding: const EdgeInsets.only(top: 8),
                child: Text(
                  _t(context,
                      'The Mac app has not started its desktop service. Reopen Moze on the Mac.',
                      'Mac 应用还没有启动桌面服务。请在 Mac 上重新打开 Moze。'),
                  style: Theme.of(context).textTheme.bodySmall,
                ),
              ),
          ],
        ]),
      ),
    );
  }

  Widget _stat(BuildContext context, String value, String label) =>
      Column(children: [
          Text(value,
              style: Theme.of(context)
                  .textTheme
                  .titleLarge
                  ?.copyWith(fontWeight: FontWeight.w600,
                      fontFeatures: MozeStyle.figures)),
          Text(label,
              textAlign: TextAlign.center,
              style: MozeStyle.metadata(context)),
      ]);

  Widget _infoRow(BuildContext context, String label, String value,
          {bool mono = false}) =>
      Padding(
        padding: const EdgeInsets.symmetric(vertical: 3),
        child: SettingsDetail(label, MonoText(value.isEmpty ? '—' : value, mono: mono)),
      );
}

/// Keeps IDs and addresses selectable and monospaced without pulling the whole
/// selectable-text helper into every row.
class MonoText extends StatelessWidget {
  const MonoText(this.text, {this.mono = false, super.key});

  final String text;
  final bool mono;

  @override
  Widget build(BuildContext context) => MozeSelectableText(
        text,
        style: mono
            ? Theme.of(context).textTheme.bodySmall?.copyWith(
                fontFamily: 'monospace',
                fontFamilyFallback: const ['Menlo', 'Roboto Mono'])
            : Theme.of(context).textTheme.bodyMedium
                ?.copyWith(fontFeatures: MozeStyle.figures),
      );
}

/// Reads and continues a paired Mac conversation right from Android (Handoff),
/// with optional split-screen Mac desktop view so the user can watch the Mac
/// screen while directing the Mac assistant.
class RemoteMacThreadPage extends StatefulWidget {
  const RemoteMacThreadPage({
    required this.computer,
    required this.botId,
    required this.botName,
    required this.threadId,
    required this.title,
    this.renderMarkdown,
    super.key,
  });

  final Map<String, Object?> computer;
  final String botId;
  final String botName;
  final String threadId;
  final String title;
  final Widget Function(String text)? renderMarkdown;

  @override
  State<RemoteMacThreadPage> createState() => _RemoteMacThreadPageState();
}

class _RemoteMacThreadPageState extends State<RemoteMacThreadPage> {
  final TextEditingController _composer = TextEditingController();
  List<Map<String, Object?>> _messages = const [];
  bool _loading = true;
  bool _sending = false;
  bool _splitDesktop = false;
  int _revision = 0;
  int _visit = 0;
  final _drafts = <(String, String, String), TextEditingValue>{};

  (String, String, String) _identity(RemoteMacThreadPage page) =>
      ('${page.computer['id'] ?? ''}', page.botId, page.threadId);

  @override
  void didUpdateWidget(covariant RemoteMacThreadPage oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (_identity(oldWidget) == _identity(widget)) return;
    _visit++;
    _drafts[_identity(oldWidget)] = _composer.value.copyWith(composing: TextRange.empty);
    _composer.value = _drafts.remove(_identity(widget)) ?? TextEditingValue.empty;
    _messages = const [];
    _sending = false;
    _splitDesktop = false;
    unawaited(_load());
  }

  Future<void> _fusionSettings() async {
    final ids = {'id': _computerId, 'botId': widget.botId, 'threadId': widget.threadId};
    try {
      final data = await _frontend.invokeMapMethod<String, Object?>('computerThreadFusion', ids);
      if (!mounted) return;
      await showModalBottomSheet<void>(
        context: context,
        showDragHandle: true,
        isScrollControlled: true,
        sheetAnimationStyle: MozeMotion.sheetStyle(context),
        builder: (ctx) => ElevatedSurfaceTheme(child: SafeArea(
          child: SingleChildScrollView(
            padding: EdgeInsets.only(bottom: MediaQuery.viewInsetsOf(ctx).bottom),
            child: FusionTile(supported: data?['supported'] == true,
          busy: _sending || data?['busy'] == true,
          fusion: Map<String,Object?>.from(data?['fusion'] as Map? ?? {}),
          onSave: (change) async {
            await _frontend.invokeMethod<Object?>('computerThreadFusion', {...ids, 'fusion': change});
          },
          onReload: () async {
            final latest = await _frontend.invokeMapMethod<String, Object?>('computerThreadFusion', ids);
            return Map<String, Object?>.from(latest?['fusion'] as Map? ?? {});
          },
          onSaved: () { if (ctx.mounted) Navigator.pop(ctx); })))));
    } on PlatformException catch (error) {
      if (mounted) ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(error.message ?? error.code)));
    }
  }
  String? _error;

  String get _computerId => '${widget.computer['id'] ?? ''}';

  @override
  void initState() {
    super.initState();
    unawaited(_load());
  }

  @override
  void dispose() {
    _composer.dispose();
    super.dispose();
  }

  Future<void> _load() async {
    final revision = ++_revision;
    final threadId = widget.threadId;
    setState(() {
      _loading = true;
      _error = null;
    });
    try {
      final res = await _frontend.invokeMapMethod<String, Object?>(
        'getComputerThreadMessages',
        {'id': _computerId, 'threadId': widget.threadId, 'limit': 60},
      );
      if (!mounted || revision != _revision) return;
      if (res?['threadId'] != threadId || threadId.isEmpty) {
        throw PlatformException(code: 'computer_changed');
      }
      final rows = res?['messages'];
      setState(() {
        _messages = rows is List
            ? rows
                .whereType<Map>()
                .map((row) => Map<String, Object?>.from(row))
                .toList(growable: false)
            : const [];
        _loading = false;
      });
    } on PlatformException catch (error) {
      if (!mounted || revision != _revision) return;
      setState(() {
        _messages = const [];
        _loading = false;
        _error = error.message ??
            _t(context, 'Could not load Mac conversation.', '无法读取 Mac 会话消息。');
      });
    }
  }

  Future<void> _send() async {
    final visit = _visit;
    final text = _composer.text.trim();
    if (_sending || text.isEmpty) return;
    setState(() => _sending = true);
    try {
      await _frontend.invokeMapMethod<String, Object?>(
        'sendComputerThreadMessage',
        {
          'id': _computerId,
          'botId': widget.botId,
          'threadId': widget.threadId,
          'text': text,
        },
      );
      if (!mounted || visit != _visit) return;
      _composer.clear();
      await _load();
    } on PlatformException catch (error) {
      if (!mounted || visit != _visit) return;
      ScaffoldMessenger.maybeOf(context)?.showSnackBar(SnackBar(
        content: Text(error.message ??
            _t(context, 'Failed to send to Mac.', '向 Mac 发送消息失败。')),
      ));
    } finally {
      if (mounted && visit == _visit) setState(() => _sending = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final heading = widget.title.trim().isNotEmpty
        ? widget.title.trim()
        : widget.botName;
    final viewport = MediaQuery.sizeOf(context);
    final scale = MediaQuery.textScalerOf(context);
    // Four independent actions remain visible. Put the conversation identity
    // on its own line rather than letting them consume its entire title slot.
    final stacked = viewport.height >= 460 &&
        viewport.width - MediaQuery.paddingOf(context).horizontal <
            4 * MozeStyle.touchTarget + kToolbarHeight + scale.scale(174);
    final identity = Text('${widget.botName} · Mac',
        maxLines: 1,
        overflow: TextOverflow.ellipsis,
        style: Theme.of(context).textTheme.labelSmall
            ?.copyWith(color: scheme.onSurfaceVariant));
    final title = Text(heading, maxLines: 1, overflow: TextOverflow.ellipsis,
        style: stacked ? MozeStyle.title(context) : null);
    final barHeight = scale.scale(17) * 1.4 + 8;
    return Scaffold(
      appBar: AppBar(
        title: stacked ? null : Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [title, identity],
        ),
        bottom: stacked
            ? PreferredSize(
                preferredSize: Size.fromHeight(barHeight),
                child: SizedBox(
                  height: barHeight,
                  child: Padding(
                    padding: const EdgeInsets.symmetric(horizontal: MozeStyle.gutter),
                    child: Row(children: [
                      Flexible(child: Semantics(header: true, child: title)),
                      const SizedBox(width: MozeStyle.gap),
                      Expanded(child: identity),
                    ]),
                  ),
                ),
              )
            : null,
        actions: [
          IconButton(tooltip: _t(context, 'Mac fusion mode', 'Mac 融合模式'),
              onPressed: _fusionSettings, icon: const AppIcon(Icons.layers_outlined)),
          IconButton(
            key: const ValueKey('remote-mac-split-desktop'),
            tooltip: _splitDesktop
                ? _t(context, 'Hide Mac screen', '收起 Mac 画面')
                : _t(context, 'Split Mac screen', '分屏看 Mac 画面'),
            onPressed: () => setState(() => _splitDesktop = !_splitDesktop),
            icon: AppIcon(_splitDesktop
                ? Icons.splitscreen
                : Icons.splitscreen_outlined),
          ),
          IconButton(
            tooltip: _t(context, 'Open Mac desktop', '全屏 Mac 桌面'),
            onPressed: () async {
              if (await openAndroidWindow('remote', {'computer': windowComputer(widget.computer)}) || !context.mounted) return;
              await Navigator.of(context).push<void>(MozePageRoute(
                builder: (_) => MozeProtectedRemote(child: RemoteDesktopPage(computer: widget.computer))));
            },
            icon: const AppIcon(Icons.screen_share_outlined),
          ),
          IconButton(
            tooltip: _t(context, 'Refresh', '刷新'),
            onPressed: _loading ? null : () => unawaited(_load()),
            icon: const AppIcon(Icons.refresh),
          ),
        ],
      ),
      body: Column(
        children: [
          if (_splitDesktop) ...[
            Expanded(
              flex: 5,
              child: MozeProtectedRemote(
                child: RemoteDesktopPage(
                  computer: widget.computer,
                  embedded: true,
                ),
              ),
            ),
            const Divider(height: 1),
          ],
          Expanded(
            flex: 6,
            child: Column(
              children: [
                if (_loading) const LinearProgressIndicator(minHeight: 2),
                Expanded(
                  child: _error != null
                      ? ListView(
                          padding: const EdgeInsets.all(12),
                          children: [
                            Card(
                              color: SurfaceLevel.card.colorOf(scheme),
                              child: Padding(
                                padding: const EdgeInsets.all(16),
                                child: Column(
                                  crossAxisAlignment: CrossAxisAlignment.start,
                                  children: [
                                    Semantics(
                                      liveRegion: true,
                                      child: Row(
                                        crossAxisAlignment: CrossAxisAlignment.start,
                                        children: [
                                          AppIcon(Icons.error_outline, size: 18,
                                              color: scheme.error),
                                          const SizedBox(width: MozeStyle.gap),
                                          Expanded(child: Text(_error!,
                                              style: Theme.of(context).textTheme.bodySmall
                                                  ?.copyWith(color: scheme.onSurface))),
                                        ],
                                      ),
                                    ),
                                    const SizedBox(height: 8),
                                    Align(
                                      alignment: AlignmentDirectional.centerEnd,
                                      child: TextButton(
                                        onPressed: () => unawaited(_load()),
                                        child: Text(_t(context, 'Retry', '重试')),
                                      ),
                                    ),
                                  ],
                                ),
                              ),
                            ),
                          ],
                        )
                      : _messages.isEmpty && !_loading
                      ? Center(
                          child: Text(_t(
                              context,
                              'No messages in this Mac thread yet.',
                              '这个 Mac 会话还没有消息。')),
                        )
                      : ListView.builder(
                          padding: const EdgeInsets.fromLTRB(14, 10, 14, 14),
                          itemCount: _messages.length,
                          itemBuilder: (context, index) {
                            final msg = _messages[index];
                            final role = '${msg['role'] ?? 'assistant'}';
                            final isUser = role == 'user';
                            final text = '${msg['text'] ?? ''}'.trim();
                            final display = text.isEmpty
                                ? '[${msg['kind'] ?? role}]'
                                : text;
                            final sender = '${msg['senderName'] ?? ''}'.trim();
                            final who = sender.isNotEmpty
                                ? sender
                                : (isUser
                                    ? _t(context, 'You', '你')
                                    : widget.botName);
                            final at = (msg['at'] as num?)?.toInt() ?? 0;
                            final markdown = widget.renderMarkdown;
                            return Align(
                              alignment: isUser
                                  ? Alignment.centerRight
                                  : Alignment.centerLeft,
                              child: ConstrainedBox(
                                constraints: BoxConstraints(
                                    maxWidth:
                                        MediaQuery.sizeOf(context).width * 0.84),
                                child: Card(
                                  color: isUser
                                      ? scheme.primaryContainer
                                      : scheme.surfaceContainerHigh,
                                  margin:
                                      const EdgeInsets.symmetric(vertical: 4),
                                  child: Padding(
                                    padding: const EdgeInsets.fromLTRB(
                                        12, 8, 12, 10),
                                    child: Column(
                                      crossAxisAlignment:
                                          CrossAxisAlignment.start,
                                      children: [
                                        Wrap(
                                          spacing: 8,
                                          runSpacing: 2,
                                          children: [
                                            Text(
                                              who,
                                              style: Theme.of(context)
                                                  .textTheme
                                                  .labelSmall
                                                  ?.copyWith(
                                                    color: isUser
                                                        ? scheme
                                                            .onPrimaryContainer
                                                        : scheme.primary,
                                                    fontWeight: FontWeight.w600,
                                                  ),
                                            ),
                                            if (at > 0) ...[
                                              Text(
                                                _clock(at),
                                                style: Theme.of(context)
                                                    .textTheme
                                                    .labelSmall
                                                    ?.copyWith(
                                                      color: scheme
                                                          .onSurfaceVariant,
                                                    ),
                                              ),
                                            ],
                                          ],
                                        ),
                                        const SizedBox(height: 4),
                                        if (!isUser && text.isNotEmpty)
                                          _renderMacMessageContent(
                                            context,
                                            messageId: '${msg['id'] ?? index}',
                                            text: display,
                                            markdown: markdown,
                                          )
                                        else
                                          MozeSelectableText(
                                            display,
                                            style: Theme.of(context)
                                                .textTheme
                                                .bodyMedium
                                                ?.copyWith(
                                                  color: isUser
                                                      ? scheme
                                                          .onPrimaryContainer
                                                      : scheme.onSurface,
                                                ),
                                          ),
                                        if (msg['attachments'] is List)
                                          CompanionMessageFiles(
                                            id: _computerId,
                                            label: '${widget.computer['label'] ?? widget.computer['serverName'] ?? 'Mac'}',
                                            threadId: widget.threadId,
                                            message: msg,
                                          ),
                                      ],
                                    ),
                                  ),
                                ),
                              ),
                            );
                          },
                        ),
                ),
                SafeArea(
                  top: false,
                  child: Padding(
                    padding: const EdgeInsets.fromLTRB(12, 6, 12, 10),
                    child: Row(
                      children: [
                        Expanded(
                          child: TextField(
                            key: const ValueKey('remote-mac-composer'),
                            controller: _composer,
                            enabled: !_sending,
                            minLines: 1,
                            maxLines: 4,
                            decoration: InputDecoration(
                              hintText: stacked
                                  ? _t(context, 'Message…', '发消息…')
                                  : _t(context, 'Continue this Mac thread…',
                                      '继续向 Mac 发送消息…'),
                              hintMaxLines: 1,
                              border: AppShape.input,
                              filled: true,
                              constraints: const BoxConstraints(minHeight: MozeStyle.touchTarget),
                              contentPadding: const EdgeInsets.symmetric(
                                  horizontal: MozeStyle.gutter, vertical: MozeStyle.inset),
                              isDense: true,
                            ),
                          ),
                        ),
                        const SizedBox(width: 8),
                        IconButton.filled(
                          key: const ValueKey('remote-mac-send'),
                          tooltip: _sending ? _t(context, 'Sending', '发送中')
                              : _t(context, 'Send to Mac', '发送给 Mac'),
                          style: IconButton.styleFrom(
                              backgroundColor: scheme.primary,
                              foregroundColor: scheme.onPrimary),
                          onPressed: _sending ? null : () => unawaited(_send()),
                          icon: _sending
                              ? const SizedBox(
                                  width: 18,
                                  height: 18,
                                  child: CircularProgressIndicator(
                                      strokeWidth: 2),
                                )
                              : AppIcon(Icons.send_rounded, color: scheme.onPrimary),
                        ),
                      ],
                    ),
                  ),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }

  Widget _renderMacMessageContent(
    BuildContext context, {
    required String messageId,
    required String text,
    required Widget Function(String text)? markdown,
    bool isStreaming = false,
  }) {
    if (!hasRichIuiContent(text)) {
      return markdown != null ? markdown(text) : MozeSelectableText(text);
    }
    final segments = parseIuiMessageBlocks(
      text,
      isStreaming: isStreaming,
      defaultHtmlTitle: _t(context, 'Interactive page', '交互页面'),
    );
    if (segments.length == 1 && segments.first is IuiMarkdownSegment) {
      final md = (segments.first as IuiMarkdownSegment).text;
      return markdown != null ? markdown(md) : MozeSelectableText(md);
    }
    final scope =
        'mac:${widget.computer['id'] ?? ''}|${widget.botId}|${widget.threadId}';
    final parts = <Widget>[];
    for (final seg in segments) {
      switch (seg) {
        case IuiMarkdownSegment(:final text):
          parts.add(
              markdown != null ? markdown(text) : MozeSelectableText(text));
        case IuiSpecSegment(:final slot, :final spec):
          parts.add(FlutterIuiCard(
            key: ValueKey('mac-iui-$messageId-$slot'),
            messageId: messageId,
            cardIndex: slot,
            stateScope: scope,
            root: spec,
            rev: 0,
            onPress: (_, __) async {},
            onPrompt: (prompt) {
              _composer.text = prompt;
              unawaited(_send());
            },
          ));
        case IuiStreamingSegment():
          parts.add(const IuiStreamingPlaceholder());
        case IuiBrokenSegment(:final raw):
          parts.add(IuiBrokenCard(raw: raw));
      }
    }
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      mainAxisSize: MainAxisSize.min,
      children: parts,
    );
  }
}
