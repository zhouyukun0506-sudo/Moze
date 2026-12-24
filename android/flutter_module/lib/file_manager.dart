part of 'main.dart';

// No directory is accepted from free-form input. Every target below is a
// current, visible ancestor in a native workspace scan; native revalidates.
typedef _FileRow = Map<String, Object?>;

class _FileVisit {
  final favorites = <String>{};
  final recent = <String>[];
  String mode = 'all';
  String folder = '';
  String query = '';
  String origin = 'all';
  String type = 'all';
  String date = 'all';
  String sort = 'recent';
  double offset = 0;
}

// Session-only and bounded: do not persist private paths to logs/preferences.
final _fileVisits = <String, _FileVisit>{};

class _WorkspaceFiles extends StatefulWidget {
  const _WorkspaceFiles(
      {required this.data,
      required this.ticket,
      required this.threads,
      required this.reload,
      required this.invalidate,
      required super.key});
  final _FileRow data;
  final WorkspaceTicket? ticket;
  final Set<String>? threads;
  final Future<void> Function() reload;
  final VoidCallback invalidate;
  @override
  State<_WorkspaceFiles> createState() => _WorkspaceFilesState();
}

class _WorkspaceFilesState extends State<_WorkspaceFiles> {
  final _search = TextEditingController();
  final _focus = FocusNode();
  final _selected = <String>{};
  late ScrollController _scroll;
  late _FileVisit _visit;
  String? _sessionKey;
  String _root = '';
  Set<String> _capabilities = {};
  Map<String, _FileRow> _entries = {};
  Map<String, _FileRow> _bin = {};
  final _folders = <String>{};
  bool _busy = false;
  bool _cancel = false;
  int _done = 0, _total = 0;
  int _revision = 0;

  bool get _trash => _visit.mode == 'trash';
  bool get _foldersMode => _visit.mode == 'folders';
  bool get _canManage =>
      widget.ticket?.isCurrent == true &&
      widget.ticket?.isLocal == true &&
      widget.threads == null &&
      _root.isNotEmpty;
  bool get _hasTrash => _capabilities.containsAll({'trash', 'restore'});
  bool get _mac => Theme.of(context).platform == TargetPlatform.macOS;
  String _localizedSourceName(String raw) {
    final value = raw.trim();
    if (value.isEmpty) return value;
    switch (value.toLowerCase()) {
      case 'this device':
      case 'local':
        return _text(context, 'This device', '本机');
      case 'this mac':
        return _text(context, 'This Mac', '本机 Mac');
      default:
        return value;
    }
  }

  String get _rootName {
    final raw = widget.data['workspaceName'] ?? widget.ticket?.label;
    if (raw is String && raw.trim().isNotEmpty) {
      return _localizedSourceName(raw);
    }
    return _text(context, 'Workspace', '工作区');
  }
  String _baseName(String path) => path.split('/').last;
  String _parent(String path) => path.substring(0, path.lastIndexOf('/'));
  String _relative(String path) =>
      path.startsWith('$_root/') ? path.substring(_root.length + 1) : '';
  bool _validPath(String path) =>
      path.startsWith('/') &&
      !path.contains('\u0000') &&
      !path.contains('\\') &&
      path
          .substring(1)
          .split('/')
          .every((p) => p.isNotEmpty && p != '.' && p != '..');
  bool _inWorkspace(String path) =>
      _root.isNotEmpty &&
      _validPath(path) &&
      path.startsWith('$_root/') &&
      !_relative(path).split('/').any((s) => s.startsWith('.'));
  // Android stores .moze-trash/id/<relative path> below the root.
  // macOS uses <original folder>/.moze-trash/id/<file name>.
  bool _inTrash(String path) {
    if (_root.isEmpty || !_validPath(path) || !path.startsWith('$_root/')) {
      return false;
    }
    final parts = _relative(path).split('/');
    final marker = parts.indexOf('.moze-trash');
    if (parts.length < 3 ||
        marker < 0 ||
        (marker != 0 && marker != parts.length - 3)) {
      return false;
    }
    parts.removeAt(marker);
    return !parts.any((p) => p.startsWith('.'));
  }

  String _path(_FileRow row) => row['path'] as String;
  bool _current(_FileRow row) =>
      identical((_trash ? _bin : _entries)[_path(row)], row);
  bool _manageable(_FileRow row) =>
      _canManage &&
      _current(row) &&
      row['originKind'] == 'workspace' &&
      (_trash ? _inTrash(_path(row)) : _inWorkspace(_path(row)));
  String get _fileType => _visit.type;
  set _fileType(String v) => _visit.type = v;
  String get _fileDate => _visit.date;
  set _fileDate(String v) => _visit.date = v;
  String get _fileSort => _visit.sort;
  set _fileSort(String v) => _visit.sort = v;

  @override
  void initState() {
    super.initState();
    _accept();
  }

  @override
  void didUpdateWidget(_WorkspaceFiles oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (!identical(oldWidget.data, widget.data) ||
        !setEquals(oldWidget.threads, widget.threads)) {
      _accept();
    }
  }

  @override
  void dispose() {
    _remember();
    _scroll.dispose();
    _focus.dispose();
    _search.dispose();
    super.dispose();
  }

  void _remember() {
    if (_scroll.hasClients) _visit.offset = _scroll.offset;
    _visit.query = _search.text;
  }

  void _accept() {
    _revision++;
    _selected.clear();
    _root = widget.data['workspaceRoot'] is String
        ? widget.data['workspaceRoot'] as String
        : '';
    if (!_validPath(_root)) _root = '';
    final threads = widget.threads?.toList()?..sort();
    final key = jsonEncode(
        [widget.ticket?.scope, widget.data['workspaceId'], _root, threads]);
    _capabilities = (widget.data['fileOps'] as List? ?? const [])
        .whereType<String>()
        .toSet();
    if (key != _sessionKey) {
      if (_sessionKey != null) {
        _remember();
        _scroll.dispose();
        _focus.unfocus();
      }
      _sessionKey = key;
      _visit =
          _canManage ? (_fileVisits.remove(key) ?? _FileVisit()) : _FileVisit();
      if (_canManage) {
        _fileVisits[key] = _visit;
        if (_fileVisits.length > 16) _fileVisits.remove(_fileVisits.keys.first);
      }
      _scroll = ScrollController(
          initialScrollOffset: _visit.offset, keepScrollOffset: false);
      _scroll.addListener(() {
        if (_scroll.hasClients) _visit.offset = _scroll.offset;
      });
      _search.text = _visit.query;
    }
    _entries = {};
    _bin = {};
    _folders.clear();
    if (_root.isNotEmpty) _folders.add(_root);
    for (final row in _maps(widget.data['files'])) {
      final path = row['path'];
      if (path is! String ||
          !_validPath(path) ||
          row['name'] != _baseName(path) ||
          !(widget.threads?.contains(row['threadId']) ?? true)) {
        continue;
      }
      if (row['originKind'] == 'workspace' && _root.isNotEmpty) {
        if (!_inWorkspace(path)) continue;
        var parent = _parent(path);
        while (parent != _root && _folders.add(parent)) {
          parent = _parent(parent);
        }
      }
      _entries[path] = row;
    }
    if (_canManage && _hasTrash) {
      for (final row in _maps(widget.data['trashedFiles'])) {
        final path = row['path'];
        if (path is String &&
            _inTrash(path) &&
            row['name'] == _baseName(path)) {
          _bin[path] = row;
        }
      }
    }
    if (_trash && !_hasTrash) _visit.mode = 'all';
    if (!_folders.contains(_visit.folder)) _visit.folder = _root;
    _visit.recent.removeWhere((p) => !_entries.containsKey(p));
    _visit.favorites.removeWhere((p) => !_folders.contains(p));
  }

  void _notice(String text) {
    if (mounted) showMozeNotice(context, text);
  }

  void _resetList() {
    _selected.clear();
    _visit.offset = 0;
    if (_scroll.hasClients) _scroll.jumpTo(0);
  }

  void _view(String mode, {String? directory}) {
    if (_busy) return;
    setState(() {
      _visit.mode = mode;
      _visit.folder = directory ?? _root;
      _visit.origin = 'all';
      _search.clear();
      _resetList();
    });
  }

  void _back() {
    if (_selected.isNotEmpty) {
      setState(_selected.clear);
      return;
    }
    if (_foldersMode && _visit.folder != _root) {
      _view('folders', directory: _parent(_visit.folder));
      return;
    }
    if (_visit.mode != 'all') _view('all');
  }

  void _opened(_FileRow file) {
    if (!_current(file)) return;
    final p = _path(file);
    _visit.recent
      ..remove(p)
      ..insert(0, p);
    if (_visit.recent.length > 32) _visit.recent.removeLast();
  }

  Future<bool> _verify(int rev, [_FileRow? row]) async {
    if (!mounted || rev != _revision || (row != null && !_current(row))) {
      return false;
    }
    final ticket = widget.ticket;
    final valid = ticket != null && ticket.isLocal && await ticket.verify();
    if (!mounted || rev != _revision) return false;
    if (!valid) {
      widget.invalidate();
      return false;
    }
    return row == null || _current(row);
  }

  _FileRow _args([_FileRow? file]) => {
        'workspaceRoot': _root,
        if (widget.ticket?.nativeEpoch != null)
          'workspaceEpoch': widget.ticket!.nativeEpoch,
        if (file != null) ...{
          'path': _path(file),
          if (file['size'] is num) 'expectedSize': file['size'],
          if (file['modified'] is num) 'expectedModified': file['modified'],
        },
      };
  Future<void> importFiles() async {
    if (_busy || !_canManage) return;
    final rev = _revision;
    setState(() => _busy = true);
    try {
      if (!await _verify(rev) || !mounted) return;
      final result = await _native.invokeMapMethod<String, Object?>(
          'importWorkspaceFiles', _args());
      if (!await _verify(rev) || !mounted) return;
      final count = result?['count'];
      final fail = result?['failedCount'] ?? 0;
      final dup = result?['duplicateCount'] ?? 0;
      if (count is! int ||
          count < 0 ||
          fail is! int ||
          fail < 0 ||
          dup is! int ||
          dup < 0) {
        throw const FormatException();
      }
      if (count + fail + dup > 0) {
        _notice(_text(
            context,
            '$count imported · $dup duplicates · $fail failed',
            '已导入 $count · 重复 $dup · 失败 $fail'));
        if (count > 0) await widget.reload();
      }
    } catch (_) {
      if (mounted && rev == _revision) {
        _notice(_text(
            context,
            'Import could not be confirmed. Refresh the folder.',
            '无法确认导入结果，请刷新文件夹。'));
      }
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  List<_FileRow> _results() {
    final q = _search.text.trim().toLowerCase();
    final age = int.tryParse(_fileDate);
    final cutoff = age == null
        ? 0
        : DateTime.now().subtract(Duration(days: age)).millisecondsSinceEpoch;
    final rows = (_trash ? _bin : _entries).values.where((file) {
      final path = _path(file);
      if (_visit.mode == 'favorites') return false;
      if (_visit.mode == 'recent' && !_visit.recent.contains(path)) {
        return false;
      }
      if (_foldersMode &&
          (file['originKind'] != 'workspace' ||
              (q.isEmpty
                  ? _parent(path) != _visit.folder
                  : !path.startsWith('${_visit.folder}/')))) {
        return false;
      }
      if (_visit.origin != 'all' && _visit.origin != file['originKind']) {
        return false;
      }
      if (q.isNotEmpty &&
          !'${file['name']} ${file['origin'] ?? ''} ${_trash ? '' : _relative(path)}'
              .toLowerCase()
              .contains(q)) {
        return false;
      }
      final modified = (file['modified'] as num?) ?? 0;
      if (modified != 0 && modified < cutoff) return false;
      final image =
          file['isImage'] == true || '${file['mime']}'.startsWith('image/');
      return switch (_fileType) {
        'images' => image,
        'text' => file['isText'] == true,
        'other' => !image && file['isText'] != true,
        _ => true,
      };
    }).toList();
    rows.sort((a, b) {
      final result = _visit.mode == 'recent'
          ? _visit.recent
              .indexOf(_path(a))
              .compareTo(_visit.recent.indexOf(_path(b)))
          : switch (_fileSort) {
              'name' => '${a['name']}'
                  .toLowerCase()
                  .compareTo('${b['name']}'.toLowerCase()),
              'size' =>
                ((b['size'] as num?) ?? 0).compareTo((a['size'] as num?) ?? 0),
              _ => ((b['modified'] as num?) ?? 0)
                  .compareTo((a['modified'] as num?) ?? 0),
            };
      return result == 0 ? _path(a).compareTo(_path(b)) : result;
    });
    return rows;
  }

  void _toggle(_FileRow row) {
    if (_busy || !_manageable(row)) return;
    final p = _path(row);
    setState(() {
      if (!_selected.add(p)) _selected.remove(p);
    });
  }

  void _all(List<_FileRow> rows) {
    if (_busy) return;
    final options = rows.where(_manageable).map(_path).toSet();
    setState(() {
      if (_selected.containsAll(options)) {
        _selected.clear();
      } else {
        _selected.addAll(options);
      }
    });
  }

  String _label(String action) => switch (action) {
        'folders' => _text(context, 'Folders', '按目录浏览'),
        'all' => _text(context, 'All files', '全部文件'),
        'favorites' => _text(context, 'Favorite folders', '收藏目录'),
        'recent' => _text(context, 'Recently opened', '最近打开'),
        'trash' => _text(context, 'Trash', '回收站'),
        'bin' => _text(context, 'Move to Trash', '移到回收站'),
        'restore' => _text(context, 'Restore', '恢复'),
        'copy' => _text(context, 'Copy to…', '复制到…'),
        'move' => _text(context, 'Move to…', '移动到…'),
        'open' => _text(context, 'Open', '打开'),
        'preview' => _text(context, 'Preview', '预览'),
        'select' => _text(context, 'Select', '选择'),
        'details' => _text(context, 'Details', '详情'),
        'save-folder' => _text(context, 'Save to folder', '收进资料夹'),
        'rename' => _text(context, 'Rename', '重命名'),
        'share' => _mac
            ? _text(context, 'Show in Finder', '在访达中显示')
            : _text(context, 'Share or export', '分享或导出'),
        'delete' => _text(context, 'Delete', '删除'),
        _ => '',
      };
  @override
  Widget build(BuildContext context) {
    if (widget.ticket?.isCurrent == false) {
      return Center(
          child: Text(_text(context, 'Workspace changed. Refresh to continue.',
              '工作区已切换，请刷新。')));
    }
    final rows = _results();
    final dirs = (_visit.mode == 'favorites'
            ? _visit.favorites.where((p) =>
                _relative(p).toLowerCase().contains(_search.text.toLowerCase()))
            : _foldersMode && _search.text.isEmpty
                ? _folders
                    .where((p) => p != _root && _parent(p) == _visit.folder)
                : const <String>[])
        .toList()
      ..sort();
    final selected = rows.where((f) => _selected.contains(_path(f))).toList();
    final localBack = TickerMode.valuesOf(context).enabled &&
        !_busy &&
        (_selected.isNotEmpty || _visit.mode != 'all');
    void focusSearch() {
      if (_scroll.hasClients) _scroll.jumpTo(0);
      _focus.requestFocus();
    }

    final content = RefreshIndicator(
        onRefresh: () async {
          if (!_busy) await widget.reload();
        },
        child: CustomScrollView(
            controller: _scroll,
            physics: const AlwaysScrollableScrollPhysics(),
            slivers: [
              SliverToBoxAdapter(
                  child: Padding(
                      padding: const EdgeInsets.fromLTRB(16, 4, 8, 6),
                      child: Row(children: [
                        Expanded(
                            child: MozeSearchField(
                                key: const ValueKey('workspace-files-search'),
                                controller: _search,
                                focusNode: _focus,
                                hint: _text(context, 'Search files', '搜索文件'),
                                onChanged: (v) => setState(_resetList))),
                        if (_canManage)
                          PopupMenuButton<String>(
                              popUpAnimationStyle: MozeMotion.style(context),
                              enabled: !_busy,
                              tooltip: _text(context, 'File view', '文件视图'),
                              icon: const AppIcon(Icons.folder_outlined),
                              onSelected: _view,
                              itemBuilder: (_) => [
                                    for (final mode in [
                                      'all',
                                      'folders',
                                      'recent',
                                      'favorites',
                                      if (_hasTrash) 'trash'
                                    ])
                                      CheckedPopupMenuItem(
                                          value: mode,
                                          checked: _visit.mode == mode,
                                          child: Text(_label(mode))),
                                  ]),
                      ]))),
              SliverToBoxAdapter(
                  child: _visit.mode == 'all'
                      ? Padding(
                          padding: const EdgeInsets.symmetric(
                              horizontal: MozeStyle.gutter),
                          child: SegmentedControl<String>(
                            segments: [
                              ('all', _text(context, 'All', '全部')),
                              ('workspace', _text(context, 'Workspace', '工作区')),
                              ('bot', _text(context, 'Bots', '机器人')),
                              ('thread', _text(context, 'Chats', '会话')),
                            ],
                            value: _visit.origin,
                            onChanged: _busy
                                ? null
                                : (origin) => setState(() {
                                      _visit.origin = origin;
                                      _resetList();
                                    }),
                          ),
                        )
                      : SingleChildScrollView(
                          scrollDirection: Axis.horizontal,
                          padding: const EdgeInsets.symmetric(
                              horizontal: MozeStyle.gutter),
                          child: Row(children: [
                            IconButton(
                                tooltip: _text(context, 'Back', '返回'),
                                onPressed: _busy ? null : _back,
                                icon: const AppIcon(Icons.arrow_back)),
                            if (_foldersMode)
                              ..._breadcrumb()
                            else
                              Text(_label(_visit.mode),
                                  style: MozeStyle.title(context)),
                          ]))),
              if (_canManage && _visit.mode == 'all')
                SliverToBoxAdapter(
                    child: Padding(
                        padding: const EdgeInsets.fromLTRB(16, 5, 16, 3),
                        child: Text(
                            widget.data['truncated'] == true
                                ? _text(
                                    context,
                                    '$_rootName · ${rows.length} shown · partial scan',
                                    '$_rootName · 已显示 ${rows.length} · 部分扫描')
                                : '$_rootName · ${rows.length}',
                            style: MozeStyle.metadata(context),
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis))),
              if (dirs.isNotEmpty)
                SliverPadding(
                  padding: const EdgeInsets.fromLTRB(16, 4, 16, 8),
                  sliver: SliverList.builder(
                    itemCount: dirs.length,
                    itemBuilder: (_, i) => WorkbenchGroupRow(
                      index: i,
                      count: dirs.length,
                      child: _folderItem(dirs[i]),
                    ),
                  ),
                ),
              if (rows.isEmpty && dirs.isEmpty)
                SliverFillRemaining(
                    hasScrollBody: false,
                    child: Center(
                        child: Text(_visit.mode == 'favorites'
                            ? _text(
                                context, 'No favorite folders yet', '暂无收藏目录')
                            : _visit.mode == 'recent'
                                ? _text(context, 'No recently opened files',
                                    '暂无最近打开的文件')
                                : _text(
                                    context, 'No matching files', '没有匹配的文件'))))
              else
                SliverPadding(
                    padding: const EdgeInsets.fromLTRB(16, 4, 16, 20),
                    sliver: SliverList.builder(
                        itemCount: rows.length,
                        itemBuilder: (_, index) => WorkbenchGroupRow(
                              index: index,
                              count: rows.length,
                              selected: _selected.contains(_path(rows[index])),
                              child: _row(rows[index]),
                            ))),
            ]));
    return PredictiveBackStep(
        enabled: localBack,
        identity: (_visit.folder, _selected.length),
        onBack: _back,
        builder: (context, drag) => Transform.translate(
            offset: Offset(36 * drag, 0),
            child: PopScope(
                canPop: !localBack,
                onPopInvokedWithResult: (popped, _) {
                  if (!popped && localBack) _back();
                },
                child: CallbackShortcuts(
                    bindings: {
                      const SingleActivator(LogicalKeyboardKey.keyF,
                          meta: true): focusSearch,
                      const SingleActivator(LogicalKeyboardKey.keyF,
                          control: true): focusSearch,
                      if (!_focus.hasFocus) ...{
                        const SingleActivator(LogicalKeyboardKey.keyA,
                            meta: true): () => _all(rows),
                        const SingleActivator(LogicalKeyboardKey.keyA,
                            control: true): () => _all(rows),
                        if (localBack)
                          const SingleActivator(LogicalKeyboardKey.escape):
                              _back,
                      },
                    },
                    child: Focus(
                        autofocus: _mac,
                        skipTraversal: true,
                        child: Column(children: [
                          Expanded(child: content),
                          if (_busy || selected.isNotEmpty)
                            _actionBar(selected, rows),
                        ]))))));
  }

  List<Widget> _breadcrumb() {
    final crumbs = <String>[_visit.folder];
    while (crumbs.first != _root) {
      crumbs.insert(0, _parent(crumbs.first));
    }
    return [
      for (final path in crumbs) ...[
        if (path != _root) const AppIcon(Icons.chevron_right, size: 16),
        _drop(
            path,
            TextButton(
                onPressed: () => _view('folders', directory: path),
                child: Text(path == _root ? _rootName : _baseName(path)))),
      ],
      if (_visit.folder != _root) _star(_visit.folder),
    ];
  }

  Widget _star(String path) {
    final selected = _visit.favorites.contains(path);
    return IconButton(
        tooltip: selected
            ? _text(context, 'Remove favorite', '取消收藏')
            : _text(context, 'Favorite folder', '收藏目录'),
        onPressed: () => setState(() {
              if (!_visit.favorites.add(path)) _visit.favorites.remove(path);
            }),
        icon: AppIcon(selected ? Icons.star : Icons.star_border));
  }

  Widget _folderItem(String path) => _drop(
      path,
      ListTile(
          contentPadding: const EdgeInsets.symmetric(horizontal: 12),
          titleTextStyle: AppTextStyle.callout.of(context),
          leading: AppIcon(Icons.folder_outlined,
              color: Theme.of(context).colorScheme.primary),
          title: Text(
              _visit.mode == 'favorites' ? _relative(path) : _baseName(path),
              maxLines: 1,
              overflow: TextOverflow.ellipsis),
          trailing: _star(path),
          onTap: () => _view('folders', directory: path)));
  Widget _drop(String path, Widget child) {
    if (!_mac || !_capabilities.contains('move')) return child;
    return DragTarget<_FileRow>(
        onWillAcceptWithDetails: (d) =>
            !_busy && _manageable(d.data) && _parent(_path(d.data)) != path,
        onAcceptWithDetails: (d) =>
            unawaited(_batch('move', [d.data], target: path)),
        builder: (c, active, _) => ColoredBox(
            color: active.isEmpty
                ? Colors.transparent
                : Theme.of(c).colorScheme.secondaryContainer,
            child: child));
  }

  Widget _actionBar(List<_FileRow> selected, List<_FileRow> rows) {
    final total = selected.length;
    final colors = Theme.of(context).colorScheme;
    return Material(
        color: SurfaceLevel.floatingOf(colors).colorOf(colors),
        child: SafeArea(
            top: false,
            child: ConstrainedBox(
                constraints: const BoxConstraints(minHeight: 52),
                child: _busy
                    ? Row(children: [
                        const SizedBox(width: 16),
                        Expanded(
                            child: LinearProgressIndicator(
                                value: _total > 0 ? _done / _total : null)),
                        if (_total > 0) ...[
                          const SizedBox(width: 12),
                          Flexible(
                              child: Text('$_done / $_total',
                                  style: MozeStyle.time(context))),
                          IconButton(
                              tooltip: _text(
                                  context, 'Stop after this file', '当前文件完成后停止'),
                              onPressed: _cancel
                                  ? null
                                  : () => setState(() => _cancel = true),
                              icon: const AppIcon(Icons.close)),
                        ] else
                          const SizedBox(width: 16),
                      ])
                    : SingleChildScrollView(
                        scrollDirection: Axis.horizontal,
                        child: Row(children: [
                          IconButton(
                              tooltip:
                                  _text(context, 'Clear selection', '取消选择'),
                              onPressed: () => setState(_selected.clear),
                              icon: const AppIcon(Icons.close)),
                          Text('$total', style: MozeStyle.title(context)),
                          IconButton(
                              tooltip: _text(context, 'Select all', '全选'),
                              onPressed: () => _all(rows),
                              icon: const AppIcon(Icons.select_all)),
                          for (final (op, icon) in [
                            if (_trash)
                              ('restore', Icons.restore)
                            else ...[
                              ('copy', Icons.copy_outlined),
                              ('move', Icons.drive_file_move_outlined),
                              if (_hasTrash) ('trash', Icons.delete_outline)
                            ],
                          ])
                            if (_capabilities.contains(op))
                              IconButton(
                                  tooltip: _label(op == 'trash' ? 'bin' : op),
                                  icon: AppIcon(icon,
                                      color:
                                          op == 'trash' ? colors.error : null),
                                  onPressed: () =>
                                      unawaited(_batch(op, selected))),
                        ])))));
  }

  List<PopupMenuEntry<String>> _menu(_FileRow row) => [
        for (final choice in [
          if (!_trash && widget.ticket != null) ...[
            'open',
            'preview',
            'save-folder'
          ],
          'details',
          if (_manageable(row)) ...[
            'select',
            if (_trash)
              'restore'
            else ...[
              'share',
              'rename',
              if (_capabilities.contains('copy')) 'copy',
              if (_capabilities.contains('move')) 'move',
              if (_hasTrash)
                'bin'
              else if (!widget.data.containsKey('fileOps'))
                'delete',
            ],
          ]
        ])
          PopupMenuItem<String>(
              value: choice,
              child: Text(_label(choice),
                  style: {'delete', 'bin'}.contains(choice)
                      ? TextStyle(color: Theme.of(context).colorScheme.error)
                      : null)),
      ];
  Future<void> _action(String action, _FileRow row) async {
    if (_busy || !_current(row)) return;
    switch (action) {
      case 'open':
        await _openFile(row);
      case 'preview':
        await _previewFile(row);
      case 'details':
        await _details(row);
      case 'save-folder':
        await _saveFileToContextFolder(row);
      case 'select':
        _toggle(row);
      case 'share':
        await _shareFile(row);
      case 'rename':
        await _renameFile(row);
      case 'delete':
        await _deleteFile(row);
      case 'copy':
      case 'move':
      case 'restore':
      case 'bin':
        await _batch(action == 'bin' ? 'trash' : action, [row]);
    }
  }

  Future<void> _saveFileToContextFolder(_FileRow row) async {
    final ticket = widget.ticket;
    if (ticket == null) return;
    final scope = ticket.scope;
    await MozeContextFolderStore.shared.ensureLoaded(scope);
    if (!mounted) return;
    var folder = MozeContextFolderStore.shared.activeFolderFor(scope);
    folder ??= MozeContextFolderStore.shared.createFolder(
      scope,
      _text(context, 'Selected materials', '资料夹'),
    );
    final name = _displayFileName('${row['name'] ?? ''}');
    final size = (row['size'] as num?)?.toInt();
    MozeContextFolderStore.shared.addItem(
      workspace: scope,
      folderId: folder.id,
      kind: MozeContextItemKind.file,
      title: name,
      content: name,
      fileName: name,
      byteSize: size,
      source: MozeSourceRef(
        workspace: scope,
        deviceId: ticket.computerId ?? 'local',
        displayFileName: name,
        contentDigest: mozeSha256Hex('$name|${size ?? 0}'),
      ),
    );
    if (mounted) {
      ScaffoldMessenger.maybeOf(context)?.showSnackBar(
        SnackBar(
          content: Text(_text(context, 'Saved file to folder', '已将文件收进资料夹')),
        ),
      );
    }
  }

  String _fileModifiedLabel(_FileRow row) {
    final raw = (row['modified'] as num?)?.toInt() ?? 0;
    if (raw <= 0 || raw >= 8640000000000000) return '';
    return mozeV070DateTimeText(
      raw,
      DateTime.now().timeZoneOffset.inMinutes,
    );
  }

  String _filePathTail(_FileRow row) {
    final path = _path(row);
    final parts = path.split('/').where((part) => part.isNotEmpty).toList();
    if (parts.length <= 1) return _baseName(path);
    return '…/${parts.sublist(parts.length - 2).join('/')}';
  }

  String _fileSourceLabel(_FileRow row) {
    final explicit = row['sourceDevice'] ?? widget.data['deviceLabel'];
    if (explicit is String && explicit.trim().isNotEmpty) {
      return _localizedSourceName(explicit);
    }
    final origin = _foldersMode
        ? _text(context, 'File', '文件')
        : _displayFileOrigin(context, '${row['origin'] ?? ''}');
    final device = defaultTargetPlatform == TargetPlatform.macOS
        ? _text(context, 'This Mac', '本机 Mac')
        : _text(context, 'This device', '本机');
    return origin.isEmpty ? device : '$device · $origin';
  }

  String _fileDisplayTitle(_FileRow row) {
    final rawName = '${row['name'] ?? ''}';
    final base = _displayFileName(rawName);
    final parts =
        _path(row).split('/').where((part) => part.isNotEmpty).toList();
    final sameName = _entries.values
        .where((candidate) =>
            _displayFileName('${candidate['name'] ?? ''}') == base)
        .length;
    if ((base == 'SKILL.md' || sameName > 1) && parts.length >= 2) {
      return '${parts[parts.length - 2]}/$base';
    }
    return base;
  }

  List<_FileRow> _sameNameVersions(_FileRow row) {
    if (_trash) return [row];
    final name = '${row['name'] ?? ''}';
    final rows = _entries.values
        .where((candidate) => '${candidate['name'] ?? ''}' == name)
        .toList(growable: false)
      ..sort((a, b) {
        final time = ((b['modified'] as num?) ?? 0)
            .compareTo((a['modified'] as num?) ?? 0);
        if (time != 0) return time;
        return _path(a).compareTo(_path(b));
      });
    return rows.isEmpty ? [row] : rows;
  }

  String _versionDifferenceLabel(_FileRow row) {
    final versions = _sameNameVersions(row);
    if (versions.length <= 1) return '';
    final rank = versions.indexWhere((item) => _path(item) == _path(row)) + 1;
    if (rank <= 0) return '';
    if (rank == 1) {
      return mozeV070Label(
        context,
        'Newest of ${versions.length} same-name files',
        '${versions.length} 份同名文件中较新',
      );
    }
    final newest = versions.first;
    final currentTime = (row['modified'] as num?)?.toInt() ?? 0;
    final newestTime = (newest['modified'] as num?)?.toInt() ?? 0;
    final delta = newestTime - currentTime;
    final age = delta <= 0
        ? mozeV070Label(context, 'same time', '时间相同')
        : delta < 3600000
            ? mozeV070Label(
                context,
                '${(delta / 60000).round()} min older',
                '比最新早 ${(delta / 60000).round()} 分钟',
              )
            : mozeV070Label(
                context,
                '${(delta / 3600000).toStringAsFixed(1)} h older',
                '比最新早 ${(delta / 3600000).toStringAsFixed(1)} 小时',
              );
    final sizeDiff =
        ((row['size'] as num?) ?? 0) == ((newest['size'] as num?) ?? 0)
            ? mozeV070Label(context, 'same size', '大小相同')
            : mozeV070Label(context, 'size differs', '大小不同');
    return mozeV070Label(
      context,
      'Version $rank/${versions.length} · $age · $sizeDiff',
      '同名版本 $rank/${versions.length} · $age · $sizeDiff',
    );
  }

  String _batchScopeKey(_FileRow row) => [
        widget.ticket?.scope ?? '',
        widget.data['workspaceId'] ?? '',
        row['originKind'] ?? '',
        row['botId'] ?? '',
        row['threadId'] ?? '',
      ].join('|');

  Widget _row(_FileRow row) {
    final path = _path(row);
    final selected = _selected.contains(path);
    final selectable = _manageable(row);
    final source = _fileSourceLabel(row);
    final modified = _fileModifiedLabel(row);
    final versionNote = _versionDifferenceLabel(row);
    final firstLine = [
      source,
      if (_filePathTail(row).isNotEmpty) _filePathTail(row),
    ].join(' · ');
    final secondLine = [
      if (modified.isNotEmpty) modified,
      _formatBytes((row['size'] as num? ?? 0).toInt()),
      if (versionNote.isNotEmpty) versionNote,
    ].join(' · ');
    final content = GestureDetector(
        onSecondaryTapDown: (d) async {
          if (_busy) return;
          final box =
              Overlay.of(context).context.findRenderObject() as RenderBox;
          final p = box.globalToLocal(d.globalPosition);
          final action = await showMenu<String>(
              context: context,
              popUpAnimationStyle: MozeMotion.style(context),
              items: _menu(row),
              position:
                  RelativeRect.fromRect(p & Size.zero, Offset.zero & box.size));
          if (mounted && action != null) await _action(action, row);
        },
        child: ElasticPress(
            child: ListTile(
          selected: selected,
          titleTextStyle:
              AppTextStyle.callout.of(context, emphasized: selected),
          subtitleTextStyle: MozeStyle.time(context),
          contentPadding: const EdgeInsetsDirectional.only(start: 12, end: 4),
          leading: _selected.isNotEmpty && selectable
              ? Checkbox(value: selected, onChanged: (_) => _toggle(row))
              : AppIcon(row['isImage'] == true
                  ? Icons.image_outlined
                  : Icons.insert_drive_file_outlined),
          title: Text(
              mozeMiddleEllipsisFilename(_fileDisplayTitle(row)),
              maxLines: 1,
              overflow: TextOverflow.clip),
          subtitle: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(firstLine, maxLines: 1, overflow: TextOverflow.ellipsis),
              Text(secondLine, maxLines: 2, overflow: TextOverflow.ellipsis),
            ],
          ),
          trailing: PopupMenuButton<String>(
              popUpAnimationStyle: MozeMotion.style(context),
              key: ValueKey('file-menu-$path'),
              enabled: !_busy,
              tooltip: _text(context, 'File actions', '文件操作'),
              onSelected: (s) => unawaited(_action(s, row)),
              itemBuilder: (_) => _menu(row)),
          onLongPress: selectable ? () => _toggle(row) : null,
          onTap: _busy
              ? null
              : () {
                  if (_selected.isNotEmpty ||
                      HardwareKeyboard.instance.isMetaPressed ||
                      HardwareKeyboard.instance.isControlPressed) {
                    _toggle(row);
                  } else if (_trash || widget.ticket == null) {
                    unawaited(_details(row));
                  } else {
                    unawaited(_previewFile(row));
                  }
                },
        )));
    if (!_mac || !selectable || _trash || !_capabilities.contains('move')) {
      return content;
    }
    return Draggable<_FileRow>(
        data: row,
        feedback: Material(
            color: SurfaceLevel.floatingOf(Theme.of(context).colorScheme)
                .colorOf(Theme.of(context).colorScheme),
            shape: AppShape.md,
            child: ConstrainedBox(
                constraints: BoxConstraints(
                    maxWidth: MediaQuery.sizeOf(context).width * .6),
                child: Padding(
                    padding: const EdgeInsets.all(12),
                    child: Text('${row['name']}',
                        style: AppTextStyle.callout.of(context),
                        maxLines: 2,
                        overflow: TextOverflow.ellipsis)))),
        child: content);
  }

  Future<void> _details(_FileRow row) async {
    final stamp =
        _fileModifiedLabel(row).isEmpty ? '—' : _fileModifiedLabel(row);
    final relative = _trash ? '' : _relative(_path(row));
    final versions = _sameNameVersions(row);
    final versionNote = _versionDifferenceLabel(row);
    await showDialog<void>(
        context: context,
        builder: (c) => AlertDialog(
                title: Text(_label('details')),
                scrollable: true,
                content: MozeSelectableText([
                  '${row['name']}',
                  _fileSourceLabel(row),
                  if (relative.isNotEmpty)
                    relative
                  else if (!_trash)
                    '${row['origin'] ?? ''}',
                  '${mozeV070Label(context, "Path tail", "路径末段")} ${_filePathTail(row)}',
                  '${mozeV070Label(context, "Modified", "修改时间")} $stamp',
                  '${mozeV070Label(context, "Size", "大小")} ${_formatBytes((row['size'] as num? ?? 0).toInt())}',
                  if (row['mime'] != null)
                    '${mozeV070Label(context, "Type", "类型")} ${row['mime']}',
                  if (versions.length > 1)
                    '${mozeV070Label(context, "Same-name versions", "同名版本")} ${versions.length}'
                        '${versionNote.isEmpty ? '' : ' · $versionNote'}',
                  if (versions.length > 1)
                    mozeV070Label(
                      context,
                      'Compared by source, path, modification time and size; no content hash is claimed here.',
                      '此处按来源、路径、修改时间和大小比较，不声称已做内容摘要核对。',
                    ),
                ].join('\n')),
                actions: [
                  TextButton(
                      onPressed: () => Navigator.pop(c),
                      child: Text(_text(c, 'Close', '关闭')))
                ]));
  }

  Future<String?> _destination(String op, List<_FileRow> selected) async {
    final folders = _folders
        .where((p) =>
            op == 'copy' || selected.every((row) => _parent(_path(row)) != p))
        .toList()
      ..sort();
    return showModalBottomSheet<String>(
        sheetAnimationStyle: MozeMotion.sheetStyle(context),
        context: context,
        showDragHandle: true,
        builder: (c) => SafeArea(
            child: ListView.builder(
                itemCount: folders.length + 1,
                itemBuilder: (_, i) {
                  if (i == 0) {
                    return ListTile(
                        title: Text(_label(op)),
                        subtitle: Text(_text(
                            c,
                            'A number is added if the name is taken.',
                            '同名文件自动加编号，保留两份。')));
                  }
                  final path = folders[i - 1];
                  return ListTile(
                      leading: const AppIcon(Icons.folder_outlined),
                      title: Text(path == _root ? _rootName : _relative(path)),
                      onTap: () => Navigator.pop(c, path));
                })));
  }

  Future<bool> _confirm(String prompt, String label) async =>
      await showDialog<bool>(
          context: context,
          builder: (c) =>
              AlertDialog(scrollable: true, content: Text(prompt), actions: [
                TextButton(
                    onPressed: () => Navigator.pop(c, false),
                    child: Text(_text(c, 'Cancel', '取消'))),
                FilledButton(
                    onPressed: () => Navigator.pop(c, true),
                    child: Text(label)),
              ])) ==
      true;

  Future<bool> _confirmBatch(
    String op,
    List<_FileRow> selected, {
    String? target,
  }) async {
    final totalBytes = selected.fold<int>(
      0,
      (sum, row) => sum + ((row['size'] as num?)?.toInt() ?? 0),
    );
    final impact = switch (op) {
      'copy' => mozeV070Label(
          context,
          'Creates copies in the destination. Existing files are never overwritten; a number is added on a name collision.',
          '在目标目录保留副本；不会覆盖已有文件，同名时自动加编号保留两份。',
        ),
      'move' => mozeV070Label(
          context,
          'Moves these items to the destination. A same-name file is kept beside the moved item, never overwritten.',
          '把这些项目移到目标目录；遇到同名文件会保留两份，不会覆盖。',
        ),
      'trash' => mozeV070Label(
          context,
          'Moves these items to Trash. You can restore them from the File view; nothing is permanently deleted.',
          '把这些项目移到回收站；可从文件视图恢复，不会永久删除。',
        ),
      'restore' => mozeV070Label(
          context,
          'Restores these items to their original folders; an existing same-name file is kept.',
          '将这些项目恢复到原目录；已有同名文件会保留。',
        ),
      _ => _label(op),
    };
    final destination = target == null
        ? ''
        : mozeV070Label(
            context,
            'Destination: ${target == _root ? _rootName : _relative(target)}',
            '目标：${target == _root ? _rootName : _relative(target)}',
          );
    final shown = selected.take(8).toList(growable: false);
    final lines = [
      if (destination.isNotEmpty) destination,
      impact,
      mozeV070Label(
        context,
        '${selected.length} item(s) · ${_formatBytes(totalBytes)} total',
        '共 ${selected.length} 项 · ${_formatBytes(totalBytes)}',
      ),
      '',
      for (final row in shown)
        '• ${_baseName(_path(row))} · ${_fileSourceLabel(row)} · ${_filePathTail(row)} · ${_fileModifiedLabel(row)} · ${_formatBytes((row['size'] as num? ?? 0).toInt())}',
      if (selected.length > shown.length)
        mozeV070Label(
          context,
          '…and ${selected.length - shown.length} more',
          '…另有 ${selected.length - shown.length} 项',
        ),
    ];
    return _confirm(
      lines.join('\n'),
      switch (op) {
        'copy' =>
          _text(context, 'Copy ${selected.length}', '复制 ${selected.length} 项'),
        'move' =>
          _text(context, 'Move ${selected.length}', '移动 ${selected.length} 项'),
        'trash' => _label('bin'),
        'restore' => _text(
            context, 'Restore ${selected.length}', '恢复 ${selected.length} 项'),
        _ => _label(op),
      },
    );
  }

  Future<void> _batch(String op, List<_FileRow> selected,
      {String? target}) async {
    if (_busy ||
        selected.isEmpty ||
        !_capabilities.contains(op) ||
        !selected.every(_manageable)) {
      return;
    }
    if (selected.map(_batchScopeKey).toSet().length != 1) {
      _notice(_text(
        context,
        'Files from different workspaces or accounts cannot be processed in one batch.',
        '不同工作区或账号的文件不能混在同一批处理。',
      ));
      return;
    }
    final rev = _revision;
    final n = selected.length;
    final callerPickedTarget = target != null;
    if (op == 'copy' || op == 'move') {
      if (target == null) {
        target = await _destination(op, selected);
      }
      if (target == null || !_folders.contains(target)) return;
    }
    if (!mounted) return;
    if (n > 1) {
      if (!await _confirmBatch(op, selected, target: target)) {
        return;
      }
    } else if (op == 'trash') {
      if (!await _confirm(
          _text(
              context,
              'Move $n to Trash? You can restore them from File view.',
              '将 $n 个文件移到回收站？可从文件视图恢复。'),
          _label('bin'))) {
        return;
      }
    } else if (op == 'move' && callerPickedTarget) {
      final dir = target == _root ? _rootName : _relative(target!);
      if (!await _confirm(
          _text(context, 'Move to $dir? Existing files are kept.',
              '移动到 $dir？同名文件会保留。'),
          _text(context, 'Move', '移动'))) {
        return;
      }
    }
    if (!mounted || rev != _revision || _busy || !selected.every(_manageable)) {
      return;
    }
    setState(() {
      _busy = true;
      _cancel = false;
      _done = 0;
      _total = n;
    });
    var saved = 0;
    var errors = 0;
    String? resultName;
    try {
      for (final row in selected) {
        if (_cancel) break;
        if (!await _verify(rev, row) || !mounted) return;
        if (_cancel) break;
        try {
          final result = await _native.invokeMapMethod<String, Object?>(
              'mutateWorkspaceFile', {
            ..._args(row),
            'operation': op,
            if (target != null) 'directory': target
          });
          if (!await _verify(rev, row) || !mounted) return;
          final path = result?['path'];
          final name = result?['name'];
          if (path is! String ||
              name is! String ||
              name.isEmpty ||
              path == _path(row) ||
              !(op == 'trash'
                  ? _inTrash(path)
                  : _inWorkspace(path) &&
                      _baseName(path) == name &&
                      (target == null || _parent(path) == target))) {
            throw const FormatException();
          }
          saved++;
          if (name != row['name']) resultName = name;
          if (op != 'copy') _visit.recent.remove(_path(row));
          _selected.remove(_path(row));
        } catch (_) {
          if (!await _verify(rev, row) || !mounted) return;
          errors++;
          // The receipt might be lost after publication. Never retry blindly.
          break;
        }
        setState(() => _done++);
      }
      if (!mounted || rev != _revision) return;
      final summary =
          _text(context, '$saved of $n completed', '$n 项中已完成 $saved 项');
      final details = errors > 0
          ? _text(context, 'Unconfirmed result. Refresh before retrying.',
              '结果未确认，刷新后再重试。')
          : _cancel && saved < n
              ? _text(context, 'Stopped', '已停止')
              : (n == 1 && resultName != null ? resultName : '');
      _notice([summary, if (details.isNotEmpty) details].join(' · '));
      await widget.reload();
    } finally {
      if (mounted) {
        setState(() {
          _busy = false;
          _total = 0;
          _done = 0;
        });
      }
    }
  }

  Future<void> _shareFile(_FileRow file) async {
    final rev = _revision;
    if (!_manageable(file) || _trash || !await _verify(rev, file)) return;
    try {
      final ok =
          await _native.invokeMethod<bool>('shareWorkspaceFile', _args(file));
      if (ok != true) throw const FormatException();
    } catch (_) {
      if (mounted && rev == _revision) {
        _notice(_text(context, 'Could not export this file.', '无法导出此文件。'));
      }
    }
  }

  Future<void> _renameFile(_FileRow file) async {
    if (!_manageable(file) || _trash) return;
    final rev = _revision;
    final controller = TextEditingController(text: '${file['name']}');
    final name = await showDialog<String>(
        context: context,
        builder: (c) => AlertDialog(
                scrollable: true,
                title: Text(_text(c, 'Rename file', '重命名文件')),
                content: TextField(
                    controller: controller,
                    autofocus: true,
                    textInputAction: TextInputAction.done,
                    onSubmitted: (value) => Navigator.pop(c, value.trim()),
                    decoration: InputDecoration(
                        labelText: _text(c, 'File name', '文件名'))),
                actions: [
                  TextButton(
                      onPressed: () => Navigator.pop(c),
                      child: Text(_text(c, 'Cancel', '取消'))),
                  FilledButton(
                      onPressed: () => Navigator.pop(c, controller.text.trim()),
                      child: Text(_label('rename'))),
                ]));
    _disposeControllersSoon([controller]);
    if (name == null ||
        name == file['name'] ||
        !await _verify(rev, file) ||
        !mounted) {
      return;
    }
    final target = '${_parent(_path(file))}/$name';
    if (name.isEmpty ||
        name.contains('/') ||
        !_inWorkspace(target) ||
        _entries.containsKey(target)) {
      _notice(_text(
          context, 'Choose a valid, unused file name.', '请使用有效且未被占用的文件名。'));
      return;
    }
    try {
      final result = await _native.invokeMapMethod<String, Object?>(
          'renameWorkspaceFile', {..._args(file), 'newName': name});
      if (!await _verify(rev, file) || !mounted) return;
      if (result?['path'] != target || result?['name'] != name) {
        throw const FormatException();
      }
      _notice(_text(context, 'File renamed', '文件已重命名'));
      await widget.reload();
    } catch (_) {
      if (mounted && rev == _revision) {
        _notice(_text(
            context,
            'Rename failed. Check the name and whether this file is in use.',
            '重命名失败，请检查重名或会话引用。'));
      }
    }
  }

  // Older hosts predate trash. Require a separate irreversible-action warning;
  // a 406 failed operation never falls through to permanent deletion.
  Future<void> _deleteFile(_FileRow row) async {
    if (!_manageable(row) || widget.data.containsKey('fileOps')) return;
    final rev = _revision;
    final name = row['name'];
    if (!await _confirm(
            _text(
                context,
                'Permanently delete “$name”? This host has no Trash.',
                '永久删除“$name”？此版本没有回收站。'),
            _label('delete')) ||
        !await _verify(rev, row)) {
      return;
    }
    try {
      final ok =
          await _native.invokeMethod<bool>('deleteWorkspaceFile', _args(row));
      if (!await _verify(rev, row) || !mounted) return;
      if (ok != true) throw const FormatException();
      _notice(_text(context, 'File deleted', '文件已删除'));
      await widget.reload();
    } catch (_) {
      if (mounted && rev == _revision) {
        _notice(_text(context, 'Could not confirm deletion. Refresh to check.',
            '无法确认删除结果，请刷新。'));
      }
    }
  }

  Future<void> _openFile(_FileRow row) async {
    final rev = _revision;
    if (!await _verify(rev, row) || !mounted) return;
    try {
      await _native.invokeMethod<void>('openFile', _args(row));
      if (await _verify(rev, row)) _opened(row);
    } catch (_) {
      if (mounted && rev == _revision) {
        _notice(_text(
            context, 'File unavailable. Refresh to check.', '文件不可用，请刷新。'));
      }
    }
  }

  Future<void> _previewFile(_FileRow row) async {
    final rev = _revision;
    if (!await _verify(rev, row) || !mounted) return;
    String? preview;
    if (row['isText'] == true) {
      try {
        preview =
            await _native.invokeMethod<String>('readFilePreview', _args(row));
      } catch (_) {
        if (mounted && rev == _revision) {
          _notice(_text(
              context, 'File unavailable. Refresh to check.', '文件不可用，请刷新。'));
        }
        return;
      }
    }
    if (!await _verify(rev, row) || !mounted) return;
    if (preview != null) _opened(row);
    await showModalBottomSheet<void>(
        sheetAnimationStyle: MozeMotion.sheetStyle(context),
        context: context,
        isScrollControlled: true,
        showDragHandle: true,
        builder: (c) => SizedBox(
            height: MediaQuery.sizeOf(c).height * .8,
            child: CustomScrollView(slivers: [
              SliverToBoxAdapter(
                  child: ListTile(
                      title: Text('${row['name']}',
                          maxLines: 1, overflow: TextOverflow.ellipsis),
                      subtitle: Text('${row['origin'] ?? ''}',
                          maxLines: 1, overflow: TextOverflow.ellipsis),
                      trailing: IconButton(
                          tooltip: _label('open'),
                          onPressed: () {
                            Navigator.pop(c);
                            unawaited(_openFile(row));
                          },
                          icon: const AppIcon(Icons.open_in_new)))),
              SliverToBoxAdapter(
                  child: Padding(
                      padding: const EdgeInsets.all(16),
                      child: preview != null
                          ? MozeSelectableText(preview)
                          : Text(_text(
                              c,
                              'Preview is unavailable for this file.',
                              '暂不支持预览此文件。')))),
            ])));
  }

  Future<void> selectFileFilters() async {
    if (_busy) return;
    final revision = _revision;
    var type = _fileType;
    var date = _fileDate;
    var sort = _fileSort;
    final applied = await showModalBottomSheet<bool>(
      sheetAnimationStyle: MozeMotion.sheetStyle(context),
      context: context,
      isScrollControlled: true,
      showDragHandle: true,
      builder: (sheetContext) => StatefulBuilder(
        builder: (context, setSheetState) => SafeArea(
          child: SingleChildScrollView(
            padding: const EdgeInsets.fromLTRB(20, 4, 20, 24),
            child: Column(mainAxisSize: MainAxisSize.min, children: [
              Align(
                alignment: Alignment.centerLeft,
                child: Text(_text(context, 'Filter files', '筛选文件'),
                    style: Theme.of(context).textTheme.titleLarge),
              ),
              const SizedBox(height: 12),
              DropdownButtonFormField<String>(
                isExpanded: true,
                initialValue: type,
                decoration: InputDecoration(
                    labelText: _text(context, 'File type', '文件类型')),
                items: [
                  ('all', 'All types', '全部类型'),
                  ('images', 'Images', '图片'),
                  ('text', 'Text and documents', '文本和文档'),
                  ('other', 'Other files', '其他文件'),
                ]
                    .map((entry) => DropdownMenuItem(
                        value: entry.$1,
                        child: Text(_text(context, entry.$2, entry.$3),
                            maxLines: 1, overflow: TextOverflow.ellipsis)))
                    .toList(),
                onChanged: (value) {
                  if (value != null) setSheetState(() => type = value);
                },
              ),
              const SizedBox(height: 12),
              DropdownButtonFormField<String>(
                isExpanded: true,
                initialValue: date,
                decoration: InputDecoration(
                    labelText: _text(context, 'Modified', '修改时间')),
                items: [
                  ('all', 'Any time', '不限'),
                  ('7', 'Past 7 days', '最近 7 天'),
                  ('30', 'Past 30 days', '最近 30 天'),
                ]
                    .map((entry) => DropdownMenuItem(
                        value: entry.$1,
                        child: Text(_text(context, entry.$2, entry.$3),
                            maxLines: 1, overflow: TextOverflow.ellipsis)))
                    .toList(),
                onChanged: (value) {
                  if (value != null) setSheetState(() => date = value);
                },
              ),
              const SizedBox(height: 12),
              DropdownButtonFormField<String>(
                isExpanded: true,
                initialValue: sort,
                decoration: InputDecoration(
                    labelText: _text(context, 'Sort by', '排序方式')),
                items: [
                  ('recent', 'Most recent', '最近修改'),
                  ('name', 'Name', '名称'),
                  ('size', 'File size', '文件大小'),
                ]
                    .map((entry) => DropdownMenuItem(
                        value: entry.$1,
                        child: Text(_text(context, entry.$2, entry.$3),
                            maxLines: 1, overflow: TextOverflow.ellipsis)))
                    .toList(),
                onChanged: (value) {
                  if (value != null) setSheetState(() => sort = value);
                },
              ),
              const SizedBox(height: 16),
              SizedBox(
                width: double.infinity,
                child: FilledButton(
                  onPressed: () => Navigator.pop(sheetContext, true),
                  child: Text(_text(context, 'Apply filters', '应用筛选')),
                ),
              ),
            ]),
          ),
        ),
      ),
    );
    if (applied == true && mounted && revision == _revision) {
      setState(() {
        _fileType = type;
        _fileDate = date;
        _fileSort = sort;
        _resetList();
      });
    }
  }
}
