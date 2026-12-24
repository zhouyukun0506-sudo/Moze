part of 'main.dart';

/// Stable IDs survive language changes. No query, provider name, file path or
/// current preference is included in the recent-settings record.
typedef _Setting = ({
  String id,
  String title,
  String subtitle,
  IconData icon,
  String terms,
  String section,
});
typedef _SettingGroup = ({String id, String title, IconData icon});

String _settingTerms(String input) =>
    input.trim().toLowerCase().replaceAll(RegExp(r'[\s·&/_.\-，、与]+'), '');

bool _matchesSetting(_Setting row, String query) {
  final haystack = _settingTerms('${row.terms} ${row.title} ${row.subtitle}');
  return query
      .trim()
      .toLowerCase()
      .split(RegExp(r'\s+'))
      .every((word) => haystack.contains(_settingTerms(word)));
}

const _settingHistoryKey = 'moze-settings-recent-v1';
const _settingsHistoryLimit = 5;

/// The original layout editor owns visibility and ordering. Keep those five
/// keys even when a large section is split into two more useful groups.
extension _SettingsDirectory on _SettingsHubPageState {
  String _l(String en, String zh) => _text(context, en, zh);

  String _themeName() {
    final shell = context.dependOnInheritedWidgetOfExactType<_WindowContent>();
    return switch (shell?.shell.appearanceMode ?? widget.appearanceMode) {
      'dark' => _l('Dark', '深色'),
      'light' => _l('Light', '浅色'),
      'amoled' => 'AMOLED',
      'system' => _l('Follow system', '跟随系统'),
      _ => _l('Theme and display', '主题与显示'),
    };
  }

  List<_SettingGroup> _groups() {
    final rows = MozeLayoutStore.shared.config.pages['settings'] ?? const [];
    final groups = <_SettingGroup>[];
    final ids = <String>{
      for (final row in rows) '${row['id']}',
      ...mozeLayoutInventory['settings']!.keys,
    };
    void add(String id, String en, String zh, IconData icon) =>
        groups.add((id: id, title: _l(en, zh), icon: icon));
    for (final id in ids) {
      if (!_mozeLayoutComponentVisible('settings', id)) continue;
      switch (id) {
        case 'workspace':
          add('workspace', 'Workspace', '工作区', Icons.devices_outlined);
          add('models', 'Models & providers', '模型与服务商',
              Icons.auto_awesome_outlined);
        case 'account':
          if (defaultTargetPlatform != TargetPlatform.macOS) {
            add('account', 'Account & billing', '账号与账单', Icons.person_outline);
          }
        case 'tools':
          add('tools', 'Tools and data', '工具与数据', Icons.folder_outlined);
        case 'chat':
          add('chat', 'Chat', '聊天', Icons.chat_bubble_outline);
        case 'app':
          add('app', 'Appearance & interaction', '外观与交互',
              Icons.palette_outlined);
          if (defaultTargetPlatform == TargetPlatform.android) {
            add('permissions', 'Privacy & access', '隐私与权限',
                Icons.verified_user_outlined);
          }
          add('advanced', 'Advanced', '高级', Icons.settings_suggest_outlined);
      }
    }
    return groups;
  }

  List<_Setting> _directory(List<_SettingGroup> groups) {
    final byId = {for (final g in groups) g.id: g};
    final all = <_Setting>[];
    void add(String section, String id, String en, String zh, IconData icon,
        String subtitle, String aliases) {
      final group = byId[section];
      if (group == null) return;
      all.add((
        id: id,
        title: _l(en, zh),
        icon: icon,
        subtitle: subtitle,
        section: section,
        terms: '$en $zh $aliases ${group.title}'
      ));
    }

    add(
        'workspace',
        'devices',
        'This device',
        '本机',
        Icons.devices_outlined,
        widget.running
            ? _l('Running · Connections', '运行中 · 设备连接')
            : _l('Offline · Connections', '未运行 · 设备连接'),
        'device connection pairing computer port reconnect 设备 连接 电脑 配对 端口 重连');
    add('workspace', 'primary-core', 'Primary device', '主核设备',
        Icons.swap_horiz, _l('Phone or computer as primary', '选择以手机或电脑为核心'),
        'dual mode phone first computer first 主核模式 手机优先 电脑优先');
    if (defaultTargetPlatform == TargetPlatform.android) {
      add('workspace', 'assistant-compute', 'Mac compute access', '借用 Mac 算力',
          Icons.memory_outlined,
          _l('Manage the assistant grant for one paired Mac', '管理一个已配对 Mac 的助手权限'),
          'computer compute assistant consent Mac 工具 执行 算力 助手');
    }
    add(
        'workspace',
        'hidden-bots',
        'Hidden bots',
        '已隐藏的机器人',
        Icons.visibility_off_outlined,
        _l('Restore to Home', '恢复到首页'),
        'assistant agent restore unhide 智能体 助手 恢复 显示');
    add(
        'models',
        'ai',
        'Models and AI',
        '模型与 AI',
        Icons.auto_awesome_outlined,
        _l('Default model, accounts and API', '默认模型、账户与 API'),
        'engine provider api key account sign in reasoning context model catalog 默认模型 引擎 服务商 供应商 账户 登录 推理 档位 上下文 模型中心 智能体');
    add(
        'models',
        'local-llm',
        'Local Model & Humanizer',
        '本地模型 · 说人话助手',
        Icons.smart_toy_outlined,
        _l('GGUF chat and rewriting', '端侧 GGUF 对话与改写'),
        'llm local offline rewrite 本地 离线');
    add(
        'models',
        'vault',
        'Credential vault',
        '凭据库',
        Icons.lock_outline,
        _l('Manage stored credentials', '管理已保存的凭据'),
        'password API key token privacy security 密码 密钥 令牌 安全 隐私');
    add(
        'account',
        'account',
        'Account',
        '我的账号',
        Icons.person_outline,
        _l('Sign-in and workspace access', '登录与工作区访问'),
        'login logout sign out organisation 登录 退出 登出 账户 组织');
    add(
        'account',
        'plan',
        'Plan and billing',
        '方案与账单',
        Icons.credit_card_outlined,
        _l('Subscriptions and invoices', '订阅与发票'),
        'subscription invoices 订阅 付款 方案 发票');
    add(
        'tools',
        'connected-apps',
        'Connected apps',
        '连接应用',
        Icons.apps_outlined,
        _l('Apps, MCP servers and keys on this device', '本机应用、MCP 服务器与连接密钥'),
        'integrations plugins gmail calendar drive slack github notion composio mcp imap 邮件 邮箱 插件 已连接应用 授权');
    add(
        'tools',
        'usage',
        'Usage',
        '用量',
        Icons.bar_chart_outlined,
        _l('Token use and run history', 'Token 消耗与运行历史'),
        'spend budget tokens traces history 开销 用量 预算 花费 记录');
    add(
        'tools',
        'files',
        'Files',
        '文件',
        Icons.folder_outlined,
        _l('Workspace documents', '工作区文档'),
        'workspace storage documents 工作区 存储 文档');
    add(
        'tools',
        'storage-cache',
        'Storage & cache',
        '存储与缓存',
        Icons.storage_outlined,
        _l('Local usage and rebuildable cache', '占用明细与可重建缓存清理'),
        'storage cache space cleanup disk clear 存储 缓存 占用 空间 清理');
    if (defaultTargetPlatform == TargetPlatform.android) {
      add(
          'tools',
          'terminal-cli',
          'Terminal & CLI',
          '终端与 CLI',
          Icons.terminal,
          _l('Shell, packages and updates', '命令行、依赖包与更新'),
          'shell npm node npx Codex OpenCode DSH PTY upgrade version package install uninstall 应用更新 命令 安装 卸载 升级');
    }
    add(
        'tools',
        'vps-sites',
        'VPS Web Hosting',
        'VPS 网站托管',
        Icons.public_outlined,
        _l('Publish and manage sites', '发布与管理站点'),
        'website hosting 部署 网站');
    add(
        'tools',
        'transfer',
        'Import and export',
        '导入与导出',
        Icons.swap_horiz,
        _l('Backups and workspace migration', '备份与工作区迁移'),
        'backup restore move transfer diagnostics 迁移 恢复 数据备份 还原 诊断');
    add(
        'chat',
        'show-tools',
        'Show tools and notices',
        '显示工具与运行提示',
        Icons.build_circle_outlined,
        _savingShowToolCalls
            ? _l('Saving…', '保存中…')
            : _showToolCalls
                ? _l('On · Show activity in chats', '已开启 · 对话中显示执行进度')
                : _l('Off · Hide activity in chats', '已关闭 · 对话中隐藏执行进度'),
        'showToolCalls message tool calls notices digests 消息 工具调用 运行提示 摘要 通知');
    add(
        'app',
        'language',
        'Language',
        '语言',
        Icons.language_outlined,
        switch (_language) {
          'zh' => '简体中文',
          'en' => 'English',
          _ => _l('Follow system', '跟随系统')
        },
        'locale English Chinese 中文 英语 英文');
    add(
        'app',
        'appearance',
        'Appearance',
        '外观',
        Icons.palette_outlined,
        _themeName(),
        'theme system dark light AMOLED display color palette glass font scale tab animation 主题 深色 浅色 暗色 亮色 夜间 跟随系统 颜色 色板 字体 字号 缩放 侧边栏 模糊 填充图标 导航栏 液态玻璃 切换动画');
    add(
        'app',
        'features',
        'Features',
        '功能',
        Icons.tune,
        _l('Agent tools and automation', '智能体与自动化开关'),
        'switch assistant automation skills 智能体 自动化 开关 技能');
    add(
        'permissions',
        'app-permissions',
        'App permissions',
        '应用权限',
        Icons.verified_user_outlined,
        _l('Android system settings', 'Android 系统设置'),
        'Android permission access 安全 授权 摄像头 麦克风');
    add(
        'permissions',
        'all-files-access',
        'All files access',
        '所有文件访问',
        Icons.folder_open,
        switch (_allFilesAccess) {
          true => _l('Granted', '已授权'),
          false => _l('Not granted', '未授权'),
          _ => _l('Check in Android settings', '在系统设置中查看'),
        },
        'storage permission access 管理 存储 权限 共享文件');
    add(
        'advanced',
        'advanced',
        'Advanced',
        '高级',
        Icons.settings_suggest_outlined,
        _l('Context engine and diagnostics', '上下文引擎与诊断'),
        'advanced mode developer server 高级模式 服务端 开发者');
    add(
        'advanced',
        'about',
        'About',
        '关于',
        Icons.info_outline,
        _l('Version, help and source', '版本、帮助与源码'),
        'version package docs upstream rollback diagnostics update help 版本 更新 帮助 说明 源代码 同步 回滚 诊断');
    return [for (final g in groups) ...all.where((r) => r.section == g.id)];
  }

  /// Only settings actually returned by the feature API become searchable.
  /// Search never writes a setting: results link to the corresponding control.
  List<_Setting> _deepResults(List<_Setting> entries) {
    final more = <_Setting>[];
    if (entries.any((e) => e.id == 'advanced') &&
        _mozeLayoutComponentVisible('advanced', 'tools')) {
      for (final target in const [
        (
          'engine',
          'Context engine',
          '上下文引擎',
          'prompt mode standard balanced freehand 提示词模式 标准 平衡 自由'
        ),
        ('gating', 'Intent tool gating', '意图工具门控', 'intent gating 意图工具'),
        (
          'server',
          'Server diagnostics',
          '服务端诊断',
          'server version loopback port PID process id path 回环端口 版本 进程 工作区路径'
        ),
      ]) {
        more.add((
          id: 'advanced:${target.$1}',
          section: 'advanced',
          title: _l(target.$2, target.$3),
          subtitle: _l('Advanced', '高级'),
          icon: Icons.settings_suggest_outlined,
          terms: '${target.$2} ${target.$3} ${target.$4}'
        ));
      }
    }
    if (entries.any((e) => e.id == 'features') &&
        _mozeLayoutComponentVisible('features', 'switches')) {
      for (final feature in _features) {
        final key = feature['key'];
        if (key is! String ||
            key.isEmpty ||
            (key == 'showToolCalls' &&
                entries.any((e) => e.id == 'show-tools'))) {
          continue;
        }
        final localized = _featureLabel(context, feature);
        final enabled = feature['enabled'];
        final status = enabled == true
            ? _l('On', '已开启')
            : enabled == false
                ? _l('Off', '已关闭')
                : _l('Unavailable', '不可用');
        more.add((
          id: 'feature:$key',
          section: 'app',
          title: localized.$1,
          subtitle: '${_l('Features', '功能')} · $status',
          icon: Icons.tune,
          terms: '$key ${localized.$2 ?? ''}'
        ));
      }
      if (_features.any((f) => f['key'] == 'superBrain')) {
        more.add((
          id: 'brain',
          section: 'app',
          title: _l('Super Brain review', '超级大脑合议'),
          subtitle: _l('Trigger and opening preview', '触发时机与开场预判句'),
          icon: Icons.psychology_outlined,
          terms: 'super brain trigger opening preview 触发时机 开场预判句 超级大脑'
        ));
      }
    }
    return more;
  }
}

/// Single source of truth for settings routes dispatched directly through
/// Flutter `_openRoute` rather than falling into the legacy native confirmation.
const mozeFlutterSettingsRoutes = <String>{
  'primary-core',
  'assistant-compute',
  'usage',
  'files',
  'storage-cache',
  'vps-sites',
  'terminal-cli',
  'local-llm',
  'rooms',
  'devices',
  'devices-add',
  'ai',
  'vault',
  'help',
  'about',
  'features',
  'advanced',
  'account',
  'plan',
  'account-plan',
  'transfer',
  'transfer-move',
  'usage-traces',
  'usage-settings',
  'provider-signin',
  'vault-managers',
  'app-permissions',
  'all-files-access',
};

const _settingIds = {
  'devices',
  'primary-core',
  'assistant-compute',
  'hidden-bots',
  'ai',
  'local-llm',
  'vault',
  'account',
  'plan',
  'connected-apps',
  'usage',
  'files',
  'storage-cache',
  'terminal-cli',
  'vps-sites',
  'transfer',
  'show-tools',
  'language',
  'appearance',
  'features',
  'app-permissions',
  'all-files-access',
  'advanced',
  'about',
};
