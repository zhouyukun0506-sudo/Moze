import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';
import 'moze_selectable_text.dart';
import 'core/moze_diagnostics_log.dart';

class FusionTile extends StatelessWidget {
  const FusionTile(
      {super.key,
      required this.supported,
      required this.busy,
      required this.fusion,
      this.usage,
      this.onReload,
      this.onSaved,
      required this.onSave});

  final bool supported;
  final bool busy;
  final Map<String, Object?> fusion;
  final String? usage;
  final Future<Map<String, Object?>> Function()? onReload;
  final VoidCallback? onSaved;
  final Future<void> Function(Map<String, Object?> change) onSave;

  @override
  Widget build(BuildContext context) {
    final zh = Localizations.localeOf(context).languageCode == 'zh';
    final enabled = fusion['enabled'] == true;
    final status = !supported
        ? (zh ? '请选择 OpenCode 模型' : 'Select an OpenCode model')
        : busy
            ? (zh ? '会话空闲时可修改' : 'Available when idle')
            : fusion['pending'] == true
                ? (zh ? '下轮重建' : 'Rebuild next turn')
                : enabled
                    ? (zh ? '已开启' : 'On')
                    : (zh ? '已关闭' : 'Off');
    return ListTile(
      leading: const Icon(Icons.layers_outlined),
      title: Text(zh ? '融合模式' : 'Fusion mode'),
      subtitle: Text('Freehand × OpenCode · $status', maxLines: 2),
      trailing: const Icon(Icons.chevron_right),
      enabled: !busy && (supported || enabled),
      onTap: () async {
        final save = await showDialog<bool>(
          barrierDismissible: false,
          context: context,
          builder: (_) => _FusionEditor(tile: this),
        );
        if (save == true && context.mounted) onSaved?.call();
      },
    );
  }
}

class _FusionEditor extends StatefulWidget {
  const _FusionEditor({required this.tile});

  final FusionTile tile;

  @override
  State<_FusionEditor> createState() => _FusionEditorState();
}

class _FusionEditorState extends State<_FusionEditor> {
  static const _limit = 2000;
  late int _revision = widget.tile.fusion['revision'] as int? ?? 0;
  late bool _baseEnabled = widget.tile.fusion['enabled'] == true;
  late String _baseNote = widget.tile.fusion['note'] as String? ?? '';
  late bool _active = _baseEnabled;
  late final _controller = TextEditingController(text: _baseNote);
  ({int revision, bool? enabled, String note})? _conflict;
  bool _saving = false;
  String? _error;
  String? _previousDraft;
  bool _copied = false;
  bool get _zh => Localizations.localeOf(context).languageCode == 'zh';
  String get _draft => _controller.text.trim();

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  void _rebase(String note) {
    final latest = _conflict!;
    // Only carry edits the user actually made. Rebase untouched fields on
    // the latest snapshot even when the other field changed on both ends.
    setState(() {
      _previousDraft = _draft != _baseNote && _controller.text != note
          ? _controller.text
          : null;
      _copied = false;
      if (_active == _baseEnabled) _active = latest.enabled ?? _active;
      _baseEnabled = latest.enabled ?? _baseEnabled;
      _baseNote = latest.note;
      _revision = latest.revision;
      _conflict = null;
      _error = null;
      if (_controller.text != note) {
        _controller.value = TextEditingValue(
            text: note,
            selection: TextSelection.collapsed(offset: note.length));
      }
    });
  }

  Future<void> _save() async {
    if (_saving || _conflict != null || _draft.length > _limit) return;
    if (_active == _baseEnabled && _draft == _baseNote) {
      Navigator.pop(
          context, _revision != (widget.tile.fusion['revision'] ?? 0));
      return;
    }
    setState(() {
      _saving = true;
      _error = null;
    });
    try {
      await widget.tile.onSave({
        'enabled': _active,
        'note': _draft,
        'revision': _revision,
      });
      if (mounted) Navigator.pop(context, true);
    } catch (error) {
      if (!mounted) return;
      Map<String, Object?>? latest;
      try {
        latest = await widget.tile.onReload?.call();
      } catch (e, st) {
          // Keep the draft and original revision if the refresh also failed.
          mozeLog.warn('fusion_tile', 'caught exception in fusion_tile.call', e, st);
        }
      if (!mounted) return;
      final revision = latest?['revision'];
      final enabled = latest?['enabled'];
      final note = latest?['note'];
      // A delayed/cache-only read must never roll back optimistic locking.
      if (revision is int && revision > _revision && note is String) {
        if (enabled == _active && note == _draft) {
          // Acknowledgement lost, but the saved state is already correct.
          Navigator.pop(context, true);
          return;
        }
        setState(() {
          _saving = false;
          _previousDraft = null;
          _conflict = (
            revision: revision,
            enabled: enabled is bool ? enabled : null,
            note: note
          );
        });
      } else {
        setState(() {
          _saving = false;
          _error = (error is PlatformException ? error.message : null) ??
              (_zh ? '保存失败，请重试。' : 'Could not save. Try again.');
        });
      }
    }
  }

  Future<void> _copyDraft() async {
    try {
      final text = _controller.text;
      await Clipboard.setData(ClipboardData(text: text));
      if (mounted && _conflict != null && _controller.text == text) {
        setState(() {
          _error = null;
          _copied = true;
        });
      }
    } on PlatformException {
      if (mounted) {
        setState(() => _error =
            _zh ? '复制失败，请手动选择文本。' : 'Copy failed. Select the text manually.');
      }
    }
  }

  Widget _compare() {
    final latest = _conflict!;
    final bothEdited = _draft != _baseNote &&
        latest.note != _baseNote &&
        latest.note != _draft;
    final combined = '${latest.note}\n\n$_draft';
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        const Divider(),
        Text(
            [
              _zh ? '另一端的最新摘要' : 'Latest saved summary',
              'v${latest.revision}',
              if (latest.enabled != null)
                latest.enabled! ? (_zh ? '已开启' : 'On') : (_zh ? '已关闭' : 'Off'),
            ].join(' · '),
            style: Theme.of(context).textTheme.titleSmall),
        MozeSelectableText(
            latest.note.isEmpty ? (_zh ? '（空）' : '(empty)') : latest.note),
        Wrap(children: [
          TextButton(
              onPressed: _copyDraft,
              child: Text(_copied
                  ? (_zh ? '已复制' : 'Copied')
                  : (_zh ? '复制我的草稿' : 'Copy my draft'))),
          if (bothEdited) ...[
            TextButton(
                onPressed: () => _rebase(latest.note),
                child: Text(_zh ? '采用另一端摘要' : 'Use saved summary')),
            if (_draft.isNotEmpty &&
                latest.note.isNotEmpty &&
                combined.length <= _limit)
              TextButton(
                  onPressed: () => _rebase(combined),
                  child: Text(_zh ? '把草稿附在后面' : 'Append my draft')),
          ],
          TextButton(
            onPressed: () =>
                _rebase(_draft == _baseNote ? latest.note : _controller.text),
            child: Text(_zh
                ? '以最新版本为基础继续编辑'
                : 'Continue editing against latest version'),
          ),
        ]),
      ],
    );
  }

  @override
  Widget build(BuildContext context) {
    final zh = _zh;
    // The runtime validates UTF-16 code units, not grapheme clusters.
    final tooLong = _draft.length > _limit;
    return PopScope(
      canPop: !_saving,
      child: AlertDialog(
        title: Text(zh ? '融合模式' : 'Fusion mode'),
        content: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              SwitchListTile(
                contentPadding: EdgeInsets.zero,
                title: Text(zh ? '仅此会话' : 'This conversation only'),
                value: _active,
                onChanged: !_saving && (widget.tile.supported || _active)
                    ? (v) => setState(() => _active = v)
                    : null,
              ),
              if (_conflict == null)
                Text(zh
                    ? 'Freehand 整理上下文，OpenCode 负责执行。修改后下轮重建，保留原始消息和审批设置。'
                    : 'Freehand manages context and OpenCode runs the task. Changes rebuild the next turn and keep messages and approvals.')
              else
                Text(zh
                    ? '另一端已修改，草稿已保留。'
                    : 'Saved elsewhere. Your draft is preserved.'),
              const SizedBox(height: 16),
              TextFormField(
                controller: _controller,
                readOnly: _saving,
                minLines: 2,
                maxLines: 5,
                onChanged: (_) => setState(() {
                  _copied = false;
                  _previousDraft = null;
                }),
                decoration: InputDecoration(
                  labelText: zh ? '工作摘要（可选）' : 'Working summary (optional)',
                  counterText: '${_draft.length}/$_limit',
                  errorText: tooLong
                      ? (zh ? '摘要过长，请缩短后保存。' : 'Shorten the summary to save.')
                      : null,
                  border: const OutlineInputBorder(),
                ),
              ),
              Text([
                'v$_revision',
                if (widget.tile.usage != null) widget.tile.usage!
              ].join(' · ')),
              if (_previousDraft != null)
                TextButton(
                  onPressed: _saving
                      ? null
                      : () => setState(() {
                            _controller.text = _previousDraft!;
                            _previousDraft = null;
                          }),
                  child: Text(zh ? '恢复我的草稿' : 'Restore my draft'),
                ),
              if (_error != null)
                Text(_error!,
                    style:
                        TextStyle(color: Theme.of(context).colorScheme.error)),
              if (_conflict != null) _compare(),
            ],
          ),
        ),
        actions: [
          TextButton(
            onPressed: _saving ? null : () => Navigator.pop(context, false),
            child: Text(zh ? '取消' : 'Cancel'),
          ),
          FilledButton(
            onPressed: _saving || _conflict != null || tooLong ? null : _save,
            child: Text(
                _saving ? (zh ? '保存中…' : 'Saving…') : (zh ? '保存' : 'Save')),
          ),
        ],
      ),
    );
  }
}
