part of 'main.dart';

typedef _WorkRow = Map<String, Object?>;
_WorkRow _workMap(Object? value) =>
    value is Map ? Map<String, Object?>.from(value) : {};
Future<_WorkRow> _workRequest(String action,
    [_WorkRow input = const {}]) async {
  final result = await _native.invokeMapMethod<String, Object?>(
      'mozeWorkbench', {'action': action, ...input});
  if (result == null) {
    throw PlatformException(
        code: 'unavailable', message: 'Workspace unavailable');
  }
  return result;
}

String _workError(Object error) =>
    error is PlatformException ? error.message ?? error.code : error.toString();
String _workTime(BuildContext context, Object? ms) {
  if (ms is! num || ms <= 0) return '';
  final at = DateTime.fromMillisecondsSinceEpoch(ms.toInt());
  final m = MaterialLocalizations.of(context);
  final time = m.formatTimeOfDay(TimeOfDay.fromDateTime(at),
      alwaysUse24HourFormat: true);
  return DateUtils.isSameDay(at, DateTime.now())
      ? time
      : '${m.formatShortDate(at)}  $time';
}

String _stateName(BuildContext c, Object? state) {
  final (en, zh) = switch (state) {
    'waiting' => ('Needs you', '待确认'),
    'parked' => ('Waiting for device', '等待设备'),
    'running' => ('Running', '进行中'),
    'failed' => ('Failed', '失败'),
    'stopped' => ('Stopped', '已停止'),
    'interrupted' => ('Check status', '需检查'),
    'done' => ('Completed', '已完成'),
    'older' => ('History', '历史会话'),
    _ => ('Idle', '空闲'),
  };
  return _text(c, en, zh);
}

class _WorkMark extends StatelessWidget {
  const _WorkMark(this.state);
  final Object? state;
  @override
  Widget build(BuildContext context) {
    final s = Theme.of(context).colorScheme;
    final (icon, color) = switch (state) {
      'waiting' || 'parked' => (
          Icons.schedule_outlined,
          MozeStyle.color(context, MozeTone.attention),
        ),
      'running' => (Icons.play_circle_outline_rounded, s.primary),
      'failed' || 'interrupted' => (Icons.error_outline_rounded, s.error),
      'stopped' => (Icons.stop_circle_outlined, s.onSurfaceVariant),
      'done' => (Icons.check_circle_outline_rounded, s.onSurfaceVariant),
      _ => (Icons.chat_bubble_outline_rounded, s.onSurfaceVariant),
    };
    return AppIcon(icon,
        color: color, semanticLabel: _stateName(context, state));
  }
}

class WorkbenchPage extends StatefulWidget {
  const WorkbenchPage(
      {super.key,
      required this.active,
      required this.onChat,
      required this.onRoute,
      required this.onTemplate,
      this.initialProject = false,
      this.initialTarget,
      this.onInitialTargetConsumed,
      this.onChatAt});
  final bool active, initialProject;

  /// Optional one-tap entry: {botId, threadId, runId?, turnId?, noticeId?,
  /// legacyNotice?}. Notifications, attention rows, task cards, history and
  /// search results all pass the same parsed target shape.
  final Map<String, Object?>? initialTarget;

  /// Called once after the target has been handed to the task detail so the
  /// host can clear it (and acknowledge the launch event) exactly once.
  final ValueChanged<Map<String, Object?>>? onInitialTargetConsumed;
  final Future<void> Function(String, String?) onChat;

  /// Optional exact-message chat jump (used by a task notice's "Open chat").
  final Future<void> Function(String, String?, String?)? onChatAt;
  final Future<void> Function(String) onRoute;
  final Future<void> Function(Map<String, Object?>) onTemplate;
  @override
  State<WorkbenchPage> createState() => _WorkbenchPageState();
}

class _WorkbenchPageState extends State<WorkbenchPage>
    with WidgetsBindingObserver, SingleTickerProviderStateMixin {
  _WorkRow _data = {};
  final _scroll = ScrollController(keepScrollOffset: false);
  final _search = TextEditingController();
  final _filterScroll = ScrollController();
  final _searchFocus = FocusNode();
  final _workFocus = FocusNode();
  final _selectedTile = GlobalKey();
  bool _listedPane = false;
  late final _panel = MozePanelMotion(vsync: this);
  _WorkRow? _inline;
  _TaskId? _selected;
  bool get _closing => _panel.closing;
  int _depth = 1;
  String? _headCursor;
  List<_WorkRow> _tail = const [];
  String? _moreError;

  String? _error;
  String _filter = 'all', _query = '';
  String? _bot, _project;
  late bool _projects = widget.initialProject;
  bool _busy = false, _rerun = false, _visible = true, _inDetail = false;
  String? _initialTargetKey;
  // Cache derived presentation values only. Requests and command validation
  // are unaffected, and a different immutable task snapshot invalidates them.
  (List<_WorkRow>, bool, String?, String?, String)? _viewInput;
  String? _indexedFilter;
  Map<String, List<_WorkRow>> _statusRows = const {};
  final _statusIndices = <String, Map<Key, int>>{};
  List<_WorkRow> _visibleRows = const [];
  Map<String, int> _visibleCounts = const {};
  Map<Key, int> _visibleIndex = const {};
  DateTime? _due;
  bool _paging = false;
  bool get _paged => _workMap(_data['capabilities'])['listPages'] == 1;
  bool get _canCheck => _workMap(_data['capabilities'])['unresolved'] == 1;
  List<_WorkRow> get _related => [..._tasks, ..._maps(_data['related'])];
  Timer? _refreshTimer;
  StreamSubscription<_WorkRow>? _events;
  List<_WorkRow> get _bots => _maps(_data['bots']);
  List<_WorkRow> _tasks = const [];
  _WorkRow? get _selectedBot => _bots.where((b) => b['id'] == _bot).firstOrNull;
  List<_WorkRow> get _folders => _maps(_selectedBot?['projects']);
  _WorkRow? get _folder =>
      _folders.where((f) => f['id'] == _project).firstOrNull;
  List<_WorkRow> get _scope => _projects
      ? _tasks
          .where((r) => r['botId'] == _bot && r['projectId'] == _project)
          .toList()
      : _tasks;
  bool get _active => mounted && widget.active && _visible && !_inDetail;
  String t(String en, String zh) => _text(context, en, zh);
  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _events = _chatEventHub.stream.listen((frame) {
      if (!_active) return;
      final event = frame['event'];
      if (frame['kind'] == 'bot' ||
          frame['kind'] == 'connection' ||
          frame['kind'] == 'runtime' &&
              event is Map &&
              const {
                'turn.started',
                'turn.completed',
                'runtime.error',
                'session.exited',
                'request.opened',
              }.contains(event['type'])) {
        _schedule(const Duration(milliseconds: 450));
      }
    });
    if (widget.active) {
      unawaited(_load());
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) unawaited(_openInitialTarget());
      });
    }
  }

  @override
  void didUpdateWidget(WorkbenchPage oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.active != widget.active) {
      _refreshTimer?.cancel();
      if (widget.active) {
        unawaited(_load());
        WidgetsBinding.instance.addPostFrameCallback((_) {
          if (mounted) unawaited(_openInitialTarget());
        });
      }
    } else if (oldWidget.initialTarget != widget.initialTarget) {
      if (widget.initialTarget == null) _initialTargetKey = null;
      if (widget.active) {
        WidgetsBinding.instance.addPostFrameCallback((_) {
          if (mounted) unawaited(_openInitialTarget());
        });
      }
    }
  }

  Future<void> _openInitialTarget() async {
    final target = widget.initialTarget;
    if (target == null || !widget.active || !mounted) return;
    if (ModalRoute.of(context)?.isCurrent != true) return;
    final botId = target['botId'];
    final threadId = target['threadId'];
    if (botId is! String ||
        botId.isEmpty ||
        threadId is! String ||
        threadId.isEmpty) {
      return;
    }
    final key = jsonEncode([
      botId,
      threadId,
      target['runId'],
      target['turnId'],
      target['noticeId'],
      target['legacyNotice'] == true,
      target['fromNotice'] == true,
      target['eventId'],
      target['seq'],
    ]);
    if (_initialTargetKey == key) return;
    _initialTargetKey = key;
    final existing = _related
        .where((row) => row['botId'] == botId && row['threadId'] == threadId)
        .firstOrNull;
    final noticeId = target['noticeId'];
    final legacy = target['legacyNotice'] == true;
    final row = <String, Object?>{
      if (existing != null) ...existing,
      ...target,
      'botId': botId,
      'threadId': threadId,
      if (legacy) ...{
        'runId': null,
        'turnId': null,
        'noticeId': null,
        'fromNotice': false,
        'legacyNotice': true,
      } else if (noticeId is String && noticeId.isNotEmpty) ...{
        'noticeId': noticeId,
        'fromNotice': true,
      },
      'historyRef': null,
    };
    // Open the detail route/panel now; the host acknowledges the launch event
    // once the target has actually been handed to the page (not when the
    // person later pops back from it).
    unawaited(_detail(row));
    widget.onInitialTargetConsumed?.call(target);
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    _visible = state == AppLifecycleState.resumed;
    _refreshTimer?.cancel();
    if (_active) unawaited(_load());
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _events?.cancel();
    _refreshTimer?.cancel();
    _scroll.dispose();
    _search.dispose();
    _filterScroll.dispose();
    _searchFocus.dispose();
    _workFocus.dispose();
    _panel.dispose();
    super.dispose();
  }

  // Keep a visible selection at its actual viewport y when a refreshed head
  // inserts tasks above it. Never take over an ongoing scroll or a new filter.
  void _anchorAfterRefresh(List<_WorkRow> next) {
    final id = _selected;
    final box = _selectedTile.currentContext?.findRenderObject();
    if (id == null ||
        box is! RenderBox ||
        !box.attached ||
        !box.hasSize ||
        !_scroll.hasClients ||
        _scroll.offset <= 0 ||
        _scroll.position.isScrollingNotifier.value) {
      return;
    }
    final y = box.localToGlobal(Offset.zero).dy;
    final viewport = context.findRenderObject() as RenderBox;
    final top = viewport.localToGlobal(Offset.zero).dy;
    if (y + box.size.height <= top || y >= top + viewport.size.height) return;
    final scope = (_query, _filter, _projects, _bot, _project);
    final height = box.size.height;
    final offset = _scroll.offset;
    final before = _tasks;
    void correct(double expected, int attempt) {
      if (!_active ||
          _selected != id ||
          !_scroll.hasClients ||
          (_query, _filter, _projects, _bot, _project) != scope ||
          _scroll.position.isScrollingNotifier.value ||
          (_scroll.offset - expected).abs() > .5) {
        return;
      }
      final current = _selectedTile.currentContext?.findRenderObject();
      double change;
      if (current is RenderBox && current.attached && current.hasSize) {
        change = current.localToGlobal(Offset.zero).dy - y;
      } else {
        // A large insertion can move the tile beyond the sliver cache.
        if (attempt > 0 || _projects || _query.isNotEmpty || _filter != 'all') {
          return;
        }
        final index = next.indexWhere((row) => _taskId(row) == id);
        if (index < 0) return;
        change =
            (index - before.indexWhere((row) => _taskId(row) == id)) * height;
      }
      final position = _scroll.position;
      final target = (_scroll.offset + change)
          .clamp(position.minScrollExtent, position.maxScrollExtent)
          .toDouble();
      if ((target - _scroll.offset).abs() < .5) return;
      _scroll.jumpTo(target);
      if (attempt == 0) {
        WidgetsBinding.instance.addPostFrameCallback((_) => correct(target, 1));
      }
    }

    WidgetsBinding.instance.addPostFrameCallback((_) => correct(offset, 0));
  }

  void _focusSearch() {
    if (!_scroll.hasClients) return;
    _scroll.jumpTo(0);
    // The header is virtualized too; wait for TextField to reattach.
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (_active && _searchFocus.context != null) _searchFocus.requestFocus();
    });
    WidgetsBinding.instance.scheduleFrame();
  }

  void _schedule(Duration delay, {bool reviewOnly = false}) {
    if (!_active) return;
    final due = DateTime.now().add(delay);
    if (_refreshTimer?.isActive == true &&
        _due != null &&
        !_due!.isAfter(due)) {
      return;
    }
    _due = due;
    _refreshTimer?.cancel();
    _refreshTimer = Timer(
      delay,
      () => unawaited(_load(reviewOnly: reviewOnly, automatic: true)),
    );
  }

  Future<void> _load({
    bool reviewOnly = false,
    bool more = false,
    bool automatic = false,
  }) async {
    if (!_active) return;
    final cursor = more ? _data['cursor'] : null;
    if (more && (cursor is! String || !_paged || _busy)) return;
    if (_busy) {
      _rerun = true;
      return;
    }
    _busy = true;
    if (more) setState(() => _paging = true);
    try {
      if (reviewOnly && _data['reviewPulse'] is String) {
        final check = await _workRequest('reviewPulse');
        if (!_active || check['reviewPulse'] == _data['reviewPulse']) return;
      }
      final data = await _workRequest('list', {if (more) 'cursor': cursor});
      if (!_active) return;
      if (data['tasks'] is! List) {
        throw StateError(t('Refresh tasks', '请刷新任务列表'));
      }
      final paged = _workMap(data['capabilities'])['listPages'] == 1;
      final head = _maps(data['tasks']);
      final firstCursor = data['cursor'] as String?;
      var depth = 1;
      final tail = <_WorkRow>[];
      if (more) {
        if (firstCursor == cursor) {
          throw StateError(t('Refresh tasks', '请刷新任务列表'));
        }
        depth = _depth + 1;
        tail.addAll([..._tail, ...head]);
      } else if (paged && _depth > 1 && firstCursor != null) {
        // A review-only heartbeat can reuse the same signed page boundary.
        // Normal refreshes replay the visible depth from a fresh head: never
        // append stale/archived tasks or use an old cursor in a new workspace.
        final stableTail =
            automatic && data['revision'] != null && !_tail.any(_workActive);
        if ((reviewOnly || stableTail) &&
            firstCursor == _headCursor &&
            data['revision'] == _data['revision'] &&
            data['total'] == _data['total']) {
          depth = _depth;
          tail.addAll(_tail);
          data['cursor'] = _data['cursor'];
        } else {
          final seen = <String>{};
          while (depth < _depth && data['cursor'] is String) {
            final next = data['cursor'] as String;
            if (!seen.add(next)) {
              throw StateError(t('Refresh tasks', '请刷新任务列表'));
            }
            final page = await _workRequest('list', {'cursor': next});
            if (!_active) return;
            if (page['tasks'] is! List || seen.contains(page['cursor'])) {
              throw StateError(t('Refresh tasks', '请刷新任务列表'));
            }
            depth++;
            tail.addAll(_maps(page['tasks']));
            data['cursor'] = page['cursor'];
          }
        }
      }
      final rows = <_TaskId, _WorkRow>{
        for (final row in more ? _tasks : head) _taskId(row): row,
      };
      for (final row in more ? head : tail) {
        rows.putIfAbsent(_taskId(row), () => row);
      }
      final tasks = rows.values.toList(growable: false);
      if (!more) _anchorAfterRefresh(tasks);
      setState(() {
        if (_listedPane &&
            _inline != null &&
            data['cursor'] == null &&
            !rows.containsKey(_taskId(_inline!))) {
          // Only a complete list proves removal. Notices and history may
          // legitimately refer to tasks outside the loaded list.
          _inline = null;
          _selected = null;
          _listedPane = false;
          _panel.reset();
        }
        _depth = depth;
        if (!more) _headCursor = firstCursor;
        _tail = tail;
        _tasks = tasks;
        _data = data;
        _error = _moreError = null;
        if (_selectedBot == null) {
          _bot = _bots.firstOrNull?['id'] as String?;
          _project = null;
        }
        if (_project != null && _folder == null) _project = null;
      });
    } catch (e) {
      if (_active) {
        setState(() {
          if (more) {
            _moreError = _workError(e);
          } else {
            _error = _workError(e);
          }
        });
      }
    } finally {
      _busy = false;
      if (mounted && _paging) setState(() => _paging = false);
      if (_rerun) {
        _rerun = false;
        _schedule(const Duration(milliseconds: 250));
      } else if (_error != null || _tasks.any(_workActive)) {
        // A signed cursor chain must be followed in sequence. Space out
        // deep refreshes rather than fetching every loaded page every 6s.
        _schedule(
          Duration(seconds: _error == null ? 6 * ((_depth + 2) ~/ 3) : 20),
        );
      } else if (_data['reviewPulse'] is String) {
        _schedule(const Duration(milliseconds: 1600), reviewOnly: true);
      }
    }
  }

  void _notice(String text) {
    if (mounted) {
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(text)));
    }
  }

  Future<void> _act(Future<void> Function() action) async {
    try {
      await action();
    } catch (e) {
      _notice(_workError(e));
    }
    if (_active) await _load();
  }

  Future<void> _nameProject({bool rename = false}) async {
    final bot = _bot, existing = rename ? _folder : null;
    if (bot == null) return;
    var name = existing?['name'] as String? ?? '';
    final saved = await showDialog<String>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text(
          rename ? t('Rename project', '重命名项目') : t('New project', '新建项目'),
        ),
        content: TextFormField(
          initialValue: name,
          autofocus: true,
          maxLength: 80,
          onChanged: (v) => name = v,
          decoration: InputDecoration(labelText: t('Project name', '项目名称')),
          onFieldSubmitted: (v) {
            if (v.trim().isNotEmpty) Navigator.pop(ctx, v.trim());
          },
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx),
            child: Text(t('Cancel', '取消')),
          ),
          FilledButton(
            onPressed: () {
              if (name.trim().isNotEmpty) {
                Navigator.pop(ctx, name.trim());
              }
            },
            child: Text(t('Save', '保存')),
          ),
        ],
      ),
    );
    if (saved == null || !mounted) return;
    await _act(() async {
      final result = await _workRequest('project', {
        'botId': bot,
        'name': saved,
        if (existing != null) 'projectId': existing['id'],
      });
      if (mounted) _project = _workMap(result['project'])['id'] as String?;
    });
  }

  Future<void> _move(_WorkRow row) async {
    final bot = _bots.where((b) => b['id'] == row['botId']).firstOrNull;
    if (bot == null) return;
    final choices = [
      {'name': t('Unassigned', '未分组'), 'id': ''},
      ..._maps(bot['projects']),
    ];
    final chosen = await showModalBottomSheet<String>(
      sheetAnimationStyle: MozeMotion.sheetStyle(context),
      context: context,
      showDragHandle: true,
      builder: (ctx) => SafeArea(
        child: ListView(
          shrinkWrap: true,
          children: [
            ListTile(
              title: Text(t('Move to project', '移至项目')),
              subtitle: Text('${bot['name']}'),
            ),
            for (final p in choices)
              ListTile(
                leading: const Icon(Icons.folder_outlined),
                title: Text('${p['name']}'),
                trailing: (row['projectId'] ?? '') == p['id']
                    ? const Icon(Icons.check)
                    : null,
                onTap: () => Navigator.pop(ctx, p['id']),
              ),
          ],
        ),
      ),
    );
    if (chosen == null || chosen == (row['projectId'] ?? '') || !mounted) {
      return;
    }
    await _act(() async {
      await _workRequest('move', {
        'threadId': row['threadId'],
        'botId': bot['id'],
        if (row['projectId'] != null) 'from': row['projectId'],
        if (chosen.isNotEmpty) 'projectId': chosen,
      });
    });
  }

  Future<void> _files(List<_WorkRow> rows) async {
    await Navigator.push<void>(
      context,
      MozePageRoute(
        builder: (_) => FlutterDataPage(
          surface: 'files',
          fileThreads: rows.map((r) => r['threadId'] as String).toSet(),
          bots: _bots,
          onOpenChat: widget.onChat,
        ),
      ),
    );
  }

  Future<void> _notes({String? source, String? seed}) async {
    final bot = _selectedBot;
    if (bot == null) return;
    await Navigator.push<void>(
      context,
      MozePageRoute(
        builder: (_) => _NotesPage(
          bot: bot,
          project: _folder,
          source: source,
          seed: seed,
          threads: _scope,
        ),
      ),
    );
  }

  // Navigator.push completes at pop, before its reverse animation is done.
  // Keep both the entry gate and the list refresh hold through final disposal.
  Future<T?> _visit<T>(WidgetBuilder builder) async {
    _inDetail = true;
    _refreshTimer?.cancel();
    _searchFocus.unfocus();
    final route = _WorkbenchRoute<T>(
      reduceMotion: MediaQuery.disableAnimationsOf(context),
      builder: builder,
    );
    try {
      final result = await Navigator.push<T>(context, route);
      await route.completed;
      return result;
    } finally {
      _inDetail = false;
      if (_active) _schedule(const Duration(milliseconds: 250));
    }
  }

  Future<void> _history() async {
    if (!_active || _closing || (_projects && _bot == null)) return;
    final row = await _visit<_WorkRow>(
      (_) => _TaskHistoryPage(
        canCheck: _canCheck,
        scope: _projects ? {'botId': _bot, 'projectId': _project} : const {},
        label: _projects
            ? [
                _selectedBot?['name'],
                _folder?['name'] ?? t('Unfiled', '未归档'),
              ].whereType<String>().join(' · ')
            : t('Current workspace', '当前工作区'),
        query: String.fromCharCodes(_query.runes.take(120)),
        status: const {'issues', 'done'}.contains(_filter) ? _filter : 'all',
      ),
    );
    if (_active && row != null) await _detail(row);
  }

  _TaskDetail _page(_WorkRow row, {bool inline = false}) => _TaskDetail(
        key: ValueKey(
            (_taskId(row), row['runId'], row['noticeId'], row['fromNotice'])),
        row: row,
        closePane: inline ? (result) => _closePane(row, result) : null,
        onRoute: widget.onRoute,
        files: () => _files([row]),
        notes: (seed) async {
          final bot = _bots.where((b) => b['id'] == row['botId']).firstOrNull;
          if (bot == null) return;
          final project = _maps(bot['projects'])
              .where((p) => p['id'] == row['projectId'])
              .firstOrNull;
          await Navigator.push<void>(
            context,
            MozePageRoute(
              builder: (_) => _NotesPage(
                bot: bot,
                project: project,
                seed: seed,
                source: row['threadId'] as String,
                threads:
                    _tasks.where((r) => r['botId'] == row['botId']).toList(),
              ),
            ),
          );
        },
      );

  bool _split(double width) =>
      Theme.of(context).platform == TargetPlatform.macOS && width >= 816;

  Future<void> _detail(_WorkRow row) async {
    if (!_active ||
        _panel.committing ||
        ModalRoute.of(context)?.isCurrent != true) {
      return;
    }
    if (_inline != null || _split(context.size?.width ?? 0)) {
      if (!_closing &&
          _inline != null &&
          _taskId(_inline!) == _taskId(row) &&
          _inline!['noticeId'] == row['noticeId'] &&
          _inline!['fromNotice'] == row['fromNotice']) {
        return;
      }
      if (_searchFocus.hasFocus || !_workFocus.hasFocus) {
        _workFocus.requestFocus();
      }
      setState(() {
        _selected = _taskId(row);
        _listedPane = row['fromNotice'] != true && row['historyRef'] == null;
        _inline = row;
      });
      _panel.open(reduced: MediaQuery.disableAnimationsOf(context));
      return;
    }
    setState(() => _selected = _taskId(row));
    final what = await _visit<String>((_) => _page(row));
    if (mounted) await _handleResult(row, what);
  }

  Future<void> _closePane(_WorkRow row, String? what) async {
    if (_closing || !identical(_inline, row)) return;
    final finished = _panel.close(
      reduced: MediaQuery.disableAnimationsOf(context),
      commit: what != null,
    );
    setState(() {});
    if (!await finished || !mounted || !identical(row, _inline)) return;
    setState(() {
      _inline = null;
      _listedPane = false;
      _panel.reset();
    });
    await _handleResult(row, what);
    if (_active) _schedule(const Duration(milliseconds: 250));
  }

  Future<void> _handleResult(_WorkRow row, String? what) async {
    if (what == 'chat' || (what != null && what.startsWith('chat:'))) {
      final messageId =
          what != null && what.startsWith('chat:') ? what.substring(5) : null;
      if (messageId != null &&
          messageId.isNotEmpty &&
          widget.onChatAt != null) {
        await widget.onChatAt!(
            row['botId'] as String, row['threadId'] as String, messageId);
      } else {
        await widget.onChat(row['botId'] as String, row['threadId'] as String);
      }
    }
    if (what == 'move') await _move(row);
    if (what == 'usage') await widget.onRoute('usage');
    if (what == 'local') await widget.onRoute('local-llm');
  }

  Future<void> _template() async {
    final templates = [
      (
        Icons.wb_sunny_outlined,
        t('Morning brief', '早间简报'),
        '09:00',
        <int>[0, 1, 2, 3, 4, 5, 6],
        t(
          'Summarize unfinished work, blockers and the three most important next actions from available sources. Do not change files or send messages.',
          '根据可访问的任务和资料，列出未完成事项、阻塞原因与今天优先的三件事。没有依据的内容标为未知。只生成简报，不修改文件或对外发送。',
        ),
      ),
      (
        Icons.event_note_outlined,
        t('Weekly review', '每周复盘'),
        '18:00',
        <int>[5],
        t(
          'Review the past seven days of available work. List results, source files, open questions and the next steps. Do not send anything externally.',
          '汇总最近七天可访问的工作记录，按项目列出已交付成果、文件出处、未解决问题和下周第一步。不虚构记录，不对外发送。',
        ),
      ),
      (
        Icons.school_outlined,
        t('Study plan', '每日学习计划'),
        '19:00',
        <int>[1, 2, 3, 4, 5],
        t(
          'Create a 45-minute study session based on the attached study plan. Include revision, practice and answers for self-checking.',
          '根据附加的学习计划，安排 45 分钟复习，包含知识回顾、练习和自查答案。缺少资料时列出所需信息。',
        ),
      ),
      (
        Icons.monitor_heart_outlined,
        t('Read-only project review', '项目巡检'),
        '10:00',
        <int>[1, 3, 5],
        t(
          'Check the specified project read-only. Report recent changes, failed checks and priorities. Never modify files or deploy.',
          '只读检查指定项目，汇总最近变更、失败的检查和优先事项。未提供项目时说明缺少信息，不修改任何文件，不执行部署。',
        ),
      ),
    ];
    final selected = await showModalBottomSheet<int>(
      sheetAnimationStyle: MozeMotion.sheetStyle(context),
      context: context,
      showDragHandle: true,
      builder: (ctx) => SafeArea(
        child: ListView(
          shrinkWrap: true,
          children: [
            ListTile(
              title: Text(t('Scheduled assistant', '主动助手')),
              subtitle: Text(
                t(
                  'Review the model, timing and instructions before saving. Runs may use your model quota.',
                  '保存前可调整助手、时间与指令。运行可能消耗模型额度。',
                ),
              ),
            ),
            for (final (index, item) in templates.indexed)
              ListTile(
                leading: Icon(item.$1),
                title: Text(item.$2),
                trailing: Text(item.$3),
                onTap: () => Navigator.pop(ctx, index),
              ),
          ],
        ),
      ),
    );
    if (!mounted || selected == null) return;
    final item = templates[selected];
    await widget.onTemplate({
      'name': item.$2,
      'scheduleTime': item.$3,
      'weekdays': item.$4,
      'prompt': item.$5,
      if (_bot != null) 'botId': _bot,
    });
  }

  Widget _projectPicker() {
    final bot = _selectedBot;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        DropdownButtonFormField<String>(
          key: ValueKey(_bot),
          initialValue: _bot,
          isExpanded: true,
          decoration: InputDecoration(
            labelText: t('Assistant', '所属助手'),
            border: const OutlineInputBorder(),
            isDense: true,
          ),
          items: [
            for (final b in _bots)
              DropdownMenuItem(
                value: b['id'] as String,
                child: Text(
                  '${b['name']}',
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                ),
              ),
          ],
          onChanged: (v) => setState(() {
            _bot = v;
            _project = null;
            _filter = 'all';
          }),
        ),
        const SizedBox(height: 10),
        SingleChildScrollView(
          scrollDirection: Axis.horizontal,
          child: Row(
            children: [
              for (final p in [
                {'id': null, 'name': t('Unassigned', '未分组')},
                ..._folders,
              ])
                Padding(
                  padding: const EdgeInsets.only(right: 8),
                  child: ChoiceChip(
                    label: Text('${p['name']}'),
                    selected: _project == p['id'],
                    showCheckmark: false,
                    onSelected: (_) => setState(() {
                      _project = p['id'] as String?;
                      _filter = 'all';
                    }),
                  ),
                ),
              ActionChip(
                avatar: const Icon(Icons.add, size: 18),
                label: Text(t('Project', '新建项目')),
                onPressed: bot == null ? null : () => _nameProject(),
              ),
            ],
          ),
        ),
        if (bot != null)
          Wrap(
            spacing: 4,
            children: [
              TextButton.icon(
                onPressed: () => _notes(),
                icon: const Icon(Icons.bookmarks_outlined, size: 18),
                label: Text(
                  _project == null
                      ? t('Assistant notes', '助手记忆')
                      : t('Project notes', '项目记忆'),
                ),
              ),
              TextButton.icon(
                onPressed: _scope.isEmpty ? null : () => _files(_scope),
                icon: const Icon(Icons.folder_open, size: 18),
                label: Text(t('Files', '项目文件')),
              ),
              if (_project != null) ...[
                TextButton.icon(
                  onPressed: () => _act(() async {
                    final result = await _workRequest('newChat', {
                      'botId': bot['id'],
                      'projectId': _project,
                    });
                    if (mounted) {
                      await widget.onChat(
                        bot['id'] as String,
                        result['threadId'] as String,
                      );
                    }
                  }),
                  icon: const Icon(Icons.add_comment_outlined, size: 18),
                  label: Text(t('New chat', '新对话')),
                ),
                IconButton(
                  tooltip: t('Rename project', '重命名项目'),
                  onPressed: () => _nameProject(rename: true),
                  icon: const Icon(Icons.edit_outlined, size: 18),
                ),
              ],
            ],
          ),
      ],
    );
  }

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final tasks = _scope;
    // Only notice / review headers consume this merged list. Avoid copying
    // the entire task snapshot on every filter or selection change.
    late final related = _related;
    final filters = <String, (String, bool Function(_WorkRow))>{
      'all': (t('All', '全部'), (_) => true),
      'waiting': (
        t('Needs you', '待确认'),
        (r) => ['waiting', 'parked'].contains(r['status']),
      ),
      'running': (t('Running', '进行中'), (r) => r['status'] == 'running'),
      'issues': (
        t('Review', '需检查'),
        (r) => ['failed', 'interrupted', 'stopped'].contains(r['status']),
      ),
      'done': (t('Done', '已完成'), (r) => r['status'] == 'done'),
    };
    Iterable<_WorkRow> matches(String query) =>
        tasks.where(filters[_filter]!.$2).where(
              (r) =>
                  query.isEmpty ||
                  '${r['title']} ${r['botName']} ${r['model']}'
                      .toLowerCase()
                      .contains(query),
            );
    final query = _query;
    // Filtering is a view change, not a new task snapshot. Count, normalize,
    // and bucket matching rows once per query; only index a bucket when shown.
    final input = (_tasks, _projects, _bot, _project, query);
    if (_viewInput != input) {
      final byStatus = <String, List<_WorkRow>>{
        for (final id in filters.keys) id: <_WorkRow>[],
      };
      for (final task in tasks) {
        if (query.isNotEmpty &&
            !'${task['title']} ${task['botName']} ${task['model']}'
                .toLowerCase()
                .contains(query)) {
          continue;
        }
        byStatus['all']!.add(task);
        final status = switch (task['status']) {
          'waiting' || 'parked' => 'waiting',
          'running' => 'running',
          'failed' || 'interrupted' || 'stopped' => 'issues',
          'done' => 'done',
          _ => null,
        };
        if (status != null) byStatus[status]!.add(task);
      }
      _visibleCounts = {
        for (final entry in byStatus.entries) entry.key: entry.value.length,
      };
      _statusRows = byStatus;
      _statusIndices.clear();
      _indexedFilter = null;
      _viewInput = input;
    }
    if (_indexedFilter != _filter) {
      final rows = _statusRows[_filter]!;
      _visibleRows = rows;
      _visibleIndex = _statusIndices.putIfAbsent(
          _filter,
          () => {
                for (var i = 0; i < rows.length; i++)
                  ValueKey(_taskId(rows[i])): i + 1,
              });
      _indexedFilter = _filter;
    }
    final visible = _visibleRows;
    final searchBorder = AppShape.input.copyWith(borderSide: BorderSide.none);
    final searchField = TextField(
      key: const ValueKey('work-search'),
      style: AppTextStyle.subheadline.of(context),
      controller: _search,
      focusNode: _searchFocus,
      textInputAction: TextInputAction.search,
      onSubmitted: (value) {
        // Enter can arrive before the rebuild scheduled by onChanged.
        final first = matches(value.trim().toLowerCase()).firstOrNull;
        if (first != null) unawaited(_detail(first));
      },
      onChanged: (v) => setState(() => _query = v.trim().toLowerCase()),
      decoration: InputDecoration(
        prefixIcon: const AppIcon(Icons.search, size: MozeStyle.iconSize),
        suffixIcon: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            if (_search.text.isNotEmpty)
              IconButton(
                tooltip: t('Clear search', '清空搜索'),
                icon: const Icon(Icons.close, size: 18),
                onPressed: _clearSearch,
              ),
            IconButton(
              key: const ValueKey('open-task-history'),
              tooltip: t('Task history', '任务历史'),
              icon: const Icon(Icons.history),
              onPressed: _projects && _bot == null ? null : _history,
            ),
          ],
        ),
        hintText: MediaQuery.textScalerOf(context).scale(14) > 19
            ? t('Search', '搜索')
            : t('Search tasks', '搜索任务'),
        isDense: true,
        filled: true,
        fillColor: SurfaceLevel.card.colorOf(scheme),
        border: searchBorder,
        enabledBorder: searchBorder,
        focusedBorder: searchBorder.copyWith(
          borderSide: BorderSide(color: scheme.primary, width: 2),
        ),
        hintMaxLines: 1,
      ),
    );
    final filterBar = CallbackShortcuts(
      bindings: {
        const SingleActivator(LogicalKeyboardKey.arrowLeft): () =>
            FocusManager.instance.primaryFocus?.previousFocus(),
        const SingleActivator(LogicalKeyboardKey.arrowRight): () =>
            FocusManager.instance.primaryFocus?.nextFocus(),
      },
      child: SegmentedControl<String>(
        key: const PageStorageKey('work-filters'),
        scrollbarKey: const ValueKey('work-filter-scrollbar'),
        controller: _filterScroll,
        keyFor: (id) => ValueKey('work-filter-$id'),
        segments: [
          for (final entry in filters.entries)
            (entry.key, '${entry.value.$1}  ${_visibleCounts[entry.key]!}'),
        ],
        value: _filter,
        onChanged: (id) => setState(() => _filter = id),
      ),
    );
    final header = Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        WorkbenchCompactHeader(
          search: searchField,
          projects: _projects,
          onScope: (value) => setState(() {
            _projects = value;
            _filter = 'all';
          }),
          filters: [
            for (final entry in filters.entries)
              (
                id: entry.key,
                label: entry.value.$1,
                count: _visibleCounts[entry.key]!
              ),
          ],
          selected: _filter,
          onFilter: (value) => setState(() => _filter = value),
          filterBar: filterBar,
          onRefresh: _load,
          onBrief: !_projects && _bots.isNotEmpty ? _template : null,
          onSchedules: () => widget.onRoute('tasks'),
          onInbox: () => widget.onRoute('inbox'),
          onMySchedule: () => unawaited(widget.onRoute('my-schedule')),
          onFollowUps: () => unawaited(widget.onRoute('followups')),
          onDelegations: () => unawaited(widget.onRoute('delegations')),
          onPreferences: () => unawaited(widget.onRoute('preferences')),
          onAssistant: () => unawaited(widget.onRoute('assistant-center')),
        ),
        if (_projects) _projectPicker(),
        if (_data.containsKey('notices'))
          TaskNoticesButton(
            exactTurn: _workMap(_data['capabilities'])['noticeTurn'] == 1,
            notices: _data['notices'] == null ? null : _maps(_data['notices']),
            tasks: related,
            time: (ms) => _workTime(context, ms),
            open: _detail,
            markRead: (scope) async {
              final result = await _workRequest('readNotice', scope);
              if (result['read'] != true || result['id'] != scope['id']) {
                throw StateError('Unconfirmed task notice');
              }
              if (mounted) await _load();
            },
          ),
        if (_data['noticeGap'] == true)
          ListTile(
            contentPadding: EdgeInsets.zero,
            leading: const Icon(Icons.warning_amber_rounded),
            title: Text(
              t(
                'Some updates were missed. Check task history.',
                '部分通知未送达，请核对任务历史。',
              ),
            ),
            onTap: _history,
          ),
        MozeRecentHandoffShortcut(
          workspace: WorkspaceScope.pinnedScope ?? 'local',
          onOpenTask: (record) async {
            final tasks = _maps(_data['tasks']);
            final match = tasks.where((row) {
              final title = '${row['title'] ?? ''}';
              if (record.sourceTask != null &&
                  record.sourceTask!.isNotEmpty &&
                  title == record.sourceTask) {
                return true;
              }
              final tid = '${row['threadId'] ?? ''}';
              if (record.artifactRef != null &&
                  tid.isNotEmpty &&
                  record.artifactRef!.contains(tid)) {
                return true;
              }
              return false;
            }).firstOrNull;
            if (match != null) {
              _detail(match);
              return;
            }
            if (!mounted) return;
            ScaffoldMessenger.maybeOf(context)?.showSnackBar(SnackBar(
              content: Text(t(
                  'Original task is not in the current list.', '当前列表中找不到原任务。')),
            ));
          },
          onOpenDevice: (record) => showMozeHandoffHistory(
            context,
            deviceId: record.deviceId,
            deviceLabel: record.deviceLabel,
            workspace: record.workspace,
          ),
        ),
        for (final review in _maps(_data['reviews']))
          if (related
                  .where(
                    (r) =>
                        r['threadId'] == review['threadId'] &&
                        r['botId'] == review['botId'],
                  )
                  .firstOrNull
              case final task?)
            ListTile(
              key: ValueKey('review-${task['threadId']}'),
              leading: const Icon(Icons.edit_note),
              title: Text(
                review['unknown'] == true
                    ? t('Check draft result', '核对写入结果')
                    : t('Review phone addition', '审核手机补写内容'),
              ),
              subtitle: Text('${task['title']}'),
              onTap: () => _detail(task),
            ),
        const SizedBox(height: MozeStyle.gap),
        if (_error != null) _TaskProblem(message: _error!, retry: _load),
        if (_error != null &&
            (WorkspaceScope.pinnedScope ?? '').startsWith('mac:'))
          Align(
            alignment: AlignmentDirectional.centerStart,
            child: TextButton.icon(
              key: const ValueKey('workbench-check-connection'),
              onPressed: () {
                final scope = WorkspaceScope.pinnedScope ?? '';
                final deviceId =
                    scope.startsWith('mac:') ? scope.substring(4) : '';
                unawaited(runMozeConnectionCheck(
                  context,
                  deviceId: deviceId,
                  isStillCurrent: () =>
                      mounted && (WorkspaceScope.pinnedScope ?? '') == scope,
                  onRecovered: () => _load(),
                ));
              },
              icon: const AppIcon(Icons.network_check, size: 18),
              label: Text(t('Check connection', '检查连接')),
            ),
          ),
        if (_data.isEmpty && _error == null)
          LinearProgressIndicator(semanticsLabel: t('Loading tasks', '加载任务')),
        if (visible.isEmpty && _data.isNotEmpty && _error == null)
          MozeFeedback(
            icon: Icons.inbox_outlined,
            title: _query.isNotEmpty || _filter != 'all'
                ? t('No matching tasks', '暂无匹配任务')
                : t('No tasks yet', '暂无任务'),
            message: _projects &&
                    _project != null &&
                    _query.isEmpty &&
                    _filter == 'all'
                ? t('Create a chat or move one here from its details.',
                    '可以新建对话，或在任务详情中将对话移到这里。')
                : null,
            actionLabel: _query.isNotEmpty || _filter != 'all'
                ? t('Clear filters', '清除筛选')
                : null,
            onAction: _query.isNotEmpty || _filter != 'all'
                ? () {
                    _filter = 'all';
                    _clearSearch();
                  }
                : null,
          ),
      ],
    );
    final list = RefreshIndicator(
      onRefresh: _load,
      child: ListView.builder(
        key: const PageStorageKey('work-list'),
        controller: _scroll,
        keyboardDismissBehavior: ScrollViewKeyboardDismissBehavior.onDrag,
        padding: const EdgeInsets.fromLTRB(16, 8, 16, 32),
        physics: const AlwaysScrollableScrollPhysics(),
        itemCount: visible.length + 2,
        findChildIndexCallback: (key) => _visibleIndex[key],
        itemBuilder: (ctx, i) {
          if (i == 0) return header;
          if (i > visible.length) {
            return Column(
              children: [
                if (_moreError != null)
                  _TaskProblem(
                    message: _moreError!,
                    retry: () => _load(more: true),
                  )
                else if (_paged && _data['cursor'] is String)
                  TextButton.icon(
                    key: const ValueKey('more-workbench'),
                    onPressed: _paging ? null : () => _load(more: true),
                    icon: const Icon(Icons.expand_more),
                    label: Text(
                      _paging
                          ? t('Loading…', '加载中…')
                          : t(
                              'Load more · ${_tasks.length} / ${_data["total"]}',
                              '继续加载 · ${_tasks.length} / ${_data["total"]}',
                            ),
                    ),
                  ),
                if (_data['cursor'] is String ||
                    tasks.any((r) => r['status'] == 'older'))
                  TextButton.icon(
                    onPressed: _history,
                    icon: const Icon(Icons.history, size: 18),
                    label: Text(
                      t('Search older tasks by status', '按状态查找更早的任务'),
                    ),
                  ),
              ],
            );
          }
          final row = visible[i - 1];
          final selected = _selected == _taskId(row);
          return KeyedSubtree(
            key: ValueKey(_taskId(row)),
            child: WorkbenchGroupRow(
                index: i - 1,
                count: visible.length,
                indent: 44,
                selected: selected,
                child: _TaskTile(
                  key: selected ? _selectedTile : null,
                  row: row,
                  selected: selected,
                  open: () => _detail(row),
                  move: () => _move(row),
                )),
          );
        },
      ),
    );
    if (Theme.of(context).platform != TargetPlatform.macOS) return list;
    return LayoutBuilder(
      builder: (context, bounds) {
        final split = _split(bounds.maxWidth);
        final row = _inline;
        final width = split ? (bounds.maxWidth * .38).clamp(348.0, 460.0) : 0.0;
        final covered = !split && row != null;
        return PopScope(
          canPop: row == null,
          onPopInvokedWithResult: (popped, _) {
            if (!popped && row != null) unawaited(_closePane(row, null));
          },
          child: CallbackShortcuts(
            bindings: {
              if (!covered)
                const SingleActivator(LogicalKeyboardKey.keyF, meta: true):
                    _focusSearch,
              if (row != null)
                const SingleActivator(LogicalKeyboardKey.escape): () =>
                    _closePane(row, null),
            },
            child: Focus(
              focusNode: _workFocus,
              autofocus: true,
              skipTraversal: true,
              child: Stack(
                fit: StackFit.expand,
                children: [
                  Positioned.fill(
                    right: split ? bounds.maxWidth - width : 0,
                    child: ExcludeFocus(
                      excluding: covered,
                      child: ExcludeSemantics(excluding: covered, child: list),
                    ),
                  ),
                  if (split)
                    Positioned.fill(
                      left: width,
                      child: DecoratedBox(
                        decoration: BoxDecoration(
                          color: SurfaceLevel.card.colorOf(scheme),
                          border: Border(
                            left: BorderSide(color: scheme.outlineVariant),
                          ),
                        ),
                        child: row != null
                            ? null
                            : Builder(builder: (context) {
                                final suggested = visible
                                    .where(
                                        (task) => task['status'] == 'waiting')
                                    .firstOrNull;
                                return WorkbenchDesktopOverview(
                                  title: suggested == null
                                      ? t('Task overview', '任务概览')
                                      : t('Needs your attention', '待你确认'),
                                  hint: t(
                                    'Select a task to see details',
                                    '选择任务查看详情',
                                  ),
                                  taskTitle: suggested == null
                                      ? null
                                      : _localizeThreadTitle(
                                          context, suggested['title']),
                                  taskMeta: suggested == null
                                      ? null
                                      : [
                                          _stateName(
                                              context, suggested['status']),
                                          suggested['botName'],
                                        ].whereType<String>().join(' · '),
                                  onOpen: suggested == null
                                      ? null
                                      : () => _detail(suggested),
                                  onSearch: _focusSearch,
                                );
                              }),
                      ),
                    ),
                  if (row != null)
                    Positioned.fill(
                      left: width + (split ? 1 : 0),
                      child: MozePanelTransition(
                        motion: _panel,
                        child: _page(row, inline: true),
                      ),
                    ),
                ],
              ),
            ),
          ),
        );
      },
    );
  }

  void _clearSearch() {
    _search.clear();
    setState(() => _query = '');
  }
}

class _TaskHistoryPage extends StatefulWidget {
  const _TaskHistoryPage(
      {required this.canCheck,
      required this.scope,
      required this.label,
      required this.query,
      required this.status});
  final _WorkRow scope;
  final String label, query, status;
  final bool canCheck;
  @override
  State<_TaskHistoryPage> createState() => _TaskHistoryState();
}

class _TaskHistoryState extends State<_TaskHistoryPage> {
  String t(String en, String zh) => _text(context, en, zh);
  late final _query = TextEditingController(text: widget.query);
  late String _status = widget.status;
  final _results = <(String, String), _WorkRow>{};
  String? _cursor, _error;
  Timer? _debounce;
  int _generation = 0, _unresolved = 0;
  bool _loading = false;

  @override
  void initState() {
    super.initState();
    unawaited(_fetch(reset: true));
  }

  @override
  void dispose() {
    _debounce?.cancel();
    _query.dispose();
    super.dispose();
  }

  void _changed(String _) {
    _generation++;
    _debounce?.cancel();
    setState(() {
      _loading = true;
      _results.clear();
      _unresolved = 0;
      _cursor = _error = null;
    });
    _debounce = Timer(const Duration(milliseconds: 280),
        () => unawaited(_fetch(reset: true)));
  }

  Future<void> _fetch({bool reset = false}) async {
    if (!reset && (_loading || _cursor == null)) return;
    _debounce?.cancel();
    final generation = ++_generation;
    final query = _query.text.trim();
    setState(() {
      _loading = true;
      _error = null;
      if (reset) {
        _results.clear();
        _cursor = null;
        _unresolved = 0;
      }
    });
    try {
      // A sparse filter can exhaust one scan window without reaching a match.
      // Stop after three windows; going farther always needs a user gesture.
      for (int attempt = 0; attempt < 3; attempt++) {
        final page = await _workRequest('history', {
          ...widget.scope,
          'query': query,
          'status': _status,
          if (widget.canCheck &&
              const {'older', 'failed', 'issues'}.contains(_status))
            'verify': true,
          if (_cursor != null) 'cursor': _cursor,
        });
        if (!mounted || generation != _generation) return;
        final next = page['cursor'] as String?;
        if (page['tasks'] is! List || (next != null && next == _cursor)) {
          throw StateError(t('Refresh history.', '请刷新历史记录。'));
        }
        final rows = _maps(page['tasks']);
        for (final row in rows) {
          if (row['botId'] is! String ||
              row['threadId'] is! String ||
              row['historyRef'] is! String) {
            continue;
          }
          _results[(row['botId'] as String, row['threadId'] as String)] = row;
        }
        _unresolved += (page['unresolved'] as int?) ?? 0;
        _cursor = next;
        if (rows.isNotEmpty || next == null) break;
      }
    } catch (e) {
      if (mounted && generation == _generation) _error = _workError(e);
    } finally {
      if (mounted && generation == _generation) {
        setState(() => _loading = false);
      }
    }
  }

  Future<void> _select(_WorkRow row) async {
    if (_loading) return;
    final generation = ++_generation;
    setState(() => _loading = true);
    try {
      final detail = await _workRequest('detail', {
        'botId': row['botId'],
        'threadId': row['threadId'],
        'historyRef': row['historyRef'],
      });
      if (!mounted ||
          generation != _generation ||
          ModalRoute.of(context)?.isCurrent != true) {
        return;
      }
      if (detail['botId'] != row['botId'] ||
          detail['threadId'] != row['threadId']) {
        throw StateError(t('Reopen the original task.', '请重新打开原任务。'));
      }
      Navigator.pop(context, row);
    } catch (e) {
      if (mounted && generation == _generation) {
        setState(() {
          _error = _workError(e);
          _loading = false;
        });
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final rows = _results.values.toList(growable: false);
    final filters = {
      'all': t('All', '全部'),
      'done': t('Completed', '已完成'),
      'failed': t('Failed', '失败'),
      'issues': t('Review', '需检查'),
      'stopped': t('Stopped', '已停止'),
      'interrupted': t('Interrupted', '已中断'),
      if (widget.canCheck) 'older': t('Check branch', '核实分支')
    };
    return Scaffold(
      appBar: AppBar(
          title: Text(t('Task history', '任务历史')),
          bottom: PreferredSize(
              preferredSize: Size.fromHeight(
                  50 + MediaQuery.textScalerOf(context).scale(12)),
              child: SingleChildScrollView(
                  scrollDirection: Axis.horizontal,
                  padding:
                      const EdgeInsets.symmetric(horizontal: 16, vertical: 4),
                  child: Row(children: [
                    for (final item in filters.entries)
                      Padding(
                          padding: const EdgeInsets.only(right: 6),
                          child: ChoiceChip(
                              label: Text(item.value),
                              selected: _status == item.key,
                              showCheckmark: false,
                              onSelected: (_) {
                                _status = item.key;
                                unawaited(_fetch(reset: true));
                              })),
                  ]))),
          actions: [
            IconButton(
                onPressed: () => _fetch(reset: true),
                tooltip: t('Refresh', '刷新'),
                icon: const Icon(Icons.refresh)),
          ]),
      body: SafeArea(
          child: Center(
              child: ConstrainedBox(
                  constraints: const BoxConstraints(maxWidth: 820),
                  child: ListView.builder(
                      padding: const EdgeInsets.fromLTRB(16, 8, 16, 24),
                      itemCount: rows.length + 2,
                      itemBuilder: (context, index) {
                        if (index == 0) {
                          return Column(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                Text(widget.label,
                                    style:
                                        Theme.of(context).textTheme.labelLarge),
                                const SizedBox(height: 8),
                                TextField(
                                    key: const ValueKey('history-search'),
                                    controller: _query,
                                    maxLength: 120,
                                    onChanged: _changed,
                                    onSubmitted: (_) => _fetch(reset: true),
                                    textInputAction: TextInputAction.search,
                                    decoration: InputDecoration(
                                        prefixIcon: const AppIcon(Icons.search,
                                            size: MozeStyle.iconSize),
                                        counterText: '',
                                        hintText: t(
                                            'Task, project, assistant or model',
                                            '任务、项目、助手或模型'))),
                                const SizedBox(height: 8),
                                if (_unresolved > 0 &&
                                    widget.canCheck &&
                                    _status != 'older')
                                  TextButton.icon(
                                      icon:
                                          const Icon(Icons.fact_check_outlined),
                                      onPressed: () {
                                        _status = 'older';
                                        unawaited(_fetch(reset: true));
                                      },
                                      label: Text(t(
                                          'Check $_unresolved unresolved tasks',
                                          '核实 $_unresolved 项未确定状态'))),
                                if (_unresolved > 0 &&
                                    (!widget.canCheck || _status == 'older'))
                                  Text(t(
                                      '$_unresolved tasks need a check in the original chat.',
                                      '$_unresolved 项请打开原对话核实。')),
                              ]);
                        }
                        if (index > rows.length) {
                          return Padding(
                              padding: const EdgeInsets.symmetric(vertical: 16),
                              child: Column(children: [
                                if (_loading)
                                  const LinearProgressIndicator()
                                else if (_error != null) ...[
                                  Text(_error!,
                                      style: TextStyle(
                                          color: Theme.of(context)
                                              .colorScheme
                                              .error)),
                                  TextButton(
                                      onPressed: () =>
                                          _fetch(reset: _cursor == null),
                                      child: Text(_cursor == null
                                          ? t('Refresh history', '刷新历史记录')
                                          : t('Retry this page', '重试本页')))
                                ] else if (_cursor != null)
                                  OutlinedButton(
                                      onPressed: () => _fetch(),
                                      child: Text(
                                          t('Search older tasks', '查找更早的任务')))
                                else if (rows.isEmpty)
                                  Text(t('No matching tasks', '暂无匹配任务')),
                              ]));
                        }
                        final row = rows[index - 1];
                        return ListTile(
                          contentPadding: EdgeInsets.zero,
                          leading: _WorkMark(row['status']),
                          title: Text(
                              _localizeThreadTitle(context, row['title']),
                              maxLines: 2,
                              overflow: TextOverflow.ellipsis),
                          subtitle: Text([
                            _stateName(context, row['status']),
                            row['botName'],
                            row['projectName'],
                            _workTime(context, row['updated'])
                          ]
                              .whereType<String>()
                              .where((s) => s.isNotEmpty)
                              .join(' · ')),
                          onTap: _loading ? null : () => _select(row),
                        );
                      })))),
    );
  }
}

bool _workActive(_WorkRow? row) =>
    row?['busy'] == true ||
    const {'running', 'waiting', 'parked'}.contains(row?['status']);

class _TaskDetail extends StatefulWidget {
  const _TaskDetail(
      {super.key,
      required this.row,
      required this.files,
      required this.notes,
      this.closePane,
      this.onRoute});
  final ValueChanged<String?>? closePane;
  final Future<void> Function(String)? onRoute;
  final _WorkRow row;
  final Future<void> Function() files;
  final Future<void> Function(String) notes;
  @override
  State<_TaskDetail> createState() => _TaskDetailState();
}

class _TaskDetailState extends State<_TaskDetail> with WidgetsBindingObserver {
  bool _leaving = false;
  void _finish([String? result]) {
    if (_leaving || !mounted || ModalRoute.of(context)?.isCurrent != true)
      return;
    _leaving = true;
    if (widget.closePane != null) {
      widget.closePane!(result);
    } else {
      Navigator.pop(context, result);
    }
  }

  void _finishChat() =>
      _finish(_noticeMessageId == null ? 'chat' : 'chat:$_noticeMessageId');

  _WorkRow? _detail;
  final _copies = <String, String>{};
  int _clockOffset = 0;
  bool _saving = false, _loading = false, _foreground = true;
  String? _error;
  Timer? _timer;
  List<_WorkRow> _olderEvents = const [];
  List<_WorkRow> _pagedRuns = const [];
  bool _olderEarlier = false, _locatingRun = false, _runTargetMissing = false;
  bool _locateStopRequested = false, _olderLoading = false;
  String? _olderLoadError;
  String? _runTargetId, _runLocateError, _selectedRunId, _sourceChecking;
  MozeRunHistoryScope _runScope = MozeRunHistoryScope.all;
  String? _runAnchorId;
  String? _runMissingReason, _runTargetIssue;
  String? _noticeMessageId;
  final _runOverrides = <String, _WorkRow>{};
  final _seenPageBefore = <String>{};
  bool _retryBusy = false;
  int _retrySeq = 0;
  _WorkRow get _ids =>
      {'botId': widget.row['botId'], 'threadId': widget.row['threadId']};
  bool get _legacyNotice => widget.row['legacyNotice'] == true;
  bool get _hasConflictingIds {
    final run = widget.row['runId'];
    final turn = widget.row['turnId'];
    return run is String &&
        run.trim().isNotEmpty &&
        turn is String &&
        turn.trim().isNotEmpty &&
        run.trim() != turn.trim();
  }

  String? get _targetRunRef {
    if (_legacyNotice) return null;
    final run = widget.row['runId'];
    final turn = widget.row['turnId'];
    if (run is String && run.trim().isNotEmpty) return run.trim();
    if (turn is String && turn.trim().isNotEmpty) return turn.trim();
    return null;
  }

  String t(String en, String zh) => _text(context, en, zh);
  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    unawaited(_load());
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _timer?.cancel();
    super.dispose();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    _foreground = state == AppLifecycleState.resumed;
    _timer?.cancel();
    if (_foreground) unawaited(_load());
  }

  Future<void> _noteFrom(_WorkRow row) async {
    final ref = row['noteRef'];
    if (ref is! String) {
      if (row['clipped'] == true ||
          ('${row['text'] ?? ''}').length >= 600 && row['clipped'] == null) {
        ScaffoldMessenger.of(context).showSnackBar(SnackBar(
            content: Text(t('Select the full text in the original chat.',
                '请在原对话选择完整内容。'))));
        return;
      }
      return widget.notes('${row['text']}');
    }
    try {
      final result = await _workRequest(
          'noteSource', {..._ids, 'message': row['id'], 'ref': ref});
      if (!mounted) return;
      if (result['ref'] != ref ||
          result['message'] != row['id'] ||
          result['botId'] != _ids['botId'] ||
          result['threadId'] != _ids['threadId'] ||
          result['text'] is! String) {
        throw StateError(t('Refresh the message.', '请刷新原消息。'));
      }
      await widget.notes(result['text'] as String);
    } catch (e) {
      if (mounted)
        ScaffoldMessenger.of(context)
            .showSnackBar(SnackBar(content: Text(_workError(e))));
    }
  }

  Future<_WorkRow> _snapshot() async {
    final runRef = _targetRunRef;
    final value = await _workRequest('detail', {
      ..._ids,
      if (widget.row['noticeId'] != null) 'noticeId': widget.row['noticeId'],
      if (runRef != null) 'runId': runRef,
    });
    final serverNow = _workMap(value['draftHandoff'])['now'];
    if (serverNow is int)
      _clockOffset = serverNow - DateTime.now().millisecondsSinceEpoch;
    final source = _workMap(value['handoffSource']);
    final previous = _workMap(_detail?['handoffSource']);
    if (previous.isNotEmpty &&
        (previous['workspaceId'] != source['workspaceId'] ||
            previous['origin'] != source['origin'])) {
      throw StateError(
          t('Workspace changed. Reopen the task.', '工作区已切换，请重新打开任务。'));
    }
    if ((value.containsKey('botId') && value['botId'] != _ids['botId']) ||
        (value.containsKey('threadId') &&
            value['threadId'] != _ids['threadId'])) {
      throw StateError(t('Reopen the original task.', '请重新打开原任务。'));
    }
    return value;
  }

  Future<void> _load({bool probe = false}) async {
    if (!mounted || !_foreground || _loading || _saving) return;
    _timer?.cancel();
    if (_hasConflictingIds) {
      // initState calls _load before the first build; yield so Localizations
      // can be read safely, then report the conflict without any host read.
      await Future<void>.value();
      if (!mounted) return;
      final zh = Localizations.localeOf(context).languageCode == 'zh';
      setState(() {
        _error = mozeTaskOpenIssueText(MozeTaskOpenIssue.conflict, zh: zh);
        _runTargetIssue = null;
        _runMissingReason = MozeTaskOpenIssue.conflict.name;
        _selectedRunId = null;
        _runTargetMissing = false;
        _runLocateError = null;
        _locatingRun = false;
      });
      _traceOpenStage(MozeOpenStage.history, MozeOpenStageOutcome.failed,
          issue: MozeOpenIssue.historyConflict, finish: true);
      return;
    }
    _loading = true;
    try {
      if (probe &&
          _detail?['pulse'] is String &&
          _error == null &&
          !_workActive(_detail)) {
        final pulse = await _workRequest('taskPulse', _ids);
        if (!mounted || !_foreground) return;
        if (pulse['pulse'] == _detail?['pulse']) {
          if (_maps(_workMap(_detail?['draftHandoff'])['drafts'])
              .any((d) => d['proposal'] != null)) {
            setState(() {
              if (pulse['now'] is int)
                _clockOffset = (pulse['now'] as int) -
                    DateTime.now().millisecondsSinceEpoch;
            });
          }
          return;
        }
      }
      final value = await _snapshot();
      if (mounted && _foreground) {
        final explicitRun = widget.row['runId'];
        final explicitTurn = widget.row['turnId'];
        final explicit = explicitRun is String && explicitRun.isNotEmpty
            ? explicitRun
            : (explicitTurn is String && explicitTurn.isNotEmpty
                ? explicitTurn
                : null);
        final noticeTurn = _workMap(value['noticeTurn']);
        final noticeTurnId = noticeTurn['turnId'];
        final noticeTarget = widget.row['noticeId'] != null &&
                noticeTurn['id'] == widget.row['noticeId'] &&
                noticeTurnId is String &&
                noticeTurnId.isNotEmpty
            ? noticeTurnId
            : null;
        final idConflict = explicit != null &&
            noticeTarget != null &&
            explicit != noticeTarget;
        // A notice id that did not resolve to its recorded turn cannot fall
        // back to the newest (possibly successful) run.
        final noticeUnresolved = explicit == null &&
            widget.row['noticeId'] != null &&
            noticeTarget == null;
        final legacy = _legacyNotice;
        final noticeMessage = widget.row['noticeId'] != null &&
                noticeTurn['id'] == widget.row['noticeId'] &&
                noticeTurn['message'] is String &&
                (noticeTurn['message'] as String).isNotEmpty
            ? noticeTurn['message'] as String
            : null;
        final target =
            legacy ? null : (explicit ?? noticeTarget ?? _runTargetId);
        final hasRunList = value['runs'] is List;
        final fullRuns = hasRunList ? _maps(value['runs']) : const <_WorkRow>[];
        _olderEvents = const [];
        _pagedRuns = const [];
        _olderEarlier = value['earlier'] == true;
        _olderLoadError = null;
        _seenPageBefore.clear();
        _runOverrides.clear();
        final runs = _mergedRuns(fullRuns);
        var selected = _selectedRunId;
        var targetFound = false;
        if (legacy || idConflict || noticeUnresolved) {
          // An old notification without a run id must never pick the latest
          // (often successful) run and present it as the hit. Conflicting or
          // unresolved identifiers open no run instead of choosing one side.
          selected = null;
        } else if (hasRunList && target != null && target.isNotEmpty) {
          targetFound = runs.any((r) => r['id'] == target);
          if (targetFound) {
            selected = target;
          } else {
            selected = null;
          }
        } else if (selected == null || !runs.any((r) => r['id'] == selected)) {
          selected = runs.isNotEmpty ? runs.first['id'] as String? : null;
        }
        setState(() {
          _detail = value;
          _error = null;
          _runTargetId = target;
          _selectedRunId = selected;
          if (_runAnchorId == null ||
              !runs.any((run) => run['id'] == _runAnchorId)) {
            _runAnchorId = selected;
            _runScope = MozeRunHistoryScope.all;
          }
          _runTargetMissing = idConflict || noticeUnresolved;
          _runMissingReason =
              idConflict ? MozeTaskOpenIssue.conflict.name : null;
          _runTargetIssue = idConflict ? MozeTaskOpenIssue.conflict.name : null;
          _runLocateError = null;
          _locatingRun = false;
          _locateStopRequested = false;
          _noticeMessageId = noticeMessage;
        });
        if (idConflict) {
          _traceOpenStage(MozeOpenStage.history, MozeOpenStageOutcome.failed,
              issue: MozeOpenIssue.historyConflict, finish: true);
        } else if (noticeUnresolved) {
          _traceOpenStage(MozeOpenStage.history, MozeOpenStageOutcome.failed,
              issue: MozeOpenIssue.historyRunMissing, finish: true);
        } else if (!legacy &&
            !noticeUnresolved &&
            hasRunList &&
            target != null &&
            target.isNotEmpty) {
          if (targetFound) {
            _traceOpenStage(
                MozeOpenStage.history, MozeOpenStageOutcome.completed,
                finish: true);
          } else {
            unawaited(_locateTargetRun());
          }
        } else if (hasRunList && selected != null) {
          _traceOpenStage(MozeOpenStage.history, MozeOpenStageOutcome.completed,
              finish: true);
        }
      }
    } catch (e) {
      if (mounted) {
        final issue = mozeClassifyTaskOpenIssue(e);
        setState(() {
          _runTargetIssue = issue.name;
          _runMissingReason = issue.name;
          _error = _workError(e);
        });
        _traceOpenStage(MozeOpenStage.history, MozeOpenStageOutcome.failed,
            issue: MozeOpenIssue.historyOffline, finish: true);
      }
    } finally {
      _loading = false;
      final draft = _workMap(_detail?['draftHandoff']);
      final reviewing = draft['protocol'] == 1 &&
          (_workMap(_detail?['handoffSource'])['origin'] == 'host' ||
              _maps(draft['drafts']).any((d) => d['proposal'] != null));
      if (mounted &&
          _foreground &&
          (_workActive(_detail) || reviewing || _error != null)) {
        final lite = _detail?['pulse'] is String &&
            !_workActive(_detail) &&
            _error == null;
        _timer = Timer(
            lite
                ? const Duration(milliseconds: 1600)
                : Duration(seconds: _error == null ? 4 : 20),
            () => unawaited(_load(probe: lite)));
      }
    }
  }

  List<_WorkRow> _mergedRuns(Iterable<_WorkRow> base) {
    final out = <String, _WorkRow>{};
    void add(_WorkRow run) {
      final id = run['id'];
      if (id is! String || id.isEmpty) return;
      out.putIfAbsent(id, () => Map<String, Object?>.from(run));
    }

    for (final run in base) {
      add(run);
    }
    for (final run in _pagedRuns) {
      add(run);
    }
    for (final entry in _runOverrides.entries) {
      final current = out[entry.key];
      out[entry.key] = current == null
          ? Map<String, Object?>.from(entry.value)
          : {...current, ...entry.value};
    }
    return out.values.toList(growable: false);
  }

  List<_WorkRow> get _allRuns =>
      _detail == null ? const [] : _mergedRuns(_maps(_detail!['runs']));

  void _stopLocateTargetRun() {
    if (!_locatingRun) return;
    _locateStopRequested = true;
    if (mounted) {
      setState(() {
        _locatingRun = false;
        _runLocateError = null;
      });
    }
  }

  Future<Map<String, Object?>?> _fetchOlderEventsPage() async {
    final history = [..._olderEvents, ..._maps(_detail?['events'])];
    final oldest = history.isNotEmpty ? history.first['id'] : null;
    if (oldest is! String || oldest.isEmpty) {
      throw StateError(
          t('Earlier records have no locating cursor.', '更早记录缺少定位标识。'));
    }
    if (_seenPageBefore.contains(oldest)) {
      throw StateError(
          t('History did not advance. Try again.', '历史记录没有继续向前，请重试。'));
    }
    final runRef = _targetRunRef;
    final page = await _workRequest('detailEvents', {
      ..._ids,
      'before': oldest,
      if (widget.row['noticeId'] != null) 'noticeId': widget.row['noticeId'],
      if (runRef != null) 'runId': runRef,
    });
    if (!mounted) return null;
    if ((page.containsKey('botId') && page['botId'] != _ids['botId']) ||
        (page.containsKey('threadId') &&
            page['threadId'] != _ids['threadId']) ||
        page['events'] is! List ||
        page['runs'] is! List) {
      throw StateError(t('Refresh the task history.', '请刷新任务历史。'));
    }
    _seenPageBefore.add(oldest);
    final events = _maps(page['events']);
    final runs = _maps(page['runs']);
    _olderEvents = [...events, ..._olderEvents];
    _pagedRuns = [..._pagedRuns, ...runs];
    _olderEarlier = page['earlier'] == true;
    return page;
  }

  Future<void> _loadOlderEvents() async {
    if (_olderLoading || _locatingRun || !mounted || !_olderEarlier) return;
    setState(() {
      _olderLoading = true;
      _olderLoadError = null;
    });
    try {
      final page = await _fetchOlderEventsPage();
      if (!mounted || page == null) return;
      setState(() {});
    } catch (e) {
      if (mounted) setState(() => _olderLoadError = _workError(e));
    } finally {
      if (mounted) setState(() => _olderLoading = false);
    }
  }

  Future<void> _locateTargetRun() async {
    final target = _runTargetId;
    if (_locatingRun || !mounted || target == null || target.isEmpty) return;
    if (_detail?['runs'] is! List) return;
    setState(() {
      _locatingRun = true;
      _locateStopRequested = false;
      _runLocateError = null;
      _runTargetMissing = false;
      _runMissingReason = null;
    });
    try {
      for (var attempt = 0; attempt < 100; attempt++) {
        if (!mounted) return;
        if (_locateStopRequested) return;
        if (_allRuns.any((run) => run['id'] == target)) {
          setState(() {
            _selectedRunId = target;
            _runAnchorId = target;
            _runLocateError = null;
            _runTargetMissing = false;
            _runMissingReason = null;
          });
          _traceOpenStage(MozeOpenStage.history, MozeOpenStageOutcome.completed,
              finish: true);
          return;
        }
        if (!_olderEarlier) {
          setState(() {
            _selectedRunId = null;
            _runTargetMissing = true;
            _runMissingReason = null;
            _runLocateError = null;
          });
          _traceOpenStage(MozeOpenStage.history, MozeOpenStageOutcome.failed,
              issue: MozeOpenIssue.historyRunMissing, finish: true);
          return;
        }
        final page = await _fetchOlderEventsPage();
        if (!mounted || _locateStopRequested) return;
        if (page == null) return;
        final events = _maps(page['events']);
        final runs = _maps(page['runs']);
        if (events.isEmpty && runs.isEmpty) {
          setState(() {
            _selectedRunId = null;
            _runTargetMissing = true;
            _runMissingReason = null;
          });
          _traceOpenStage(MozeOpenStage.history, MozeOpenStageOutcome.failed,
              issue: MozeOpenIssue.historyRunMissing, finish: true);
          return;
        }
        final found = _allRuns.any((run) => run['id'] == target);
        setState(() {
          if (found) {
            _selectedRunId = target;
            _runAnchorId = target;
            _runLocateError = null;
            _runTargetMissing = false;
            _runMissingReason = null;
          }
        });
        if (found) {
          _traceOpenStage(MozeOpenStage.history, MozeOpenStageOutcome.completed,
              finish: true);
          return;
        }
      }
      if (mounted && !_locateStopRequested) {
        setState(() => _runLocateError = t(
            'History is too long to scan. Open the original chat.',
            '历史记录过长，请打开原对话定位。'));
        _traceOpenStage(MozeOpenStage.history, MozeOpenStageOutcome.failed,
            issue: MozeOpenIssue.historyRunMissing, finish: true);
      }
    } catch (e) {
      if (mounted && !_locateStopRequested) {
        final issue = mozeClassifyTaskOpenIssue(e);
        setState(() {
          _runLocateError = _workError(e);
          _runMissingReason = issue.name;
        });
        _traceOpenStage(MozeOpenStage.history, MozeOpenStageOutcome.failed,
            issue: MozeOpenIssue.historyOffline, finish: true);
      }
    } finally {
      if (mounted) setState(() => _locatingRun = false);
    }
  }

  Future<void> _openFailureRoute(String route) async {
    final navigate = widget.onRoute;
    if (navigate != null) await navigate(route);
  }

  Future<void> _reloadRunResult(_WorkRow run) async {
    final runId = run['id'];
    if (runId is! String || runId.isEmpty || _retryBusy || _saving || !mounted)
      return;
    setState(() => _retryBusy = true);
    try {
      final requestId =
          'reload-${DateTime.now().microsecondsSinceEpoch}-${++_retrySeq}';
      final result = await _workRequest('retryRun', {
        ..._ids,
        'runId': runId,
        'mode': 'reread',
        'requestId': requestId,
      });
      if (!mounted) return;
      final freshRun = _workMap(result['run']);
      if (result['mode'] != 'reread' ||
          result['runId'] != runId ||
          freshRun['id'] != runId) {
        throw StateError(t('Refresh the result.', '请刷新结果。'));
      }
      setState(() {
        _runOverrides[runId] = freshRun;
        if (_selectedRunId == null) _selectedRunId = runId;
      });
      if (!mounted) return;
      ScaffoldMessenger.of(context)
        ..clearSnackBars()
        ..showSnackBar(SnackBar(
            content: Text(result['verified'] == true
                ? t('Result reloaded and verified.', '已重新读取并核对结果。')
                : t('Result reloaded. Verification is still unavailable.',
                    '已重新读取结果，但暂时无法核对。'))));
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context)
          ..clearSnackBars()
          ..showSnackBar(SnackBar(content: Text(_workError(e))));
      }
    } finally {
      if (mounted) setState(() => _retryBusy = false);
    }
  }

  Future<void> _retryRun(_WorkRow run, String mode) async {
    final runId = run['id'];
    if (runId is! String ||
        runId.isEmpty ||
        _retryBusy ||
        _saving ||
        !mounted ||
        !_foreground) {
      return;
    }
    setState(() => _retryBusy = true);
    var dispatched = false;
    try {
      final requestId =
          'retry-${DateTime.now().microsecondsSinceEpoch}-${++_retrySeq}';
      final result = await _workRequest('retryRun', {
        ..._ids,
        'runId': runId,
        'mode': mode,
        'requestId': requestId,
      });
      if (!mounted) return;
      if (result['accepted'] != true ||
          result['mode'] != mode ||
          result['runId'] != runId) {
        throw StateError(t('Retry was not accepted. Reload the result first.',
            '重试未被接受，请先重新读取结果。'));
      }
      final guard = _workMap(result['continue']);
      final sendId = guard['sendId'];
      final leaf = guard['expectedActiveLeafId'];
      final approval = guard['expectedApprovalMode'];
      if (sendId is! String ||
          sendId.isEmpty ||
          leaf is! String ||
          leaf.isEmpty ||
          approval is! String ||
          !const {'ask', 'full'}.contains(approval)) {
        throw StateError(t(
            'Retry could not be started safely. Open the original chat.',
            '无法安全开始重试，请打开原对话。'));
      }
      final live = await _snapshot();
      if (!mounted) return;
      if (_workActive(live) || live['lastEvent'] != leaf) {
        throw StateError(t(
            'The conversation changed. Check the latest result first.',
            '对话有新内容，请先查看最新结果。'));
      }
      final current = _workMap(live['resume']);
      if (current['sendId'] != sendId ||
          current['expectedActiveLeafId'] != leaf ||
          current['expectedApprovalMode'] != approval) {
        throw StateError(t(
            'The conversation changed. Check the latest result first.',
            '对话有新内容，请先查看最新结果。'));
      }
      if (!mounted || !_foreground) return;
      final zh = Localizations.localeOf(context).languageCode == 'zh';
      final text = mode == 'step'
          ? (zh
              ? '仅重试上次失败的那一步。先核对已有结果，不要重复已成功的步骤，也不要重复已经生效的写入、发送、发布或付款；如果结果已经成功，请直接说明，不要再次执行。'
              : 'Retry only the failed step. Verify existing results first and do not repeat steps that already succeeded, wrote files, sent messages, published, or paid. If the result already succeeded, report it without running it again.')
          : (zh
              ? '从头重新执行这个任务。保留之前已生成的全部结果，不要覆盖或删除。'
              : 'Run this task again from the start. Keep all previously produced results and do not overwrite or delete them.');
      final accepted = await _native.invokeMethod<bool>('mozeContinueRun', {
        ..._ids,
        'text': text,
        'sendId': sendId,
        'expectedActiveLeafId': leaf,
        'expectedApprovalMode': approval,
      });
      if (!mounted) return;
      if (accepted != true) {
        throw StateError(t(
            'The retry could not start. Check the latest result.',
            '重试未能开始，请查看最新结果。'));
      }
      dispatched = true;
      ScaffoldMessenger.of(context)
        ..clearSnackBars()
        ..showSnackBar(SnackBar(
            content: Text(t(
                'New run started. The original run record and its artifacts are kept.',
                '已开始新的执行，原运行记录与产物仍保留。'))));
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context)
          ..clearSnackBars()
          ..showSnackBar(SnackBar(content: Text(_workError(e))));
      }
    } finally {
      if (mounted) setState(() => _retryBusy = false);
      if (dispatched && mounted) unawaited(_load());
    }
  }

  Future<void> _copyRunDiagnostics(_WorkRow run) async {
    var appVersion = '0.5.6';
    var buildNumber = '506';
    try {
      final about =
          await _native.invokeMapMethod<String, Object?>('getAboutInfo');
      if (about?['appVersion'] is String)
        appVersion = about!['appVersion'] as String;
      final code = about?['versionCode'];
      if (code != null) buildNumber = '$code';
    } catch (e, st) {
          // Older hosts may not expose About info; the reviewed release fallback stays.
          mozeLog.warn('workbench', 'caught exception in workbench._copyRunDiagnostics', e, st);
        }
    if (!mounted) return;
    final zh = Localizations.localeOf(context).languageCode == 'zh';
    final text = buildTaskRunDiagnostics(
      run,
      appVersion: appVersion,
      buildNumber: buildNumber,
      serverVersion: _workMap(run['diagnostics'])['serverVersion'] is String
          ? _workMap(run['diagnostics'])['serverVersion'] as String
          : 'unknown',
      zh: zh,
    );
    await Clipboard.setData(ClipboardData(text: text));
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text(t('Diagnostics copied.', '已复制诊断信息。'))));
  }

  String _sourceIssue(BuildContext context, String en, String zh) =>
      Localizations.localeOf(context).languageCode == 'zh' ? zh : en;

  Future<void> _viewArtifactSource(_WorkRow run, _WorkRow artifact) async {
    if (_sourceChecking != null || _saving || _retryBusy || !mounted) return;
    final messageId = artifact['messageId'];
    final ordinal = artifact['ordinal'];
    final artifactId = artifact['id'];
    if (messageId is! String ||
        messageId.isEmpty ||
        ordinal is! int ||
        artifactId is! String) {
      return;
    }
    final pinned = _workMap(_detail?['handoffSource']);
    final origin = pinned['origin'];
    final workspace = pinned['workspaceId'];
    final target = pinned['targetId'];
    if (!const {'host', 'companion', 'local'}.contains(origin) ||
        workspace is! String ||
        workspace.isEmpty ||
        target is! String ||
        target.isEmpty) {
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(
          content: Text(t(
              'Workspace identity unavailable. Check the activity below.',
              '工作区标识缺失，请查看下方执行记录。'))));
      return;
    }
    setState(() => _sourceChecking = artifactId);
    _WorkRow? fresh;
    Object? failure;
    try {
      fresh = await _snapshot().timeout(const Duration(seconds: 10));
    } catch (e) {
      failure = e;
    }
    if (!mounted) return;
    setState(() => _sourceChecking = null);
    if (failure != null) {
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(
          content: Text(
              t('Could not verify the source. Try again.', '无法核对来源，请重试。'))));
      return;
    }
    if (ModalRoute.of(context)?.isCurrent != true ||
        WidgetsBinding.instance.lifecycleState != AppLifecycleState.resumed) {
      return;
    }
    final next = _workMap(fresh?['handoffSource']);
    String? issue;
    if (!const {'host', 'companion', 'local'}.contains(next['origin']) ||
        next['workspaceId'] is! String ||
        next['targetId'] is! String) {
      issue = _sourceIssue(
          context,
          'Workspace identity unavailable. Check the activity below.',
          '工作区标识缺失，请查看下方执行记录。');
    } else if (next['origin'] != origin ||
        next['workspaceId'] != workspace ||
        next['targetId'] != target) {
      issue = _sourceIssue(
          context, 'Workspace changed. Reopen the task.', '工作区已切换，请重新打开任务。');
    } else if (fresh?['botId'] != _ids['botId'] ||
        fresh?['threadId'] != _ids['threadId']) {
      issue = _sourceIssue(
          context, 'Task changed. Reopen the task.', '任务已切换，请重新打开任务。');
    }
    _WorkRow? row;
    if (issue == null) {
      final rows = <_WorkRow>[
        ..._maps(fresh?['events']),
        ..._olderEvents,
      ].where((event) => event['id'] == messageId).toList();
      if (rows.isEmpty) {
        issue = _sourceIssue(
            context,
            'Source is outside recent activity. Check the original chat.',
            '近期记录中找不到这条消息，请查看原对话。');
      } else if (rows.length > 1) {
        issue = _sourceIssue(context,
            'Duplicate message ID. Check the original chat.', '消息编号重复，请查看原对话。');
      } else {
        row = rows.single;
        final files = row['files'];
        final file = files is List && ordinal < files.length && ordinal >= 0
            ? files[ordinal]
            : null;
        if (file is! Map) {
          issue = _sourceIssue(context,
              'Attachment changed. Refresh this task.', '附件已变化，请刷新任务。');
        } else {
          final fileRef = file['ref'];
          final artifactRef = artifact['ref'];
          final fileKind = file['kind'];
          if (artifactRef is String && artifactRef.isNotEmpty) {
            if (fileRef != artifactRef) {
              issue = _sourceIssue(context,
                  'Attachment changed. Refresh this task.', '附件已变化，请刷新任务。');
            }
          } else if (fileKind != artifact['kind']) {
            issue = _sourceIssue(context,
                'Attachment changed. Refresh this task.', '附件已变化，请刷新任务。');
          }
        }
      }
    }
    if (issue != null || row == null) {
      ScaffoldMessenger.of(context)
          .showSnackBar(SnackBar(content: Text(issue ?? '')));
      return;
    }
    final sourceRow = row;
    final at = sourceRow['at'];
    final when = _workTime(context, at);
    final who = '${widget.row['botName'] ?? ''}'.trim();
    final text =
        sourceRow['text'] is String ? (sourceRow['text'] as String).trim() : '';
    final name = '${artifact['name'] ?? ''}';
    final label = t('Artifact #${ordinal + 1}', '产物 #${ordinal + 1}');
    final title = t('Source message', '来源消息');
    final note = t(
        'Message excerpt and attachment identity checked against this task.',
        '已在本任务中核对来源消息摘录与附件版本。');
    await showModalBottomSheet<void>(
      context: context,
      sheetAnimationStyle: MozeMotion.sheetStyle(context),
      useSafeArea: true,
      isScrollControlled: true,
      showDragHandle: true,
      builder: (sheet) {
        final style = Theme.of(sheet).textTheme;
        return SafeArea(
            child: SingleChildScrollView(
          padding: const EdgeInsets.fromLTRB(20, 0, 20, 24),
          child:
              Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
            Row(children: [
              Expanded(
                  child: Text(title,
                      style: AppTextStyle.title3.of(sheet, emphasized: true))),
              IconButton(
                  onPressed: () => Navigator.pop(sheet),
                  tooltip: MaterialLocalizations.of(sheet).closeButtonTooltip,
                  icon: const Icon(Icons.close)),
            ]),
            Text(
                [who, when, messageId]
                    .where((value) => value.isNotEmpty)
                    .join(' · '),
                style: MozeStyle.metadata(sheet)),
            const SizedBox(height: 12),
            if (text.isNotEmpty) MozeSelectableText(text),
            const Divider(height: 24),
            Text(label, style: style.labelMedium),
            MozeSelectableText(name, style: style.titleMedium),
            const SizedBox(height: 8),
            Text(note, style: style.bodySmall),
          ]),
        ));
      },
    );
  }

  Future<void> _action(Future<void> Function() run) async {
    if (_saving || !mounted) return;
    if (_loading) {
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(
          content: Text(t('Refreshing, please try again.', '正在刷新，请稍后重试。'))));
      return;
    }
    setState(() => _saving = true);
    _timer?.cancel();
    try {
      await run();
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context)
            .showSnackBar(SnackBar(content: Text(_workError(e))));
      }
    } finally {
      if (mounted) {
        setState(() => _saving = false);
        await _load();
      }
    }
  }

  Future<void> _stop() async {
    // Capture before showing the dialog: background polling may observe a new run.
    final turn = _detail?['turnId'];
    if (turn is! String || turn.isEmpty) return;
    final stop = await showDialog<bool>(
        context: context,
        builder: (ctx) => AlertDialog(
                title: Text(t('Stop this task?', '停止当前任务？')),
                content: Text('${widget.row['title']}'),
                actions: [
                  TextButton(
                      onPressed: () => Navigator.pop(ctx),
                      child: Text(t('Cancel', '取消'))),
                  FilledButton(
                      onPressed: () => Navigator.pop(ctx, true),
                      child: Text(t('Stop', '停止')))
                ]));
    if (stop == true && mounted) {
      await _action(() async {
        final live = await _snapshot();
        if (!_workActive(live) || live['turnId'] != turn) {
          throw StateError(
              t('Task changed, please check again.', '任务已经变化，请重新确认。'));
        }
        if (!mounted || !_foreground) return;
        final accepted = await _native
            .invokeMethod<bool>('mozeStopRun', {..._ids, 'turnId': turn});
        if (mounted && accepted != true) {
          throw StateError(t('This run has ended.', '这次执行已结束。'));
        }
      });
    }
  }

  Future<void> _draftAction(_WorkRow row, {required bool review}) async {
    final binding = _workMap(row['binding']);
    final address = <String, Object?>{
      ..._ids,
      'binding': binding,
      'receipt': row['receipt']
    };
    final device = '${binding['device'] ?? ''}';
    final shortId = device.substring(0, math.min(device.length, 8));
    final copyKey = jsonEncode([
      binding['workspaceId'],
      binding['device'],
      binding['botId'],
      binding['threadId'],
      binding['boardId'],
      binding['blockId']
    ]);
    var text = _copies[copyKey] ?? '';
    final decision = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        scrollable: true,
        title: Text(review
            ? t('Append to this draft?', '确认追加到原草稿？')
            : t('Propose an addition', '提交补写内容')),
        content: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text('${row['title']} · v${binding['version']}'),
              Text(t('Phone $shortId · check this code on both devices',
                  '手机 $shortId · 请核对双端编号')),
              const SizedBox(height: 12),
              if (review)
                MozeSelectableText('${row['text']}')
              else
                TextFormField(
                    initialValue: text,
                    maxLength: 1600,
                    minLines: 3,
                    maxLines: 8,
                    decoration: InputDecoration(
                        hintText: t(
                            'Text only. Review on Mac within 10 minutes.',
                            '仅追加文字，10 分钟内到 Mac 确认。')),
                    onChanged: (v) => text = v),
            ]),
        actions: [
          TextButton(
              onPressed: () => Navigator.pop(ctx),
              child: Text(t('Cancel', '取消'))),
          if (review)
            TextButton(
                onPressed: () => Navigator.pop(ctx, false),
                child: Text(t('Decline', '拒绝'))),
          FilledButton(
              onPressed: () {
                if (review || text.trim().isNotEmpty) Navigator.pop(ctx, true);
              },
              child: Text(review
                  ? t('Append once', '仅追加一次')
                  : t('Send for review', '提交审核'))),
        ],
      ),
    );
    if (decision == null || !mounted || !_foreground) return;
    if (!review) _copies[copyKey] = text;
    await _action(() async {
      final live = await _snapshot();
      if (!mounted || !_foreground) return;
      final current = _workMap(live['draftHandoff']);
      if (current['unknown'] == true ||
          current['protocol'] != 1 ||
          !_maps(current['drafts']).any((r) =>
              r['receipt'] == row['receipt'] &&
              r['proposal'] == row['proposal'])) {
        throw StateError(t('Review the current version.', '请核对最新版本。'));
      }
      final result =
          await _workRequest(review ? 'draftDecision' : 'draftPropose', {
        ...address,
        if (review) ...{'approve': decision, 'proposal': row['proposal']} else
          'text': text.trim()
      });
      if (!mounted) return;
      if (result['receipt'] != row['receipt'] ||
          result['outcome'] == 'unknown') {
        throw StateError(
            t('Result unknown. Verify on the Mac.', '写入结果未知，请回 Mac 核实。'));
      }
    });
  }

  Future<void> _resolveDraft(_WorkRow check) async {
    final saved = check['observed'] == 'saved';
    final ok = await showDialog<bool>(
        context: context,
        builder: (ctx) => AlertDialog(
                scrollable: true,
                title: Text(saved
                    ? t('Confirm it was saved?', '确认已写入？')
                    : t('Confirm it was not written?', '确认未写入？')),
                content: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Text('${check['title']} · v${check['version']}'),
                      const SizedBox(height: 12),
                      MozeSelectableText('${check['excerpt'] ?? ''}'),
                      const SizedBox(height: 12),
                      Text(t(
                          'Only the receipt changes. The draft stays as shown.',
                          '仅更新回执，草稿原文保持不变。'))
                    ]),
                actions: [
                  TextButton(
                      onPressed: () => Navigator.pop(ctx, false),
                      child: Text(t('Cancel', '取消'))),
                  FilledButton(
                      key: const ValueKey('draft-resolve-confirm'),
                      onPressed: () => Navigator.pop(ctx, true),
                      child: Text(t('Confirm receipt', '确认回执')))
                ]));
    if (ok != true || !mounted || !_foreground) return;
    await _action(() async {
      final now = await _snapshot();
      final fresh = _workMap(_workMap(now['draftHandoff'])['reconcile']);
      if (!mounted ||
          !_foreground ||
          fresh['proof'] != check['proof'] ||
          _workMap(now['handoffSource'])['origin'] != 'host') {
        throw StateError(t('Draft changed. Review it again.', '草稿已变化，请重新核对。'));
      }
      final answer = await _workRequest('draftReconcile', {
        ..._ids,
        'receipt': check['receipt'],
        'proof': check['proof'],
        'observed': check['observed']
      });
      if (answer['receipt'] != check['receipt'] ||
          answer['outcome'] != check['observed'])
        throw StateError(t('Receipt not confirmed.', '回执未确认。'));
    });
  }

  String _remaining(_WorkRow row) {
    final end = row['expires'];
    if (end is! int) return '';
    final seconds =
        ((end - DateTime.now().millisecondsSinceEpoch - _clockOffset) / 1000)
            .ceil();
    if (seconds <= 0) return t(' · Expired', ' · 已过期');
    return ' · ${seconds ~/ 60}:${(seconds % 60).toString().padLeft(2, '0')}';
  }

  List<Widget> _draftPanel(_WorkRow data, bool enabled) {
    final source = _workMap(data['handoffSource']);
    final draft = _workMap(data['draftHandoff']);
    final remote = source['origin'] == 'companion';
    final host = source['origin'] == 'host';
    if (source.isEmpty) {
      return [
        Text(t('Open the original chat on its device to continue.',
            '请在原设备打开原对话继续。'))
      ];
    }
    if (!host && !remote) return [];
    final unknown = draft['unknown'] == true;
    final check = _workMap(draft['reconcile']);
    final rows = _maps(draft['drafts']);
    final last = _workMap(draft['last']);
    final outcome = last['outcome'];
    final phone = rows.isEmpty
        ? ''
        : '${_workMap(rows.first['binding'])['device'] ?? ''}';
    final code = phone.substring(0, math.min(phone.length, 8));
    return [
      if (remote) Text(t('Source: Mac workspace', '来源：Mac 工作区')),
      if (remote && code.isNotEmpty) Text(t('Phone $code', '手机 $code')),
      if (unknown)
        Text(t('Result unknown. Verify the draft on Mac before proceeding.',
            '写入结果未知，请回 Mac 核实草稿。')),
      if (unknown && host && check['proof'] is String)
        OutlinedButton(
            key: const ValueKey('draft-resolve'),
            onPressed: enabled ? () => _resolveDraft(check) : null,
            child: Text(t('Compare draft and receipt', '核对原稿与回执'))),
      if (!unknown && outcome == 'notWritten')
        Text(t(
            'Confirmed not written. You can propose again.', '已核对未写入，可重新提议。')),
      if (!unknown && outcome == 'saved')
        Text(t('Draft saved on Mac', '草稿已保存到 Mac')),
      if (!unknown && outcome == 'declined')
        Text(t('Addition declined on Mac', 'Mac 已拒绝补写')),
      if (!unknown &&
          remote &&
          (draft['protocol'] != 1 || rows.isEmpty) &&
          outcome == null)
        Text(t('Continue this task in the original chat on Mac.',
            '请在 Mac 原对话继续此任务。')),
      if (!unknown && draft['protocol'] == 1)
        for (final row in rows)
          ListTile(
              contentPadding: EdgeInsets.zero,
              title: Text('${row['title']}'),
              subtitle: Text(host
                  ? t('Review phone addition', '审核手机补写内容') + _remaining(row)
                  : row['proposal'] != null
                      ? t('Awaiting Mac approval', '等待 Mac 确认') +
                          _remaining(row)
                      : t('Add to draft · confirm on Mac', '补写草稿 · 在 Mac 上确认')),
              onTap: enabled && (host || row['proposal'] == null)
                  ? () => _draftAction(row, review: host)
                  : null),
    ];
  }

  Widget _costBreakdownCard(Map<String, Object?> data) {
    final traces = <Map<String, Object?>>[];
    final rawTraces = data['traces'];
    if (rawTraces is List) {
      for (final t in rawTraces) {
        if (t is Map) traces.add(Map<String, Object?>.from(t));
      }
    } else {
      final runs = data['runs'] is List ? data['runs'] as List : const [];
      for (final r in runs) {
        if (r is! Map) continue;
        final u = _workMap(r['usage']);
        final cost = u['costUsd'] ?? r['costUsd'];
        traces.add({
          'taskId': '${r['id'] ?? widget.row['threadId'] ?? 'task'}',
          'kind': 'model',
          'durationMs': (r['durationMs'] as num?)?.toInt() ?? 0,
          'cachedTokens': (u['cachedTokens'] as num?)?.toInt() ?? 0,
          if (cost is num) 'costUsd': cost,
          if (r['estimatedCostUsd'] is num)
            'estimatedCostUsd': r['estimatedCostUsd'],
          if (r['costBasis'] is String) 'costBasis': r['costBasis'],
          if ((r['attempt'] as num?)?.toInt() != null &&
              (r['attempt'] as num).toInt() > 1)
            'isRetry': true,
        });
      }
    }
    final summaries = summarizeMozeTaskCosts(traces);
    var modelCalls = 0, toolCalls = 0, retries = 0, cached = 0, unknown = 0;
    double known = 0, est = 0;
    for (final s in summaries.values) {
      modelCalls += s.modelCalls;
      toolCalls += s.toolCalls;
      retries += s.retries;
      cached += s.cachedTokens;
      unknown += s.unknownCostCount;
      known += s.knownBillUsd;
      est += s.estimatedCostUsd;
    }
    final settings = MozeAssistant700Store.shared
        .assistantSettingsFor(WorkspaceScope.pinnedScope ?? 'local');
    return Padding(
      padding: const EdgeInsets.only(top: 6, bottom: 4),
      child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        Text(
            '开销明细：模型调用 $modelCalls 次 · 工具 $toolCalls 次 · 重试 $retries 次 · 缓存 token $cached',
            style: MozeStyle.metadata(context)),
        Text(
            unknown == 0 && modelCalls > 0
                ? '费用：已知/估算合计 USD ${(known + est).toStringAsFixed(4)}（已知 $known）'
                : '费用：已知账单 USD ${known.toStringAsFixed(4)} · 估算 ${est.toStringAsFixed(4)} · 未知 $unknown 项',
            style: MozeStyle.metadata(context)),
        Text(
            '预算：单次 ${(settings['perTaskBudgetUsd'] as num?)?.toDouble() ?? 2.0} / 每日 ${(settings['dailyBudgetUsd'] as num?)?.toDouble() ?? 10.0} · 超限先交付已有结果，重试不切收费模型',
            style: MozeStyle.metadata(context)),
      ]),
    );
  }

  Future<void> _continue() async {
    final resume = _workMap(_detail?['resume']);
    final leaf = resume['expectedActiveLeafId'];
    if (leaf is! String || leaf.isEmpty || leaf != _detail?['lastEvent']) {
      return;
    }
    final wsScope = WorkspaceScope.pinnedScope ?? 'local';
    final policySettings =
        MozeAssistant700Store.shared.assistantSettingsFor(wsScope);
    final usage0 = _workMap(_detail?['usage']);
    final costRaw = usage0['costUsd'];
    final knownCost = costRaw is num ? costRaw.toDouble() : 0.0;
    final nextEst =
        costRaw is num ? (knownCost * 0.2).clamp(0.01, 5.0).toDouble() : 0.05;
    final budgetPolicy = MozeModelBudgetPolicy(
      perTaskUsd:
          (policySettings['perTaskBudgetUsd'] as num?)?.toDouble() ?? 2.0,
      dailyUsd: (policySettings['dailyBudgetUsd'] as num?)?.toDouble() ?? 10.0,
      allowPaidOrExternalRetrySwitch:
          policySettings['allowPaidRetrySwitch'] == true,
    );
    final gate = evaluateMozeBudgetGate(
      task: MozeTaskCostSummary(
        taskId: '${widget.row['threadId'] ?? 'task'}',
        modelCalls: 1,
        toolCalls: 0,
        toolDurationMs: 0,
        retries: 0,
        cachedTokens: (usage0['cachedTokens'] as num?)?.toInt() ?? 0,
        knownBillUsd: knownCost,
        estimatedCostUsd: 0,
        unknownCostCount: costRaw is num ? 0 : 1,
      ),
      todayKnownPlusEstimatedUsd:
          (policySettings['todayModelSpendUsd'] as num?)?.toDouble() ??
              knownCost,
      nextCallEstimatedUsd: nextEst,
      policy: budgetPolicy,
    );
    if (!gate.canRun && mounted) {
      await showDialog<void>(
        context: context,
        builder: (d) => AlertDialog(
          title: const Text('已达预算上限 · 先交付已有结果'),
          content: Text(
              '${gate.reason}\n\n本次继续不会发起新模型调用，已有成果保留在本页。下次调用费用按估算预留 $nextEst 美元。'),
          actions: [
            TextButton(
              onPressed: () {
                Navigator.pop(d);
                Navigator.of(context).push<void>(MozePageRoute<void>(
                  builder: (_) =>
                      MozeQualityControlsPage(workspaceScope: wsScope),
                ));
              },
              child: const Text('调整预算'),
            ),
            FilledButton(
              onPressed: () => Navigator.pop(d),
              child: const Text('知道了'),
            ),
          ],
        ),
      );
      return;
    }
    var text = t(
        'Check the last completed step. Continue unfinished work without repeating completed actions.',
        '先核对上次完成的位置，继续未完成部分，避免重复执行已完成的操作。');
    final reply = await showDialog<String>(
        context: context,
        builder: (ctx) => AlertDialog(
                title: Text(resume['expectedApprovalMode'] == 'full'
                    ? t('Continue with full access?', '沿用完全访问权限继续？')
                    : t('Continue in the same chat', '在原对话继续')),
                content: TextFormField(
                    initialValue: text,
                    autofocus: true,
                    minLines: 3,
                    maxLines: 7,
                    maxLength: 2000,
                    onChanged: (v) => text = v),
                actions: [
                  TextButton(
                      onPressed: () => Navigator.pop(ctx),
                      child: Text(t('Cancel', '取消'))),
                  FilledButton(
                      onPressed: () {
                        if (text.trim().isNotEmpty) {
                          Navigator.pop(ctx, text.trim());
                        }
                      },
                      child: Text(t('Send', '发送')))
                ]));
    if (reply != null && mounted) {
      await _action(() async {
        final live = await _snapshot();
        if (_workActive(live)) {
          throw StateError(t('Already running', '任务已在运行'));
        }
        final current = _workMap(live['resume']);
        if (live['lastEvent'] != leaf ||
            current['expectedActiveLeafId'] != leaf ||
            current['expectedApprovalMode'] != resume['expectedApprovalMode'] ||
            current['sendId'] != resume['sendId']) {
          throw StateError(t(
              'The conversation changed. Check the latest result first.',
              '对话有新内容，请先查看最新结果。'));
        }
        if (!mounted || !_foreground) return;
        final accepted = await _native.invokeMethod<bool>('mozeContinueRun', {
          ..._ids,
          'text': reply,
          'sendId': resume['sendId'],
          'expectedActiveLeafId': leaf,
          'expectedApprovalMode': resume['expectedApprovalMode'],
        });
        if (mounted && accepted != true) {
          throw StateError(t('Check the latest result.', '请查看最新结果。'));
        }
        if (mounted) _finish('chat');
      });
    }
  }

  Future<void> _policy() async {
    final before = _workMap(_detail?['policy']);
    final revision = _detail?['revision'];
    var mode = before['mode'] as String? ?? 'inherit';
    int calls = before['calls'] as int? ?? 4,
        rounds = before['rounds'] as int? ?? 2;
    final result = await showModalBottomSheet<bool>(
        sheetAnimationStyle: MozeMotion.sheetStyle(context),
        context: context,
        isScrollControlled: true,
        showDragHandle: true,
        builder: (ctx) => StatefulBuilder(
            builder: (ctx, update) => SafeArea(
                child: SingleChildScrollView(
                    padding: const EdgeInsets.fromLTRB(20, 0, 20, 24),
                    child: Column(
                        mainAxisSize: MainAxisSize.min,
                        crossAxisAlignment: CrossAxisAlignment.stretch,
                        children: [
                          Text(t('Review settings for this chat', '此对话的模型评审'),
                              style: Theme.of(context).textTheme.titleLarge),
                          const SizedBox(height: 12),
                          for (final (id, name) in [
                            ('inherit', t('Use global settings', '跟随全局设置')),
                            (
                              'solo',
                              t('Fast · no extra reviews', '快速 · 不额外评审')
                            ),
                            (
                              'review',
                              t('Review complex or stalled requests',
                                  '深度 · 高风险或卡住时评审')
                            ),
                            (
                              'team',
                              t('Collaborate on each request', '协作 · 每轮发起评审')
                            )
                          ])
                            ListTile(
                                contentPadding: EdgeInsets.zero,
                                title: Text(name),
                                trailing: Icon(id == mode
                                    ? Icons.radio_button_checked
                                    : Icons.radio_button_off),
                                onTap: () => update(() => mode = id)),
                          if (['team', 'review'].contains(mode)) ...[
                            Text(t('Review calls per turn · $calls',
                                '每轮最多 $calls 次评审调用')),
                            Slider(
                                min: 1,
                                max: 12,
                                divisions: 11,
                                value: calls.toDouble(),
                                onChanged: (v) =>
                                    update(() => calls = v.round())),
                            SegmentedButton<int>(
                                segments: [
                                  ButtonSegment(
                                      value: 1,
                                      label: Text(t('One round', '一轮'))),
                                  ButtonSegment(
                                      value: 2,
                                      label:
                                          Text(t('Up to two rounds', '最多两轮')))
                                ],
                                selected: {
                                  rounds
                                },
                                onSelectionChanged: (v) =>
                                    update(() => rounds = v.first)),
                            const SizedBox(height: 10),
                            Text(t(
                                'Sends your request and relevant evidence to the configured reviewers. They can share a model. Extra charges may apply. The cap covers automatic review calls only.',
                                '会向已配置的评审模型发送本轮请求和相关依据，多个角色可能共用同一模型，可能产生额外费用。上限只约束自动评审，不含主模型和手动调用。')),
                          ],
                          const SizedBox(height: 10),
                          Text(t(
                              'For local-only work, choose the local model and disable delegation in Local model.',
                              '仅本机运行需另选本地模型并关闭委派。本地直接回答不触发评审。')),
                          const SizedBox(height: 16),
                          FilledButton(
                              onPressed: () => Navigator.pop(ctx, true),
                              child: Text(
                                  t('Apply to future requests', '保存，下轮生效'))),
                        ])))));
    if (result == true && mounted) {
      await _action(() async {
        await _workRequest('policy', {
          ..._ids,
          'mode': mode,
          'calls': calls,
          'rounds': rounds,
          'revision': revision
        });
      });
    }
  }

  Widget _runPanel(BuildContext context) => TaskRunPanel(
        runs: _allRuns,
        selectedRunId: _selectedRunId,
        runScope: _runScope,
        anchorRunId: _runAnchorId,
        onSelectScope: (scope, run) {
          final id = run?['id'];
          setState(() {
            _runScope = scope;
            if (id is String && id.isNotEmpty) _selectedRunId = id;
          });
        },
        targetId: _runTargetId,
        locating: _locatingRun,
        locateError: _runLocateError,
        targetMissing: _runTargetMissing,
        missingReason: _runMissingReason ?? _runTargetIssue,
        legacyNotice: _legacyNotice,
        onStopLocate: _locatingRun ? _stopLocateTargetRun : null,
        onRetryLocate: () => unawaited(_locateTargetRun()),
        busy: _retryBusy || _saving,
        onSelectRun: (run) {
          final id = run['id'];
          if (id is String && id.isNotEmpty) {
            setState(() {
              _selectedRunId = id;
              _runAnchorId = id;
              _runScope = MozeRunHistoryScope.all;
            });
          }
        },
        onAction: _openFailureRoute,
        onOpenFiles: widget.files,
        onViewSource: _viewArtifactSource,
        onReloadResult: _reloadRunResult,
        onRetryStep: (run) => _retryRun(run, 'step'),
        onRetryTask: (run) => _retryRun(run, 'task'),
        onCopyDiagnostics: _copyRunDiagnostics,
      );

  @override
  Widget build(BuildContext context) {
    final data = _detail ?? widget.row;
    final status = data['status'];
    final busy = _workActive(data);
    final history = [..._olderEvents, ..._maps(data['events'])];
    final turn = _workMap(data['noticeTurn']);
    final usage = _workMap(data['usage']);
    final policy = _workMap(data['policy']);
    final mode = switch (policy['mode']) {
      'team' => t('Collaborate', '协作'),
      'solo' => t('Fast', '快速'),
      'review' => t('Review', '深度'),
      _ => t('Global', '跟随全局'),
    };
    final canAct = _detail != null && _error == null && !_saving;
    final scheme = Theme.of(context).colorScheme;
    final qaLabel = status == 'done'
        ? t('View result', '查看成果')
        : status == 'waiting'
            ? t('Review in chat', '去原对话确认')
            : t('Open chat', '打开对话');
    final canContinue = status != 'done' &&
        data['resume'] is Map &&
        const {'local', 'host'}
            .contains(_workMap(data['handoffSource'])['origin']) &&
        _workMap(data['draftHandoff'])['unknown'] != true;
    final Widget? secondary = busy && data['turnId'] is String
        ? TextButton(
            style: TextButton.styleFrom(foregroundColor: scheme.error),
            onPressed: canAct ? _stop : null,
            child: Text(t('Stop', '停止')))
        : !busy && canContinue
            ? TextButton(
                onPressed: canAct ? _continue : null,
                child: Text(t('Continue', '继续执行')))
            : null;
    final desktop = Theme.of(context).platform == TargetPlatform.macOS;
    final heading = <Widget>[
      if (_saving || _detail == null && _error == null)
        const LinearProgressIndicator(),
      if (_error != null && _runTargetIssue != null)
        Padding(
          padding: const EdgeInsets.only(top: 4),
          child: Text(
            mozeTaskOpenIssueText(
              MozeTaskOpenIssue.values.firstWhere(
                (issue) => issue.name == _runTargetIssue,
                orElse: () => MozeTaskOpenIssue.offline,
              ),
              zh: Localizations.localeOf(context).languageCode == 'zh',
            ),
            key: const ValueKey('task-open-issue'),
            style: Theme.of(context)
                .textTheme
                .bodySmall
                ?.copyWith(color: Theme.of(context).colorScheme.error),
          ),
        ),
      if (_error != null) _TaskProblem(message: _error!, retry: _load),
      if (_error != null &&
          (WorkspaceScope.pinnedScope ?? '').startsWith('mac:'))
        Align(
          alignment: AlignmentDirectional.centerStart,
          child: TextButton.icon(
            key: const ValueKey('task-check-connection'),
            onPressed: () {
              final scope = WorkspaceScope.pinnedScope ?? '';
              final deviceId =
                  scope.startsWith('mac:') ? scope.substring(4) : '';
              final pinnedThread = _ids['threadId'];
              unawaited(runMozeConnectionCheck(
                context,
                deviceId: deviceId,
                isStillCurrent: () =>
                    mounted &&
                    (WorkspaceScope.pinnedScope ?? '') == scope &&
                    _ids['threadId'] == pinnedThread,
                onRecovered: () => _load(),
              ));
            },
            icon: const AppIcon(Icons.network_check, size: 18),
            label: Text(t('Check connection', '检查连接')),
          ),
        ),
      Text(_localizeThreadTitle(context, data['title']),
          style: AppTextStyle.title2.of(context, emphasized: true)),
      const SizedBox(height: 8),
      MozeStatusLabel(
        _stateName(context, status),
        tone: switch (status) {
          'waiting' || 'parked' => MozeTone.attention,
          'running' => MozeTone.active,
          'failed' || 'interrupted' => MozeTone.error,
          _ => MozeTone.neutral,
        },
        icon: switch (status) {
          'waiting' || 'parked' => Icons.schedule_outlined,
          'running' => Icons.play_circle_outline,
          'failed' || 'interrupted' => Icons.error_outline,
          'stopped' => Icons.stop_circle_outlined,
          'done' => Icons.check_circle_outline,
          _ => Icons.chat_bubble_outline,
        },
        detail: widget.row['botName'] as String?,
      ),
      const SizedBox(height: 12),
      if (_detail != null) ..._draftPanel(data, canAct && !busy),
      if ((data['model'] is String &&
              (data['model'] as String).trim().isNotEmpty) ||
          (data['instance'] is String &&
              (data['instance'] as String).trim().isNotEmpty))
        Wrap(spacing: 12, runSpacing: 4, children: [
          if (data['model'] is String &&
              (data['model'] as String).trim().isNotEmpty)
            Text('${t('Model: ', '模型：')}${data['model']}',
                style: MozeStyle.metadata(context)),
          if (data['instance'] is String &&
              (data['instance'] as String).trim().isNotEmpty)
            Text('${t('Runtime: ', '环境：')}${data['instance']}',
                style: MozeStyle.metadata(context)),
        ]),
      if (data['step'] != null)
        Text('${data['step']}',
            style: AppTextStyle.subheadline
                .of(context, emphasized: true)
                .copyWith(color: scheme.primary)),
    ];
    final entries = <Widget>[
      MozeV070DelegationIsland(
        workspaceScope: WorkspaceScope.pinnedScope ?? 'local',
        margin: const EdgeInsets.only(bottom: 10),
        onOpenPage: () => unawaited(
          Navigator.of(context).push<void>(
            MozePageRoute(
              builder: (_) => MozeV070DelegationPage(
                workspaceScope: WorkspaceScope.pinnedScope ?? 'local',
              ),
            ),
          ),
        ),
      ),
      if (_detail != null && data['runs'] is List) _runPanel(context),
      if (_detail != null && widget.row['fromNotice'] == true)
        Padding(
            padding: const EdgeInsets.only(bottom: 14),
            child:
                Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
              if (turn['id'] != null &&
                  turn['id'] == widget.row['noticeId']) ...[
                Text(
                    turn['success'] == true
                        ? t('Notified turn · Finished', '通知对应轮次 · 已结束')
                        : t('Notified turn · Failed', '通知对应轮次 · 失败'),
                    key: const ValueKey('notice-exact-turn'),
                    style: Theme.of(context).textTheme.titleMedium),
                MozeSelectableText('${turn['text'] ?? ''}'),
              ] else
                Text(t('Original turn unavailable.', '原轮次暂不可用。')),
              Text(t('Current task status: ', '任务当前状态：') +
                  _stateName(context, status)),
            ])),
      TaskOutputs(
          detail: data,
          assistant: '${widget.row['botName'] ?? ''}',
          time: (ms) => _workTime(context, ms),
          reload: () => _workRequest('detail', _ids),
          loadHandoffTargets: defaultTargetPlatform == TargetPlatform.android
              ? () async {
                  final rows = await _native
                      .invokeListMethod<Object?>('getComputerConnections');
                  if (rows == null) return const [];
                  return rows
                      .whereType<Map>()
                      .map((row) => Map<String, Object?>.from(row))
                      .toList(growable: false);
                }
              : null,
          onTransferArtifact: defaultTargetPlatform == TargetPlatform.android
              ? (request) async {
                  final sourceTask =
                      '${data['title'] ?? widget.row['title'] ?? ''}'.trim();
                  final sourceDevice =
                      (WorkspaceScope.pinnedScope ?? 'local').startsWith('mac:')
                          ? 'Mac'
                          : t('This device', '本机');
                  await pickDesktopFiles(
                    context,
                    request.targetId,
                    request.targetLabel,
                    artifactRef: request.artifactRef,
                    sourceTask: sourceTask.isEmpty ? null : sourceTask,
                    sourceDevice: sourceDevice,
                  );
                }
              : null),
      const SizedBox(height: 12),
      MozeSectionHeader(t('Activity · latest first', '执行记录 · 最新在前')),
      if (_olderEarlier || _olderEvents.isNotEmpty)
        Text(_olderEvents.isEmpty
            ? t('Last 100 messages. Open the chat for more.',
                '仅展示最近 100 条消息，完整记录请打开原对话。')
            : _olderEarlier
                ? t('Older messages loaded. More remain in the original chat.',
                    '已加载更早消息，更多记录仍在原对话中。')
                : t('Older messages loaded.', '已加载更早消息。')),
      if (_olderEarlier && !_locatingRun)
        Align(
          alignment: AlignmentDirectional.centerStart,
          child: OutlinedButton.icon(
            key: const ValueKey('load-older-activity'),
            onPressed:
                _olderLoading ? null : () => unawaited(_loadOlderEvents()),
            icon: _olderLoading
                ? const SizedBox.square(
                    dimension: 16,
                    child: CircularProgressIndicator(strokeWidth: 2))
                : const Icon(Icons.expand_more, size: 18),
            label: Text(_olderLoading
                ? t('Loading earlier records…', '正在加载更早记录…')
                : t('Load earlier activity', '继续加载更早记录')),
          ),
        ),
      if (_olderLoadError != null)
        Padding(
          padding: const EdgeInsets.only(bottom: 6),
          child: Row(children: [
            Expanded(
              child: Text(_olderLoadError!,
                  style: TextStyle(color: Theme.of(context).colorScheme.error)),
            ),
            TextButton(
              key: const ValueKey('retry-older-activity'),
              onPressed:
                  _olderLoading ? null : () => unawaited(_loadOlderEvents()),
              child: Text(t('Retry', '重试')),
            ),
          ]),
        ),
      for (final (index, row) in history.reversed.indexed)
        _activityRow(
          context,
          row,
          isCurrent: index == 0 && (busy || status == 'waiting'),
        ),
    ];
    final tools = <Widget>[
      const SizedBox(height: 12),
      MozeSectionHeader(t('Task tools', '任务工具')),
      ListTile(
          contentPadding: EdgeInsets.zero,
          leading: const AppIcon(Icons.file_download_outlined),
          title: Text(t('Export latest result', '导出最新结果')),
          enabled: canAct &&
              !busy &&
              history.any((e) =>
                  const {'bot', 'assistant'}.contains(e['role']) &&
                  e['kind'] == 'text' &&
                  e['tool'] == null &&
                  e['card'] == null &&
                  e['text'] is String &&
                  (e['text'] as String).trim().isNotEmpty),
          onTap: () {
            final zh = Localizations.localeOf(context).languageCode == 'zh';
            final source = _workMap(data['handoffSource']);
            bool same() {
              final live = _workMap(_detail?['handoffSource']);
              return mounted &&
                  !_leaving &&
                  _foreground &&
                  _error == null &&
                  _detail?['botId'] == data['botId'] &&
                  _detail?['threadId'] == data['threadId'] &&
                  _detail?['lastEvent'] == data['lastEvent'] &&
                  const ['workspaceId', 'targetId', 'origin']
                      .every((k) => live[k] == source[k]);
            }

            unawaited(showMozeDocumentExport(context,
                title: '${data['title'] ?? ''}', current: same, task: () async {
              final fresh = await _snapshot();
              if (!same() ||
                  fresh['lastEvent'] != data['lastEvent'] ||
                  _workMap(fresh['handoffSource'])['targetId'] !=
                      source['targetId'] ||
                  _workActive(fresh)) {
                throw const FormatException('task_changed');
              }
              return mozeTaskResult(fresh,
                  chinese: zh,
                  fetchFull: (request) => _workRequest('noteSource', request));
            }));
          }),
      if (usage.isNotEmpty)
        ListTile(
            contentPadding: EdgeInsets.zero,
            leading: const Icon(Icons.data_usage),
            title: Text(
                '${usage['input'] ?? 0} ↓   ${usage['output'] ?? 0} ↑   tokens'),
            subtitle: Text(usage['costUsd'] is num
                ? 'USD ${(usage['costUsd'] as num).toStringAsFixed(4)}'
                : t('Cost unavailable', '未返回费用')),
            onTap: () => _finish('usage')),
      if (_detail != null) _costBreakdownCard(data),
      ListTile(
          contentPadding: EdgeInsets.zero,
          leading: const Icon(Icons.hub_outlined),
          title: Text(t('Model review', '模型评审')),
          subtitle: Text([
            mode,
            if (['team', 'review'].contains(policy['mode']))
              t("Up to ${policy['calls']} extra calls",
                  "最多 ${policy['calls']} 次额外调用")
          ].join(' · ')),
          trailing: const Icon(Icons.chevron_right),
          onTap: canAct && !busy ? _policy : null),
      if (data['canWatch'] == true && data['pairedWatchBinding'] is String)
        SwitchListTile(
            contentPadding: EdgeInsets.zero,
            value: data['watched'] == true,
            title: Text(t('Follow on this device', '在这台设备上关注')),
            subtitle: Text(t(
                'Check Task updates after reconnecting. Turning this off clears this device’s updates for this task.',
                '重连后在「任务更新」查看结果。关闭后清除此设备上该任务的通知。')),
            onChanged: !canAct
                ? null
                : (v) => _action(() async {
                      final result = await _workRequest('pairedWatch', {
                        ..._ids,
                        'enabled': v,
                        'binding': data['pairedWatchBinding'],
                      });
                      if (result['watched'] != v) {
                        throw StateError(
                            t('Refresh to check this watch.', '请刷新查看关注状态。'));
                      }
                    }))
      else if (data['canWatch'] == true &&
          _workMap(data['handoffSource'])['origin'] != 'companion')
        SwitchListTile(
            contentPadding: EdgeInsets.zero,
            value: data['watched'] == true,
            title: Text(t('Notify when turns finish', '每轮结束时通知我')),
            subtitle: Text(t(
                'Uses Android notification permissions.', '需要系统允许 Moze 发送通知。')),
            onChanged: !canAct
                ? null
                : (v) => _action(() async {
                      await _workRequest('watch', {
                        ..._ids,
                        'enabled': v,
                        'revision': data['revision']
                      });
                    })),
      Wrap(spacing: 8, runSpacing: 8, children: [
        ActionChip(
            avatar: const Icon(Icons.folder_outlined, size: 18),
            label: Text(t('Files', '任务文件')),
            onPressed: widget.files),
        ActionChip(
            avatar: const Icon(Icons.memory, size: 18),
            label: Text(t('Local model', '本地模型')),
            onPressed: () => _finish('local')),
      ]),
    ];
    return KeyedSubtree(
        key: ValueKey('task-detail-loaded-${_detail != null}'),
        child: Scaffold(
            appBar: AppBar(
                automaticallyImplyLeading: widget.closePane == null,
                leading: widget.closePane == null
                    ? null
                    : IconButton(
                        tooltip: t('Close details', '关闭详情'),
                        icon: const Icon(Icons.close),
                        onPressed: () => _finish(),
                      ),
                title: Text(t('Task details', '任务详情'),
                    maxLines: 1, overflow: TextOverflow.ellipsis),
                actions: [
                  IconButton(
                      tooltip: t('Refresh task', '刷新任务'),
                      onPressed: _load,
                      icon: const Icon(Icons.refresh)),
                  IconButton(
                      tooltip: t('Move to project', '移至项目'),
                      onPressed: !canAct || busy ? null : () => _finish('move'),
                      icon: const Icon(Icons.drive_file_move_outline)),
                ]),
            bottomNavigationBar: desktop
                ? WorkbenchDesktopFooter(
                    label: qaLabel,
                    onPressed: _finishChat,
                    secondary: secondary)
                : DecoratedBox(
                    decoration: BoxDecoration(
                      color: SurfaceLevel.page.colorOf(scheme),
                      border: Border(
                          top: BorderSide(
                              color: scheme.onSurface.withValues(alpha: .11),
                              width: 0)),
                    ),
                    child: SafeArea(
                        top: false,
                        minimum: const EdgeInsets.fromLTRB(12, 5, 12, 8),
                        child: MozeActionRow(
                          alignment: WrapAlignment.end,
                          children: [
                            if (secondary != null) secondary,
                            FilledButton(
                              style: FilledButton.styleFrom(
                                minimumSize: const Size(48, 48),
                                padding: const EdgeInsets.symmetric(
                                    horizontal: 18, vertical: 10),
                              ),
                              onPressed: _finishChat,
                              child: Text(qaLabel),
                            ),
                          ],
                        ))),
            body: RefreshIndicator(
                onRefresh: _load,
                child: desktop
                    ? WorkbenchDesktopBody(
                        header: heading, content: entries, tools: tools)
                    : ListView(
                        key: const PageStorageKey('task-detail-content'),
                        physics: const AlwaysScrollableScrollPhysics(),
                        padding: const EdgeInsets.fromLTRB(16, 8, 16, 20),
                        children: [...heading, ...entries, ...tools],
                      ))));
  }

  Widget _activityRow(
    BuildContext context,
    _WorkRow row, {
    bool isCurrent = false,
  }) {
    final colors = Theme.of(context).colorScheme;
    final at = row['at'];
    final time = at is num && at > 0 ? _workTime(context, at) : '';
    final author = [
      row['tool'] ??
          (row['role'] == 'user' ? t('You', '你') : widget.row['botName']),
      if (row['clipped'] == true) t('Excerpt', '摘录'),
    ].whereType<String>().join(' · ');
    final message = [
      '${row['text'] ?? ''}',
      for (final r in _maps(row['reviews']))
        "${r['ok'] == true ? '✓' : '×'} ${r['role']} · ${r['model']}",
    ].where((text) => text.isNotEmpty).join('\n');
    final meta = [
      author,
      if (time.isNotEmpty) time,
      if (isCurrent) t('Current step', '当前步骤'),
    ].join(' · ');
    final icon = AppIcon(
      row['tool'] != null
          ? Icons.build_outlined
          : row['role'] == 'user'
              ? Icons.person_outline
              : Icons.auto_awesome_outlined,
      color: row['ok'] == false || row['outcome'] == false
          ? colors.error
          : isCurrent
              ? colors.primary
              : colors.onSurfaceVariant,
      size: 20,
    );
    final note = row['kind'] == 'text' && '${row['text'] ?? ''}'.isNotEmpty
        ? IconButton(
            icon: const Icon(Icons.bookmark_add_outlined),
            tooltip: t('Save as note', '存为记忆'),
            onPressed: () => _noteFrom(row))
        : null;
    // Long or multi-line records keep the timeline calm by default and expand
    // in place. Short rows stay single-line for fast history scanning.
    if (message.trim().length > 120 ||
        message.contains('\n') ||
        _maps(row['reviews']).isNotEmpty) {
      final firstLine = message.split('\n').first.trim();
      return Padding(
        padding: const EdgeInsets.symmetric(vertical: 3),
        child: Card(
          elevation: 0,
          margin: EdgeInsets.zero,
          color: isCurrent
              ? colors.primaryContainer.withValues(alpha: 0.35)
              : SurfaceLevel.card.colorOf(colors),
          child: ExpansionTile(
            key: ValueKey(
              'task-activity-${at ?? ''}-${row['tool'] ?? row['role'] ?? ''}',
            ),
            dense: true,
            leading: icon,
            title: Text(meta, maxLines: 2, overflow: TextOverflow.ellipsis),
            subtitle: Text(
              firstLine,
              maxLines: 2,
              overflow: TextOverflow.ellipsis,
              style: MozeStyle.metadata(context),
            ),
            childrenPadding: const EdgeInsets.fromLTRB(16, 0, 12, 12),
            children: [
              Align(
                alignment: AlignmentDirectional.centerStart,
                child: MozeSelectableText(message),
              ),
              if (note != null)
                Align(alignment: AlignmentDirectional.centerEnd, child: note),
            ],
          ),
        ),
      );
    }
    if (MediaQuery.textScalerOf(context).scale(14) > 19) {
      return Padding(
        padding: const EdgeInsets.symmetric(vertical: 6),
        child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
            Expanded(
                child: Wrap(spacing: 8, runSpacing: 2, children: [
              Text(meta, style: Theme.of(context).textTheme.titleSmall),
            ])),
            if (note != null) note,
          ]),
          if (message.isNotEmpty)
            Text(message, style: Theme.of(context).textTheme.bodyMedium),
        ]),
      );
    }
    return ListTile(
      contentPadding: EdgeInsets.zero,
      titleTextStyle: MozeStyle.metadata(context),
      subtitleTextStyle: AppTextStyle.subheadline
          .of(context)
          .copyWith(color: colors.onSurface),
      leading: icon,
      title: Text(meta, maxLines: 2, overflow: TextOverflow.ellipsis),
      subtitle: Text(message, maxLines: 5, overflow: TextOverflow.ellipsis),
      trailing: note,
    );
  }
}

class _NotesPage extends StatefulWidget {
  const _NotesPage(
      {required this.bot,
      required this.project,
      required this.threads,
      this.source,
      this.seed});
  final _WorkRow bot;
  final _WorkRow? project;
  final List<_WorkRow> threads;
  final String? source, seed;
  @override
  State<_NotesPage> createState() => _NotesPageState();
}

class _NotesPageState extends State<_NotesPage> {
  _WorkRow? _data;
  String? _error;
  String _query = '';
  bool _saving = false, _seeded = false;
  String t(String en, String zh) => _text(context, en, zh);
  _WorkRow get _ids => {
        'botId': widget.bot['id'],
        if (widget.project != null) 'projectId': widget.project!['id']
      };
  Map<String, String> get _kinds => {
        'goal': t('Goal', '目标'),
        'rule': t('Preference', '偏好'),
        'fact': t('Background', '背景'),
        'correction': t('Correction', '纠错'),
        'temporary': t('Temporary', '临时')
      };
  @override
  void initState() {
    super.initState();
    unawaited(_load());
  }

  Future<void> _load() async {
    try {
      final next = await _workRequest('notes', _ids);
      if (!mounted) return;
      setState(() {
        _data = next;
        _error = null;
      });
      if (!_seeded && widget.seed != null) {
        _seeded = true;
        WidgetsBinding.instance.addPostFrameCallback((_) {
          if (mounted) unawaited(_edit(seed: widget.seed));
        });
      }
    } catch (e) {
      if (mounted) setState(() => _error = _workError(e));
    }
  }

  Future<void> _edit({_WorkRow? row, String? seed}) async {
    var kind = row?['kind'] as String? ?? 'fact';
    var text = row?['text'] as String? ?? seed ?? '';
    var expires = (row?['expires'] as num?)?.toInt() ?? 0;
    bool locked = row?['locked'] == true;
    bool saving = false;
    String? failure;
    final revision = _data?['revision'];
    final changed = await showDialog<bool>(
        context: context,
        barrierDismissible: false,
        builder: (ctx) => StatefulBuilder(builder: (ctx, update) {
              final frozen = row?['locked'] == true;
              return PopScope(
                  canPop: !saving,
                  child: AlertDialog(
                      title: Text(frozen
                          ? t('Locked note', '已锁定的记忆')
                          : t('Saved context', '保存记忆')),
                      content: SingleChildScrollView(
                          child: Column(
                              mainAxisSize: MainAxisSize.min,
                              crossAxisAlignment: CrossAxisAlignment.stretch,
                              children: [
                            Text(
                                '${widget.bot['name']} · ${widget.project?['name'] ?? t("All chats", "所有对话")}',
                                style: Theme.of(ctx).textTheme.labelMedium),
                            const SizedBox(height: 8),
                            DropdownButtonFormField<String>(
                                initialValue: kind,
                                isExpanded: true,
                                items: [
                                  for (final e in _kinds.entries)
                                    DropdownMenuItem(
                                        value: e.key, child: Text(e.value))
                                ],
                                onChanged: saving || frozen
                                    ? null
                                    : (v) => update(() {
                                          kind = v!;
                                          if (kind == 'temporary' &&
                                              expires == 0) {
                                            expires = DateTime.now()
                                                .add(const Duration(days: 7))
                                                .millisecondsSinceEpoch;
                                          }
                                        })),
                            const SizedBox(height: 12),
                            if (seed != null)
                              Text(t(
                                  'Source excerpt · keep the passage to save. Limit: 1,400.',
                                  '原文摘录 · 留下要保存的片段，最多 1,400 字。')),
                            TextFormField(
                                initialValue: text,
                                minLines: 3,
                                maxLines: 7,
                                maxLength: 1400,
                                maxLengthEnforcement: MaxLengthEnforcement.none,
                                readOnly: saving || frozen,
                                onChanged: (v) => text = v,
                                decoration: InputDecoration(
                                    border: const OutlineInputBorder(),
                                    hintText: t(
                                        'Do not enter secrets', '请勿保存密码或密钥'))),
                            ListTile(
                                contentPadding: EdgeInsets.zero,
                                leading: const Icon(Icons.event_outlined),
                                title: Text(expires == 0
                                    ? t('No expiry', '长期保留')
                                    : MaterialLocalizations.of(ctx)
                                        .formatMediumDate(
                                            DateTime.fromMillisecondsSinceEpoch(
                                                expires - 1))),
                                trailing: expires > 0 && !frozen
                                    ? IconButton(
                                        onPressed: saving
                                            ? null
                                            : () => update(() => expires = 0),
                                        icon: const Icon(Icons.close))
                                    : null,
                                onTap: saving || frozen
                                    ? null
                                    : () async {
                                        final date = await showDatePicker(
                                            context: ctx,
                                            firstDate: DateTime.now(),
                                            lastDate: DateTime.now().add(
                                                const Duration(days: 3650)));
                                        if (date != null && ctx.mounted) {
                                          update(() => expires = DateTime(
                                                  date.year,
                                                  date.month,
                                                  date.day + 1)
                                              .millisecondsSinceEpoch);
                                        }
                                      }),
                            SwitchListTile(
                                contentPadding: EdgeInsets.zero,
                                value: locked,
                                onChanged: saving
                                    ? null
                                    : (v) => update(() => locked = v),
                                title: Text(t('Lock note', '锁定记忆'))),
                            Text(
                                t('Included in future direct requests to the selected model. Only save what you want it to see.',
                                    '内容会随今后的直接提问发给所选模型。只保存愿意提供给模型的信息。'),
                                style: Theme.of(ctx).textTheme.bodySmall),
                            if (failure != null)
                              Text(failure!,
                                  style: TextStyle(
                                      color: Theme.of(ctx).colorScheme.error)),
                          ])),
                      actions: [
                        TextButton(
                            onPressed:
                                saving ? null : () => Navigator.pop(ctx, false),
                            child: Text(t('Cancel', '取消'))),
                        FilledButton(
                            onPressed: saving || frozen && locked
                                ? null
                                : () async {
                                    if (text.trim().length > 1400) {
                                      update(() => failure = t(
                                          'Shorten the excerpt to 1,400 before saving.',
                                          '选段超长，请裁到 1,400 字内再保存。'));
                                      return;
                                    }
                                    if (text.trim().isEmpty ||
                                        kind == 'temporary' && expires == 0) {
                                      update(() => failure = t(
                                          'Enter a note and set an expiry for temporary notes.',
                                          '请填写内容，临时记忆需设置到期日。'));
                                      return;
                                    }
                                    update(() => saving = true);
                                    try {
                                      await _workRequest('saveNote', {
                                        ..._ids,
                                        'revision': revision,
                                        'kind': kind,
                                        'locked': locked,
                                        'text': text.trim(),
                                        'expires': expires,
                                        if (row != null) 'id': row['id'],
                                        if (seed != null &&
                                            widget.source != null)
                                          'source': widget.source
                                      });
                                      if (ctx.mounted) Navigator.pop(ctx, true);
                                    } catch (e) {
                                      if (ctx.mounted) {
                                        update(() {
                                          failure = _workError(e);
                                          saving = false;
                                        });
                                      }
                                    }
                                  },
                            child: Text(
                                frozen ? t('Unlock', '解锁') : t('Save', '保存'))),
                      ]));
            }));
    if (mounted && (changed == true || failure != null)) await _load();
  }

  Future<void> _remove(_WorkRow row) async {
    if (_saving) return;
    final yes = await showDialog<bool>(
        context: context,
        builder: (ctx) => AlertDialog(
                title: Text(t('Delete note?', '删除这条记忆？')),
                content: Text('${row['text']}',
                    maxLines: 4, overflow: TextOverflow.ellipsis),
                actions: [
                  TextButton(
                      onPressed: () => Navigator.pop(ctx, false),
                      child: Text(t('Cancel', '取消'))),
                  FilledButton(
                      onPressed: () => Navigator.pop(ctx, true),
                      child: Text(t('Delete', '删除')))
                ]));
    if (!mounted || yes != true) return;
    setState(() => _saving = true);
    try {
      await _workRequest('removeNote',
          {..._ids, 'revision': _data?['revision'], 'id': row['id']});
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context)
            .showSnackBar(SnackBar(content: Text(_workError(e))));
      }
    }
    if (mounted) {
      setState(() => _saving = false);
      await _load();
    }
  }

  @override
  Widget build(BuildContext context) {
    final notes = _maps(_data?['notes'])
        .where((row) => '${row['text']}'.toLowerCase().contains(_query))
        .toList();
    return Scaffold(
        appBar: AppBar(
            title: Text(widget.project == null
                ? t('Assistant notes', '助手记忆')
                : t('Project notes', '项目记忆')),
            actions: [
              IconButton(onPressed: _load, icon: const Icon(Icons.refresh))
            ]),
        floatingActionButton: FloatingActionButton.extended(
            onPressed: _data == null || _saving ? null : () => _edit(),
            label: Text(t('Add note', '新增记忆')),
            icon: const Icon(Icons.add)),
        body: ListView(
            padding: const EdgeInsets.fromLTRB(18, 12, 18, 112),
            children: [
              Text(
                  '${widget.bot['name']} · ${widget.project?['name'] ?? t("All chats", "所有对话")}',
                  style: Theme.of(context).textTheme.titleLarge),
              const SizedBox(height: 6),
              Text(widget.project == null
                  ? t('These notes apply across this assistant’s projects.',
                      '这些记忆适用于此助手下的所有项目。')
                  : t('Only used in this project.', '只在该项目中使用。')),
              const SizedBox(height: 10),
              MozeV070IslandSurface(
                tone: MozeV070IslandTone.subtle,
                padding: EdgeInsets.zero,
                child: Column(
                  children: [
                    ListTile(
                      key: const ValueKey('v070-notes-preferences'),
                      leading: const Icon(Icons.tune_rounded, size: 20),
                      title:
                          Text(t('Personal preferences', '个人偏好（影响安排、设备与文件）')),
                      subtitle: Text(t(
                        'Explicit rules and suggestions with source, scope and expiry. Stored separately from assistant notes.',
                        '明确设置与待确认建议，保留来源、范围和到期；与助手/项目记忆分开保存。',
                      )),
                      trailing: const Icon(Icons.chevron_right_rounded),
                      onTap: () => unawaited(Navigator.of(context).push<void>(
                        MozePageRoute(
                          builder: (_) => MozeV070PreferenceRoutePage(
                            workspaceScope:
                                WorkspaceScope.pinnedScope ?? 'local',
                          ),
                        ),
                      )),
                    ),
                    Divider(
                      height: 1,
                      indent: 52,
                      color: Theme.of(context)
                          .colorScheme
                          .outlineVariant
                          .withValues(alpha: 0.45),
                    ),
                    ListTile(
                      key: const ValueKey('v070-notes-assistant'),
                      leading:
                          const Icon(Icons.auto_awesome_outlined, size: 20),
                      title: Text(
                          t('Proactive assistant & watch rules', '主动助手与监控规则')),
                      subtitle: Text(t(
                        'Today changes, reminder categories, quiet hours and event/folder watchers.',
                        '今日变化、提醒分类、安静时段，以及任务事件或共享目录监控规则。',
                      )),
                      trailing: const Icon(Icons.chevron_right_rounded),
                      onTap: () => unawaited(Navigator.of(context).push<void>(
                        MozePageRoute(
                          builder: (_) => MozeV070AssistantPage(
                            workspaceScope:
                                WorkspaceScope.pinnedScope ?? 'local',
                          ),
                        ),
                      )),
                    ),
                  ],
                ),
              ),
              const SizedBox(height: 16),
              TextField(
                  decoration: InputDecoration(
                      prefixIcon:
                          const AppIcon(Icons.search, size: MozeStyle.iconSize),
                      hintText: t('Search saved notes', '搜索手动保存的记忆'),
                      filled: true,
                      fillColor: context.raisedSurfaceLevel
                          .colorOf(Theme.of(context).colorScheme),
                      border: AppShape.input),
                  onChanged: (v) => setState(() => _query = v.toLowerCase())),
              if (_error != null)
                Text(_error!)
              else if (_data == null)
                const LinearProgressIndicator()
              else if (notes.isEmpty)
                Padding(
                    padding: const EdgeInsets.all(32),
                    child: Text(t('No matching notes', '暂无匹配的记忆'),
                        textAlign: TextAlign.center)),
              for (final row in notes) _tile(row),
            ]));
  }

  Widget _tile(_WorkRow row) {
    final source =
        widget.threads.where((v) => v['threadId'] == row['source']).firstOrNull;
    final until = row['expires'] as int? ?? 0;
    final expired = until > 0 && until <= DateTime.now().millisecondsSinceEpoch;
    return ListTile(
        contentPadding: EdgeInsets.zero,
        titleTextStyle: AppTextStyle.callout.of(context),
        subtitleTextStyle: MozeStyle.metadata(context),
        title: Text('${row['text']}',
            maxLines: 4, overflow: TextOverflow.ellipsis),
        subtitle: Text([
          _kinds[row['kind']],
          _workTime(context, row['updated']),
          if (row['source'] != null)
            source?['title'] ?? t('Original chat', '来源对话'),
          if (until > 0)
            expired
                ? t('Expired', '已过期')
                : t('Until ${_workTime(context, until - 1)}',
                    '有效至 ${_workTime(context, until - 1)}')
        ].join(' · ')),
        onTap: () => _edit(row: row),
        trailing: row['locked'] == true
            ? const Icon(Icons.lock_outline)
            : IconButton(
                tooltip: t('Delete', '删除'),
                icon: const Icon(Icons.delete_outline),
                onPressed: () => _remove(row)));
  }
}
