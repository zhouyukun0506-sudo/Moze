import 'dart:async';
import 'package:material_ui/material_ui.dart';
import 'widgets/moze_product_components.dart';
import 'app_icon.dart';
import 'widgets/moze_settings_layout.dart';
import 'package:flutter/services.dart';
import 'interactive_terminal.dart';
import 'core/moze_model_settings.dart';

typedef _Row = Map<String, Object?>;
const _cli = MethodChannel('com.openmausbot.android/cli-tools');
const _app = MethodChannel('com.openmausbot.android/frontend');

class EngineSetupPage extends StatefulWidget {
  const EngineSetupPage({required this.engine, super.key});
  final Map<String, Object?> engine;
  @override
  State<EngineSetupPage> createState() => _EngineSetupState();
}

class _EngineSetupState extends State<EngineSetupPage> {
  late _Row engine = widget.engine;
  String get id => engine['instanceId'] as String;
  // Never put an embedded credential into an editable field, terminal
  // suggestion, or diagnostics. Do not substitute a different executable.
  String _safeCommand(String input) =>
      MozeProviderPreset.display(input) == input ? input : '';
  String get defaultCli => _safeCommand((engine['cliDefault'] as String?) ??
      (engine['driverKind'] as String?) ??
      '');
  late final command = TextEditingController(
      text: _safeCommand(engine['cli'] as String? ?? defaultCli));
  final code = TextEditingController();
  bool busy = false, _revealCode = false;
  String? error, notice;
  _Row? flow;
  Timer? timer;
  // Consecutive failed status polls while a sign-in flow is still waiting.
  int _pollFailures = 0;
  // True only when the current error came from a retryable poll of a waiting
  // flow, so a terminal phase is never rescheduled as a transient failure.
  bool _transientPollError = false;
  static const _pollBase = Duration(seconds: 3);
  static const _pollRetry = Duration(seconds: 5);
  static const _pollBackoffCap = Duration(seconds: 10);
  String t(String en, String zh) =>
      Localizations.localeOf(context).languageCode == 'zh' ? zh : en;
  bool get waiting => const {'waiting', 'verifying'}.contains(flow?['phase']);

  @override
  void dispose() {
    timer?.cancel();
    timer = null;
    if (waiting && flow?['flowId'] != null) {
      unawaited(call('cancel').then<void>((_) {}).catchError((Object _) {}));
    }
    command.dispose();
    code.dispose();
    super.dispose();
  }

  Future<_Row> call(String action, [_Row args = const {}]) async =>
      await _cli.invokeMapMethod<String, Object?>('engineSetup', {
        'instanceId': id,
        'action': action,
        if (flow?['flowId'] != null) 'flowId': flow!['flowId'],
        ...args
      }) ??
      {};
  Future<void> reload() async {
    final data = await _app
        .invokeMapMethod<String, Object?>('getAiSettings', {'refresh': true});
    if (!mounted) return;
    final row = (data?['engines'] as List?)
        ?.whereType<Map>()
        .where((r) => r['instanceId'] == id)
        .firstOrNull;
    if (row == null) throw StateError(t('Provider unavailable', '暂时无法获取引擎状态'));
    setState(() => engine = Map<String, Object?>.from(row));
  }

  Future<void> run(Future<void> Function() action, {bool quiet = false}) async {
    if (busy || !mounted) return;
    timer?.cancel();
    timer = null;
    setState(() {
      busy = true;
      error = null;
      _transientPollError = false;
      if (!quiet) notice = null;
    });
    try {
      await action();
    } catch (_) {
      if (mounted) {
        setState(() {
          _transientPollError = waiting;
          error = waiting
              ? t('Could not check sign-in. Check the status or try again.',
                  '无法核实登录状态，请检查状态或重试。')
              : t('Could not verify the provider. Refresh and try again.',
                  '暂时无法核实服务商状态，请刷新后重试。');
        });
      }
    } finally {
      if (mounted) {
        setState(() => busy = false);
        if (waiting) {
          _schedulePoll();
        } else {
          timer?.cancel();
          timer = null;
          _pollFailures = 0;
        }
      }
    }
  }

  // Waiting sign-in flows keep polling after transient failures using
  // 3s -> 5s -> 10s backoff; success resets the interval, and terminal
  // phases / cancel / sign-out / dispose never schedule another poll.
  void _schedulePoll() {
    timer?.cancel();
    timer = null;
    if (!mounted || !waiting) return;
    final Duration delay;
    if (_transientPollError) {
      _pollFailures++;
      delay = _pollFailures <= 1 ? _pollRetry : _pollBackoffCap;
    } else {
      _pollFailures = 0;
      delay = _pollBase;
    }
    timer = Timer(delay, () {
      if (mounted) unawaited(auth('status'));
    });
  }

  Future<void> auth(String action) => run(() async {
        final next = await call(
            action, {if (action == 'complete') 'code': code.text.trim()});
        if (!mounted) return;
        code.clear();
        if (flow?['flowId'] != next['flowId'] ||
            flow?['code'] != next['code']) {
          _revealCode = false;
        }
        if (flow?['flowId'] != next['flowId']) _pollFailures = 0;
        flow = next;
        if (action == 'cancel' ||
            action == 'signOut' ||
            next['phase'] == 'succeeded') {
          flow = null;
          _transientPollError = false;
          await reload();
        } else if (!waiting) {
          _transientPollError = false;
          error = t('Sign-in ended. Start again to get a new code.',
              '登录已结束，请重新登录以获取新授权码。');
        }
      }, quiet: action == 'status');
  Future<void> signOut() async {
    if (await showDialog<bool>(
                context: context,
                builder: (c) => AlertDialog(
                        scrollable: true,
                        title:
                            Text(t('Sign out of this provider?', '退出此引擎的账户？')),
                        actions: [
                          TextButton(
                              onPressed: () => Navigator.pop(c, false),
                              child: Text(t('Cancel', '取消'))),
                          FilledButton(
                              onPressed: () => Navigator.pop(c, true),
                              child: Text(t('Sign out', '退出登录')))
                        ])) ==
            true &&
        mounted) {
      await auth('signOut');
    }
  }

  Future<void> probe() => run(() async {
        final res = await call('probe',
            {'cli': command.text.trim(), 'driver': engine['driverKind']});
        if (!mounted) return;
        if (res['ok'] != true) {
          error = t('CLI could not start. Check the command or path.',
              '无法启动 CLI，请检查命令或路径。');
          return;
        }
        notice = t('Verified and saved', '验证通过，已保存');
        await reload();
      });
  Future<void> terminal([String? cmd]) async {
    await Navigator.push<void>(
        context,
        MaterialPageRoute(
            builder: (_) => InteractiveTerminal(suggestion: cmd)));
    if (mounted) await run(reload);
  }

  Future<void> openLink(String value) async {
    final uri = Uri.tryParse(value);
    if (uri == null || !uri.isScheme('https') || uri.host.isEmpty) return;
    await run(() async {
      await _app.invokeMethod<void>('openExternalUrl', {'url': value});
    });
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final ready = engine['ready'] == true;
    final local = engine['localSetup'] != false;
    final pi = engine['driverKind'] == 'piAgent' || defaultCli == 'pi';
    final raw = pi
        ? 'npm install -g @earendil-works/pi-coding-agent'
        : engine['install']?.toString() ?? '';
    final install =
        RegExp(r'^npm (?:install|i) (?:-g|--global) (?:@[a-z0-9._-]+/)?[a-z0-9._-]+(?:@[a-z0-9.+-]+)?$')
                .hasMatch(raw)
            ? raw
            : null;
    final login = flow?['url']?.toString();
    final loginUri = Uri.tryParse(login ?? '');
    final signIn = _safeCommand(engine['signInCommand']?.toString() ?? '');
    final title = MozeProviderPreset.display(engine['name']?.toString() ?? id);
    final candidates = <String>{
      if (defaultCli.isNotEmpty) defaultCli,
      ...?(engine['cliCandidates'] as List?)
          ?.whereType<String>()
          .where((item) => _safeCommand(item).isNotEmpty)
    };
    return Scaffold(
        appBar: settingsPageBar(context, title: t('$title setup', '$title 配置'), actions: [
          IconButton(
              onPressed: busy ? null : () => run(reload),
              tooltip: t('Refresh', '刷新'),
              icon: const AppIcon(Icons.refresh))
        ]),
        body: SettingsPaneList(
            padding: const EdgeInsets.fromLTRB(16, 8, 16, 48),
            children: [
              if (busy) const LinearProgressIndicator(),
              SettingsGroup(
                child: MozeSettingRow(
                  icon: ready ? Icons.check_circle_outline : Icons.info_outline,
                  title: ready ? t('Available', '可用') : t('Needs setup', '需要配置'),
                  subtitle: [
                    local
                        ? (Theme.of(context).platform == TargetPlatform.macOS
                            ? t('This Mac', '这台 Mac')
                            : t('This phone', '本机'))
                        : t('Connected computer', '已连接的电脑'),
                    if (engine['authenticated'] == false)
                      t('Sign-in required', '需要登录')
                  ].join(' · '))),
              if (local) ...[
                if (install != null && _safeCommand(install).isNotEmpty) ...[
                  const SizedBox(height: 12),
                  MozeSectionHeader(t('Install with npm', '用 npm 安装或升级')),
                  const SizedBox(height: 8),
                  SettingsGroup(
                    child: Padding(
                      padding: const EdgeInsets.all(MozeStyle.inset),
                      child: SelectableText(install,
                          style: MozeStyle.metadata(context).copyWith(
                              color: theme.colorScheme.onSurface,
                              fontFamily: 'monospace')),
                    ),
                  ),
                  const SizedBox(height: 10),
                  FilledButton.icon(
                      key: const ValueKey('provider-npm'),
                      onPressed: busy ? null : () => terminal(install),
                      icon: const AppIcon(Icons.terminal),
                      label: Text(t('Review in terminal', '去终端确认命令'))),
                  Text(
                      t('Press Enter to run. Returning here refreshes detection.',
                          '在终端按 Enter 执行，返回此页后自动检测。'),
                      style: theme.textTheme.bodySmall),
                ] else if (const {'codex', 'dsh', 'opencode'}
                    .contains(defaultCli))
                  Text(t('This bundled executable updates with the Moze APK.',
                      '此内置程序随 Moze 安装包更新。')),
                Align(
                    alignment: Alignment.centerLeft,
                    child: TextButton.icon(
                        onPressed: busy ? null : () => terminal(),
                        icon: const AppIcon(Icons.terminal),
                        label: Text(t('Open terminal', '打开交互终端'))))
              ],
              if (engine['docsUrl']?.toString().startsWith('https://') == true)
                Align(
                    alignment: Alignment.centerLeft,
                    child: TextButton(
                        onPressed: busy
                            ? null
                            : () => openLink(engine['docsUrl'].toString()),
                        child: Text(t('Installation guide', '查看安装说明')))),
              const SizedBox(height: 16),
              TextField(
                  controller: command,
                  style: Theme.of(context).textTheme.bodyMedium?.copyWith(
                    fontFamily: 'monospace',
                    fontFamilyFallback: const ['Menlo', 'Roboto Mono'],
                  ),
                  enabled: !busy,
                  autocorrect: false,
                  enableSuggestions: false,
                  decoration: InputDecoration(
                      labelText: t('Command or path', '命令或路径'),
                      // Use the shared superellipse field and focus transition.
                      filled: true,
                      suffixIcon: IconButton(
                          tooltip: t('Reset', '恢复默认'),
                          onPressed: () => command.text = defaultCli,
                          icon: const AppIcon(Icons.restore)))),
              if (candidates.length > 1)
                Wrap(spacing: 6, children: [
                  for (final item in candidates)
                    ActionChip(
                        label: Text(item), onPressed: () => command.text = item)
                ]),
              const SizedBox(height: 10),
              FilledButton.tonal(
                  onPressed: busy ? null : probe,
                  child: Text(t('Test and save', '测试并保存'))),
              if (notice != null) SelectableText(notice!),
              if (error != null)
                SelectableText(error!,
                    style: TextStyle(color: theme.colorScheme.error)),
              if (engine['hasAuth'] == true) ...[
                const Divider(height: 36),
                MozeSectionHeader(t('Account', '账户')),
                if (!waiting && engine['authenticated'] != true)
                  OutlinedButton(
                      onPressed: busy || !ready ? null : () => auth('start'),
                      child: Text(t('Sign in', '登录'))),
                if (engine['authenticated'] == true &&
                    engine['canSignOut'] == true)
                  TextButton(
                      onPressed: busy ? null : signOut,
                      child: Text(t('Sign out', '退出登录'))),
                if (waiting) ...[
                  if (flow?['code'] != null) ...[
                    TextButton(
                      onPressed: () =>
                          setState(() => _revealCode = !_revealCode),
                      child: Text(_revealCode
                          ? t('Hide sign-in code', '隐藏登录码')
                          : t('Show sign-in code', '显示登录码')),
                    ),
                    if (_revealCode)
                      SelectableText(flow!['code'].toString(),
                          style: theme.textTheme.headlineSmall),
                  ],
                  if (login != null &&
                      loginUri != null &&
                      loginUri.isScheme('https') &&
                      loginUri.host.isNotEmpty &&
                      loginUri.userInfo.isEmpty) ...[
                    Text(MozeProviderPreset.display(loginUri.host)),
                    TextButton(
                        onPressed: busy ? null : () => openLink(login),
                        child: Text(t('Open sign-in page', '打开登录页')))
                  ],
                  if (flow?['code'] == null) ...[
                    TextField(
                        controller: code,
                        obscureText: true,
                        autocorrect: false,
                        enableSuggestions: false,
                        decoration: InputDecoration(
                            labelText: t('Authorization code', '授权码'))),
                    FilledButton(
                        onPressed: busy ? null : () => auth('complete'),
                        child: Text(t('Submit', '提交')))
                  ],
                  Wrap(children: [
                    TextButton(
                        onPressed: busy ? null : () => auth('status'),
                        child: Text(t('Check status', '检查状态'))),
                    TextButton(
                        onPressed: busy ? null : () => auth('cancel'),
                        child: Text(t('Cancel login', '取消登录')))
                  ])
                ]
              ],
              if (local && signIn.isNotEmpty) ...[
                SelectableText(signIn),
                if (RegExp(r'^[a-zA-Z0-9_./ -]+$').hasMatch(signIn))
                  OutlinedButton(
                      onPressed: busy ? null : () => terminal(signIn),
                      child: Text(t('Sign in via terminal', '在终端登录')))
              ]
            ]));
  }
}
