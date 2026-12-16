part of 'main.dart';

class FlutterDataPage extends StatefulWidget {
  const FlutterDataPage(
      {required this.surface,
      required this.bots,
      required this.onOpenChat,
      this.fileThreads,
      this.embedded = false,
      super.key});
  final Set<String>? fileThreads;
  final String surface;
  final List<Map<String, Object?>> bots;
  final Future<void> Function(String botId, String? threadId) onOpenChat;
  final bool embedded;

  @override
  State<FlutterDataPage> createState() => _FlutterDataPageState();
}

class _FlutterDataPageState extends State<FlutterDataPage> {
  Map<String, Object?> _data = const {};
  bool _loading = true;
  String? _error;
  String _range = 'week';
  final _filesKey = GlobalKey<_WorkspaceFilesState>();
  WorkspaceTicket? _filesTicket;
  int _snapshotRevision = 0;

  @override
  void initState() {
    super.initState();
    unawaited(_load());
  }

  void _invalidateFiles() {
    if (!mounted || widget.surface != 'files') return;
    setState(() {
      _snapshotRevision++;
      _filesTicket = null;
      _data = const {};
      _loading = false;
      _error = _text(
          context, 'Workspace changed. Refresh to continue.', '工作区已切换，请刷新。');
    });
  }

  Future<void> _load() async {
    if (!mounted) return;
    final revision = ++_snapshotRevision;
    final surface = widget.surface;
    bool current() =>
        mounted && revision == _snapshotRevision && widget.surface == surface;
    void failed([String? reason]) {
      if (!current()) return;
      final message = reason ??
          _text(
              context, 'Could not refresh this page. Try again.', '刷新失败，请重试。');
      setState(() {
        if (surface == 'files') {
          _data = const {};
          _filesTicket = null;
        }
        _error = message;
        _loading = false;
      });
      if (_data.isNotEmpty) _notice(message);
    }

    setState(() {
      _loading = true;
      _error = null;
    });
    try {
      final epoch = WorkspaceScope.epoch;
      final ticket = surface == 'files' ? await WorkspaceScope.capture() : null;
      if (!mounted || !current()) return;
      if (ticket != null && !ticket.isLocal) {
        failed(_text(
            context,
            'Use the selected Mac’s authorized file transfer to retrieve files.',
            '请通过已选 Mac 的授权文件传输取回文件。'));
        return;
      }
      final value = await _native.invokeMapMethod<String, Object?>(
          'getSurfaceSnapshot',
          {'surface': surface, if (surface == 'usage') 'range': _range});
      // An older result must never replace a newer source or a completed
      // rename/delete refresh. A native diagnostic can include private paths.
      if (!current()) return;
      if (value == null || (value['error'] != null && value['error'] != '')) {
        failed();
        return;
      }
      if (surface == 'files') {
        final supplied = value['activeWorkspace'];
        final pinned = WorkspaceScope.parse(supplied);
        if (WorkspaceScope.epoch != epoch ||
            WorkspaceScope.switching ||
            (ticket == null && value.containsKey('workspaceRoot')) ||
            (supplied != null &&
                (pinned == null ||
                    pinned.scope != ticket?.scope ||
                    pinned.nativeEpoch != ticket?.nativeEpoch)) ||
            (ticket != null && !await ticket.verify())) {
          failed();
          return;
        }
        if (!current()) return;
      }
      setState(() {
        _filesTicket = ticket;
        _data = value;
        _error = null;
        _loading = false;
      });
    } on PlatformException {
      failed();
    } on MissingPluginException {
      failed();
    }
  }

  Future<void> _importFiles() async => _filesKey.currentState?.importFiles();
  Future<void> _selectFileFilters() async =>
      _filesKey.currentState?.selectFileFilters();

  void _notice(String text) {
    if (mounted) {
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(text)));
    }
  }

  @override
  Widget build(BuildContext context) {
    final title = switch (widget.surface) {
      'rooms' => _text(context, 'Rooms', '房间'),
      'files' => _text(context, 'Files', '文件'),
      _ => _text(context, 'Usage', '用量'),
    };
    final body = _loading && _data.isEmpty
        ? const Center(child: CircularProgressIndicator())
        : _error != null && _data.isEmpty
            ? Center(
                child: Column(mainAxisSize: MainAxisSize.min, children: [
                Text(_error!, textAlign: TextAlign.center),
                ElasticPress(
                    child: TextButton.icon(
                        onPressed: _load,
                        icon: const AppIcon(Icons.refresh),
                        label: Text(_text(context, 'Try again', '重试'))))
              ]))
            : switch (widget.surface) {
                'rooms' => _rooms(),
                'files' => _files(),
                _ => _usage(),
              };

    if (widget.embedded) {
      return Column(
        children: [
          if (widget.surface == 'files' || widget.surface == 'rooms')
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 4, 12, 4),
              child: Row(
                children: [
                  Expanded(
                    child: Text(
                      title,
                      style: Theme.of(context)
                          .textTheme
                          .titleSmall
                          ?.copyWith(fontWeight: FontWeight.w600),
                    ),
                  ),
                  if (widget.surface == 'rooms')
                    IconButton(
                      tooltip: _text(context, 'New room', '新建房间'),
                      onPressed: _createRoom,
                      icon: const AppIcon(Icons.add),
                    ),
                  if (widget.surface == 'files') ...[
                    IconButton(
                      tooltip:
                          _text(context, 'Filter and sort files', '筛选和排序文件'),
                      onPressed: _selectFileFilters,
                      icon: const AppIcon(Icons.filter_list),
                    ),
                    IconButton(
                      tooltip: _text(context, 'Import files', '导入文件'),
                      onPressed: _filesTicket?.isCurrent == true &&
                              widget.fileThreads == null
                          ? () => unawaited(_importFiles())
                          : null,
                      icon: const AppIcon(Icons.file_upload_outlined),
                    ),
                  ],
                  IconButton(
                    tooltip: _text(context, 'Refresh', '刷新'),
                    onPressed: _load,
                    icon: const AppIcon(Icons.refresh),
                  ),
                ],
              ),
            ),
          Expanded(child: body),
        ],
      );
    }

    return Scaffold(
      appBar: AppBar(
        leading: const BackButton(),
        title: Text(title),
        actions: [
          if (widget.surface == 'rooms')
            ElasticPress(
                child: IconButton(
                    tooltip: _text(context, 'New room', '新建房间'),
                    onPressed: _createRoom,
                    icon: const AppIcon(Icons.add))),
          if (widget.surface == 'files')
            ElasticPress(
              child: IconButton(
                tooltip: _text(context, 'Filter and sort files', '筛选和排序文件'),
                onPressed: _selectFileFilters,
                icon: const AppIcon(Icons.filter_list),
              ),
            ),
          if (widget.surface == 'files' && widget.fileThreads == null)
            ElasticPress(
                child: IconButton(
                    tooltip: _text(context, 'Import files', '导入文件'),
                    onPressed: _filesTicket?.isCurrent == true &&
                            widget.fileThreads == null
                        ? () => unawaited(_importFiles())
                        : null,
                    icon: const AppIcon(Icons.file_upload_outlined))),
          ElasticPress(
              child: IconButton(
                  tooltip: _text(context, 'Refresh', '刷新'),
                  onPressed: _load,
                  icon: const AppIcon(Icons.refresh))),
        ],
      ),
      body: body,
    );
  }

  Widget _rooms() {
    final rooms = _maps(_data['rooms']);
    return RefreshIndicator(
      onRefresh: _load,
      child: rooms.isEmpty
          ? ListView(children: [
              const SizedBox(height: 120),
              AppIcon(Icons.forum_outlined,
                  size: 42, color: Theme.of(context).colorScheme.outline),
              const SizedBox(height: 12),
              Center(child: Text(_text(context, 'No rooms yet', '还没有房间'))),
              Center(
                  child: ElasticPress(
                      child: TextButton.icon(
                          onPressed: _createRoom,
                          icon: const AppIcon(Icons.add),
                          label: Text(_text(context, 'Create room', '创建房间'))))),
            ])
          : ListView.builder(
              padding: const EdgeInsets.fromLTRB(16, 4, 16, 24),
              itemCount: rooms.length,
              itemBuilder: (context, index) {
                final room = rooms[index];
                final names = room['memberNames'] is List
                    ? (room['memberNames'] as List).join(', ')
                    : '';
                return WorkbenchGroupRow(
                    index: index,
                    count: rooms.length,
                    indent: 72,
                    child: ElasticPress(
                        child: ListTile(
                      titleTextStyle: MozeStyle.title(context),
                      subtitleTextStyle: MozeStyle.metadata(context),
                      leading: _roomIdentity(room),
                      title: Text('${room['name']}'),
                      subtitle: Text(
                          '${room['memberIds'] is List ? (room['memberIds'] as List).length : 0} · ${room['threadCount'] ?? 0} ${_text(context, 'conversations', '个会话')}${names.isEmpty ? '' : ' · $names'}',
                          maxLines: 2,
                          overflow: TextOverflow.ellipsis),
                      trailing: const AppIcon(Icons.chevron_right),
                      onTap: () =>
                          Navigator.of(context).push<void>(MaterialPageRoute(
                        builder: (_) => FlutterRoomPage(
                            room: room,
                            bots: widget.bots,
                            onChanged: _load,
                            onOpenChat: (threadId) => Navigator.of(context)
                                    .push<void>(MaterialPageRoute(
                                  builder: (_) => FlutterChatPage(
                                      groupId: '${room['id']}',
                                      threadId: threadId),
                                ))),
                      )),
                    )));
              },
            ),
    );
  }

  Widget _roomIdentity(Map<String, Object?> room) {
    final members = (room['memberIds'] as List? ?? const [])
        .map((value) => '$value')
        .toSet();
    final bot = widget.bots
        .where((candidate) => members.contains('${candidate['id']}'))
        .firstOrNull;
    return bot == null
        ? CircleAvatar(
            child: Text('${room['name']}'.characters.first.toUpperCase()))
        : BotIdentity(bot: bot, size: 42);
  }

  Future<void> _createRoom() async {
    final name = TextEditingController();
    final description = TextEditingController();
    final selected = <String>{};
    final created = await showModalBottomSheet<bool>(
      sheetAnimationStyle: MozeMotion.style(context),
      context: context,
      isScrollControlled: true,
      showDragHandle: true,
      builder: (sheetContext) => StatefulBuilder(
        builder: (context, setModalState) => Padding(
          padding: EdgeInsets.fromLTRB(
              20, 8, 20, MediaQuery.viewInsetsOf(context).bottom + 24),
          child: SingleChildScrollView(
            child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(_text(context, 'Create room', '新建房间'),
                      style: Theme.of(context).textTheme.titleLarge),
                  const SizedBox(height: 16),
                  TextField(
                      controller: name,
                      decoration: InputDecoration(
                          labelText: _text(context, 'Room name', '房间名称'),
                          border: const OutlineInputBorder())),
                  const SizedBox(height: 12),
                  TextField(
                      controller: description,
                      minLines: 2,
                      maxLines: 4,
                      decoration: InputDecoration(
                          labelText: _text(
                              context,
                              'Description or bulletin (optional)',
                              '描述或公告（可选）'),
                          border: const OutlineInputBorder())),
                  const SizedBox(height: 16),
                  Text(_text(context, 'Members', '成员'),
                      style: Theme.of(context).textTheme.titleSmall),
                  for (final bot in widget.bots)
                    ElasticPress(
                        child: CheckboxListTile(
                            dense: true,
                            contentPadding: EdgeInsets.zero,
                            value: selected.contains('${bot['id']}'),
                            title: Text('${bot['name']}'),
                            onChanged: (value) => setModalState(() {
                                  if (value == true) {
                                    selected.add('${bot['id']}');
                                  } else {
                                    selected.remove('${bot['id']}');
                                  }
                                }))),
                  const SizedBox(height: 8),
                  SizedBox(
                      width: double.infinity,
                      child: ElasticPress(
                          child: FilledButton(
                              onPressed: () =>
                                  Navigator.pop(sheetContext, true),
                              child: Text(
                                  _text(context, 'Create room', '创建房间'))))),
                ]),
          ),
        ),
      ),
    );
    if (!mounted) {
      _disposeControllersSoon([name, description]);
      return;
    }
    if (created != true) {
      _disposeControllersSoon([name, description]);
      return;
    }
    if (name.text.trim().isEmpty || selected.isEmpty) {
      _notice(_text(context, 'Enter a name and select at least one member.',
          '请填写名称并至少选择一位成员。'));
      _disposeControllersSoon([name, description]);
      return;
    }
    try {
      await _native.invokeMethod<void>('createRoom', {
        'name': name.text.trim(),
        'description': description.text.trim(),
        'memberIds': selected.toList()
      });
      await _load();
    } on PlatformException catch (error) {
      _notice(error.message ?? 'Room could not be created.');
    }
    _disposeControllersSoon([name, description]);
  }

  Widget _files() => _WorkspaceFiles(
        key: _filesKey,
        data: _data,
        ticket: _filesTicket,
        threads: widget.fileThreads,
        reload: _load,
        invalidate: _invalidateFiles,
      );

  Widget _usage() {
    final groups = _maps(_data['groups']);
    final totalTokens = (_data['totalTokens'] as num? ?? 0).toInt();
    final cost = (_data['costUsd'] as num?)?.toDouble() ??
        (_data['estimatedUsd'] as num?)?.toDouble();
    final budget = _data['budget'] is Map
        ? Map<String, Object?>.from(_data['budget'] as Map)
        : null;
    return Column(children: [
      Padding(
          padding: const EdgeInsets.fromLTRB(16, 8, 16, 8),
          child: SegmentedControl<String>(
              segments: [
                ('today', _text(context, 'Today', '今天')),
                ('week', _text(context, '7 days', '7 天')),
                ('month', _text(context, '30 days', '30 天')),
              ],
              value: _range,
              onChanged: (value) {
                setState(() => _range = value);
                unawaited(_load());
              })),
      Expanded(
          child: RefreshIndicator(
              onRefresh: _load,
              child: ListView(
                  padding: const EdgeInsets.fromLTRB(16, 4, 16, 24),
                  children: [
                    Card(
                        child: Padding(
                            padding: const EdgeInsets.all(18),
                            child: Column(
                                crossAxisAlignment: CrossAxisAlignment.start,
                                children: [
                                  Text(_text(context, 'Usage overview', '用量概览'),
                                      style: Theme.of(context)
                                          .textTheme
                                          .titleMedium),
                                  const SizedBox(height: 12),
                                  Wrap(spacing: 24, runSpacing: 10, children: [
                                    _metric(
                                        context,
                                        _text(context, 'Tokens', 'Token'),
                                        _formatCount(totalTokens)),
                                    _metric(
                                        context,
                                        _text(context, 'Turns', '轮次'),
                                        '${_data['turns'] ?? 0}'),
                                    _metric(
                                        context,
                                        _text(context, 'Cost', '费用'),
                                        cost == null
                                            ? _text(context, 'Unpriced', '未计价')
                                            : '\$${cost.toStringAsFixed(2)}'),
                                  ]),
                                ]))),
                    Card(
                      child: ElasticPress(
                        child: ListTile(
                          leading: AppIcon(budget?['exceeded'] == true
                              ? Icons.warning_amber
                              : Icons.savings_outlined),
                          title: Text(_text(context, 'Monthly budget', '月度预算')),
                          subtitle: Text(budget == null
                              ? _text(context, 'Set a monthly spending limit',
                                  '设置每月支出上限')
                              : '${budget['percent'] ?? 0}% · \$${budget['spentUsd'] ?? 0} / \$${budget['monthlyUsd'] ?? 0}'),
                          trailing: const AppIcon(Icons.chevron_right),
                          onTap: () => _editBudget(budget),
                        ),
                      ),
                    ),
                    Padding(
                        padding: const EdgeInsets.fromLTRB(8, 18, 8, 8),
                        child: MozeSectionHeader(
                          _text(context, 'By bot', '按机器人'),
                          trailing: TextButton.icon(
                            onPressed: () => Navigator.of(context).push<void>(
                                MaterialPageRoute(
                                    builder: (_) => const UsageTracesPage())),
                            icon: const AppIcon(Icons.receipt_long_outlined,
                                size: 18),
                            label: Text(_text(context, 'View runs', '运行记录')),
                          ),
                        )),
                    if (groups.isEmpty)
                      Padding(
                          padding: const EdgeInsets.all(20),
                          child: Text(_text(
                              context,
                              'Usage details will appear when there is activity.',
                              '产生用量后会在这里显示明细。'))),
                    for (final (index, group) in groups.indexed)
                      WorkbenchGroupRow(
                        index: index,
                        count: groups.length,
                        indent: MozeStyle.inset,
                        child: _usageGroup(group, totalTokens),
                      ),
                    if ((_data['unpriced'] as num? ?? 0) > 0)
                      Padding(
                          padding: const EdgeInsets.all(8),
                          child: Text(
                              _text(
                                  context,
                                  '${_data['unpriced']} runs have no price data.',
                                  '${_data['unpriced']} 次运行缺少价格数据。'),
                              style: Theme.of(context).textTheme.bodySmall)),
                  ]))),
    ]);
  }

  Widget _usageGroup(Map<String, Object?> item, int total) {
    final ioTokens = (item['input'] as num? ?? 0).toInt() +
        (item['output'] as num? ?? 0).toInt();
    final tokens =
        ioTokens > 0 ? ioTokens : (item['barTokens'] as num? ?? 0).toInt();
    final ratio = total == 0 ? 0.0 : (tokens / total).clamp(0.0, 1.0);
    final cost = (item['costUsd'] as num?)?.toDouble() ??
        (item['estimatedUsd'] as num?)?.toDouble();
    // This row reports values; it isn't a button. Keep the amount readable
    // when the user increases text size or when a budget has many digits.
    return Padding(
      padding: const EdgeInsets.all(MozeStyle.inset),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Wrap(
            alignment: WrapAlignment.spaceBetween,
            crossAxisAlignment: WrapCrossAlignment.center,
            spacing: MozeStyle.gap,
            children: [
              Text('${item['label'] ?? 'Bot'}',
                  style: MozeStyle.title(context)),
              Text(cost == null ? '—' : '\$${cost.toStringAsFixed(2)}',
                  style: MozeStyle.time(context)),
            ],
          ),
          Text(
            '${_formatCount(tokens)} · ${item['turns'] ?? 0} ${_text(context, 'turns', '轮')}',
            style: MozeStyle.time(context),
          ),
          const SizedBox(height: 6),
          LinearProgressIndicator(value: ratio, borderRadius: AppRadius.full),
        ],
      ),
    );
  }

  Future<void> _editBudget(Map<String, Object?>? current) async {
    final amount =
        TextEditingController(text: '${current?['monthlyUsd'] ?? ''}');
    final warning =
        TextEditingController(text: '${current?['warnAtPercent'] ?? 80}');
    final action = await showDialog<String>(
      context: context,
      builder: (context) => AlertDialog(
        title: Text(_text(context, 'Monthly budget', '月度预算')),
        content: Column(mainAxisSize: MainAxisSize.min, children: [
          TextField(
            controller: amount,
            keyboardType: const TextInputType.numberWithOptions(decimal: true),
            decoration: InputDecoration(
              labelText: _text(context, 'Monthly amount (USD)', '每月金额（美元）'),
            ),
          ),
          const SizedBox(height: 12),
          TextField(
            controller: warning,
            keyboardType: TextInputType.number,
            decoration: InputDecoration(
              labelText: _text(context, 'Alert at (%)', '提醒阈值（%）'),
            ),
          ),
        ]),
        actions: [
          if (current != null)
            TextButton(
              onPressed: () => Navigator.pop(context, 'clear'),
              child: Text(_text(context, 'Remove budget', '移除预算')),
            ),
          TextButton(
              onPressed: () => Navigator.pop(context),
              child: Text(_text(context, 'Cancel', '取消'))),
          FilledButton(
              onPressed: () => Navigator.pop(context, 'save'),
              child: Text(_text(context, 'Save', '保存'))),
        ],
      ),
    );
    final monthlyUsd =
        action == 'clear' ? 0.0 : double.tryParse(amount.text.trim());
    final warnAtPercent = int.tryParse(warning.text.trim()) ?? 80;
    _disposeControllersSoon([amount, warning]);
    if (action == null || !mounted) return;
    if (monthlyUsd == null || (monthlyUsd <= 0 && action != 'clear')) {
      _notice(
          _text(context, 'Enter an amount greater than zero.', '请输入大于 0 的金额。'));
      return;
    }
    try {
      await _native.invokeMethod<void>('saveUsageBudget', {
        'monthlyUsd': monthlyUsd,
        'warnAtPercent': warnAtPercent.clamp(1, 100),
      });
      await _load();
      if (!mounted) return;
      _notice(_text(context, 'Budget updated.', '预算已更新。'));
    } on PlatformException catch (error) {
      if (!mounted) return;
      _notice(error.message ??
          _text(context, 'Budget could not be saved.', '预算保存失败。'));
    }
  }

  Widget _metric(BuildContext context, String label, String value) =>
      Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        Text(label, style: MozeStyle.metadata(context)),
        const SizedBox(height: 2),
        Text(value,
            style: AppTextStyle.title3.of(context, emphasized: true).copyWith(
              fontFeatures: const [FontFeature.tabularFigures()],
            ))
      ]);
}

class FlutterRoomPage extends StatefulWidget {
  const FlutterRoomPage(
      {required this.room,
      required this.bots,
      required this.onOpenChat,
      required this.onChanged,
      super.key});
  final Map<String, Object?> room;
  final List<Map<String, Object?>> bots;
  final Future<void> Function(String? threadId) onOpenChat;
  final Future<void> Function() onChanged;

  @override
  State<FlutterRoomPage> createState() => _FlutterRoomPageState();
}

class _FlutterRoomPageState extends State<FlutterRoomPage> {
  late Map<String, Object?> _room = widget.room;

  Future<void> _newThread() async {
    try {
      final threadId = await _native.invokeMethod<String>('createChatThread', {
        'groupId': _room['id'],
      });
      if (threadId != null && mounted) await widget.onOpenChat(threadId);
    } on PlatformException catch (error) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
              content: Text(error.message ?? 'Could not create conversation.')),
        );
      }
    }
  }

  Future<void> _renameRoom() async {
    final controller = TextEditingController(text: '${_room['name'] ?? ''}');
    final name = await showDialog<String>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: Text(_text(dialogContext, 'Rename room', '重命名房间')),
        content: TextField(
          controller: controller,
          autofocus: true,
          textInputAction: TextInputAction.done,
          decoration: InputDecoration(
              labelText: _text(dialogContext, 'Room name', '房间名称')),
        ),
        actions: [
          TextButton(
              onPressed: () => Navigator.pop(dialogContext),
              child: Text(_text(dialogContext, 'Cancel', '取消'))),
          FilledButton(
              onPressed: () =>
                  Navigator.pop(dialogContext, controller.text.trim()),
              child: Text(_text(dialogContext, 'Save', '保存'))),
        ],
      ),
    );
    _disposeControllersSoon([controller]);
    if (name == null || name.isEmpty || !mounted) return;
    try {
      final updated =
          await _native.invokeMapMethod<String, Object?>('updateRoom', {
        'roomId': _room['id'],
        'fields': {'name': name},
      });
      if (!mounted) return;
      setState(() => _room = {..._room, ...?updated});
      await widget.onChanged();
    } on PlatformException catch (error) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(
          content: Text(error.message ??
              _text(context, 'Room could not be renamed.', '无法重命名房间。'))));
    }
  }

  Future<void> _deleteRoom() async {
    final name = '${_room['name'] ?? _text(context, 'this room', '这个房间')}';
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: Text(_text(dialogContext, 'Delete room?', '删除房间？')),
        content: Text(_text(
            dialogContext,
            'Delete “$name”? Its conversations and the bots in it stay; only the shared room is removed.',
            '要删除“$name”吗？房间里的会话和机器人都保留，只会移除这个共享房间。')),
        actions: [
          TextButton(
              key: const ValueKey('room-delete-cancel'),
              onPressed: () => Navigator.pop(dialogContext, false),
              child: Text(_text(dialogContext, 'Cancel', '取消'))),
          FilledButton(
              key: const ValueKey('room-delete-confirm'),
              style: FilledButton.styleFrom(
                  backgroundColor: Theme.of(dialogContext).colorScheme.error,
                  foregroundColor: Theme.of(dialogContext).colorScheme.onError),
              onPressed: () => Navigator.pop(dialogContext, true),
              child: Text(_text(dialogContext, 'Delete room', '删除房间'))),
        ],
      ),
    );
    if (confirmed != true || !mounted) return;
    try {
      await _native.invokeMethod<bool>('deleteRoom', {'roomId': _room['id']});
      if (!mounted) return;
      await widget.onChanged();
      if (mounted) Navigator.of(context).pop();
    } on PlatformException catch (error) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(SnackBar(
            content: Text(error.message ??
                _text(context, 'The room could not be deleted.', '无法删除房间。'))));
      }
    }
  }

  Future<void> _showMembersSheet() async {
    final initial = (_room['memberIds'] as List? ?? const [])
        .map((value) => '$value')
        .toSet();
    final selected = {...initial};
    Map<String, Object?>? updated;
    await showModalBottomSheet<void>(
      sheetAnimationStyle: MozeMotion.style(context),
      context: context,
      isScrollControlled: true,
      showDragHandle: true,
      builder: (sheetContext) => StatefulBuilder(
        builder: (sheetContext, setSheet) => SafeArea(
          child: Padding(
            padding: EdgeInsets.fromLTRB(
                16, 4, 16, MediaQuery.viewInsetsOf(sheetContext).bottom + 20),
            child: Column(mainAxisSize: MainAxisSize.min, children: [
              Align(
                alignment: Alignment.centerLeft,
                child: Text(_text(sheetContext, 'Room members', '房间成员'),
                    style: Theme.of(sheetContext).textTheme.titleMedium),
              ),
              const SizedBox(height: 4),
              Flexible(
                child: ListView(
                  shrinkWrap: true,
                  children: [
                    if (widget.bots.isEmpty)
                      Padding(
                        padding: const EdgeInsets.symmetric(vertical: 12),
                        child: Text(_text(sheetContext,
                            'No bots are available to add.', '没有可添加的机器人。')),
                      )
                    else
                      for (final bot in widget.bots)
                        CheckboxListTile(
                          key: ValueKey('room-member-${bot['id']}'),
                          dense: true,
                          contentPadding: EdgeInsets.zero,
                          value: selected.contains('${bot['id']}'),
                          title: Text('${bot['name'] ?? 'Bot'}'),
                          secondary: BotIdentity(bot: bot, size: 32),
                          onChanged: (value) => setSheet(() {
                            if (value == true) {
                              selected.add('${bot['id']}');
                            } else {
                              selected.remove('${bot['id']}');
                            }
                          }),
                        ),
                  ],
                ),
              ),
              const SizedBox(height: 10),
              SizedBox(
                width: double.infinity,
                child: FilledButton(
                  key: const ValueKey('room-members-save'),
                  onPressed: selected.isEmpty
                      ? null
                      : () async {
                          try {
                            final result = await _native
                                .invokeMapMethod<String, Object?>(
                                    'updateRoom', {
                              'roomId': _room['id'],
                              'fields': {'memberIds': selected.toList()},
                            });
                            updated = result;
                            if (sheetContext.mounted) {
                              Navigator.pop(sheetContext);
                            }
                          } on PlatformException catch (error) {
                            if (!sheetContext.mounted) return;
                            ScaffoldMessenger.of(sheetContext).showSnackBar(
                              SnackBar(
                                  content: Text(error.message ??
                                      _text(
                                          sheetContext,
                                          'Members could not be saved.',
                                          '成员保存失败。'))),
                            );
                          }
                        },
                  child: Text(_text(sheetContext, 'Save members', '保存成员')),
                ),
              ),
            ]),
          ),
        ),
      ),
    );
    if (updated != null && mounted) {
      setState(() => _room = {..._room, ...?updated});
      await widget.onChanged();
    }
  }

  @override
  Widget build(BuildContext context) {
    final threads = _maps(_room['threads']);
    final description = '${_room['description'] ?? ''}'.trim();
    return Scaffold(
        appBar: AppBar(
            title: Text('${_room['name'] ?? _text(context, 'Room', '房间')}'),
            actions: [
              ElasticPress(
                  child: IconButton(
                      key: const ValueKey('room-new-thread'),
                      tooltip: _text(context, 'New conversation', '新建会话'),
                      icon: const AppIcon(Icons.add_comment_outlined),
                      onPressed: _newThread)),
              PopupMenuButton<String>(
                popUpAnimationStyle: MozeMotion.style(context),
                key: const ValueKey('room-menu'),
                tooltip: _text(context, 'Room settings', '房间设置'),
                onSelected: (value) {
                  if (value == 'rename') unawaited(_renameRoom());
                  if (value == 'delete') unawaited(_deleteRoom());
                },
                itemBuilder: (menuContext) => [
                  PopupMenuItem(
                      value: 'rename',
                      child: Text(_text(menuContext, 'Rename room', '重命名房间'))),
                  PopupMenuItem(
                      value: 'delete',
                      child: Text(_text(menuContext, 'Delete room', '删除房间'),
                          style: TextStyle(
                              color: Theme.of(menuContext).colorScheme.error))),
                ],
              ),
            ]),
        body: ListView(
            padding: const EdgeInsets.fromLTRB(16, 8, 16, 24),
            children: [
              if (description.isNotEmpty && description.toLowerCase() != 'null')
                Padding(
                    padding: const EdgeInsets.fromLTRB(8, 4, 8, 12),
                    child: Text(description)),
              ElasticPress(
                  child: ListTile(
                      key: const ValueKey('room-members-tile'),
                      leading: const AppIcon(Icons.group_outlined),
                      title: Text(_text(context, 'Members', '成员')),
                      subtitle: Text(_room['memberNames'] is List
                          ? (_room['memberNames'] as List).join(', ')
                          : ''),
                      trailing: const AppIcon(Icons.edit_outlined),
                      onTap: _showMembersSheet)),
              Padding(
                  padding: const EdgeInsets.fromLTRB(8, 16, 8, 6),
                  child: Text(_text(context, 'Conversations', '会话'),
                      style: Theme.of(context).textTheme.titleMedium)),
              if (threads.isEmpty)
                ElasticPress(
                    child: ListTile(
                        title: Text(
                            _text(context, 'No conversations yet', '还没有会话')),
                        trailing: const AppIcon(Icons.add),
                        onTap: _newThread)),
              for (final (index, thread) in threads.indexed)
                WorkbenchGroupRow(
                    index: index,
                    count: threads.length,
                    child: ElasticPress(
                        child: ListTile(
                            leading: const AppIcon(Icons.chat_bubble_outline),
                            title: Text(
                                '${thread['title'] ?? _text(context, 'Conversation', '会话')}'),
                            subtitle: thread['working'] == true
                                ? Text(_text(context, 'Running', '运行中'))
                                : null,
                            trailing: const AppIcon(Icons.chevron_right),
                            onTap: () =>
                                widget.onOpenChat('${thread['threadId']}')))),
              const SizedBox(height: 12),
              ElasticPress(
                  child: OutlinedButton.icon(
                      onPressed: _showMembersSheet,
                      icon: const AppIcon(Icons.group_outlined),
                      label: Text(
                          _text(context, 'Manage room members', '管理房间成员')))),
            ]));
  }
}

String _formatCount(int value) => value >= 1000000
    ? '${(value / 1000000).toStringAsFixed(1)}M'
    : value >= 1000
        ? '${(value / 1000).toStringAsFixed(1)}K'
        : '$value';
String _formatBytes(int value) => value >= 1048576
    ? '${(value / 1048576).toStringAsFixed(1)} MB'
    : value >= 1024
        ? '${(value / 1024).toStringAsFixed(1)} KB'
        : '$value B';
