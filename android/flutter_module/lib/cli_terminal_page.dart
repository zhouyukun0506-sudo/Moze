import 'dart:async';
import 'interactive_terminal.dart';
import 'widgets/moze_product_components.dart';

import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';
import 'package:fl_clash/ui/shape.dart';
import 'package:fl_clash/ui/surface.dart';
import 'app_icon.dart';
import 'widgets/moze_settings_layout.dart';
import 'moze_selectable_text.dart';
import 'core/moze_diagnostics_log.dart';
import 'app/moze_error_boundary.dart';

/// Dedicated Android-only channel handled by `MozeCliTerminalChannel.kt`.
///
/// Kept out of the shared frontend channel on purpose: the terminal, local JS
/// CLI installs and the APK upgrade path have no macOS counterpart, so the
/// shared Flutter/native contract stays exactly as it is.
const MethodChannel _cliChannel =
    MethodChannel('com.openmausbot.android/cli-tools');

typedef _Map = Map<String, Object?>;

_Map _asMap(Object? value) =>
    value is Map ? Map<String, Object?>.from(value) : <String, Object?>{};

List<_Map> _asList(Object? value) => value is List
    ? value
        .whereType<Map>()
        .map((item) => Map<String, Object?>.from(item))
        .toList()
    : const <_Map>[];

// Also project legacy channel rows before retaining them in widget state.
// Keep this conservative predicate in sync with TerminalHistoryPolicy.
final _sensitiveHistory = RegExp(
  r'''[\x00-\x1f\x7f\u202a-\u202e\u2066-\u2069]|token|auth|password|passwd|passphrase|secret|credential|bearer|cookie|(?:api|access|client|private|signing|session|ssh)[._ -]?key|(?:^|[^a-z0-9])(?:key|pass|session|pwd|otp|pin)(?:\s*[:=])|(?:^|\s)--(?:key|pass|session|pwd|otp|pin|user|login)(?:\s|=)|(?:^|\s)(?:login|signin)(?:\s|$)|(?:^|\s)(?:curl|wget|mysql|docker)\s+(?:\S+\s+)*-[up]|(?:^|\s)-(?:u|p)\s+\S+:\S+|://[^/\s]+@|(?:^|[^a-z0-9])(?:sk[-_]|rk[-_]|gh[pousr]_|github_pat_|glpat-|hf_|npm_|xox[baprs]-|ya29\.|AKIA|ASIA[A-Z0-9]{16}|AIza|eyJ[a-z0-9_-]+\.)|[a-z0-9]{36,}(?:$|[^a-z0-9])''',
  caseSensitive: false,
);

bool _historyEligible(String command) =>
    command.length <= 2048 &&
    command.trim().isNotEmpty &&
    !_sensitiveHistory.hasMatch(command.replaceAll(RegExp(r"""['"\\]"""), ''));

List<_Map> _safeHistory(Object? items) => [
      for (final entry in _asList(items))
        if (entry['command'] case final String command)
          if (_historyEligible(command))
            {
              'command': command,
              if (entry['exitCode'] is num) 'exitCode': entry['exitCode'],
              if (entry['durationMs'] is num) 'durationMs': entry['durationMs'],
              if (entry['finishedAt'] is num) 'finishedAt': entry['finishedAt'],
              'timedOut': entry['timedOut'] == true,
              'cancelled': entry['cancelled'] == true,
            },
    ];

String _t(BuildContext context, String english, String chinese) {
  final code = Localizations.localeOf(context).languageCode.toLowerCase();
  return code.startsWith('zh') ? chinese : english;
}

String _bytesLabel(int bytes) {
  if (bytes < 1024) return '$bytes B';
  if (bytes < 1048576) return '${(bytes / 1024).toStringAsFixed(1)} KB';
  return '${(bytes / (1048576)).toStringAsFixed(1)} MB';
}

String _stamp(int millis) {
  if (millis <= 0) return '';
  final date = DateTime.fromMillisecondsSinceEpoch(millis).toLocal();
  String two(int value) => value.toString().padLeft(2, '0');
  return '${date.year}-${two(date.month)}-${two(date.day)} ${two(date.hour)}:${two(date.minute)}';
}

/// Settings → Tools and data → Terminal & CLI.
///
/// Everything here is user-driven: no command runs on page load, no download
/// happens, and installed commands are only launched when the person presses
/// Run. Command history lives in native memory for this app process only.
class TerminalCliPage extends StatefulWidget {
  const TerminalCliPage({super.key});

  @override
  State<TerminalCliPage> createState() => _TerminalCliPageState();
}

class _TerminalCliPageState extends State<TerminalCliPage> {
  final TextEditingController _command = TextEditingController();
  final TextEditingController _installName = TextEditingController();
  final FocusNode _commandFocus = FocusNode();

  bool _loading = true;
  String? _loadError;
  _Map _app = const {};
  _Map _limits = const {};
  List<_Map> _bundled = const [];
  bool _optionalCliTerminalOnly = false;
  List<_Map> _tools = const [];
  List<_Map> _history = const [];
  List<_Map> _workDirs = const [];
  String? _cwd;
  int? _timeoutMs;
  bool _running = false;
  bool _busyTools = false;
  bool _busyUpdate = false;
  bool _canInstallPackages = false;
  _Map? _lastResult;
  String? _runError;
  String? _toolError;
  String? _updateError;
  _Map? _candidate;

  @override
  void initState() {
    super.initState();
    _command.addListener(_onCommandChanged);
    unawaited(_load());
  }

  void _onCommandChanged() {
    if (mounted) setState(() {});
  }

  @override
  void dispose() {
    // Leaving the page stops a still-running command instead of orphaning it.
    if (_running) {
      unawaited(_cliChannel
          .invokeMethod<Object?>('cancelCommand')
          .catchError((Object _) => null));
    }
    _command.removeListener(_onCommandChanged);
    _search.dispose();
    _command.dispose();
    _installName.dispose();
    _commandFocus.dispose();
    super.dispose();
  }

  Future<void> _load() async {
    if (mounted) {
      setState(() {
        _loading = true;
        _loadError = null;
      });
    }
    try {
      final state = _asMap(await _cliChannel
          .invokeMapMethod<String, Object?>('getTerminalState'));
      final bundled = _asMap(
          await _cliChannel.invokeMapMethod<String, Object?>('getBundledClis'));
      final tools = _asMap(
          await _cliChannel.invokeMapMethod<String, Object?>('listCliTools'));
      final history = _asMap(await _cliChannel
          .invokeMapMethod<String, Object?>('terminalHistory'));
      if (!mounted) return;
      final workDirs = _asList(state['workDirs']);
      setState(() {
        _app = _asMap(state['app']);
        _limits = _asMap(state['limits']);
        _canInstallPackages = state['canInstallPackages'] == true;
        _workDirs = workDirs;
        _bundled = _asList(bundled['items']);
        _optionalCliTerminalOnly = bundled['optionalCliTerminalOnly'] == true;
        _tools = _asList(tools['items']);
        _history = _safeHistory(history['items']);
        _cwd = _validCwd(_cwd, workDirs) ?? _defaultCwd(workDirs);
        _timeoutMs =
            _timeoutMs ?? (_limits['defaultTimeoutMs'] as num?)?.toInt();
        _loading = false;
      });
      unawaited(_scan());
    } on PlatformException catch (error) {
      if (!mounted) return;
      setState(() {
        _loadError = error.message ??
            _t(context, 'The terminal is unavailable on this build.',
                '此版本无法使用终端。');
        _loading = false;
      });
    } catch (_) {
      if (!mounted) return;
      setState(() {
        _loadError =
            _t(context, 'The terminal could not be loaded.', '终端加载失败。');
        _loading = false;
      });
    }
  }

  String? _validCwd(String? path, List<_Map> dirs) {
    if (path == null) return null;
    for (final dir in dirs) {
      if (dir['path'] == path) return path;
    }
    return null;
  }

  String? _defaultCwd(List<_Map> dirs) {
    for (final dir in dirs) {
      if (dir['id'] == 'workspace' && dir['path'] is String) {
        return dir['path'] as String;
      }
    }
    return dirs.isEmpty ? null : dirs.first['path'] as String?;
  }

  Future<void> _loadHistory() async {
    try {
      final history = _asMap(await _cliChannel
          .invokeMapMethod<String, Object?>('terminalHistory'));
      if (!mounted) return;
      setState(() => _history = _safeHistory(history['items']));
    } catch (e, st) {
          // History is a convenience; a read failure never blocks running commands.
          mozeLog.warn('cli_terminal_page', 'caught exception in cli_terminal_page._safeHistory', e, st);
        }
  }

  bool _opening = false;
  int _inventoryTicket = 0;
  List<_Map> _packages = const [];
  bool _expanded = false, _partial = false, _unavailable = false;
  bool _scanning = false;
  final _search = TextEditingController();

  Future<void> _scan() async {
    final folder = _cwd;
    final ticket = ++_inventoryTicket;
    if (!mounted) return;
    setState(() {
      _scanning = true;
      _unavailable = false;
      _packages = const [];
    });
    try {
      final result = await _cliChannel.invokeMapMethod<String, Object?>(
          'getNpmInventory', {'cwd': folder ?? ''});
      if (!mounted || ticket != _inventoryTicket || _cwd != folder) return;
      setState(() {
        _packages = _asList(result?['items']);
        _partial = result?['partial'] == true;
        _unavailable = result?['items'] is! List;
      });
    } catch (_) {
      if (mounted && ticket == _inventoryTicket) {
        setState(() => _unavailable = true);
      }
    } finally {
      if (mounted && ticket == _inventoryTicket) {
        setState(() => _scanning = false);
      }
    }
  }

  Future<void> _session([String? suggestion]) async {
    if (_opening || _loading) return;
    if (suggestion != null && InteractiveTerminal.countOf(context) >= 4) {
      _notice(_t(
          context,
          'Four tabs open. Close one before reviewing a command.',
          '已有四个终端。请关闭一个再查看命令。'));
      return;
    }
    _opening = true;
    final cwd = _cwd;
    try {
      await Navigator.of(context).push<void>(MozePageRoute(
          builder: (_) =>
              InteractiveTerminal(cwd: cwd, suggestion: suggestion)));
      if (mounted) await _load();
    } finally {
      _opening = false;
    }
  }

  Future<void> _npm({String? package, String initial = 'install'}) async {
    String name = package ?? '';
    String operation = initial;
    String? message;
    bool requiresName() => !const {
          'list',
          'outdated',
          'ci',
          'local-list',
          'local-outdated'
        }.contains(operation);
    final choice = await showDialog<String>(
        context: context,
        builder: (ctx) => StatefulBuilder(
            builder: (ctx, update) => AlertDialog(
                  title: Text(_t(ctx, 'npm packages', 'npm 软件包')),
                  scrollable: true,
                  content: Column(
                      mainAxisSize: MainAxisSize.min,
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        DropdownButtonFormField<String>(
                          key: const ValueKey('npm-operation'),
                          initialValue: operation,
                          itemHeight: null,
                          items: [
                            for (final pair in [
                              (
                                'install',
                                _t(ctx, 'Install / upgrade CLI', '安装或升级全局 CLI')
                              ),
                              ('uninstall', _t(ctx, 'Remove CLI', '移除全局 CLI')),
                              (
                                'list',
                                _t(ctx, 'List installed CLIs', '查看已安装的 CLI')
                              ),
                              (
                                'outdated',
                                _t(ctx, 'Check CLI updates', '检查全局更新')
                              ),
                              (
                                'local',
                                _t(ctx, 'Add project dependency', '安装项目依赖')
                              ),
                              (
                                'local-remove',
                                _t(ctx, 'Remove dependency', '移除项目依赖')
                              ),
                              (
                                'local-list',
                                _t(ctx, 'List dependencies', '查看项目依赖')
                              ),
                              (
                                'local-outdated',
                                _t(ctx, 'Check project updates', '检查项目更新')
                              ),
                              (
                                'ci',
                                _t(ctx, 'Clean install from lockfile',
                                    '按锁文件重装依赖')
                              ),
                              ('run', _t(ctx, 'Run project script', '运行项目脚本')),
                              (
                                'npx',
                                _t(ctx, 'npx · installed only', 'npx · 仅限已安装')
                              ),
                            ])
                              DropdownMenuItem(
                                  value: pair.$1,
                                  child: Padding(
                                      padding: const EdgeInsets.symmetric(
                                          vertical: 10),
                                      child: Text(pair.$2,
                                          maxLines: 3,
                                          overflow: TextOverflow.ellipsis))),
                          ],
                          isExpanded: true,
                          onChanged: (v) => update(() {
                            if (v == null) return;
                            if (v != operation) name = package ?? '';
                            operation = v;
                            message = null;
                          }),
                        ),
                        if (requiresName())
                          TextFormField(
                              key: ValueKey('npm-name-$operation'),
                              initialValue: name,
                              autocorrect: false,
                              enableSuggestions: false,
                              onChanged: (v) => name = v.trim(),
                              decoration: InputDecoration(
                                  labelText: operation == 'run'
                                      ? _t(ctx, 'Script', '脚本')
                                      : _t(ctx, 'Package name', '包名'),
                                  hintText: switch (operation) {
                                    'run' => 'test',
                                    'npx' => 'tool',
                                    'install' ||
                                    'local' =>
                                      '@scope/tool@latest',
                                    _ => '@scope/tool',
                                  },
                                  errorText: message)),
                        const SizedBox(height: 12),
                        if (_cwd != null)
                          MozeSelectableText(_cwd!, style: MozeStyle.metadata(ctx)),
                        if (operation == 'ci')
                          Text(
                              _t(
                                  ctx,
                                  'npm ci replaces node_modules in this folder.',
                                  'npm ci 将重建此目录的 node_modules。'),
                              style: TextStyle(
                                  color: Theme.of(ctx).colorScheme.error)),
                        Text(
                            _t(
                                ctx,
                                'Check the command before Enter. Packages can run scripts. Ctrl+C requests cancellation.',
                                '按 Enter 前请核对命令。软件包可能运行脚本，按 Ctrl+C 请求中止。'),
                            style: Theme.of(ctx).textTheme.bodySmall),
                      ]),
                  actions: [
                    TextButton(
                        onPressed: () => Navigator.pop(ctx),
                        child: Text(_t(ctx, 'Cancel', '取消'))),
                    FilledButton(
                        onPressed: () {
                          final pattern = switch (operation) {
                            'run' => RegExp(r'^[a-zA-Z0-9][a-zA-Z0-9_.:-]*$'),
                            'npx' => RegExp(r'^[a-z0-9][a-z0-9_.-]*$'),
                            'install' || 'local' => RegExp(
                                r'^(?:@[a-z0-9][a-z0-9_.-]*/)?[a-z0-9][a-z0-9_.-]*(?:@[a-zA-Z0-9][a-zA-Z0-9_.+-]*)?$'),
                            _ => RegExp(
                                r'^(?:@[a-z0-9][a-z0-9_.-]*/)?[a-z0-9][a-z0-9_.-]*$'),
                          };
                          if (requiresName() &&
                              (name.length > 296 || !pattern.hasMatch(name))) {
                            update(() => message = operation == 'run'
                                ? _t(ctx, 'Check script name', '请检查脚本名')
                                : _t(ctx, 'Check package name', '请检查包名'));
                            return;
                          }
                          Navigator.pop(
                              ctx,
                              switch (operation) {
                                'list' => 'npm ls -g --depth=0',
                                'outdated' => 'npm outdated -g',
                                'uninstall' => 'npm uninstall -g $name',
                                'local' => 'npm install $name',
                                'local-remove' => 'npm uninstall $name',
                                'local-list' => 'npm ls --depth=0',
                                'local-outdated' => 'npm outdated',
                                'ci' => 'npm ci',
                                'run' => 'npm run $name',
                                'npx' => 'npx --offline --no $name',
                                _ => 'npm install -g $name',
                              });
                        },
                        child: Text(_t(ctx, 'Review command', '查看命令')))
                  ],
                )));
    if (mounted && choice != null) await _session(choice);
  }

  Widget _inventory(BuildContext context) {
    final global = _packages.where((p) => p['scope'] == 'global').length;
    return MozeDisclosureRow(
      key: const ValueKey('cli-inventory'),
      title: _t(context, 'Installed npm packages', '已安装的 npm 软件包'),
      icon: Icons.inventory_2_outlined,
      subtitle: _scanning
          ? _t(context, 'Checking folders…', '读取目录…')
          : _unavailable
              ? _t(context, 'Inventory unavailable', '暂时无法读取')
              : _t(
                  context,
                  '$global global · ${_packages.length - global} in project',
                  '全局 $global 项 · 项目 ${_packages.length - global} 项'),
      expanded: _expanded,
      onChanged: (v) {
        setState(() => _expanded = v);
        if (v) unawaited(_scan());
      },
      child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        if (_partial && !_unavailable)
          Text(_t(
              context,
              'Some entries were skipped. Use npm ls for the full list.',
              '部分条目已跳过，完整列表请用 npm ls。')),
        Text(
            _t(
                context,
                'Compatibility hints come from local package metadata, not launch tests.',
                '兼容性根据本地包信息判断，运行结果以终端为准。'),
            style: MozeStyle.metadata(context)),
        Wrap(children: [
          TextButton(
              onPressed: () => _npm(initial: 'outdated'),
              child: Text(_t(context, 'CLI updates', '全局更新'))),
          TextButton(
              onPressed: () => _npm(initial: 'local-outdated'),
              child: Text(_t(context, 'Project updates', '项目更新'))),
          TextButton(
              onPressed: _scanning ? null : _scan,
              child: Text(_t(context, 'Rescan', '重新检测'))),
        ]),
        for (final scope in ['global', 'project'])
          if (_packages.any((p) => p['scope'] == scope)) ...[
            MozeSectionHeader(scope == 'global'
                ? _t(context, 'Global', '全局')
                : _t(context, 'Project', '项目')),
            for (final p in _packages.where((p) => p['scope'] == scope))
              MozeSettingRow(
                  title: '${p['name']}',
                  subtitle: "${p['version']} · ${switch (p['kind']) {
                    'js' => _t(context, 'JavaScript entry', 'JavaScript 入口'),
                    'native' =>
                      _t(context, 'Requires native support', '需要原生支持'),
                    'external' =>
                      _t(context, 'External interpreter', '依赖外部解释器'),
                    _ => _t(context, 'Compatibility unverified', '兼容性待验证'),
                  }}",
                  trailing: PopupMenuButton<String>(
                    onSelected: (op) =>
                        _npm(package: p['name'] as String, initial: op),
                    itemBuilder: (_) => [
                      PopupMenuItem(
                          value: scope == 'global' ? 'install' : 'local',
                          child:
                              Text(_t(context, 'Install / upgrade', '安装或升级'))),
                      PopupMenuItem(
                          value:
                              scope == 'global' ? 'uninstall' : 'local-remove',
                          child: Text(_t(context, 'Remove', '移除'))),
                    ],
                  )),
          ],
      ]),
    );
  }

  Future<void> _run() async {
    final command = _command.text.trim();
    if (command.isEmpty || _running || !_command.value.composing.isCollapsed) {
      return;
    }
    setState(() {
      _running = true;
      _runError = null;
      _lastResult = null;
    });
    try {
      final result = _asMap(
          await _cliChannel.invokeMapMethod<String, Object?>('runCommand', {
        'command': command,
        'cwd': _cwd ?? '',
        'timeoutMs': _timeoutMs,
      }));
      if (!mounted) return;
      setState(() => _lastResult = result);
      await _loadHistory();
      if (mounted) unawaited(_scan());
    } on PlatformException catch (error) {
      if (!mounted) return;
      final message = error.message;
      setState(() => _runError = message != null && _historyEligible(message)
          ? message
          : _t(context, 'The command failed to start.', '命令未能启动。'));
    } catch (_) {
      if (!mounted) return;
      setState(() =>
          _runError = _t(context, 'The command failed to start.', '命令未能启动。'));
    } finally {
      if (mounted) setState(() => _running = false);
    }
  }

  Future<void> _cancel() async {
    try {
      await _cliChannel.invokeMethod<Object?>('cancelCommand');
    } catch (e, st) {
          // The running future reports the outcome either way.
          mozeLog.warn('cli_terminal_page', 'caught exception in cli_terminal_page._cancel', e, st);
        }
  }

  Future<void> _clearHistory() async {
    try {
      await _cliChannel.invokeMethod<Object?>('clearTerminalHistory');
      if (mounted) setState(() => _history = const []);
    } catch (e, st) {
          mozeLog.warn('cli_terminal_page', 'caught exception in cli_terminal_page.setState', e, st);
        }
  }

  // ------------------------------------------------------------ JS CLIs

  Future<void> _pickScript({String? replaceName}) async {
    if (_busyTools || _loading) return;
    setState(() {
      _busyTools = true;
      _toolError = null;
    });
    try {
      final picked = _asMap(
          await _cliChannel.invokeMapMethod<String, Object?>('pickJsCli'));
      if (!mounted) return;
      if (picked['picked'] != true) return;
      if (picked['ok'] != true) {
        setState(() => _toolError = (picked['reason'] as String?) ??
            _t(context, 'That file cannot be installed.', '该文件无法安装。'));
        return;
      }
      // Stop the button spinner before the modal confirmation: the dialog is
      // the busy state and an indeterminate progress ring would never settle.
      if (mounted) setState(() => _busyTools = false);
      await _confirmInstall(picked, replaceName: replaceName);
    } on PlatformException catch (error) {
      if (!mounted) return;
      setState(() => _toolError = error.message);
    } catch (_) {
      if (!mounted) return;
      setState(() =>
          _toolError = _t(context, 'The file picker failed.', '文件选择器打开失败。'));
    } finally {
      if (mounted) setState(() => _busyTools = false);
    }
  }

  Future<void> _confirmInstall(_Map staged, {String? replaceName}) async {
    _installName.text =
        replaceName ?? (staged['suggestedName'] as String? ?? 'my-cli');
    final isUpdate = replaceName != null;
    String? error;
    var installing = false;
    await showDialog<bool>(
      context: context,
      builder: (dialogContext) => StatefulBuilder(
        builder: (dialogContext, setDialogState) => AlertDialog(
          title: Text(isUpdate
              ? _t(
                  dialogContext, 'Update "$replaceName"?', '更新 “$replaceName”？')
              : _t(dialogContext, 'Install command?', '安装命令？')),
          content: SingleChildScrollView(
            child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(_t(
                    dialogContext,
                    'Only install scripts you trust. Node checks syntax at install. When you run the script it can read Moze files and access the network.',
                    '请只安装可信脚本。安装时仅检查语法，运行时脚本可以读取 Moze 的文件并联网。',
                  )),
                  const SizedBox(height: 12),
                  TextField(
                    key: const ValueKey('cli-install-name'),
                    controller: _installName,
                    autocorrect: false,
                    enabled: !installing && !isUpdate,
                    decoration: InputDecoration(
                      labelText: _t(dialogContext, 'Command name', '命令名'),
                      helperText: _t(
                          dialogContext,
                          'Lowercase letters, digits, dot, dash, underscore',
                          '小写字母、数字、点、横线、下划线'),
                    ),
                  ),
                  const SizedBox(height: 12),
                  _kv(dialogContext, _t(dialogContext, 'File', '文件'),
                      staged['sourceName'] as String? ?? ''),
                  _kv(dialogContext, _t(dialogContext, 'Size', '大小'),
                      _bytesLabel((staged['bytes'] as num?)?.toInt() ?? 0)),
                  _kv(dialogContext, 'SHA-256',
                      staged['sha256'] as String? ?? '',
                      mono: true),
                  _kv(
                      dialogContext,
                      _t(dialogContext, 'Syntax check', '语法检查'),
                      _t(dialogContext, 'passed with bundled Node',
                          '已用内置 Node 检查通过')),
                  if (error != null) ...[
                    const SizedBox(height: 12),
                    Text(error!,
                        style: TextStyle(
                            color: Theme.of(dialogContext).colorScheme.error)),
                  ],
                ]),
          ),
          actions: [
            TextButton(
              onPressed: installing
                  ? null
                  : () => Navigator.of(dialogContext).pop(false),
              child: Text(_t(dialogContext, 'Cancel', '取消')),
            ),
            FilledButton(
              key: const ValueKey('cli-install-confirm'),
              onPressed: installing
                  ? null
                  : () async {
                      final name = _installName.text.trim();
                      if (!isUpdate &&
                          _tools.any((tool) => tool['name'] == name)) {
                        setDialogState(() => error = _t(
                            dialogContext,
                            'Already installed. Use Update.',
                            '命令已存在，请使用更新按钮。'));
                        return;
                      }
                      if (name.isEmpty) {
                        setDialogState(() => error = _t(
                            dialogContext, 'Enter a command name.', '请输入命令名。'));
                        return;
                      }
                      setDialogState(() {
                        installing = true;
                        error = null;
                      });
                      try {
                        final response = _asMap(await _cliChannel
                            .invokeMapMethod<String, Object?>('installJsCli', {
                          'name': name,
                          'token': staged['token'],
                          if (isUpdate)
                            'replaceDigest': _tools
                                .where((tool) => tool['name'] == replaceName)
                                .firstOrNull?['sha256'],
                          'confirmed': true,
                        }));
                        if (!dialogContext.mounted || !mounted) return;
                        if (response['ok'] != true) {
                          setDialogState(() {
                            installing = false;
                            error = (response['reason'] as String?) ??
                                _t(dialogContext,
                                    'The command was not installed.', '命令未安装。');
                          });
                          return;
                        }
                        if (!dialogContext.mounted) return;
                        Navigator.of(dialogContext).pop(true);
                        if (!mounted) return;
                        setState(() => _tools = _asList(response['items']));
                        _notice(
                            _t(context, 'Installed "$name".', '已安装 “$name”。'));
                      } on PlatformException catch (failure) {
                        if (!dialogContext.mounted || !mounted) return;
                        setDialogState(() {
                          installing = false;
                          error = failure.message ??
                              _t(dialogContext,
                                  'The command was not installed.', '命令未安装。');
                        });
                      } catch (_) {
                        if (!dialogContext.mounted || !mounted) return;
                        setDialogState(() {
                          installing = false;
                          error = _t(dialogContext,
                              'The command was not installed.', '命令未安装。');
                        });
                      }
                    },
              child: installing
                  ? const SizedBox(
                      width: 18,
                      height: 18,
                      child: CircularProgressIndicator(strokeWidth: 2))
                  : Text(isUpdate
                      ? _t(dialogContext, 'Update', '更新')
                      : _t(dialogContext, 'Install', '安装')),
            ),
          ],
        ),
      ),
    );
  }

  Future<void> _remove(_Map tool) async {
    final name = tool['name'] as String? ?? '';
    if (name.isEmpty || _busyTools) return;
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        scrollable: true,
        title: Text(_t(dialogContext, 'Remove "$name"?', '移除 “$name”？')),
        content: Text(_t(
          dialogContext,
          'The command copy in this app\'s private folder is deleted. '
              'The file you installed from is not touched.',
          '将删除该命令及其在本应用私有目录中的副本，你用来安装的原始文件不受影响。',
        )),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(dialogContext).pop(false),
            child: Text(_t(dialogContext, 'Cancel', '取消')),
          ),
          FilledButton(
            key: const ValueKey('cli-remove-confirm'),
            onPressed: () => Navigator.of(dialogContext).pop(true),
            child: Text(_t(dialogContext, 'Remove', '移除')),
          ),
        ],
      ),
    );
    if (confirmed != true || !mounted) return;
    setState(() => _busyTools = true);
    try {
      final response = _asMap(
          await _cliChannel.invokeMapMethod<String, Object?>('removeJsCli', {
        'name': name,
        'confirmed': true,
      }));
      if (!mounted) return;
      if (response['ok'] == true) {
        setState(() => _tools = _asList(response['items']));
        _notice(_t(context, 'Removed "$name".', '已移除 “$name”。'));
      } else {
        setState(() => _toolError = (response['reason'] as String?) ??
            _t(context, 'The command could not be removed.', '无法移除该命令。'));
      }
    } on PlatformException catch (error) {
      if (mounted) setState(() => _toolError = error.message);
    } finally {
      if (mounted) setState(() => _busyTools = false);
    }
  }

  // --------------------------------------------------------------- APK

  Future<void> _pickApk() async {
    if (_busyUpdate) return;
    setState(() {
      _busyUpdate = true;
      _updateError = null;
      _candidate = null;
    });
    try {
      final picked = _asMap(await _cliChannel
          .invokeMapMethod<String, Object?>('pickApkForUpdate'));
      if (!mounted) return;
      if (picked['picked'] != true) return;
      if (picked['ok'] != true) {
        setState(() => _updateError = (picked['reason'] as String?) ??
            _t(context, 'That APK is not an update for this app.',
                '该 APK 不是本应用的更新。'));
        return;
      }
      final candidate = _Map.from(picked);
      setState(() {
        _candidate = candidate;
        _busyUpdate = false;
      });
      await _confirmApk(candidate);
    } on PlatformException catch (error) {
      if (!mounted) return;
      setState(() => _updateError = error.message);
    } catch (_) {
      if (!mounted) return;
      setState(() => _updateError =
          _t(context, 'The APK could not be checked.', 'APK 校验失败。'));
    } finally {
      if (mounted) setState(() => _busyUpdate = false);
    }
  }

  Future<void> _confirmApk(_Map candidate) async {
    final installedVersion = _app['versionName'] as String? ?? '?';
    final installedCode = (_app['versionCode'] as num?)?.toInt() ?? 0;
    final candidateVersion = candidate['versionName'] as String? ?? '?';
    final candidateCode = (candidate['versionCode'] as num?)?.toInt() ?? 0;
    final install = await showDialog<bool>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: Text(_t(dialogContext, 'Install this update?', '安装此更新？')),
        content: SingleChildScrollView(
          child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(_t(
                  dialogContext,
                  'The APK has the same package name and the same signing certificate and a newer version code. '
                      'Android\'s own installer still asks you to confirm, and it will refuse anything that does not match.',
                  '该 APK 的包名相同、签名证书相同，且版本号更高。最终仍由 Android 系统安装器向你确认；不匹配的包会被系统拒绝。',
                )),
                const SizedBox(height: 12),
                _kv(dialogContext, _t(dialogContext, 'Installed', '已安装'),
                    '$installedVersion ($installedCode)'),
                _kv(dialogContext, _t(dialogContext, 'Selected APK', '所选 APK'),
                    '$candidateVersion ($candidateCode)'),
                _kv(dialogContext, _t(dialogContext, 'Signer', '签名'),
                    _t(dialogContext, 'matches', '一致')),
                _kv(dialogContext, _t(dialogContext, 'Size', '大小'),
                    _bytesLabel((candidate['bytes'] as num?)?.toInt() ?? 0)),
              ]),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(dialogContext).pop(false),
            child: Text(_t(dialogContext, 'Cancel', '取消')),
          ),
          FilledButton(
            key: const ValueKey('cli-apk-install'),
            onPressed: () => Navigator.of(dialogContext).pop(true),
            child: Text(_t(dialogContext, 'Open installer', '打开系统安装器')),
          ),
        ],
      ),
    );
    if (install == true && mounted) await _installApk();
  }

  Future<void> _installApk() async {
    try {
      final response = _asMap(await _cliChannel
          .invokeMapMethod<String, Object?>(
              'installPickedApk', {'confirmed': true}));
      if (!mounted) return;
      if (response['launched'] == true) {
        _notice(_t(context, 'The system installer was opened.', '已打开系统安装器。'));
        return;
      }
      if (response['needsPermission'] == true) {
        await _showInstallPermission();
        return;
      }
      setState(() => _updateError = (response['reason'] as String?) ??
          _t(context, 'The installer could not be opened.', '无法打开系统安装器。'));
    } on PlatformException catch (error) {
      if (mounted) setState(() => _updateError = error.message);
    }
  }

  Future<void> _showInstallPermission() async {
    final open = await showDialog<bool>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        scrollable: true,
        title: Text(_t(dialogContext, 'Allow installing updates', '允许安装更新')),
        content: Text(_t(
          dialogContext,
          'Android only lets an app open the package installer after you allow it for that app. '
              'Open the setting, turn it on for Moze, then come back and choose the APK again.',
          'Android 需要你先为本应用开启“安装未知应用”权限。请前往设置开启后返回，再重新选择 APK。',
        )),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(dialogContext).pop(false),
            child: Text(_t(dialogContext, 'Not now', '暂不')),
          ),
          FilledButton(
            key: const ValueKey('cli-open-install-settings'),
            onPressed: () => Navigator.of(dialogContext).pop(true),
            child: Text(_t(dialogContext, 'Open settings', '打开设置')),
          ),
        ],
      ),
    );
    if (open != true) return;
    try {
      await _cliChannel.invokeMethod<Object?>('openInstallSettings');
    } catch (_) {
      if (mounted) {
        setState(() => _updateError = _t(
            context,
            'Open Settings → Apps → Moze → Install unknown apps.',
            '请前往 设置 → 应用 → Moze → 安装未知应用。'));
      }
    }
  }

  // -------------------------------------------------------------- helpers

  void _notice(String message) {
    if (!mounted) return;
    ScaffoldMessenger.maybeOf(context)
        ?.showSnackBar(SnackBar(content: Text(message)));
  }

  Widget _kv(BuildContext context, String key, String value,
      {bool mono = false}) {
    return Padding(
      padding: const EdgeInsets.only(top: 4),
      child: SettingsDetail(
        key,
        MozeSelectableText(value,
            style: Theme.of(context).textTheme.bodySmall?.copyWith(
                fontFamily: mono ? 'monospace' : null)),
      ),
    );
  }

  Widget _section(BuildContext context, String title,
      {String? subtitle, required List<Widget> children}) {
    return Padding(
      padding: const EdgeInsets.only(bottom: 18),
      child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(4, 0, 4, 6),
          child:
              Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            MozeSectionHeader(title),
            if (subtitle != null)
              Padding(
                padding: const EdgeInsets.only(top: 4),
                child: Text(subtitle,
                    style: Theme.of(context).textTheme.bodySmall?.copyWith(
                        color: Theme.of(context).colorScheme.onSurfaceVariant)),
              ),
          ]),
        ),
        SettingsGroup(
          child: Padding(
            padding: const EdgeInsets.all(MozeStyle.inset),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: children,
            ),
          ),
        ),
      ]),
    );
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Scaffold(
      appBar: AppBar(
        title: Text(_t(context, 'Terminal & CLI', '终端与 CLI')),
        actions: [
          IconButton(
            key: const ValueKey('cli-refresh'),
            tooltip: _t(context, 'Refresh', '刷新'),
            onPressed: _loading ? null : () => unawaited(_load()),
            icon: const AppIcon(Icons.refresh),
          ),
        ],
      ),
      body: _loading
          ? const Center(child: CircularProgressIndicator())
          : RefreshIndicator(
              onRefresh: _load,
              child: SettingsPaneList(
                children: [
                  if (_loadError != null)
                    Card(
                      color: theme.colorScheme.errorContainer,
                      elevation: 0,
                      child: Padding(
                        padding: const EdgeInsets.all(14),
                        child: Row(children: [
                          AppIcon(Icons.error_outline,
                              color: theme.colorScheme.onErrorContainer),
                          const SizedBox(width: 10),
                          Expanded(
                            child: Text(_loadError!,
                                style: TextStyle(
                                    color: theme.colorScheme.onErrorContainer)),
                          ),
                        ]),
                      ),
                    ),
                  SettingsActionLine(
                    threshold: 284,
                    content: FilledButton.icon(
                            key: const ValueKey('interactive-shell'),
                            onPressed: () => _session(),
                            icon: const AppIcon(Icons.terminal),
                            label: Text(InteractiveTerminal.countOf(context) ==
                                    0
                                ? _t(context, 'Open shell', '交互终端')
                                : _t(
                                    context,
                                    'Resume · ${InteractiveTerminal.countOf(context)}',
                                    '返回终端 · ${InteractiveTerminal.countOf(context)}'))),
                    action: FilledButton.tonalIcon(
                        key: const ValueKey('npm-manager'),
                        onPressed: _npm,
                        icon: const AppIcon(Icons.inventory_2_outlined),
                        label: const Text('npm')),
                  ),
                  Padding(
                      padding: const EdgeInsets.fromLTRB(6, 10, 6, 16),
                      child: Text(
                          _t(
                              context,
                              'Commands use Moze permissions and can access files and the network. Only run trusted code.',
                              '命令使用 Moze 权限，不需要 root。可读写应用文件并联网，请只运行可信代码。'),
                          style: theme.textTheme.bodySmall)),
                  _inventory(context),
                  _bundledSection(context),
                  _updateSection(context),
                  _terminalSection(context),
                  _toolsSection(context),
                ],
              ),
            ),
    );
  }

  // The terminal itself is split out so the page body stays readable.
  Widget _terminalSection(BuildContext context) {
    final theme = Theme.of(context);
    final limits = _limits;
    // Always include whatever value is selected, otherwise the dropdown would
    // assert because its value is not among the items.
    final timeoutChoices = <int>{
      10000,
      30000,
      60000,
      120000,
      if (_timeoutMs != null) _timeoutMs!,
      if ((limits['defaultTimeoutMs'] as num?) != null)
        (limits['defaultTimeoutMs'] as num).toInt(),
    }.toList()
      ..sort();
    final selectedTimeout = (_timeoutMs ?? timeoutChoices.first).clamp(
        (limits['minTimeoutMs'] as num?)?.toInt() ?? 1000,
        (limits['maxTimeoutMs'] as num?)?.toInt() ?? 180000);
    return _section(
      context,
      _t(context, 'Terminal', '终端'),
      subtitle: _t(
        context,
        'Runs in the folder below. No shell is involved unless you type sh -c yourself.',
        '在下方目录中运行。除非你显式写 sh -c，否则不会经过 shell。',
      ),
      children: [
        if (_runError != null) ...[
          Text(_runError!,
              style: TextStyle(color: Theme.of(context).colorScheme.error)),
          const SizedBox(height: 8),
        ],
        if (_running)
          Padding(
            padding: const EdgeInsets.only(bottom: 8),
            child: Row(children: [
              const SizedBox(
                  width: 16,
                  height: 16,
                  child: CircularProgressIndicator(strokeWidth: 2)),
              const SizedBox(width: 10),
              Expanded(
                child: Text(_t(context, 'Running…', '正在运行…'),
                    style: Theme.of(context).textTheme.bodySmall),
              ),
            ]),
          ),
        DropdownButtonFormField<String>(
          key: const ValueKey('cli-cwd'),
          initialValue: _cwd,
          // Long sandbox paths must ellipsize inside the field, not overflow it.
          isExpanded: true,
          decoration: InputDecoration(
            labelText: _t(context, 'Working directory', '工作目录'),
            isDense: true,
          ),
          items: [
            for (final dir in _workDirs)
              DropdownMenuItem<String>(
                value: dir['path'] as String?,
                child: Text(
                  '${dir['label']} · ${dir['path']}',
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: theme.textTheme.bodySmall,
                ),
              ),
          ],
          onChanged: _running
              ? null
              : (value) {
                  setState(() => _cwd = value);
                  unawaited(_scan());
                },
        ),
        const SizedBox(height: 10),
        SettingsActionLine(
          threshold: 260,
          content: TextField(
              key: const ValueKey('cli-command'),
              controller: _command,
              focusNode: _commandFocus,
              enabled: !_running,
              autocorrect: false,
              enableSuggestions: false,
              style: const TextStyle(fontFamily: 'monospace'),
              decoration: InputDecoration(
                labelText: _t(context, 'Command', '命令'),
                hintText: 'node --version',
                isDense: true,
                border: const OutlineInputBorder(),
              ),
              onSubmitted: (_) => unawaited(_run()),
            ),
          action: _running
            ? FilledButton.tonalIcon(
              key: const ValueKey('cli-cancel'),
              onPressed: () => unawaited(_cancel()),
              icon: const AppIcon(Icons.stop, size: 18),
              label: Text(_t(context, 'Stop', '停止')),
            )
            : FilledButton.icon(
              key: const ValueKey('cli-run'),
              onPressed: _running ? null : () => unawaited(_run()),
              icon: const AppIcon(Icons.play_arrow, size: 18),
              label: Text(_t(context, 'Run', '运行')),
            ),
        ),
        const SizedBox(height: 10),
        SettingsActionLine(
          threshold: 310,
          content: DropdownButtonFormField<int>(
              key: const ValueKey('cli-timeout'),
              initialValue: selectedTimeout,
              isExpanded: true,
              decoration: InputDecoration(
                labelText: _t(context, 'Timeout', '超时'),
                isDense: true,
              ),
              items: [
                for (final ms in timeoutChoices)
                  DropdownMenuItem<int>(
                    value: ms,
                    child: Text('${(ms / 1000).round()}s'),
                  ),
              ],
              onChanged: _running
                  ? null
                  : (value) => setState(() => _timeoutMs = value),
            ),
          action: _history.isNotEmpty
            ? TextButton.icon(
              key: const ValueKey('cli-clear-history'),
              onPressed: () => unawaited(_clearHistory()),
              icon: const AppIcon(Icons.delete_outline, size: 18),
              label: Text(_t(context, 'Clear history', '清空历史')),
            ) : const SizedBox.shrink(),
        ),
        if (_lastResult != null) ...[
          const SizedBox(height: 12),
          _resultView(context, _lastResult!),
        ],
        if (_history.isNotEmpty) ...[
          const SizedBox(height: 12),
          Text(_t(context, 'Recent commands (memory only)', '最近命令（仅内存）'),
              style: theme.textTheme.labelLarge),
          const SizedBox(height: 4),
          MozeSearchField(
            controller: _search,
            hint: _t(context, 'Search command history', '搜索命令历史'),
            onChanged: (_) => setState(() {}),
          ),
          Column(children: [
            for (final entry in _history.where((e) => e['command']
                .toString()
                .toLowerCase()
                .contains(_search.text.trim().toLowerCase())))
              ListTile(
                dense: true,
                contentPadding: EdgeInsets.zero,
                leading: AppIcon(
                  entry['cancelled'] == true
                      ? Icons.stop_circle_outlined
                      : entry['timedOut'] == true
                          ? Icons.timer_off_outlined
                          : (entry['exitCode'] as num?)?.toInt() == 0
                              ? Icons.check_circle_outline
                              : Icons.error_outline,
                  size: 20,
                ),
                title: Text(
                  (entry['command'] as String? ?? '').trim(),
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: const TextStyle(fontFamily: 'monospace', fontSize: 12),
                ),
                subtitle: Text(
                  _t(
                    context,
                    'exit ${entry['exitCode'] ?? '?'} · ${entry['durationMs'] ?? 0} ms · ${_stamp((entry['finishedAt'] as num?)?.toInt() ?? 0)}',
                    '退出码 ${entry['exitCode'] ?? '?'} · ${entry['durationMs'] ?? 0} 毫秒 · ${_stamp((entry['finishedAt'] as num?)?.toInt() ?? 0)}',
                  ),
                  style: theme.textTheme.bodySmall,
                ),
                onTap: _running
                    ? null
                    : () {
                        _command.text = entry['command'] as String? ?? '';
                        _commandFocus.requestFocus();
                        setState(() {});
                      },
              ),
          ]),
        ],
      ],
    );
  }

  Widget _resultView(BuildContext context, _Map result) {
    final theme = Theme.of(context);
    final cancelled = result['cancelled'] == true;
    final timedOut = result['timedOut'] == true;
    final exitCode = (result['exitCode'] as num?)?.toInt();
    final stdout = result['stdout'] as String? ?? '';
    final stderr = result['stderr'] as String? ?? '';
    final status = cancelled
        ? _t(context, 'Stopped', '已停止')
        : timedOut
            ? _t(context, 'Timed out', '已超时')
            : exitCode == 0
                ? _t(context, 'Exit 0', '退出码 0')
                : _t(context, 'Exit $exitCode', '退出码 $exitCode');
    final color = cancelled || timedOut || exitCode != 0
        ? theme.colorScheme.error
        : theme.colorScheme.primary;
    return Container(
      key: const ValueKey('cli-result'),
      width: double.infinity,
      decoration: ShapeDecoration(
        color: SurfaceLevel.block.colorOf(theme.colorScheme),
        shape: AppShape.md,
      ),
      padding: const EdgeInsets.all(12),
      child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        Row(children: [
          Expanded(
            child: Text(status,
                style: theme.textTheme.labelLarge?.copyWith(color: color)),
          ),
          Text(
            '${result['durationMs'] ?? 0} ms',
            style: theme.textTheme.bodySmall,
          ),
        ]),
        if ((result['resolved'] as String?)?.isNotEmpty == true)
          Padding(
            padding: const EdgeInsets.only(top: 2),
            child: Text(result['resolved'] as String,
                style: theme.textTheme.bodySmall
                    ?.copyWith(color: theme.colorScheme.onSurfaceVariant)),
          ),
        if (stdout.isNotEmpty) ...[
          const SizedBox(height: 8),
          MozeSelectableText(
            stdout,
            key: const ValueKey('cli-stdout'),
            style: const TextStyle(fontFamily: 'monospace', fontSize: 12),
          ),
        ],
        if (stderr.isNotEmpty) ...[
          const SizedBox(height: 8),
          MozeSelectableText(
            stderr,
            key: const ValueKey('cli-stderr'),
            style: TextStyle(
                fontFamily: 'monospace',
                fontSize: 12,
                color: theme.colorScheme.error),
          ),
        ],
        if (stdout.isEmpty && stderr.isEmpty)
          Padding(
            padding: const EdgeInsets.only(top: 8),
            child: Text(_t(context, 'No output.', '没有输出。'),
                style: theme.textTheme.bodySmall),
          ),
        if (result['truncated'] == true)
          Padding(
            padding: const EdgeInsets.only(top: 8),
            child: Text(
              _t(
                  context,
                  'Output was cut at the size limit; the command kept running.',
                  '输出达到大小上限已被截断；命令仍继续运行。'),
              style: theme.textTheme.bodySmall,
            ),
          ),
      ]),
    );
  }

  Widget _bundledSection(BuildContext context) {
    final theme = Theme.of(context);
    return _section(
      context,
      _t(context, 'Bundled CLIs (APK-managed)', '内置 CLI（随 APK 管理）'),
      subtitle: _t(
        context,
        'Bundled versions follow app updates. '
            'Opening this page probes them with --version.',
        '内置工具随应用升级。'
            '打开此页时通过 --version 核实版本。',
      ),
      children: [
        for (final item in _bundled)
          ListTile(
            dense: true,
            contentPadding: EdgeInsets.zero,
            leading: AppIcon(
              item['available'] == true
                  ? Icons.terminal_outlined
                  : Icons.help_outline,
              size: 20,
            ),
            title:
                Text(item['label'] as String? ?? item['id'] as String? ?? ''),
            subtitle: Text(
              item['available'] == true
                  ? '${item['version']}'
                  : _t(context, 'not bundled in this APK', '此 APK 未内置'),
              style: MozeStyle.metadata(context).copyWith(fontFamily: 'monospace'),
            ),
            trailing: Text(_t(context, 'APK', '随 APK'),
                style: MozeStyle.metadata(context)),
          ),
        if (_optionalCliTerminalOnly)
          Padding(
            padding: const EdgeInsets.only(top: 4, bottom: 8),
            child: Text(_t(context,
                'Install optional CLI tools in this terminal yourself. Installed packages are listed below. Native or sandbox-dependent engines may need a supported Android build or a paired computer.',
                '可在此终端自行安装所需 CLI，并在下方查看。依赖原生程序或隔离的工具可能需要受支持的 Android 构建，或在已配对电脑运行。')),
          ),
        const SizedBox(height: 4),
        Text(
          _t(
            context,
            'Update channel: install a newer Moze APK (same package, same signer). '
                'The app never downloads an APK by itself.',
            '更新方式：安装更新的 Moze APK（同包名、同签名）。应用不会自行下载 APK。',
          ),
          style: theme.textTheme.bodySmall
              ?.copyWith(color: theme.colorScheme.onSurfaceVariant),
        ),
      ],
    );
  }

  Widget _updateSection(BuildContext context) {
    final theme = Theme.of(context);
    final version = _app['versionName'] as String? ?? '—';
    final code = (_app['versionCode'] as num?)?.toInt();
    final signers =
        (_app['shortSigner'] as List?)?.whereType<String>().toList() ??
            const <String>[];
    return _section(
      context,
      _t(context, 'App update', '应用更新'),
      subtitle: _t(
        context,
        'Choose an APK you already downloaded. It is verified here (package, signer, newer version code) '
            'and only then handed to Android\'s installer.',
        '选择你已下载好的 APK：先在本机校验（包名、签名、更高版本号），通过后才交给 Android 系统安装器。',
      ),
      children: [
        _kv(context, _t(context, 'Installed', '当前版本'),
            '$version${code == null ? '' : ' ($code)'}',
            mono: true),
        _kv(context, _t(context, 'Signer SHA-256', '签名 SHA-256'),
            signers.isEmpty ? '—' : signers.join(', '),
            mono: true),
        if (!_canInstallPackages)
          Padding(
            padding: const EdgeInsets.only(top: 8),
            child: Text(
              _t(
                  context,
                  'Android has not allowed this app to open the package installer yet.',
                  'Android 尚未允许本应用打开系统安装器。'),
              style: theme.textTheme.bodySmall
                  ?.copyWith(color: theme.colorScheme.error),
            ),
          ),
        if (_updateError != null)
          Padding(
            padding: const EdgeInsets.only(top: 8),
            child: Text(_updateError!,
                style: TextStyle(color: theme.colorScheme.error)),
          ),
        if (_candidate != null && _updateError == null)
          Padding(
            padding: const EdgeInsets.only(top: 8),
            child: Text(
              _t(context, 'A verified APK is ready to install.',
                  '已校验的 APK 可以安装。'),
              style: theme.textTheme.bodySmall,
            ),
          ),
        const SizedBox(height: 10),
        Wrap(spacing: 10, runSpacing: 6, children: [
          FilledButton.tonalIcon(
            key: const ValueKey('cli-pick-apk'),
            onPressed: _busyUpdate ? null : () => unawaited(_pickApk()),
            icon: _busyUpdate
                ? const SizedBox(
                    width: 16,
                    height: 16,
                    child: CircularProgressIndicator(strokeWidth: 2))
                : const AppIcon(Icons.system_update_alt, size: 18),
            label: Text(_t(context, 'Choose local APK…', '选择本地 APK…')),
          ),
          if (!_canInstallPackages)
            TextButton(
              key: const ValueKey('cli-install-settings'),
              onPressed: () => unawaited(_showInstallPermission()),
              child: Text(_t(context, 'Allow installation', '允许安装')),
            ),
        ]),
      ],
    );
  }

  Widget _toolsSection(BuildContext context) {
    final theme = Theme.of(context);
    return _section(
      context,
      _t(context, 'Local JS CLIs', '本地 JS CLI'),
      subtitle: _t(
        context,
        'Install a .js/.mjs/.cjs file you choose. It is copied into this app\'s private folder, '
            'its SHA-256 is recorded, and it runs with the bundled Node by name — e.g. typing "my-tool --help" below.',
        '安装你选择的 .js/.mjs/.cjs 文件：复制到本应用私有目录并记录 SHA-256，之后用内置 Node 按名称运行，例如在下方输入 “my-tool --help”。',
      ),
      children: [
        if (_toolError != null)
          Padding(
            padding: const EdgeInsets.only(bottom: 8),
            child: Text(_toolError!,
                style: TextStyle(color: theme.colorScheme.error)),
          ),
        if (_tools.isEmpty)
          Padding(
            padding: const EdgeInsets.symmetric(vertical: 6),
            child: Text(
                _t(context, 'No local CLI installed yet.', '尚未安装本地 CLI。'),
                style: theme.textTheme.bodySmall),
          ),
        for (final tool in _tools)
          SettingsActionLine(
            threshold: 414,
            content: MozeSettingRow(
              icon: Icons.terminal,
              title: tool['name'] as String? ?? '',
              subtitle:
              'SHA-256 ${tool['shortSha256'] ?? ''} · ${_bytesLabel((tool['bytes'] as num?)?.toInt() ?? 0)}'
              '${(tool['installedAt'] as num?)?.toInt() != null ? ' · ${_stamp((tool['installedAt'] as num).toInt())}' : ''}',
            ),
            action: Wrap(alignment: WrapAlignment.end, children: [
              IconButton(
                key: ValueKey('cli-run-${tool['name']}'),
                tooltip: _t(context, 'Put in command line', '填入命令行'),
                onPressed: _running
                    ? null
                    : () {
                        final name = tool['name'] as String? ?? '';
                        _command.text = name;
                        _commandFocus.requestFocus();
                        setState(() {});
                      },
                icon: const AppIcon(Icons.keyboard_return, size: 20),
              ),
              IconButton(
                key: ValueKey('cli-update-${tool['name']}'),
                tooltip: _t(context, 'Update from file', '从文件更新'),
                onPressed: _busyTools
                    ? null
                    : () => unawaited(
                        _pickScript(replaceName: tool['name'] as String?)),
                icon: const AppIcon(Icons.upgrade, size: 20),
              ),
              IconButton(
                key: ValueKey('cli-remove-${tool['name']}'),
                tooltip: _t(context, 'Remove', '移除'),
                onPressed: _busyTools ? null : () => unawaited(_remove(tool)),
                icon: const AppIcon(Icons.delete_outline, size: 20),
              ),
            ]),
          ),
        const SizedBox(height: 10),
        FilledButton.icon(
          key: const ValueKey('cli-install-script'),
          onPressed: _busyTools ? null : () => unawaited(_pickScript()),
          icon: _busyTools
              ? const SizedBox(
                  width: 16,
                  height: 16,
                  child: CircularProgressIndicator(strokeWidth: 2))
              : const AppIcon(Icons.add, size: 18),
          label: Text(_t(context, 'Install JS CLI…', '安装 JS CLI…')),
        ),
        const SizedBox(height: 6),
        Text(
          _t(
            context,
            'This file picker installs single scripts. Use npm above for packages with dependencies.',
            '此入口导入单文件脚本。安装带依赖的软件包请用上方的 npm。',
          ),
          style: theme.textTheme.bodySmall
              ?.copyWith(color: theme.colorScheme.onSurfaceVariant),
        ),
      ],
    );
  }
}
