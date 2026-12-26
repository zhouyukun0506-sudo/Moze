import 'dart:async';
import 'package:flutter/foundation.dart';
import 'package:material_ui/material_ui.dart';
import 'widgets/moze_credential_rules.dart';
import 'widgets/moze_product_components.dart';
import 'app_icon.dart';
import 'widgets/moze_settings_layout.dart';
import 'package:flutter/services.dart';
import 'interactive_terminal.dart';
import 'core/moze_model_settings.dart';
import 'moze_selectable_text.dart';
import 'app/moze_error_boundary.dart';

typedef _Row = Map<String, Object?>;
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
      await _app.invokeMapMethod<String, Object?>('engineSetup', {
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

  Future<void> auth(String action) {
    if (action == 'complete') {
      final issue = MozeCredentialRules.authCode(code.text);
      if (issue != null) {
        setState(() {
          error = issue == MozeFieldIssue.required
              ? t('Enter the authorization code.', '请输入授权码。')
              : MozeCredentialRules.issueText(issue, t);
        });
        return Future<void>.value();
      }
    }
    return run(() async {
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
  }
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

  Future<void> probe() {
    final raw = command.text.trim();
    if (raw.isNotEmpty) {
      final issue = MozeCredentialRules.cliCommand(raw);
      if (issue != null) {
        setState(() => error = issue == MozeFieldIssue.tooLong
            ? t('Command or path is too long.', '命令或路径过长。')
            : t('Command or path contains unsupported characters.',
                '命令或路径包含不支持的字符。'));
        return Future<void>.value();
      }
    }
    return run(() async {
        final res = await call('probe',
            {'cli': raw, 'driver': engine['driverKind']});
        if (!mounted) return;
        if (res['ok'] != true) {
          error = t('CLI could not start. Check the command or path.',
              '无法启动 CLI，请检查命令或路径。');
          return;
        }
        notice = t('Verified and saved', '验证通过，已保存');
        await reload();
      });
  }
  Future<void> terminal([String? cmd]) async {
    await Navigator.push<void>(
        context,
        MozePageRoute(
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

  String? _validatedInstallCommand(String input) {
    final value = input.trim();
    if (value.isEmpty) return null;
    final npm = RegExp(
            r'^npm (?:install|i) (?:-g|--global) (?:@[a-z0-9._-]+/)?[a-z0-9._-]+(?:@[a-z0-9.+-]+)?$')
        .hasMatch(value);
    final kimiScript = RegExp(
            r'^curl -fsSL https://code\.kimi\.com/[A-Za-z0-9._/-]+ \| bash$')
        .hasMatch(value);
    return (npm || kimiScript) ? value : null;
  }

  Future<void> _copyInstall(String text) async {
    await Clipboard.setData(ClipboardData(text: text));
    if (!mounted) return;
    setState(() => notice = t('Install command copied.', '安装命令已复制。'));
  }

  Future<void> installEngine() {
    return run(() async {
      try {
        final res = await call('install');
        if (!mounted) return;
        if (res['ok'] != true) {
          error = t(
              'Moze cannot install this engine automatically here. Use the official install command below.',
              '当前服务器不支持自动安装此引擎，请使用下方官方安装指令。');
          return;
        }
        notice = t('Installed by Moze. Refreshing provider…', '安装完成，正在刷新服务商状态…');
        await reload();
        if (!mounted) return;
        if (engine['ready'] == true && engine['authenticated'] == false) {
          notice = t('Installed. Sign in below to start using it.', '安装完成，点击下方登录后即可使用。');
        } else if (engine['ready'] == true) {
          notice = t('Installed and ready.', '已安装并可用，可在模型列表选择 Kimi Code。');
        }
      } catch (_) {
        if (mounted) {
          error = t(
              'Automatic install did not finish. Check network and retry, or copy the official command below.',
              '自动安装未完成，请检查网络后重试，或复制下方官方安装指令。');
        }
      }
    });
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final ready = engine['ready'] == true;
    final local = engine['localSetup'] != false;
    final androidLocal = local && defaultTargetPlatform == TargetPlatform.android;
    final installMap = engine['installMap'] is Map
        ? Map<String, Object?>.from(engine['installMap'] as Map)
        : const <String, Object?>{};
    final platformKey = local && defaultTargetPlatform == TargetPlatform.android
        ? 'linux'
        : 'darwin';
    final pi = engine['driverKind'] == 'piAgent' || defaultCli == 'pi';
    final rawOfficial = pi
        ? 'npm install -g @earendil-works/pi-coding-agent'
        : (installMap[platformKey]?.toString() ??
            engine['install']?.toString() ??
            '');
    final officialInstall = _validatedInstallCommand(rawOfficial);
    final pkg = engine['npmPackage']?.toString().trim() ?? '';
    final npmInstall = officialInstall?.startsWith('npm ') == true ||
            !RegExp(r'^(@[a-z0-9._-]+/)?[a-z0-9._-]+$').hasMatch(pkg)
        ? null
        : 'npm install -g $pkg';
    final install = officialInstall ?? npmInstall;
    final canInstallServer = engine['installServerAvailable'] == true;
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
              if (install != null || canInstallServer) ...[
                const SizedBox(height: 12),
                MozeSectionHeader(install != null && !install.startsWith('npm ')
                    ? t('Official install command', '官方安装指令')
                    : t('Install with npm', '安装 / 升级')),
                const SizedBox(height: 8),
                if (canInstallServer) ...[
                  SizedBox(
                      width: double.infinity,
                      child: FilledButton.icon(
                          key: const ValueKey('provider-install-in-app'),
                          onPressed: busy ? null : installEngine,
                          icon: const AppIcon(Icons.download_outlined),
                          label: Text(t('Install or update in Moze',
                              '在 Moze 内一键安装 / 更新')))),
                  Padding(
                      padding: const EdgeInsets.only(top: 4, bottom: 8),
                      child: Text(
                          t('Moze installs into its own folder on the computer running this provider and verifies the CLI. Global settings are untouched.',
                              '由 Moze 安装到当前服务商所在电脑（${local ? (defaultTargetPlatform == TargetPlatform.macOS ? '本机 Mac' : '本机') : '已连接的电脑'}）的专属目录并自动验证，不改动全局环境。'),
                          style: theme.textTheme.bodySmall)),
                ],
                if (install != null) ...[
                  SettingsGroup(
                    child: Padding(
                      padding: const EdgeInsets.all(MozeStyle.inset),
                      child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            MozeSelectableText(install,
                                style: MozeStyle.metadata(context).copyWith(
                                    color: theme.colorScheme.onSurface,
                                    fontFamily: 'monospace')),
                            if (npmInstall != null) ...[
                              const SizedBox(height: 10),
                              Text(t('Or with npm', '或通过 npm 安装'),
                                  style: theme.textTheme.bodySmall),
                              const SizedBox(height: 4),
                              MozeSelectableText(npmInstall,
                                  style: MozeStyle.metadata(context).copyWith(
                                      color: theme.colorScheme.onSurface,
                                      fontFamily: 'monospace')),
                            ],
                          ]),
                    ),
                  ),
                  const SizedBox(height: 10),
                  Wrap(spacing: 8, runSpacing: 8, children: [
                    OutlinedButton.icon(
                        key: const ValueKey('provider-copy-install'),
                        onPressed: busy ? null : () => _copyInstall(install),
                        icon: const AppIcon(Icons.copy_outlined, size: 18),
                        label: Text(t('Copy command', '复制安装指令'))),
                    if (androidLocal)
                      FilledButton.tonalIcon(
                          key: const ValueKey('provider-npm'),
                          onPressed: busy ? null : () => terminal(install),
                          icon: const AppIcon(Icons.terminal, size: 18),
                          label:
                              Text(t('Review in terminal', '去终端确认命令'))),
                  ]),
                  if (androidLocal)
                    Padding(
                        padding: const EdgeInsets.only(top: 6),
                        child: Text(
                            t('Press Enter to run. Returning here refreshes detection.',
                                '在终端按 Enter 执行，返回此页后自动检测。'),
                            style: theme.textTheme.bodySmall)),
                ],
              ] else if (androidLocal &&
                  const {'codex', 'dsh', 'opencode'}.contains(defaultCli))
                Padding(
                    padding: const EdgeInsets.only(top: 12),
                    child: Text(t('This bundled executable updates with the Moze APK.',
                        '此内置程序随 Moze 安装包更新。'))),
              if (androidLocal)
                Align(
                    alignment: Alignment.centerLeft,
                    child: TextButton.icon(
                        onPressed: busy ? null : () => terminal(),
                        icon: const AppIcon(Icons.terminal),
                        label: Text(t('Open terminal', '打开交互终端')))),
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
                  key: const ValueKey('engine-setup-command'),
                  controller: command,
                  style: Theme.of(context).textTheme.bodyMedium?.copyWith(
                    fontFamily: 'monospace',
                    fontFamilyFallback: const ['Menlo', 'Roboto Mono'],
                  ),
                  enabled: !busy,
                  autocorrect: false,
                  enableSuggestions: false,
                  enableIMEPersonalizedLearning: false,
                  smartQuotesType: SmartQuotesType.disabled,
                  smartDashesType: SmartDashesType.disabled,
                  autofillHints: const [],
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
              if (notice != null) MozeSelectableText(notice!),
              if (error != null)
                MozeSelectableText(error!,
                    style: TextStyle(color: theme.colorScheme.error)),
              if (engine['hasAuth'] == true) ...[
                const Divider(height: 36),
                MozeSectionHeader(t('Account', '账户')),
                if (engine['driverKind'] == 'kimiAgent' || defaultCli == 'kimi')
                  Padding(
                      padding: const EdgeInsets.only(bottom: 8),
                      child: Text(
                          t('Uses Kimi mainland site (kimi.com) by default; works without a VPN regardless of system timezone.',
                              '默认使用 Kimi 国内站（kimi.com）登录与连接，不受系统时区影响，无需开启 VPN。'),
                          style: theme.textTheme.bodySmall)),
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
                      MozeSelectableText(flow!['code'].toString(),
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
                        key: const ValueKey('engine-setup-auth-code'),
                        controller: code,
                        obscureText: true,
                        autocorrect: false,
                        enableSuggestions: false,
                        enableIMEPersonalizedLearning: false,
                        smartQuotesType: SmartQuotesType.disabled,
                        smartDashesType: SmartDashesType.disabled,
                        autofillHints: const [],
                        keyboardType: TextInputType.visiblePassword,
                        textInputAction: TextInputAction.done,
                        maxLength: MozeCredentialRules.maxAuthCodeLength,
                        decoration: InputDecoration(
                            labelText: t('Authorization code', '授权码')),
                        onSubmitted: (_) {
                          if (!busy) unawaited(auth('complete'));
                        }),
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
              if (androidLocal && signIn.isNotEmpty) ...[
                MozeSelectableText(signIn),
                if (RegExp(r'^[a-zA-Z0-9_./ -]+$').hasMatch(signIn))
                  OutlinedButton(
                      onPressed: busy ? null : () => terminal(signIn),
                      child: Text(t('Sign in via terminal', '在终端登录')))
              ]
            ]));
  }
}
