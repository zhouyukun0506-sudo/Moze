import 'package:material_ui/material_ui.dart';

import '../v070/v070_schedule_view.dart';
import '../v070/v070_ui_common.dart';
import 'action_draft_model_803.dart';
import 'action_draft_store_803.dart';
import 'action_draft_widgets_803.dart' show actionDraftZh, showAndRunActionDraftPreview;

/// 803 行动草案步骤续做页：暂停保存步骤序号、锚点与未提交表单字段；
/// 重启后恢复到原步骤与草稿字段；过期/撤权时不提供一键继续。
class ActionDraftSessionPage extends StatefulWidget {
  const ActionDraftSessionPage({
    super.key,
    required this.draftId,
    this.store,
    this.sourceAvailable = true,
    this.nowMs,
  });

  final String draftId;
  final ActionDraftStore? store;
  final bool sourceAvailable;
  final int Function()? nowMs;

  @override
  State<ActionDraftSessionPage> createState() => _ActionDraftSessionPageState();
}

class _ActionDraftSessionPageState extends State<ActionDraftSessionPage> {
  ActionDraftStore get _store => widget.store ?? ActionDraftStore.shared;
  late final TextEditingController _noteCtrl;
  late final TextEditingController _remainCtrl;
  late final TextEditingController _anchorCtrl;
  bool _busy = false;
  String? _notice;

  int get _now => widget.nowMs?.call() ?? DateTime.now().millisecondsSinceEpoch;

  @override
  void initState() {
    super.initState();
    final d = _store.get(widget.draftId);
    _noteCtrl = TextEditingController(
        text: d?.stepFormDraft['note_${d.currentStepIndex}'] ?? '');
    _remainCtrl =
        TextEditingController(text: '${d?.remainingMinutes ?? 15}');
    _anchorCtrl = TextEditingController(text: d?.stepAnchor ?? '');
    unawaitedLoad();
  }

  void unawaitedLoad() {
    _store.ensureLoaded().then((_) {
      if (!mounted) return;
      final d = _store.get(widget.draftId);
      if (d == null) return;
      setState(() {
        if (_noteCtrl.text.isEmpty) {
          _noteCtrl.text = d.stepFormDraft['note_${d.currentStepIndex}'] ?? '';
        }
        if (_anchorCtrl.text.isEmpty) {
          _anchorCtrl.text = d.stepAnchor;
        }
        if (_remainCtrl.text == '15' && d.remainingMinutes != 15) {
          _remainCtrl.text = '${d.remainingMinutes}';
        }
      });
    });
  }

  @override
  void dispose() {
    _noteCtrl.dispose();
    _remainCtrl.dispose();
    _anchorCtrl.dispose();
    super.dispose();
  }

  Future<void> _saveStepPosition(int stepIndex) async {
    final d = _store.get(widget.draftId);
    if (d == null || _busy) return;
    final form = Map<String, String>.from(d.stepFormDraft);
    form['note_${d.currentStepIndex}'] = _noteCtrl.text;
    final idx = stepIndex.clamp(0, d.stepCount - 1).toInt();
    final nextItem = d.items[idx];
    final nextDigest =
        carryFingerprintOf('${nextItem.title}|${_anchorCtrl.text.trim()}');
    await _store.persistDraftUpdate(d.copyWith(
      currentStepIndex: idx,
      stepAnchor: _anchorCtrl.text.trim(),
      stepDigest: nextDigest,
      stepFormDraft: form,
    ));
    if (!mounted) return;
    setState(() {
      _noteCtrl.text = form['note_$idx'] ?? '';
    });
  }

  Future<void> _pauseAndReturn() async {
    if (_busy) return;
    final d = _store.get(widget.draftId);
    if (d == null) return;
    setState(() => _busy = true);
    final form = Map<String, String>.from(d.stepFormDraft);
    form['note_${d.currentStepIndex}'] = _noteCtrl.text;
    final anchor = _anchorCtrl.text.trim().isNotEmpty
        ? _anchorCtrl.text.trim()
        : (d.sourceMessageId ?? d.draftId);
    await _store.pauseDraft(
      d.draftId,
      currentStepIndex: d.currentStepIndex,
      remainingMinutes: int.tryParse(_remainCtrl.text.trim()) ?? d.remainingMinutes,
      stepAnchor: anchor,
      stepOffset: d.stepOffset,
      stepDigest: carryFingerprintOf('${d.items.isNotEmpty ? d.items[d.currentStepIndex.clamp(0, d.items.length - 1).toInt()].title : d.title}|$anchor'),
      stepFormDraft: form,
    );
    if (!mounted) return;
    Navigator.of(context).pop('paused');
  }

  Future<void> _executeRemaining() async {
    final d = _store.get(widget.draftId);
    if (d == null || _busy) return;
    final block = mozeActionDraftResumeBlock(
      d,
      currentWorkspaceId: d.workspaceId,
      nowMs: _now,
      sourceAvailable: widget.sourceAvailable,
    );
    if (block != null) {
      setState(() => _notice = actionDraftResumeBlockLabel(block));
      return;
    }
    setState(() {
      _busy = true;
      _notice = null;
    });
    final form = Map<String, String>.from(d.stepFormDraft);
    form['note_${d.currentStepIndex}'] = _noteCtrl.text;
    await _store.persistDraftUpdate(d.copyWith(stepFormDraft: form));
    final ids = <String>{
      for (final it in d.items)
        if (it.selected && it.conflictReason == null) it.id,
    };
    final res = await _store.executeDraft(
      d.draftId,
      selectedItemIds: ids,
      currentWorkspaceId: d.workspaceId,
    );
    if (!mounted) return;
    setState(() {
      _busy = false;
      _notice = res.message;
    });
  }

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final zh = actionDraftZh(context);
    return ListenableBuilder(
      listenable: _store,
      builder: (context, _) {
        final d = _store.get(widget.draftId);
        if (d == null) {
          return MozeV070PageScaffold(
            title: zh ? '继续行动' : 'Resume action',
            child: const Center(child: Text('草案不存在或已清理')),
          );
        }
        final block = mozeActionDraftResumeBlock(
          d,
          currentWorkspaceId: d.workspaceId,
          nowMs: _now,
          sourceAvailable: widget.sourceAvailable,
        );
        final blocked = block != null && block != ActionResumeBlock.finished;
        final stepIdx = d.currentStepIndex.clamp(0, d.stepCount - 1).toInt();
        final currentItem =
            d.items.isNotEmpty ? d.items[stepIdx] : null;
        return MozeV070PageScaffold(
          title: '${zh ? '接着做' : 'Resume'} · ${d.title}',
          child: SingleChildScrollView(
            key: const ValueKey('action-draft-session-scroll'),
            padding: const EdgeInsets.fromLTRB(16, 8, 16, 24),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                if (blocked)
                  Container(
                    key: const ValueKey('action-draft-session-blocked-notice'),
                    margin: const EdgeInsets.only(bottom: 12),
                    padding: const EdgeInsets.all(10),
                    decoration: BoxDecoration(
                      color: scheme.errorContainer.withValues(alpha: 0.4),
                      borderRadius: BorderRadius.circular(8),
                    ),
                    child: Text(actionDraftResumeBlockLabel(block),
                        style: TextStyle(fontSize: 13, color: scheme.onErrorContainer)),
                  ),
                Text('当前进度：第 ${stepIdx + 1}/${d.stepCount} 步 · 剩余约 ${d.remainingMinutes} 分钟',
                    key: const ValueKey('action-draft-session-step-label'),
                    style: Theme.of(context).textTheme.titleSmall
                        ?.copyWith(fontWeight: FontWeight.w700)),
                const SizedBox(height: 8),
                if (currentItem != null)
                  Text('本步事项（${actionDraftItemKindLabel(currentItem.kind)}）：${currentItem.title}',
                      style: TextStyle(fontSize: 13.5, color: scheme.onSurface)),
                if (d.sourceRevoked || !widget.sourceAvailable && d.sourceMessageId != null)
                  Padding(
                    padding: const EdgeInsets.only(top: 6),
                    child: Text('来源已不可访问，摘录不再展示；已确认的结果与下方进度不受影响。',
                        style: TextStyle(fontSize: 12, color: scheme.outline)),
                  ),
                const SizedBox(height: 12),
                TextField(
                  key: const ValueKey('action-draft-session-note'),
                  controller: _noteCtrl,
                  maxLines: 2,
                  minLines: 1,
                  decoration: InputDecoration(
                    labelText: zh ? '这一步的进度笔记（未提交草稿）' : 'Step note (unsaved draft)',
                    border: const OutlineInputBorder(),
                    isDense: true,
                  ),
                ),
                const SizedBox(height: 10),
                TextField(
                  key: const ValueKey('action-draft-session-remain'),
                  controller: _remainCtrl,
                  keyboardType: TextInputType.number,
                  decoration: InputDecoration(
                    labelText: zh ? '剩余估时（分钟，可修改）' : 'Remaining minutes',
                    border: const OutlineInputBorder(),
                    isDense: true,
                  ),
                ),
                const SizedBox(height: 10),
                TextField(
                  key: const ValueKey('action-draft-session-anchor'),
                  controller: _anchorCtrl,
                  decoration: InputDecoration(
                    labelText: zh ? '定位锚点（段落/文件/事项标识）' : 'Anchor',
                    border: const OutlineInputBorder(),
                    isDense: true,
                  ),
                ),
                if (_notice != null) ...[
                  const SizedBox(height: 10),
                  Text(_notice!,
                      key: const ValueKey('action-draft-session-result-notice'),
                      style: TextStyle(fontSize: 12.5, color: scheme.primary)),
                ],
                const SizedBox(height: 14),
                Wrap(
                  spacing: 8,
                  runSpacing: 8,
                  children: [
                    if (!blocked && block != ActionResumeBlock.finished)
                      FilledButton.icon(
                        key: const ValueKey('action-draft-session-resume-primary'),
                        onPressed: _busy ? null : _executeRemaining,
                        icon: const Icon(Icons.play_arrow_rounded, size: 18),
                        label: const Text('继续执行剩余项'),
                      ),
                    if (blocked)
                      OutlinedButton.icon(
                        key: const ValueKey('action-draft-session-open-preview'),
                        onPressed: _busy
                            ? null
                            : () => showAndRunActionDraftPreview(
                                  context,
                                  draft: d,
                                  store: _store,
                                ),
                        icon: const Icon(Icons.fact_check_outlined, size: 18),
                        label: const Text('核对后重新确认'),
                      ),
                    OutlinedButton.icon(
                      key: const ValueKey('action-draft-session-save'),
                      onPressed: _busy ? null : () => _saveStepPosition(stepIdx),
                      icon: const Icon(Icons.save_outlined, size: 18),
                      label: const Text('保存进度'),
                    ),
                    if (stepIdx > 0)
                      TextButton(
                        key: const ValueKey('action-draft-session-prev-step'),
                        onPressed: _busy ? null : () => _saveStepPosition(stepIdx - 1),
                        child: const Text('上一步'),
                      ),
                    if (stepIdx < d.stepCount - 1)
                      TextButton(
                        key: const ValueKey('action-draft-session-next-step'),
                        onPressed: _busy ? null : () => _saveStepPosition(stepIdx + 1),
                        child: const Text('下一步'),
                      ),
                  ],
                ),
                if (block != ActionResumeBlock.finished) ...[
                  const SizedBox(height: 10),
                  Wrap(
                    spacing: 8,
                    runSpacing: 8,
                    children: [
                      TextButton.icon(
                        key: const ValueKey('action-draft-session-pause'),
                        onPressed: _busy ? null : _pauseAndReturn,
                        icon: const Icon(Icons.pause_circle_outline, size: 18),
                        label: const Text('暂停并返回'),
                      ),
                      TextButton(
                        key: const ValueKey('action-draft-session-abandon'),
                        onPressed: _busy
                            ? null
                            : () async {
                                await _store.abandonPause(d.draftId);
                                if (context.mounted) Navigator.of(context).pop('abandoned');
                              },
                        child: const Text('放弃此暂停'),
                      ),
                      TextButton(
                        onPressed: () => Navigator.of(context).push(MaterialPageRoute<void>(
                          builder: (_) => MozeV070SchedulePage(
                            workspaceScope: d.workspaceId,
                            focusTodoId: d.completedItems.isNotEmpty
                                ? d.completedItems.first.targetId
                                : null,
                          ),
                        )),
                        child: const Text('查看待处理详情'),
                      ),
                    ],
                  ),
                ],
                const SizedBox(height: 10),
                Text('暂停只保存步骤、锚点、剩余估时与当前未提交笔记，不自动执行；完成后此暂停自动清除。',
                    style: TextStyle(fontSize: 12, color: scheme.onSurfaceVariant)),
              ],
            ),
          ),
        );
      },
    );
  }
}
