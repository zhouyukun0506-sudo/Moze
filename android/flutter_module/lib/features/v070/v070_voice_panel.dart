// Moze 0.7.0 F8 continuous voice surface. Real microphone level, transcript,
// candidate draft, interruption and escaped text fallback; no raw audio saved.
import 'dart:async';

import 'package:material_ui/material_ui.dart';

import 'action_schedule_700.dart';
import 'assistant_store_700.dart';
import 'delegation_voice_700.dart';
import 'island_shell_700.dart';
import 'v070_followups_page.dart';
import 'v070_ui_common.dart';
import 'v070_voice.dart';

class MozeV070VoicePanel extends StatefulWidget {
  const MozeV070VoicePanel({
    super.key,
    required this.workspaceScope,
    this.onInsertText,
    this.onSavedCandidate,
    this.onClose,
    this.onOpenSchedule,
    this.entryVisible = false,
    this.embedded = false,
  });

  final String workspaceScope;
  final ValueChanged<String>? onInsertText;
  final ValueChanged<MozeActionDraft>? onSavedCandidate;
  final VoidCallback? onClose;
  final VoidCallback? onOpenSchedule;
  final bool entryVisible;

  /// When true the panel renders as a row inside the existing composer
  /// surface instead of creating a second floating card.
  final bool embedded;

  @override
  State<MozeV070VoicePanel> createState() => _MozeV070VoicePanelState();
}

class _MozeV070VoicePanelState extends State<MozeV070VoicePanel> {
  static const _islandId = 'voice-panel';
  final _voice = MozeV070VoiceService.shared;
  final _store = MozeAssistant700Store.shared;
  final _islands = MozeV070IslandCoordinator.shared;
  final _text = TextEditingController();
  bool _savingCandidate = false;
  bool _confirming = false;
  String? _error;
  String? _conflict;
  List<MozeScheduleCandidate> _alternatives = const [];
  bool _needsTravelConfirmation = false;
  bool _textEntryOpen = false;
  String? _resultText;
  MozeActionKind? _resultKind;

  @override
  void initState() {
    super.initState();
    _voice.addListener(_changed);
    _islands.register(_islandId);
    unawaited(_voice.refreshPermission());
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) _islands.request(_islandId);
    });
  }

  @override
  void dispose() {
    _voice.removeListener(_changed);
    _islands.unregister(_islandId);
    _text.dispose();
    super.dispose();
  }

  void _changed() {
    if (mounted) setState(() {});
  }

  Future<void> _start(
      {required bool textOnly, bool allowNetwork = false}) async {
    setState(() {
      _error = null;
      _conflict = null;
      _alternatives = const [];
      _needsTravelConfirmation = false;
      _resultText = null;
      _resultKind = null;
    });
    final ok = await _voice.start(
      textOnly: textOnly,
      allowNetwork: allowNetwork,
      resumeDraft: _voice.snapshot.draft,
    );
    if (!ok && mounted) {
      setState(() => _error = _voice.error ?? _voice.notice);
    }
  }

  Future<void> _stop() async {
    await _voice.stop(reason: 'user', keepDraft: true);
    if (mounted) setState(() {});
  }

  Future<void> _interrupt() async {
    await _voice.interruptSpeaking();
    if (mounted) setState(() {});
  }

  Future<void> _switchToTextEntry() async {
    if (_voice.active) {
      await _voice.stop(reason: 'text_continue', keepDraft: true);
    }
    _voice.textOnly = true;
    if (!mounted) return;
    setState(() {
      _textEntryOpen = true;
      _error = null;
    });
  }

  Future<void> _sendTextCorrection() async {
    final raw = _text.text.trim();
    if (raw.isEmpty) return;
    await _voice.sendTextCorrection(
      raw,
      tzOffsetMinutes: DateTime.now().timeZoneOffset.inMinutes,
    );
    _text.clear();
    if (mounted) setState(() => _error = null);
  }

  Future<void> _saveCandidate() async {
    final draft = _voice.snapshot.draft;
    if (draft == null || _savingCandidate) return;
    setState(() => _savingCandidate = true);
    try {
      final candidate = draft.copyWith(confirmed: false);
      await _store.addDraft(widget.workspaceScope, candidate);
      if (mounted) {
        widget.onSavedCandidate?.call(candidate);
        mozeV070Report(
          context,
          mozeV070Label(
            context,
            'Saved as an unconfirmed candidate. Nothing was sent or executed.',
            '已保存为未确认候选；没有发送消息，也没有执行动作。',
          ),
        );
      }
    } catch (e) {
      if (mounted) {
        setState(() => _error = mozeV070FailureText(context, e,
            mozeV070Label(context, 'Could not save candidate', '无法保存候选')));
      }
    } finally {
      if (mounted) setState(() => _savingCandidate = false);
    }
  }

  Future<void> _confirm(
    MozeActionKind kind, {
    bool travelConfirmed = false,
  }) async {
    final draft = _voice.snapshot.draft;
    if (draft == null || _confirming || _voice.active) return;
    final ws = widget.workspaceScope;
    setState(() {
      _confirming = true;
      _error = null;
      _conflict = null;
      _alternatives = const [];
      _needsTravelConfirmation = false;
      _resultText = null;
      _resultKind = null;
    });
    MozeV070FollowUpBinding? binding;
    if (kind == MozeActionKind.followup) {
      binding = await showMozeV070FollowUpBindingSheet(
        context,
        initialTitle: draft.title,
        initialDeliverable: draft.bringItems.isNotEmpty
            ? draft.bringItems.join('、')
            : draft.rawText,
        initialCategory: mozeV070InferFollowUpCategory(draft.rawText),
        initialCounterpart: draft.counterpart,
        initialDueAtMs:
            draft.followUpAtMs ?? draft.deadlineAtMs ?? draft.startAtMs,
        initialEvidenceKind: 'manual',
      );
      if (binding == null) {
        if (mounted) setState(() => _confirming = false);
        return;
      }
    }
    try {
      await _store.ensureLoaded(ws);
      final candidate = draft.copyWith(confirmed: false);
      await _store.addDraft(ws, candidate);
      final now = DateTime.now().millisecondsSinceEpoch;
      if (kind == MozeActionKind.schedule) {
        final preview = _store.previewDraftSchedule(
          ws,
          candidate,
          kind: kind,
          nowMs: now,
        );
        if (preview.travelMissing) {
          if (mounted) {
            setState(() {
              _confirming = false;
              _needsTravelConfirmation = true;
              _error = mozeV070Label(
                context,
                'A location is present but travel time is missing. Enter minutes, or set 0, before scheduling.',
                '填写了地点但缺少路程分钟。请补上；不需要出发提醒时可填 0。',
              );
            });
          }
          return;
        }
        if (preview.conflicts.isNotEmpty) {
          final found = mozeFindAlternativeSlots(
            event: preview.event,
            others: [
              ..._store.eventsFor(ws),
              ..._store.deviceEventsFor(ws),
            ],
            windowStartMs: (candidate.startAtMs ?? now) - 12 * 3600000,
            windowEndMs: (candidate.startAtMs ?? now) + 36 * 3600000,
          ).options;
          if (mounted) {
            setState(() {
              _confirming = false;
              _conflict = preview.conflicts.first.message;
              _alternatives = found;
            });
          }
          return;
        }
      }
      final res = await _store.confirmDraft(
        ws,
        candidate,
        kind: kind,
        nowMs: now,
        bindingAccountId: binding?.accountId,
        bindingThreadId: binding?.threadId,
        counterpartAddress: binding?.counterpartAddress,
        bindingDeviceId: binding?.deviceId,
        travelConfirmed: travelConfirmed,
        sourceMessageId: candidate.sourceEventId,
        sourceThreadId: binding?.threadId,
        deliverableName: binding?.deliverableName,
        deliverableDigest: binding?.deliverableDigest,
        manualEvidence: kind == MozeActionKind.followup &&
            binding?.evidenceKind == 'manual',
      );
      if (!res.ok) {
        if (mounted) {
          setState(() {
            _confirming = false;
            _needsTravelConfirmation = res.needsInput;
            _conflict =
                res.conflicts.isEmpty ? null : res.conflicts.first.message;
            _error = res.message.isEmpty
                ? mozeV070Label(context, 'Could not confirm', '无法确认')
                : res.message;
          });
        }
        return;
      }
      final confirmed = _voice.controller.confirmCandidate() ??
          candidate.copyWith(confirmed: true);
      if (mounted) {
        final resultText = res.message.trim().isEmpty
            ? mozeV070Label(
                context,
                'Confirmed on this device',
                '已在本机确认',
              )
            : res.message;
        setState(() {
          _confirming = false;
          _error = null;
          _conflict = null;
          _alternatives = const [];
          _needsTravelConfirmation = false;
          _resultText = res.alreadyConfirmed
              ? mozeV070Label(
                  context,
                  'Already confirmed earlier · no duplicate was created',
                  '此前已经确认 · 没有重复创建',
                )
              : '$resultText${kind == MozeActionKind.schedule ? "" : " · ${mozeV070Label(context, "nothing was sent", "没有发送任何消息")}"}';
          _resultKind = kind;
        });
        widget.onSavedCandidate?.call(confirmed);
      }
    } catch (e) {
      if (mounted) {
        setState(() {
          _confirming = false;
          _error = mozeV070FailureText(
            context,
            e,
            mozeV070Label(
                context, 'Could not confirm this candidate', '无法确认这个候选'),
          );
        });
      }
    }
  }

  Future<void> _applyAlternative(MozeScheduleCandidate option) async {
    final draft = _voice.snapshot.draft;
    if (draft == null) return;
    final tz = draft.tzOffsetMinutes;
    final local = mozeV070LocalWallClock(option.startAtMs, tz);
    final time =
        '${local.hour.toString().padLeft(2, '0')}:${local.minute.toString().padLeft(2, '0')}';
    // The same voice controller handles the correction, so the candidate
    // identity, attachments and original transcript remain intact.
    await _voice.sendTextCorrection(
      '改到 ${local.month}月${local.day}日 $time，其他不变',
      tzOffsetMinutes: tz,
    );
    if (mounted) {
      setState(() {
        _conflict = null;
        _alternatives = const [];
        _needsTravelConfirmation = false;
        _error = null;
      });
    }
  }

  void _insertTranscript() {
    final draft = _voice.snapshot.draft;
    final text = _voice.snapshot.transcript.trim().isNotEmpty
        ? _voice.snapshot.transcript.trim()
        : (draft?.rawText.trim() ?? '');
    if (text.isEmpty) return;
    widget.onInsertText?.call(text);
    mozeV070Report(
      context,
      mozeV070Label(
        context,
        'Inserted into the composer for editing. It has not been sent.',
        '已填入输入框供继续编辑，尚未发送。',
      ),
    );
  }

  void _dismiss() {
    if (_voice.active) {
      unawaited(_voice.stop(reason: 'dismissed', keepDraft: true));
    }
    if (_voice.snapshot.draft?.confirmed == true) {
      _voice.clearCandidate();
    }
    if (mounted) {
      setState(() {
        _resultText = null;
        _resultKind = null;
      });
    }
    _islands.close(_islandId);
    widget.onClose?.call();
  }

  String _timezoneLabel(int offsetMinutes) {
    final sign = offsetMinutes >= 0 ? '+' : '-';
    final abs = offsetMinutes.abs();
    final h = (abs ~/ 60).toString().padLeft(2, '0');
    final m = (abs % 60).toString().padLeft(2, '0');
    return 'UTC$sign$h:$m';
  }

  String _materialSummary(
    BuildContext context,
    MozeActionMaterial material,
  ) {
    final kind = switch (material.kind) {
      'pdf' => material.page == null ? 'PDF' : 'PDF p.${material.page}',
      'image_ocr' => mozeV070Label(context, 'Offline OCR', '离线识别'),
      'image_no_text' => mozeV070Label(context, 'Image · manual', '图片·手动'),
      'binary' || 'file' => mozeV070Label(context, 'Original file', '原件'),
      _ => mozeV070Label(context, 'Text', '文本'),
    };
    final name = material.title.trim().isEmpty
        ? mozeV070Label(context, 'Untitled source', '未命名来源')
        : material.title.trim();
    return '$kind · $name';
  }

  String _phaseLabel(BuildContext context, MozeVoicePhase phase) =>
      switch (phase) {
        MozeVoicePhase.idle => mozeV070Label(context, 'Voice ready', '语音待开始'),
        MozeVoicePhase.listening => mozeV070Label(
            context, 'Listening · on-device preferred', '正在听取 · 优先本机离线识别'),
        MozeVoicePhase.transcribing =>
          mozeV070Label(context, 'Transcribing', '正在转写'),
        MozeVoicePhase.thinking => mozeV070Label(context, 'Thinking', '正在思考'),
        MozeVoicePhase.speaking => mozeV070Label(context,
            'Speaking summary · interrupt to continue', '正在朗读摘要 · 可打断接着说'),
        MozeVoicePhase.paused => mozeV070Label(context, 'Paused', '已暂停'),
        MozeVoicePhase.ended =>
          mozeV070Label(context, 'Session ended', '本次语音已结束'),
      };

  String _draftLine(BuildContext context, MozeActionDraft draft) {
    final tz = draft.tzOffsetMinutes;
    final parts = <String>[];
    if (draft.startAtMs != null) {
      parts.add(mozeV070DateTimeText(draft.startAtMs!, tz));
    }
    if (draft.location != null && draft.location!.trim().isNotEmpty) {
      parts.add(draft.location!.trim());
    }
    if (draft.bringItems.isNotEmpty) {
      parts.add(mozeV070Label(context, 'Bring ${draft.bringItems.join(", ")}',
          '要带 ${draft.bringItems.join("、")}'));
    }
    final timeline = mozeActionTimeline(draft);
    if (timeline != null) {
      parts.add(mozeV070Label(
        context,
        'Depart ${mozeFormatLocalTime(timeline.departAtMs, tz)}',
        '出发 ${mozeFormatLocalTime(timeline.departAtMs, tz)}',
      ));
    }
    if (draft.followUpAtMs != null) {
      parts.add(mozeV070Label(
        context,
        'Follow-up ${mozeFormatLocalTime(draft.followUpAtMs!, tz)}',
        '跟进 ${mozeFormatLocalTime(draft.followUpAtMs!, tz)}',
      ));
    }
    return parts.isEmpty
        ? draft.title
        : '${draft.title} · ${parts.join(" · ")}';
  }

  Widget _levelBars(BuildContext context, double level) {
    final reduced = MediaQuery.disableAnimationsOf(context);
    final scheme = Theme.of(context).colorScheme;
    const factors = [0.38, 0.62, 0.9, 0.55, 1.0, 0.76, 0.94, 0.58, 0.7, 0.42];
    return SizedBox(
      height: 24,
      width: 88,
      child: Row(
        mainAxisAlignment: MainAxisAlignment.center,
        crossAxisAlignment: CrossAxisAlignment.center,
        children: [
          for (final f in factors)
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: 1.4),
              child: AnimatedContainer(
                duration:
                    reduced ? Duration.zero : const Duration(milliseconds: 90),
                width: 4,
                height: 4 + 18 * level.clamp(0.0, 1.0) * f,
                decoration: BoxDecoration(
                  color: scheme.primary
                      .withValues(alpha: level <= 0.01 ? 0.25 : 0.9),
                  borderRadius: BorderRadius.circular(99),
                ),
              ),
            ),
        ],
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final snapshot = _voice.snapshot;
    final active = _voice.active;
    final draft = snapshot.draft;
    final hasResult = _resultText != null ||
        snapshot.transcript.trim().isNotEmpty ||
        draft != null ||
        (_voice.notice?.trim().isNotEmpty == true) ||
        _voice.error != null;
    if (!widget.entryVisible &&
        !active &&
        !hasResult &&
        !_voice.requiresNetworkConsent) {
      return const SizedBox.shrink();
    }
    final scheme = Theme.of(context).colorScheme;
    final theme = Theme.of(context);
    final networkBlocked =
        _voice.requiresNetworkConsent && !_voice.allowNetworkConsent;
    final status = _phaseLabel(context, snapshot.phase);
    final content = Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Row(children: [
          Icon(
            snapshot.phase == MozeVoicePhase.speaking
                ? Icons.graphic_eq_rounded
                : active
                    ? Icons.mic_rounded
                    : Icons.mic_none_rounded,
            size: 19,
            color: active ? scheme.primary : scheme.onSurfaceVariant,
          ),
          const SizedBox(width: 8),
          Expanded(
            child: Text(
              status,
              key: const ValueKey('v070-voice-status'),
              style: theme.textTheme.bodySmall
                  ?.copyWith(fontWeight: FontWeight.w600),
            ),
          ),
          if (active || _voice.nativeListening)
            _levelBars(context, _voice.level)
          else
            Text(
              _voice.onDeviceAvailable
                  ? mozeV070Label(context, 'On-device', '本机离线')
                  : mozeV070Label(context, 'System speech', '系统语音'),
              style: theme.textTheme.labelSmall
                  ?.copyWith(color: scheme.onSurfaceVariant),
            ),
          IconButton(
            key: const ValueKey('v070-voice-dismiss'),
            tooltip: mozeV070Label(context, 'Close voice panel', '关闭语音面板'),
            visualDensity: VisualDensity.compact,
            onPressed: _dismiss,
            icon: const Icon(Icons.close_rounded, size: 19),
          ),
        ]),
        if (snapshot.interim.trim().isNotEmpty ||
            snapshot.transcript.trim().isNotEmpty) ...[
          const SizedBox(height: 4),
          Text(
            snapshot.transcript.trim().isNotEmpty
                ? snapshot.transcript.trim()
                : snapshot.interim.trim(),
            key: const ValueKey('v070-voice-transcript'),
            style: theme.textTheme.bodySmall,
          ),
        ],
        if (_voice.notice != null && _voice.notice!.trim().isNotEmpty) ...[
          const SizedBox(height: 4),
          Text(
            _voice.notice!,
            style: theme.textTheme.labelSmall
                ?.copyWith(color: scheme.onSurfaceVariant),
          ),
        ],
        if (_voice.error != null || _error != null) ...[
          const SizedBox(height: 4),
          Text(
            _error ?? _voice.error!,
            key: const ValueKey('v070-voice-error'),
            style: theme.textTheme.bodySmall?.copyWith(color: scheme.error),
          ),
        ],
        if (draft != null) ...[
          const SizedBox(height: 6),
          MozeV070IslandSurface(
            tone: MozeV070IslandTone.subtle,
            embedded: widget.embedded,
            padding: widget.embedded
                ? const EdgeInsets.symmetric(horizontal: 10, vertical: 8)
                : const EdgeInsets.all(10),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Text(
                  mozeV070Label(
                      context,
                      draft.confirmed
                          ? 'Confirmed on this device · result recorded'
                          : 'Candidate · not confirmed (no execution yet)',
                      draft.confirmed ? '已在本机确认 · 结果已记录' : '候选动作 · 尚未确认（未执行）'),
                  style: theme.textTheme.labelSmall?.copyWith(
                      color: scheme.primary, fontWeight: FontWeight.w600),
                ),
                const SizedBox(height: 3),
                Text(
                  _draftLine(context, draft),
                  key: const ValueKey('v070-voice-draft'),
                  style: theme.textTheme.bodySmall,
                ),
                if (draft.startAtMs != null || draft.endAtMs != null) ...[
                  const SizedBox(height: 4),
                  Text(
                    [
                      if (draft.startAtMs != null)
                        mozeV070DateTimeText(
                          draft.startAtMs!,
                          draft.tzOffsetMinutes,
                        ),
                      if (draft.endAtMs != null)
                        '– ${mozeFormatLocalTime(draft.endAtMs!, draft.tzOffsetMinutes)}',
                      _timezoneLabel(draft.tzOffsetMinutes),
                    ].join(' '),
                    key: const ValueKey('v070-voice-impact-time'),
                    style: theme.textTheme.labelSmall?.copyWith(
                      color: scheme.onSurfaceVariant,
                    ),
                  ),
                ],
                if (draft.location != null &&
                    draft.location!.trim().isNotEmpty) ...[
                  const SizedBox(height: 2),
                  Text(
                    '${mozeV070Label(context, "Place", "地点")} · ${draft.location}',
                    style: theme.textTheme.labelSmall,
                  ),
                ],
                if (draft.earlyArrivalMinutes != null ||
                    draft.prepMinutes != null) ...[
                  const SizedBox(height: 2),
                  Text(
                    [
                      if (draft.earlyArrivalMinutes != null)
                        mozeV070Label(
                          context,
                          'Arrive ${draft.earlyArrivalMinutes} min early',
                          '提前 ${draft.earlyArrivalMinutes} 分钟到',
                        ),
                      if (draft.prepMinutes != null && draft.prepMinutes! > 0)
                        mozeV070Label(
                          context,
                          'Prep ${draft.prepMinutes} min',
                          '准备 ${draft.prepMinutes} 分钟',
                        ),
                    ].join(' · '),
                    style: theme.textTheme.labelSmall,
                  ),
                ],
                if (draft.materials.isNotEmpty) ...[
                  const SizedBox(height: 4),
                  Text(
                    '${mozeV070Label(context, "Materials", "材料")} · ${draft.materials.map((m) => _materialSummary(context, m)).join(" · ")}',
                    key: const ValueKey('v070-voice-materials'),
                    style: theme.textTheme.labelSmall,
                  ),
                ],
                const SizedBox(height: 4),
                Text(
                  draft.forbidAutoSend
                      ? mozeV070Label(
                          context,
                          'Impact: local candidate only. Auto-send is explicitly forbidden; nothing leaves this device.',
                          '影响：仅本机候选。已明确禁止自动外发；不会把任何内容发给其他设备或联系人。',
                        )
                      : mozeV070Label(
                          context,
                          'Impact: confirmation only creates the chosen local item. It does not send messages, upload files or change another workspace.',
                          '影响：确认只会创建你选择的本地事项；不会发消息、上传文件，也不会改动其他工作区。',
                        ),
                  style: theme.textTheme.labelSmall?.copyWith(
                    color: scheme.onSurfaceVariant,
                  ),
                ),
              ],
            ),
          ),
        ],
        if (_conflict != null) ...[
          const SizedBox(height: 6),
          MozeV070InlineNotice(
            message: _conflict!,
            error: true,
          ),
        ],
        if (_alternatives.isNotEmpty) ...[
          const SizedBox(height: 2),
          Text(
            mozeV070Label(
              context,
              'Alternative slots that keep the meeting duration and travel buffer:',
              '保留会议时长与路程缓冲的可选时段：',
            ),
            style: theme.textTheme.labelSmall,
          ),
          const SizedBox(height: 4),
          Wrap(
            spacing: 8,
            runSpacing: 6,
            children: [
              for (final option in _alternatives)
                OutlinedButton.icon(
                  key: ValueKey(
                    'v070-voice-alternative-${option.startAtMs}',
                  ),
                  onPressed: _confirming
                      ? null
                      : () => unawaited(_applyAlternative(option)),
                  icon: const Icon(Icons.schedule_rounded, size: 16),
                  label: Text(
                    '${mozeV070DateTimeText(option.startAtMs, draft?.tzOffsetMinutes ?? DateTime.now().timeZoneOffset.inMinutes)}–${mozeFormatLocalTime(option.endAtMs, draft?.tzOffsetMinutes ?? DateTime.now().timeZoneOffset.inMinutes)}',
                  ),
                ),
            ],
          ),
        ],
        if (_needsTravelConfirmation) ...[
          const SizedBox(height: 6),
          Wrap(
            spacing: 8,
            runSpacing: 6,
            children: [
              OutlinedButton(
                key: const ValueKey('v070-voice-travel-zero'),
                onPressed: _confirming
                    ? null
                    : () => unawaited(
                          _confirm(
                            MozeActionKind.schedule,
                            travelConfirmed: true,
                          ),
                        ),
                child: Text(mozeV070Label(
                  context,
                  'No travel reminder · schedule now',
                  '不考虑路程 · 直接排入',
                )),
              ),
            ],
          ),
        ],
        if (networkBlocked) ...[
          const SizedBox(height: 8),
          Wrap(
            spacing: 8,
            runSpacing: 6,
            children: [
              FilledButton(
                key: const ValueKey('v070-voice-allow-network'),
                onPressed: () => _start(textOnly: false, allowNetwork: true),
                child: Text(mozeV070Label(
                    context, 'Allow system speech service', '允许系统语音识别（可能联网）')),
              ),
              OutlinedButton(
                key: const ValueKey('v070-voice-text-only'),
                onPressed: () => unawaited(_switchToTextEntry()),
                child: Text(mozeV070Label(
                  context,
                  'Type instead',
                  '改用文字继续',
                )),
              ),
            ],
          ),
        ],
        if (draft?.confirmed != true) ...[
          const SizedBox(height: 8),
          Wrap(
            spacing: 8,
            runSpacing: 6,
            crossAxisAlignment: WrapCrossAlignment.center,
            children: [
              if (!active) ...[
                FilledButton.icon(
                  key: const ValueKey('v070-voice-start'),
                  onPressed: _voice.busyStarting
                      ? null
                      : () => _start(textOnly: false),
                  icon: const Icon(Icons.mic_rounded, size: 17),
                  label: Text(
                    draft != null
                        ? mozeV070Label(
                            context,
                            'Continue by voice',
                            '继续说',
                          )
                        : mozeV070Label(
                            context,
                            'Start continuous voice',
                            '开始连续语音',
                          ),
                  ),
                ),
                OutlinedButton(
                  key: const ValueKey('v070-voice-start-text'),
                  onPressed:
                      _voice.busyStarting ? null : () => _start(textOnly: true),
                  child: Text(mozeV070Label(context, 'Text only', '仅出文字')),
                ),
              ] else if (snapshot.phase == MozeVoicePhase.speaking) ...[
                FilledButton.icon(
                  key: const ValueKey('v070-voice-interrupt'),
                  onPressed: () => unawaited(_interrupt()),
                  icon: const Icon(Icons.stop_circle_outlined, size: 18),
                  label: Text(mozeV070Label(
                      context, 'Interrupt & keep talking', '打断并接着说')),
                ),
                OutlinedButton.icon(
                  key: const ValueKey('v070-voice-stop'),
                  onPressed: () => unawaited(_stop()),
                  icon: const Icon(Icons.stop_rounded, size: 18),
                  label: Text(mozeV070Label(context, 'End', '结束')),
                ),
                if (!_voice.textOnly)
                  TextButton(
                    key: const ValueKey('v070-voice-to-text'),
                    onPressed: () => unawaited(_switchToTextEntry()),
                    child: Text(mozeV070Label(
                      context,
                      'Type instead',
                      '改用文字继续',
                    )),
                  ),
              ] else ...[
                OutlinedButton.icon(
                  key: const ValueKey('v070-voice-stop'),
                  onPressed: () => unawaited(_stop()),
                  icon: const Icon(Icons.stop_rounded, size: 18),
                  label: Text(mozeV070Label(context, 'Pause / end', '暂停/结束')),
                ),
                if (!_voice.textOnly)
                  TextButton(
                    key: const ValueKey('v070-voice-to-text'),
                    onPressed: () => unawaited(_switchToTextEntry()),
                    child: Text(mozeV070Label(
                      context,
                      'Type instead',
                      '改用文字继续',
                    )),
                  ),
                Text(
                  _voice.onDeviceAvailable
                      ? mozeV070Label(context, 'On-device preferred', '优先本机离线')
                      : mozeV070Label(
                          context, 'System speech service', '系统语音服务'),
                  style: theme.textTheme.labelSmall
                      ?.copyWith(color: scheme.onSurfaceVariant),
                ),
              ],
            ],
          ),
        ],
        if (draft != null && !_voice.active && !draft.confirmed) ...[
          const SizedBox(height: 8),
          Text(
            mozeV070Label(
              context,
              'Choose what to do after reviewing the candidate:',
              '核对候选后选择要做什么：',
            ),
            style: theme.textTheme.labelSmall?.copyWith(
              color: scheme.onSurfaceVariant,
            ),
          ),
          const SizedBox(height: 4),
          Wrap(
            spacing: 8,
            runSpacing: 6,
            children: [
              FilledButton.icon(
                key: const ValueKey('v070-voice-confirm-schedule'),
                onPressed: _confirming || _savingCandidate
                    ? null
                    : () => unawaited(
                          _confirm(MozeActionKind.schedule),
                        ),
                icon: const Icon(Icons.event_available_rounded, size: 17),
                label: Text(mozeV070Label(
                  context,
                  'Schedule on this device',
                  '排入本机日程',
                )),
              ),
              OutlinedButton(
                key: const ValueKey('v070-voice-confirm-todo'),
                onPressed: _confirming || _savingCandidate
                    ? null
                    : () => unawaited(
                          _confirm(MozeActionKind.todo),
                        ),
                child: Text(mozeV070Label(
                  context,
                  'Save as todo',
                  '只存待办',
                )),
              ),
              OutlinedButton(
                key: const ValueKey('v070-voice-confirm-followup'),
                onPressed: _confirming || _savingCandidate
                    ? null
                    : () => unawaited(
                          _confirm(MozeActionKind.followup),
                        ),
                child: Text(mozeV070Label(
                  context,
                  'Enable follow-up',
                  '设置跟进',
                )),
              ),
              OutlinedButton(
                key: const ValueKey('v070-voice-save-candidate'),
                onPressed: _savingCandidate || _confirming
                    ? null
                    : () => unawaited(_saveCandidate()),
                child: Text(mozeV070Label(
                  context,
                  'Save unconfirmed',
                  '保存为未确认候选',
                )),
              ),
              TextButton(
                key: const ValueKey('v070-voice-edit-text'),
                onPressed: _insertTranscript,
                child: Text(mozeV070Label(
                  context,
                  'Edit in composer',
                  '填入输入框编辑',
                )),
              ),
            ],
          ),
        ],
        if (_resultText != null) ...[
          const SizedBox(height: 8),
          MozeV070IslandSurface(
            key: const ValueKey('v070-voice-result'),
            tone: MozeV070IslandTone.attention,
            padding: const EdgeInsets.all(10),
            child: Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Icon(
                  Icons.check_circle_outline_rounded,
                  size: 19,
                  color: scheme.primary,
                ),
                const SizedBox(width: 8),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        _resultText!,
                        style: theme.textTheme.bodySmall?.copyWith(
                          fontWeight: FontWeight.w600,
                        ),
                      ),
                      if (_resultKind == MozeActionKind.schedule &&
                          widget.onOpenSchedule != null)
                        Padding(
                          padding: const EdgeInsets.only(top: 4),
                          child: TextButton.icon(
                            key: const ValueKey(
                              'v070-voice-open-schedule',
                            ),
                            onPressed: widget.onOpenSchedule,
                            icon: const Icon(
                              Icons.calendar_month_outlined,
                              size: 17,
                            ),
                            label: Text(mozeV070Label(
                              context,
                              'Open my schedule',
                              '打开个人安排',
                            )),
                          ),
                        ),
                    ],
                  ),
                ),
                IconButton(
                  tooltip: mozeV070Label(context, 'Dismiss result', '收起结果'),
                  visualDensity: VisualDensity.compact,
                  onPressed: () {
                    setState(() {
                      _resultText = null;
                      _resultKind = null;
                    });
                    widget.onClose?.call();
                  },
                  icon: const Icon(Icons.close_rounded, size: 18),
                ),
              ],
            ),
          ),
        ],
        if (active ||
            draft != null ||
            snapshot.transcript.trim().isNotEmpty ||
            _textEntryOpen ||
            _voice.error != null) ...[
          const SizedBox(height: 6),
          Row(children: [
            Expanded(
              child: TextField(
                key: const ValueKey('v070-voice-text-correction'),
                controller: _text,
                onSubmitted: (_) => unawaited(_sendTextCorrection()),
                decoration: InputDecoration(
                  isDense: true,
                  border: const OutlineInputBorder(),
                  hintText: mozeV070Label(
                    context,
                    'Type a correction instead, e.g. “change to 4 pm, place unchanged”',
                    '改用文字改口，例如“改成四点，地点不变”',
                  ),
                ),
              ),
            ),
            IconButton(
              key: const ValueKey('v070-voice-send-text'),
              tooltip: mozeV070Label(context, 'Apply text correction', '用文字改口'),
              onPressed: () => unawaited(_sendTextCorrection()),
              icon: const Icon(Icons.send_rounded, size: 19),
            ),
          ]),
        ],
        const SizedBox(height: 4),
        Text(
          mozeV070Label(
            context,
            _voice.supportsNaturalBargeIn
                ? 'No raw audio is stored. Local speech synthesis is preferred. Reliable echo cancellation enables spoken barge-in. Speaking only changes a candidate; nothing is confirmed, sent or executed without your explicit action.'
                : 'No raw audio is stored and summary playback uses an installed local voice only; if none supports this language it stops and keeps the text path. Use the button to interrupt and keep talking (automatic echo barge-in is off). Speaking only changes a candidate; nothing is confirmed, sent or executed without your explicit action.',
            _voice.supportsNaturalBargeIn
                ? '不保存原始录音，优先使用本机语音合成；可靠回声处理已启用时可说话打断。说话只会生成/修改候选；没有你明确确认，不会发送或执行。'
                : '不保存原始录音；摘要朗读只使用本机已安装语音，没有该语言语音时会停下并保留文字入口。当前用“打断并接着说”按钮打断，不启用自动回声打断。说话只会生成/修改候选；没有你明确确认，不会发送或执行。',
          ),
          style: theme.textTheme.labelSmall
              ?.copyWith(color: scheme.onSurfaceVariant),
        ),
      ],
    );
    final surface = widget.embedded
        ? Padding(
            key: const ValueKey('v070-voice-panel'),
            padding: const EdgeInsets.fromLTRB(4, 2, 4, 4),
            child: content,
          )
        : MozeV070IslandSurface(
            key: const ValueKey('v070-voice-panel'),
            tone: active
                ? MozeV070IslandTone.attention
                : MozeV070IslandTone.normal,
            child: content,
          );
    return MozeV070InlineBody(
      expanded: true,
      onEscape: _dismiss,
      child: surface,
    );
  }
}
