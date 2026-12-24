// Moze 0.8.2 (802) 第三批②：空档任务的直达执行步骤面。
//
// 不是独立任务库、也不是装饰页：只承载用户刚点开的那一条真实 TimeFitCandidate，
// 读取并写回 801 的 moze_timefit_v1_<workspace> 暂存账本，完成时走真实事项完成回调。
import 'dart:async';

import 'package:material_ui/material_ui.dart';

import '../v070/v070_ui_common.dart';
import '../v081/delta_models_801.dart';
import '../v081/delta_panels_801.dart';

class TimeFitWorkSessionPage extends StatefulWidget {
  const TimeFitWorkSessionPage({
    super.key,
    required this.candidate,
    required this.workspaceScope,
    required this.nowMs,
    this.onCompleteCandidate,
    this.onOpenSource,
  });

  final TimeFitCandidate candidate;
  final String workspaceScope;
  final int Function() nowMs;
  final Future<bool> Function(TimeFitCandidate candidate)? onCompleteCandidate;
  final ValueChanged<BuildContext>? onOpenSource;

  @override
  State<TimeFitWorkSessionPage> createState() => _TimeFitWorkSessionPageState();
}

class _TimeFitWorkSessionPageState extends State<TimeFitWorkSessionPage> {
  late final TextEditingController _stepCtrl;
  late final TextEditingController _remainCtrl;
  late final TextEditingController _anchorCtrl;
  TimeFitPauseRecord? _loadedPaused;
  bool _loading = true;
  bool _busy = false;
  String? _error;

  @override
  void initState() {
    super.initState();
    final c = widget.candidate;
    _stepCtrl = TextEditingController(
        text: c.detail.trim().isEmpty ? c.title : c.detail.trim());
    _remainCtrl = TextEditingController(text: '${c.estimateMinutes ?? 15}');
    _anchorCtrl =
        TextEditingController(text: c.sourceRef ?? c.threadId ?? c.id);
    unawaited(_restorePaused());
  }

  Future<void> _restorePaused() async {
    final list = await mozeReadTimeFitPaused(widget.workspaceScope);
    if (!mounted) return;
    TimeFitPauseRecord? found;
    for (final r in list) {
      if (r.itemId == widget.candidate.id) {
        found = r;
        break;
      }
    }
    setState(() {
      _loading = false;
      _loadedPaused = found;
      if (found != null) {
        if (found.currentStep.trim().isNotEmpty)
          _stepCtrl.text = found.currentStep;
        if (found.remainingMinutes != null && found.remainingMinutes! > 0) {
          _remainCtrl.text = '${found.remainingMinutes}';
        }
        if (found.sourceAnchor != null &&
            found.sourceAnchor!.trim().isNotEmpty) {
          _anchorCtrl.text = found.sourceAnchor!.trim();
        }
      }
    });
  }

  @override
  void dispose() {
    _stepCtrl.dispose();
    _remainCtrl.dispose();
    _anchorCtrl.dispose();
    super.dispose();
  }

  Future<void> _pauseAndReturn() async {
    if (_busy) return;
    final step = _stepCtrl.text.trim();
    if (step.isEmpty) {
      setState(() => _error = '请填写当前步骤，方便回来时接着做。');
      return;
    }
    final remain = int.tryParse(_remainCtrl.text.trim()) ??
        widget.candidate.estimateMinutes ??
        15;
    if (remain < 1 || remain > 240) {
      setState(() => _error = '剩余估时请填写 1–240 分钟。');
      return;
    }
    setState(() {
      _busy = true;
      _error = null;
    });
    final c = widget.candidate;
    final anchor = _anchorCtrl.text.trim().isNotEmpty
        ? _anchorCtrl.text.trim()
        : (c.sourceRef ?? c.id);
    await mozeSaveTimeFitPausedRecord(
      widget.workspaceScope,
      TimeFitPauseRecord(
        itemId: c.id,
        title: c.title,
        note: '继续上次 · $step',
        pausedAtMs: widget.nowMs(),
        currentStep: step,
        sourceAnchor: anchor,
        remainingMinutes: remain,
      ),
    );
    if (!mounted) return;
    Navigator.of(context).pop('paused');
  }

  Future<void> _complete() async {
    final cb = widget.onCompleteCandidate;
    if (cb == null || _busy) return;
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      final ok = await cb(widget.candidate);
      if (!mounted) return;
      if (ok) {
        await mozeRemoveTimeFitPaused(
            widget.workspaceScope, widget.candidate.id);
        if (!mounted) return;
        Navigator.of(context).pop('completed');
      } else {
        setState(() {
          _busy = false;
          _error = '未能确认完成，原事项与暂停进度保持原样。';
        });
      }
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _busy = false;
        _error = '完成失败：$e';
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final c = widget.candidate;
    final p = _loadedPaused;
    final stale = p != null && mozeTimeFitPauseIsStale(p, widget.nowMs());
    return MozeV070PageScaffold(
      title: '接着做 · ${c.title}',
      child: SingleChildScrollView(
        padding: const EdgeInsets.fromLTRB(16, 8, 16, 24),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            if (!c.available)
              Padding(
                padding: const EdgeInsets.only(bottom: 10),
                child: Text(
                  '来源当前暂不可用：${c.unavailableReason ?? '离线或权限变化'}。你仍可编辑进度，或先保留稍后继续。',
                  key: const ValueKey('timefit-work-unavailable'),
                  style: TextStyle(color: scheme.error, fontSize: 13),
                ),
              ),
            if (stale)
              Padding(
                padding: const EdgeInsets.only(bottom: 10),
                child: Text(
                  '上次暂停已超过 72 小时，请核对当前步骤与剩余估时是否仍准确。',
                  key: const ValueKey('timefit-work-stale-notice'),
                  style: TextStyle(color: scheme.tertiary, fontSize: 13),
                ),
              ),
            Text(c.title,
                style: Theme.of(context).textTheme.titleMedium?.copyWith(
                      fontWeight: FontWeight.w700,
                      color: scheme.onSurface,
                    )),
            if (c.materials != null && c.materials!.trim().isNotEmpty) ...[
              const SizedBox(height: 4),
              Text('依据/材料：${c.materials!.trim()}',
                  style: TextStyle(
                      fontSize: 12.5, color: scheme.onSurfaceVariant)),
            ],
            const SizedBox(height: 12),
            TextField(
              key: const ValueKey('timefit-work-step-input'),
              controller: _stepCtrl,
              maxLines: 2,
              minLines: 1,
              decoration: const InputDecoration(
                labelText: '当前步骤',
                hintText: '接下来具体做哪一步',
                border: OutlineInputBorder(),
              ),
            ),
            const SizedBox(height: 12),
            TextField(
              key: const ValueKey('timefit-work-remain-input'),
              controller: _remainCtrl,
              keyboardType: TextInputType.number,
              decoration: const InputDecoration(
                labelText: '剩余估时（分钟）',
                border: OutlineInputBorder(),
              ),
            ),
            const SizedBox(height: 12),
            TextField(
              key: const ValueKey('timefit-work-anchor-input'),
              controller: _anchorCtrl,
              decoration: const InputDecoration(
                labelText: '定位锚点（文件/段落/事项标识）',
                border: OutlineInputBorder(),
              ),
            ),
            if (_loading)
              const Padding(
                padding: EdgeInsets.only(top: 8),
                child: Text('正在核对本机已存进度…', style: TextStyle(fontSize: 12)),
              ),
            if (_error != null) ...[
              const SizedBox(height: 10),
              Text(_error!,
                  key: const ValueKey('timefit-work-error'),
                  style: TextStyle(color: scheme.error, fontSize: 12.5)),
            ],
            const SizedBox(height: 18),
            Wrap(
              spacing: 10,
              runSpacing: 8,
              children: [
                FilledButton.icon(
                  key: const ValueKey('timefit-work-pause-return'),
                  onPressed: _busy ? null : _pauseAndReturn,
                  icon: const Icon(Icons.pause_circle_outline, size: 18),
                  label: const Text('暂停并返回'),
                ),
                if (widget.onCompleteCandidate != null)
                  FilledButton.tonalIcon(
                    key: const ValueKey('timefit-work-complete'),
                    onPressed: _busy ? null : _complete,
                    icon: const Icon(Icons.check_circle_outline, size: 18),
                    label: const Text('完成'),
                  ),
              ],
            ),
            if (widget.onOpenSource != null) ...[
              const SizedBox(height: 8),
              Align(
                alignment: Alignment.centerLeft,
                child: TextButton.icon(
                  key: const ValueKey('timefit-work-open-source'),
                  onPressed: () => widget.onOpenSource?.call(context),
                  icon: const Icon(Icons.open_in_new, size: 16),
                  label: const Text('在日程中查看原事项详情'),
                ),
              ),
            ],
            const SizedBox(height: 6),
            Text(
              '暂停只保存当前步骤、锚点和剩余估时，不会把任务标成完成；完成后暂停记录自动清除。',
              style: TextStyle(fontSize: 12, color: scheme.onSurfaceVariant),
            ),
          ],
        ),
      ),
    );
  }
}
