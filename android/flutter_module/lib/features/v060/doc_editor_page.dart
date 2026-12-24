import 'dart:async';

import 'package:flutter/foundation.dart' show TargetPlatform, defaultTargetPlatform;
import 'package:flutter/services.dart' show LogicalKeyboardKey;
import 'package:material_ui/material_ui.dart';

import '../../core/moze_bridge.dart';
import '../../moze_selectable_text.dart';
import '../../widgets/moze_product_components.dart';
import 'answer_compare.dart';
import 'editable_doc.dart';
import 'source_ref.dart';

Color _docHairline(BuildContext context) =>
    DividerTheme.of(context).color ??
    Theme.of(context).colorScheme.onSurface.withValues(alpha: .14);

/// UI 6 + UI 7 + UI 8 + F4: Editable document workspace view (full screen or Mac split pane).
class MozeEditableDocView extends StatefulWidget {
  const MozeEditableDocView({
    super.key,
    required this.store,
    required this.workspaceScope,
    required this.docId,
    this.highlightVersionId,
    required this.onClose,
    this.onJumpToSource,
    this.onJumpToSourceWithPara,
    this.onRestoreSuccessBanner,
    this.onContinueOnDevice,
    this.onRemindDocVersion,
    this.onCreateBlankDoc,
    this.onOpenDoc,
  });

  final MozeEditableDocStore store;
  final String workspaceScope;
  final String docId;
  final String? highlightVersionId;
  final VoidCallback onClose;
  final ValueChanged<MozeSourceRef>? onJumpToSource;
  final void Function(MozeSourceRef source, int paragraphNumber)?
      onJumpToSourceWithPara;
  final VoidCallback? onRestoreSuccessBanner;
  final ValueChanged<MozeEditableDoc>? onContinueOnDevice;
  final void Function(MozeEditableDoc doc, MozeDocVersion? version)?
      onRemindDocVersion;
  final VoidCallback? onCreateBlankDoc;
  final ValueChanged<String>? onOpenDoc;

  @override
  State<MozeEditableDocView> createState() => _MozeEditableDocViewState();
}

enum _DocAction {
  preview,
  saveVersion,
  newBlank,
  remind,
  continueDevice,
  history,
  export,
}

class _MozeEditableDocViewState extends State<MozeEditableDocView> {
  final TextEditingController _titleController = TextEditingController();
  final TextEditingController _bodyController = TextEditingController();
  final ScrollController _bodyScrollController = ScrollController();
  bool _previewMode = false;
  bool _showHistory = false;
  MozeSourceRef? _returnedSource;
  int? _returnedParagraphNumber;
  int? _previewingVersionIdx;
  String? _diffVersionAId;
  String? _diffVersionBId;
  String? _loadedDocId;
  String? _lastDocSignature;
  double _panelWidth = 840;
  Timer? _savedChipTimer;
  bool _savedChipFaded = false;
  bool _savedChipHidden = false;
  MozeDocSaveState _lastSaveState = MozeDocSaveState.idle;

  @override
  void initState() {
    super.initState();
    widget.store.addListener(_onStoreChanged);
    _syncControllersFromStore(force: true);
  }

  @override
  void didUpdateWidget(covariant MozeEditableDocView oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.docId != widget.docId ||
        oldWidget.workspaceScope != widget.workspaceScope) {
      _syncControllersFromStore(force: true);
    }
  }

  @override
  void dispose() {
    widget.store.removeListener(_onStoreChanged);
    _savedChipTimer?.cancel();
    _titleController.dispose();
    _bodyController.dispose();
    _bodyScrollController.dispose();
    super.dispose();
  }

  void _onStoreChanged() {
    _handleSaveState(widget.store.saveStateOf(widget.docId));
    _syncControllersFromStore(force: false);
    if (mounted) setState(() {});
  }

  /// Keeps the status slot stable while saving and lets a finished "Saved"
  /// pill fade out before the narrow top bar returns its width to the title.
  void _handleSaveState(MozeDocSaveState state) {
    if (state == _lastSaveState) return;
    _lastSaveState = state;
    _savedChipTimer?.cancel();
    _savedChipFaded = false;
    _savedChipHidden = false;
    if (state == MozeDocSaveState.saved) {
      _savedChipTimer = Timer(const Duration(milliseconds: 1400), () {
        if (!mounted || _lastSaveState != MozeDocSaveState.saved) return;
        setState(() => _savedChipFaded = true);
      });
    }
  }

  bool _showSaveChip(MozeDocSaveState state) {
    if (state == MozeDocSaveState.idle) return false;
    if (state == MozeDocSaveState.saved) return !_savedChipHidden;
    return true;
  }

  void _syncControllersFromStore({required bool force}) {
    final doc = widget.store.docById(widget.workspaceScope, widget.docId);
    if (doc == null) return;
    final sig = '${doc.id}:${doc.updatedAtMs}:${doc.paragraphs.length}';
    final composing = _bodyController.value.composing.isValid &&
        !_bodyController.value.composing.isCollapsed;
    final titleComposing = _titleController.value.composing.isValid &&
        !_titleController.value.composing.isCollapsed;
    if (!force && (_loadedDocId == doc.id && (composing || titleComposing))) {
      return;
    }
    if (force || _loadedDocId != doc.id || _lastDocSignature != sig) {
      final markdown = doc.paragraphs.map((p) => p.text).join('\n\n');
      if (!titleComposing && _titleController.text != doc.title) {
        _titleController.text = doc.title;
      }
      if (force || _bodyController.text != markdown) {
        final prevSel = _bodyController.selection;
        _bodyController.text = markdown;
        if (prevSel.isValid && prevSel.end <= markdown.length && !force) {
          _bodyController.selection = prevSel;
        }
      }
      _loadedDocId = doc.id;
      _lastDocSignature = sig;
    }
  }

  void _commitDraft({Duration debounce = const Duration(milliseconds: 900)}) {
    // IME composition protection: never rewrite controller mid-composition.
    if (_bodyController.value.composing.isValid &&
        !_bodyController.value.composing.isCollapsed) {
      return;
    }
    widget.store.updateMarkdown(
      widget.workspaceScope,
      widget.docId,
      title: _titleController.text.trim(),
      markdown: _bodyController.text,
      debounce: debounce,
    );
  }

  @override
  Widget build(BuildContext context) {
    final doc = widget.store.docById(widget.workspaceScope, widget.docId);
    if (doc == null) {
      return Center(
        child: MozeFeedback(
          kind: MozeFeedbackKind.empty,
          title: mozeT(context, 'Document not found', '未找到文稿'),
          actionLabel: mozeT(context, 'Close', '返回'),
          onAction: widget.onClose,
        ),
      );
    }

    final saveState = widget.store.saveStateOf(doc.id);
    final saveError = widget.store.saveErrorOf(doc.id);
    _handleSaveState(saveState);

    final body = LayoutBuilder(builder: (context, constraints) {
      _panelWidth = constraints.maxWidth;
      return Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          _buildTopBar(context, doc, saveState),
          if (saveState == MozeDocSaveState.conflict ||
              saveState == MozeDocSaveState.diskFull ||
              saveState == MozeDocSaveState.failed)
            Padding(
              padding: const EdgeInsets.fromLTRB(
                MozeStyle.gutter,
                8,
                MozeStyle.gutter,
                0,
              ),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  MozeFeedback(
                    kind: MozeFeedbackKind.error,
                    title: saveError ??
                        mozeT(context, 'Document save error', '文稿保存遇到问题'),
                    actionLabel: mozeT(context, 'Retry save', '立即重试'),
                    onAction: () => widget.store.persistWorkspace(
                      widget.workspaceScope,
                      docId: doc.id,
                    ),
                  ),
                  if (saveState == MozeDocSaveState.conflict)
                    Builder(builder: (ctx) {
                      final conflictCopy = widget.store
                          .docsFor(widget.workspaceScope)
                          .cast<MozeEditableDoc?>()
                          .firstWhere(
                            (d) =>
                                d != null &&
                                d.id != doc.id &&
                                d.title.contains('(Conflict copy)'),
                            orElse: () => null,
                          );
                      if (conflictCopy == null || widget.onOpenDoc == null) {
                        return const SizedBox.shrink();
                      }
                      return Align(
                        alignment: Alignment.centerRight,
                        child: TextButton.icon(
                          onPressed: () => widget.onOpenDoc!(conflictCopy.id),
                          icon: const Icon(Icons.difference_outlined, size: 16),
                          label: Text(
                            mozeT(ctx, 'View conflict copy', '查看冲突副本'),
                          ),
                        ),
                      );
                    }),
                ],
              ),
            ),
          // UI 6: Top jump-back pill when returning from a citation source message.
          if (_returnedSource != null)
            _buildReturnBanner(context, _returnedParagraphNumber ?? 1),
          Expanded(
            child: Row(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Expanded(
                  child: _previewMode
                      ? _buildPreviewAndParagraphCitations(context, doc)
                      : _buildEditorBody(context, doc),
                ),
                if (_showHistory && _panelWidth >= 620)
                  SizedBox(
                    width: 300,
                    child: DecoratedBox(
                      decoration: BoxDecoration(
                        border: Border(
                          left: BorderSide(color: _docHairline(context)),
                        ),
                      ),
                      child: _buildVersionHistoryPanel(context, doc),
                    ),
                  ),
              ],
            ),
          ),
        ],
      );
    });
    return CallbackShortcuts(
      bindings: <ShortcutActivator, VoidCallback>{
        const SingleActivator(LogicalKeyboardKey.escape): _handleEscapeKey,
      },
      child: Focus(autofocus: false, child: body),
    );
  }

  void _handleEscapeKey() {
    if (_showHistory) {
      setState(() => _showHistory = false);
      return;
    }
    if (_previewMode) {
      setState(() => _previewMode = false);
      return;
    }
    if (_returnedSource != null) {
      setState(() {
        _returnedSource = null;
        _returnedParagraphNumber = null;
      });
      return;
    }
    _commitDraft(debounce: Duration.zero);
    widget.onClose();
  }

  String _actionLabel(BuildContext context, _DocAction action) =>
      switch (action) {
        _DocAction.preview => _previewMode
            ? mozeT(context, 'Edit Markdown', '切回编辑')
            : mozeT(context, 'Preview & citations', '预览与引用'),
        _DocAction.saveVersion => mozeT(context, 'Save version', '保存版本'),
        _DocAction.newBlank => mozeT(context, 'New blank doc', '新建空稿'),
        _DocAction.remind => mozeT(context, 'Remind me later', '稍后提醒'),
        _DocAction.continueDevice =>
          mozeT(context, 'Continue on another device', '在另一台设备继续'),
        _DocAction.history => mozeT(context, 'Version history', '版本历史'),
        _DocAction.export => mozeT(context, 'Export', '导出'),
      };

  IconData _actionIcon(_DocAction action) => switch (action) {
        _DocAction.preview =>
          _previewMode ? Icons.edit_outlined : Icons.visibility_outlined,
        _DocAction.saveVersion => Icons.bookmark_add_outlined,
        _DocAction.newBlank => Icons.note_add_outlined,
        _DocAction.remind => Icons.alarm_add_rounded,
        _DocAction.continueDevice => Icons.devices_rounded,
        _DocAction.history => Icons.history_rounded,
        _DocAction.export => Icons.ios_share_rounded,
      };

  void _runDocAction(_DocAction action, MozeEditableDoc doc) {
    switch (action) {
      case _DocAction.preview:
        if (!_previewMode) _commitDraft(debounce: Duration.zero);
        setState(() => _previewMode = !_previewMode);
      case _DocAction.saveVersion:
        unawaited(_promptSaveNamedVersion(context, doc));
      case _DocAction.newBlank:
        _commitDraft(debounce: Duration.zero);
        widget.onCreateBlankDoc?.call();
      case _DocAction.remind:
        widget.onRemindDocVersion?.call(
          doc,
          doc.versions.isNotEmpty ? doc.versions.last : null,
        );
      case _DocAction.continueDevice:
        _commitDraft(debounce: Duration.zero);
        widget.onContinueOnDevice?.call(doc);
      case _DocAction.history:
        if (_panelWidth >= 620) {
          setState(() => _showHistory = !_showHistory);
        } else {
          unawaited(_openHistorySheet(doc));
        }
      case _DocAction.export:
        unawaited(_showExportDialog(context, doc));
    }
  }

  Widget _docActionButton(
    BuildContext context,
    MozeEditableDoc doc,
    _DocAction action, {
    bool active = false,
  }) {
    return SizedBox(
      key: ValueKey('doc-action-wrap-${action.name}'),
      width: 48,
      height: 48,
      child: IconButton(
        key: ValueKey('doc-action-${action.name}'),
        constraints: const BoxConstraints.tightFor(width: 48, height: 48),
        padding: EdgeInsets.zero,
        tooltip: _actionLabel(context, action),
        icon: Icon(
          _actionIcon(action),
          color: active ? MozeStyle.color(context, MozeTone.active) : null,
        ),
        onPressed: () => _runDocAction(action, doc),
      ),
    );
  }

  Widget _buildTopBar(
    BuildContext context,
    MozeEditableDoc doc,
    MozeDocSaveState saveState,
  ) {
    return Container(
      padding: const EdgeInsets.symmetric(
        horizontal: MozeStyle.gutter,
        vertical: 8,
      ),
      decoration: BoxDecoration(
        border: Border(bottom: BorderSide(color: _docHairline(context)))),
      child: LayoutBuilder(builder: (context, constraints) {
        final width = constraints.maxWidth;
        final showChip = _showSaveChip(saveState);
        const button = 48.0;
        const chipWidth = 96.0;
        final availableActions = <_DocAction>[
          _DocAction.preview,
          _DocAction.saveVersion,
          if (widget.onCreateBlankDoc != null) _DocAction.newBlank,
          if (widget.onRemindDocVersion != null) _DocAction.remind,
          if (widget.onContinueOnDevice != null) _DocAction.continueDevice,
          _DocAction.history,
          _DocAction.export,
        ];
        const preference = <_DocAction>[
          _DocAction.preview,
          _DocAction.saveVersion,
          _DocAction.history,
          _DocAction.export,
          _DocAction.newBlank,
          _DocAction.remind,
          _DocAction.continueDevice,
        ];
        // Reserve room for back, a 48dp title floor, the 96dp status slot
        // and the More button before exposing direct toolbar buttons. The
        // slot is reserved in this calculation even after a saved pill fades
        // so buttons never jump and the freed width goes back to the title.
        var available = width - (button * 2 + 48.0 + chipWidth);
        final direct = <_DocAction>{};
        for (final action in preference) {
          if (!availableActions.contains(action)) continue;
          if (available >= button) {
            direct.add(action);
            available -= button;
          }
        }
        final menuActions = [
          for (final action in preference)
            if (availableActions.contains(action) && !direct.contains(action))
              action,
        ];
        return Row(
          children: [
            SizedBox(
              key: const ValueKey('doc-back-wrap'),
              width: 48,
              height: 48,
              child: IconButton(
                key: const ValueKey('doc-back-button'),
                constraints:
                    const BoxConstraints.tightFor(width: 48, height: 48),
                padding: EdgeInsets.zero,
                tooltip: mozeT(context, 'Back', '返回'),
                icon: const Icon(Icons.arrow_back_rounded),
                onPressed: () {
                  _commitDraft(debounce: Duration.zero);
                  widget.onClose();
                },
              ),
            ),
            Expanded(
              key: const ValueKey('doc-title-wrap'),
              child: TextField(
                key: const ValueKey('doc-title-field'),
                controller: _titleController,
                decoration: InputDecoration(
                  isDense: true,
                  border: InputBorder.none,
                  hintText: mozeT(context, 'Untitled document', '未命名文稿'),
                ),
                style: Theme.of(context).textTheme.titleMedium,
                onChanged: (_) {
                  final composing = _titleController.value.composing.isValid &&
                      !_titleController.value.composing.isCollapsed;
                  if (!composing) _commitDraft();
                },
              ),
            ),
            if (showChip)
              SizedBox(
                key: const ValueKey('doc-status-slot'),
                width: chipWidth,
                child: Align(
                  alignment: Alignment.centerRight,
                  child: AnimatedOpacity(
                    duration: MediaQuery.disableAnimationsOf(context)
                        ? Duration.zero
                        : const Duration(milliseconds: 220),
                    opacity: saveState == MozeDocSaveState.saved &&
                            _savedChipFaded
                        ? 0.0
                        : 1.0,
                    onEnd: () {
                      if (!mounted ||
                          _lastSaveState != MozeDocSaveState.saved ||
                          !_savedChipFaded ||
                          _savedChipHidden) {
                        return;
                      }
                      setState(() => _savedChipHidden = true);
                    },
                    child: _SaveStatusChip(state: saveState),
                  ),
                ),
              ),
            for (final action in direct)
              _docActionButton(
                context,
                doc,
                action,
                active: action == _DocAction.history && _showHistory,
              ),
            SizedBox(
              key: const ValueKey('doc-more-wrap'),
              width: 48,
              height: 48,
              child: PopupMenuButton<_DocAction>(
                key: const ValueKey('doc-more-menu'),
                enabled: menuActions.isNotEmpty,
                tooltip: mozeT(context, 'More document actions', '更多文稿操作'),
                padding: EdgeInsets.zero,
                icon: const Icon(Icons.more_horiz_rounded),
                onSelected: (action) => _runDocAction(action, doc),
                itemBuilder: (menuContext) => [
                  for (final action in menuActions)
                    PopupMenuItem<_DocAction>(
                      key: ValueKey('doc-menu-${action.name}'),
                      value: action,
                      height: 48,
                      child: Row(children: [
                        Icon(_actionIcon(action), size: 20),
                        const SizedBox(width: 12),
                        Expanded(child: Text(_actionLabel(menuContext, action))),
                      ]),
                    ),
                ],
              ),
            ),
          ],
        );
      }),
    );
  }

  Future<void> _openHistorySheet(MozeEditableDoc doc) async {
    await showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      showDragHandle: true,
      builder: (sheetCtx) => SafeArea(
        child: SizedBox(
          key: const ValueKey('doc-history-sheet'),
          height: MediaQuery.sizeOf(sheetCtx).height * 0.66,
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Padding(
                padding: const EdgeInsetsDirectional.fromSTEB(16, 0, 8, 4),
                child: Row(children: [
                  Expanded(
                    child: Text(
                      mozeT(sheetCtx, 'Version history', '版本历史'),
                      style: Theme.of(sheetCtx).textTheme.titleMedium,
                    ),
                  ),
                  CloseButton(
                    onPressed: () => Navigator.of(sheetCtx).pop(),
                  ),
                ]),
              ),
              Expanded(child: _buildVersionHistoryPanel(sheetCtx, doc)),
            ],
          ),
        ),
      ),
    );
  }


  Widget _buildReturnBanner(BuildContext context, int paragraphNumber) {
    final scheme = Theme.of(context).colorScheme;
    return Container(
      padding: const EdgeInsets.symmetric(
        horizontal: MozeStyle.gutter,
        vertical: 6,
      ),
      color: scheme.surfaceContainerHighest.withValues(alpha: 0.6),
      child: Row(
        children: [
          const Icon(Icons.north_west_rounded, size: 16),
          const SizedBox(width: 8),
          Expanded(
            child: Text(
              mozeT(
                context,
                'Back to paragraph $paragraphNumber',
                '回到第 $paragraphNumber 段',
              ),
              style: Theme.of(context).textTheme.bodySmall,
            ),
          ),
          TextButton(
            onPressed: () => setState(() {
              _returnedSource = null;
              _returnedParagraphNumber = null;
            }),
            child: Text(mozeT(context, 'Dismiss', '收起')),
          ),
        ],
      ),
    );
  }

  Widget _buildEditorBody(BuildContext context, MozeEditableDoc doc) {
    return ListView(
      key: const ValueKey('doc-editor-list'),
      controller: _bodyScrollController,
      padding: const EdgeInsets.all(MozeStyle.gutter),
      children: [
        TextField(
          key: const ValueKey('doc-body-field'),
          controller: _bodyController,
          maxLines: null,
          minLines: 14,
          keyboardType: TextInputType.multiline,
          decoration: InputDecoration(
            border: const OutlineInputBorder(),
            hintText: mozeT(
              context,
              'Write or refine Markdown here…',
              '在这里编辑文稿内容（支持 Markdown）…',
            ),
          ),
          onChanged: (_) => _commitDraft(),
        ),
        if (doc.distinctSources.isNotEmpty) ...[
          const SizedBox(height: MozeStyle.gutter),
          MozeSectionHeader(
            mozeT(context, 'Sources referenced', '保留的来源引用'),
          ),
          const SizedBox(height: MozeStyle.gap),
          Wrap(
            spacing: 8,
            runSpacing: 6,
            children: [
              for (var i = 0; i < doc.distinctSources.length; i++)
                ActionChip(
                  avatar: Text('[${i + 1}]'),
                  label: Text(
                    doc.distinctSources[i].redactedLabel(includeSource: true),
                  ),
                  onPressed: widget.onJumpToSource == null
                      ? null
                      : () {
                          final src = doc.distinctSources[i];
                          setState(() {
                            _returnedSource = src;
                            _returnedParagraphNumber = i + 1;
                          });
                          widget.onJumpToSource!(src);
                        },
                ),
            ],
          ),
        ],
      ],
    );
  }

  Widget _buildPreviewAndParagraphCitations(
    BuildContext context,
    MozeEditableDoc doc,
  ) {
    return ListView.separated(
      key: ValueKey('doc-preview-list-${doc.id}'),
      padding: const EdgeInsets.all(MozeStyle.gutter),
      itemCount: doc.paragraphs.length,
      separatorBuilder: (_, __) => const SizedBox(height: MozeStyle.inset),
      itemBuilder: (ctx, index) {
        final p = doc.paragraphs[index];
        return Container(
          padding: const EdgeInsets.all(MozeStyle.inset),
          decoration: BoxDecoration(
            borderRadius: BorderRadius.circular(10),
            border: Border.all(color: _docHairline(ctx)),
          ),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              _SafeMarkdownBlockView(text: p.text),
              if (p.source != null) ...[
                const SizedBox(height: 6),
                ActionChip(
                  avatar: Text(
                    p.sourceNumber != null ? '[${p.sourceNumber}]' : '↗',
                  ),
                  label: Text(p.source!.redactedLabel(includeSource: true)),
                  onPressed: widget.onJumpToSource == null &&
                          widget.onJumpToSourceWithPara == null
                      ? null
                      : () {
                          final src = p.source!;
                          final pNum = index + 1;
                          setState(() {
                            _returnedSource = src;
                            _returnedParagraphNumber = pNum;
                          });
                          if (widget.onJumpToSourceWithPara != null) {
                            widget.onJumpToSourceWithPara!(src, pNum);
                          } else {
                            widget.onJumpToSource?.call(src);
                          }
                        },
                ),
              ],
            ],
          ),
        );
      },
    );
  }

  /// UI 8: Version history panel supporting single-paragraph preview & selective restore.
  Widget _buildVersionHistoryPanel(
    BuildContext context,
    MozeEditableDoc doc,
  ) {
    final versions = doc.versions.reversed.toList(growable: false);
    if (versions.isEmpty) {
      return Center(
        child: MozeFeedback(
          kind: MozeFeedbackKind.empty,
          title: mozeT(context, 'No saved versions yet', '暂无历史版本'),
        ),
      );
    }
    return ListView.separated(
      padding: const EdgeInsets.all(MozeStyle.inset),
      itemCount: versions.length + (versions.length >= 2 ? 1 : 0),
      separatorBuilder: (_, __) => const SizedBox(height: 8),
      itemBuilder: (ctx, rawIdx) {
        if (versions.length >= 2 && rawIdx == 0) {
          return _buildVersionDiffLauncher(ctx, versions);
        }
        final idx = versions.length >= 2 ? rawIdx - 1 : rawIdx;
        final v = versions[idx];
        final isHighlighted = v.versionId == widget.highlightVersionId;
        final isPreviewing = _previewingVersionIdx == idx;
        return Container(
          padding: const EdgeInsets.all(10),
          decoration: BoxDecoration(
            borderRadius: BorderRadius.circular(10),
            border: Border.all(
              color: isHighlighted || isPreviewing
                  ? MozeStyle.color(ctx, MozeTone.active)
                  : _docHairline(ctx),
            ),
          ),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                children: [
                  Expanded(
                    child: Text(
                      v.label,
                      style: Theme.of(ctx).textTheme.titleSmall,
                    ),
                  ),
                  TextButton(
                    onPressed: () => setState(() {
                      _previewingVersionIdx = isPreviewing ? null : idx;
                    }),
                    child: Text(
                      isPreviewing
                          ? mozeT(ctx, 'Hide', '收起')
                          : mozeT(ctx, 'Preview paras', '预览旧段'),
                    ),
                  ),
                ],
              ),
              if (isPreviewing) ...[
                const SizedBox(height: 6),
                for (var pIdx = 0; pIdx < v.paragraphs.length; pIdx++)
                  Padding(
                    padding: const EdgeInsets.only(bottom: 6),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        GestureDetector(
                          onLongPressStart: (_) {
                            _bodyController.text = v.paragraphs[pIdx].text;
                          },
                          onLongPressEnd: (_) {
                            _syncControllersFromStore(force: true);
                          },
                          child: Text(
                            v.paragraphs[pIdx].text,
                            maxLines: 3,
                            overflow: TextOverflow.ellipsis,
                            style: MozeStyle.metadata(ctx),
                          ),
                        ),
                        Align(
                          alignment: Alignment.centerRight,
                          child: TextButton(
                            onPressed: () {
                              final prevVer = doc.versions.isNotEmpty
                                  ? doc.versions.last.versionId
                                  : null;
                              widget.store.restoreParagraphFromVersion(
                                workspace: widget.workspaceScope,
                                docId: doc.id,
                                paragraphIndex: pIdx,
                                fromVersionId: v.versionId,
                              );
                              _syncControllersFromStore(force: true);
                              widget.onRestoreSuccessBanner?.call();
                              if (prevVer != null && mounted) {
                                ScaffoldMessenger.of(context).showSnackBar(
                                  SnackBar(
                                    content: Text(
                                      mozeT(
                                        context,
                                        'Adopted paragraph ${pIdx + 1} as new version',
                                        '已采用第 ${pIdx + 1} 段为新版本',
                                      ),
                                    ),
                                    action: SnackBarAction(
                                      label: mozeT(context, 'Undo', '撤销'),
                                      onPressed: () {
                                        widget.store.restoreFullVersion(
                                          workspace: widget.workspaceScope,
                                          docId: doc.id,
                                          fromVersionId: prevVer,
                                        );
                                        _syncControllersFromStore(force: true);
                                      },
                                    ),
                                  ),
                                );
                              }
                            },
                            child: Text(
                              mozeT(
                                ctx,
                                'Adopt para ${pIdx + 1}',
                                '采用第 ${pIdx + 1} 段',
                              ),
                            ),
                          ),
                        ),
                      ],
                    ),
                  ),
              ],
              Align(
                alignment: Alignment.centerRight,
                child: TextButton(
                  onPressed: () {
                    widget.store.restoreFullVersion(
                      workspace: widget.workspaceScope,
                      docId: doc.id,
                      fromVersionId: v.versionId,
                    );
                    _syncControllersFromStore(force: true);
                  },
                  child: Text(mozeT(ctx, 'Restore full version', '恢复全文')),
                ),
              ),
            ],
          ),
        );
      },
    );
  }

  Widget _buildVersionDiffLauncher(
    BuildContext context,
    List<MozeDocVersion> versions,
  ) {
    final idA = _diffVersionAId ?? versions[1].versionId;
    final idB = _diffVersionBId ?? versions[0].versionId;
    return Container(
      padding: const EdgeInsets.all(10),
      decoration: BoxDecoration(
        borderRadius: BorderRadius.circular(10),
        border: Border.all(color: _docHairline(context)),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Text(
            mozeT(context, 'Compare two versions', '比较两个版本'),
            style: Theme.of(context).textTheme.titleSmall,
          ),
          const SizedBox(height: 6),
          Row(
            children: [
              Expanded(
                child: DropdownButton<String>(
                  isExpanded: true,
                  value: versions.any((v) => v.versionId == idA)
                      ? idA
                      : versions[1].versionId,
                  items: [
                    for (final v in versions)
                      DropdownMenuItem(
                        value: v.versionId,
                        child: Text(v.label, overflow: TextOverflow.ellipsis),
                      ),
                  ],
                  onChanged: (val) => setState(() => _diffVersionAId = val),
                ),
              ),
              const SizedBox(width: 6),
              Expanded(
                child: DropdownButton<String>(
                  isExpanded: true,
                  value: versions.any((v) => v.versionId == idB)
                      ? idB
                      : versions[0].versionId,
                  items: [
                    for (final v in versions)
                      DropdownMenuItem(
                        value: v.versionId,
                        child: Text(v.label, overflow: TextOverflow.ellipsis),
                      ),
                  ],
                  onChanged: (val) => setState(() => _diffVersionBId = val),
                ),
              ),
            ],
          ),
          Align(
            alignment: Alignment.centerRight,
            child: OutlinedButton.icon(
              onPressed: () {
                final verA = versions.firstWhere(
                  (v) => v.versionId == idA,
                  orElse: () => versions[1],
                );
                final verB = versions.firstWhere(
                  (v) => v.versionId == idB,
                  orElse: () => versions[0],
                );
                _showTwoVersionDiffDialog(context, verA, verB);
              },
              icon: const Icon(Icons.compare_arrows_rounded, size: 16),
              label: Text(mozeT(context, 'View diff', '查看差异')),
            ),
          ),
        ],
      ),
    );
  }

  Future<void> _showTwoVersionDiffDialog(
    BuildContext context,
    MozeDocVersion a,
    MozeDocVersion b,
  ) async {
    final diff = mozeAlignAndDiff(a.markdown, b.markdown);
    await showDialog<void>(
      context: context,
      builder: (dialogCtx) => AlertDialog(
        title: Text('${a.label} → ${b.label}'),
        content: SizedBox(
          width: 520,
          child: diff.changeCount == 0
              ? Text(mozeT(dialogCtx, 'No differences.', '两个版本内容一致。'))
              : SingleChildScrollView(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      for (final g in diff.groups.where((g) => g.isDifferent))
                        Container(
                          margin: const EdgeInsets.only(bottom: 8),
                          padding: const EdgeInsets.all(8),
                          decoration: BoxDecoration(
                            borderRadius: BorderRadius.circular(8),
                            border: Border.all(color: _docHairline(dialogCtx)),
                          ),
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              if (g.left != null)
                                Text(
                                  '- ${g.left!.raw}',
                                  style: MozeStyle.metadata(dialogCtx).copyWith(
                                    color: MozeStyle.color(
                                        dialogCtx, MozeTone.error),
                                  ),
                                ),
                              if (g.right != null)
                                Text(
                                  '+ ${g.right!.raw}',
                                  style: MozeStyle.metadata(dialogCtx).copyWith(
                                    color: MozeStyle.color(
                                        dialogCtx, MozeTone.active),
                                  ),
                                ),
                            ],
                          ),
                        ),
                    ],
                  ),
                ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(dialogCtx).pop(),
            child: Text(mozeT(dialogCtx, 'Close', '关闭')),
          ),
        ],
      ),
    );
  }

  Future<void> _promptSaveNamedVersion(
    BuildContext context,
    MozeEditableDoc doc,
  ) async {
    _commitDraft(debounce: Duration.zero);
    final label = await showDialog<String>(
      context: context,
      builder: (dialogCtx) => _SaveVersionDialog(
        initialLabel: 'v${doc.versions.length + 1}',
        title: mozeT(dialogCtx, 'Save named version', '保存命名版本'),
        fieldLabel: mozeT(dialogCtx, 'Version label', '版本名称'),
        cancelLabel: mozeT(dialogCtx, 'Cancel', '取消'),
        saveLabel: mozeT(dialogCtx, 'Save', '保存'),
      ),
    );
    if (label == null) return;
    final ver = widget.store.saveNamedVersion(
      widget.workspaceScope,
      doc.id,
      label: label.isEmpty ? null : label,
    );
    if (ver != null && context.mounted) {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(
            mozeT(context, 'Saved version ${ver.label}', '已保存版本 ${ver.label}'),
          ),
        ),
      );
    }
  }

  Future<void> _showExportDialog(
    BuildContext context,
    MozeEditableDoc doc,
  ) async {
    _commitDraft(debounce: Duration.zero);
    var format = 'md';
    var includeSources = true;
    var openAfterExport = false;
    String? customFileName;
    String? exportError;
    String? suggestedAlt;
    var exporting = false;
    await showDialog<void>(
      context: context,
      builder: (dialogCtx) => StatefulBuilder(
        builder: (ctx, setDialogState) {
          final preview = widget.store.buildExportPreview(
            doc,
            format: format,
            includeSources: includeSources,
          );
          return AlertDialog(
            title: Text(mozeT(ctx, 'Export document (redacted)', '导出文稿（已脱敏）')),
            content: SizedBox(
              width: 460,
              child: SingleChildScrollView(
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    SegmentedButton<String>(
                      segments: const [
                        ButtonSegment(value: 'md', label: Text('Markdown')),
                        ButtonSegment(value: 'txt', label: Text('Text')),
                      ],
                      selected: {format},
                      onSelectionChanged: (sel) => setDialogState(() {
                        format = sel.first;
                        exportError = null;
                        suggestedAlt = null;
                      }),
                    ),
                    SwitchListTile(
                      contentPadding: EdgeInsets.zero,
                      title: Text(mozeT(ctx, 'Include source citations', '附带来源引用')),
                      value: includeSources,
                      onChanged: (v) =>
                          setDialogState(() => includeSources = v),
                    ),
                    SwitchListTile(
                      key: const ValueKey('doc-export-open-after'),
                      contentPadding: EdgeInsets.zero,
                      title: Text(defaultTargetPlatform == TargetPlatform.macOS
                          ? mozeT(ctx, 'Show in Finder after export',
                              '导出后在访达中显示')
                          : mozeT(ctx, 'Open after export', '导出后打开')),
                      value: openAfterExport,
                      onChanged: (v) =>
                          setDialogState(() => openAfterExport = v),
                    ),
                    const SizedBox(height: 8),
                    Container(
                      constraints: const BoxConstraints(maxHeight: 220),
                      padding: const EdgeInsets.all(10),
                      decoration: BoxDecoration(
                        borderRadius: BorderRadius.circular(8),
                        border: Border.all(color: _docHairline(ctx)),
                      ),
                      child: SingleChildScrollView(
                        child: MozeSelectableText(
                          preview,
                          style: MozeStyle.metadata(ctx),
                        ),
                      ),
                    ),
                    if (exportError != null) ...[
                      const SizedBox(height: 10),
                      Text(
                        exportError!,
                        style: MozeStyle.metadata(ctx).copyWith(
                          color: MozeStyle.color(ctx, MozeTone.error),
                        ),
                      ),
                      if (suggestedAlt != null) ...[
                        const SizedBox(height: 6),
                        Align(
                          alignment: Alignment.centerLeft,
                          child: OutlinedButton(
                            onPressed: exporting
                                ? null
                                : () => setDialogState(() {
                                      customFileName = suggestedAlt;
                                      exportError = null;
                                    }),
                            child: Text(
                              mozeT(
                                ctx,
                                'Save as $suggestedAlt',
                                '另存为 $suggestedAlt',
                              ),
                            ),
                          ),
                        ),
                      ],
                    ],
                  ],
                ),
              ),
            ),
            actions: [
              TextButton(
                onPressed: exporting ? null : () => Navigator.of(ctx).pop(),
                child: Text(mozeT(ctx, 'Cancel', '取消')),
              ),
              FilledButton(
                onPressed: exporting
                    ? null
                    : () async {
                        setDialogState(() {
                          exporting = true;
                          exportError = null;
                        });
                        Map<String, Object?>? res;
                        try {
                          res = await widget.store.exportDocument(
                            doc: doc,
                            format: format,
                            includeSources: includeSources,
                            fileName: customFileName,
                            openAfterExport: openAfterExport,
                          );
                        } catch (e) {
                          if (!ctx.mounted) return;
                          setDialogState(() {
                            exporting = false;
                            exportError = mozeT(
                              ctx,
                              'Export failed: $e',
                              '导出失败：$e',
                            );
                          });
                          return;
                        }
                        if (!ctx.mounted) return;
                        final status = res?['status'] as String?;
                        final ok = res?['ok'] == true || status == 'exported';
                        if (!ok) {
                          final alt = res?['suggestedAlternative'] as String?;
                          setDialogState(() {
                            exporting = false;
                            suggestedAlt = (alt != null && alt.isNotEmpty)
                                ? alt
                                : null;
                            exportError = switch (status) {
                              'file_exists' => mozeT(
                                  ctx,
                                  'A file with this name already exists. Choose Save As instead of overwriting.',
                                  '同名文件已存在，为避免覆盖请选择另存为。',
                                ),
                              'disk_full' => mozeT(
                                  ctx,
                                  'Not enough disk space. Your document is still kept.',
                                  '磁盘空间不足，文稿内容已保留。',
                                ),
                              _ => res?['error'] as String? ??
                                  mozeT(
                                    ctx,
                                    'Export could not be completed. Retry or cancel.',
                                    '导出未能完成，请重试或取消。',
                                  ),
                            };
                          });
                          return;
                        }
                        final targetLabel = (res?['fileName'] as String?) ??
                            (res?['path'] as String?);
                        Navigator.of(ctx).pop();
                        if (mounted) {
                          ScaffoldMessenger.of(context).showSnackBar(
                            SnackBar(
                              content: Text(
                                targetLabel != null && targetLabel.isNotEmpty
                                    ? mozeT(
                                        context,
                                        'Exported $targetLabel',
                                        '已导出 $targetLabel',
                                      )
                                    : mozeT(context, 'Exported', '已完成导出'),
                              ),
                            ),
                          );
                        }
                      },
                child: Text(
                  customFileName != null
                      ? mozeT(ctx, 'Save as', '另存导出')
                      : mozeT(ctx, 'Export file', '确认导出'),
                ),
              ),
            ],
          );
        },
      ),
    );
  }
}

class _SafeMarkdownBlockView extends StatelessWidget {
  const _SafeMarkdownBlockView({required this.text});
  final String text;

  @override
  Widget build(BuildContext context) {
    final blocks = mozeParseMarkdownBlocks(text);
    final scheme = Theme.of(context).colorScheme;
    if (blocks.isEmpty) return const SizedBox.shrink();
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        for (final b in blocks)
          Padding(
            padding: const EdgeInsets.only(bottom: 6),
            child: switch (b.kind) {
              MozeCompareBlockKind.heading => MozeSelectableText(
                  b.raw.replaceFirst(RegExp(r'^#{1,6}\s+'), ''),
                  style: Theme.of(context).textTheme.titleSmall?.copyWith(
                        fontWeight: FontWeight.w700,
                      ),
                ),
              MozeCompareBlockKind.code => Container(
                  padding: const EdgeInsets.all(8),
                  decoration: BoxDecoration(
                    color: scheme.surfaceContainerHighest.withValues(alpha: 0.55),
                    borderRadius: BorderRadius.circular(8),
                  ),
                  child: SingleChildScrollView(
                    scrollDirection: Axis.horizontal,
                    child: MozeSelectableText(
                      b.raw
                          .replaceFirst(RegExp(r'^```[^\n]*\n?'), '')
                          .replaceFirst(RegExp(r'\n?```$'), ''),
                      style: Theme.of(context).textTheme.bodySmall?.copyWith(
                            fontFamily: 'monospace',
                          ),
                    ),
                  ),
                ),
              MozeCompareBlockKind.quote => Container(
                  padding: const EdgeInsets.only(left: 10),
                  decoration: BoxDecoration(
                    border: Border(
                      left: BorderSide(
                        color: MozeStyle.color(context, MozeTone.active),
                        width: 3,
                      ),
                    ),
                  ),
                  child: MozeSelectableText(
                    b.raw.replaceAll(RegExp(r'^>\s?', multiLine: true), ''),
                    style: Theme.of(context).textTheme.bodyMedium?.copyWith(
                          color: scheme.onSurfaceVariant,
                        ),
                  ),
                ),
              MozeCompareBlockKind.table => SingleChildScrollView(
                  scrollDirection: Axis.horizontal,
                  child: Container(
                    padding: const EdgeInsets.all(6),
                    decoration: BoxDecoration(
                      border: Border.all(color: _docHairline(context)),
                      borderRadius: BorderRadius.circular(6),
                    ),
                    child: MozeSelectableText(
                      b.raw,
                      style: Theme.of(context).textTheme.bodySmall?.copyWith(
                            fontFamily: 'monospace',
                          ),
                    ),
                  ),
                ),
              MozeCompareBlockKind.list => MozeSelectableText(b.raw),
              MozeCompareBlockKind.paragraph => _renderSafeParagraph(context, b.raw),
            },
          ),
      ],
    );
  }

  /// Renders paragraphs and `$...$` / `$$...$$` formulas strictly as local styled
  /// text with zero HTML/script execution and zero automatic remote fetches.
  Widget _renderSafeParagraph(BuildContext context, String raw) {
    final isDisplayFormula =
        raw.trim().startsWith(r'$$') && raw.trim().endsWith(r'$$');
    if (isDisplayFormula) {
      return Container(
        padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
        decoration: BoxDecoration(
          color: Theme.of(context)
              .colorScheme
              .surfaceContainerHighest
              .withValues(alpha: 0.4),
          borderRadius: BorderRadius.circular(6),
        ),
        child: MozeSelectableText(
          raw.trim(),
          style: Theme.of(context).textTheme.bodyMedium?.copyWith(
                fontFamily: 'monospace',
              ),
        ),
      );
    }
    return MozeSelectableText(raw);
  }
}

class _SaveVersionDialog extends StatefulWidget {
  const _SaveVersionDialog({
    required this.initialLabel,
    required this.title,
    required this.fieldLabel,
    required this.cancelLabel,
    required this.saveLabel,
  });

  final String initialLabel;
  final String title;
  final String fieldLabel;
  final String cancelLabel;
  final String saveLabel;

  @override
  State<_SaveVersionDialog> createState() => _SaveVersionDialogState();
}

class _SaveVersionDialogState extends State<_SaveVersionDialog> {
  late final TextEditingController _controller =
      TextEditingController(text: widget.initialLabel);

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return AlertDialog(
      title: Text(widget.title),
      content: TextField(
        controller: _controller,
        autofocus: true,
        decoration: InputDecoration(
          labelText: widget.fieldLabel,
          border: const OutlineInputBorder(),
        ),
        onSubmitted: (value) => Navigator.of(context).pop(value.trim()),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.of(context).pop(),
          child: Text(widget.cancelLabel),
        ),
        FilledButton(
          onPressed: () => Navigator.of(context).pop(_controller.text.trim()),
          child: Text(widget.saveLabel),
        ),
      ],
    );
  }
}

class _SaveStatusChip extends StatelessWidget {
  const _SaveStatusChip({required this.state});
  final MozeDocSaveState state;

  @override
  Widget build(BuildContext context) {
    final (label, tone) = switch (state) {
      MozeDocSaveState.idle => (mozeT(context, 'Ready', '就绪'), MozeTone.neutral),
      MozeDocSaveState.editing =>
        (mozeT(context, 'Editing…', '编辑中'), MozeTone.neutral),
      MozeDocSaveState.saving =>
        (mozeT(context, 'Saving…', '保存中…'), MozeTone.active),
      MozeDocSaveState.saved =>
        (mozeT(context, 'Saved', '已保存'), MozeTone.active),
      MozeDocSaveState.conflict =>
        (mozeT(context, 'Conflict', '版本冲突'), MozeTone.attention),
      MozeDocSaveState.diskFull =>
        (mozeT(context, 'Disk full', '空间不足'), MozeTone.error),
      MozeDocSaveState.failed =>
        (mozeT(context, 'Save failed', '保存失败'), MozeTone.error),
    };
    return MozeStatusLabel(label, tone: tone);
  }
}
