part of 'moze_desktop_tools.dart';

typedef MozeReviewLine = ({
  int? oldLine,
  int? newLine,
  String mark,
  String text
});

/// Bounded line diff. Exact common edges first, then LCS within a small
/// changed region. A very large rewrite falls back to whole-block +/- lines;
/// it never allocates the product of two unbounded source file lengths.
List<MozeReviewLine> mozeReviewDiff(String original, String current,
    {bool fullContext = false}) {
  final a = original.isEmpty ? <String>[] : original.split('\n');
  final b = current.isEmpty ? <String>[] : current.split('\n');
  var prefix = 0, suffix = 0;
  while (prefix < a.length && prefix < b.length && a[prefix] == b[prefix]) {
    prefix++;
  }
  while (suffix < a.length - prefix &&
      suffix < b.length - prefix &&
      a[a.length - 1 - suffix] == b[b.length - 1 - suffix]) {
    suffix++;
  }
  final na = a.length - prefix - suffix, nb = b.length - prefix - suffix;
  final out = <MozeReviewLine>[];
  if (na == 0 && nb == 0) {
    return List.generate(a.length,
        (i) => (oldLine: i + 1, newLine: i + 1, mark: ' ', text: a[i]));
  }
  for (var i = !fullContext && prefix > 3 ? prefix - 3 : 0; i < prefix; i++) {
    out.add((oldLine: i + 1, newLine: i + 1, mark: ' ', text: a[i]));
  }
  final fine = na > 0 && nb > 0 && na + nb <= 1600 && na * nb <= 160000;
  final table = fine
      ? List.generate(na + 1, (_) => List<int>.filled(nb + 1, 0))
      : const <List<int>>[];
  if (fine) {
    for (var i = na - 1; i >= 0; i--) {
      for (var j = nb - 1; j >= 0; j--) {
        final down = table[i + 1][j], right = table[i][j + 1];
        table[i][j] = a[prefix + i] == b[prefix + j]
            ? 1 + table[i + 1][j + 1]
            : (down >= right ? down : right);
      }
    }
  }
  var i = 0, j = 0;
  while (i < na || j < nb) {
    if (fine && i < na && j < nb && a[prefix + i] == b[prefix + j]) {
      out.add((
        oldLine: prefix + i + 1,
        newLine: prefix + j + 1,
        mark: ' ',
        text: a[prefix + i]
      ));
      i++;
      j++;
    } else if (i < na &&
        (!fine || j == nb || table[i + 1][j] >= table[i][j + 1])) {
      out.add((
        oldLine: prefix + i + 1,
        newLine: null,
        mark: '-',
        text: a[prefix + i]
      ));
      i++;
    } else {
      out.add((
        oldLine: null,
        newLine: prefix + j + 1,
        mark: '+',
        text: b[prefix + j]
      ));
      j++;
    }
  }
  for (var edge = 0; edge < suffix && (fullContext || edge < 3); edge++) {
    out.add((
      oldLine: a.length - suffix + edge + 1,
      newLine: b.length - suffix + edge + 1,
      mark: ' ',
      text: a[a.length - suffix + edge]
    ));
  }
  return out;
}

class _DirectoryReview extends StatefulWidget {
  const _DirectoryReview({required this.onClose, super.key});
  final VoidCallback onClose;
  @override
  State<_DirectoryReview> createState() => _DirectoryReviewState();
}

class _DirectoryReviewState extends State<_DirectoryReview>
    with WidgetsBindingObserver {
  final _text = TextEditingController();
  Timer? _timer;
  String? _binding, _error;
  String _folder = '';
  List<Map<String, Object?>> _entries = const [];
  List<MozeReviewLine> _lines = const [];
  Map<String, Object?>? _view;
  bool _busy = false, _limited = false, _editing = false, _hidden = false;
  bool get _dirty => _editing && _text.text != _view?['after'];

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _timer = Timer.periodic(const Duration(seconds: 5), (_) {
      if (mounted &&
          !_hidden &&
          _binding != null &&
          !_busy &&
          _view == null &&
          _error == null) {
        unawaited(_scan(passive: true));
      }
    });
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    _hidden = state != AppLifecycleState.resumed &&
        state != AppLifecycleState.inactive;
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _timer?.cancel();
    _text.dispose();
    if (_binding != null) unawaited(_release(_binding!));
    super.dispose();
  }

  Future<void> _release(String token) async {
    try {
      await _command('release', {'binding': token});
    } catch (e, st) {
          mozeLog.warn('moze_directory_review', 'caught exception in moze_directory_review._command', e, st);
        }
  }

  Future<bool> allowClose() async {
    if (_busy) return false;
    if (!_dirty) return true;
    return await showDialog<bool>(
            context: context,
            builder: (context) => AlertDialog(
                    title: Text(
                        mozeT(context, 'Discard unsaved edits?', '放弃未保存的编辑？')),
                    actions: [
                      TextButton(
                          onPressed: () => Navigator.pop(context, false),
                          child: Text(mozeT(context, 'Keep editing', '继续编辑'))),
                      TextButton(
                          onPressed: () => Navigator.pop(context, true),
                          child: Text(mozeT(context, 'Discard', '放弃'))),
                    ])) ??
        false;
  }

  void _failure(Object e) {
    if (!mounted) return;
    setState(() => _error = e is PlatformException &&
            e.code == 'directory_review'
        ? e.message
        : mozeT(context, 'Could not access the selected files.', '无法访问所选文件。'));
  }

  Future<void> _scan({bool choose = false, bool passive = false}) async {
    if (_busy ||
        (!choose && _binding == null) ||
        (choose && !await allowClose()) ||
        !mounted) {
      return;
    }
    if (passive) {
      _busy = true;
    } else {
      setState(() {
        _busy = true;
        _error = null;
      });
    }
    try {
      final raw = choose
          ? await _command('choose')
          : await _command('refresh', {'binding': _binding});
      if (raw == null) return;
      if (raw is! Map ||
          raw['binding'] is! String ||
          raw['files'] is! List ||
          raw['name'] is! String) {
        throw const FormatException();
      }
      final token = raw['binding'] as String;
      if (!mounted) {
        if (choose) await _release(token);
        return;
      }
      if (!choose && token != _binding) return;
      final rows = (raw['files'] as List)
          .map((e) => Map<String, Object?>.from(e as Map))
          .toList();
      int rank(Map<String, Object?> r) => switch (r['state']) {
            'modified' || 'added' || 'deleted' || 'renamed' => 0,
            'unavailable' => 1,
            _ => 2,
          };
      rows.sort((a, b) {
        final order = rank(a).compareTo(rank(b));
        return order != 0
            ? order
            : (a['path'] as String).compareTo(b['path'] as String);
      });
      if (passive &&
          _limited == (raw['limited'] == true) &&
          rows.length == _entries.length &&
          rows.asMap().entries.every((e) =>
              e.value['id'] == _entries[e.key]['id'] &&
              e.value['path'] == _entries[e.key]['path'] &&
              e.value['state'] == _entries[e.key]['state'])) {
        return;
      }
      setState(() {
        _binding = token;
        _folder = raw['name'] as String;
        _entries = rows;
        _limited = raw['limited'] == true;
        _view = null;
        _lines = const [];
        _error = null;
      });
    } catch (e) {
      _failure(e);
    } finally {
      if (mounted) {
        if (passive) {
          _busy = false;
        } else {
          setState(() => _busy = false);
        }
      }
    }
  }

  Future<void> _preview(String id) async {
    if (_busy || _binding == null || !await allowClose() || !mounted) return;
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      final raw = await _command('preview', {'binding': _binding, 'id': id});
      if (!mounted) return;
      if (raw is! Map ||
          raw['id'] != id ||
          raw['review'] is! String ||
          raw['before'] is! String ||
          raw['after'] is! String ||
          raw['path'] is! String) {
        throw const FormatException();
      }
      final before = raw['before'] as String, after = raw['after'] as String;
      final lines = mozeReviewDiff(before, after, fullContext: true);
      setState(() {
        _view = Map<String, Object?>.from(raw);
        _lines = lines;
        _editing = false;
        _text.text = after;
      });
    } catch (e) {
      _failure(e);
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _apply({required bool revert}) async {
    final view = _view;
    if (_busy || view == null || _binding == null || (revert && _editing)) {
      return;
    }
    if (!revert &&
        (utf8.encode(_text.text).length > 256 * 1024 ||
            _text.text.contains('\u0000'))) {
      _notice(context, 'Use UTF-8 text up to 256 KiB.',
          '请使用不超过 256 KiB 的 UTF-8 文本。');
      return;
    }
    setState(() {
      _busy = true;
      _error = null;
    });
    var saved = false;
    try {
      saved = await _command(revert ? 'revert' : 'save', {
            'binding': _binding,
            'id': view['id'],
            'review': view['review'],
            if (!revert) 'edited': _text.text,
          }) ==
          true;
    } catch (e) {
      _failure(e);
    } finally {
      if (mounted) setState(() => _busy = false);
    }
    if (!saved || !mounted) return;
    setState(() => _editing = false);
    _notice(
        context,
        revert ? 'Original contents restored.' : 'Saved to the local folder.',
        revert ? '已回退到绑定时的内容。' : '已写入本机目录。');
    await _preview(view['id'] as String);
  }

  Future<void> _back() async {
    if (!await allowClose() || !mounted) return;
    if (_editing) {
      setState(() {
        _editing = false;
        _text.text = _view?['after'] as String? ?? '';
      });
    } else {
      setState(() {
        _view = null;
        _lines = const [];
        _text.clear();
      });
      await _scan();
    }
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context), color = theme.colorScheme;
    final view = _view;
    final changed = _entries.where((e) =>
        const {'modified', 'added', 'deleted', 'renamed'}.contains(e['state'])).length;
    final header = view?['path'] as String? ??
        (_binding == null ? mozeT(context, 'Folder changes', '目录改动') : _folder);
    Widget button(IconData icon, String en, String zh, VoidCallback action) =>
        IconButton(
            tooltip: mozeT(context, en, zh),
            onPressed: _busy ? null : action,
            icon: AppIcon(icon, size: 18));
    return Column(children: [
      Padding(
          padding: const EdgeInsetsDirectional.only(start: 8, end: 4),
          child: Row(children: [
            if (view != null)
              button(Icons.arrow_back, 'Back', '返回', () => unawaited(_back())),
            Expanded(
                child: Tooltip(
                    message: header,
                    child: Text(header,
                        style: MozeStyle.title(context),
                        overflow: TextOverflow.ellipsis,
                        maxLines: 1))),
            if (view != null && !_editing) ...[
              button(Icons.refresh, 'Refresh preview', '刷新预览',
                  () => unawaited(_preview(view['id'] as String))),
              button(Icons.edit_outlined, 'Edit this file', '编辑文件',
                  () => setState(() => _editing = true)),
            ] else if (view != null) ...[
              button(Icons.save_outlined, 'Review and save', '确认写入',
                  () => unawaited(_apply(revert: false))),
            ] else if (_binding != null) ...[
              button(Icons.refresh, 'Refresh', '刷新', () => unawaited(_scan())),
              button(Icons.folder_open, 'Bind another folder', '重新绑定目录',
                  () => unawaited(_scan(choose: true))),
            ],
            button(Icons.close, 'Close comparison', '关闭对照区', widget.onClose),
          ])),
      if (_busy)
        const LinearProgressIndicator(minHeight: 2)
      else
        MozeStyle.divider(context),
      if (_error != null)
        Padding(
            padding: const EdgeInsets.all(10),
            child: Text(_error!,
                style:
                    theme.textTheme.bodySmall?.copyWith(color: color.error))),
      Expanded(
          child: _binding == null
              ? Center(
                  child: SingleChildScrollView(
                      padding: const EdgeInsets.all(16),
                      child: Column(mainAxisSize: MainAxisSize.min, children: [
                        OutlinedButton.icon(
                            onPressed: _busy
                                ? null
                                : () => unawaited(_scan(choose: true)),
                            icon: const AppIcon(Icons.folder_open, size: 18),
                            label: Text(
                                mozeT(context, 'Choose folder…', '选择目录…'))),
                        const SizedBox(height: 10),
                        Text(
                            mozeT(
                                context,
                                'Compare existing source and text files locally. Closing the pane clears the baseline.',
                                '本机对比绑定时已有的源码和文本。关闭面板即清除基线。'),
                            style: MozeStyle.metadata(context),
                            textAlign: TextAlign.center),
                      ])))
              : view == null
                  ? ListView.builder(
                      itemCount: _entries.length + 1,
                      itemBuilder: (context, index) {
                        if (index == 0) {
                          return Padding(
                              padding: const EdgeInsets.all(12),
                              child: Text(
                                  mozeT(
                                      context,
                                      '$changed changed · ${_entries.length} tracked${_limited ? " (limit reached)" : ""}',
                                      '$changed 项改动 · 跟踪 ${_entries.length} 个文件${_limited ? "（已达上限）" : ""}'),
                                  style: MozeStyle.metadata(context)));
                        }
                        final row = _entries[index - 1], state = row['state'];
                        return ListTile(
                            dense: true,
                            enabled: (state == 'clean' || state == 'modified') && !_busy,
                            leading: AppIcon(
                                state == 'modified'
                                    ? Icons.edit_outlined
                                    : state == 'clean'
                                        ? Icons.description_outlined
                                        : Icons.link_off,
                                size: 17,
                                color: state == 'modified'
                                    ? color.primary
                                    : color.onSurfaceVariant),
                            title: Text(row['path'] as String,
                                maxLines: 2, overflow: TextOverflow.ellipsis),
                            subtitle: switch (state) {
                              'added' => Text(mozeT(context, 'New · rebind to review', '新增 · 重新绑定后可编辑')),
                              'deleted' => Text(mozeT(context, 'Deleted', '已删除')),
                              'renamed' => Text(mozeT(context, 'Renamed · rebind to review', '已改名 · 重新绑定后可编辑')),
                              'unavailable' => Text(mozeT(context, 'Unavailable or inaccessible', '无法访问或读取')),
                              _ => null,
                            },
                            onTap: () =>
                                unawaited(_preview(row['id'] as String)));
                      })
                  : _editing
                      ? Padding(
                          padding: const EdgeInsets.all(10),
                          child: TextField(
                              controller: _text,
                              readOnly: _busy,
                              expands: true,
                              minLines: null,
                              maxLines: null,
                              style: const TextStyle(
                                  fontFamily: 'monospace',
                                  fontSize: 13,
                                  height: 1.45),
                              textAlignVertical: TextAlignVertical.top,
                              autocorrect: false,
                              enableSuggestions: false,
                              decoration: const InputDecoration(
                                  border: InputBorder.none)))
                      : _lines.isEmpty
                          ? Center(
                              child: Text(mozeT(context, 'Empty file', '空文件')))
                          : MozeReviewBody(
                              lines: _lines,
                              changed: view['before'] != view['after'],
                              onRevert: _busy
                                  ? null
                                  : () => unawaited(_apply(revert: true)))),
    ]);
  }
}

/// Keeps the full, bounded native preview for exact line numbers. Only rows
/// in view allocate widgets. Folding is a presentation operation, not a change
/// to the reviewed bytes or the receipt used by the native restore prompt.
class MozeReviewBody extends StatefulWidget {
  const MozeReviewBody({
    required this.lines,
    required this.changed,
    required this.onRevert,
    super.key,
  });
  final List<MozeReviewLine> lines;
  final bool changed;
  final VoidCallback? onRevert;
  @override
  State<MozeReviewBody> createState() => _MozeReviewBodyState();
}

class _MozeReviewBodyState extends State<MozeReviewBody> {
  final _folds = <int, int>{};
  final _expanded = <int>{};
  final _rows = <int>[];
  int _added = 0, _removed = 0;

  @override
  void initState() {
    super.initState();
    _index();
  }

  @override
  void didUpdateWidget(MozeReviewBody oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (!identical(widget.lines, oldWidget.lines)) _index();
  }

  void _index() {
    _folds.clear();
    _expanded.clear();
    _added = _removed = 0;
    final lines = widget.lines;
    var i = 0;
    while (i < lines.length) {
      if (lines[i].mark != ' ') {
        if (lines[i].mark == '+') {
          _added++;
        } else {
          _removed++;
        }
        i++;
        continue;
      }
      final start = i;
      while (i < lines.length && lines[i].mark == ' ') {
        i++;
      }
      // Keep three lines adjacent to each change. An unchanged file has
      // no hunks to separate, so its ordinary full-file viewer stays intact.
      final left = start == 0 ? 0 : start + 3;
      final right = i == lines.length ? i : i - 3;
      if (widget.changed && right - left > 2) _folds[left] = right;
    }
    _project();
  }

  void _project() {
    _rows.clear();
    var i = 0;
    for (final fold in _folds.entries) {
      while (i < fold.key) {
        _rows.add(i++);
      }
      _rows.add(~fold.key);
      if (!_expanded.contains(fold.key)) i = fold.value;
    }
    while (i < widget.lines.length) {
      _rows.add(i++);
    }
  }

  Widget _toggle(int start) {
    final open = _expanded.contains(start);
    final n = _folds[start]! - start;
    return Align(
      alignment: AlignmentDirectional.centerStart,
      child: TextButton.icon(
        key: ValueKey('review-fold-$start'),
        style: TextButton.styleFrom(minimumSize: const Size(44, 44)),
        onPressed: () => setState(() {
          if (!_expanded.add(start)) _expanded.remove(start);
          _project();
        }),
        icon: AppIcon(open ? Icons.unfold_less : Icons.unfold_more, size: 17),
        label: Text(open
            ? mozeT(context, 'Hide $n unchanged lines', '收起 $n 行未修改内容')
            : mozeT(context, 'Show $n unchanged lines', '展开 $n 行未修改内容')),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final color = Theme.of(context).colorScheme;
    final number = MozeStyle.time(context)
        .copyWith(fontFamily: 'monospace', fontSize: 12, height: 1.5);
    final digitCount = widget.lines.length.toString().length;
    final em = MediaQuery.textScalerOf(context).scale(12);
    final gutter = (digitCount + 1) * em * .68;
    Widget column(int? value) => SizedBox(
          width: gutter,
          child: Text(value?.toString() ?? '',
              style: number, maxLines: 1, textAlign: TextAlign.end),
        );
    return Column(children: [
      // The banner sits above the diff. A native-save acknowledgement
      // can occupy the bottom edge and must never block the next action.
      if (widget.changed) ...[
        Padding(
          padding: const EdgeInsets.symmetric(
              horizontal: MozeStyle.inset, vertical: 4),
          child: Row(children: [
            Expanded(
                child: Wrap(spacing: MozeStyle.gap, children: [
              Text('+$_added',
                  style: number.copyWith(
                      color: color.primary, fontWeight: FontWeight.w600)),
              Text('−$_removed',
                  style: number.copyWith(
                      color: color.error, fontWeight: FontWeight.w600)),
            ])),
            Flexible(
              flex: 2,
              child: Tooltip(
                message:
                    mozeT(context, 'Revert to the bound version', '回退到绑定时'),
                child: TextButton.icon(
                  onPressed: widget.onRevert,
                  style: TextButton.styleFrom(
                      foregroundColor: color.error,
                      minimumSize: const Size(44, 44),
                      shape: AppShape.sm),
                  icon: const AppIcon(Icons.restore, size: 18),
                  label: Text(mozeT(context, 'Restore…', '确认回退…')),
                ),
              ),
            ),
          ]),
        ),
        MozeStyle.divider(context),
      ],
      Expanded(
          child: ListView.builder(
        padding: const EdgeInsets.symmetric(vertical: MozeStyle.gap),
        itemCount: _rows.length,
        itemBuilder: (context, index) {
          final i = _rows[index];
          if (i < 0) return _toggle(~i);
          final line = widget.lines[i];
          final changed = line.mark != ' ';
          final tint = line.mark == '+' ? color.primary : color.error;
          return ColoredBox(
              color: changed ? tint.withValues(alpha: .11) : Colors.transparent,
              child: Padding(
                padding: const EdgeInsets.symmetric(
                    horizontal: MozeStyle.gap, vertical: 2),
                child: Row(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      column(line.oldLine),
                      column(line.newLine),
                      SizedBox(
                          width: em * 1.45,
                          child: Text(line.mark,
                              textAlign: TextAlign.center,
                              style: number.copyWith(
                                  color: tint, fontWeight: FontWeight.w700))),
                      Expanded(
                          child: MozeSelectableText(line.text,
                              style: TextStyle(
                                  fontFamily: 'monospace',
                                  fontSize: 13,
                                  height: 1.4,
                                  color: color.onSurface))),
                    ]),
              ));
        },
      )),
    ]);
  }
}
