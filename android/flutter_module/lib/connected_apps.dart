part of 'main.dart';

typedef _AppRecord = Map<String, dynamic>;
_AppRecord _appMap(Object? value) =>
    value is Map ? Map<String, dynamic>.from(value) : {};
List<_AppRecord> _appRows(Object? value) =>
    value is List ? value.whereType<Map>().map(_appMap).toList() : [];
List<String> _appStrings(Object? value) =>
    value is List ? value.whereType<String>().toList() : [];
String _appText(Object? value) => value is String ? value : '';

class _AppFailure implements Exception {
  const _AppFailure(this.code);
  final String code;
}

Future<_AppRecord> _appAction(String operation,
    [_AppRecord data = const {}]) async {
  try {
    final result = await _native.invokeMethod<String>('connectedAppsAction', {
      'operation': operation,
      'arguments': jsonEncode(data),
    });
    final reply = _appMap(jsonDecode(result ?? '{}'));
    if (reply['ok'] != true) throw _AppFailure(_appText(reply['code']));
    if (reply['opened'] == false) throw const _AppFailure('browser');
    return _appMap(reply['data']);
  } on _AppFailure {
    rethrow;
  } catch (_) {
    throw const _AppFailure('unavailable');
  }
}

String _connectionError(BuildContext context, Object error) {
  String l(String en, String zh) => _text(context, en, zh);
  return switch (error is _AppFailure ? error.code : '') {
    'denied' => l('Owner access on this device is required.', '需要此设备的所有者权限。'),
    'browser' => l('Could not open the system browser.', '无法打开系统浏览器。'),
    'conflict' => l(
        'The account or name is already in use. Try a different alias.',
        '账号或名称已在使用，请换一个别名。'),
    'not_found' =>
      l('This connection no longer exists. Refresh the list.', '此连接已不存在，请刷新。'),
    'invalid' => l('Check the fields and try again.', '请检查填写内容。'),
    'mcp_target_changed' => l(
        'Saved secrets cannot move to another endpoint. Add it as a new server or re-enter the credentials.',
        '已保存的凭据不能迁移到其他目标。请另建服务器，或重新输入凭据。'),
    'managed_policy' =>
      l('The server policy does not allow this connection.', '服务器策略不允许此连接。'),
    _ => l('The local server or provider could not complete this request.',
        '本机服务或服务商暂时无法完成请求。'),
  };
}

// Same project-key destination as upstream src/components/keys/key-catalog.ts.
const _composioProjectKeyUrl =
    'https://dashboard.composio.dev/~/project/settings/api-keys';

/// Keeps the current Flutter route and any unsaved input. The shared native URL
/// opener only receives this literal HTTPS destination, never a key or form state.
class _ComposioProjectKeyLink extends StatefulWidget {
  const _ComposioProjectKeyLink({required this.location});
  final String location;
  @override
  State<_ComposioProjectKeyLink> createState() =>
      _ComposioProjectKeyLinkState();
}

class _ComposioProjectKeyLinkState extends State<_ComposioProjectKeyLink> {
  bool _opening = false;
  bool _failed = false;

  Future<void> _open() async {
    if (_opening) return;
    setState(() {
      _opening = true;
      _failed = false;
    });
    var failed = false;
    try {
      await _native.invokeMethod<void>(
          'openExternalUrl', {'url': _composioProjectKeyUrl});
    } on PlatformException {
      failed = true;
    } on MissingPluginException {
      failed = true;
    } finally {
      if (mounted) {
        setState(() {
          _opening = false;
          _failed = failed;
        });
      }
    }
  }

  @override
  Widget build(BuildContext context) => Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          TextButton.icon(
            key: ValueKey('composio-key-link-${widget.location}'),
            onPressed: _opening ? null : _open,
            icon: const Icon(Icons.open_in_new, size: 18),
            label: Text(_text(context, 'Get a Composio project API key',
                '获取 Composio 项目 API 密钥')),
          ),
          if (_failed)
            Semantics(
                liveRegion: true,
                child: Text(_text(context,
                    'Could not open the browser. Try again.', '无法打开浏览器，请重试。'))),
        ],
      );
}

bool _appConnected(_AppRecord item) {
  final accounts = _appRows(item['accounts']);
  return accounts.isEmpty
      ? item['connected'] == true
      : accounts.any((a) => _appText(a['status']).toUpperCase() == 'ACTIVE');
}

bool _appPending(_AppRecord item) =>
    item['pending'] == true ||
    _appRows(item['accounts']).any((a) => const [
          'INITIATED',
          'INITIALIZING',
          'PENDING'
        ].contains(_appText(a['status']).toUpperCase()));
bool _isMcpConnected(_AppRecord item) =>
    item['enabled'] == true && item['auth'] != 'needs-sign-in';
bool _sameMcpUrl(Object? value, String target) =>
    value == target || value == '$target/';

const _hostedApps = <String, (String, String, bool)>{
  'whop': ('Whop', 'https://mcp.whop.com/mcp', false),
  'agentcard': ('Agentcard', 'https://mcp.agentcard.sh/mcp', false),
  'agentmail': ('AgentMail', 'https://mcp.agentmail.to/mcp', false),
  'vapi': ('Vapi', 'https://mcp.vapi.ai/mcp', true),
  'telnyx': ('Telnyx', 'https://api.telnyx.com/v2/mcp', true),
  'agentphone': ('AgentPhone', 'https://mcp.agentphone.ai/mcp', false),
  'bubblav': ('BubblaV', 'https://www.bubblav.com/mcp', false),
  'higgsfield': ('Higgsfield', 'https://mcp.higgsfield.ai/mcp', false),
};
const _directApps = <String, (String, String, String, IconData)>{
  'github': ('GitHub sign-in', 'GitHub 登录', 'GitHub CLI / Token', Icons.code),
  'email': ('Email', '邮箱', 'IMAP / SMTP', Icons.mail_outline),
  'x': ('X', 'X', 'treg', Icons.forum_outlined),
  'postiz': ('Postiz', 'Postiz', 'MCP / OAuth', Icons.calendar_month_outlined),
};
typedef _AppField = (String, String, bool, bool);

bool _isChineseUi(BuildContext context) => Localizations.localeOf(context)
    .languageCode
    .toLowerCase()
    .startsWith('zh');

String _localizedAppCategory(BuildContext context, String raw) {
  if (!_isChineseUi(context)) return raw;
  return switch (raw.trim().toLowerCase()) {
    'communication' => '沟通',
    'developer tools' || 'developer tool' || 'developer' => '开发者工具',
    'productivity' => '效率',
    'files' || 'file storage' || 'storage' => '文件',
    'analytics' => '分析',
    'social' || 'social media' => '社交',
    'automation' => '自动化',
    'sales and crm' || 'sales & crm' || 'sales' || 'crm' => '销售与客户管理',
    'design' => '设计',
    'finance' || 'payments' => '财务',
    'marketing' => '营销',
    'project management' => '项目管理',
    'customer support' || 'support' => '客户支持',
    'ecommerce' || 'e-commerce' => '电商',
    'hr' || 'human resources' => '人力资源',
    'ai' || 'artificial intelligence' => '人工智能',
    'advertising' => '广告',
    'education' => '教育',
    'legal' => '法务',
    'security' => '安全',
    'travel' => '旅行',
    'media' => '媒体',
    _ => raw,
  };
}

String _localizedAppBlurb(BuildContext context, String slug, String raw) {
  if (!_isChineseUi(context)) return raw;
  final known = switch (slug.trim().toLowerCase()) {
    'slack' => '在频道发布动态并读取消息',
    'github' => '议题、拉取请求与代码',
    'gmail' => '读取和发送邮件',
    'googlecalendar' => '读取和创建日程',
    'googlesheets' => '读取和更新表格',
    'googledocs' => '读取和编辑文档',
    'googledrive' => '浏览和管理文件',
    'notion' => '页面与数据库',
    'linear' => '议题与项目跟踪',
    'sentry' => '错误与告警',
    'posthog' => '分析、功能开关与实验',
    'discord' => '消息与频道',
    'twitter' => '在 X 上发布和阅读',
    'reddit' => '浏览和发帖',
    'zapier' => '连接 9,000+ 款应用',
    'hubspot' => '搜索与更新 CRM',
    'salesforce' => 'CRM 记录与报表',
    'jira' => '议题与迭代',
    'asana' => '任务与项目',
    'trello' => '看板与卡片',
    'dropbox' => '文件与文件夹',
    'airtable' => '数据表与记录',
    'figma' => '文件与评论',
    'stripe' => '支付与客户',
    _ => null,
  };
  if (known != null) return known;
  final fallback = raw.trim();
  if (fallback.isEmpty ||
      fallback == 'Connect this app so your bot can continue') {
    return '连接此应用后即可让助手继续处理';
  }
  return fallback;
}

/// Uses the design system row/group components, not a browser or DOM view.
class ConnectedAppsPage extends StatefulWidget {
  const ConnectedAppsPage({super.key});
  @override
  State<ConnectedAppsPage> createState() => _ConnectedAppsPageState();
}

class _ConnectedAppsPageState extends State<ConnectedAppsPage>
    with WidgetsBindingObserver {
  var _section = 0;
  var _category = '';
  var _query = '';
  var _connected = false;
  var _loading = true;
  final _AppRecord _direct = {};
  var _refreshing = false;
  var _savingMcp = false;
  var _results = 40;
  var _updated = false;
  _AppRecord _catalog = {}, _inventory = {}, _servers = {}, _keys = {};
  Object? _problem;
  String l(String en, String zh) => _text(context, en, zh);
  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    unawaited(_load());
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    super.dispose();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed && mounted) unawaited(_load());
  }

  Future<void> _load() async {
    if (_refreshing) return;
    _refreshing = true;
    Object? fail;
    Future<void> read(String op, void Function(_AppRecord) receive) async {
      try {
        final data = await _appAction(op);
        if (mounted) setState(() => receive(data));
      } catch (error) {
        fail ??= error;
      }
    }

    await Future.wait([
      read('catalog', (data) {
        _catalog = data;
      }),
      read('inventory', (data) {
        _inventory = data;
      }),
      read('mcpServers', (data) {
        _servers = data;
      }),
      read('keys', (data) {
        _keys = data;
      }),
      for (final id in _directApps.keys)
        read(id, (data) {
          _direct[id] = data;
        }),
    ]);
    _refreshing = false;
    if (mounted) {
      setState(() {
        _loading = false;
        _updated = true;
        _problem = fail;
      });
    }
  }

  Future<void> _claude(String name, bool value) async {
    if (_savingMcp) return;
    final feature = name == 'claudeMcp' ? 'claudeUserMcp' : 'claudeUserSkills';
    if (value &&
        !await _appConfirm(
            context,
            l('Use settings from this device?', '使用此设备的 Claude Code 设置？'),
            l('This lets eligible Claude assistants use entries from your local Claude Code profile. Existing per-assistant restrictions still apply.',
                '符合条件的 Claude 助手将使用本机 Claude Code 配置中的项目；仍遵守逐助手的访问限制。'))) {
      return;
    }
    if (!mounted || _savingMcp) return;
    setState(() => _savingMcp = true);
    try {
      final result = await _appAction(name, {'features.$feature': value});
      if (_appMap(result['features'])[feature] != value) {
        throw const _AppFailure('unavailable');
      }
      if (mounted) {
        setState(() {
          _keys = result;
          _problem = null;
        });
      }
    } catch (error) {
      if (mounted) setState(() => _problem = error);
    } finally {
      if (mounted) setState(() => _savingMcp = false);
    }
  }

  Future<void> _importMcp() async {
    if (_savingMcp) return;
    final value = await _appForm(context, l('Import MCP servers', '导入 MCP 服务器'),
        [(l('JSON configuration', 'JSON 配置'), '', false, true)]);
    if (value == null || !mounted) return;
    final json = value.single;
    List<String> names;
    try {
      final parsed = _appMap(jsonDecode(json));
      final entries = parsed['mcpServers'];
      names = entries is Map
          ? _appMap(entries).keys.toList()
          : (parsed['command'] is String || parsed['url'] is String)
              ? [_appText(parsed['name'])]
              : parsed.keys.toList();
      if (names.isEmpty ||
          names.length > 64 ||
          names.any((name) => name.isEmpty || name.length > 96)) {
        throw const _AppFailure('invalid');
      }
    } catch (error) {
      setState(() => _problem = const _AppFailure('invalid'));
      return;
    }
    final list = names.take(12).join(' · ');
    if (!await _appConfirm(
        context,
        l('Import ${names.length} disabled servers?',
            '导入 ${names.length} 个停用的服务器？'),
        '$list${names.length > 12 ? ' …' : ''}\n\n${l('Nothing runs until you test or enable it yourself. Existing names are not overwritten.', '导入后不会自动运行。请自行检查或启用；已有同名配置不会被覆盖。')}')) {
      return;
    }
    if (!mounted || _savingMcp) return;
    setState(() => _savingMcp = true);
    try {
      await _appAction('mcpImport', {'json': json});
      await _load();
    } catch (error) {
      if (mounted) setState(() => _problem = error);
    } finally {
      if (mounted) setState(() => _savingMcp = false);
    }
  }

  List<_AppRecord> get servers => _appRows(_servers['servers']);
  _AppRecord get inventory => _appMap(_inventory['services']);
  bool get configured =>
      _catalog['configured'] == true &&
      _inventory['credentialStore'] != 'unavailable';
  bool _directConnected(String id) {
    final p = _appMap(_direct[id]);
    return id == 'x'
        ? p['using'] != null
        : ['signed-in', 'connected'].contains(p['state']);
  }

  List<_AppRecord> get catalog => _appRows(_catalog['cards'])
      .where((a) => _appText(a['slug']).isNotEmpty)
      .toList();
  void push(Widget child) {
    unawaited(Navigator.of(context)
        .push<void>(MozePageRoute(builder: (_) => child))
        .then((_) {
      if (mounted) unawaited(_load());
    }));
  }

  @override
  Widget build(BuildContext context) {
    final all = catalog;
    final categories = all
        .expand((x) => _appStrings(x['categories']))
        .toSet()
        .toList()
      ..sort();
    final search = _query.trim().toLowerCase();
    bool matches(String value) =>
        search.isEmpty || value.toLowerCase().contains(search);
    final visible = all.where((a) {
      final slug = _appText(a['slug']);
      return (!_connected || _appConnected(_appMap(inventory[slug]))) &&
          (_category.isEmpty ||
              _appStrings(a['categories']).contains(_category)) &&
          matches('$slug ${a['label']} ${a['blurb']} '
              '${_localizedAppBlurb(context, slug, _appText(a['blurb']))} '
              '${_appStrings(a['categories']).map((c) => _localizedAppCategory(context, c)).join(' ')}');
    }).toList();
    final hosted = _hostedApps.entries
        .where((e) =>
            _category.isEmpty &&
            matches('${e.key} ${e.value.$1}') &&
            (!_connected || servers.any((s) => _hostedConnected(s, e.value))))
        .toList();
    final direct = _directApps.entries
        .where((e) =>
            _category.isEmpty &&
            _appMap(_direct[e.key])['state'] != 'unavailable' &&
            matches('${e.key} ${e.value.$1} ${e.value.$2} ${e.value.$3}') &&
            (!_connected || _directConnected(e.key)))
        .toList();

    return Scaffold(
      appBar: AppBar(title: Text(l('Connected apps', '连接应用')), actions: [
        IconButton(
            key: const ValueKey('apps-refresh'),
            onPressed: _load,
            tooltip: l('Refresh', '刷新'),
            icon: const Icon(Icons.refresh))
      ]),
      body: SafeArea(
        top: false,
        child: Center(
            child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 860),
          child: ListView(
            key: const ValueKey('apps-list'),
            padding: const EdgeInsets.fromLTRB(16, 12, 16, 32),
            children: [
              MozeSectionHeader(defaultTargetPlatform == TargetPlatform.macOS
                  ? l('This Mac', '此 Mac')
                  : l('This phone', '此手机')),
              Wrap(spacing: 8, runSpacing: 6, children: [
                for (final (index, title) in [
                  (0, l('Apps', '应用')),
                  (1, l('MCP servers', 'MCP 服务器')),
                  (2, l('Connection keys', '连接密钥'))
                ])
                  ChoiceChip(
                      key: ValueKey('apps-section-$index'),
                      selected: _section == index,
                      label: Text(title),
                      onSelected: (_) => setState(() => _section = index)),
              ]),
              const SizedBox(height: 12),
              if (_loading) const LinearProgressIndicator(),
              if (_problem != null)
                MozeFeedback(
                    kind: MozeFeedbackKind.error,
                    title: _connectionError(context, _problem!),
                    actionLabel: l('Retry', '重试'),
                    onAction: _load),
              if (_section == 0) ...[
                if (_updated && _catalog.isNotEmpty && !configured)
                  MozeFeedback(
                      kind: MozeFeedbackKind.partial,
                      title: _inventory['credentialStore'] == 'unavailable'
                          ? l('The credential store is unavailable.',
                              '密钥库暂不可用。')
                          : l('Set up a Composio project key to connect catalog apps.',
                              '配置 Composio 项目密钥后可连接目录里的应用。'),
                      actionLabel: l('Connection keys', '连接密钥'),
                      onAction: () => setState(() => _section = 2)),
                if (_updated &&
                    _catalog.isNotEmpty &&
                    !configured &&
                    _inventory['credentialStore'] != 'unavailable')
                  const _ComposioProjectKeyLink(location: 'catalog'),
                if (_appMap(_catalog['pagination'])['complete'] == false ||
                    _inventory['inventoryComplete'] == false)
                  MozeFeedback(
                      kind: MozeFeedbackKind.partial,
                      title: l(
                          'Only part of the provider catalog or inventory is available.',
                          '服务商只返回了部分目录或连接状态。')),
                TextField(
                    key: const ValueKey('apps-search'),
                    onChanged: (q) => setState(() {
                          _query = q;
                          _results = 40;
                        }),
                    decoration: InputDecoration(
                        prefixIcon: const Icon(Icons.search),
                        labelText: l('Search connected apps', '搜索连接应用'))),
                const SizedBox(height: 12),
                Wrap(spacing: 8, runSpacing: 6, children: [
                  FilterChip(
                      label: Text(l('Connected', '已连接')),
                      selected: _connected,
                      onSelected: (x) => setState(() => _connected = x)),
                  ChoiceChip(
                      label: Text(l('All categories', '所有分类')),
                      selected: _category.isEmpty,
                      onSelected: (_) => setState(() => _category = '')),
                  for (final category in categories)
                    ChoiceChip(
                        label: Text(_localizedAppCategory(context, category)),
                        selected: _category == category,
                        onSelected: (_) =>
                            setState(() => _category = category)),
                ]),
                if (visible.isNotEmpty) ...[
                  MozeSectionHeader(connectedLabel(visible.length)),
                  SettingsGroup(
                      child: Column(children: [
                    for (final a in visible.take(_results)) _catalogRow(a),
                  ])),
                  if (visible.length > _results)
                    TextButton(
                        onPressed: () => setState(() => _results += 40),
                        child: Text(l('Show more', '显示更多'))),
                ],
                if (direct.isNotEmpty) ...[
                  MozeSectionHeader(l('Built-in connections', '内置连接')),
                  SettingsGroup(
                      child: Column(children: [
                    for (final e in direct)
                      MozeSettingRow(
                          key: ValueKey('app-direct-${e.key}'),
                          title: l(e.value.$1, e.value.$2),
                          subtitle: _directConnected(e.key)
                              ? l('Connected', '已连接')
                              : e.value.$3,
                          icon: e.value.$4,
                          onTap: () => push(_ProviderPage(provider: e.key))),
                  ])),
                ],
                if (hosted.isNotEmpty) ...[
                  MozeSectionHeader(l('Hosted MCP', '托管 MCP')),
                  SettingsGroup(
                      child: Column(children: [
                    for (final e in hosted)
                      MozeSettingRow(
                          key: ValueKey('app-hosted-${e.key}'),
                          title: e.value.$1,
                          subtitle:
                              servers.any((s) => _hostedConnected(s, e.value))
                                  ? l('Connected', '已连接')
                                  : 'MCP',
                          icon: Icons.hub_outlined,
                          onTap: () => push(_McpPage(
                              hosted: e.key,
                              initial: servers
                                  .where(
                                      (s) => _sameMcpUrl(s['url'], e.value.$2))
                                  .firstOrNull))),
                  ])),
                ],
                if (!_loading &&
                    visible.isEmpty &&
                    hosted.isEmpty &&
                    direct.isEmpty)
                  MozeFeedback(
                      kind: MozeFeedbackKind.partial,
                      title: l('No matching apps', '没有符合条件的应用')),
              ] else if (_section == 1) ...[
                SettingsGroup(
                    child: Column(children: [
                  MozeSettingRow(
                      key: const ValueKey('apps-mcp-add'),
                      title: l('Add MCP server', '添加 MCP 服务器'),
                      subtitle:
                          l('Use a URL or a local command', '使用 URL 或本地命令'),
                      icon: Icons.add,
                      onTap: () => push(const _McpPage())),
                  MozeSettingRow(
                      key: const ValueKey('apps-mcp-import'),
                      title: l('Import MCP configuration', '导入 MCP 配置'),
                      subtitle: l('Review names from a JSON file or snippet',
                          '核对 JSON 中的服务器名称'),
                      icon: Icons.file_download_outlined,
                      enabled: !_savingMcp,
                      onTap: _importMcp),
                  for (final server in servers)
                    MozeSettingRow(
                        title: _appText(server['name']),
                        subtitle: _isMcpConnected(server)
                            ? l('Enabled', '已启用')
                            : l('Not active', '未启用或未授权'),
                        icon: Icons.dns_outlined,
                        onTap: () => push(_McpPage(initial: server))),
                ])),
                MozeSectionHeader(
                    l('Claude Code on this device', '此设备的 Claude Code')),
                SettingsGroup(
                    child: Column(children: [
                  for (final (op, feature, label) in [
                    (
                      'claudeMcp',
                      'claudeUserMcp',
                      l('Include Claude Code MCP servers',
                          '同时使用 Claude Code MCP 服务器')
                    ),
                    (
                      'claudeSkills',
                      'claudeUserSkills',
                      l('Include Claude Code skills', '同时使用 Claude Code 技能')
                    ),
                  ])
                    SwitchListTile(
                        key: ValueKey('apps-$op'),
                        title: Text(label),
                        value: _appMap(_keys['features'])[feature] == true,
                        onChanged: _savingMcp || !_updated || _keys.isEmpty
                            ? null
                            : (v) => _claude(op, v)),
                ])),
              ] else ...[
                SettingsGroup(
                    child: Column(children: [
                  for (final (id, title, hint) in [
                    ('composio', 'Composio', l('Project API key', '项目 API 密钥')),
                    ('x', 'treg', l('X access key', 'X 访问密钥'))
                  ])
                    MozeSettingRow(
                        key: ValueKey('apps-key-$id'),
                        title: title,
                        subtitle: _appMap(_keys[id == 'x' ? 'treg' : id])[
                                    'configured'] ==
                                true
                            ? l('Configured', '已配置')
                            : hint,
                        icon: Icons.key_outlined,
                        onTap: () => push(
                            _ConnectionKeyPage(service: id, label: title))),
                ])),
              ],
            ],
          ),
        )),
      ),
    );
  }

  String connectedLabel(int length) => _connected
      ? l('Connected · $length', '已连接 · $length')
      : l('App catalog · $length', '应用目录 · $length');

  Widget _catalogRow(_AppRecord card) {
    final slug = _appText(card['slug']);
    final status = _appMap(inventory[slug]);
    final label = _appText(card['label']);
    return MozeSettingRow(
        key: ValueKey('app-card-$slug'),
        title: label.isEmpty ? slug : label,
        icon: _appConnected(status)
            ? Icons.check_circle_outline
            : Icons.apps_outlined,
        subtitle: _appConnected(status)
            ? l('Connected', '已连接')
            : _appPending(status)
                ? l('Waiting for authorization', '等待授权')
                : _localizedAppBlurb(
                    context, slug, _appText(card['blurb'])),
        onTap: () => push(_CatalogAppPage(
            card: card,
            configured: configured,
            mode: _appText(_catalog['mode']),
            inventory: inventory)));
  }
}

bool _hostedConnected(_AppRecord state, (String, String, bool) spec) =>
    _sameMcpUrl(state['url'], spec.$2) &&
    state['enabled'] == true &&
    (spec.$3
        ? _appStrings(state['headerKeys'])
            .any((x) => x.toLowerCase() == 'authorization')
        : state['auth'] == 'signed-in');

String _statusCopy(BuildContext context, String raw) {
  String l(String en, String zh) => _text(context, en, zh);
  return switch (raw.toLowerCase()) {
    'active' ||
    'connected' ||
    'signed-in' ||
    'succeeded' =>
      l('Connected', '已连接'),
    'needs-sign-in' ||
    'invalid' ||
    'expired' ||
    'key-refused' ||
    'failed' =>
      l('Needs attention', '需要重新连接'),
    'pending' ||
    'waiting' ||
    'initiated' ||
    'initializing' ||
    'signing-in' ||
    'installing' =>
      l('Waiting', '等待中'),
    'blocked' || 'taken' || 'unavailable' => l('Unavailable', '不可用'),
    'cancelled' => l('Cancelled', '已取消'),
    _ => l('Not connected', '未连接'),
  };
}

Future<List<String>?> _appForm(
    BuildContext context, String title, List<_AppField> fields,
    {Widget? help}) async {
  final c = [
    for (final (_, value, _, _) in fields) TextEditingController(text: value)
  ];
  final answer = await showDialog<List<String>>(
      context: context,
      builder: (d) => AlertDialog(
            title: Text(title),
            scrollable: true,
            content: SizedBox(
                width: 480,
                child: Column(mainAxisSize: MainAxisSize.min, children: [
                  if (help != null) help,
                  for (var i = 0; i < fields.length; i++)
                    Padding(
                        padding: const EdgeInsets.only(bottom: 10),
                        child: TextField(
                            controller: c[i],
                            obscureText: fields[i].$3,
                            autocorrect: !fields[i].$3,
                            enableSuggestions: !fields[i].$3,
                            maxLines: fields[i].$4 && !fields[i].$3 ? 4 : 1,
                            decoration:
                                InputDecoration(labelText: fields[i].$1))),
                ])),
            actions: [
              TextButton(
                  onPressed: () => Navigator.pop(d),
                  child: Text(_text(d, 'Cancel', '取消'))),
              FilledButton(
                  onPressed: () =>
                      Navigator.pop(d, c.map((x) => x.text.trim()).toList()),
                  child: Text(_text(d, 'Continue', '继续'))),
            ],
          ));
  // The dialog's exit transition still owns its fields until the route settles.
  unawaited(Future<void>.delayed(const Duration(milliseconds: 400), () {
    for (final x in c) {
      x.clear();
      x.dispose();
    }
  }));
  return answer;
}

Future<bool> _appConfirm(
        BuildContext context, String title, String label) async =>
    await showDialog<bool>(
        context: context,
        builder: (d) => AlertDialog(
              title: Text(title),
              content: Text(label),
              actions: [
                TextButton(
                    onPressed: () => Navigator.pop(d, false),
                    child: Text(_text(d, 'Cancel', '取消'))),
                FilledButton(
                    onPressed: () => Navigator.pop(d, true),
                    child: Text(_text(d, 'Confirm', '确认'))),
              ],
            )) ==
    true;

abstract class _ConnectionState<T extends StatefulWidget> extends State<T>
    with WidgetsBindingObserver {
  bool busy = false;
  Object? problem;
  String? notice;
  String l(String en, String zh) => _text(context, en, zh);
  Future<void> refresh();
  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    unawaited(refresh());
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    super.dispose();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed && mounted && !busy) {
      unawaited(refresh());
    }
  }

  Future<void> act(Future<void> Function() task) async {
    if (!mounted || busy) return;
    setState(() {
      busy = true;
      problem = null;
      notice = null;
    });
    try {
      await task();
    } catch (error) {
      problem = error;
    } finally {
      if (mounted) setState(() => busy = false);
    }
  }

  Widget frame(String title, List<Widget> children) => Scaffold(
        appBar: AppBar(title: Text(title), actions: [
          IconButton(
              onPressed: busy ? null : refresh,
              icon: const Icon(Icons.refresh),
              tooltip: l('Refresh', '刷新'))
        ]),
        body: SafeArea(
            top: false,
            child: Center(
                child: ConstrainedBox(
                    constraints: const BoxConstraints(maxWidth: 720),
                    child: ListView(
                      padding: const EdgeInsets.fromLTRB(16, 12, 16, 32),
                      children: [
                        if (busy) const LinearProgressIndicator(),
                        if (problem != null)
                          MozeFeedback(
                              kind: MozeFeedbackKind.error,
                              title: _connectionError(context, problem!)),
                        if (notice != null)
                          MozeFeedback(
                              kind: MozeFeedbackKind.partial, title: notice!),
                        ...children,
                      ],
                    )))),
      );
  Widget row(String title, IconData icon, VoidCallback? onTap,
          {String? subtitle, Key? key}) =>
      MozeSettingRow(
          key: key,
          title: title,
          subtitle: subtitle,
          icon: icon,
          onTap: onTap,
          enabled: !busy && onTap != null);
  Widget group(List<Widget> children) =>
      SettingsGroup(child: Column(children: children));
}

class _ConnectionKeyPage extends StatefulWidget {
  const _ConnectionKeyPage({required this.service, required this.label});
  final String service, label;
  @override
  State<_ConnectionKeyPage> createState() => _ConnectionKeyPageState();
}

class _ConnectionKeyPageState extends _ConnectionState<_ConnectionKeyPage> {
  _AppRecord keys = {};
  String get op => widget.service == 'x' ? 'xKey' : 'composioKey';
  String get field => widget.service == 'x' ? 'treg.key' : 'composio.apiKey';
  String get kind => widget.service == 'x' ? 'treg' : 'composio';
  @override
  Future<void> refresh() => act(() async {
        keys = _appMap((await _appAction('keys'))[kind]);
      });
  Future<void> edit() async {
    final isComposio = widget.service == 'composio';
    final entered = await _appForm(
        context,
        isComposio
            ? l('Composio project API key', 'Composio 项目 API 密钥')
            : l('API key', 'API 密钥'),
        [(l('API key', 'API 密钥'), '', true, false)],
        help: isComposio
            ? const _ComposioProjectKeyLink(location: 'form')
            : null);
    if (!mounted || entered == null || entered.single.isEmpty) return;
    await act(() async {
      keys = _appMap((await _appAction(op, {field: entered.single}))[kind]);
      notice = l('Saved. Connection status comes from the provider.',
          '已保存，连接状态以服务商返回为准。');
    });
  }

  Future<void> remove() async {
    if (await _appConfirm(
            context, l('Remove the key?', '移除密钥？'), widget.label) &&
        mounted) {
      await act(() async {
        keys = _appMap((await _appAction(op, {field: ''}))[kind]);
      });
    }
  }

  @override
  Widget build(BuildContext context) => frame(widget.label, [
        MozeSectionHeader(keys['configured'] == true
            ? l('Configured', '已配置')
            : l('Project credential', '项目凭据')),
        group([
          row(l('Save or replace key', '保存或更换密钥'), Icons.key_outlined, edit,
              key: const ValueKey('apps-key-edit')),
          if (keys['configured'] == true)
            row(l('Remove key', '移除密钥'), Icons.delete_outline, remove),
        ]),
        if (widget.service == 'composio') ...[
          const SizedBox(height: 12),
          const _ComposioProjectKeyLink(location: 'key-page'),
          Text(l(
              'In the Composio dashboard, select your project and open Settings → Project Settings → API Keys. Use a project key, not an organization token.',
              '在 Composio 控制台选中项目，打开 Settings → Project Settings → API Keys。这里用项目密钥，不用组织令牌。')),
        ] else ...[
          const SizedBox(height: 12),
          Text(l(
              'Moze stores the key on this device and never displays it here after saving.',
              '密钥保存在此设备，保存后此处不会显示明文。')),
        ],
      ]);
}

class _CatalogAppPage extends StatefulWidget {
  const _CatalogAppPage(
      {required this.card,
      required this.configured,
      required this.mode,
      required this.inventory});
  final _AppRecord card, inventory;
  final bool configured;
  final String mode;
  @override
  State<_CatalogAppPage> createState() => _CatalogAppPageState();
}

class _CatalogAppPageState extends _ConnectionState<_CatalogAppPage> {
  _AppRecord status = {};
  bool loaded = false;
  late bool _configured = widget.configured;
  Timer? _poll;
  int _ticks = 0;
  String get slug => _appText(widget.card['slug']);
  String get label => _appText(widget.card['label']);
  bool get refused =>
      widget.mode == 'managed' && ['twitter', 'x'].contains(slug);
  @override
  void dispose() {
    _poll?.cancel();
    super.dispose();
  }

  Future<void> read() async {
    final next = await _appAction('service', {'service': slug});
    if (next['credentialStore'] == 'unavailable') {
      throw const _AppFailure('locked');
    }
    status = _appMap(_appMap(next['services'])[slug]);
    if (next['configured'] is bool) _configured = next['configured'] as bool;
    loaded = true;
  }

  @override
  Future<void> refresh() => act(read);
  void _schedule() {
    _ticks = 0;
    _poll?.cancel();
    _poll = Timer.periodic(const Duration(seconds: 3), (t) async {
      if (!mounted || ++_ticks > 40) {
        t.cancel();
        return;
      }
      if (WidgetsBinding.instance.lifecycleState == AppLifecycleState.paused ||
          busy) {
        return;
      }
      await refresh();
      if (_appConnected(status) && !_appPending(status)) t.cancel();
    });
  }

  Future<void> connect({_AppRecord? replace}) async {
    if (replace != null &&
        !await _appConfirm(
            context,
            l('Reconnect this account?', '重新连接此账号？'),
            l('Reconnecting removes only this stopped connection before starting sign-in.',
                '重新连接会移除此失效关联，再开启授权。'))) {
      return;
    }
    if (!mounted) return;
    final prior = _appRows(status['accounts']);
    final initial = replace == null ? '' : _appText(replace['alias']);
    final alias = await _appForm(context, l('Account alias', '账号别名'), [
      (
        prior.isEmpty ? l('Optional label', '可选别名') : l('Unique label', '唯一别名'),
        initial,
        false,
        false
      ),
    ]);
    if (!mounted ||
        alias == null ||
        (prior.length > (replace == null ? 0 : 1) && alias.single.isEmpty)) {
      return;
    }
    await act(() async {
      if (replace != null) {
        await _appAction('revoke', {'service': slug, 'account': replace['id']});
      }
      await _appAction('authorize', {
        'service': slug,
        if (alias.single.isNotEmpty) 'alias': alias.single
      });
      notice = l('Finish sign-in in your browser, then return here.',
          '请在浏览器授权，再返回此页。');
      try {
        await read();
      } finally {
        if (mounted) _schedule();
      }
    });
  }

  Future<void> revoke(_AppRecord account) async {
    final who = _appText(account['alias']).isNotEmpty
        ? _appText(account['alias'])
        : _appText(account['id']);
    if (await _appConfirm(
        context, l('Disconnect this account?', '断开此账号？'), who)) {
      await act(() async {
        await _appAction('revoke', {'service': slug, 'account': account['id']});
        await read();
      });
    }
  }

  Future<void> access() async {
    final available = _appRows(status['accounts'])
        .where((a) => _appText(a['status']).toUpperCase() == 'ACTIVE')
        .toList();
    await Navigator.of(context).push<void>(MozePageRoute(
        builder: (_) => _AppAccessPage(
            slug: slug,
            label: label,
            accounts: available,
            connected: widget.inventory.entries
                .where((e) => _appConnected(_appMap(e.value)))
                .map((e) => e.key)
                .toSet()
              ..add(slug))));
  }

  @override
  Widget build(BuildContext context) => frame(label.isEmpty ? slug : label, [
        Text(_localizedAppBlurb(
            context, slug, _appText(widget.card['blurb']))),
        const SizedBox(height: 12),
        MozeSectionHeader(l('Accounts', '已关联账号')),
        group([
          if (widget.card['noAuth'] == true)
            row(l('No account required', '无需授权账号'), Icons.info_outline, null)
          else if (refused)
            row(
                l('Requires your own X developer app and Composio project',
                    '需自备 X Developer 应用及 Composio 项目'),
                Icons.warning_amber,
                null)
          else if (_configured)
            row(
                _appRows(status['accounts']).isEmpty
                    ? l('Connect', '连接')
                    : l('Add account', '添加账号'),
                Icons.add,
                loaded && problem == null ? () => connect() : null,
                key: const ValueKey('apps-authorize')),
          if (!_configured && widget.card['noAuth'] != true) ...[
            row(l('Set up Composio', '配置 Composio'), Icons.key_outlined,
                () async {
              await Navigator.of(context).push<void>(MozePageRoute(
                  builder: (_) => const _ConnectionKeyPage(
                      service: 'composio', label: 'Composio')));
              if (mounted) await refresh();
            }, key: const ValueKey('apps-composio-setup')),
            const _ComposioProjectKeyLink(location: 'app-setup'),
          ],
          if (_appPending(status))
            row(l('Waiting for authorization', '等待授权'), Icons.hourglass_empty,
                null),
          for (final item in _appRows(status['accounts']))
            row(
                _appText(item['alias']).isEmpty
                    ? _appText(item['id'])
                    : _appText(item['alias']),
                Icons.account_circle_outlined, () async {
              final choice = await showModalBottomSheet<String>(
                  context: context,
                  builder: (d) => SafeArea(
                          child:
                              Column(mainAxisSize: MainAxisSize.min, children: [
                        if (!['ACTIVE', 'PENDING', 'INITIATED', 'INITIALIZING']
                            .contains(_appText(item['status']).toUpperCase()))
                          ListTile(
                              title: Text(l('Reconnect', '重新连接')),
                              onTap: () => Navigator.pop(d, 'reconnect')),
                        ListTile(
                            title: Text(l('Disconnect', '断开连接')),
                            onTap: () => Navigator.pop(d, 'revoke')),
                      ])));
              if (!mounted) return;
              if (choice == 'reconnect') await connect(replace: item);
              if (choice == 'revoke') await revoke(item);
            },
                subtitle: _statusCopy(context, _appText(item['status'])),
                key: ValueKey('apps-account-${item['id']}')),
          if (_appConnected(status) || widget.card['noAuth'] == true)
            row(l('Assistant access', '助手访问权限'),
                Icons.admin_panel_settings_outlined, access,
                key: const ValueKey('apps-assistant-access')),
        ]),
      ]);
}

class _AppAccessPage extends StatefulWidget {
  const _AppAccessPage(
      {required this.slug,
      required this.label,
      this.connected = const {},
      this.accounts = const [],
      this.mcp = false});
  final String slug, label;
  final Set<String> connected;
  final List<_AppRecord> accounts;
  final bool mcp;
  @override
  State<_AppAccessPage> createState() => _AppAccessPageState();
}

class _AppAccessPageState extends _ConnectionState<_AppAccessPage> {
  List<_AppRecord> bots = [];
  List<dynamic> tools = [];
  @override
  Future<void> refresh() => act(() async {
        bots = _appRows((await _appAction('bots'))['bots'])
            .where((b) => b['hidden'] != true)
            .toList();
        if (!widget.mcp) {
          final list =
              _appMap((await _appAction('tools'))['services'])[widget.slug];
          tools = list is List ? list : (_appMap(list)['tools'] as List? ?? []);
        }
      });
  String scope(_AppRecord bot) {
    if (widget.mcp) {
      final raw = bot['mcpServers'];
      return raw == null || _appStrings(raw).contains(widget.slug)
          ? 'write'
          : '';
    }
    if (bot['composio'] == false) return '';
    final checked = bot['connectorTools'];
    if (checked is Map && !checked.containsKey(widget.slug)) return '';
    return bot['connectorScopes'] == null
        ? 'write'
        : _appText(
            _appMap(_appMap(bot['connectorScopes'])['apps'])[widget.slug]);
  }

  Future<void> edit(_AppRecord bot) async {
    final previous = scope(bot);
    final selected =
        _appMap(_appMap(bot['connectorTools'])[widget.slug])['tools'];
    final chosen = _appStrings(selected).toSet();
    var current = previous;
    final priorAccounts = _appMap(_appMap(bot['connectorScopes'])['accounts']);
    final availableAccounts = widget.accounts
        .map((a) => _appText(a['id']))
        .where((a) => a.isNotEmpty)
        .toSet();
    final rawLimit = priorAccounts[widget.slug];
    var limited = rawLimit is List;
    final allowed = limited
        ? _appStrings(rawLimit).where(availableAccounts.contains).toSet()
        : <String>{...availableAccounts};
    var all = selected == null || selected == '*';
    final entries = tools
        .map((v) => v is String
            ? v
            : _appText(_appMap(v)['name'] ?? _appMap(v)['slug']))
        .where((x) => x.isNotEmpty)
        .toSet()
        .toList();
    final title = _appText(bot['name'] ?? bot['title']);
    final saved = await showDialog<bool>(
        context: context,
        builder: (d) => StatefulBuilder(
            builder: (d, set) => AlertDialog(
                  title: Text(title),
                  scrollable: true,
                  content: SizedBox(
                      width: 480,
                      child: Column(mainAxisSize: MainAxisSize.min, children: [
                        for (final (value, label) in [
                          ('', l('No access', '不授权')),
                          if (!widget.mcp) ('read', l('Read only', '仅可读取')),
                          ('write', l('Allow access', '允许访问'))
                        ])
                          ListTile(
                              dense: true,
                              title: Text(label),
                              leading: Icon(current == value
                                  ? Icons.radio_button_checked
                                  : Icons.radio_button_off),
                              onTap: () => set(() => current = value)),
                        if (!widget.mcp &&
                            current.isNotEmpty &&
                            (availableAccounts.length > 1 || limited)) ...[
                          const SizedBox(height: 4),
                          SwitchListTile(
                              key: const ValueKey('apps-limit-accounts'),
                              title: Text(l('Limit access to selected accounts',
                                  '仅允许访问选中的账号')),
                              value: limited,
                              onChanged: (v) => set(() {
                                    limited = v;
                                    if (!v || allowed.isEmpty) {
                                      allowed.addAll(availableAccounts);
                                    }
                                  })),
                          if (limited)
                            for (final account in widget.accounts)
                              CheckboxListTile(
                                  key: ValueKey('apps-limit-${account['id']}'),
                                  title: Text(_appText(
                                      account['alias'] ?? account['id'])),
                                  value: allowed.contains(account['id']),
                                  onChanged: (v) => set(() {
                                        if (v == true) {
                                          allowed.add(_appText(account['id']));
                                        } else if (allowed.length > 1) {
                                          allowed.remove(account['id']);
                                        }
                                      })),
                        ],
                        if (!widget.mcp &&
                            current.isNotEmpty &&
                            entries.isNotEmpty) ...[
                          SwitchListTile(
                              value: all,
                              onChanged: (x) => set(() => all = x),
                              title:
                                  Text(l('All tools in this app', '此应用的所有工具'))),
                          if (!all)
                            for (final tool in entries)
                              CheckboxListTile(
                                  value: chosen.contains(tool),
                                  onChanged: (x) => set(() {
                                        if (x == true) {
                                          chosen.add(tool);
                                        } else {
                                          chosen.remove(tool);
                                        }
                                      }),
                                  title: Text(tool)),
                        ],
                      ])),
                  actions: [
                    TextButton(
                        onPressed: () => Navigator.pop(d, false),
                        child: Text(l('Cancel', '取消'))),
                    FilledButton(
                        onPressed: () => Navigator.pop(d, true),
                        child: Text(l('Save', '保存'))),
                  ],
                )));
    if (saved != true || !mounted) return;
    await act(() async {
      final id = _appText(bot['id']);
      final payload = <String, dynamic>{'bot': id};
      if (widget.mcp) {
        final previousList = bot['mcpServers'];
        final available = await _appAction('mcpServers');
        final names = previousList == null
            ? _appRows(available['servers'])
                .where(_isMcpConnected)
                .map((s) => _appText(s['name']))
                .toSet()
            : _appStrings(previousList).toSet();
        if (current.isEmpty) {
          names.remove(widget.slug);
        } else {
          names.add(widget.slug);
        }
        payload['mcpServers'] = names.toList();
      } else {
        final row = _appMap(bot['connectorScopes']);
        final prior = _appMap(row['apps']);
        if (bot['connectorScopes'] == null && bot['composio'] != false) {
          final existing = await _appAction('inventory');
          if (existing['inventoryComplete'] == false ||
              existing['credentialStore'] == 'unavailable') {
            throw const _AppFailure('unavailable');
          }
          final all = <String>{
            ...widget.connected,
            for (final entry in _appMap(existing['services']).entries)
              if (_appConnected(_appMap(entry.value))) entry.key,
            ..._appMap((await _appAction('tools'))['services']).keys,
          };
          for (final app in all) {
            prior[app] = 'write';
          }
        }
        if (current.isEmpty) {
          prior.remove(widget.slug);
        } else {
          prior[widget.slug] = current;
        }
        payload['connectorScopes.apps'] = prior;
        if (current.isNotEmpty && limited) {
          if (allowed.isEmpty) throw const _AppFailure('invalid');
          priorAccounts[widget.slug] = allowed.toList();
        } else {
          priorAccounts.remove(widget.slug);
        }
        payload['connectorScopes.accounts'] = priorAccounts;
        if (current.isNotEmpty && bot['composio'] == false) {
          payload['composio'] = true;
        }
        if (current.isNotEmpty && (!all || bot['connectorTools'] is Map)) {
          final map = _appMap(bot['connectorTools']);
          if (bot['connectorTools'] == null) {
            for (final app in prior.keys) {
              map[app] = {'tools': '*'};
            }
          }
          if (!all && chosen.isEmpty) throw const _AppFailure('invalid');
          map[widget.slug] = {'tools': all ? '*' : chosen.toList()};
          payload['connectorTools'] = map;
        }
      }
      final updated = _appMap((await _appAction('botPatch', payload))['bot']);
      if (updated['id'] != id) throw const _AppFailure('unavailable');
      bots = [
        for (final item in bots)
          if (item['id'] == id) updated else item
      ];
    });
  }

  @override
  Widget build(BuildContext context) =>
      frame('${widget.label} · ${l('Assistant access', '助手访问权限')}', [
        if (bots.isEmpty)
          MozeFeedback(
              kind: MozeFeedbackKind.partial,
              title: l('No assistants available', '没有可管理的助手')),
        group([
          for (final bot in bots)
            row(_appText(bot['name'] ?? bot['title']), Icons.smart_toy_outlined,
                () => edit(bot),
                subtitle: switch (scope(bot)) {
                  'read' => l('Read only', '仅可读取'),
                  'write' => l('Allowed', '已授权'),
                  _ => l('No access', '未授权'),
                })
        ]),
      ]);
}

class _McpPage extends StatefulWidget {
  const _McpPage({this.initial, this.hosted});
  final _AppRecord? initial;
  final String? hosted;
  @override
  State<_McpPage> createState() => _McpPageState();
}

Map<String, dynamic> _mcpSecretPatch(String edits, List<String> saved) {
  final result = <String, dynamic>{for (final key in saved) key: true};
  for (final line in edits.split('\n')) {
    final clean = line.trim();
    if (clean.isEmpty) continue;
    if (clean.startsWith('-') && !clean.contains('=')) {
      result.remove(clean.substring(1).trim());
      continue;
    }
    final split = clean.indexOf('=');
    if (split <= 0) throw const _AppFailure('invalid');
    final name = clean.substring(0, split).trim();
    result[name] = clean.substring(split + 1);
  }
  return result;
}

class _McpPageState extends _ConnectionState<_McpPage> {
  _AppRecord server = {}, auth = {};
  String name = '';
  Timer? poll;
  int ticks = 0;
  (String, String, bool)? get hosted => _hostedApps[widget.hosted];
  @override
  void initState() {
    server = widget.initial ?? {};
    name = _appText(server['name']);
    super.initState();
  }

  @override
  void dispose() {
    poll?.cancel();
    super.dispose();
  }

  Future<void> read() async {
    final rows = _appRows((await _appAction('mcpServers'))['servers']);
    server = rows.where((x) => x['name'] == name).firstOrNull ?? {};
  }

  Map<String, dynamic> get args => {'server': name};
  Map<String, dynamic> get flow => {...args, 'flow': auth['flowId']};
  Future<void> readFlow() async {
    if (auth['phase'] != 'waiting') return;
    auth = _appMap((await _appAction('mcpStatus', flow))['auth']);
    if (auth['phase'] == 'succeeded') {
      // Match upstream hosted sign-in: verify tools before enabling.
      final result = await _appAction('mcpTest', args);
      if (result['ok'] != true) throw const _AppFailure('test');
      await _appAction('mcpToggle', {...args, 'enabled': true});
      await read();
    }
  }

  @override
  Future<void> refresh() => act(() async {
        await read();
        await readFlow();
      });
  Future<void> save() async {
    final old = name;
    final fixed = hosted;
    if (fixed != null) {
      String? secret;
      if (fixed.$3) {
        final fields = await _appForm(
            context,
            l('Provider API key', '服务商 API 密钥'),
            [(l('Key', '密钥'), '', true, false)]);
        if (!mounted || fields == null || fields.single.isEmpty) return;
        secret = fields.single;
      }
      await act(() async {
        if (name.isEmpty) {
          final names = _appRows((await _appAction('mcpServers'))['servers'])
              .map((s) => s['name'])
              .toSet();
          final base = widget.hosted!;
          var suggested = base;
          for (var i = 2; names.contains(suggested); i++) {
            suggested = '$base-$i';
          }
          final response = await _appAction('mcpAdd', {
            'name': suggested,
            'type': 'http',
            'url': fixed.$2,
            'enabled': false,
            if (secret != null)
              'headers': {
                for (final header in _appStrings(server['headerKeys']))
                  if (header.toLowerCase() != 'authorization') header: true,
                'Authorization': 'Bearer $secret'
              }
          });
          if (!_appRows(response['servers'])
              .any((s) => s['name'] == suggested)) {
            throw const _AppFailure('failed');
          }
          name = suggested;
        } else if (secret != null) {
          await _appAction('mcpEdit', {
            ...args,
            'type': 'http',
            'url': fixed.$2,
            'enabled': false,
            'headers': {
              for (final header in _appStrings(server['headerKeys']))
                if (header.toLowerCase() != 'authorization') header: true,
              'Authorization': 'Bearer $secret'
            }
          });
        }
        if (fixed.$3) {
          final check = await _appAction('mcpTest', args);
          if (check['ok'] != true) throw const _AppFailure('test');
          await _appAction('mcpToggle', {...args, 'enabled': true});
        } else {
          await start();
        }
        await read();
      });
      return;
    }
    final savedHeaders = _appStrings(server['headerKeys']);
    final savedEnv = _appStrings(server['envKeys']);
    final originalOauth = _appMap(server['oauth']);
    final result = await _appForm(context, l('MCP server', 'MCP 服务器'), [
      if (old.isEmpty)
        (l('Name · a-z, 0-9, _ and -', '名称 · 小写字母、数字、_ 和 -'), '', false, false),
      (
        l('URL (leave blank for a local command)', 'URL（本地命令留空）'),
        _appText(server['url']),
        false,
        false
      ),
      (
        l('Transport · http or sse', '传输 · http 或 sse'),
        _appText(server['type'] ?? 'http'),
        false,
        false
      ),
      (l('Local command', '本地命令'), _appText(server['command']), false, false),
      (
        l('One command argument per line', '命令参数，每行一个'),
        _appStrings(server['args']).join('\n'),
        false,
        true
      ),
      (
        l('Header edits · NAME=value or -NAME', '请求头变更 · 名称=值 或 -名称'),
        '',
        true,
        true
      ),
      (
        l('Environment edits · NAME=value or -NAME', '环境变量变更 · 名称=值 或 -名称'),
        '',
        true,
        true
      ),
      (
        l('OAuth client ID (optional)', 'OAuth 客户端 ID（可选）'),
        _appText(originalOauth['clientId']),
        false,
        false
      ),
      (
        l('Replace OAuth secret (optional)', '更换 OAuth 密钥（可选）'),
        '',
        true,
        false
      ),
      (
        l('OAuth scopes, separated by spaces', 'OAuth 权限范围，用空格隔开'),
        _appStrings(originalOauth['scopes']).join(' '),
        false,
        false
      ),
      (
        l('OAuth redirect URI (optional)', 'OAuth 回调地址（可选）'),
        _appText(originalOauth['redirectUri']),
        false,
        false
      ),
      (
        l('Result budget (optional)', '结果预算（可选）'),
        server['resultBudget']?.toString() ?? '',
        false,
        false
      ),
    ]);
    if (result == null || !mounted) return;
    var i = 0;
    final id = old.isEmpty ? result[i++] : old;
    final url = result[i++],
        transport = result[i++],
        command = result[i++],
        arguments = result[i++],
        headers = result[i++],
        env = result[i++],
        clientId = result[i++],
        clientSecret = result[i++],
        scopes = result[i++],
        redirect = result[i++],
        budget = result[i++];
    if (url.isEmpty == command.isEmpty ||
        id.isEmpty ||
        (budget.isNotEmpty && int.tryParse(budget) == null)) {
      setState(() => problem = const _AppFailure('invalid'));
      return;
    }
    await act(() async {
      final targetChanged = old.isNotEmpty &&
          (url.isNotEmpty
              ? url != server['url'] || transport != (server['type'] ?? 'http')
              : command != server['command'] ||
                  arguments != _appStrings(server['args']).join('\n'));
      final headersPatch = _mcpSecretPatch(headers, savedHeaders);
      final envPatch = _mcpSecretPatch(env, savedEnv);
      final keepClient = originalOauth['clientSecretConfigured'] == true &&
          clientId == originalOauth['clientId'] &&
          clientSecret.isEmpty;
      if (targetChanged &&
          (headersPatch.containsValue(true) ||
              envPatch.containsValue(true) ||
              keepClient)) {
        throw const _AppFailure('mcp_target_changed');
      }
      final body = {
        'enabled': old.isEmpty ? false : server['enabled'] == true,
        if (budget.isNotEmpty) 'resultBudget': int.parse(budget),
        if (url.isNotEmpty) ...{
          'type': transport,
          'url': url,
          'headers': headersPatch,
          if (clientId.isNotEmpty) ...{
            'oauth.clientId': clientId,
            if (clientSecret.isNotEmpty || keepClient)
              'oauth.clientSecret': keepClient ? true : clientSecret,
            if (scopes.isNotEmpty) 'oauth.scopes': scopes.split(RegExp(r'\s+')),
            if (redirect.isNotEmpty) 'oauth.redirectUri': redirect,
          },
        },
        if (command.isNotEmpty) ...{
          'command': command,
          'args': arguments.split('\n').where((v) => v.isNotEmpty).toList(),
          'env': envPatch
        }
      };
      await _appAction(old.isEmpty ? 'mcpAdd' : 'mcpEdit',
          {...body, (old.isEmpty ? 'name' : 'server'): id});
      name = id;
      await read();
    });
  }

  Future<void> editSecretFields() async {
    final http = server['url'] is String;
    final key = http ? 'headers' : 'env';
    final saved = _appStrings(server[http ? 'headerKeys' : 'envKeys']);
    final pending = <String, dynamic>{for (final name in saved) name: true};
    final count = ValueNotifier<int>(0);
    final result = await showDialog<bool>(
        context: context,
        builder: (d) => ValueListenableBuilder<int>(
              valueListenable: count,
              builder: (d, _, child) => AlertDialog(
                scrollable: true,
                title: Text(http
                    ? l('HTTP headers', 'HTTP 请求头')
                    : l('Environment', '环境变量')),
                content: SizedBox(
                    width: 480,
                    child: Column(mainAxisSize: MainAxisSize.min, children: [
                      for (final item in pending.entries)
                        ListTile(
                          title: Text(item.key),
                          subtitle: Text(item.value == true
                              ? l('Keep saved value', '保留已存值')
                              : l('New value', '新值待保存')),
                          trailing: IconButton(
                              tooltip: l('Remove', '移除'),
                              icon: const Icon(Icons.close),
                              onPressed: () {
                                pending.remove(item.key);
                                count.value++;
                              }),
                        ),
                      TextButton.icon(
                          icon: const Icon(Icons.add),
                          label: Text(l('Add or replace value', '添加或替换值')),
                          onPressed: () async {
                            final v = await _appForm(
                                d, l('Credential field', '凭据字段'), [
                              (l('Name', '名称'), '', false, false),
                              (l('Value', '值'), '', true, false)
                            ]);
                            if (!d.mounted || v == null || v[0].isEmpty) return;
                            pending[v[0]] = v[1];
                            count.value++;
                          }),
                    ])),
                actions: [
                  TextButton(
                      onPressed: () => Navigator.pop(d, false),
                      child: Text(l('Cancel', '取消'))),
                  FilledButton(
                      onPressed: () => Navigator.pop(d, true),
                      child: Text(l('Save', '保存'))),
                ],
              ),
            ));
    unawaited(
        Future<void>.delayed(const Duration(milliseconds: 400), count.dispose));
    if (!mounted || result != true) return;
    if (saved.any((item) => !pending.containsKey(item)) &&
        !await _appConfirm(context, l('Remove saved credentials?', '移除已保存的凭据？'),
            saved.where((item) => !pending.containsKey(item)).join(', '))) {
      return;
    }
    if (!mounted) return;
    await act(() async {
      final oauth = _appMap(server['oauth']);
      await _appAction('mcpEdit', {
        ...args,
        'enabled': server['enabled'] == true,
        key: pending,
        if (server['resultBudget'] is int)
          'resultBudget': server['resultBudget'],
        if (http) ...{
          'type': server['type'] ?? 'http',
          'url': server['url'],
          if (oauth['clientId'] is String) ...{
            'oauth.clientId': oauth['clientId'],
            if (oauth['clientSecretConfigured'] == true)
              'oauth.clientSecret': true,
            if (oauth['scopes'] is List) 'oauth.scopes': oauth['scopes'],
            if (oauth['redirectUri'] is String)
              'oauth.redirectUri': oauth['redirectUri'],
          },
        } else ...{
          'command': server['command'],
          'args': _appStrings(server['args'])
        },
      });
      await read();
    });
  }

  Future<void> start() async {
    auth = _appMap((await _appAction('mcpSignIn', args))['auth']);
    if (auth['phase'] == 'waiting') {
      ticks = 0;
      poll?.cancel();
      poll = Timer.periodic(const Duration(seconds: 3), (timer) {
        if (!mounted || ++ticks > 180 || auth['phase'] != 'waiting') {
          timer.cancel();
          return;
        }
        if (WidgetsBinding.instance.lifecycleState !=
                AppLifecycleState.paused &&
            !busy) {
          unawaited(refresh());
        }
      });
    }
  }

  Future<void> callback() async {
    final result = await _appForm(context, l('Finish sign-in', '完成授权'),
        [(l('Full callback URL', '完整回调 URL'), '', true, false)]);
    if (result == null || !mounted || result.single.isEmpty) return;
    await act(() async {
      final response = await _appAction(
          'mcpCallback', {...flow, 'callbackUrl': result.single});
      final next = _appMap(response['auth']);
      if (next['phase'] == 'succeeded') {
        final check = await _appAction('mcpTest', args);
        if (check['ok'] != true) throw const _AppFailure('test');
        await _appAction('mcpToggle', {...args, 'enabled': true});
        await read();
      }
      auth = next;
    });
  }

  Future<void> action(String op, [_AppRecord extra = const {}]) =>
      act(() async {
        final result = await _appAction(op, {...args, ...extra});
        if (op == 'mcpTest') {
          if (result['ok'] != true) throw const _AppFailure('test');
          final count = _appRows(result['tools']).length;
          notice = count > 0
              ? l('$count tools available', '可用工具：$count')
              : l('Server responded', '服务器已响应');
        }
        await read();
      });
  Future<void> drop() async {
    if (await _appConfirm(
            context, l('Remove this MCP server?', '移除此 MCP 服务器？'), name) &&
        mounted) {
      await action('mcpDelete');
      if (mounted && !busy && problem == null) Navigator.of(context).pop();
    }
  }

  @override
  Widget build(BuildContext context) {
    final saved = server.isNotEmpty;
    final waiting = auth['phase'] == 'waiting';
    return frame(
        hosted?.$1 ?? (name.isEmpty ? l('Add MCP server', '添加 MCP 服务器') : name),
        [
          if (saved)
            MozeSectionHeader(_isMcpConnected(server)
                ? l('Enabled', '已启用')
                : l('Not active', '未启用或未授权')),
          if (auth['phase'] != null)
            MozeFeedback(
                kind: MozeFeedbackKind.partial,
                title: _statusCopy(context, _appText(auth['phase']))),
          group([
            if (!saved || hosted == null || hosted?.$3 == true)
              row(
                  saved
                      ? l('Edit connection', '编辑连接')
                      : l('Set up connection', '配置连接'),
                  Icons.settings_outlined,
                  save),
            if (saved && hosted == null)
              row(
                  server['url'] is String
                      ? l('HTTP request headers', 'HTTP 请求头')
                      : l('Environment variables', '环境变量'),
                  Icons.key_outlined,
                  editSecretFields,
                  key: const ValueKey('apps-mcp-secrets')),
            if (saved &&
                hosted?.$3 != true &&
                server['type'] != 'stdio' &&
                server['command'] == null &&
                !waiting)
              row(l('Sign in with browser', '通过浏览器授权'), Icons.login,
                  () => act(start)),
            if (waiting) ...[
              row(
                  l('Open browser again', '重新打开浏览器'),
                  Icons.open_in_new,
                  () => act(() async {
                        await _appAction('mcpContinue', flow);
                      })),
              row(l('Paste callback URL', '粘贴回调 URL'), Icons.link, callback),
              row(
                  l('Cancel sign-in', '取消授权'),
                  Icons.close,
                  () => act(() async {
                        await _appAction('mcpCancel', flow);
                        auth = {};
                      })),
            ],
            if (saved) ...[
              row(
                  server['enabled'] == true
                      ? l('Disable', '停用')
                      : l('Enable', '启用'),
                  Icons.power_settings_new,
                  () => action(
                      'mcpToggle', {'enabled': server['enabled'] != true})),
              row(l('Test server tools', '检查服务器工具'), Icons.science_outlined,
                  () => action('mcpTest')),
              if (server['auth'] == 'signed-in')
                row(l('Sign out', '退出授权'), Icons.logout, () async {
                  if (await _appConfirm(context,
                      l('Sign out of this server?', '退出此服务器授权？'), name)) {
                    await action('mcpSignOut');
                  }
                }),
              row(
                  l('Assistant access', '助手访问权限'),
                  Icons.admin_panel_settings_outlined,
                  () => Navigator.of(context).push<void>(MozePageRoute(
                      builder: (_) => _AppAccessPage(
                          slug: name, label: hosted?.$1 ?? name, mcp: true)))),
              row(l('Remove server', '移除服务器'), Icons.delete_outline, drop),
            ],
          ]),
        ]);
  }
}

class _ProviderPage extends StatefulWidget {
  const _ProviderPage({required this.provider});
  final String provider;
  @override
  State<_ProviderPage> createState() => _ProviderPageState();
}

class _ProviderPageState extends _ConnectionState<_ProviderPage> {
  _AppRecord status = {};
  Timer? poll;
  int ticks = 0;
  String get id => widget.provider;
  @override
  void dispose() {
    poll?.cancel();
    super.dispose();
  }

  Future<void> fetch() async {
    status = await _appAction(id);
  }

  @override
  Future<void> refresh() => act(fetch);
  Future<void> exec(String op, [_AppRecord data = const {}]) => act(() async {
        final result = await _appAction(op, data);
        if (id == 'email' &&
            ['emailAdd', 'emailOutgoing', 'emailTest'].contains(op) &&
            result['ok'] != true) {
          final advice = _appMap(result['signIn']);
          if (advice.isNotEmpty) {
            notice = l(
                'This provider may require an app password or native OAuth.',
                '此服务商可能要求专用应用密码或 OAuth。');
          }
          throw const _AppFailure('mail');
        }
        if (op == 'emailTest') {
          notice = l('The server sent a test email to this address.',
              '服务器已向该地址发送测试邮件。');
        }
        await fetch();
      });
  Future<void> addEmail() async {
    final v = await _appForm(context, l('Connect mailbox', '连接邮箱'), [
      (l('Email address', '邮箱地址'), '', false, false),
      (l('App password', '应用密码'), '', true, false),
      (l('IMAP host (optional)', 'IMAP 服务器（可选）'), '', false, false),
      ('IMAP port', '993', false, false),
      (l('IMAP user (optional)', 'IMAP 用户名（可选）'), '', false, false),
    ]);
    if (v == null || !mounted) return;
    await exec('emailAdd', {
      'address': v[0],
      'password': v[1],
      if (v[2].isNotEmpty) 'imapHost': v[2],
      if (int.tryParse(v[3]) != null) 'imapPort': int.parse(v[3]),
      if (v[4].isNotEmpty) 'username': v[4],
    });
  }

  Future<void> outgoing(_AppRecord account) async {
    final who = _appText(account['address']);
    final v =
        await _appForm(context, l('Outgoing mail · $who', '发件设置 · $who'), [
      (l('SMTP host', 'SMTP 服务器'), _appText(account['smtpHost']), false, false),
      (
        l('SMTP port', 'SMTP 端口'),
        '${account['smtpPort'] ?? 465}',
        false,
        false
      ),
      (
        l('TLS or STARTTLS', 'tls 或 starttls'),
        _appText(account['smtpSecurity'] ?? 'tls'),
        false,
        false
      ),
      (l('SMTP user (optional)', 'SMTP 用户名（可选）'), '', false, false),
      (l('SMTP password (optional)', 'SMTP 密码（可选）'), '', true, false),
    ]);
    if (v == null || !mounted) return;
    await exec('emailOutgoing', {
      'address': who,
      'smtpHost': v[0],
      if (int.tryParse(v[1]) != null) 'smtpPort': int.parse(v[1]),
      'smtpSecurity': v[2].toLowerCase(),
      if (v[3].isNotEmpty) 'smtpUsername': v[3],
      if (v[4].isNotEmpty) 'smtpPassword': v[4]
    });
  }

  Future<void> emailActions(_AppRecord a) async {
    final who = _appText(a['address']);
    final choice = await showModalBottomSheet<String>(
        context: context,
        builder: (b) => SafeArea(
                child: Column(mainAxisSize: MainAxisSize.min, children: [
              ListTile(
                  title: Text(l('Outgoing settings', '发件设置')),
                  onTap: () => Navigator.pop(b, 'edit')),
              ListTile(
                  title:
                      Text(l('Send test email to this address', '向此邮箱发送测试邮件')),
                  onTap: () => Navigator.pop(b, 'test')),
              ListTile(
                  title: Text(l('Disconnect', '断开连接')),
                  onTap: () => Navigator.pop(b, 'remove')),
            ])));
    if (!mounted) return;
    if (choice == 'edit') await outgoing(a);
    if (choice == 'remove' &&
        mounted &&
        await _appConfirm(
            context, l('Disconnect this mailbox?', '断开此邮箱？'), who)) {
      await exec('emailRemove', {'address': who});
    }
    if (choice == 'test' &&
        mounted &&
        await _appConfirm(context, l('Send a test email?', '发送测试邮件？'), who)) {
      await exec('emailTest', {'address': who});
    }
  }

  Future<void> githubStart() async {
    await act(() async {
      status = await _appAction('githubStart');
      ticks = 0;
      poll?.cancel();
      poll = Timer.periodic(const Duration(seconds: 2), (timer) {
        if (!mounted ||
            ++ticks > 120 ||
            !['installing', 'signing-in'].contains(status['state'])) {
          timer.cancel();
          return;
        }
        if (WidgetsBinding.instance.lifecycleState !=
                AppLifecycleState.paused &&
            !busy) {
          unawaited(refresh());
        }
      });
    });
  }

  Future<void> secret(String op, String field) async {
    final v = await _appForm(context, l('Enter credential', '输入凭据'),
        [(l('Credential', '凭据'), '', true, false)]);
    if (v == null || !mounted || v.single.isEmpty) return;
    await exec(op, {field: v.single});
  }

  Future<void> postizSignIn() async {
    await act(() async {
      status = await _appAction('postizPrepare');
    });
    if (!mounted || problem != null) return;
    final list = _appRows((await _appAction('mcpServers'))['servers']);
    if (!mounted) return;
    final item = list.where((x) => x['name'] == 'postiz').firstOrNull;
    if (item == null) {
      setState(() => problem = const _AppFailure('not_found'));
      return;
    }
    await Navigator.of(context)
        .push<void>(MozePageRoute(builder: (_) => _McpPage(initial: item)));
    if (mounted) await refresh();
  }

  Future<void> postizKey() async {
    final v =
        await _appForm(context, l('Postiz organisation key', 'Postiz 组织密钥'), [
      (
        l('Server URL', '服务器 URL'),
        _appText(status['address'] ?? 'https://api.postiz.com'),
        false,
        false
      ),
      (l('API key', 'API 密钥'), '', true, false),
    ]);
    if (v == null || !mounted || v[1].isEmpty) return;
    await exec('postizKey', {'postiz.url': v[0], 'postiz.key': v[1]});
  }

  Future<void> disconnect(String op) async {
    if (await _appConfirm(context, l('Disconnect this account?', '断开此账号？'),
        _directApps[id]!.$1)) {
      await exec(op);
    }
  }

  @override
  Widget build(BuildContext context) {
    final direct = _directApps[id]!;
    final state = _appText(status['state']);
    return frame(l(direct.$1, direct.$2), [
      MozeSectionHeader(id == 'x' && status['using'] != null
          ? l('Connected', '已连接')
          : _statusCopy(context, state)),
      if (id == 'email')
        group([
          row(l('Add a mailbox', '添加邮箱'), Icons.add, addEmail),
          for (final a in _appRows(status['accounts']))
            row(_appText(a['address']), Icons.mail_outline,
                () => emailActions(a),
                subtitle: _appText(a['imapHost'])),
          if (state == 'connected')
            row(
                l('Assistant access', '助手访问权限'),
                Icons.admin_panel_settings_outlined,
                () => Navigator.of(context).push<void>(MozePageRoute(
                    builder: (_) => _AppAccessPage(
                        slug: 'email',
                        label: l('Email', '邮箱'),
                        connected: const {'email'})))),
        ]),
      if (id == 'github')
        group([
          if (state == 'signing-in' && status['code'] is String)
            Padding(
                padding: const EdgeInsets.all(12),
                child: MozeSelectableText(_appText(status['code']),
                    key: const ValueKey('github-device-code'))),
          if (state == 'signing-in')
            row(
                l('Open GitHub verification', '打开 GitHub 验证'),
                Icons.open_in_new,
                () => act(() async {
                      status = await _appAction('githubContinue');
                    })),
          if (['installing', 'signing-in'].contains(state))
            row(l('Cancel sign-in', '取消登录'), Icons.close,
                () => exec('githubCancel')),
          if (!['installing', 'signing-in', 'signed-in'].contains(state))
            row(l('Sign in with GitHub', '登录 GitHub'), Icons.login, githubStart,
                subtitle: status['download'] == true
                    ? l('Downloads GitHub CLI when needed', '按需下载 GitHub CLI')
                    : null),
          if (state == 'signed-in')
            row(_appText(status['login']), Icons.account_circle_outlined, null),
          row(l('Use a token', '使用令牌'), Icons.key_outlined,
              () => secret('githubToken', 'token')),
          row(
              l('Check status', '检查状态'),
              Icons.refresh,
              () => act(() async {
                    status = await _appAction('githubCheck');
                  })),
          if (state == 'signed-in' || state == 'invalid')
            row(l('Sign out', '退出授权'), Icons.logout,
                () => disconnect('githubSignOut')),
        ]),
      if (id == 'x')
        group([
          row(l('Save or replace treg key', '保存或更换 treg 密钥'),
              Icons.key_outlined, () => secret('xKey', 'treg.key')),
          row(
              l('Check X status', '检查 X 状态'),
              Icons.refresh,
              () => act(() async {
                    status = await _appAction('xCheck');
                  })),
          if (status['ownKey'] == true)
            row(
                l('Test saved key', '检查已保存密钥'),
                Icons.science_outlined,
                () => act(() async {
                      final verdict = await _appAction('xTest');
                      if (verdict['ok'] != true) {
                        throw const _AppFailure('test');
                      }
                      notice = l('The provider accepted the key.', '服务商已验证密钥。');
                    })),
          if (status['ownKey'] == true)
            row(l('Remove treg key', '移除 treg 密钥'), Icons.delete_outline,
                () async {
              if (await _appConfirm(
                  context, l('Remove the treg key?', '移除 treg 密钥？'), 'X')) {
                await exec('xKey', {'treg.key': ''});
              }
            }),
        ]),
      if (id == 'postiz')
        group([
          row(l('Sign in to Postiz Cloud', '登录 Postiz Cloud'), Icons.login,
              postizSignIn),
          row(l('Use an organisation key', '使用组织密钥'), Icons.key_outlined,
              postizKey),
          row(l('Check connection', '检查连接'), Icons.refresh,
              () => exec('postizCheck')),
          if (state == 'connected')
            row(
                l('Assistant access', '助手访问权限'),
                Icons.admin_panel_settings_outlined,
                () => Navigator.of(context).push<void>(MozePageRoute(
                    builder: (_) => const _AppAccessPage(
                        slug: 'postiz', label: 'Postiz', mcp: true)))),
          if (state == 'connected' ||
              state == 'key-refused' ||
              state == 'needs-sign-in')
            row(l('Disconnect', '断开连接'), Icons.logout,
                () => disconnect('postizRemove')),
        ]),
    ]);
  }
}
