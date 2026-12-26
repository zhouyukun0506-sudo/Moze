// Moze 0.7.0 F1 / U04: one shared intake preview for Android shares, chat
// attachments, camera photos, Mac drops/paste and explicit file picks.
import 'dart:async';
import 'dart:io';
import 'dart:ui' as ui;

import 'package:fl_clash/ui/surface.dart';
import 'package:material_ui/material_ui.dart';

import 'action_schedule_700.dart';
import 'intake_merge_080.dart';
import 'assistant_store_700.dart';
import 'followup_watch_700.dart';
import 'island_shell_700.dart';
import 'v070_delegation_page.dart';
import 'v070_followups_page.dart';
import 'v070_intake.dart';
import 'v070_platform.dart';
import 'v070_ui_common.dart';
import '../../app/moze_error_boundary.dart';

class MozeV070DisplayedAttachment {
  const MozeV070DisplayedAttachment({
    this.path = '',
    this.sha256 = '',
    this.sourceUri = '',
    this.displaysNameText = true,
  });

  final String path;
  final String sha256;
  final String sourceUri;
  final bool displaysNameText;

  bool matchesFile(MozeV070FileContent file) {
    final fileSha = file.sha256.trim().toLowerCase();
    final mySha = sha256.trim().toLowerCase();
    if (fileSha.isNotEmpty && mySha.isNotEmpty) {
      return fileSha == mySha;
    }
    final filePath = _normalizePath(file.path);
    final myPath = _normalizePath(path);
    if (filePath.isNotEmpty && myPath.isNotEmpty) {
      return filePath == myPath;
    }
    final fileUri = (file.sourceUri ?? '').trim();
    final myUri = sourceUri.trim();
    if (fileUri.isNotEmpty && myUri.isNotEmpty) {
      return fileUri == myUri;
    }
    return false;
  }

  static String _normalizePath(String raw) {
    final trimmed = raw.trim();
    if (trimmed.isEmpty) return '';
    return trimmed.replaceAll('\\', '/');
  }
}

class MozeV070IntakeQueue extends StatefulWidget {
  const MozeV070IntakeQueue({
    super.key,
    required this.workspaceScope,
    this.onOpenSchedule,
    this.maxVisible = 3,
    this.suppressAutoExpand = false,
    this.displayedAttachments = const [],
    this.defaultCollapsedFor,
    this.scrollableBody = true,
  });

  final String workspaceScope;
  final VoidCallback? onOpenSchedule;
  final int maxVisible;

  /// When another surface owns focus (continuous voice or a pending
  /// confirmation), queued shares start collapsed but remain one tap away.
  final bool suppressAutoExpand;

  /// Attachments already shown with their names in the parent composer strip.
  /// Used only at the display layer to avoid repeating the same file's name.
  final List<MozeV070DisplayedAttachment> displayedAttachments;

  /// Items matching this predicate still analyze locally on arrival, but stay
  /// collapsed into a compact action row until the person expands them.
  final bool Function(MozeV070Intake intake)? defaultCollapsedFor;

  /// Whether expanded card bodies wrap themselves in an internal scrollable.
  /// Set false when the parent already scrolls the queue (e.g. ChatComposerLayout).
  final bool scrollableBody;

  @override
  State<MozeV070IntakeQueue> createState() => _MozeV070IntakeQueueState();
}

class _MozeV070IntakeQueueState extends State<MozeV070IntakeQueue> {
  final _controller = MozeV070IntakeController.shared;
  final _islands = MozeV070IslandCoordinator.shared;
  final Set<String> _knownIds = <String>{};

  String _idFor(String eventId) => 'intake:${widget.workspaceScope}:$eventId';
  String get _prefix => 'intake:${widget.workspaceScope}:';

  bool _isDefaultCollapsed(MozeV070Intake intake) =>
      widget.defaultCollapsedFor?.call(intake) ?? false;

  void _autoOpen(String eventId) {
    _islands.request(_idFor(eventId), takeFocus: false);
  }

  @override
  void initState() {
    super.initState();
    _controller.addListener(_changed);
    _islands.addListener(_coordinatorChanged);
    // A share delivered before this chat mounted is still new to the person:
    // expand the newest pending item instead of requiring another tap.
    final initial = _controller.pendingFor(widget.workspaceScope);
    _knownIds
      ..clear()
      ..addAll(initial.map((e) => e.eventId));
    final autoTarget =
        initial.where((i) => !_isDefaultCollapsed(i)).lastOrNull;
    if (autoTarget != null && !widget.suppressAutoExpand) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (!mounted) return;
        final current = _controller
            .pendingFor(widget.workspaceScope)
            .where((i) => i.eventId == autoTarget.eventId)
            .firstOrNull;
        if (current != null && !_isDefaultCollapsed(current)) {
          _autoOpen(current.eventId);
        }
      });
    }
  }

  @override
  void didUpdateWidget(covariant MozeV070IntakeQueue oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.workspaceScope != widget.workspaceScope) {
      final initial = _controller.pendingFor(widget.workspaceScope);
      _knownIds
        ..clear()
        ..addAll(initial.map((e) => e.eventId));
      final autoTarget =
          initial.where((i) => !_isDefaultCollapsed(i)).lastOrNull;
      if (autoTarget != null && !widget.suppressAutoExpand) {
        WidgetsBinding.instance.addPostFrameCallback((_) {
          if (!mounted) return;
          final current = _controller
              .pendingFor(widget.workspaceScope)
              .where((i) => i.eventId == autoTarget.eventId)
              .firstOrNull;
          if (current != null && !_isDefaultCollapsed(current)) {
            _autoOpen(current.eventId);
          }
        });
      }
    } else if (!oldWidget.suppressAutoExpand && widget.suppressAutoExpand) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) _islands.closePrefix(_prefix);
      });
    } else if (oldWidget.suppressAutoExpand &&
        !widget.suppressAutoExpand &&
        !(_islands.activeId?.startsWith(_prefix) ?? false)) {
      final pending = _controller.pendingFor(widget.workspaceScope);
      final autoTarget =
          pending.where((i) => !_isDefaultCollapsed(i)).lastOrNull;
      if (autoTarget != null) {
        WidgetsBinding.instance.addPostFrameCallback((_) {
          if (!mounted) return;
          final current = _controller
              .pendingFor(widget.workspaceScope)
              .where((i) => i.eventId == autoTarget.eventId)
              .firstOrNull;
          if (current != null && !_isDefaultCollapsed(current)) {
            _autoOpen(current.eventId);
          }
        });
      }
    }
  }

  @override
  void dispose() {
    _controller.removeListener(_changed);
    _islands.removeListener(_coordinatorChanged);
    super.dispose();
  }

  void _changed() {
    if (!mounted) return;
    final pending = _controller.pendingFor(widget.workspaceScope);
    final currentIds = pending.map((i) => i.eventId).toSet();
    final added = [
      for (final item in pending)
        if (!_knownIds.contains(item.eventId)) item,
    ];
    _knownIds
      ..removeWhere((id) => !currentIds.contains(id))
      ..addAll(currentIds);
    if (!widget.suppressAutoExpand) {
      final autoTarget =
          added.where((i) => !_isDefaultCollapsed(i)).lastOrNull;
      if (autoTarget != null) {
        _autoOpen(autoTarget.eventId);
      }
    }
    final active = _islands.activeId;
    if (active != null && active.startsWith(_prefix)) {
      final eventId = active.substring(_prefix.length);
      if (!currentIds.contains(eventId)) {
        _islands.close(active);
        return;
      }
    }
    setState(() {});
  }

  void _coordinatorChanged() {
    if (mounted) setState(() {});
  }

  @override
  Widget build(BuildContext context) {
    final pending = _controller.pendingFor(widget.workspaceScope);
    if (pending.isEmpty) return const SizedBox.shrink();
    final visible = pending.length <= widget.maxVisible
        ? pending
        : pending.sublist(pending.length - widget.maxVisible);
    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        for (final intake in visible)
          Padding(
            key: ValueKey('v070-intake-${intake.eventId}'),
            padding: const EdgeInsets.only(bottom: 6),
            child: _IntakeCard(
              intake: intake,
              islandId: _idFor(intake.eventId),
              expanded: _islands.isActive(_idFor(intake.eventId)),
              onToggle: () => _islands.toggle(_idFor(intake.eventId)),
              onOpenSchedule: widget.onOpenSchedule,
              displayedAttachments: widget.displayedAttachments,
              scrollableBody: widget.scrollableBody,
            ),
          ),
        if (pending.length > visible.length)
          Padding(
            padding: const EdgeInsets.fromLTRB(10, 0, 10, 4),
            child: Text(
              mozeV070Label(
                context,
                '${pending.length - visible.length} older intake item(s) queued',
                '还有 ${pending.length - visible.length} 条较早的输入待处理',
              ),
              style: Theme.of(context).textTheme.labelSmall,
            ),
          ),
      ],
    );
  }
}

class _IntakeCard extends StatefulWidget {
  const _IntakeCard({
    required this.intake,
    required this.islandId,
    required this.expanded,
    required this.onToggle,
    this.onOpenSchedule,
    this.displayedAttachments = const [],
    this.scrollableBody = true,
  });

  final MozeV070Intake intake;
  final String islandId;
  final bool expanded;
  final VoidCallback onToggle;
  final VoidCallback? onOpenSchedule;
  final List<MozeV070DisplayedAttachment> displayedAttachments;
  final bool scrollableBody;

  @override
  State<_IntakeCard> createState() => _IntakeCardState();
}

class _IntakeCardState extends State<_IntakeCard> {
  final _controller = MozeV070IntakeController.shared;
  final _store = MozeAssistant700Store.shared;
  final _islands = MozeV070IslandCoordinator.shared;
  late final TextEditingController _sourceText;
  late String _registeredIslandId;
  bool _busy = false;
  bool _previewStale = false;
  String? _error;
  String? _result;
  final Map<String, Set<String>> _mergeFields = {};

  MozeV070Intake get _intake => widget.intake;

  @override
  void initState() {
    super.initState();
    _sourceText = TextEditingController(text: _intake.text);
    _registeredIslandId = widget.islandId;
    _islands.register(_registeredIslandId);
  }

  @override
  void didUpdateWidget(covariant _IntakeCard oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.islandId != widget.islandId) {
      _islands.unregister(_registeredIslandId);
      _registeredIslandId = widget.islandId;
      _islands.register(_registeredIslandId);
    }
    if (oldWidget.intake.eventId != widget.intake.eventId) {
      _sourceText.text = widget.intake.text;
      _error = null;
      _result = null;
      _busy = false;
      _previewStale = false;
    }
  }

  @override
  void dispose() {
    _islands.unregister(_registeredIslandId);
    _sourceText.dispose();
    super.dispose();
  }

  String _sourceLabel() {
    final zh = Localizations.localeOf(context)
        .languageCode
        .toLowerCase()
        .startsWith('zh');
    return switch (_intake.source) {
      'share' => zh ? '系统分享' : 'System share',
      'clipboard' => zh ? '剪贴板' : 'Clipboard',
      'drop' => zh ? '拖入文件' : 'Dropped files',
      'camera' => zh ? '拍照' : 'Camera',
      'attachment' => zh ? '聊天附件' : 'Chat attachment',
      _ => zh ? '文件选择' : 'File picker',
    };
  }

  bool get _isComposerAttached =>
      const {'attachment', 'camera', 'drop'}.contains(_intake.source) &&
      _intake.files.isNotEmpty &&
      _intake.files.every((file) =>
          widget.displayedAttachments.any((d) => d.matchesFile(file)));

  bool _isDeduplicatedInComposer(MozeV070FileContent file) {
    if (_intake.source == 'share' || _intake.source == 'clipboard') {
      return false;
    }
    return widget.displayedAttachments.any(
      (displayed) => displayed.displaysNameText && displayed.matchesFile(file),
    );
  }

  String _displayNotice(MozeV070Intake intake, String raw) {
    for (var i = 0; i < intake.files.length; i++) {
      final file = intake.files[i];
      if (!_isDeduplicatedInComposer(file)) continue;
      final prefix = '${file.name}：';
      if (raw.startsWith(prefix)) {
        final rest = raw.substring(prefix.length).trimLeft();
        return intake.files.length > 1 ? '#${i + 1}：$rest' : rest;
      }
    }
    return raw;
  }

  String _headerSummary() {
    if (_intake.analyzing) {
      return mozeV070Label(
          context, 'Offline OCR / text extraction…', '正在本机离线识别与提取文字…');
    }
    if (_intake.prepared && _intake.drafts.isNotEmpty) {
      if (!widget.expanded && _isComposerAttached) {
        return mozeV070Label(
          context,
          'View parsed result (${_intake.drafts.length})',
          '查看解析结果（${_intake.drafts.length} 项）',
        );
      }
      return mozeV070Label(
        context,
        '${_intake.drafts.length} item(s) parsed · select before confirming',
        '已解析 ${_intake.drafts.length} 项 · 勾选并确认后才执行',
      );
    }
    final text = _intake.subject.trim().isNotEmpty
        ? _intake.subject.trim()
        : _intake.text.trim();
    if (text.isNotEmpty) return text;
    if (_isComposerAttached) {
      if (!widget.expanded) {
        return _intake.hasAnyText
            ? mozeV070Label(context, 'View parsed result', '查看解析结果')
            : mozeV070Label(
                context, 'Extract schedule from attachment', '从附件提取安排');
      }
      return _intake.hasAnyText
          ? mozeV070Label(context, 'Extracted text · preview as draft below',
              '已提取文字 · 可在下方解析为草案')
          : mozeV070Label(
              context, 'Extract schedule · local only', '从附件提取安排 · 仅本机处理');
    }
    if (_intake.files.isNotEmpty) {
      if (widget.expanded) {
        return _intake.files.length == 1
            ? mozeV070Label(
                context, '1 file attached below', '已附 1 个文件，可在下方查看或解析')
            : mozeV070Label(
                context,
                '${_intake.files.length} files attached below',
                '已附 ${_intake.files.length} 个文件，可在下方查看或解析',
              );
      }
      final undeduped = _intake.files
          .where((f) => !_isDeduplicatedInComposer(f))
          .toList(growable: false);
      if (undeduped.isNotEmpty) {
        return undeduped.map((f) => f.name).take(2).join(' · ');
      }
      return _intake.files.length == 1
          ? mozeV070Label(
              context,
              '1 attachment · tap to preview or parse',
              '已附 1 个文件 · 点击展开预览或解析',
            )
          : mozeV070Label(
              context,
              '${_intake.files.length} attachments · tap to preview or parse',
              '已附 ${_intake.files.length} 个文件 · 点击展开预览或解析',
            );
    }
    return mozeV070Label(context, 'Imported content', '收到的外部内容');
  }

  Future<void> _parse({String? sourceOverride}) async {
    if (_busy) return;
    setState(() {
      _busy = true;
      _error = null;
      _result = null;
    });
    try {
      if (sourceOverride == null) {
        _controller.setManualText(_intake.eventId, _sourceText.text);
      }
      final drafts = _controller.prepareDrafts(
        _intake,
        workspace: _intake.workspace,
        nowMs: _intake.receivedAtMs,
        tzOffsetMinutes: _intake.tzOffsetMinutes,
        sourceOverride: sourceOverride,
      );
      if (mounted) {
        setState(() {
          _busy = false;
          _previewStale = false;
          if (drafts.isEmpty) {
            _error = mozeV070Label(
              context,
              'No usable text was recognized. Keep the original file and enter what you want to do.',
              '没有识别到可用文字。原件已保留，可手动填写要处理的事项。',
            );
          }
        });
      }
    } catch (e) {
      if (mounted) {
        setState(() {
          _busy = false;
          _error = mozeV070FailureText(
            context,
            e,
            mozeV070Label(context, 'Could not parse this content', '无法解析这段内容'),
          );
        });
      }
    }
  }

  Future<void> _parseSelection() async {
    final selection = _sourceText.selection;
    if (!selection.isValid || selection.isCollapsed) {
      setState(() => _error = mozeV070Label(
            context,
            'Select the date, title or key sentence in the text above first.',
            '请先在上方原文中划选日期、标题或关键句。',
          ));
      return;
    }
    final selected =
        _sourceText.text.substring(selection.start, selection.end).trim();
    if (selected.isEmpty) {
      setState(() => _error = mozeV070Label(
            context,
            'The selected text is empty.',
            '所选文字为空。',
          ));
      return;
    }
    await _parse(sourceOverride: selected);
  }

  List<MozeActionDraft> _selectedDrafts() => [
        for (final d in _intake.drafts)
          if (_intake.selectedDraftIds.contains(d.id))
            _controller.draftWithSelectedMaterials(_intake, d),
      ];

  List<Widget> _buildMergeSuggestions(
      BuildContext context, MozeV070Intake intake, List<MozeActionDraft> drafts) {
    final out = <Widget>[];
    for (var i = 0; i < drafts.length; i++) {
      final incoming = drafts[i];
      final pool = <MozeActionDraft>[
        ..._store.draftsFor(intake.workspace),
        for (var j = 0; j < i; j++) drafts[j],
      ];
      final suggestions = findMozeIntakeMergeSuggestions(
        incoming: incoming,
        existing: pool,
      );
      for (final s in suggestions) {
        final key = '${incoming.id}|${s.existingDraft.id}';
        final checked = _mergeFields[key] ?? <String>{};
        out.add(
          Padding(
            padding: const EdgeInsets.only(top: 6),
            child: Material(
              color: Theme.of(context).colorScheme.secondaryContainer.withValues(alpha: 0.45),
              borderRadius: BorderRadius.circular(12),
              child: Padding(
                padding: const EdgeInsets.all(12),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text('合并建议：与「${s.existingDraft.title}」疑似同一活动',
                        style: const TextStyle(fontWeight: FontWeight.w600, fontSize: 13)),
                    Text('依据：${s.reason}（不自动覆盖旧记录）', style: const TextStyle(fontSize: 12)),
                    if (s.differences.isEmpty)
                      const Text('时间、标题与地点一致，仅合并新增材料来源。', style: TextStyle(fontSize: 12))
                    else
                      for (final d in s.differences)
                        FilterChip(
                          label: Text('${d.label}: ${d.before} → ${d.after}', style: const TextStyle(fontSize: 11)),
                          selected: checked.contains(d.label),
                          onSelected: (v) {
                            setState(() {
                              final next = {...?(_mergeFields[key])};
                              if (v) { next.add(d.label); } else { next.remove(d.label); }
                              _mergeFields[key] = next;
                            });
                          },
                        ),
                    Align(
                      alignment: Alignment.centerLeft,
                      child: TextButton.icon(
                        onPressed: () {
                          final fieldMap = <String, String>{
                            '标题': 'title', '开始时间': 'startAtMs', '地点': 'location',
                          };
                          final fields = {for (final f in checked) if (fieldMap.containsKey(f)) fieldMap[f]!};
                          final merged = applyMozeIntakeMerge(
                            incoming,
                            s.existingDraft,
                            overwriteFields: fields,
                          );
                          _controller.updatePreparedDraft(intake, merged);
                          setState(() {
                            final joined = checked.join('、');
                            final tail = fields.isEmpty ? '（未改字段）' : '并采纳 ' + joined;
                            _result = '已合并材料来源$tail，仍需确认后才会写入安排';
                            _mergeFields.remove(key);
                          });
                        },
                        icon: const Icon(Icons.merge_type_rounded, size: 16),
                        label: Text(checked.isEmpty ? '只合并材料来源' : '采纳勾选字段并合并材料'),
                      ),
                    ),
                  ],
                ),
              ),
            ),
          ),
        );
      }
    }
    return out;
  }

  Future<void> _commit(MozeActionKind kind) async {
    if (_busy) return;
    if (_previewStale) {
      setState(() => _error = mozeV070Label(
            context,
            'The source text changed. Re-parse before confirming so the preview matches what you saw.',
            '原文已修改，请先重新解析，再确认与预览一致的事项。',
          ));
      return;
    }
    final selected = _selectedDrafts();
    if (selected.isEmpty) {
      setState(() => _error =
          mozeV070Label(context, 'Select at least one item', '请至少勾选一项'));
      return;
    }
    if (selected.any((d) => d.title.trim().isEmpty)) {
      setState(() => _error = mozeV070Label(
          context, 'Every selected item needs a title', '选中事项需要填写标题'));
      return;
    }
    final now = _intake.receivedAtMs;
    final ws = _intake.workspace;
    Map<String, MozeV070FollowUpBinding>? bindings;
    if (kind == MozeActionKind.followup) {
      bindings = <String, MozeV070FollowUpBinding>{};
      for (final draft in selected) {
        final binding = await showMozeV070FollowUpBindingSheet(
          context,
          initialTitle: draft.title,
          initialDeliverable: draft.bringItems.isNotEmpty
              ? draft.bringItems.join('、')
              : draft.rawText,
          initialCategory: draft.counterpart == null
              ? MozeFollowUpCategory.waitingThem
              : MozeFollowUpCategory.waitingThem,
          initialCounterpart: draft.counterpart,
          initialDueAtMs:
              draft.followUpAtMs ?? draft.deadlineAtMs ?? draft.startAtMs,
          initialEvidenceKind: 'manual',
        );
        if (binding == null) return;
        bindings[draft.id] = binding;
      }
    }
    // Validate every selected schedule draft against the same shared preview
    // path used by the final confirmation.
    if (kind == MozeActionKind.schedule) {
      for (final draft in selected) {
        final preview = _store.previewDraftSchedule(
          ws,
          draft,
          kind: kind,
          nowMs: now,
        );
        if (preview.travelMissing) {
          setState(() => _error = mozeV070Label(
                context,
                'A location is present but travel time is missing. Enter travel minutes or set it to 0.',
                '填写了地点但缺少路程时间。请补路程分钟，不需要出发提醒时填 0。',
              ));
          return;
        }
        if (preview.conflicts.isNotEmpty) {
          setState(() => _error = preview.conflicts.first.message);
          return;
        }
      }
    }
    setState(() {
      _busy = true;
      _error = null;
      _result = null;
    });
    var committed = 0;
    String? firstError;
    for (final draft in selected) {
      if (!mounted) return;
      try {
        await _store.addDraft(ws, draft);
        final binding = bindings?[draft.id];
        final res = await _store.confirmDraft(
          ws,
          draft,
          kind: kind,
          nowMs: now,
          travelConfirmed: kind == MozeActionKind.schedule &&
              draft.location != null &&
              draft.travelMinutes == null,
          bindingAccountId: binding?.accountId,
          bindingThreadId: binding?.threadId,
          counterpartAddress: binding?.counterpartAddress,
          bindingDeviceId: binding?.deviceId,
          sourceBotId: null,
          sourceMessageId: _intake.eventId,
          sourceThreadId: binding?.threadId,
          deliverableName: binding?.deliverableName,
          deliverableDigest: binding?.deliverableDigest,
          manualEvidence: kind == MozeActionKind.followup &&
              (binding?.evidenceKind == 'manual' ||
                  (binding?.evidenceKind != 'external_confirmation' &&
                      binding?.evidenceKind != 'file_received' &&
                      binding?.evidenceKind != 'device_receipt')),
        );
        if (!mounted) return;
        if (!res.ok) {
          firstError ??= res.message.isEmpty
              ? mozeV070Label(context, 'Confirmation failed', '确认失败')
              : res.message;
          if (res.conflicts.isNotEmpty) {
            firstError = res.conflicts.first.message;
          }
          continue;
        }
        committed++;
        _intake.drafts.removeWhere((d) => d.id == draft.id);
        _intake.selectedDraftIds.remove(draft.id);
      } catch (e) {
        if (!mounted) return;
        firstError ??= mozeV070FailureText(
          context,
          e,
          mozeV070Label(context, 'Save failed', '保存失败'),
        );
      }
    }
    if (!mounted) return;
    if (committed > 0 && _intake.drafts.isEmpty) {
      await _controller.dismiss(_intake.eventId);
      if (mounted) {
        mozeV070Report(
          context,
          kind == MozeActionKind.todo
              ? mozeV070Label(context, 'Saved as todo', '已保存为待办')
              : kind == MozeActionKind.followup
                  ? mozeV070Label(context, 'Follow-up created', '已创建跟进')
                  : mozeV070Label(context, 'Scheduled locally', '已排入本机日程'),
        );
      }
      return;
    }
    _controller.notifyViewChanged();
    setState(() {
      _busy = false;
      if (firstError != null) {
        _error = committed > 0
            ? mozeV070Label(
                context,
                '$committed saved, but another item failed: $firstError',
                '已保存 $committed 项，另有事项失败：$firstError',
              )
            : firstError;
      } else {
        _result = committed == 1
            ? mozeV070Label(context, '1 item saved locally', '已保存 1 项到本机')
            : mozeV070Label(context, '$committed items saved locally',
                '已保存 $committed 项到本机');
      }
    });
  }

  /// “Hand to the assistant” is explicit and preserves the same editable
  /// draft in the delegation flow. It never calls a model or sends anything by
  /// itself; the delegation page still asks for device/file/version approval.
  Future<void> _delegate() async {
    if (_busy) return;
    if (_previewStale) {
      setState(() => _error = mozeV070Label(
            context,
            'The source text changed. Re-parse before handing this to the assistant.',
            '原文已修改，请先重新解析，再交给助手。',
          ));
      return;
    }
    final selected = _selectedDrafts();
    if (selected.isEmpty) {
      setState(() => _error =
          mozeV070Label(context, 'Select at least one item', '请至少勾选一项'));
      return;
    }
    if (selected.any((d) => d.title.trim().isEmpty)) {
      setState(() => _error = mozeV070Label(
          context, 'Every selected item needs a title', '选中事项需要填写标题'));
      return;
    }
    setState(() {
      _busy = true;
      _error = null;
      _result = null;
    });
    try {
      final saved = await _controller.createDrafts(
        _intake,
        workspace: _intake.workspace,
        nowMs: _intake.receivedAtMs,
        tzOffsetMinutes: _intake.tzOffsetMinutes,
      );
      if (saved.isEmpty) {
        throw StateError('没有可交给助手的草案');
      }
      final first = saved.first;
      if (!mounted) return;
      await Navigator.of(context).push<void>(MozePageRoute(
        builder: (_) => MozeV070DelegationPage(
          workspaceScope: _intake.workspace,
          initialDraft: first,
        ),
      ));
    } catch (e) {
      if (mounted) {
        setState(() {
          _busy = false;
          _error = mozeV070FailureText(
            context,
            e,
            mozeV070Label(context, 'Could not prepare delegation', '无法准备交付给助手'),
          );
        });
      }
    }
  }

  Future<void> _dismiss() async {
    if (_busy) return;
    await _controller.dismiss(_intake.eventId);
  }

  Future<void> _replaceFile(int index) async {
    final parsed = await _controller.replaceFileFromPicker(_intake, index);
    if (!mounted) return;
    if (parsed == null) {
      if (_controller.lastError != null) {
        setState(() => _error = _controller.lastError);
      }
      return;
    }
    setState(() {
      _previewStale = false;
      _error = null;
      _result = null;
    });
  }

  Future<void> _retryFile(int index) async {
    await _controller.retryFile(_intake, index);
    if (!mounted) return;
    setState(() {
      _previewStale = false;
      _error = null;
      _result = null;
    });
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final intake = _intake;
    final drafts = intake.drafts;
    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        MozeV070IslandSurface(
          key: ValueKey('v070-intake-card-${intake.eventId}'),
          padding: EdgeInsets.zero,
          tone: MozeV070IslandTone.attention,
          emphasis: widget.expanded,
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Semantics(
                button: true,
                expanded: widget.expanded,
                label: mozeV070Label(
                  context,
                  '${_sourceLabel()}: ${_headerSummary()}',
                  '${_sourceLabel()}：${_headerSummary()}',
                ),
                child: InkWell(
                  key: ValueKey('v070-intake-toggle-${intake.eventId}'),
                  onTap: widget.onToggle,
                  child: ConstrainedBox(
                    constraints: const BoxConstraints(minHeight: 48),
                    child: Padding(
                      padding: const EdgeInsets.fromLTRB(10, 7, 8, 7),
                      child: Row(children: [
                        Icon(
                          intake.analyzing
                              ? Icons.document_scanner_outlined
                              : Icons.move_to_inbox_outlined,
                          size: 18,
                          color: scheme.primary,
                        ),
                        const SizedBox(width: 8),
                        Expanded(
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Text(
                                _sourceLabel(),
                                style: theme.textTheme.labelSmall?.copyWith(
                                  color: scheme.primary,
                                  fontWeight: FontWeight.w700,
                                ),
                              ),
                              Text(
                                _headerSummary(),
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: theme.textTheme.bodySmall
                                    ?.copyWith(fontWeight: FontWeight.w600),
                              ),
                            ],
                          ),
                        ),
                        Icon(
                          widget.expanded
                              ? Icons.expand_less_rounded
                              : Icons.expand_more_rounded,
                          size: 20,
                          color: scheme.onSurfaceVariant,
                        ),
                      ]),
                    ),
                  ),
                ),
              ),
              MozeV070InlineBody(
                expanded: widget.expanded,
                onEscape: widget.onToggle,
                child: Builder(builder: (context) {
                  final expandedBody = Padding(
                    padding: const EdgeInsets.fromLTRB(10, 0, 10, 10),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: [
                        Divider(
                          height: 1,
                          color: scheme.outlineVariant.withValues(alpha: 0.55),
                        ),
                        const SizedBox(height: 8),
                        Text(
                          mozeV070Label(
                            context,
                            'Data only: nothing is sent, written to the device calendar, or transferred before you confirm.',
                            '这里只作为资料：确认前不会发送聊天、写入系统日历或传给其他设备。',
                          ),
                          style: theme.textTheme.bodySmall?.copyWith(
                            color: scheme.onSurfaceVariant,
                          ),
                        ),
                        if (intake.analyzing) ...[
                          const SizedBox(height: 8),
                          const LinearProgressIndicator(minHeight: 2),
                          const SizedBox(height: 4),
                          Text(
                            mozeV070Label(
                              context,
                              'Running on-device text extraction / OCR. No upload.',
                              '正在本机提取文字/离线识别，不上传原料。',
                            ),
                            style: theme.textTheme.bodySmall,
                          ),
                        ],
                        if (intake.files.isNotEmpty) ...[
                          const SizedBox(height: 8),
                          for (var i = 0; i < intake.files.length; i++)
                            _fileRow(context, intake.files[i], i),
                        ],
                        const SizedBox(height: 6),
                        TextFormField(
                          key: ValueKey('v070-intake-text-${intake.eventId}'),
                          controller: _sourceText,
                          minLines: 1,
                          maxLines: 4,
                          onChanged: (v) {
                            _controller.setManualText(intake.eventId, v);
                            setState(() {
                              _error = null;
                              _result = null;
                              _previewStale = intake.drafts.isNotEmpty &&
                                  intake.preparedFrom != v;
                            });
                          },
                          decoration: InputDecoration(
                            labelText: intake.files.isNotEmpty
                                ? mozeV070Label(
                                    context,
                                    'Original text or your manual note',
                                    '原文或手动补充')
                                : mozeV070Label(context, 'Shared text', '分享文字'),
                            hintText: mozeV070Label(
                              context,
                              'Example: Friday 3pm at A building…',
                              '例如：周五下午三点去 A 楼开会…',
                            ),
                            border: const OutlineInputBorder(),
                            isDense: true,
                          ),
                        ),
                        if (intake.notices.isNotEmpty) ...[
                          const SizedBox(height: 5),
                          for (final n in intake.notices)
                            Text(
                              _displayNotice(intake, n),
                              style: theme.textTheme.bodySmall
                                  ?.copyWith(color: scheme.error),
                            ),
                        ],
                        const SizedBox(height: 8),
                        Wrap(
                          spacing: 8,
                          runSpacing: 6,
                          children: [
                            FilledButton.tonalIcon(
                              key: ValueKey(
                                  'v070-intake-parse-${intake.eventId}'),
                              onPressed:
                                  _busy || intake.analyzing ? null : _parse,
                              icon: const Icon(Icons.auto_awesome_outlined,
                                  size: 17),
                              label: Text(mozeV070Label(context,
                                  'Preview as editable draft', '解析为可改草案')),
                            ),
                            OutlinedButton.icon(
                              key: ValueKey(
                                  'v070-intake-parse-selection-${intake.eventId}'),
                              onPressed: _busy || intake.analyzing
                                  ? null
                                  : () => unawaited(_parseSelection()),
                              icon: const Icon(Icons.text_fields_rounded,
                                  size: 17),
                              label: Text(mozeV070Label(
                                  context, 'Preview selected text', '解析所选文字')),
                            ),
                            TextButton(
                              key: ValueKey(
                                  'v070-intake-dismiss-${intake.eventId}'),
                              onPressed: _busy ? null : _dismiss,
                              child:
                                  Text(mozeV070Label(context, 'Cancel', '取消')),
                            ),
                          ],
                        ),
                        if (_error != null) ...[
                          const SizedBox(height: 6),
                          Text(
                            _error!,
                            key:
                                ValueKey('v070-intake-error-${intake.eventId}'),
                            style: theme.textTheme.bodySmall
                                ?.copyWith(color: scheme.error),
                          ),
                        ],
                        if (_previewStale && drafts.isNotEmpty) ...[
                          const SizedBox(height: 6),
                          MozeV070InlineNotice(
                            message: mozeV070Label(
                              context,
                              'The source text changed. The preview below is stale; re-parse or parse a selection before confirming.',
                              '原文已修改，下方预览已过期；请重新解析或划选文字后再确认。',
                            ),
                            error: true,
                          ),
                        ],
                        if (_result != null) ...[
                          const SizedBox(height: 6),
                          Row(children: [
                            Expanded(
                              child: Text(
                                _result!,
                                key: ValueKey(
                                    'v070-intake-result-${intake.eventId}'),
                                style: theme.textTheme.bodySmall
                                    ?.copyWith(color: scheme.primary),
                              ),
                            ),
                            if (widget.onOpenSchedule != null)
                              TextButton(
                                onPressed: widget.onOpenSchedule,
                                child: Text(mozeV070Label(
                                    context, 'Open schedule', '查看安排')),
                              ),
                          ]),
                        ],
                        if (drafts.isNotEmpty) ...[
                          ..._buildMergeSuggestions(context, intake, drafts),
                          const SizedBox(height: 10),
                          for (final draft in drafts)
                            _DraftCard(
                              key: ValueKey('v070-intake-draft-${draft.id}'),
                              intake: intake,
                              draft: draft,
                              onChanged: (next) {
                                _controller.updatePreparedDraft(intake, next);
                                setState(() {
                                  _error = null;
                                  _result = null;
                                });
                              },
                            ),
                          const SizedBox(height: 6),
                          Wrap(
                            spacing: 8,
                            runSpacing: 6,
                            children: [
                              OutlinedButton(
                                key: ValueKey(
                                    'v070-intake-todo-${intake.eventId}'),
                                onPressed: _busy || _previewStale
                                    ? null
                                    : () =>
                                        unawaited(_commit(MozeActionKind.todo)),
                                child: Text(mozeV070Label(
                                    context, 'Todo only', '只存待办')),
                              ),
                              FilledButton.tonal(
                                key: ValueKey(
                                    'v070-intake-schedule-${intake.eventId}'),
                                onPressed: _busy || _previewStale
                                    ? null
                                    : () => unawaited(
                                        _commit(MozeActionKind.schedule)),
                                child: Text(
                                    mozeV070Label(context, 'Schedule', '排进日程')),
                              ),
                              OutlinedButton(
                                key: ValueKey(
                                    'v070-intake-followup-${intake.eventId}'),
                                onPressed: _busy || _previewStale
                                    ? null
                                    : () => unawaited(
                                        _commit(MozeActionKind.followup)),
                                child: Text(mozeV070Label(
                                    context, 'Set follow-up', '设置跟进')),
                              ),
                              TextButton.icon(
                                key: ValueKey(
                                    'v070-intake-delegate-${intake.eventId}'),
                                onPressed: _busy || _previewStale
                                    ? null
                                    : () => unawaited(_delegate()),
                                icon:
                                    const Icon(Icons.devices_rounded, size: 17),
                                label: Text(mozeV070Label(
                                    context, 'Hand to assistant', '交给助手执行')),
                              ),
                              TextButton(
                                key: ValueKey(
                                    'v070-intake-collapse-${intake.eventId}'),
                                onPressed: _busy ? null : widget.onToggle,
                                child: Text(
                                    mozeV070Label(context, 'Collapse', '收起')),
                              ),
                            ],
                          ),
                        ],
                      ],
                    ),
                  );
                  if (!widget.scrollableBody) return expandedBody;
                  return ConstrainedBox(
                    constraints: BoxConstraints(
                      maxHeight: (MediaQuery.sizeOf(context).height * 0.62)
                          .clamp(240, 560),
                    ),
                    child: SingleChildScrollView(
                      primary: false,
                      child: expandedBody,
                    ),
                  );
                }),
              ),
            ],
          ),
        ),
      ],
    );
  }

  Widget _fileRow(
    BuildContext context,
    MozeV070FileContent file,
    int index,
  ) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final needsManual = file.kind == 'image_no_text' ||
        file.kind == 'pdf_no_text' ||
        file.kind == 'binary' ||
        file.kind == 'error';
    final needsReselect = file.path.trim().isEmpty ||
        file.errorCode == 'unreadable_uri' ||
        file.errorCode == 'stage_failed' ||
        file.errorCode == 'file_unreadable';
    final hideDuplicateName = _isDeduplicatedInComposer(file);
    final engine = file.kind == 'image_ocr'
        ? mozeV070Label(context, 'On-device OCR', '本机离线识别')
        : file.kind == 'pdf'
            ? mozeV070Label(
                context,
                'PDF text · ${file.pages.length} page(s)',
                'PDF 文字 · ${file.pages.length} 页',
              )
            : file.kind == 'text'
                ? mozeV070Label(context, 'Text file', '文本文件')
                : needsManual
                    ? mozeV070Label(
                        context, 'Kept original · manual entry', '保留原件 · 手动填写')
                    : (file.kind == 'unknown'
                        ? (hideDuplicateName
                            ? mozeV070Label(
                                context, 'Attachment kept locally', '已保留附件原件')
                            : mozeV070Label(context, 'Local file', '本机文件'))
                        : file.kind);
    final metaLine =
        '${hideDuplicateName && _intake.files.length > 1 ? "#${index + 1} · " : ""}'
        '$engine · ${mozeV070Bytes(file.bytes)}'
        '${file.sha256.isNotEmpty ? " · SHA-256 ${file.sha256.substring(0, 8)}…" : ""}';
    return Padding(
      padding: const EdgeInsets.only(bottom: 5),
      child: Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
        Icon(
          file.kind == 'image_ocr'
              ? Icons.image_outlined
              : file.kind == 'pdf'
                  ? Icons.picture_as_pdf_outlined
                  : Icons.insert_drive_file_outlined,
          size: 17,
          color: needsManual ? scheme.error : scheme.primary,
        ),
        const SizedBox(width: 6),
        Expanded(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              if (!hideDuplicateName)
                Text(
                  file.name,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: theme.textTheme.bodySmall
                      ?.copyWith(fontWeight: FontWeight.w600),
                ),
              Text(
                metaLine,
                style: (hideDuplicateName
                        ? theme.textTheme.bodySmall
                        : theme.textTheme.labelSmall)
                    ?.copyWith(
                  color: scheme.onSurfaceVariant,
                  fontWeight: hideDuplicateName ? FontWeight.w600 : null,
                ),
              ),
              if (file.hasText)
                Text(
                  file.text.trim().replaceAll(RegExp(r'\s+'), ' '),
                  maxLines: 2,
                  overflow: TextOverflow.ellipsis,
                  style: theme.textTheme.bodySmall,
                ),
              if (file.error != null && file.error!.trim().isNotEmpty)
                Text(
                  file.error!,
                  style:
                      theme.textTheme.bodySmall?.copyWith(color: scheme.error),
                ),
            ],
          ),
        ),
        if (needsReselect)
          TextButton(
            key: ValueKey('v070-intake-reselect-${_intake.eventId}-$index'),
            onPressed: _busy ? null : () => unawaited(_replaceFile(index)),
            child: Text(mozeV070Label(context, 'Re-select', '重新选择')),
          )
        else if (file.kind == 'error' || needsManual)
          TextButton(
            onPressed: _busy ? null : () => unawaited(_retryFile(index)),
            child: Text(mozeV070Label(context, 'Retry', '重试')),
          ),
      ]),
    );
  }
}

class _DraftCard extends StatelessWidget {
  const _DraftCard({
    super.key,
    required this.intake,
    required this.draft,
    required this.onChanged,
  });

  final MozeV070Intake intake;
  final MozeActionDraft draft;
  final ValueChanged<MozeActionDraft> onChanged;

  @override
  Widget build(BuildContext context) {
    final controller = MozeV070IntakeController.shared;
    final store = MozeAssistant700Store.shared;
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final selected = intake.selectedDraftIds.contains(draft.id);
    final tz = draft.tzOffsetMinutes;
    final selectedMaterials =
        intake.selectedMaterialIds[draft.id] ?? const <String>{};
    final preview = store.previewDraftSchedule(
      intake.workspace,
      draft,
      kind: MozeActionKind.schedule,
      nowMs: intake.receivedAtMs,
    );
    final alternatives = preview.conflicts.isEmpty
        ? const <MozeScheduleCandidate>[]
        : mozeFindAlternativeSlots(
            event: preview.event,
            others: [
              ...store.eventsFor(intake.workspace),
              ...store.deviceEventsFor(intake.workspace),
            ],
            windowStartMs:
                (draft.startAtMs ?? intake.receivedAtMs) - 12 * 3600000,
            windowEndMs:
                (draft.startAtMs ?? intake.receivedAtMs) + 36 * 3600000,
          ).options;
    final evidence = draft.evidence.entries.toList(growable: false);
    return Padding(
      padding: const EdgeInsets.only(bottom: 8),
      child: Material(
        color: SurfaceLevel.card.colorOf(scheme),
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(12),
          side: BorderSide(
            color: selected
                ? scheme.primary.withValues(alpha: 0.55)
                : scheme.outlineVariant.withValues(alpha: 0.5),
          ),
        ),
        clipBehavior: Clip.antiAlias,
        child: Padding(
          padding: const EdgeInsets.fromLTRB(4, 4, 8, 8),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
                Checkbox(
                  key: ValueKey('v070-intake-select-${draft.id}'),
                  value: selected,
                  onChanged: (v) =>
                      controller.setDraftSelected(intake, draft.id, v == true),
                ),
                Expanded(
                  child: Padding(
                    padding: const EdgeInsets.only(top: 8),
                    child: TextFormField(
                      key: ValueKey('v070-intake-title-${draft.id}'),
                      initialValue: draft.title,
                      decoration: InputDecoration(
                        labelText: mozeV070Label(context, 'Title', '事项'),
                        isDense: true,
                        border: const OutlineInputBorder(),
                      ),
                      onChanged: (v) =>
                          onChanged(draft.copyWith(title: v.trim())),
                    ),
                  ),
                ),
              ]),
              Padding(
                padding: const EdgeInsets.only(left: 8, top: 6),
                child: Wrap(
                  spacing: 8,
                  runSpacing: 6,
                  children: [
                    _PickField(
                      key: ValueKey('v070-intake-start-${draft.id}'),
                      label: mozeV070Label(context, 'Start', '开始'),
                      value: draft.startAtMs,
                      tz: tz,
                      onTap: () async {
                        final current = draft.startAtMs ??
                            draft.deadlineAtMs ??
                            (intake.receivedAtMs + 3600000);
                        final next = await mozeV070PickDateTime(
                          context,
                          initialMs: current,
                          tzOffsetMinutes: tz,
                        );
                        if (next != null) {
                          final duration =
                              (draft.endAtMs != null && draft.startAtMs != null)
                                  ? draft.endAtMs! - draft.startAtMs!
                                  : 3600000;
                          onChanged(draft.copyWith(
                            startAtMs: next,
                            endAtMs: next + (duration > 0 ? duration : 3600000),
                          ));
                        }
                      },
                    ),
                    _PickField(
                      key: ValueKey('v070-intake-end-${draft.id}'),
                      label: mozeV070Label(context, 'End', '结束'),
                      value: draft.endAtMs,
                      tz: tz,
                      onTap: () async {
                        final current = draft.endAtMs ??
                            (draft.startAtMs ?? intake.receivedAtMs) + 3600000;
                        final next = await mozeV070PickDateTime(
                          context,
                          initialMs: current,
                          tzOffsetMinutes: tz,
                        );
                        if (next != null)
                          onChanged(draft.copyWith(endAtMs: next));
                      },
                    ),
                    if (draft.followUpAtMs != null)
                      _PickField(
                        key: ValueKey('v070-intake-followup-time-${draft.id}'),
                        label: mozeV070Label(context, 'Follow-up at', '条件提醒'),
                        value: draft.followUpAtMs,
                        tz: tz,
                        onTap: () async {
                          final next = await mozeV070PickDateTime(
                            context,
                            initialMs: draft.followUpAtMs!,
                            tzOffsetMinutes: tz,
                          );
                          if (next != null) {
                            onChanged(draft.copyWith(followUpAtMs: next));
                          }
                        },
                      ),
                  ],
                ),
              ),
              if (draft.needsConfirm)
                Padding(
                  padding: const EdgeInsets.only(left: 8, top: 5),
                  child: Text(
                    mozeV070Label(
                      context,
                      'Needs confirmation: the date or morning/afternoon meaning is not certain yet. Review before confirming.',
                      '尚待确认：日期或上午/下午含义还不明确，确认前请核对。',
                    ),
                    style: theme.textTheme.labelSmall?.copyWith(
                      color: scheme.tertiary,
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                ),
              Padding(
                padding: const EdgeInsets.only(left: 8, top: 8),
                child: Wrap(
                  spacing: 8,
                  runSpacing: 6,
                  children: [
                    SizedBox(
                      width: 190,
                      child: TextFormField(
                        key: ValueKey('v070-intake-location-${draft.id}'),
                        initialValue: draft.location ?? '',
                        decoration: InputDecoration(
                          labelText: mozeV070Label(context, 'Location', '地点'),
                          isDense: true,
                          border: const OutlineInputBorder(),
                        ),
                        onChanged: (v) => onChanged(draft.copyWith(
                          location: v.trim().isEmpty ? null : v.trim(),
                        )),
                      ),
                    ),
                    SizedBox(
                      width: 150,
                      child: TextFormField(
                        key: ValueKey('v070-intake-bring-${draft.id}'),
                        initialValue: draft.bringItems.join('、'),
                        decoration: InputDecoration(
                          labelText: mozeV070Label(context, 'Bring', '要带'),
                          isDense: true,
                          border: const OutlineInputBorder(),
                        ),
                        onChanged: (v) => onChanged(draft.copyWith(
                          bringItems: [
                            for (final s in v.split(RegExp(r'[，,、]')))
                              if (s.trim().isNotEmpty) s.trim(),
                          ],
                        )),
                      ),
                    ),
                    SizedBox(
                      width: 120,
                      child: TextFormField(
                        key: ValueKey('v070-intake-travel-${draft.id}'),
                        initialValue: draft.travelMinutes?.toString() ?? '',
                        keyboardType: TextInputType.number,
                        decoration: InputDecoration(
                          labelText:
                              mozeV070Label(context, 'Travel min', '路程分钟'),
                          isDense: true,
                          border: const OutlineInputBorder(),
                        ),
                        onChanged: (v) {
                          final n = int.tryParse(v.trim());
                          onChanged(draft.copyWith(
                            travelMinutes: n == null ? 0 : n.clamp(0, 600),
                          ));
                        },
                      ),
                    ),
                    SizedBox(
                      width: 120,
                      child: TextFormField(
                        key: ValueKey('v070-intake-early-${draft.id}'),
                        initialValue:
                            draft.earlyArrivalMinutes?.toString() ?? '',
                        keyboardType: TextInputType.number,
                        decoration: InputDecoration(
                          labelText:
                              mozeV070Label(context, 'Early min', '提前分钟'),
                          isDense: true,
                          border: const OutlineInputBorder(),
                        ),
                        onChanged: (v) {
                          final n = int.tryParse(v.trim());
                          onChanged(draft.copyWith(
                            earlyArrivalMinutes:
                                n == null ? 0 : n.clamp(0, 240),
                          ));
                        },
                      ),
                    ),
                  ],
                ),
              ),
              if (draft.materials.isNotEmpty)
                Padding(
                  padding: const EdgeInsets.only(left: 8, top: 8),
                  child: Wrap(
                    spacing: 6,
                    runSpacing: 4,
                    children: [
                      for (final m in draft.materials)
                        FilterChip(
                          key: ValueKey(
                              'v070-intake-material-${draft.id}-${m.id}'),
                          label: Text(
                            m.id.startsWith('mat_file_')
                                ? m.title
                                : mozeV070Label(context, 'Source text', '来源文字'),
                            overflow: TextOverflow.ellipsis,
                          ),
                          selected: selectedMaterials.contains(m.id),
                          onSelected: (v) => controller.setMaterialSelected(
                              intake, draft.id, m.id, v),
                        ),
                    ],
                  ),
                ),
              if (draft.followUpCondition != null ||
                  draft.forbidAutoSend ||
                  draft.counterpart != null)
                Padding(
                  padding: const EdgeInsets.only(left: 8, top: 6),
                  child: Text(
                    [
                      if (draft.counterpart != null)
                        mozeV070Label(
                            context,
                            'Counterpart: ${draft.counterpart}',
                            '对方：${draft.counterpart}'),
                      if (draft.followUpCondition != null)
                        mozeV070Label(
                            context,
                            'Condition: ${draft.followUpCondition}',
                            '跟进条件：${draft.followUpCondition}'),
                      if (draft.forbidAutoSend)
                        mozeV070Label(context, 'No automatic sending', '不自动发送'),
                    ].join(' · '),
                    style: theme.textTheme.bodySmall
                        ?.copyWith(color: scheme.onSurfaceVariant),
                  ),
                ),
              if (evidence.isNotEmpty)
                Theme(
                  data: theme.copyWith(dividerColor: Colors.transparent),
                  child: ExpansionTile(
                    key: ValueKey('v070-intake-evidence-${draft.id}'),
                    tilePadding: const EdgeInsets.only(left: 8, right: 0),
                    childrenPadding: const EdgeInsets.only(left: 8, right: 4),
                    dense: true,
                    title: Text(
                      mozeV070Label(
                          context,
                          'Why these fields? Show source evidence',
                          '这些字段从哪里来？查看出处'),
                      style: theme.textTheme.bodySmall,
                    ),
                    children: [
                      Align(
                        alignment: Alignment.centerLeft,
                        child: SelectableText(
                          draft.rawText.trim().isEmpty
                              ? '—'
                              : draft.rawText.trim(),
                          style: theme.textTheme.bodySmall,
                        ),
                      ),
                      const SizedBox(height: 4),
                      for (final e in evidence)
                        Align(
                          alignment: Alignment.centerLeft,
                          child: Padding(
                            padding: const EdgeInsets.only(bottom: 3),
                            child: Column(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                Text(
                                  '${e.key}: “${e.value.quote}”'
                                  '${e.value.page != null ? " · p.${e.value.page}" : ""}'
                                  '${e.value.materialId != null ? " · ${e.value.materialId}" : ""}'
                                  '${e.value.hasRegion ? " · 图中区域 (${e.value.left!.round()},${e.value.top!.round()})–(${e.value.right!.round()},${e.value.bottom!.round()})" : ""}',
                                  style: theme.textTheme.labelSmall,
                                ),
                                if (e.value.hasRegion)
                                  _EvidenceRegionPreview(
                                    file: _imageFileForEvidence(
                                      intake,
                                      e.value.materialId,
                                    ),
                                    highlight: e.value,
                                  ),
                              ],
                            ),
                          ),
                        ),
                    ],
                  ),
                ),
              if (draft.startAtMs != null) ...[
                const SizedBox(height: 4),
                Padding(
                  padding: const EdgeInsets.only(left: 8),
                  child: Text(
                    '${preview.earlySourceLabel} · ${preview.prepSourceLabel}',
                    style: theme.textTheme.labelSmall
                        ?.copyWith(color: scheme.onSurfaceVariant),
                  ),
                ),
              ],
              if (preview.travelMissing)
                Padding(
                  padding: const EdgeInsets.only(left: 8, top: 4),
                  child: Text(
                    mozeV070Label(
                      context,
                      'Travel time is missing. Enter minutes or 0 before scheduling.',
                      '缺少路程时间。排入日程前请填写分钟数，或填 0。',
                    ),
                    style: theme.textTheme.bodySmall
                        ?.copyWith(color: scheme.error),
                  ),
                ),
              if (preview.conflicts.isNotEmpty)
                Padding(
                  padding: const EdgeInsets.fromLTRB(8, 6, 0, 0),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      for (final c in preview.conflicts)
                        Text(
                          c.message,
                          style: theme.textTheme.bodySmall
                              ?.copyWith(color: scheme.error),
                        ),
                      if (alternatives.isNotEmpty)
                        Wrap(
                          spacing: 6,
                          runSpacing: 4,
                          children: [
                            for (var i = 0; i < alternatives.length; i++)
                              ActionChip(
                                key: ValueKey('v070-intake-alt-${draft.id}-$i'),
                                label: Text(mozeV070Label(
                                  context,
                                  'Use ${mozeFormatLocalTime(alternatives[i].startAtMs, tz)}',
                                  '改到 ${mozeFormatLocalTime(alternatives[i].startAtMs, tz)}',
                                )),
                                onPressed: () {
                                  final duration = (draft.endAtMs != null &&
                                          draft.startAtMs != null)
                                      ? draft.endAtMs! - draft.startAtMs!
                                      : alternatives[i].endAtMs -
                                          alternatives[i].startAtMs;
                                  onChanged(draft.copyWith(
                                    startAtMs: alternatives[i].startAtMs,
                                    endAtMs:
                                        alternatives[i].startAtMs + duration,
                                  ));
                                },
                              ),
                          ],
                        ),
                    ],
                  ),
                ),
            ],
          ),
        ),
      ),
    );
  }

  MozeV070FileContent? _imageFileForEvidence(
    MozeV070Intake intake,
    String? materialId,
  ) {
    if (materialId == null || !materialId.startsWith('mat_file_')) {
      return null;
    }
    final index = int.tryParse(materialId.substring('mat_file_'.length));
    if (index == null || index <= 0 || index > intake.files.length) {
      return null;
    }
    final file = intake.files[index - 1];
    return file.kind == 'image_ocr' ? file : null;
  }
}

class _EvidenceRegionPreview extends StatefulWidget {
  const _EvidenceRegionPreview({
    required this.file,
    required this.highlight,
  });

  final MozeV070FileContent? file;
  final MozeFieldEvidence highlight;

  @override
  State<_EvidenceRegionPreview> createState() => _EvidenceRegionPreviewState();
}

class _EvidenceRegionPreviewState extends State<_EvidenceRegionPreview> {
  ui.Image? _image;
  bool _failed = false;

  @override
  void initState() {
    super.initState();
    unawaited(_load());
  }

  Future<void> _load() async {
    final path = widget.file?.path.trim() ?? '';
    if (path.isEmpty) {
      if (mounted) setState(() => _failed = true);
      return;
    }
    try {
      final bytes = await File(path).readAsBytes();
      final codec = await ui.instantiateImageCodec(bytes);
      final ui.Image image;
      try {
        image = (await codec.getNextFrame()).image;
      } finally {
        codec.dispose();
      }
      if (!mounted) {
        image.dispose();
        return;
      }
      setState(() => _image = image);
    } catch (_) {
      if (mounted) setState(() => _failed = true);
    }
  }

  @override
  void didUpdateWidget(covariant _EvidenceRegionPreview oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.file?.path != widget.file?.path) {
      _image?.dispose();
      _image = null;
      _failed = false;
      unawaited(_load());
    }
  }

  @override
  void dispose() {
    _image?.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    if (_failed) {
      return Padding(
        padding: const EdgeInsets.only(top: 3),
        child: Text(
          mozeV070Label(
            context,
            'Original image preview unavailable; the original file is still kept.',
            '原图预览不可用；原件仍然保留。',
          ),
          style: Theme.of(context)
              .textTheme
              .labelSmall
              ?.copyWith(color: scheme.onSurfaceVariant),
        ),
      );
    }
    final image = _image;
    if (image == null) {
      return const SizedBox(
          height: 36, child: LinearProgressIndicator(minHeight: 2));
    }
    return Padding(
      padding: const EdgeInsets.only(top: 4, bottom: 4),
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 320),
        child: SizedBox(
          height: 120,
          width: double.infinity,
          child: LayoutBuilder(
            builder: (context, constraints) {
              final source =
                  Size(image.width.toDouble(), image.height.toDouble());
              final destination =
                  Size(constraints.maxWidth, constraints.maxHeight);
              final fitted =
                  applyBoxFit(BoxFit.contain, source, destination).destination;
              final dx = (constraints.maxWidth - fitted.width) / 2;
              final dy = (constraints.maxHeight - fitted.height) / 2;
              final ocrWidth =
                  (widget.file?.ocrWidth ?? image.width).toDouble();
              final ocrHeight =
                  (widget.file?.ocrHeight ?? image.height).toDouble();
              final sx = fitted.width / ocrWidth;
              final sy = fitted.height / ocrHeight;
              final e = widget.highlight;
              final left = dx + (e.left ?? 0.0) * sx;
              final top = dy + (e.top ?? 0.0) * sy;
              final width = ((e.right ?? 0.0) - (e.left ?? 0.0))
                      .clamp(1.0, ocrWidth)
                      .toDouble() *
                  sx;
              final height = ((e.bottom ?? 0.0) - (e.top ?? 0.0))
                      .clamp(1.0, ocrHeight)
                      .toDouble() *
                  sy;
              return ClipRRect(
                borderRadius: BorderRadius.circular(8),
                child: Stack(
                  clipBehavior: Clip.hardEdge,
                  children: [
                    Positioned(
                      left: dx,
                      top: dy,
                      width: fitted.width,
                      height: fitted.height,
                      child: RawImage(image: image, fit: BoxFit.fill),
                    ),
                    Positioned(
                      left: left,
                      top: top,
                      width: width,
                      height: height,
                      child: DecoratedBox(
                        decoration: BoxDecoration(
                          color: scheme.primary.withValues(alpha: 0.16),
                          border: Border.all(color: scheme.primary, width: 2),
                          borderRadius: BorderRadius.circular(3),
                        ),
                      ),
                    ),
                  ],
                ),
              );
            },
          ),
        ),
      ),
    );
  }
}

class _PickField extends StatelessWidget {
  const _PickField({
    super.key,
    required this.label,
    required this.value,
    required this.tz,
    required this.onTap,
  });

  final String label;
  final int? value;
  final int tz;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    return InkWell(
      onTap: onTap,
      borderRadius: BorderRadius.circular(6),
      child: InputDecorator(
        decoration: InputDecoration(
          labelText: label,
          isDense: true,
          border: const OutlineInputBorder(),
          suffixIcon: const Icon(Icons.schedule_outlined, size: 16),
        ),
        child: Text(
          value == null
              ? mozeV070Label(context, 'Not set', '未设置')
              : mozeV070DateTimeText(value!, tz),
          style: Theme.of(context).textTheme.bodySmall,
        ),
      ),
    );
  }
}

class MozeV070IntakeStandalonePage extends StatefulWidget {
  const MozeV070IntakeStandalonePage({
    super.key,
    required this.workspaceScope,
  });

  final String workspaceScope;

  @override
  State<MozeV070IntakeStandalonePage> createState() =>
      _MozeV070IntakeStandalonePageState();
}

class _MozeV070IntakeStandalonePageState
    extends State<MozeV070IntakeStandalonePage> {
  final _controller = MozeV070IntakeController.shared;

  @override
  void initState() {
    super.initState();
    _controller.addListener(_changed);
  }

  @override
  void dispose() {
    _controller.removeListener(_changed);
    super.dispose();
  }

  void _changed() {
    if (mounted) setState(() {});
  }

  @override
  Widget build(BuildContext context) {
    final pending = _controller.pendingFor(widget.workspaceScope);
    return MozeV070PageScaffold(
      title: mozeV070Label(context, 'Shared content', '收到的分享'),
      child: pending.isEmpty
          ? Center(
              child: MozeV070Empty(
                icon: Icons.inbox_outlined,
                title: mozeV070Label(context, 'No pending content', '没有待处理内容'),
                message: mozeV070Label(
                  context,
                  'Share content to Moze again or go back to your conversations.',
                  '可以再次分享给 Moze，或返回会话。',
                ),
                action: FilledButton(
                  onPressed: () => Navigator.maybePop(context),
                  child: Text(mozeV070Label(context, 'Back', '返回')),
                ),
              ),
            )
          : ListView(
              padding: const EdgeInsets.fromLTRB(12, 12, 12, 24),
              children: [
                MozeV070IntakeQueue(
                  workspaceScope: widget.workspaceScope,
                  maxVisible: 6,
                ),
              ],
            ),
    );
  }
}
