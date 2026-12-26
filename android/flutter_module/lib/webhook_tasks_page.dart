import 'package:fl_clash/ui/shape.dart';
import 'package:fl_clash/ui/surface.dart';
import 'widgets/moze_product_components.dart';
import 'widgets/moze_product_motion.dart';
import 'app_icon.dart';
import 'dart:async';

import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';
import 'moze_layout.dart';
import 'moze_selectable_text.dart';
import 'app/moze_error_boundary.dart';

const _webhookChannel = MethodChannel('com.openmausbot.android/frontend');

String _webhookText(BuildContext context, String en, String zh) =>
    Localizations.localeOf(context).languageCode.toLowerCase().startsWith('zh')
        ? zh
        : en;

List<Map<String, Object?>> _webhookMaps(Object? value) => value is List
    ? value
        .whereType<Map>()
        .map((row) => Map<String, Object?>.from(row))
        .toList()
    : <Map<String, Object?>>[];

class WebhookTasksPage extends StatefulWidget {
  const WebhookTasksPage(
      {required this.bots, required this.onOpenThread, super.key});

  final List<Map<String, Object?>> bots;
  final Future<void> Function(String botId, String threadId) onOpenThread;

  @override
  State<WebhookTasksPage> createState() => _WebhookTasksPageState();
}

class _WebhookTasksPageState extends State<WebhookTasksPage> {
  bool _loading = true;
  String? _error;
  List<Map<String, Object?>> _webhooks = const [];
  List<Map<String, Object?>> _attempts = const [];
  Map<String, Object?> _ingress = const {};
  Timer? _refreshTimer;

  @override
  void initState() {
    super.initState();
    unawaited(_load());
    _refreshTimer = Timer.periodic(const Duration(seconds: 3), (_) {
      if (mounted) unawaited(_load(silent: true));
    });
  }

  @override
  void dispose() {
    _refreshTimer?.cancel();
    super.dispose();
  }

  Future<void> _load({bool silent = false}) async {
    if (!silent) {
      setState(() {
        _loading = true;
        _error = null;
      });
    }
    try {
      final value =
          await _webhookChannel.invokeMapMethod<String, Object?>('getWebhooks');
      if (!mounted) return;
      setState(() {
        _webhooks = _webhookMaps(value?['webhooks']);
        _attempts = _webhookMaps(value?['attempts']);
        _ingress = value?['ingress'] is Map
            ? Map<String, Object?>.from(value!['ingress'] as Map)
            : const {};
        _loading = false;
      });
    } on PlatformException catch (error) {
      if (!mounted) return;
      setState(() {
        _error = error.message ??
            _webhookText(context, 'Webhook triggers could not be loaded.',
                '无法加载 Webhook 触发器。');
        _loading = false;
      });
    }
  }

  String _botName(Object? id) =>
      '${widget.bots.where((bot) => '${bot['id']}' == '$id').firstOrNull?['name'] ?? ''}';

  String _credentialUrl(Object? value) =>
      value is Map ? '${value['url'] ?? ''}' : '${value ?? ''}';

  Future<void> _create() async {
    if (widget.bots.isEmpty) {
      _notice(_webhookText(context, 'Create a bot before adding a webhook.',
          '请先创建机器人，再添加 Webhook。'));
      return;
    }
    final form = await _editDialog();
    if (form == null) return;
    try {
      final result = await _webhookChannel
          .invokeMapMethod<String, Object?>('createWebhook', {'payload': form});
      if (!mounted) return;
      final credential = _credentialUrl(result?['credential']);
      if (credential.isNotEmpty) await _showCredential(credential);
      await _load();
    } on PlatformException catch (error) {
      if (mounted)
        _notice(error.message ??
            _webhookText(
                context, 'Webhook could not be created.', 'Webhook 创建失败。'));
    }
  }

  Future<Map<String, Object?>?> _editDialog() async {
    final name = TextEditingController();
    final prompt = TextEditingController();
    final events = TextEditingController();
    final filterKey = TextEditingController();
    final filterValue = TextEditingController();
    var botId = '${widget.bots.first['id'] ?? ''}';
    var delivery = 'run';
    final value = await showDialog<Map<String, Object?>>(
      context: context,
      builder: (dialogContext) => StatefulBuilder(
        builder: (context, setDialogState) => AlertDialog(
          title: Text(
              _webhookText(context, 'New webhook trigger', '新建 Webhook 触发器')),
          content: SingleChildScrollView(
            child: Column(mainAxisSize: MainAxisSize.min, children: [
              TextField(
                  controller: name,
                  decoration: InputDecoration(
                      labelText: _webhookText(context, 'Name', '名称'))),
              const SizedBox(height: 8),
              TextField(
                  controller: prompt,
                  minLines: 2,
                  maxLines: 4,
                  decoration: InputDecoration(
                      labelText: _webhookText(
                          context, 'Agent instructions', 'Agent 指令'))),
              const SizedBox(height: 8),
              DropdownButtonFormField<String>(
                isExpanded: true,
                itemHeight: null,
                initialValue: botId,
                decoration: InputDecoration(
                    labelText: _webhookText(context, 'Bot', '机器人')),
                items: [
                  for (final bot in widget.bots)
                    DropdownMenuItem(
                        value: '${bot['id']}',
                        child: Text('${bot['name'] ?? 'Bot'}'))
                ],
                onChanged: (value) {
                  if (value != null) setDialogState(() => botId = value);
                },
              ),
              const SizedBox(height: 8),
              DropdownButtonFormField<String>(
                isExpanded: true,
                itemHeight: null,
                initialValue: delivery,
                decoration: InputDecoration(
                    labelText: _webhookText(context, 'On delivery', '收到事件时')),
                items: [
                  DropdownMenuItem(
                      value: 'run',
                      child: Text(_webhookText(
                          context, 'Start an agent run', '启动 Agent 任务'))),
                  DropdownMenuItem(
                      value: 'post',
                      child: Text(_webhookText(
                          context, 'Post to a conversation', '发到会话'))),
                ],
                onChanged: (value) {
                  if (value != null) setDialogState(() => delivery = value);
                },
              ),
              const SizedBox(height: 8),
              TextField(
                  controller: events,
                  decoration: InputDecoration(
                      labelText: _webhookText(
                          context, 'Event names (optional)', '事件名称（可选）'),
                      helperMaxLines: 4,
                      helperText: _webhookText(
                          context,
                          'Comma-separated; leave blank to accept any event.',
                          '用逗号分隔；留空表示接受任意事件。'))),
              const SizedBox(height: 8),
              // Keep the same EditableText subtree across window/IME changes.
              LayoutBuilder(builder: (context, bounds) {
                final stack = bounds.maxWidth < 300 ||
                    MediaQuery.textScalerOf(context).scale(14) > 17;
                final width = stack ? bounds.maxWidth : (bounds.maxWidth - 8) / 2;
                return Wrap(spacing: 8, runSpacing: 8, children: [
                  for (final (controller, label) in [
                    (filterKey, _webhookText(context, 'Payload field', '事件字段')),
                    (filterValue, _webhookText(context, 'Must equal', '必须等于')),
                  ])
                    SizedBox(width: width, child: TextField(
                      controller: controller,
                      decoration: InputDecoration(labelText: label),
                    )),
                ]);
              }),
            ]),
          ),
          actions: [
            TextButton(
                onPressed: () => Navigator.pop(dialogContext),
                child: Text(_webhookText(context, 'Cancel', '取消'))),
            FilledButton(
                onPressed: () {
                  if (name.text.trim().isEmpty || prompt.text.trim().isEmpty)
                    return;
                  final eventTypes = events.text
                      .split(',')
                      .map((part) => part.trim())
                      .where((part) => part.isNotEmpty)
                      .toList();
                  final key = filterKey.text.trim();
                  final filter =
                      key.isEmpty ? null : {key: filterValue.text.trim()};
                  Navigator.pop(dialogContext, <String, Object?>{
                    'name': name.text.trim(),
                    'prompt': prompt.text.trim(),
                    'botId': botId,
                    'enabled': true,
                    'delivery': delivery,
                    if (eventTypes.isNotEmpty) 'eventTypes': eventTypes,
                    if (filter != null) 'payloadFilter': filter,
                  });
                },
                child: Text(_webhookText(context, 'Create', '创建'))),
          ],
        ),
      ),
    );
    name.dispose();
    prompt.dispose();
    events.dispose();
    filterKey.dispose();
    filterValue.dispose();
    return value;
  }

  Future<void> _showCredential(String value) async {
    await showDialog<void>(
      context: context,
      builder: (context) => AlertDialog(
        title: Text(
            _webhookText(context, 'Copy webhook address', '复制 Webhook 地址')),
        content: MozeSelectableText(value),
        actions: [
          TextButton(
              onPressed: () => Navigator.pop(context),
              child: Text(_webhookText(context, 'Done', '完成'))),
          FilledButton.icon(
            onPressed: () {
              unawaited(Clipboard.setData(ClipboardData(text: value)));
              Navigator.pop(context);
            },
            icon: const AppIcon(Icons.copy),
            label: Text(_webhookText(context, 'Copy', '复制')),
          ),
        ],
      ),
    );
  }

  Future<void> _showAddress(Map<String, Object?> hook) async {
    try {
      final result = await _webhookChannel.invokeMapMethod<String, Object?>(
          'getWebhookAddress', {'id': hook['id']});
      final credential = _credentialUrl(result?['credential']);
      if (!mounted) return;
      if (credential.isEmpty) {
        _notice(_webhookText(
            context,
            'No saved address is available for this trigger.',
            '此触发器没有可恢复的地址。'));
      } else {
        await _showCredential(credential);
      }
    } on PlatformException catch (error) {
      if (mounted)
        _notice(error.message ??
            _webhookText(context, 'Webhook address could not be loaded.',
                '无法读取 Webhook 地址。'));
    }
  }

  Future<void> _toggle(Map<String, Object?> hook, bool enabled) async {
    try {
      await _webhookChannel.invokeMethod<void>('updateWebhook', {
        'id': hook['id'],
        'payload': {'enabled': enabled},
      });
      await _load();
    } on PlatformException catch (error) {
      if (mounted)
        _notice(error.message ??
            _webhookText(
                context, 'Webhook could not be updated.', 'Webhook 更新失败。'));
    }
  }

  Future<void> _delete(Map<String, Object?> hook) async {
    final accepted = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: Text(_webhookText(
            context, 'Delete webhook trigger?', '删除 Webhook 触发器？')),
        content: Text('${hook['name'] ?? ''}'),
        actions: [
          TextButton(
              onPressed: () => Navigator.pop(context, false),
              child: Text(_webhookText(context, 'Cancel', '取消'))),
          FilledButton(
              onPressed: () => Navigator.pop(context, true),
              child: Text(_webhookText(context, 'Delete', '删除'))),
        ],
      ),
    );
    if (accepted != true) return;
    try {
      await _webhookChannel
          .invokeMethod<void>('deleteWebhook', {'id': hook['id']});
      await _load();
    } on PlatformException catch (error) {
      if (mounted)
        _notice(error.message ??
            _webhookText(
                context, 'Webhook could not be deleted.', 'Webhook 删除失败。'));
    }
  }

  void _notice(String message) {
    if (mounted)
      ScaffoldMessenger.of(context)
          .showSnackBar(SnackBar(content: Text(message)));
  }

  @override
  Widget build(BuildContext context) => Scaffold(
        appBar: AppBar(
          title: Text(_webhookText(context, 'Webhook triggers', 'Webhook 触发器')),
          actions: [
            IconButton(
                onPressed: () => Navigator.of(context).push<void>(
                    MozePageRoute(
                        builder: (_) =>
                            const MozeLayoutEditorPage(pageId: 'tasks'))),
                tooltip: _webhookText(context, 'Edit this page', '编辑此页'),
                icon: const AppIcon(Icons.tune)),
            IconButton(
                onPressed: _load,
                tooltip: _webhookText(context, 'Refresh', '刷新'),
                icon: const AppIcon(Icons.refresh)),
            IconButton(
                onPressed: _create,
                tooltip: _webhookText(context, 'Add trigger', '添加触发器'),
                icon: const AppIcon(Icons.add)),
          ],
        ),
        body: _loading
            ? const Center(child: CircularProgressIndicator())
            : _error != null
                ? Center(
                    child: SingleChildScrollView(
                      padding: const EdgeInsets.all(MozeStyle.gutter),
                      child: MozeFeedback(title: _error!, error: true,
                        actionLabel: _webhookText(context, 'Retry', '重试'),
                        onAction: _load),
                    ))
                : ListView(
                    padding: const EdgeInsets.fromLTRB(16, 8, 16, 28),
                    children: [
                      Card(
                          color: context.raisedSurfaceLevel.colorOf(Theme.of(context).colorScheme),
                          shape: AppShape.lg,
                          elevation: 0,
                          margin: const EdgeInsets.only(bottom: 12),
                          child: ListTile(
                        titleTextStyle: MozeStyle.title(context),
                        subtitleTextStyle: MozeStyle.metadata(context),
                        leading: AppIcon(_ingress['available'] == true
                            ? Icons.link : Icons.link_off,
                            color: _ingress['available'] == true
                                ? Theme.of(context).colorScheme.primary
                                : MozeStyle.color(context, MozeTone.attention)),
                        title: Text(_ingress['available'] == true
                            ? _webhookText(context, 'Webhook endpoint ready',
                                'Webhook 地址可用')
                            : _webhookText(
                                context,
                                'Webhook endpoint unavailable',
                                'Webhook 地址暂不可用')),
                        subtitle: Text(
                            '${_ingress['baseUrl'] ?? _ingress['error'] ?? ''}'),
                      )),
                      if (_webhooks.isEmpty)
                        Padding(
                            padding: const EdgeInsets.all(28),
                            child: Text(
                                _webhookText(
                                    context,
                                    'No webhook triggers yet.',
                                    '还没有 Webhook 触发器。'),
                                textAlign: TextAlign.center)),
                      for (final hook in _webhooks)
                        Card(
                          color: context.raisedSurfaceLevel.colorOf(Theme.of(context).colorScheme),
                          shape: AppShape.lg,
                          elevation: 0,
                          margin: const EdgeInsets.only(bottom: 8),
                          child: ExpansionTile(
                            expansionAnimationStyle: MozeMotion.style(context),
                            shape: AppShape.lg,
                            collapsedShape: AppShape.lg,
                            tilePadding: const EdgeInsets.symmetric(horizontal: 12),
                            childrenPadding: const EdgeInsets.only(bottom: 8),
                            leading: const AppIcon(Icons.bolt_outlined, size: MozeStyle.iconSize),
                            title: Text('${hook['name'] ?? 'Webhook'}'),
                            subtitle: Text([
                              _botName(hook['botId']),
                              if (hook['eventTypes'] is List &&
                                  (hook['eventTypes'] as List).isNotEmpty)
                                (hook['eventTypes'] as List).join(', '),
                              if ((hook['lastReceivedAt'] as num? ?? 0) > 0)
                                _webhookText(
                                    context,
                                    'Last received ${DateTime.fromMillisecondsSinceEpoch((hook['lastReceivedAt'] as num).toInt()).toLocal()}',
                                    '最近收到 ${DateTime.fromMillisecondsSinceEpoch((hook['lastReceivedAt'] as num).toInt()).toLocal()}'),
                            ].where((part) => part.isNotEmpty).join(' · ')),
                            trailing:
                                Row(mainAxisSize: MainAxisSize.min, children: [
                              Switch.adaptive(
                                  value: hook['enabled'] == true,
                                  onChanged: (value) =>
                                      unawaited(_toggle(hook, value))),
                              const Icon(Icons.expand_more),
                            ]),
                            children: [
                              Padding(
                                  padding: const EdgeInsets.symmetric(
                                      horizontal: 16),
                                  child: Align(
                                      alignment: Alignment.centerLeft,
                                      child: Text('${hook['prompt'] ?? ''}'))),
                              for (final attempt in _attempts
                                  .where((item) =>
                                      '${item['webhookId'] ?? ''}' ==
                                      '${hook['id'] ?? ''}')
                                  .take(4))
                                ListTile(
                                    dense: true,
                                    title: Text('${attempt['outcome'] ?? ''}'),
                                    subtitle: Text(
                                        '${attempt['eventName'] ?? ''}${attempt['reason'] == null ? '' : ' · ${attempt['reason']}'}',
                                        maxLines: 3,
                                        overflow: TextOverflow.ellipsis)),
                              OverflowBar(children: [
                                if ('${hook['resultsThreadId'] ?? ''}'
                                    .isNotEmpty)
                                  TextButton.icon(
                                    onPressed: () => unawaited(
                                        widget.onOpenThread(
                                            '${hook['botId'] ?? ''}',
                                            '${hook['resultsThreadId']}')),
                                    icon: const AppIcon(Icons.forum_outlined),
                                    label: Text(_webhookText(
                                        context, 'Open results', '查看结果')),
                                  ),
                                TextButton.icon(
                                    onPressed: () =>
                                        unawaited(_showAddress(hook)),
                                    icon: const AppIcon(Icons.copy_outlined),
                                    label: Text(_webhookText(
                                        context, 'Copy address', '复制地址'))),
                                TextButton.icon(
                                    style: TextButton.styleFrom(foregroundColor: Theme.of(context).colorScheme.error),
                                    onPressed: () => unawaited(_delete(hook)),
                                    icon: const AppIcon(Icons.delete_outline),
                                    label: Text(
                                        _webhookText(context, 'Delete', '删除'))),
                              ]),
                            ],
                          ),
                        ),
                    ],
                  ),
      );
}
