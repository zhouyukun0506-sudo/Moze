import 'widgets/moze_usage_summary.dart';
import 'dart:async';

import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';
import 'widgets/moze_product_components.dart';
import 'widgets/moze_settings_layout.dart';

import 'app_icon.dart';
import 'workspace_scope.dart';
import 'app/moze_error_boundary.dart';
import 'productivity_501.dart'
    show mozeBackupCounters, mozeVerifiedInventory, MozeTransferSteps;

const _settings = MethodChannel('com.openmausbot.android/workspace-settings');
const _frontend = MethodChannel('com.openmausbot.android/frontend');

String _t(BuildContext context, String en, String zh) =>
    Localizations.localeOf(context).languageCode == 'zh' ? zh : en;

class WorkspaceAccountPage extends StatefulWidget {
  const WorkspaceAccountPage({
    required this.showPlan,
    required this.onOpenRoute,
    super.key,
  });

  final bool showPlan;
  final ValueChanged<String> onOpenRoute;

  @override
  State<WorkspaceAccountPage> createState() => _WorkspaceAccountPageState();
}

class _WorkspaceAccountPageState extends State<WorkspaceAccountPage> {
  Map<String, Object?>? _account;
  Map<String, Object?>? _usage;
  String? _error;
  bool _working = false;
  Timer? _poll;

  @override
  void initState() {
    super.initState();
    unawaited(_load());
    if (widget.showPlan) unawaited(_loadUsage());
  }

  @override
  void dispose() {
    _poll?.cancel();
    super.dispose();
  }

  Future<void> _loadUsage() async {
    try {
      final usage = await _settings.invokeMapMethod<String, Object?>('usage');
      if (mounted) setState(() => _usage = usage);
    } on PlatformException {
      // Account and billing are still usable while the local ledger is offline.
    }
  }

  Future<void> _load([String action = 'account']) async {
    if (_working) return;
    _working = true;
    _poll?.cancel();
    try {
      final account = await _settings.invokeMapMethod<String, Object?>(action);
      if (!mounted) return;
      setState(() {
        _account = account;
        _error = null;
      });
      if (account?['connecting'] == true && !widget.showPlan) {
        _poll = Timer(const Duration(seconds: 5), () => _load('checkSignIn'));
      }
    } on PlatformException catch (error) {
      if (mounted) {
        setState(() => _error = error.message ??
            _t(context, 'Could not load account details.', '无法加载账号信息。'));
      }
    } finally {
      _working = false;
      if (mounted) setState(() {});
    }
  }

  Future<void> _open(String action, [Map<String, Object?>? args]) async {
    try {
      await _settings.invokeMethod<void>(action, args);
    } on PlatformException {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(
        content: Text(_t(context, 'Could not open this page.', '无法打开此页面。')),
      ));
    }
  }

  Future<void> _signOut(bool connecting) async {
    final label = connecting
        ? _t(context, 'Cancel sign-in', '取消登录')
        : _t(context, 'Sign out', '退出登录');
    if (await _confirm(
            context,
            label,
            connecting
                ? _t(context, 'End this sign-in request?', '要结束这次登录请求吗？')
                : _t(context, 'Sign out of this device?', '要退出此设备上的账号吗？')) &&
        mounted) {
      await _load('signOut');
    }
  }

  @override
  Widget build(BuildContext context) {
    final account = _account;
    final signedIn = account?['signedIn'] == true;
    final connecting = account?['connecting'] == true;
    final localPlan = _t(context, 'Local workspace', '本地工作区');
    final plan = account?['plan'] as String? ?? localPlan;
    final status = signedIn
        ? (account?['email'] as String? ?? _t(context, 'Signed in', '已登录'))
        : connecting
            ? _t(context, 'Waiting for sign-in', '等待登录验证')
            : account?['needsAttention'] == true
                ? _t(context, 'Sign in again', '需要重新登录')
                : account?['unavailable'] == true
                    ? _t(context, 'Cloud unavailable', '云端不可用')
                    : _t(context, 'Signed out', '未登录');
    final title = widget.showPlan
        ? _t(context, 'Plan and billing', '方案与账单')
        : _t(context, 'Account', '我的账号');
    return Scaffold(
      appBar: AppBar(title: Text(title), actions: [
        IconButton(
          tooltip: _t(context, 'Refresh', '刷新'),
          onPressed: () {
            unawaited(_load());
            if (widget.showPlan) unawaited(_loadUsage());
          },
          icon: const AppIcon(Icons.refresh),
        ),
      ]),
      body: SettingsPaneList(
        children: [
          if (account == null && _error == null)
            const LinearProgressIndicator(),
          if (_error != null) _problem(context, _error!),
          if (account != null)
            Card(
                child: ListTile(
              leading: AppIcon(widget.showPlan
                  ? Icons.credit_card_outlined
                  : Icons.person_outline),
              title: Text(widget.showPlan ? plan : status),
              subtitle: Text(widget.showPlan ? status : plan),
            )),
          if (widget.showPlan) ...[
            if (_usage case final usage?)
              Card(child:Padding(padding:const EdgeInsets.all(16),child:MozeUsageSummary(
                title:_t(context,'Usage in the last 7 days','近 7 天用量'),reading:UsageReading.plan(usage)))),
            Card(
                child: Column(children: [
              if (signedIn) ...[
                _row(_t(context, 'Open billing portal', '打开账单中心'),
                    onTap: () => _open('openBilling')),
                _row(_t(context, 'Usage and budget', '用量与预算'),
                    onTap: () => widget.onOpenRoute('usage-settings')),
              ] else
                _row(_t(context, 'Sign in to manage billing', '登录以管理账单'),
                    onTap: () => widget.onOpenRoute('account')),
            ])),
          ] else ...[
            if (signedIn)
              Card(
                  child: Column(children: [
                if (account?['deviceId'] case final String device)
                  _row(_t(context, 'Device', '设备'), value: device),
                _row(_t(context, 'Plan and billing', '方案与账单'),
                    onTap: () => widget.onOpenRoute('plan')),
                _row(_t(context, 'Open billing portal', '打开账单中心'),
                    onTap: () => _open('openBilling')),
                _row(_t(context, 'Sign out', '退出登录'),
                    onTap: () => _signOut(false)),
              ]))
            else if (connecting)
              Card(
                  child: Column(children: [
                if (account?['code'] case final String code)
                  _row(_t(context, 'Verification code', '验证码'), value: code),
                if (account?['expires'] case final int expiry when expiry > 0)
                  _row(_t(context, 'Expires', '有效期至'),
                      value: MaterialLocalizations.of(context).formatShortDate(
                        DateTime.fromMillisecondsSinceEpoch(expiry),
                      )),
                if (account?['verificationUrl'] case final String url)
                  _row(_t(context, 'Open verification page', '打开验证页面'),
                      onTap: () => _open('openSignIn', {'url': url})),
                _row(_t(context, 'Check sign-in', '检查登录状态'),
                    onTap: () => _load('checkSignIn')),
                _row(_t(context, 'Cancel sign-in', '取消登录'),
                    onTap: () => _signOut(true)),
              ]))
            else if (account != null)
              Card(
                  child: _row(_t(context, 'Sign in', '登录'),
                      onTap: () => _load('signIn'))),
            Card(
                child: _row(_t(context, 'Organisation', '组织成员资格'),
                    onTap: () => Navigator.of(context).push<void>(
                        MozePageRoute(
                            builder: (_) => const OrganisationPage())))),
          ],
        ],
      ),
    );
  }
}

class WorkspaceTransferPage extends StatefulWidget {
  const WorkspaceTransferPage({super.key});

  @override
  State<WorkspaceTransferPage> createState() => _WorkspaceTransferPageState();
}

class _WorkspaceTransferPageState extends State<WorkspaceTransferPage> {
  Map<String, Object?>? _backup;
  Map<String, Object?>? _export;
  Map<String, Object?>? _preview;
  Map<String, Object?>? _progress;
  Timer? _progressTimer;
  Timer? _previewExpiry;
  String? _error;
  bool _importOnly = false;
  bool _busy = false;
  bool _restarting = false;
  WorkspaceTicket? _scope;
  int _request = 0;
  bool _checking = true;
  bool _polling = false;

  @override
  void initState() {
    super.initState();
    unawaited(_load());
  }

  @override
  void dispose() {
    _request++;
    _previewExpiry?.cancel();
    _progressTimer?.cancel();
    super.dispose();
  }

  void _forgetBackup() {
    _previewExpiry?.cancel();
    _backup = null;
    _export = null;
    _preview = null;
    _progress = null;
    _restarting = false;
  }

  Future<bool> _current(WorkspaceTicket ticket) async {
    if (!mounted || !identical(ticket, _scope)) return false;
    final current = await ticket.verify();
    if (!mounted || !identical(ticket, _scope)) return false;
    if (!current) {
      setState(() {
        _forgetBackup();
        _scope = null;
      });
    }
    return current;
  }

  Future<void> _load() async {
    if (_busy) return;
    final revision = ++_request;
    setState(() {
      _checking = true;
      _error = null;
      _importOnly = false;
    });
    try {
      final target = await WorkspaceScope.capture();
      if (!mounted || revision != _request) return;
      final previous = _scope;
      if (target == null ||
          !target.isLocal ||
          previous?.isCurrent != true ||
          previous?.nativeEpoch != target.nativeEpoch) {
        _forgetBackup();
      }
      _scope = target;
      if (target == null || !target.isLocal || !target.isCurrent) return;
      final status = await _settings.invokeMapMethod<String, Object?>('backup');
      if (revision != _request || !await _current(target)) return;
      if (status == null) throw MissingPluginException();
      _backup = status;
      _restarting = false;
    } on PlatformException {
      if (mounted && revision == _request) {
        _forgetBackup();
        _error = _t(
            context,
            'Could not read the local backup. Refresh to retry.',
            '无法读取本机备份，请刷新重试。');
      }
    } on MissingPluginException {
      if (mounted && revision == _request) {
        _forgetBackup();
        _importOnly = true;
      }
    } finally {
      if (mounted && revision == _request) setState(() => _checking = false);
    }
  }

  Future<void> _pollProgress(WorkspaceTicket target, int revision) async {
    if (_polling || !mounted || !_busy || revision != _request) return;
    _polling = true;
    try {
      final progress =
          await _settings.invokeMapMethod<String, Object?>('progress');
      if (!mounted ||
          !_busy ||
          revision != _request ||
          !target.isCurrent ||
          !identical(target, _scope)) {
        return;
      }
      setState(() => _progress = progress);
    } on PlatformException {
      // Progress is optional; only the final result confirms success.
    } on MissingPluginException {
      _progressTimer?.cancel();
    } finally {
      _polling = false;
    }
  }

  Future<void> _run(Future<void> Function(WorkspaceTicket) operation,
      {bool progress = false, WorkspaceTicket? expected}) async {
    final target = _scope;
    if (_busy ||
        _checking ||
        target == null ||
        !target.isLocal ||
        (expected != null && !identical(target, expected))) {
      return;
    }
    final revision = ++_request;
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      if (!await _current(target)) return;
      if (progress) {
        _progressTimer = Timer.periodic(const Duration(milliseconds: 300),
            (_) => unawaited(_pollProgress(target, revision)));
      }
      await operation(target);
    } on PlatformException {
      if (await _current(target)) {
        setState(() => _error = _t(
            context,
            'Operation interrupted. Check the local files before retrying.',
            '操作中断，请核对本机文件后再重试。'));
      }
    } on MissingPluginException {
      if (mounted) {
        setState(() => _error = _t(context,
            'This action is unavailable on this device.', '此设备暂不支持该操作。'));
      }
    } finally {
      _progressTimer?.cancel();
      if (mounted && revision == _request) {
        setState(() {
          _busy = false;
          _progress = null;
        });
      }
    }
  }

  Future<String?> _password(bool restoring) => showDialog<String>(
        context: context,
        builder: (context) {
          var password = '', confirmation = '';
          return StatefulBuilder(
              builder: (context, update) => AlertDialog(
                    scrollable: true,
                    title: Text(restoring
                        ? _t(context, 'Check backup', '检查备份')
                        : _t(context, 'Export backup', '导出备份')),
                    content: Column(mainAxisSize: MainAxisSize.min, children: [
                      MozeTransferSteps(
                          step: 1,
                          steps: restoring ? 3 : 2,
                          label: restoring
                              ? _t(context, 'Unlock archive', '解锁迁移包')
                              : _t(context, 'Set password', '设置密码')),
                      const SizedBox(height: MozeStyle.gutter),
                      TextField(
                        enableIMEPersonalizedLearning: false,
                        obscureText: true,
                        autocorrect: false,
                        enableSuggestions: false,
                        decoration: InputDecoration(
                          labelText: _t(context, 'Backup password', '备份密码'),
                          helperMaxLines: 3,
                          helperText: _t(
                              context, 'At least 12 characters', '至少 12 个字符'),
                        ),
                        onChanged: (value) => update(() => password = value),
                      ),
                      if (!restoring) ...[
                        const SizedBox(height: 12),
                        TextField(
                          obscureText: true,
                          autocorrect: false,
                          enableSuggestions: false,
                          enableIMEPersonalizedLearning: false,
                          decoration: InputDecoration(
                              labelText:
                                  _t(context, 'Repeat password', '再次输入密码'),
                              errorMaxLines: 2,
                              errorText: confirmation.isNotEmpty &&
                                      confirmation != password
                                  ? _t(context, 'Passwords differ', '两次密码不同')
                                  : null),
                          onChanged: (value) =>
                              update(() => confirmation = value),
                        ),
                      ],
                    ]),
                    actions: [
                      TextButton(
                          onPressed: () => Navigator.pop(context),
                          child: Text(_t(context, 'Cancel', '取消'))),
                      FilledButton(
                        onPressed: password.characters.length < 12 ||
                                (!restoring && confirmation != password)
                            ? null
                            : () => Navigator.pop(context, password),
                        child: Text(restoring
                            ? _t(context, 'Preview', '预览')
                            : _t(context, 'Export', '导出')),
                      ),
                    ],
                  ));
        },
      );

  Future<void> _exportArchive() async {
    final expected = _scope;
    if (expected == null) return;
    final password = await _password(false);
    if (password == null || !mounted) return;
    await _run((target) async {
      final result = await _settings.invokeMapMethod<String, Object?>(
          'exportBackup',
          {'password': password, 'workspaceEpoch': target.nativeEpoch});
      if (!await _current(target)) return;
      if (result == null ||
          result['bytes'] is! int ||
          (result['bytes'] as int) <= 0 ||
          result['name'] is! String ||
          (result['name'] as String).trim().isEmpty) {
        throw PlatformException(code: 'export_unconfirmed');
      }
      setState(() => _export = result);
    }, expected: expected, progress: true);
  }

  Future<void> _checkArchive() => _run((target) async {
        _previewExpiry?.cancel();
        setState(() => _preview = null);
        final picked = await _settings.invokeMethod<bool>('pickBackup');
        if (!await _current(target) || picked != true) return;
        final password = await _password(true);
        if (password == null || !await _current(target)) return;
        final preview = await _settings.invokeMapMethod<String, Object?>(
            'previewBackup',
            {'password': password, 'workspaceEpoch': target.nativeEpoch});
        if (!await _current(target)) return;
        if (!mozeVerifiedInventory(preview)) {
          throw PlatformException(code: 'preview_unconfirmed');
        }
        setState(() => _preview = preview);
        _previewExpiry = Timer(const Duration(minutes: 5), () {
          if (mounted && identical(_preview, preview)) {
            setState(() {
              _preview = null;
              _error = _t(context, 'Review expired. Check the archive again.',
                  '核验已过期，请重新选择迁移包。');
            });
          }
        });
      }, progress: true);

  Future<void> _restore() async {
    final expected = _scope;
    final checked = _preview;
    if (expected == null ||
        checked == null ||
        !mozeVerifiedInventory(checked)) {
      return;
    }
    final approved = await _confirm(
        context,
        _t(context, 'Restore backup', '恢复备份'),
        _t(
            context,
            "This replaces the local workspace with ${checked['bots']} bots and ${checked['messages']} messages. Moze keeps a safety copy. You may need to sign in again.",
            "迁移包有 ${checked['bots']} 个助手、${checked['messages']} 条消息。恢复将替换本机工作区并保留安全副本。服务商可能需要重新登录。"),
        restoreStep: true);
    if (!approved || !mounted) return;
    await _run((target) async {
      if (!identical(checked, _preview)) return;
      _previewExpiry?.cancel();
      setState(() => _preview = null);
      final result =
          await _settings.invokeMapMethod<String, Object?>('restoreBackup', {
        'confirmed': true,
        'previewNonce': checked['previewNonce'],
        'workspaceEpoch': target.nativeEpoch
      });
      if (!await _current(target)) return;
      if (result == null || result['verified'] != true) {
        throw PlatformException(code: 'restore_unconfirmed');
      }
      setState(() {
        _preview = null;
        _backup = {
          ...?_backup,
          'pending': true,
          'safetyCopy': result['safetyCopy']
        };
        _restarting = result['restarting'] == true;
      });
    }, expected: expected, progress: true);
  }

  Future<void> _importFiles() => _run((target) async {
        final result = await _frontend
            .invokeMapMethod<String, Object?>('importWorkspaceFiles');
        if (!await _current(target)) return;
        if (result == null) return; // picker dismissed
        int count(String key) {
          final value = result[key] ?? 0;
          if (value is! int || value < 0) {
            throw PlatformException(code: 'import_unconfirmed');
          }
          return value;
        }

        final saved = count('count');
        final failures = count('failedCount');
        final duplicates = count('duplicateCount');
        if (saved + failures + duplicates == 0) return;
        if (!mounted) return;
        final summary = [
          _t(context, 'Saved $saved', '已保存 $saved'),
          if (duplicates > 0)
            _t(context, 'Skipped duplicates: $duplicates', '跳过重复 $duplicates'),
          if (failures > 0) _t(context, 'Failed: $failures', '失败 $failures'),
        ].join(' · ');
        ScaffoldMessenger.of(context)
            .showSnackBar(SnackBar(content: Text(summary)));
      });

  @override
  Widget build(BuildContext context) {
    final target = _scope;
    if (_checking || target == null || !target.isLocal || !target.isCurrent) {
      final remote = target != null && !target.isLocal && target.isCurrent;
      return Scaffold(
        appBar: settingsPageBar(context,
            title: _t(context, 'Import and export', '导入与导出')),
        body: SafeArea(
            child: Center(
                child: SingleChildScrollView(
          padding: const EdgeInsets.all(24),
          child: _checking
              ? const CircularProgressIndicator()
              : Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Text(
                        remote
                            ? target.label
                            : _t(context, 'Workspace unavailable', '工作区暂不可用'),
                        style: Theme.of(context).textTheme.titleLarge),
                    const SizedBox(height: 8),
                    Text(
                        remote
                            ? _t(
                                context,
                                'Import and backup apply to this device only. Select This device in the workspace menu, or use Files on the paired Mac.',
                                '导入和备份仅适用于本机。请在工作区菜单选择本机，或在已配对的 Mac 上管理文件。')
                            : _t(
                                context,
                                'Verify the selected device before importing or restoring files.',
                                '导入或恢复文件前，请核实当前设备。'),
                        textAlign: TextAlign.center),
                    const SizedBox(height: 12),
                    TextButton(
                        onPressed: _busy ? null : _load,
                        child: Text(_t(context, 'Refresh', '刷新'))),
                  ],
                ),
        ))),
      );
    }
    final transfer = _backup;
    final preview = _preview;
    final progress = _progress;
    final total = progress?['total'] as num? ?? 0;
    final pending = transfer?['pending'] == true;
    final disabled =
        _busy || transfer == null || transfer['busy'] == true || pending;
    final phase = switch (progress?['phase']) {
      'upload' => _t(context, 'Uploading backup', '正在上传备份'),
      'download' => _t(context, 'Downloading backup', '正在下载备份'),
      'preview' => _t(context, 'Checking backup', '正在检查备份'),
      'restore' => _t(context, 'Restoring workspace', '正在恢复工作区'),
      'export' => _t(context, 'Creating backup', '正在生成备份'),
      _ => null,
    };
    return Scaffold(
      appBar: AppBar(
          title: Text(_t(context, 'Import and export', '导入与导出')),
          actions: [
            IconButton(
                tooltip: _t(context, 'Refresh', '刷新'),
                onPressed: _busy ? null : _load,
                icon: const AppIcon(Icons.refresh)),
          ]),
      body: SettingsPaneList(
        children: [
          if (_error != null) _problem(context, _error!),
          if (_importOnly)
            Padding(
              padding: const EdgeInsets.fromLTRB(
                  MozeStyle.inset, MozeStyle.gap, MozeStyle.inset, MozeStyle.inset),
              child: Row(children: [
                AppIcon(Icons.info_outline,
                    size: 18, color: Theme.of(context).colorScheme.onSurfaceVariant),
                const SizedBox(width: MozeStyle.gap),
                Expanded(
                  child: Text(_t(context, 'This device supports file import only.',
                      '此设备仅支持导入文件。'), style: MozeStyle.metadata(context)),
                ),
              ]),
            ),
          Card(
              child: ListTile(
            leading: const AppIcon(Icons.file_download_outlined),
            title: Text(_t(context, 'Import files', '导入文件')),
            subtitle: Text([
              _t(context, 'This device', '本机工作区'),
              if (transfer?['workspace'] != null) '${transfer?['workspace']}'
            ].join(' · ')),
            onTap: _busy || pending || transfer?['busy'] == true
                ? null
                : _importFiles,
          )),
          if (transfer != null)
            Card(
                child: Column(children: [
              _row(_t(context, 'Workspace backup', '工作区备份'),
                  value: pending
                      ? _t(context, 'Waiting for restart', '等待重启')
                      : _t(context, 'Encrypted', '加密迁移包')),
              Padding(
                  padding: const EdgeInsets.fromLTRB(16, 0, 16, 12),
                  child: Text(
                      _t(
                          context,
                          'Includes workspace settings, bots, conversations and files. Saved sign-ins stay on this device. Keep the password and archive separate.',
                          '包含工作区配置、助手、对话和文件。登录凭据留在本机。请分开保管密码与迁移包。'),
                      style: MozeStyle.metadata(context))),
              MozeStyle.divider(context, indent: MozeStyle.inset),
              _row(_t(context, 'Export backup', '导出备份'),
                  onTap: disabled ? null : _exportArchive),
              _row(_t(context, 'Restore backup', '恢复备份'),
                  onTap: disabled ? null : _checkArchive),
              if (_export case final Map<String, Object?> archive) ...[
                Padding(
                    padding: const EdgeInsets.symmetric(
                        horizontal: MozeStyle.gutter),
                    child: MozeTransferSteps(
                        step: 2,
                        steps: 2,
                        label: _t(context, 'Archive ready', '迁移包已生成'))),
                _row(_t(context, 'Share backup', '分享备份'),
                    value: '${archive['name']}',
                    onTap: _busy
                        ? null
                        : () => _run((_) =>
                            _settings.invokeMethod<void>('shareBackup'))),
              ],
            ])),
          if (_busy)
            Padding(
              padding: const EdgeInsets.symmetric(vertical: 10),
              child: Column(children: [
                if (phase != null) Text(phase),
                LinearProgressIndicator(
                  minHeight: 4,
                  borderRadius: const BorderRadius.all(Radius.circular(2)),
                  value: total > 0
                      ? ((progress?['done'] as num? ?? 0) / total)
                          .clamp(0, 1)
                          .toDouble()
                      : null,
                ),
              ]),
            ),
          if (preview != null)
            Card(
                child: Column(children: [
              _row(_t(context, 'Backup preview', '备份预览')),
              Padding(
                  padding:
                      const EdgeInsets.symmetric(horizontal: MozeStyle.gutter),
                  child: MozeTransferSteps(
                      step: 2,
                      label:
                          _t(context, 'Review verified contents', '核对已验证的内容'))),
              for (final key in mozeBackupCounters)
                _row(
                    switch (key) {
                      'bots' => _t(context, 'Bots', '机器人'),
                      'threads' => _t(context, 'Conversations', '会话'),
                      'groups' => _t(context, 'Groups', '群组'),
                      'directories' => _t(context, 'Folders', '目录'),
                      'bytes' => _t(context, 'Bytes', '字节数'),
                      'messages' => _t(context, 'Messages', '消息'),
                      'files' => _t(context, 'Files', '文件'),
                      'tasks' => _t(context, 'Tasks', '任务'),
                      _ => key,
                    },
                    value: '${preview[key]}'),
              _row(_t(context, 'Restore this backup', '恢复此备份'),
                  onTap: disabled ? null : _restore),
            ])),
          if (pending)
            Card(
                child: Column(children: [
              if (transfer?['safetyCopy'] case final String path)
                _row(_t(context, 'Safety copy', '安全副本'),
                    value: path,
                    onTap: () => Clipboard.setData(ClipboardData(text: path))),
              _row(
                  _restarting
                      ? _t(context, 'Restarting', '正在重启')
                      : _t(context, 'Restart to apply restore', '重启并应用恢复'),
                  onTap: _busy || _restarting
                      ? null
                      : () => _run((target) async {
                            await _settings.invokeMethod<void>('restart');
                            if (await _current(target)) {
                              setState(() => _restarting = true);
                            }
                          })),
            ])),
          Card(
              child: Column(children: [
            _row(_t(context, 'Export diagnostics', '导出诊断'),
                onTap: _busy
                    ? null
                    : () => _run((_) =>
                        _settings.invokeMethod<void>('exportDiagnostics'))),
            _row(_t(context, 'Move from another computer', '从另一台电脑迁移'),
                onTap: _busy
                    ? null
                    : () => Navigator.of(context).push<void>(MozePageRoute(
                        builder: (_) => const WorkspaceMigrationPage()))),
          ])),
        ],
      ),
    );
  }
}

Widget _row(String label, {String? value, VoidCallback? onTap}) =>
    MozeSettingRow(title: label, subtitle: value, onTap: onTap);

Widget _problem(BuildContext context, String message) => Padding(
      padding: const EdgeInsets.all(12),
      child: Text(message,
          style: TextStyle(color: Theme.of(context).colorScheme.error)),
    );

Future<bool> _confirm(BuildContext context, String title, String message,
        {bool restoreStep = false}) async =>
    await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        scrollable: true,
        title: Text(title),
        content: restoreStep
            ? Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                    MozeTransferSteps(
                        step: 3,
                        label: _t(context, 'Confirm replacement', '核对替换范围')),
                    const SizedBox(height: MozeStyle.inset),
                    Text(message),
                  ])
            : Text(message),
        actions: [
          TextButton(
              onPressed: () => Navigator.pop(context, false),
              child: Text(_t(context, 'Cancel', '取消'))),
          FilledButton(
              onPressed: () => Navigator.pop(context, true),
              child: Text(_t(context, 'Confirm', '确认'))),
        ],
      ),
    ) ??
    false;

/// Account -> Organisation. This build has no organisation API, so the page
/// states what this place knows instead of opening the older native page.
class OrganisationPage extends StatefulWidget {
  const OrganisationPage({super.key});

  @override
  State<OrganisationPage> createState() => _OrganisationPageState();
}

class _OrganisationPageState extends State<OrganisationPage> {
  bool _loading = true;
  Map<String, Object?> _account = const {};
  String? _error;

  @override
  void initState() {
    super.initState();
    unawaited(_load());
  }

  Future<void> _load() async {
    setState(() {
      _loading = true;
      _error = null;
    });
    try {
      final account =
          await _settings.invokeMapMethod<String, Object?>('account');
      if (!mounted) return;
      setState(() {
        _account = account ?? const {};
        _loading = false;
      });
    } on PlatformException catch (error) {
      if (!mounted) return;
      setState(() {
        _error = error.message ??
            _t(context, 'The account could not be read.', '无法读取账号信息。');
        _loading = false;
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final signedIn = _account['signedIn'] == true;
    final email = '${_account['email'] ?? ''}';
    return Scaffold(
      appBar: settingsPageBar(
        context,
        leading: const BackButton(),
        title: _t(context, 'Organisation', '组织'),
        actions: [
          IconButton(
            tooltip: _t(context, 'Refresh', '刷新'),
            onPressed: _loading ? null : _load,
            icon: const AppIcon(Icons.refresh),
          ),
        ],
      ),
      body: SettingsPaneList(
        children: [
          if (_loading) const LinearProgressIndicator(minHeight: 2),
          if (_error != null)
            Padding(
              padding: const EdgeInsets.only(bottom: 10),
              child: Text(_error!, style: TextStyle(color: scheme.error)),
            ),
          Card(
            child: ListTile(
              leading: AppIcon(signedIn
                  ? Icons.verified_user_outlined
                  : Icons.person_outline),
              title: Text(signedIn
                  ? (email.isEmpty ? _t(context, 'Signed in', '已登录') : email)
                  : _t(context, 'Not signed in', '未登录')),
              subtitle: Text(signedIn
                  ? _t(
                      context,
                      'This place can belong to an organisation with managed engines, policies and shared libraries.',
                      '这个工作区可以属于某个组织，由组织管理引擎、策略与共享库。')
                  : _t(
                      context,
                      'Sign in to MausBot Cloud to see whether an organisation applies.',
                      '登录 MausBot Cloud 后可查看是否有组织适用。')),
            ),
          ),
          const SizedBox(height: 10),
          Card(
            child: Padding(
              padding: const EdgeInsets.all(16),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(_t(context, 'Membership and policies', '成员与策略'),
                      style: Theme.of(context).textTheme.titleSmall),
                  const SizedBox(height: 6),
                  Text(
                      _t(
                          context,
                          'This server answers /api/org-library with organisation: null, so there is no membership or role list to show here. Enrolling and managing an organisation is the desktop app bridge (window.ogb.organisation), which the Android app does not expose, and there is no server route for it.',
                          '这个服务端的 /api/org-library 返回 organisation: null，因此这里没有成员或角色列表可显示。组织入会与管理由桌面端的桥接（window.ogb.organisation）提供，Android 应用没有暴露它，服务端也没有对应路由。'),
                      style: Theme.of(context).textTheme.bodySmall),
                  const SizedBox(height: 10),
                  Align(
                    alignment: Alignment.centerRight,
                    child: TextButton.icon(
                      onPressed: () {
                        unawaited(Clipboard.setData(const ClipboardData(
                            text: 'https://cloud.openmausbot.com/cloud')));
                        ScaffoldMessenger.maybeOf(context)?.showSnackBar(
                            SnackBar(
                                content: Text(_t(context, 'Console link copied',
                                    '已复制管理后台链接')),
                                duration: const Duration(seconds: 2)));
                      },
                      icon: const AppIcon(Icons.content_copy, size: 16),
                      label: Text(
                          _t(context, 'Copy admin console link', '复制管理后台链接')),
                    ),
                  ),
                ],
              ),
            ),
          ),
        ],
      ),
    );
  }
}

/// Import and export -> Move from another computer. The cross-computer move is
/// a desktop-app bridge in this build; say so and point at the backup route
/// that does work on Android.
class WorkspaceMigrationPage extends StatelessWidget {
  const WorkspaceMigrationPage({super.key});

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: settingsPageBar(
        context,
        leading: const BackButton(),
        title: _t(context, 'Move a workspace', '迁移工作区'),
      ),
      body: SettingsPaneList(
        children: [
          Card(
            child: Padding(
              padding: const EdgeInsets.all(16),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(_t(context, 'Not available in this build', '这个版本暂不可用'),
                      style: Theme.of(context).textTheme.titleSmall),
                  const SizedBox(height: 6),
                  Text(
                      _t(
                          context,
                          'Moving a whole workspace in from another computer needs the desktop app bridge (window.ogb.workspaceTransfer). This Android build has no such bridge and the server exposes no route for it.',
                          '从另一台电脑整体迁移工作区需要桌面端的桥接（window.ogb.workspaceTransfer）。这个 Android 版本没有该桥接，服务端也没有对应路由。'),
                      style: Theme.of(context).textTheme.bodySmall),
                  const SizedBox(height: 10),
                  Text(
                      _t(
                          context,
                          'What works here: export a workspace backup and restore it on the other machine, or import files from the file picker.',
                          '可用的方式：导出工作区备份并在另一台机器上恢复，或从文件选择器导入文件。'),
                      style: Theme.of(context).textTheme.bodySmall),
                ],
              ),
            ),
          ),
        ],
      ),
    );
  }
}
