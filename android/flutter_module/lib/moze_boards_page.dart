import 'package:fl_clash/ui/shape.dart';
import 'package:fl_clash/ui/surface.dart';
import 'widgets/moze_product_components.dart';
import 'widgets/moze_product_motion.dart';
import 'app_icon.dart';
import 'package:fl_clash/ui/color.dart';
import 'widgets/workbench_compact_header.dart';
import 'widgets/moze_primitives.dart';
import 'widgets/plan_quota_panel.dart';
import 'dart:async';
import 'dart:math';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';
import 'moze_layout.dart';
import 'predictive_back.dart';
import 'moze_selectable_text.dart';
import 'app/moze_error_boundary.dart';

typedef BoardData = Map<String, Object?>;

const _board = MethodChannel('com.openmausbot.android/moze-board');
const _frontend = MethodChannel('com.openmausbot.android/frontend');

/// Bumped when a board is deleted, so a Home pin or another mounted view of the
/// board can drop the reference without waiting for its next full load.
final ValueNotifier<int> mozeBoardsRevision = ValueNotifier<int>(0);

/// Whether a failure is the local service not being reachable yet, as opposed
/// to a refusal the person has to act on.
bool _isConnectionText(String text) => RegExp(
      r'failed to connect|connection (refused|reset)|unexpected end of stream|socketexception|timed? ?out|econn',
      caseSensitive: false,
    ).hasMatch(text);

/// Stored instead of a sentence, so the message follows a language change that
/// lands after the failure.
const String _connectionErrorMark = '\u0000connection';

/// Turns the network failures a request can produce into something a person
/// can act on; server refusals keep their own wording.
String _boardErrorText(BuildContext context, Object error, String fallback) {
  final text = error is PlatformException ? (error.message ?? '').trim() : '';
  if (text.isEmpty) return fallback;
  if (!_isConnectionText(text)) return text;
  return _connectionErrorMark;
}

String _localizedError(BuildContext context, String value, String fallback) =>
    value == _connectionErrorMark
        ? _label(
            context,
            'The local service is not reachable right now. Try again in a moment.',
            '暂时连不上本地服务，请稍后重试。')
        : value.isEmpty
            ? fallback
            : value;

const _pageMargin = 16.0;
const _embeddedBottomInset = 96.0;
const _pageBottomInset = 24.0;

BoardData _map(Object? value) =>
    value is Map ? Map<String, Object?>.from(value) : <String, Object?>{};
List<BoardData> _rows(Object? value) =>
    value is List ? value.whereType<Map>().map(_map).toList() : [];
String _id(BoardData value) => value['id']?.toString() ?? '';
String _label(BuildContext context, String en, String zh) =>
    Localizations.localeOf(context).languageCode == 'zh' ? zh : en;

Future<BoardData> _call(String method, [BoardData args = const {}]) async =>
    _map(await _board.invokeMapMethod<String, Object?>(method, args));

// The board channel reports every failed request as PlatformException
// ('moze_board', serverMessage) without a status code, so a board that is gone
// is recognised by the server's "No such board." wording (or a status detail
// if a channel build supplies one).
bool _isNotFound(Object error) {
  if (error is! PlatformException) return false;
  final details = error.details;
  if (details is Map) {
    final status =
        details['status'] ?? details['statusCode'] ?? details['code'];
    if ('$status' == '404') return true;
  }
  final message = (error.message ?? '').toLowerCase();
  return message.contains('no such board') ||
      message.contains('not found') ||
      message.contains('does not exist') ||
      message.contains('不存在');
}

String _date(BuildContext context, DateTime value) {
  final local = value.toLocal();
  final format = MaterialLocalizations.of(context);
  return '${format.formatShortDate(local)} · ${format.formatTimeOfDay(TimeOfDay.fromDateTime(local))}';
}

class MozeBoardsPage extends StatefulWidget {
  const MozeBoardsPage({
    this.threadId,
    this.boardId,
    this.routineId,
    this.embedded = false,
    required this.renderMarkdown,
    required this.renderInteractive,
    this.onOpenThread,
    this.onSendPrompt,
    super.key,
  });

  final String? threadId;
  final String? boardId;
  final String? routineId;
  final bool embedded;
  final Widget Function(String text) renderMarkdown;
  final Widget Function(BoardData data) renderInteractive;
  final void Function(String? botId, String threadId)? onOpenThread;
  final Future<void> Function(String threadId, String prompt)? onSendPrompt;

  @override
  State<MozeBoardsPage> createState() => _MozeBoardsPageState();
}

class _MozeBoardsPageState extends State<MozeBoardsPage> {
  List<BoardData> _boards = [];
  BoardData? _selected;
  String? _error;
  bool _loading = true;
  bool _deleted = false;
  bool _deleting = false;
  int _session = 0;
  int _autoRetries = 0;
  Timer? _autoRetry;
  final Set<String> _refreshingBlocks = {};

  @override
  void initState() {
    super.initState();
    final id = widget.boardId;
    unawaited(id == null ? _loadList(openLatest: widget.embedded) : _open(id));
  }

  @override
  void didUpdateWidget(covariant MozeBoardsPage oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.threadId == widget.threadId &&
        oldWidget.boardId == widget.boardId &&
        oldWidget.routineId == widget.routineId &&
        oldWidget.embedded == widget.embedded) {
      return;
    }
    setState(() {
      _selected = null;
      _loading = true;
      _error = null;
      _deleted = false;
      _deleting = false;
    });
    final id = widget.boardId;
    unawaited(id == null ? _loadList(openLatest: widget.embedded) : _open(id));
  }

  @override
  void dispose() {
    _session++;
    _autoRetry?.cancel();
    super.dispose();
  }

  /// The boards tab can mount before the local server has finished starting;
  /// keep trying there rather than parking the person on a connection error.
  bool _retryWhenStarting(Object error, Future<Object?> Function() retry) {
    final message = error is PlatformException ? error.message ?? '' : '';
    if (!_isConnectionText(message) || _autoRetries >= 15) return false;
    _autoRetries++;
    _autoRetry?.cancel();
    setState(() => _loading = true);
    _autoRetry = Timer(Duration(milliseconds: 1200 + _autoRetries * 300), () {
      if (mounted) unawaited(retry());
    });
    return true;
  }

  void _fail(Object error) {
    if (!mounted) return;
    setState(() {
      _loading = false;
      _error = _boardErrorText(context, error,
          _label(context, 'Could not load the board.', '暂时无法加载画板。'));
    });
  }

  Future<void> _loadList({bool openLatest = false}) async {
    final session = ++_session;
    try {
      final data = await _call('list', {
        if (widget.threadId?.isNotEmpty == true) 'threadId': widget.threadId,
      });
      if (!mounted || session != _session) return;
      final boards = _rows(data['boards']);
      final routine = widget.routineId;
      setState(() {
        _boards = routine == null
            ? boards
            : boards
                .where((row) =>
                    (row['routineIds'] as List?)?.contains(routine) == true)
                .toList();
        _selected = null;
        _deleted = false;
        _loading = false;
        _error = null;
      });
      _autoRetries = 0;
      if (!openLatest) return;
      for (final board in [..._boards]) {
        final opened = await _open(_id(board), fromList: true);
        if (!mounted) return;
        if (opened || _error != null) return;
      }
      if (mounted) setState(() => _loading = false);
    } catch (error) {
      if (session != _session) return;
      if (_retryWhenStarting(
          error, () => _loadList(openLatest: widget.embedded))) {
        return;
      }
      _fail(error);
    }
  }

  Future<bool> _open(String id, {bool fromList = false}) async {
    final session = ++_session;
    setState(() {
      _loading = true;
      _error = null;
    });
    try {
      final data = await _call('get', {'boardId': id});
      if (!mounted || session != _session) return false;
      setState(() {
        _selected = _map(data['board']);
        _deleted = false;
        _loading = false;
      });
      unawaited(_watch(id, session));
      return true;
    } on PlatformException catch (error) {
      if (!mounted || session != _session) return false;
      if (!_isNotFound(error)) {
        if (_retryWhenStarting(error, () => _open(id, fromList: fromList))) {
          return false;
        }
        _fail(error);
        return false;
      }
      if (!fromList) {
        _markDeleted();
        return false;
      }
      setState(() {
        _boards = _boards.where((row) => _id(row) != id).toList();
        _loading = false;
      });
      return false;
    } catch (error) {
      if (session == _session) _fail(error);
      return false;
    }
  }

  void _markDeleted() {
    _session++;
    if (!mounted) return;
    setState(() {
      _loading = false;
      _error = null;
      _deleted = true;
    });
    mozeBoardsRevision.value++;
  }

  Future<void> _watch(String id, int session) async {
    while (mounted &&
        session == _session &&
        !_deleted &&
        _id(_selected ?? {}) == id) {
      try {
        final after = _selected?['revision'] as num? ?? 0;
        final response =
            await _call('changes', {'boardId': id, 'after': after.toInt()});
        if (!mounted || session != _session) return;
        if ((_selected?['revision'] as num? ?? 0) != after) continue;
        final data = _map(response['board']);
        final changes = _rows(response['changes']);
        if (data.isNotEmpty || changes.isNotEmpty || _error != null) {
          setState(() {
            _error = null;
            _selected =
                data.isNotEmpty ? data : _applyChanges(_selected!, changes);
          });
        }
      } on PlatformException catch (error) {
        if (!mounted || session != _session) return;
        if (_isNotFound(error)) {
          _markDeleted();
          return;
        }
        setState(() => _error = _connectionErrorMark);
        await Future<void>.delayed(const Duration(seconds: 2));
      } catch (_) {
        if (!mounted || session != _session) return;
        setState(() => _error = _connectionErrorMark);
        await Future<void>.delayed(const Duration(seconds: 2));
      }
    }
  }

  BoardData _applyChanges(BoardData original, List<BoardData> changes) {
    var board = {...original};
    final blocks = {
      for (final block in _rows(original['blocks'])) _id(block): block
    };
    for (final change in changes) {
      board = {
        ...board,
        ..._map(change['board']),
        'revision': change['revision']
      };
      final block = _map(change['block']);
      if (block.isNotEmpty) blocks[_id(block)] = block;
      final removed = change['removedBlockId'];
      if (removed is String) blocks.remove(removed);
      final order = change['order'];
      if (order is List) {
        final ordered = {
          for (final id in order.whereType<String>())
            if (blocks.containsKey(id)) id: blocks[id]!
        };
        blocks.clear();
        blocks.addAll(ordered);
      }
    }
    return {...board, 'blocks': blocks.values.toList()};
  }

  Future<void> _goToList() async {
    setState(() {
      _loading = true;
      _selected = null;
      _error = null;
      _deleted = false;
    });
    await _loadList();
  }

  String _boardTitle(BoardData board) {
    final title = '${board['title'] ?? ''}'.trim();
    return title.isEmpty ? _label(context, 'Untitled board', '未命名画板') : title;
  }

  Future<void> _showFullTitle(BoardData board) async {
    final title = _boardTitle(board);
    await showDialog<void>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        scrollable: true,
        title: Text(_label(dialogContext, 'Full title', '完整标题')),
        content: MozeSelectableText(
          title,
          style: Theme.of(dialogContext).textTheme.titleMedium,
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(dialogContext),
            child: Text(_label(dialogContext, 'Close', '关闭')),
          ),
        ],
      ),
    );
  }

  Future<bool> _confirmDelete(BoardData board) async {
    final title = _boardTitle(board);
    final linkedTasks = (board['routineIds'] as List?)?.isNotEmpty == true;
    final accepted = await showDialog<bool>(
      context: context,
      builder: (dialogContext) {
        final theme = Theme.of(dialogContext);
        return AlertDialog(
          scrollable: true,
          title: Text(_label(dialogContext, 'Delete this board?', '删除这张画板？')),
          content: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            mainAxisSize: MainAxisSize.min,
            children: [
              MozeSelectableText(title, style: theme.textTheme.titleMedium),
              const SizedBox(height: 12),
              Text(
                _label(
                  dialogContext,
                  'It disappears from Home pins, chats and task references. The source chat, its tasks, other boards and attachments used elsewhere are kept. Deletion cannot be undone.',
                  '它会从首页固定、会话和任务引用中消失。来源会话、任务本身、其他画板以及仍被引用的附件都会保留。删除后无法恢复。',
                ),
                style: theme.textTheme.bodyMedium,
              ),
              if (linkedTasks) ...[
                const SizedBox(height: 8),
                Text(
                  _label(
                    dialogContext,
                    'Linked tasks stay, but stop showing this board.',
                    '已关联的任务会保留，但不再显示这张画板。',
                  ),
                  style: theme.textTheme.bodyMedium,
                ),
              ],
            ],
          ),
          actions: [
            TextButton(
              autofocus: true,
              onPressed: () => Navigator.pop(dialogContext, false),
              child: Text(_label(dialogContext, 'Cancel', '取消')),
            ),
            FilledButton(
              style: FilledButton.styleFrom(
                backgroundColor: theme.colorScheme.error,
                foregroundColor: theme.colorScheme.onError,
              ),
              onPressed: () => Navigator.pop(dialogContext, true),
              child: Text(_label(dialogContext, 'Delete', '删除')),
            ),
          ],
        );
      },
    );
    return accepted == true;
  }

  Future<void> _deleteBoard(BoardData board) async {
    if (_deleting) return;
    final agreed = await _confirmDelete(board);
    if (!mounted || !agreed) return;
    final name = _boardTitle(board);
    final deletedText =
        _label(context, 'Board “$name” deleted', '已删除画板「$name」');
    final fallbackText =
        _label(context, 'The board could not be deleted.', '画板无法删除。');
    final messenger = ScaffoldMessenger.of(context);
    _deleting = true;
    try {
      await _call('delete', {'boardId': _id(board)});
      if (!mounted) return;
      mozeBoardsRevision.value++;
      await _leaveDeletedBoard(_id(board));
      messenger.showSnackBar(SnackBar(content: Text(deletedText)));
    } catch (error) {
      if (!mounted) return;
      final text = error is PlatformException ? error.message : null;
      messenger.showSnackBar(SnackBar(
        content: Text(text?.isNotEmpty == true ? text! : fallbackText),
      ));
    } finally {
      _deleting = false;
    }
  }

  Future<void> _leaveDeletedBoard(String id) async {
    if (_id(_selected ?? {}) != id) {
      await _loadList();
      return;
    }
    final canPop = !widget.embedded &&
        widget.boardId != null &&
        Navigator.of(context).canPop();
    if (canPop) {
      setState(() => _selected = null);
      Navigator.of(context).pop(true);
      return;
    }
    await _goToList();
  }

  Future<void> _leaveDeleted() async {
    final navigator = Navigator.of(context);
    if (!widget.embedded && widget.boardId != null && navigator.canPop()) {
      navigator.pop(true);
      return;
    }
    setState(() => _deleted = false);
    await _goToList();
  }

  Future<String?> _askText(String title,
      {String initial = '', bool multiline = false}) async {
    final controller = TextEditingController(text: initial);
    final result = await showDialog<String>(
      context: context,
      builder: (context) => AlertDialog(
        title: Text(title),
        content: TextField(
          controller: controller,
          autofocus: true,
          minLines: multiline ? 4 : 1,
          maxLines: multiline ? 8 : 1,
          onSubmitted: multiline
              ? null
              : (value) => Navigator.of(context).pop(value.trim()),
        ),
        actions: [
          TextButton(
              onPressed: () => Navigator.pop(context),
              child: Text(_label(context, 'Cancel', '取消'))),
          FilledButton(
              onPressed: () => Navigator.pop(context, controller.text.trim()),
              child: Text(_label(context, 'Save', '保存'))),
        ],
      ),
    );
    // The text field remains mounted through the dialog's closing transition.
    Future<void>.delayed(const Duration(milliseconds: 400), controller.dispose);
    return result;
  }

  void _notice(Object error) {
    if (!mounted) return;
    final text = _boardErrorText(context, error,
        _label(context, 'The change could not be saved.', '无法保存这次修改。'));
    ScaffoldMessenger.of(context).showSnackBar(SnackBar(
      content: Text(_localizedError(context, text,
          _label(context, 'The change could not be saved.', '无法保存这次修改。'))),
    ));
  }

  Future<void> _create() async {
    final title = await _askText(_label(context, 'Board name', '画板名称'));
    if (!mounted || title == null || title.isEmpty) return;
    try {
      final created = _map((await _call('create', {
        'payload': {
          'title': title,
          if (widget.threadId?.isNotEmpty == true) 'threadId': widget.threadId,
        }
      }))['board']);
      if (widget.routineId != null) {
        await _call('edit', {
          'boardId': _id(created),
          'payload': {
            'routineIds': [widget.routineId]
          },
        });
      }
      if (mounted) await _open(_id(created));
    } catch (error) {
      _notice(error);
    }
  }

  Future<void> _linkExisting() async {
    final threadId = widget.threadId;
    if (threadId == null || threadId.isEmpty) return;
    try {
      final data = await _call('list');
      if (!mounted) return;
      final candidates = _rows(data['boards'])
          .where((row) =>
              row['threadId'] != threadId &&
              (row['linkedThreadIds'] as List?)?.contains(threadId) != true)
          .toList();
      if (candidates.isEmpty) {
        ScaffoldMessenger.of(context).showSnackBar(SnackBar(
            content: Text(
          _label(context, 'No other boards to link.', '没有其他可关联的画板。'),
        )));
        return;
      }
      final selected = await showDialog<String>(
        context: context,
        builder: (context) => SimpleDialog(
          title: Text(_label(context, 'Link an existing board', '关联已有画板')),
          children: candidates
              .map((row) => SimpleDialogOption(
                    onPressed: () => Navigator.pop(context, _id(row)),
                    child: Text('${row['title']}'),
                  ))
              .toList(),
        ),
      );
      if (!mounted || selected == null) return;
      await _call('edit', {
        'boardId': selected,
        'payload': {'linkThreadId': threadId}
      });
      if (mounted) await _open(selected);
    } catch (error) {
      _notice(error);
    }
  }

  Future<void> _editBoard(BoardData values) async {
    final selected = _selected!;
    try {
      final data = _map((await _call('edit', {
        'boardId': _id(selected),
        'payload': {...values, 'expectedRevision': selected['revision']},
      }))['board']);
      if (mounted &&
          _id(_selected ?? {}) == _id(data) &&
          (data['revision'] as num? ?? 0) >=
              (_selected?['revision'] as num? ?? 0)) {
        setState(() => _selected = data);
      }
    } catch (error) {
      _notice(error);
    }
  }

  Future<void> _put(String blockId, BoardData data, {Object? version}) async {
    try {
      final id = _id(_selected!);
      await _call('putBlock', {
        'boardId': id,
        'blockId': blockId,
        'payload': {...data, if (version != null) 'expectedVersion': version}
      });
    } catch (error) {
      _notice(error);
    }
  }

  String _newId() =>
      'note-${DateTime.now().microsecondsSinceEpoch}-${Random.secure().nextInt(1 << 31)}';

  BoardData _copyBlock(BoardData block, BoardData changes) => {
        'type': block['type'],
        'title': block['title'],
        'content': block['content'],
        if (block['section'] != null) 'section': block['section'],
        if (block['pinned'] != null) 'pinned': block['pinned'],
        ...changes,
      };

  Future<void> _add(String kind) async {
    if (_selected == null) return;
    final key = _newId();
    final id = _id(_selected!);
    try {
      if (kind == 'opencode-go') {
        return await _put('opencode-go', {
          'type': kind,
          'title': 'OpenCode Go',
          'content': <String, Object?>{}
        });
      }
      if (kind == 'attachment') {
        final attachments = _rows(await _frontend.invokeListMethod<Object?>(
            'pickChatAttachments', {'source': 'files'}));
        if (!mounted || _id(_selected ?? {}) != id || attachments.isEmpty)
          return;
        return await _put(key, {
          'type': kind,
          'title': _label(context, 'Attachments', '附件'),
          'content': {
            'attachments': attachments
                .take(20)
                .map((file) => {
                      'name': file['name'],
                      'path': file['path'],
                      if (file['mime'] != null) 'mime': file['mime'],
                    })
                .toList()
          },
        });
      }
      final title = await _askText(
        kind == 'link'
            ? _label(context, 'Link name', '链接名称')
            : kind == 'checklist'
                ? _label(context, 'Checklist title', '清单名称')
                : _label(context, 'Note title', '笔记标题'),
      );
      if (!mounted ||
          _id(_selected ?? {}) != id ||
          title == null ||
          title.isEmpty) return;
      final content = await _askText(
        kind == 'link'
            ? _label(context, 'Web address', '网址')
            : kind == 'checklist'
                ? _label(context, 'One item per line', '每行一项')
                : _label(context, 'Note', '笔记'),
        multiline: kind != 'link',
      );
      if (!mounted ||
          _id(_selected ?? {}) != id ||
          content == null ||
          content.isEmpty) return;
      return await _put(key, {
        'type': kind,
        'title': title,
        'content': switch (kind) {
          'link' => {'url': content},
          'checklist' => {
              'items': [
                for (final entry in content
                    .split('\n')
                    .map((line) => line.trim())
                    .where((line) => line.isNotEmpty)
                    .indexed)
                  {'id': 'item-${entry.$1}', 'text': entry.$2, 'done': false},
              ]
            },
          _ => {'markdown': content},
        },
      });
    } catch (error) {
      _notice(error);
    }
  }

  Future<void> _connectTasks() async {
    final current = _selected;
    if (current == null) return;
    try {
      final data = _map(await _frontend.invokeMapMethod<String, Object?>(
          'getSurfaceSnapshot', {'surface': 'routines'}));
      if (!mounted || _id(_selected ?? {}) != _id(current)) return;
      var hooks = <BoardData>[];
      try {
        final reply = _map(
            await _frontend.invokeMapMethod<String, Object?>('getWebhooks'));
        hooks = _rows(reply['webhooks'])
            .where((hook) => hook['delivery'] != 'post')
            .toList();
      } on PlatformException {
        // Existing schedules are still available when the webhook service is unavailable.
      }
      if (!mounted || _id(_selected ?? {}) != _id(current)) return;
      final routines = [..._rows(data['routines']), ...hooks];
      final active =
          (current['routineIds'] as List?)?.whereType<String>().toSet() ??
              <String>{};
      final result = await showDialog<Set<String>>(
        context: context,
        builder: (context) => StatefulBuilder(
            builder: (context, setSheet) => AlertDialog(
                  title: Text(_label(context, 'Task results', '关联任务')),
                  content: SizedBox(
                      width: 320,
                      child: routines.isEmpty
                          ? Text(_label(
                              context, 'No scheduled tasks yet.', '还没有定时任务。'))
                          : ListView(
                              shrinkWrap: true,
                              children: routines
                                  .map((routine) => CheckboxListTile(
                                        value: active.contains(_id(routine)),
                                        title: Text('${routine['name'] ?? ''}'),
                                        onChanged: (on) => setSheet(() {
                                          if (on == true) {
                                            active.add(_id(routine));
                                          } else {
                                            active.remove(_id(routine));
                                          }
                                        }),
                                      ))
                                  .toList())),
                  actions: [
                    TextButton(
                        onPressed: () => Navigator.pop(context),
                        child: Text(_label(context, 'Cancel', '取消'))),
                    FilledButton(
                        onPressed: () => Navigator.pop(context, active),
                        child: Text(_label(context, 'Save', '保存'))),
                  ],
                )),
      );
      if (mounted && _id(_selected ?? {}) == _id(current) && result != null) {
        await _editBoard({'routineIds': result.toList()});
      }
    } catch (error) {
      _notice(error);
    }
  }

  String _headerTitle(BoardData? current) {
    if (_deleted) {
      return current == null
          ? _label(context, 'Deleted board', '已删除画板')
          : _boardTitle(current);
    }
    if (current == null) return _label(context, 'Boards', '画板');
    return _boardTitle(current);
  }

  Widget _headerTitleText(String title) => Text(
        title,
        maxLines: 2,
        overflow: TextOverflow.ellipsis,
        style: Theme.of(context).textTheme.titleLarge,
      );

  double _toolbarHeight() {
    final lineHeight = MediaQuery.textScalerOf(context).scale(28);
    return (lineHeight * 2 + 8).clamp(56.0, 240.0).toDouble();
  }

  Widget? _headerLeading(BoardData? current) {
    if (widget.embedded) {
      if (current == null && !_deleted) return null;
      return IconButton(
        tooltip: _label(context, 'All boards', '全部画板'),
        onPressed: _deleted ? _leaveDeleted : _goToList,
        icon: const Icon(Icons.arrow_back),
      );
    }
    if (current != null && widget.boardId == null) {
      return IconButton(
        tooltip: _label(context, 'All boards', '全部画板'),
        onPressed: _goToList,
        icon: const Icon(Icons.arrow_back),
      );
    }
    return null;
  }

  Widget _primaryAction(BoardData? current) {
    if (current == null) {
      return IconButton(
        tooltip: _label(context, 'New board', '新建画板'),
        onPressed: _create,
        icon: const Icon(Icons.add),
      );
    }
    return PopupMenuButton<String>(
      popUpAnimationStyle: MozeMotion.style(context),
      tooltip: _label(context, 'Add to board', '添加内容'),
      icon: const Icon(Icons.add),
      onSelected: _add,
      itemBuilder: (context) => [
        PopupMenuItem(
            value: 'note', child: Text(_label(context, 'Note', '笔记'))),
        PopupMenuItem(
            value: 'checklist',
            child: Text(_label(context, 'Checklist', '清单'))),
        PopupMenuItem(
            value: 'attachment',
            child: Text(_label(context, 'Attachments', '附件'))),
        PopupMenuItem(
            value: 'link', child: Text(_label(context, 'Link', '链接'))),
        PopupMenuItem(
            value: 'opencode-go',
            child:
                Text(_label(context, 'OpenCode Go usage', 'OpenCode Go 额度'))),
      ],
    );
  }

  Widget _menuButton(BoardData? current) {
    final listing = current == null;
    return PopupMenuButton<String>(
      popUpAnimationStyle: MozeMotion.style(context),
      tooltip: listing
          ? _label(context, 'Boards menu', '画板菜单')
          : _label(context, 'Board options', '画板选项'),
      icon: const AppIcon(Icons.more_vert),
      onSelected: (action) =>
          listing ? _onListMenu(action) : _onBoardMenu(action, current),
      itemBuilder: (context) =>
          listing ? _listMenuItems() : _boardMenuItems(current),
    );
  }

  List<PopupMenuEntry<String>> _listMenuItems() => [
        if (widget.threadId?.isNotEmpty == true)
          PopupMenuItem(
              value: 'link',
              child: Text(_label(context, 'Link an existing board', '关联已有画板'))),
        PopupMenuItem(
            value: 'layout',
            child: Text(_label(context, 'Edit page layout', '编辑此页'))),
      ];

  List<PopupMenuEntry<String>> _boardMenuItems(BoardData current) {
    final destructive = TextStyle(color: Theme.of(context).colorScheme.error);
    return [
      PopupMenuItem(
          value: 'rename', child: Text(_label(context, 'Rename', '重命名'))),
      PopupMenuItem(
          value: 'tasks',
          child: Text(_label(context, 'Connect tasks', '关联任务'))),
      if (current['threadId'] is String && widget.onOpenThread != null)
        PopupMenuItem(
            value: 'source',
            child: Text(_label(context, 'Open source chat', '打开来源会话'))),
      PopupMenuItem(
          value: 'full-title',
          child: Text(_label(context, 'View full title', '查看完整标题'))),
      PopupMenuItem(
          value: 'layout',
          child: Text(_label(context, 'Edit board layout', '编辑画板区块布局'))),
      if (widget.embedded)
        PopupMenuItem(
            value: 'full-screen',
            child: Text(_label(context, 'Full screen', '全屏'))),
      const PopupMenuDivider(),
      PopupMenuItem(
          value: 'delete',
          child: Text(_label(context, 'Delete board', '删除画板'),
              style: destructive)),
    ];
  }

  Future<void> _onListMenu(String action) async {
    if (action == 'link') {
      await _linkExisting();
      return;
    }
    if (action == 'layout') {
      await Navigator.of(context).push<void>(MozePageRoute(
          builder: (_) => const MozeLayoutEditorPage(pageId: 'boards')));
      if (mounted) setState(() {});
    }
  }

  Future<void> _onBoardMenu(String action, BoardData current) async {
    switch (action) {
      case 'rename':
        final title = await _askText(_label(context, 'Rename board', '重命名画板'),
            initial: '${current['title']}');
        if (mounted &&
            title != null &&
            title.isNotEmpty &&
            _id(_selected ?? {}) == _id(current)) {
          await _editBoard({'title': title});
        }
        return;
      case 'tasks':
        await _connectTasks();
        return;
      case 'source':
        widget.onOpenThread?.call(null, current['threadId'] as String);
        return;
      case 'full-title':
        await _showFullTitle(current);
        return;
      case 'layout':
        await _showBoardLayoutEditor(current);
        return;
      case 'full-screen':
        final deleted =
            await Navigator.of(context).push<bool>(MozePageRoute(
                builder: (_) => MozeBoardsPage(
                      boardId: _id(current),
                      renderMarkdown: widget.renderMarkdown,
                      renderInteractive: widget.renderInteractive,
                      onOpenThread: widget.onOpenThread,
                    )));
        if (deleted == true && mounted) await _goToList();
        return;
      case 'delete':
        await _deleteBoard(current);
        return;
    }
  }

  Widget _header(BoardData? current) {
    final title = _headerTitleText(_headerTitle(current));
    final leading = _headerLeading(current);
    final actions = _deleted
        ? const <Widget>[]
        : <Widget>[_primaryAction(current), _menuButton(current)];
    if (!widget.embedded) {
      return AppBar(
        toolbarHeight: _toolbarHeight(),
        leading: leading,
        title: title,
        actions: actions,
      );
    }
    final viewPadding = MediaQuery.viewPaddingOf(context);
    final padding =
        EdgeInsets.fromLTRB(4 + viewPadding.left, 4, 4 + viewPadding.right, 4);
    return LayoutBuilder(builder: (context, constraints) {
      final titleRow = Row(children: [
        if (leading != null) leading,
        Expanded(
          child: Padding(
            padding: EdgeInsets.only(left: leading == null ? 12 : 4),
            child: title,
          ),
        ),
      ]);
      // A board pane in a balanced chat split is half a phone wide.
      if (constraints.maxWidth >= 280 || actions.isEmpty) {
        return Padding(
          padding: padding,
          child: Row(children: [
            ...titleRow.children,
            ...actions,
          ]),
        );
      }
      return Padding(
        padding: padding,
        child: Column(mainAxisSize: MainAxisSize.min, children: [
          titleRow,
          Row(mainAxisAlignment: MainAxisAlignment.end, children: actions),
        ]),
      );
    });
  }

  Future<void> _blockAction(String action, BoardData block) async {
    final current = _selected;
    if (current == null) return;
    if (action == 'source') {
      widget.onOpenThread?.call(null, block['sourceThreadId'] as String);
    } else if (action == 'pin') {
      await _put(
          _id(block), _copyBlock(block, {'pinned': block['pinned'] != true}),
          version: block['version']);
    } else if (action == 'up' || action == 'down') {
      final order = _rows(current['blocks']).map(_id).toList();
      final index = order.indexOf(_id(block));
      final next = action == 'up' ? index - 1 : index + 1;
      if (index < 0 || next < 0 || next >= order.length) return;
      final displaced = order[next];
      order[next] = order[index];
      order[index] = displaced;
      await _editBoard({'order': order});
    } else if (action == 'edit') {
      final previous = '${_map(block['content'])['markdown'] ?? ''}';
      final text = await _askText(_label(context, 'Edit note', '编辑笔记'),
          initial: previous, multiline: true);
      if (mounted && text != null && _id(_selected ?? {}) == _id(current)) {
        await _put(
            _id(block),
            _copyBlock(block, {
              'content': {'markdown': text}
            }),
            version: block['version']);
      }
    } else if (action == 'remove') {
      final accepted = await showDialog<bool>(
        context: context,
        builder: (context) => AlertDialog(
          title: Text(_label(context, 'Remove this block?', '移除这个区块？')),
          content: Text('${block['title'] ?? ''}'),
          actions: [
            TextButton(
                onPressed: () => Navigator.pop(context),
                child: Text(_label(context, 'Cancel', '取消'))),
            FilledButton(
                onPressed: () => Navigator.pop(context, true),
                child: Text(_label(context, 'Remove', '移除'))),
          ],
        ),
      );
      if (!mounted || accepted != true) return;
      try {
        await _call(
            'removeBlock', {'boardId': _id(current), 'blockId': _id(block)});
      } catch (error) {
        _notice(error);
      }
    }
  }

  String _boardLayoutId(BoardData board) => 'board:${_id(board)}';

  List<BoardData> _boardLayoutRows(BoardData board) {
    final pageId = _boardLayoutId(board);
    final config = MozeLayoutStore.shared.config;
    final existing = config.pages[pageId] ?? <BoardData>[];
    final blocks = _rows(board['blocks']);
    final byId = {for (final row in existing) '${row['id']}': row};
    config.pages[pageId] = [
      ...existing
          .where((row) => blocks.any((block) => _id(block) == row['id'])),
      for (final block in blocks)
        if (!byId.containsKey(_id(block)))
          {
            'id': _id(block),
            'visible': true,
            'collapsed': false,
            'width': 1.0,
          },
    ];
    return config.pages[pageId]!;
  }

  bool _boardSectionVisible(String section) {
    final rows = MozeLayoutStore.shared.config.pages['boards'] ?? const [];
    return rows.firstWhere((row) => row['id'] == section,
            orElse: () => <String, Object?>{'visible': true})['visible'] !=
        false;
  }

  Future<void> _showBoardLayoutEditor(BoardData board) async {
    final blocks = _rows(board['blocks']);
    final pageId = _boardLayoutId(board);
    _boardLayoutRows(board);
    await Navigator.of(context).push<void>(MozePageRoute(
      builder: (_) => MozeLayoutEditorPage(
        pageId: pageId,
        componentLabels: {
          for (final block in blocks)
            _id(block): '${block['title'] ?? block['type'] ?? _id(block)}'
        },
        collapsibleIds: blocks.map(_id).toSet(),
        resizableIds: blocks.map(_id).toSet(),
      ),
    ));
    if (mounted) setState(() {});
  }

  Future<void> _setBoardSectionVisible(String section, bool visible) async {
    final config = MozeLayoutStore.shared.config.copy();
    final rows = config.pages['boards']!;
    rows.firstWhere((row) => row['id'] == section)['visible'] = visible;
    try {
      await MozeLayoutStore.shared.save(config);
      if (mounted) setState(() {});
    } catch (error) {
      _notice(error);
    }
  }

  EdgeInsets _pagePadding({required double top, required double bottom}) {
    final view = MediaQuery.viewPaddingOf(context);
    return EdgeInsets.fromLTRB(
        _pageMargin + view.left, top, _pageMargin + view.right, bottom);
  }

  double _contentBottomPadding() {
    final view = MediaQuery.viewPaddingOf(context);
    return view.bottom +
        (widget.embedded ? _embeddedBottomInset : _pageBottomInset);
  }

  Widget _body(BoardData? current) {
    if (_loading) return const Center(child: CircularProgressIndicator());
    if (_deleted) return _deletedBody();
    if (current == null) return _listBody();
    return _detailBody(current);
  }

  Widget _deletedBody() {
    final theme = Theme.of(context);
    return Center(
      child: SingleChildScrollView(
        padding: _pagePadding(top: 24, bottom: _contentBottomPadding()),
        child: Column(mainAxisSize: MainAxisSize.min, children: [
          Icon(Icons.delete_outline,
              size: 40, color: theme.colorScheme.onSurfaceVariant),
          const SizedBox(height: 12),
          Text(
            _label(context, 'This board was deleted', '这张画板已被删除'),
            textAlign: TextAlign.center,
            style: theme.textTheme.titleMedium,
          ),
          const SizedBox(height: 4),
          Text(
            _label(
                context,
                'It no longer appears in boards, Home, chats or tasks.',
                '它已从画板列表、首页、会话和任务中移除。'),
            textAlign: TextAlign.center,
            style: theme.textTheme.bodySmall,
          ),
          const SizedBox(height: 16),
          FilledButton.tonal(
            onPressed: _leaveDeleted,
            child: Text(_label(context, 'Back to boards', '返回画板列表')),
          ),
        ]),
      ),
    );
  }

  Widget _centeredScroll(
      {required Future<void> Function() onRefresh, required Widget child}) {
    return RefreshIndicator(
      onRefresh: onRefresh,
      child: LayoutBuilder(builder: (context, constraints) {
        final padding = _pagePadding(top: 24, bottom: _contentBottomPadding());
        return SingleChildScrollView(
          physics: const AlwaysScrollableScrollPhysics(),
          padding: padding,
          child: ConstrainedBox(
            constraints: BoxConstraints(
                minHeight: max(0.0, constraints.maxHeight - padding.vertical)),
            child: Center(child: child),
          ),
        );
      }),
    );
  }

  Widget _emptyState(
          {required String message,
          required String action,
          required VoidCallback onPressed}) =>
      Padding(
        padding: const EdgeInsets.all(_pageMargin),
        child: Column(mainAxisSize: MainAxisSize.min, children: [
          Text(message, textAlign: TextAlign.center),
          const SizedBox(height: 12),
          FilledButton.tonalIcon(
            onPressed: onPressed,
            icon: const Icon(Icons.add),
            label: Text(action),
          ),
        ]),
      );

  Widget _listBody() {
    if (_error != null) {
      return Center(
        child: Padding(
          padding: const EdgeInsets.all(_pageMargin),
          child: _retry(_loadList),
        ),
      );
    }
    if (!_boardSectionVisible('list')) {
      return Center(
        child: Padding(
          padding: const EdgeInsets.all(_pageMargin),
          child: TextButton.icon(
            onPressed: () => _setBoardSectionVisible('list', true),
            icon: const Icon(Icons.visibility_outlined),
            label: Text(_label(context, 'Board list is hidden', '画板列表已隐藏')),
          ),
        ),
      );
    }
    if (_boards.isEmpty) {
      return _centeredScroll(
        onRefresh: _loadList,
        child: _emptyState(
          message: _label(
              context,
              'Create a board to keep notes, files and agent results together.',
              '新建一张画板，把笔记、附件和 Agent 的结果放在一起。'),
          action: _label(context, 'New board', '新建画板'),
          onPressed: () => unawaited(_create()),
        ),
      );
    }
    return RefreshIndicator(
      onRefresh: _loadList,
      child: ListView.builder(
        padding: EdgeInsets.fromLTRB(
            _pageMargin + MediaQuery.viewPaddingOf(context).left, 4,
            _pageMargin + MediaQuery.viewPaddingOf(context).right, _contentBottomPadding()),
        itemCount: _boards.length,
        itemBuilder: (context, index) => WorkbenchGroupRow(
          index: index,
          count: _boards.length,
          indent: MozeStyle.inset,
          child: ElasticPress(scale: .992, child: _boardRow(_boards[index])),
        ),
      ),
    );
  }

  Widget _boardRow(BoardData row) {
    final title = _boardTitle(row);
    final updated = row['updatedAt'] as num?;
    return InkWell(
      onTap: () => unawaited(_open(_id(row))),
      child: Padding(
        padding: const EdgeInsets.fromLTRB(MozeStyle.inset, 10, 4, 10),
        child: Row(children: [
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              mainAxisSize: MainAxisSize.min,
              children: [
                Text(
                  title,
                  maxLines: 2,
                  overflow: TextOverflow.ellipsis,
                  style: Theme.of(context).textTheme.titleMedium,
                ),
                if (updated != null)
                  Padding(
                    padding: const EdgeInsets.only(top: 2),
                    child: Text(
                      _date(context,
                          DateTime.fromMillisecondsSinceEpoch(updated.toInt())),
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: MozeStyle.time(context),
                    ),
                  ),
              ],
            ),
          ),
          _boardRowMenu(row, title),
        ]),
      ),
    );
  }

  bool _titleNeedsFullView(String title) =>
      title.runes.length > 16 || title.contains('\n');

  Widget _boardRowMenu(BoardData row, String title) {
    final destructive = TextStyle(color: Theme.of(context).colorScheme.error);
    return PopupMenuButton<String>(
      popUpAnimationStyle: MozeMotion.style(context),
      tooltip: _label(context, 'Board options', '画板选项'),
      icon: const AppIcon(Icons.more_vert),
      onSelected: (action) {
        if (action == 'open') {
          unawaited(_open(_id(row)));
        } else if (action == 'full-title') {
          unawaited(_showFullTitle(row));
        } else if (action == 'delete') {
          unawaited(_deleteBoard(row));
        }
      },
      itemBuilder: (context) => [
        PopupMenuItem(
            value: 'open', child: Text(_label(context, 'Open board', '打开画板'))),
        if (_titleNeedsFullView(title))
          PopupMenuItem(
              value: 'full-title',
              child: Text(_label(context, 'View full title', '查看完整标题'))),
        const PopupMenuDivider(),
        PopupMenuItem(
            value: 'delete',
            child: Text(_label(context, 'Delete board', '删除画板'),
                style: destructive)),
      ],
    );
  }

  Widget _detailBody(BoardData current) {
    if (!_boardSectionVisible('blocks')) {
      return Center(
        child: Padding(
          padding: const EdgeInsets.all(_pageMargin),
          child: TextButton.icon(
            onPressed: () => _setBoardSectionVisible('blocks', true),
            icon: const Icon(Icons.visibility_outlined),
            label: Text(_label(context, 'Board blocks are hidden', '画板区块已隐藏')),
          ),
        ),
      );
    }
    final blocks = _rows(current['blocks']);
    if (blocks.isEmpty) {
      return _centeredScroll(
        onRefresh: () async => _open(_id(current)),
        child: _error != null
            ? _retry(() => _open(_id(current)))
            : _emptyState(
                message: _label(
                    context,
                    'Add a note or ask the agent to put a result here.',
                    '添加一条笔记，或让 Agent 把结果放到这里。'),
                action: _label(context, 'Add note', '添加笔记'),
                onPressed: () => unawaited(_add('note')),
              ),
      );
    }
    final layoutRows = _boardLayoutRows(current);
    final blocksById = {for (final block in blocks) _id(block): block};
    final ordered = <BoardData>[
      for (final row in layoutRows)
        if (row['visible'] != false && blocksById.containsKey(row['id']))
          blocksById['${row['id']}']!,
    ];
    final groups = <String, List<BoardData>>{};
    for (final block in ordered) {
      final section = block['pinned'] == true
          ? _label(context, 'Pinned', '已置顶')
          : block['section']?.toString() ?? '';
      groups.putIfAbsent(section, () => []).add(block);
    }
    return RefreshIndicator(
      onRefresh: () async => _open(_id(current)),
      child: ListView(
        physics: const AlwaysScrollableScrollPhysics(),
        padding: _pagePadding(top: 8, bottom: _contentBottomPadding()),
        children: [
          if (_error != null) _retry(() => _open(_id(current))),
          for (final group in groups.entries) ...[
            if (group.key.isNotEmpty)
              Padding(
                padding: const EdgeInsets.only(top: 12, bottom: 4),
                child: Text(group.key,
                    style: Theme.of(context).textTheme.titleSmall),
              ),
            LayoutBuilder(builder: (context, constraints) {
              final two = constraints.maxWidth >= 640 &&
                  group.value.every((block) => const {
                        'metric',
                        'opencode-go',
                        'usage',
                        'status',
                        'kv',
                        'progress',
                      }.contains(block['type']));
              if (!two && constraints.maxWidth < 520) {
                return Column(
                    children: group.value
                        .map((block) => _layoutBlockCard(current, block))
                        .toList());
              }
              return Wrap(
                  spacing: 8,
                  runSpacing: 6,
                  children: group.value.map((block) {
                    final row = layoutRows.firstWhere(
                        (item) => item['id'] == _id(block),
                        orElse: () => <String, Object?>{});
                    final fraction =
                        ((row['width'] as num? ?? 1).toDouble()).clamp(.5, 1.0);
                    final width = two && fraction == 1
                        ? (constraints.maxWidth - 8) / 2
                        : (constraints.maxWidth * fraction)
                            .clamp(120, constraints.maxWidth)
                            .toDouble();
                    return SizedBox(
                        width: width, child: _layoutBlockCard(current, block));
                  }).toList());
            }),
          ],
        ],
      ),
    );
  }

  String _displayError(BuildContext context) => _error == _connectionErrorMark
      ? _label(
          context,
          'The local service is not reachable right now. Try again in a moment.',
          '暂时连不上本地服务，请稍后重试。')
      : _error ?? '';

  Widget _retry(Future<Object?> Function() retry) => ListTile(
        title: Text(_displayError(context)),
        trailing: IconButton(
            onPressed: retry,
            tooltip: _label(context, 'Retry', '重试'),
            icon: const AppIcon(Icons.refresh)),
      );

  Widget _layoutBlockCard(BoardData board, BoardData block) {
    final row = _boardLayoutRows(board).firstWhere(
        (item) => item['id'] == _id(block),
        orElse: () => <String, Object?>{});
    if (row['collapsed'] == true) {
      return Card(
        key: ValueKey('collapsed-${_id(block)}'),
        child: ListTile(
          title: Text('${block['title'] ?? block['type'] ?? 'Block'}',
              maxLines: 1, overflow: TextOverflow.ellipsis),
          subtitle: Text('${block['type'] ?? ''}'),
          trailing: IconButton(
              tooltip: _label(context, 'Expand block', '展开区块'),
              onPressed: () =>
                  _saveBlockLayout(board, _id(block), {'collapsed': false}),
              icon: const Icon(Icons.expand_more)),
        ),
      );
    }
    return _card(board, block);
  }

  Future<void> _saveBlockLayout(
      BoardData board, String blockId, BoardData patch) async {
    final config = MozeLayoutStore.shared.config.copy();
    final rows = config.pages[_boardLayoutId(board)] ?? <BoardData>[];
    final row = rows.firstWhere((item) => item['id'] == blockId,
        orElse: () => <String, Object?>{'id': blockId});
    if (!rows.contains(row)) rows.add(row);
    row.addAll(patch);
    config.pages[_boardLayoutId(board)] = rows;
    try {
      await MozeLayoutStore.shared.save(config);
      if (mounted) setState(() {});
    } catch (error) {
      _notice(error);
    }
  }

  Widget _card(BoardData board, BoardData block) {
    final type = block['type']?.toString() ?? '';
    return Card(
      key: ValueKey(_id(block)),
      elevation: 0,
      color: context.raisedSurfaceLevel.colorOf(Theme.of(context).colorScheme),
      shape: AppShape.lg,
      margin: const EdgeInsets.only(bottom: 8),
      child: Padding(
        padding: const EdgeInsets.fromLTRB(_pageMargin, 4, 8, 12),
        child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
            Expanded(
                child: Padding(
              padding: const EdgeInsets.only(top: 8),
              child: Text('${block['title'] ?? ''}',
                  maxLines: 3,
                  overflow: TextOverflow.ellipsis,
                  style: Theme.of(context).textTheme.titleSmall),
            )),
            PopupMenuButton<String>(
              popUpAnimationStyle: MozeMotion.style(context),
              tooltip: _label(context, 'Block options', '区块选项'),
              onSelected: (action) => _blockAction(action, block),
              itemBuilder: (context) => [
                PopupMenuItem(
                    value: 'pin',
                    child: Text(block['pinned'] == true
                        ? _label(context, 'Unpin', '取消置顶')
                        : _label(context, 'Pin', '置顶'))),
                PopupMenuItem(
                    value: 'up', child: Text(_label(context, 'Move up', '上移'))),
                PopupMenuItem(
                    value: 'down',
                    child: Text(_label(context, 'Move down', '下移'))),
                if (type == 'note' || type == 'markdown')
                  PopupMenuItem(
                      value: 'edit',
                      child: Text(_label(context, 'Edit note', '编辑笔记'))),
                if (block['sourceThreadId'] is String &&
                    widget.onOpenThread != null)
                  PopupMenuItem(
                      value: 'source',
                      child:
                          Text(_label(context, 'Open source chat', '打开来源会话'))),
                PopupMenuItem(
                    value: 'remove',
                    child: Text(_label(context, 'Remove', '移除'))),
              ],
            ),
          ]),
          Padding(
            padding: const EdgeInsets.only(right: 8),
            child: _blockContent(board, block, type),
          ),
        ]),
      ),
    );
  }

  Widget _blockContent(BoardData board, BoardData block, String type) {
    final content = _map(block['content']);
    switch (type) {
      case 'note':
      case 'markdown':
        return widget.renderMarkdown('${content['markdown'] ?? ''}');
      case 'checklist':
        final items = _rows(content['items']);
        return Column(
            children: items
                .map((item) => CheckboxListTile(
                      contentPadding: EdgeInsets.zero,
                      value: item['done'] == true,
                      title: Text('${item['text'] ?? ''}'),
                      onChanged: (value) => _put(
                          _id(block),
                          _copyBlock(block, {
                            'content': {
                              'items': items
                                  .map((one) => _id(one) == _id(item)
                                      ? {...one, 'done': value == true}
                                      : one)
                                  .toList(),
                            }
                          }),
                          version: block['version']),
                    ))
                .toList());
      case 'attachment':
        return Column(children: [
          for (final entry in _rows(content['attachments']).indexed)
            _BoardFile(
                key: ValueKey('${_id(block)}-${block['version']}-${entry.$1}'),
                args: {
                  'boardId': _id(board),
                  'blockId': _id(block),
                  'index': entry.$1,
                  'name': entry.$2['name']
                },
                mime: entry.$2['mime']?.toString() ?? '',
                onError: _notice),
        ]);
      case 'link':
        return TextButton.icon(
          icon: const Icon(Icons.open_in_new),
          label: Text(
            '${content['label'] ?? content['url'] ?? ''}',
            maxLines: 3,
            overflow: TextOverflow.ellipsis,
            textAlign: TextAlign.start,
          ),
          onPressed: () async {
            try {
              await _board
                  .invokeMethod<void>('openLink', {'url': content['url']});
            } catch (error) {
              _notice(error);
            }
          },
        );
      case 'metric':
        final delta = content['delta']?.toString().trim() ?? '';
        final trend = content['trend']?.toString() ?? '';
        return Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Wrap(
            crossAxisAlignment: WrapCrossAlignment.center,
            spacing: 8,
            runSpacing: 4,
            children: [
              Text('${content['value'] ?? ''} ${content['unit'] ?? ''}'.trim(),
                  style: Theme.of(context).textTheme.headlineSmall),
              if (delta.isNotEmpty) _metricDeltaChip(context, delta, trend),
            ],
          ),
          if (content['detail'] != null)
            Padding(
              padding: const EdgeInsets.only(top: 4),
              child: Text('${content['detail']}',
                  style: Theme.of(context).textTheme.bodySmall),
            ),
        ]);
      case 'table':
        final scaler = MediaQuery.textScalerOf(context);
        final cellWidth = scaler.scale(64) * 2;
        final rowHeight = scaler.scale(20) * 2 + 16;
        return SingleChildScrollView(
          scrollDirection: Axis.horizontal,
          child: DataTable(
            horizontalMargin: 0,
            columnSpacing: 24,
            dataRowMinHeight: 48,
            dataRowMaxHeight: rowHeight < 48 ? 48 : rowHeight,
            columns: ((content['columns'] as List?) ?? [])
                .map((label) => DataColumn(label: Text('$label')))
                .toList(),
            rows: ((content['rows'] as List?) ?? [])
                .whereType<List>()
                .map((row) => DataRow(
                      cells: row
                          .map((value) => DataCell(SizedBox(
                              width: cellWidth,
                              child: MozeSelectableText(value?.toString() ?? '',
                                  maxLines: 2))))
                          .toList(),
                    ))
                .toList(),
          ),
        );
      case 'chart':
      case 'function':
      case 'calculator':
      case 'interactive':
        return widget.renderInteractive(_map(content['spec']));
      case 'opencode-go':
        return const MozeGoUsageCard(compact: false);
      case 'usage':
        return _usageBlock(board, block, content);
      case 'status':
        return _statusBlock(board, block, content);
      case 'kv':
        return _kvBlock(content);
      case 'progress':
        return _progressBlock(board, block, content);
      case 'task':
        final thread = content['threadId'];
        final status = content['status']?.toString() ?? '';
        return Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Text(_taskStatus(context, status)),
          if (content['output'] is String)
            widget.renderMarkdown(content['output'] as String),
          if (content['error'] is String)
            MozeSelectableText(content['error'] as String),
          if (thread is String && widget.onOpenThread != null)
            TextButton(
                onPressed: () => widget.onOpenThread
                    ?.call(content['botId'] as String?, thread),
                child: Text(_label(context, 'Open run', '打开运行记录'))),
        ]);
      default:
        return Text(_label(context, 'Unsupported board block.', '这个画板区块暂不支持。'));
    }
  }

  String _blockTimestampText(BuildContext context, Object? raw) {
    if (raw is num) {
      return _date(
          context, DateTime.fromMillisecondsSinceEpoch(raw.toInt()));
    }
    if (raw is String && raw.trim().isNotEmpty) {
      final parsed = DateTime.tryParse(raw.trim());
      return parsed != null ? _date(context, parsed) : raw.trim();
    }
    return '';
  }

  Future<void> _triggerDirectUsageRefresh(
      BoardData board, BoardData block, BoardData content) async {
    final blockId = _id(block);
    if (blockId.isEmpty || _refreshingBlocks.contains(blockId)) return;
    setState(() => _refreshingBlocks.add(blockId));
    try {
      final report = await PlanQuotaStore.shared.refresh(force: true);
      if (!mounted) return;
      final serviceHint = '${content['service'] ?? ''} ${block['title'] ?? ''}'.trim();
      final provider = matchUsageProvider(report, serviceHint);
      if (provider == null) {
        ScaffoldMessenger.of(context).showSnackBar(SnackBar(
            content: Text(_label(context,
                'No signed-in subscription account found for this card.',
                '没有找到该服务已登录的订阅账号，请先在引擎设置中登录。'))));
        return;
      }
      final zh = Localizations.localeOf(context)
          .languageCode
          .toLowerCase()
          .startsWith('zh');
      final newContent = buildDirectUsageContent(provider, content, zh: zh);
      final payload = <String, Object?>{
        ..._copyBlock(block, {'content': newContent}),
        if (block['version'] != null) 'expectedVersion': block['version'],
      };
      final res = _map(await _call('putBlock', {
        'boardId': _id(board),
        'blockId': blockId,
        'payload': payload,
      }));
      if (!mounted || _id(_selected ?? {}) != _id(board)) return;
      final savedBlock = _map(res['block']);
      final nextBlock = savedBlock.isNotEmpty
          ? savedBlock
          : <String, Object?>{...block, 'content': newContent};
      final currentBlocks = _rows(_selected?['blocks']);
      final nextBlocks = [
        for (final b in currentBlocks)
          if (_id(b) == blockId) nextBlock else b,
      ];
      setState(() {
        _selected = <String, Object?>{
          ..._selected!,
          if (res['revision'] is num) 'revision': res['revision'],
          'blocks': nextBlocks,
        };
      });
    } catch (error) {
      if (mounted) _notice(error);
    } finally {
      if (mounted) setState(() => _refreshingBlocks.remove(blockId));
    }
  }

  Future<void> _triggerBlockRefresh(
      BoardData board, BoardData block, String prompt) async {
    final id = _id(block);
    if (id.isEmpty || _refreshingBlocks.contains(id)) return;
    final threadCandidates = [
      block['sourceThreadId'],
      board['threadId'],
      widget.threadId,
    ];
    final targetThread = threadCandidates
        .map((v) => '${v ?? ''}'.trim())
        .firstWhere((v) => v.isNotEmpty, orElse: () => '');
    if (widget.onSendPrompt == null || targetThread.isEmpty) {
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(
        content: Text(_label(
          context,
          'No linked conversation is available to refresh this card.',
          '此卡片没有关联会话，暂时无法直接刷新。',
        )),
      ));
      return;
    }
    setState(() => _refreshingBlocks.add(id));
    try {
      await widget.onSendPrompt!(targetThread, prompt);
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(SnackBar(
          content: Text(_label(context, 'Refresh requested…', '已请求刷新…')),
        ));
      }
    } on PlatformException catch (error) {
      if (mounted) _notice(error);
    } catch (error) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(SnackBar(
          content: Text('$error'),
        ));
      }
    } finally {
      if (mounted) setState(() => _refreshingBlocks.remove(id));
    }
  }

  Widget _footerRow(
      BoardData board, BoardData block, BoardData content, String refreshPrompt,
      {bool usageCard = false}) {
    final tsText = _blockTimestampText(
        context, content['updatedAt'] ?? block['updatedAt']);
    final refreshing = _refreshingBlocks.contains(_id(block));
    if (tsText.isEmpty && refreshPrompt.isEmpty && !usageCard) {
      return const SizedBox.shrink();
    }
    return Padding(
      padding: const EdgeInsets.only(top: 4),
      child: Row(children: [
        Expanded(
          child: tsText.isNotEmpty
              ? Text(
                  '${_label(context, 'Updated', '更新于')} · $tsText',
                  style: Theme.of(context).textTheme.bodySmall,
                )
              : (usageCard
                  ? Text(_label(context, 'Direct API refresh', '接口直接刷新'),
                      style: Theme.of(context).textTheme.bodySmall)
                  : const SizedBox.shrink()),
        ),
        if (refreshPrompt.isNotEmpty || usageCard)
          IconButton(
            key: ValueKey('board-usage-refresh-${_id(block)}'),
            tooltip: usageCard
                ? _label(context, 'Refresh quota from API', '直接从接口刷新额度')
                : _label(context, 'Refresh card', '刷新卡片'),
            onPressed: refreshing
                ? null
                : (usageCard
                    ? () => _triggerDirectUsageRefresh(board, block, content)
                    : () => _triggerBlockRefresh(board, block, refreshPrompt)),
            icon: refreshing
                ? const Icon(Icons.hourglass_top)
                : const Icon(Icons.refresh),
          ),
      ]),
    );
  }

  Widget _pillChip(BuildContext context, String text,
      {Color? background, Color? foreground}) {
    final scheme = Theme.of(context).colorScheme;
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 2),
      decoration: ShapeDecoration(
        color: background ?? SurfaceLevel.block.colorOf(scheme),
        shape: AppShape.full,
      ),
      child: Text(
        text,
        style: Theme.of(context)
            .textTheme
            .labelSmall
            ?.copyWith(color: foreground ?? scheme.onSurfaceVariant),
      ),
    );
  }

  Widget _metricDeltaChip(BuildContext context, String delta, String trend) {
    final scheme = Theme.of(context).colorScheme;
    final (icon, fg, bg) = switch (trend) {
      'up' => (
          Icons.trending_up,
          scheme.onSuccessContainer,
          scheme.successContainer,
        ),
      'down' => (
          Icons.trending_down,
          scheme.error,
          scheme.errorContainer.withValues(alpha: 0.7),
        ),
      _ => (
          Icons.trending_flat,
          scheme.onSurfaceVariant,
          SurfaceLevel.inset.colorOf(scheme),
        ),
    };
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
      decoration:
          ShapeDecoration(color: bg, shape: AppShape.full),
      child: Row(mainAxisSize: MainAxisSize.min, children: [
        Icon(icon, size: 14, color: fg),
        const SizedBox(width: 4),
        Flexible(child: Text(delta,
            style: MozeStyle.time(context).copyWith(color: fg, fontWeight: FontWeight.w600))),
      ]),
    );
  }

  Widget _usageBlock(BoardData board, BoardData block, BoardData content) {
    final scheme = Theme.of(context).colorScheme;
    final service = '${content['service'] ?? block['title'] ?? ''}'.trim();
    final badge = '${content['badge'] ?? ''}'.trim();
    final status = '${content['status'] ?? ''}'.trim();
    final meters = _rows(content['meters']);
    final note = '${content['note'] ?? ''}'.trim();
    final refreshPrompt = '${content['refreshPrompt'] ?? ''}'.trim();

    final statusChip = switch (status) {
      'warning' => _pillChip(context, _label(context, 'Warning', '偏高'),
          background: scheme.warningContainer,
          foreground: scheme.onWarningContainer),
      'limit' => _pillChip(context, _label(context, 'Limit reached', '已达上限'),
          background: scheme.errorContainer,
          foreground: scheme.onErrorContainer),
      'stale' => _pillChip(context, _label(context, 'Stale', '非最新')),
      'error' => _pillChip(context, _label(context, 'Error', '异常'),
          background: scheme.errorContainer,
          foreground: scheme.onErrorContainer),
      _ => null,
    };

    return Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
      if (service.isNotEmpty || badge.isNotEmpty || statusChip != null)
        Padding(
          padding: const EdgeInsets.only(bottom: 10),
          child: Wrap(
            crossAxisAlignment: WrapCrossAlignment.center,
            spacing: 8,
            runSpacing: 4,
            children: [
              if (service.isNotEmpty)
                Text(service, style: Theme.of(context).textTheme.titleLarge),
              if (badge.isNotEmpty) _pillChip(context, badge),
              if (statusChip != null) statusChip,
            ],
          ),
        ),
      for (final meter in meters)
        _usageMeterRow(context, meter),
      if (note.isNotEmpty)
        Padding(
          padding: const EdgeInsets.only(bottom: 4),
          child: Text(note, style: Theme.of(context).textTheme.bodySmall),
        ),
      _footerRow(board, block, content, '', usageCard: true),
    ]);
  }

  Widget _usageMeterRow(BuildContext context, BoardData meter) {
    final scheme = Theme.of(context).colorScheme;
    final label = '${meter['label'] ?? ''}'.trim();
    final rawPercent = meter['percent'] as num?;
    final percent = rawPercent?.clamp(0, 100).toDouble();
    final usedText = '${meter['usedText'] ?? ''}'.trim();
    final resetsRaw = '${meter['resetsAt'] ?? ''}'.trim();
    final detail = '${meter['detail'] ?? ''}'.trim();
    final tone = '${meter['tone'] ?? ''}'.trim();

    final barColor = switch (tone) {
      'danger' => scheme.error,
      'warn' => scheme.warning,
      'good' => scheme.success,
      _ => percent != null && percent >= 95
          ? scheme.error
          : percent != null && percent >= 80
              ? scheme.warning
              : scheme.primary,
    };

    final rightText = usedText.isNotEmpty
        ? usedText
        : percent == null
            ? _label(context, 'Unavailable', '暂不可用')
            : percent >= 100
                ? _label(context, 'Limit reached', '已达上限')
                : _label(context, '${percent.round()}% used',
                    '已用 ${percent.round()}%');

    final parsedReset =
        resetsRaw.isNotEmpty ? DateTime.tryParse(resetsRaw) : null;
    final resetDisplay = parsedReset != null
        ? _date(context, parsedReset)
        : resetsRaw;

    return Padding(
      padding: const EdgeInsets.only(bottom: 14),
      child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Expanded(
            flex: 3,
            child: Text(label, maxLines: 2, overflow: TextOverflow.ellipsis),
          ),
          Flexible(
            flex: 2,
            child: Text(
              rightText,
              maxLines: 2,
              overflow: TextOverflow.ellipsis,
              textAlign: TextAlign.end,
            ),
          ),
        ]),
        const SizedBox(height: 5),
        if (percent == null)
          SizedBox(
            height: 4,
            child: DecoratedBox(
              decoration: BoxDecoration(
                color: SurfaceLevel.inset.colorOf(scheme),
                borderRadius: AppRadius.full,
              ),
            ),
          )
        else
          LinearProgressIndicator(
            value: percent / 100,
            color: barColor,
            backgroundColor: SurfaceLevel.inset.colorOf(scheme),
            borderRadius: AppRadius.full,
          ),
        if (resetDisplay.isNotEmpty)
          Padding(
            padding: const EdgeInsets.only(top: 5),
            child: Text(
              '${_label(context, 'Resets', '重置')} · $resetDisplay',
              style: Theme.of(context).textTheme.bodySmall,
            ),
          ),
        if (detail.isNotEmpty)
          Padding(
            padding: const EdgeInsets.only(top: 2),
            child: Text(
              detail,
              style: Theme.of(context).textTheme.bodySmall?.copyWith(
                    color: scheme.onSurfaceVariant,
                  ),
            ),
          ),
      ]),
    );
  }

  Widget _statusBlock(BoardData board, BoardData block, BoardData content) {
    final scheme = Theme.of(context).colorScheme;
    final summary = '${content['summary'] ?? ''}'.trim();
    final items = _rows(content['items']);
    final refreshPrompt = '${content['refreshPrompt'] ?? ''}'.trim();
    return Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
      if (summary.isNotEmpty)
        Padding(
          padding: const EdgeInsets.only(bottom: 8),
          child: Text(summary, style: Theme.of(context).textTheme.bodyMedium),
        ),
      for (final item in items)
        Padding(
          padding: const EdgeInsets.symmetric(vertical: 5),
          child: Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
            Padding(
              padding: const EdgeInsets.only(top: 5, right: 10),
              child: Container(
                width: 9,
                height: 9,
                decoration: BoxDecoration(
                  shape: BoxShape.circle,
                  color: switch ('${item['state'] ?? ''}') {
                    'ok' => scheme.success,
                    'warn' => scheme.warning,
                    'error' => scheme.error,
                    'idle' => scheme.primary,
                    _ => scheme.outline,
                  },
                ),
              ),
            ),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text('${item['label'] ?? ''}',
                      style: Theme.of(context).textTheme.bodyMedium),
                  if ('${item['detail'] ?? ''}'.trim().isNotEmpty)
                    Text('${item['detail']}'.trim(),
                        style: Theme.of(context).textTheme.bodySmall?.copyWith(
                              color: scheme.onSurfaceVariant,
                            )),
                ],
              ),
            ),
            if ('${item['value'] ?? ''}'.trim().isNotEmpty)
              Flexible(child: Padding(
                padding: const EdgeInsets.only(left: 8),
                child: _pillChip(context, '${item['value']}'.trim()),
              )),
          ]),
        ),
      _footerRow(board, block, content, refreshPrompt),
    ]);
  }

  Widget _kvBlock(BoardData content) {
    final scheme = Theme.of(context).colorScheme;
    final items = _rows(content['items']);
    final note = '${content['note'] ?? ''}'.trim();
    return Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
      for (final item in items)
        Padding(
          padding: const EdgeInsets.symmetric(vertical: 4),
          child: Row(crossAxisAlignment: CrossAxisAlignment.center, children: [
            Expanded(
              flex: 2,
              child: Text(
                '${item['label'] ?? ''}',
                style: Theme.of(context)
                    .textTheme
                    .bodySmall
                    ?.copyWith(color: scheme.onSurfaceVariant),
              ),
            ),
            const SizedBox(width: 8),
            Expanded(
              flex: 3,
              child: Align(
                alignment: Alignment.centerRight,
                child: Wrap(
                  alignment: WrapAlignment.end,
                  crossAxisAlignment: WrapCrossAlignment.center,
                  spacing: 6,
                  children: [
                    if ('${item['badge'] ?? ''}'.trim().isNotEmpty)
                      _pillChip(context, '${item['badge']}'.trim()),
                    MozeSelectableText('${item['value'] ?? ''}'),
                  ],
                ),
              ),
            ),
            if (item['copyable'] == true)
              IconButton(
                visualDensity: VisualDensity.compact,
                tooltip: _label(context, 'Copy', '复制'),
                icon: const Icon(Icons.copy_rounded, size: 16),
                onPressed: () {
                  unawaited(Clipboard.setData(
                      ClipboardData(text: '${item['value'] ?? ''}')));
                  ScaffoldMessenger.of(context).showSnackBar(SnackBar(
                    content: Text(_label(context, 'Copied', '已复制')),
                  ));
                },
              ),
          ]),
        ),
      if (note.isNotEmpty)
        Padding(
          padding: const EdgeInsets.only(top: 6),
          child: Text(note, style: Theme.of(context).textTheme.bodySmall),
        ),
    ]);
  }

  Widget _progressBlock(BoardData board, BoardData block, BoardData content) {
    final scheme = Theme.of(context).colorScheme;
    final steps = _rows(content['steps']);
    final summary = '${content['summary'] ?? ''}'.trim();
    final refreshPrompt = '${content['refreshPrompt'] ?? ''}'.trim();
    final explicitPct = content['percent'] as num?;
    final doneCount = steps.where((s) => s['state'] == 'done').length;
    final percent = (explicitPct?.toDouble() ??
            (steps.isEmpty ? 0.0 : doneCount * 100.0 / steps.length))
        .clamp(0.0, 100.0);

    return Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
      Row(children: [
        Expanded(
          child: Text(
            summary.isNotEmpty
                ? summary
                : _label(context, '$doneCount/${steps.length} done',
                    '已完成 $doneCount/${steps.length}'),
            style: Theme.of(context).textTheme.bodyMedium,
          ),
        ),
        Text('${percent.round()}%',
            style: Theme.of(context).textTheme.labelMedium),
      ]),
      const SizedBox(height: 6),
      LinearProgressIndicator(
        value: percent / 100,
        backgroundColor: SurfaceLevel.inset.colorOf(scheme),
        borderRadius: AppRadius.full,
      ),
      const SizedBox(height: 10),
      for (final step in steps)
        Padding(
          padding: const EdgeInsets.symmetric(vertical: 4),
          child: Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
            Padding(
              padding: const EdgeInsets.only(top: 1, right: 8),
              child: switch ('${step['state'] ?? ''}') {
                'done' => Icon(Icons.check_circle,
                    size: 18, color: scheme.success),
                'active' =>
                  Icon(Icons.play_circle_outline, size: 18, color: scheme.primary),
                'blocked' =>
                  Icon(Icons.error_outline, size: 18, color: scheme.error),
                'skipped' => Icon(Icons.skip_next,
                    size: 18, color: scheme.onSurfaceVariant),
                _ => Icon(Icons.radio_button_unchecked,
                    size: 18, color: scheme.onSurfaceVariant),
              },
            ),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    '${step['label'] ?? ''}',
                    style: Theme.of(context).textTheme.bodyMedium?.copyWith(
                          color: step['state'] == 'skipped'
                              ? scheme.onSurfaceVariant
                              : null,
                          decoration: step['state'] == 'skipped'
                              ? TextDecoration.lineThrough
                              : null,
                        ),
                  ),
                  if ('${step['detail'] ?? ''}'.trim().isNotEmpty)
                    Text('${step['detail']}'.trim(),
                        style: Theme.of(context).textTheme.bodySmall?.copyWith(
                              color: scheme.onSurfaceVariant,
                            )),
                ],
              ),
            ),
          ]),
        ),
      _footerRow(board, block, content, refreshPrompt),
    ]);
  }

  @override
  Widget build(BuildContext context) {
    final header = _header(_selected);
    final body = _body(_selected);
    // An embedded page is a tab body, not a route: back from a board it shows
    // returns to the list instead of leaving the app.
    final inBoard = widget.embedded &&
        TickerMode.valuesOf(context).enabled &&
        (_selected != null || _deleted);
    void leaveBoard() {
      if (!mounted || !inBoard) return;
      if (_deleted) {
        unawaited(_leaveDeleted());
      } else {
        unawaited(_goToList());
      }
    }
    return PopScope(
      canPop: !inBoard,
      onPopInvokedWithResult: (didPop, _) {
        if (!didPop) leaveBoard();
      },
      child: MozePredictiveBackLevel(
        enabled: inBoard,
        identity: (_selected == null ? null : _id(_selected!), _deleted),
        onBack: leaveBoard,
        child: Scaffold(
          appBar: widget.embedded ? null : header as PreferredSizeWidget,
          body: widget.embedded
              ? Column(children: [header, Expanded(child: body)])
              : body,
        ),
      ),
    );
  }
}

String _taskStatus(BuildContext context, String status) => switch (status) {
      'queued' => _label(context, 'Queued', '排队中'),
      'running' => _label(context, 'Running', '运行中'),
      'completed' => _label(context, 'Completed', '已完成'),
      'cancelled' => _label(context, 'Stopped', '已停止'),
      'failed' => _label(context, 'Failed', '失败'),
      'missed' => _label(context, 'Missed', '已错过'),
      'waiting' => _label(context, 'Waiting', '等待中'),
      _ => status,
    };

class _BoardFile extends StatefulWidget {
  const _BoardFile(
      {required this.args,
      required this.mime,
      required this.onError,
      super.key});

  final BoardData args;
  final String mime;
  final ValueChanged<Object> onError;

  @override
  State<_BoardFile> createState() => _BoardFileState();
}

class _BoardFileState extends State<_BoardFile> {
  Uint8List? _preview;
  bool _loading = false;

  Future<void> _open({bool thumb = false, bool download = false}) async {
    if (_loading) return;
    setState(() => _loading = true);
    try {
      if (thumb) {
        final image =
            await _board.invokeMethod<Uint8List>('thumbnail', widget.args);
        if (mounted) setState(() => _preview = image);
      } else if (download) {
        final saved =
            await _board.invokeMethod<bool>('saveAttachment', widget.args);
        if (mounted && saved == true) {
          ScaffoldMessenger.of(context).showSnackBar(SnackBar(
              content: Text(
            _label(context, 'Saved to Downloads/Moze', '已保存到 下载/Moze'),
          )));
        }
      } else {
        await _board.invokeMethod<void>('openAttachment', {
          ...widget.args,
          'language': Localizations.localeOf(context).languageCode,
        });
      }
    } catch (error) {
      if (mounted) widget.onError(error);
    } finally {
      if (mounted) setState(() => _loading = false);
    }
  }

  @override
  Widget build(BuildContext context) => Column(children: [
        ListTile(
          contentPadding: EdgeInsets.zero,
          leading: const Icon(Icons.attach_file),
          title: Text(
            '${widget.args['name'] ?? ''}',
            maxLines: 2,
            overflow: TextOverflow.ellipsis,
          ),
          onTap: _loading ? null : _open,
          trailing: _loading
              ? const SizedBox(
                  width: 22,
                  height: 22,
                  child: CircularProgressIndicator(strokeWidth: 2))
              : PopupMenuButton<String>(
                  popUpAnimationStyle: MozeMotion.style(context),
                  tooltip: _label(context, 'Attachment options', '附件选项'),
                  onSelected: (action) => _open(
                      thumb: action == 'preview',
                      download: action == 'download'),
                  itemBuilder: (context) => [
                    if ((widget.mime.startsWith('image/') ||
                            widget.mime == 'application/pdf') &&
                        _preview == null)
                      PopupMenuItem(
                          value: 'preview',
                          child: Text(_label(context, 'Preview', '预览'))),
                    PopupMenuItem(
                        value: 'download',
                        child: Text(_label(context, 'Download', '下载'))),
                  ],
                ),
        ),
        if (_preview case final preview?)
          InkWell(
              onTap: _open,
              child: Image.memory(preview, height: 180, fit: BoxFit.contain)),
      ]);
}

class MozeGoUsageStore {
  MozeGoUsageStore._();

  static final shared = MozeGoUsageStore._();
  final ValueNotifier<BoardData> value = ValueNotifier<BoardData>({});
  bool _loading = false;
  int _users = 0;
  int _retries = 0;
  Timer? _poll;
  Timer? _retry;

  void attach() {
    _users++;
    if (_users == 1) {
      unawaited(load());
      _poll = Timer.periodic(const Duration(minutes: 1), (_) => load());
    }
  }

  void detach() {
    _users = (_users - 1).clamp(0, 1 << 20);
    if (_users == 0) {
      _poll?.cancel();
      _poll = null;
      _retry?.cancel();
      _retry = null;
    }
  }

  Future<void> load({bool force = false}) async {
    if (_loading) return;
    _loading = true;
    _retry?.cancel();
    value.value = {...value.value, '_loading': true};
    try {
      value.value = {
        ...await _call('getUsage', {'refresh': force}),
        '_loading': true
      };
      _retries = 0;
    } catch (error) {
      final previous = value.value;
      value.value = {
        ...previous,
        'status': previous['usage'] is Map ? 'stale' : 'unavailable',
        if (error is PlatformException && error.message?.isNotEmpty == true)
          'error': error.message,
        '_loading': true,
      };
      // Home draws before the local server finishes starting; look again rather
      // than leaving the card on its first connection failure.
      final message = error is PlatformException ? error.message ?? '' : '';
      if (_isConnectionText(message) && _retries < 15) {
        _retries++;
        _retry = Timer(Duration(milliseconds: 1200 + _retries * 300), () {
          unawaited(load());
        });
      }
    } finally {
      _loading = false;
      value.value = {...value.value, '_loading': false};
    }
  }
}

class MozeGoUsageCard extends StatefulWidget {
  const MozeGoUsageCard({this.compact = true, super.key});

  final bool compact;

  @override
  State<MozeGoUsageCard> createState() => _MozeGoUsageCardState();
}

class _MozeGoUsageCardState extends State<MozeGoUsageCard> {
  final _store = MozeGoUsageStore.shared;

  @override
  void initState() {
    super.initState();
    _store.attach();
  }

  @override
  void dispose() {
    _store.detach();
    super.dispose();
  }

  String _time(BuildContext context, num timestamp) =>
      _date(context, DateTime.fromMillisecondsSinceEpoch(timestamp.toInt()));

  Widget _meter(BuildContext context, String name, BoardData value,
      {required bool showReset}) {
    final rawPercent = value['percent'] as num?;
    final percent = rawPercent?.clamp(0, 100).toDouble();
    final reset = DateTime.tryParse('${value['resetsAt'] ?? ''}');
    return Padding(
      padding: EdgeInsets.only(bottom: widget.compact ? 8 : 14),
      child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Expanded(
            flex: 3,
            child: Text(name, maxLines: 2, overflow: TextOverflow.ellipsis),
          ),
          Flexible(
            flex: 2,
            child: Text(
              percent == null
                  ? _label(context, 'Unavailable', '暂不可用')
                  : percent >= 100
                      ? _label(context, 'Limit reached', '已达上限')
                      : _label(context, '${percent.round()}% used',
                          '已用 ${percent.round()}%'),
              maxLines: 2,
              overflow: TextOverflow.ellipsis,
              textAlign: TextAlign.end,
            ),
          ),
        ]),
        const SizedBox(height: 5),
        if (percent == null)
          SizedBox(
            height: 4,
            child: DecoratedBox(
              decoration: BoxDecoration(
                color: SurfaceLevel.inset.colorOf(Theme.of(context).colorScheme),
                borderRadius: AppRadius.full,
              ),
            ),
          )
        else
          LinearProgressIndicator(value: percent / 100),
        if (showReset && reset != null)
          Padding(
            padding: const EdgeInsets.only(top: 5),
            child: Text(
              '${_label(context, 'Resets', '重置')} · ${_date(context, reset)}',
              style: Theme.of(context).textTheme.bodySmall,
            ),
          ),
      ]),
    );
  }

  void _showDetails() {
    showModalBottomSheet<void>(
      sheetAnimationStyle: MozeMotion.sheetStyle(context),
      context: context,
      showDragHandle: true,
      isScrollControlled: true,
      builder: (_) => SafeArea(
        child: Padding(
          padding: const EdgeInsets.fromLTRB(_pageMargin, 4, _pageMargin, 24),
          child: const MozeGoUsageCard(compact: false),
        ),
      ),
    );
  }

  Widget _body(BuildContext context, BoardData snapshot) {
    final usage = _map(snapshot['usage']);
    final checked = snapshot['checkedAt'] as num?;
    final status = '${snapshot['status'] ?? ''}';
    final loading = snapshot['_loading'] == true;
    return Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
      if (widget.compact)
        Row(children: [
          const Icon(Icons.bolt, size: 18),
          const SizedBox(width: 8),
          Expanded(
              child: Text('OpenCode Go',
                  style: Theme.of(context).textTheme.titleSmall)),
          TextButton(
              onPressed: _showDetails,
              child: Text(_label(context, 'Details', '详情'))),
        ])
      else
        Text('OpenCode Go', style: Theme.of(context).textTheme.titleLarge),
      if (usage.isNotEmpty) ...[
        _meter(
            context, _label(context, '5 hours', '5 小时'), _map(usage['rolling']),
            showReset: !widget.compact),
        _meter(
            context, _label(context, 'This week', '本周'), _map(usage['weekly']),
            showReset: !widget.compact),
        _meter(context, _label(context, 'This month', '本月'),
            _map(usage['monthly']),
            showReset: !widget.compact),
      ],
      if (status == 'stale')
        Text(_label(context, 'Offline · showing saved usage', '离线 · 显示上次额度'),
            style: Theme.of(context).textTheme.bodySmall),
      if (status == 'unconfigured')
        Text(_label(context, 'Not configured', '尚未配置'),
            style: Theme.of(context).textTheme.bodySmall),
      if (status == 'unavailable' || status.isEmpty && usage.isEmpty)
        Text(_label(context, 'Usage is temporarily unavailable.', '额度暂时不可用。'),
            style: Theme.of(context).textTheme.bodySmall),
      if (snapshot['error'] is String)
        Text(
            _localizedError(
                context,
                _boardErrorText(
                    context,
                    PlatformException(
                        code: 'moze_board', message: '${snapshot['error']}'),
                    '${snapshot['error']}'),
                '${snapshot['error']}'),
            style: Theme.of(context).textTheme.bodySmall),
      Row(children: [
        Expanded(
            child: checked == null
                ? const SizedBox.shrink()
                : Text(
                    '${_label(context, 'Updated', '更新于')} · ${_time(context, checked)}',
                    style: Theme.of(context).textTheme.bodySmall)),
        IconButton(
          tooltip: _label(context, 'Refresh usage', '刷新额度'),
          onPressed: loading ? null : () => _store.load(force: true),
          icon: loading
              ? const Icon(Icons.hourglass_top)
              : const Icon(Icons.refresh),
        ),
      ]),
    ]);
  }

  @override
  Widget build(BuildContext context) => ValueListenableBuilder<BoardData>(
        valueListenable: _store.value,
        builder: (context, snapshot, _) {
          final content = _body(context, snapshot);
          if (!widget.compact) return content;
          return Card(
            child: Padding(
              padding: const EdgeInsets.fromLTRB(_pageMargin, 8, 8, 4),
              child: content,
            ),
          );
        },
      );
}
