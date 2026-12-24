import 'dart:async';
import 'dart:convert';
import 'dart:math' as math;

import 'package:fl_clash/ui/color.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

import '../../app_icon.dart';
import '../../core/moze_bridge.dart';
import '../../iui_math_plot.dart';
import '../../moze_selectable_text.dart';
import '../../widgets/chat_markdown.dart';
import '../../widgets/moze_primitives.dart';
import '../actions/email_draft_controller.dart';
import 'iui_assistant_cards.dart';
import 'iui_batch_action.dart';
import 'iui_chart.dart';
import 'iui_charts_pro.dart';
import 'iui_choice.dart';
import 'iui_dev_ops.dart';
import 'iui_editorial.dart';
import 'iui_facts.dart';
import 'iui_flow.dart';
import 'iui_learning.dart';
import 'iui_life.dart';
import 'iui_office.dart';
import 'iui_protocol.dart';
import 'iui_science.dart';
import 'iui_spec.dart';
import 'iui_tokens.dart';
import 'iui_tools.dart';
import 'iui_visual.dart';
import '../../core/moze_diagnostics_log.dart';

export 'iui_assistant_cards.dart';
export 'iui_chart.dart';
export 'iui_charts_pro.dart';
export 'iui_compiler.dart';
export 'iui_dev_ops.dart';
export 'iui_editorial.dart';
export 'iui_examples.dart';
export 'iui_facts.dart';
export 'iui_learning.dart';
export 'iui_life.dart';
export 'iui_office.dart';
export 'iui_protocol.dart';
export 'iui_runtime.dart';
export 'iui_science.dart';
export 'iui_spec.dart';
export 'iui_study_card.dart';
export 'iui_tokens.dart';
export 'iui_tools.dart';
export 'iui_visual.dart';

class FlutterIuiCard extends StatefulWidget {
  const FlutterIuiCard({
    required this.messageId,
    required this.root,
    required this.rev,
    required this.onPress,
    required this.onPrompt,
    this.settledText,
    this.onOpenHtml,
    this.inlineHtmlPreview,
    this.pairedPhone = false,
    this.previewOnly = false,
    this.cardIndex = 0,
    this.stateScope,
    this.persistState = true,
    this.allowFileActions = false,
    this.batchHost,
    this.emailAdapter,
    super.key,
  });

  static bool defaultInlineHtmlPreview = true;
  final String messageId;
  final Map<String, Object?> root;
  final int rev;
  final String? settledText;
  final Future<void> Function(String ref, Map<String, Object?> values) onPress;
  final ValueChanged<String> onPrompt;
  final Future<void> Function(String title, String html, bool split)?
      onOpenHtml;
  final bool? inlineHtmlPreview;

  /// Render phone cards in-memory, bound to this grant's live transcript.
  /// Peer widget IDs must never resolve to Mac payloads or persist Mac state.
  final bool pairedPhone;

  /// Non-editable comparison pane. Keep labels, omit draft/submit affordances.
  final bool previewOnly;

  /// Zero-based card ordinal inside a message, preventing state collision
  /// when multiple interactive cards share one message.
  final int cardIndex;

  /// Conversation / workspace identifier used to isolate saved widget state.
  final String? stateScope;

  /// Disabled for synthetic example previews so nothing touches WidgetStore.
  final bool persistState;

  /// Granted only by a live local chat message surface; never for gallery,
  /// preview, board, paired-phone or read-only snapshots.
  final bool allowFileActions;

  /// Optional test host for the file batch executor.
  final IuiBatchHost? batchHost;

  /// Isolated loopback mail adapter (tests/QA only); never defaults to real SMTP.
  final MailTransportAdapter? emailAdapter;

  @override
  State<FlutterIuiCard> createState() => _FlutterIuiCardState();
}

class _FlutterIuiCardState extends State<FlutterIuiCard> {
  final Map<String, Object?> _values = {};
  final Map<String, TextEditingController> _controllers = {};
  final Map<String, int> _quizAnswers = {};
  final Set<String> _dirtyStateKeys = {};
  final Set<int> _revealedQuizHints = {};

  bool _inlineHtmlExpanded = true;
  bool _tableExpanded = false;
  bool _tasksExpanded = false;
  bool _codeExpanded = false;
  bool _codeWrap = false;
  bool _comparisonDiffOnly = false;
  Map<String, Object?>? _resolvedRoot;
  int _loadGeneration = 0;

  @override
  void initState() {
    super.initState();
    unawaited(_resolvePayload());
  }

  @override
  void didUpdateWidget(FlutterIuiCard oldWidget) {
    super.didUpdateWidget(oldWidget);
    final identityChanged = oldWidget.messageId != widget.messageId ||
        oldWidget.cardIndex != widget.cardIndex ||
        oldWidget.stateScope != widget.stateScope;
    if (identityChanged) {
      _loadGeneration++;
      _values.clear();
      _quizAnswers.clear();
      _dirtyStateKeys.clear();
      _revealedQuizHints.clear();
      _resolvedRoot = null;
      _tableExpanded = false;
      _tasksExpanded = false;
      _codeExpanded = false;
      _comparisonDiffOnly = false;
      for (final c in _controllers.values) {
        c.dispose();
      }
      _controllers.clear();
      unawaited(_resolvePayload());
    } else if (oldWidget.root['widgetId'] != widget.root['widgetId']) {
      _loadGeneration++;
      _resolvedRoot = null;
      unawaited(_resolvePayload());
    }
  }

  Map<String, Object?> get _root =>
      normalizeIuiSpec(_resolvedRoot ?? widget.root);

  Widget _markdown({required String data}) =>
      ChatMarkdown(data: data, allowExternalResources: !widget.pairedPhone);

  static const _persistedKinds = {
    'answer',
    'quiz',
    'flashcards',
    'tasks',
    'study-steps',
    'follow-up',
  };

  Future<void> _resolvePayload() async {
    final gen = _loadGeneration;
    if (!widget.pairedPhone) {
      final id = widget.root['widgetId'];
      if (id is String && id.isNotEmpty) {
        try {
          final stored = await mozeFrontendChannel
              .invokeMapMethod<String, Object?>('getWidgetPayload', {'id': id});
          if (!mounted || gen != _loadGeneration) return;
          final payload = stored?['widget'] ?? stored?['payload'] ?? stored;
          final root = payload is Map ? (payload['root'] ?? payload) : null;
          if (root is Map) {
            setState(() => _resolvedRoot = Map<String, Object?>.from(root));
          }
        } catch (e, st) {
          mozeLog.warn('iui_card', 'caught exception in iui_card.from', e, st);
        }
      }
    }
    if (mounted && gen == _loadGeneration) {
      unawaited(_restoreState(gen));
    }
  }

  String get _stateKey => iuiScopeStateKey(
        kind: '${_root['kind'] ?? ''}',
        messageId: widget.messageId,
        cardIndex: widget.cardIndex,
        stateScope: widget.stateScope,
      );

  Future<void> _restoreState(int gen) async {
    if (widget.pairedPhone || !widget.persistState) return;
    final kind = '${_root['kind'] ?? ''}'.toLowerCase();
    if (!_persistedKinds.contains(kind)) return;
    try {
      var saved = await mozeFrontendChannel.invokeMapMethod<String, Object?>(
          'getWidgetState', {'key': _stateKey});
      if (!mounted || gen != _loadGeneration) return;
      if ((saved == null || saved.isEmpty) && widget.cardIndex == 0) {
        final legacyKey = iuiLegacyStateKey(kind, widget.messageId);
        if (legacyKey != null && legacyKey != _stateKey) {
          saved = await mozeFrontendChannel
              .invokeMapMethod<String, Object?>('getWidgetState', {'key': legacyKey});
          if (!mounted || gen != _loadGeneration) return;
        }
      }
      if (saved != null && saved.isNotEmpty) {
        var applied = false;
        if (kind == 'quiz' || kind == 'flashcards') {
          for (final entry in saved.entries) {
            if (_dirtyStateKeys.contains(entry.key)) continue;
            final q = int.tryParse(entry.key.replaceFirst('q', ''));
            if (q != null &&
                entry.value is num &&
                !_quizAnswers.containsKey('q$q')) {
              _quizAnswers['q$q'] = (entry.value as num).toInt();
              applied = true;
            } else if (entry.value is bool &&
                !_values.containsKey(entry.key)) {
              _values[entry.key] = entry.value;
              applied = true;
            }
          }
        } else {
          for (final entry in saved.entries) {
            if (_dirtyStateKeys.contains(entry.key)) continue;
            if (entry.value is bool ||
                entry.value is num ||
                (entry.key == 'study_mode' && entry.value is String)) {
              _values[entry.key] = entry.value;
              applied = true;
            }
          }
        }
        if (applied && mounted && gen == _loadGeneration) {
          setState(() {});
        }
      }
    } catch (e, st) {
          mozeLog.warn('iui_card', 'caught exception in iui_card.setState', e, st);
        }
  }

  Future<void> _saveState() async {
    if (widget.pairedPhone || widget.previewOnly || !widget.persistState) {
      return;
    }
    final kind = '${_root['kind'] ?? ''}'.toLowerCase();
    if (!_persistedKinds.contains(kind)) return;
    final value = (kind == 'quiz' || kind == 'flashcards')
        ? <String, Object?>{
            ..._values,
            ..._quizAnswers,
          }
        : Map<String, Object?>.from(_values);
    try {
      await mozeFrontendChannel.invokeMethod<void>(
          'saveWidgetState', {'key': _stateKey, 'state': value});
    } catch (e, st) {
          mozeLog.warn('iui_card', 'caught exception in iui_card.from', e, st);
        }
  }

  void _recordInteractiveValue(String key, Object? value) {
    _dirtyStateKeys.add(key);
    _values[key] = value;
  }

  @override
  void dispose() {
    _loadGeneration++;
    for (final c in _controllers.values) {
      c.dispose();
    }
    super.dispose();
  }

  List<Map<String, Object?>> _items(Object? value) => value is List
      ? value.whereType<Map>().map((e) => Map<String, Object?>.from(e)).toList()
      : const [];

  Future<void> _press(String id) =>
      widget.onPress(id, Map<String, Object?>.from(_values));

  @override
  Widget build(BuildContext context) {
    final root = _root;
    final scheme = Theme.of(context).colorScheme;
    final kind = '${root['kind'] ?? ''}'.toLowerCase();
    final title = iuiString(root['title']);
    final caption = iuiString(root['caption'] ?? root['subtitle']);
    final titleStyle = Theme.of(context).textTheme.titleLarge?.copyWith(
          fontSize: 22, height: 1.28, fontWeight: FontWeight.w700,
          letterSpacing: -0.25, color: scheme.onSurface,
        );
    final settled = widget.settledText;


    final hidePairedTitle = widget.pairedPhone &&
        _isWidgetTree(root) &&
        const {'Card', 'Col', 'Box', 'Form', 'ListView'}
            .contains(root['type']);
    final hidePairedCaption = widget.pairedPhone &&
        _isWidgetTree(root) &&
        const {'Card', 'Col', 'Box', 'Form'}.contains(root['type']) &&
        root['caption'] != null;

    final canInlineEnlarge = !widget.pairedPhone &&
        title.isNotEmpty &&
        !hidePairedTitle &&
        (kind == 'chart' || kind == 'table' || kind == 'diagram');
    final body = _buildKindBody(
      context,
      kind,
      root,
      settled,
      skipPreviewWrapper: canInlineEnlarge,
    );

    final content = Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        if (title.isNotEmpty && !hidePairedTitle)
          Semantics(
            header: true,
            child: canInlineEnlarge
              ? Row(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Expanded(child: Text(title, style: titleStyle)),
                    _enlargeButton(title, () => kind == 'chart'
                          ? _chart(root)
                          : kind == 'table'
                              ? _table(root)
                              : _diagram(root)),
                  ],
                )
              : Text(title, style: titleStyle),
          ),
        if (caption.isNotEmpty && !hidePairedCaption)
          Padding(
            padding: const EdgeInsets.only(top: 6, bottom: 14),
            child: Text(
              caption,
              style: Theme.of(context)
                  .textTheme
                  .bodyMedium
                  ?.copyWith(color: scheme.onSurfaceVariant),
            ),
          )
        else if (title.isNotEmpty && !hidePairedTitle)
          SizedBox(height: kind == 'study-steps' ? 14 : 10),
        body,
        if (settled != null)
          Padding(
            padding: const EdgeInsets.only(top: 8),
            child: Text('✓ $settled', style: TextStyle(color: scheme.primary)),
          ),
      ],
    );

    // Transparent Material gives ListTile/CheckboxListTile ink splashes a valid
    // ancestor even inside chat bubble DecoratedBox backgrounds (zero visual box).
    return Material(
      type: MaterialType.transparency,
      child: Padding(
        padding: const EdgeInsets.symmetric(vertical: 6),
        child: content,
      ),
    );
  }

  Widget _buildKindBody(BuildContext context, String kind,
      Map<String, Object?> root, String? settled,
      {bool skipPreviewWrapper = false}) {
    if (kind == 'answer') {
      return IuiFlow(
        spec: root,
        values: _values,
        readOnly: widget.previewOnly || settled != null,
        change: (key, value, save) {
          setState(() => _recordInteractiveValue(key, value));
          if (save) unawaited(_saveState());
        },
        native: (block) => _buildKindBody(
          context, block['kind'] as String, normalizeIuiSpec(block), null,
        ),
      );
    }
    if (kind == 'actions') {
      return Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: _actionRows(_items(root['actions'])),
      );
    }
    if (kind == 'form') {
      return Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: _formFields(_items(root['fields']), root),
      );
    }
    if (kind == 'quiz') {
      return Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: _quiz(_items(root['questions'])),
      );
    }
    if (kind == 'flashcards') {
      return Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: _quiz(_items(root['cards']), isFlashcards: true),
      );
    }
    if (kind == 'calculator') return _calculator(root);
    if (kind == 'formula' || kind == 'math-explorer') return _formula(root);
    if (kind == 'function') return _function(root);
    if (kind == 'visual') {
      final hasOuterCaption =
          '${root['caption'] ?? root['subtitle'] ?? ''}'.trim().isNotEmpty;
      return IuiStudyVisual(
        spec: root,
        showCaption: !hasOuterCaption && iuiString(root['title']).isEmpty,
        previewOnly: widget.previewOnly,
        pairedPhone: widget.pairedPhone,
      );
    }
    if (kind == 'cards' || kind == 'comparison') {
      return _cardsView(
        _items(root['cards']).isNotEmpty
            ? _items(root['cards'])
            : _items(root['items']),
        isComparison: kind == 'comparison',
      );
    }
    if (kind == 'dashboard') return _dashboard(root);
    if (kind == 'chart') {
      final c = _chart(root);
      return skipPreviewWrapper
          ? c
          : _previewable(mozeT(context, 'Chart', '图表'), c);
    }
    if (kind == 'table') {
      final t = _table(root);
      return skipPreviewWrapper
          ? t
          : _previewable(mozeT(context, 'Table', '表格'), t);
    }
    if (kind == 'tasks') return _taskView(_items(root['items']));
    if (kind == 'accordion') {
      return Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: _accordion(_items(root['sections'])),
      );
    }
    if (kind == 'diagram') {
      final d = _diagram(root);
      return skipPreviewWrapper
          ? d
          : _previewable(mozeT(context, 'Diagram', '示意图'), d);
    }
    if (kind == 'code') return _code(root);
    if (const {'weather', 'finance', 'sports', 'shopping', 'restaurant'}
        .contains(kind)) {
      return IuiFactsView(
        kind: kind,
        root: root,
        previewOnly: widget.previewOnly,
        onPrompt: widget.onPrompt,
      );
    }
    if (const {
      'agenda',
      'itinerary',
      'decision',
      'budget',
      'study-steps',
      'file-diff',
      'follow-up',
      'sources',
    }.contains(kind)) {
      return IuiAssistantCardView(
        kind: kind,
        root: root,
        previewOnly: widget.previewOnly,
        pairedPhone: widget.pairedPhone,
        onPrompt: widget.onPrompt,
        markdownBuilder: (data) => _markdown(data: data),
        stateValues: _values,
        onStateChanged: (key, value) {
          setState(() => _recordInteractiveValue(key, value));
          unawaited(_saveState());
        },
      );
    }
    if (kind == 'html') return _htmlNotice(root);
    if (kind == 'gallery') {
      return Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: _gallery(root),
      );
    }
    if (kind == 'map') return _map(root);
    if (kind == 'status') return _statusCard(root);
    if (kind == 'kv') return _kvCard(root);
    if (kind == 'progress') return _progressCard(root);
    if (kind == 'metric') return _metricCard(root);
    if (kind == 'usage') return _usageCard(root);
    if (kind == 'link') return _linkCard(root);
    if (kind == 'writing') {
      return Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: _writing(root),
      );
    }
    if (kind == 'text') {
      final text = '${root['text'] ?? root['body'] ?? ''}'.trim();
      return text.isEmpty ? _fallbackText(root) : _markdown(data: text);
    }
    final v2Widget = _buildV2KindBody(context, kind, root);
    if (v2Widget != null) return v2Widget;
    if (_isWidgetTree(root)) {
      if (!widget.pairedPhone && const {'Card','Col','Box','Form','ListView'}.contains(root['type'])) {
        return _node({...root}..remove('title')..remove('caption'),settled:settled);
      }
      return _node(root, settled:settled);
    }
    return _unknownKind(root);
  }

  Widget? _buildV2KindBody(
    BuildContext context,
    String kind,
    Map<String, Object?> root,
  ) {
    final readOnly = widget.previewOnly || widget.settledText != null;
    final canonical = IuiRegistry.resolveKind(kind);
    return switch (canonical) {
      'inline-var' => IuiInlineVarView(
          spec: root,
          value: iuiAsFiniteDouble(root['value']) ??
              iuiAsFiniteDouble(root['min']) ??
              0,
          readOnly: readOnly,
          onChanged: (next) {
            final cb = root['_onStep'];
            if (cb is void Function(double)) cb(next);
          },
        ),
      'glossary' => IuiGlossaryView(spec: root, pairedPhone: widget.pairedPhone),
      'callout' => IuiCalloutView(spec: root, pairedPhone: widget.pairedPhone),
      'toc' => IuiTocView(
          spec: root,
          onSelectPrompt: widget.previewOnly ? null : widget.onPrompt,
        ),
      'bilingual' => IuiBilingualView(spec: root),
      'editable-snippet' => IuiEditableSnippetView(
          spec: root,
          readOnly: readOnly,
          onAsk: widget.previewOnly ? null : widget.onPrompt,
        ),
      'ask-followup' => IuiAskFollowUpView(
          spec: root,
          readOnly: readOnly,
          onPrompt: widget.onPrompt,
        ),
      'radar' => IuiRadarChart(spec: root),
      'heatmap' => IuiHeatmapChart(spec: root),
      'box-plot' => IuiBoxPlotChart(spec: root),
      'waterfall' => IuiWaterfallChart(spec: root),
      'treemap' => IuiTreemapChart(spec: root),
      'sankey' => IuiSankeyChart(spec: root),
      'gantt' => IuiGanttChart(spec: root),
      'calendar-heatmap' => IuiCalendarHeatmap(spec: root),
      'parametric' => IuiParametricPlot(
          spec: root,
          allowScenarioSave: !readOnly &&
              widget.persistState &&
              !widget.pairedPhone &&
              widget.allowFileActions,
          scenarioStorageKey: batchJournalStorageKey(
              'iuiScenario080|${widget.stateScope ?? ''}|${widget.messageId}|${widget.cardIndex}'),
          scenarioHost: widget.batchHost,
          sourceMessageId: widget.messageId,
          workspaceScope: (widget.stateScope ?? 'local').split('|').first.isEmpty
              ? 'local'
              : (widget.stateScope ?? 'local').split('|').first,
        ),
      'surface-3d' => IuiSurface3dPlot(spec: root),
      'schematic' => IuiSchematicView(spec: root),
      'canvas' => IuiDeclarativeCanvas(spec: root),
      'animator' => IuiAnimatorView(spec: root),
      'week-plan' => IuiWeekPlanView(spec: root),
      'habit-tracker' => IuiHabitTrackerView(spec: root, readOnly: readOnly),
      'weather-compare' => IuiWeatherCompareView(spec: root),
      'booking' => IuiBookingCompareView(spec: root),
      'recipe' => IuiRecipeView(spec: root, readOnly: readOnly),
      'goal-review' => IuiGoalReviewView(spec: root),
      'email-draft' => IuiEmailDraftView(
          spec: root,
          readOnly: readOnly,
          emailHost: (readOnly || widget.pairedPhone || !widget.persistState)
              ? null
              : (widget.batchHost ?? const ChannelIuiBatchHost()),
          emailAdapter: widget.emailAdapter,
          storageKey: batchJournalStorageKey(
              'email|${widget.stateScope ?? ''}|${widget.messageId}|${widget.cardIndex}'),
          onRequestAssistant: widget.previewOnly || readOnly
              ? null
              : (prompt) => widget.onPrompt(prompt),
        ),
      'file-preview' => IuiFilePreviewView(spec: root),
      'doc-review' => IuiDocReviewView(
          spec: root,
          readOnly: readOnly,
          allowWorkspaceActions: widget.allowFileActions &&
              !widget.previewOnly &&
              widget.settledText == null &&
              widget.persistState &&
              !widget.pairedPhone,
          reviewHost: widget.batchHost,
          contextKey:
              '${widget.stateScope ?? ''}|${widget.messageId}|${widget.cardIndex}',
        ),
      'spreadsheet' => IuiSpreadsheetView(
          spec: root,
          readOnly: readOnly,
          spreadsheetHost: widget.batchHost,
          allowWorkspaceExport: widget.allowFileActions &&
              !widget.previewOnly &&
              widget.settledText == null &&
              widget.persistState &&
              !widget.pairedPhone,
          contextKey:
              '${widget.stateScope ?? ''}|${widget.messageId}|${widget.cardIndex}',
        ),
      'meeting-notes' => IuiMeetingNotesView(spec: root, readOnly: readOnly),
      'source-matrix' => IuiSourceMatrixView(spec: root),
      'report' => IuiReportView(spec: root),
      'batch-preview' => IuiBatchPreviewView(
          spec: root,
          readOnly: readOnly,
          allowFileExecution: widget.allowFileActions &&
              !readOnly &&
              widget.settledText == null &&
              widget.persistState &&
              !widget.pairedPhone,
          batchHost: widget.batchHost,
          batchContextKey:
              '${widget.stateScope ?? ''}|${widget.messageId}|${widget.cardIndex}',
        ),
      'mind-map' => IuiMindMapView(spec: root),
      'language-study' => IuiLanguageStudyView(spec: root),
      'history-timeline' => IuiHistoryTimelineView(spec: root),
      'code-tabs' => IuiCodeTabsView(spec: root),
      'file-tree' => IuiFileTreeView(spec: root),
      'task-log' => IuiTaskLogView(spec: root),
      'error-card' => IuiErrorCardView(
          spec: root,
          onAction: widget.previewOnly ? null : widget.onPrompt,
        ),
      'device-status' => IuiDeviceStatusView(spec: root),
      'handoff' => IuiHandoffView(spec: root),
      'permission-confirm' => IuiPermissionConfirmView(
          spec: root,
          readOnly: readOnly,
          onDecision: widget.previewOnly
              ? null
              : (allowed) => widget.onPress(
                    allowed ? 'permission_allow' : 'permission_deny',
                    {'allowed': allowed},
                  ),
        ),
      'unit-converter' => IuiUnitConverterView(spec: root),
      'date-calc' => IuiDateCalcView(spec: root),
      'timezone' => IuiTimezoneView(spec: root),
      'dynamic-form' => IuiDynamicFormView(
          spec: root,
          readOnly: readOnly,
          onSubmit: widget.previewOnly
              ? null
              : (vals) => widget.onPress('dynamic_form_submit', vals),
        ),
      'wizard' => IuiWizardView(spec: root, readOnly: readOnly),
      'timer' => IuiTimerView(spec: root),
      _ => null,
    };
  }

  List<Widget> _actionRows(List<Map<String, Object?>> actions) {
    if (actions.isEmpty) return [_fallbackText(_root)];
    return [
      for (final action in actions)
        if (widget.previewOnly)
          Padding(
            padding: const EdgeInsets.symmetric(vertical: 2),
            child: Text('${action['label'] ?? action['prompt'] ?? ''}'),
          )
        else
          Padding(
            padding: const EdgeInsets.only(top: 6),
            child: ElasticPress(
              child: FilledButton.tonal(
                onPressed: () => widget.onPrompt(
                    '${action['prompt'] ?? action['label'] ?? ''}'),
                child:
                    Text('${action['label'] ?? action['prompt'] ?? 'Continue'}'),
              ),
            ),
          ),
    ];
  }

  List<Widget> _formFields(
      List<Map<String, Object?>> fields, Map<String, Object?> root) {
    if (fields.isEmpty) return [_fallbackText(root)];
    return [
      for (var i = 0; i < fields.length; i++) _field(fields[i], i),
      if (!widget.previewOnly) const SizedBox(height: 10),
      if (!widget.previewOnly)
        ElasticPress(
          child: FilledButton(
            onPressed: () => widget.onPrompt(jsonEncode(_values)),
            child: Text(
                '${root['useLabel'] ?? root['outputLabel'] ?? mozeT(context, 'Send', '发送')}'),
          ),
        ),
    ];
  }

  Widget _field(Map<String, Object?> field, int index) {
    final id = '${field['id'] ?? 'f$index'}';
    final label = '${field['label'] ?? id}';
    final type = '${field['type'] ?? 'text'}'.toLowerCase();
    final disabled = widget.previewOnly;

    if (type == 'select') {
      final options = field['options'] is List
          ? (field['options'] as List)
              .map((e) => e is Map ? '${e['label'] ?? e['value']}' : '$e')
              .toList()
          : <String>[];
      final initial =
          '${_values[id] ?? field['value'] ?? (options.isEmpty ? '' : options.first)}';
      if (!_values.containsKey(id) && initial.isNotEmpty) {
        _values[id] = initial;
      }
      if (widget.pairedPhone || options.length <= 4) {
        return Padding(
          padding: const EdgeInsets.only(top: 8),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(label, style: Theme.of(context).textTheme.labelMedium),
              const SizedBox(height: 4),
              Wrap(
                spacing: 6,
                runSpacing: 4,
                children: [
                  for (final option in options.toSet())
                    IuiChoice(
                      label: Text(option),
                      selected: initial == option,
                      onSelected: disabled
                          ? null
                          : (_) => setState(() => _values[id] = option),
                    ),
                ],
              ),
            ],
          ),
        );
      }
      return Padding(
        padding: const EdgeInsets.only(top: 8),
        child: DropdownButtonFormField<String>(
          isExpanded: true,
          initialValue: options.contains(initial) ? initial : null,
          decoration: InputDecoration(labelText: label),
          items: [
            for (final option in options)
              DropdownMenuItem(
                value: option,
                child: Text(option, overflow: TextOverflow.ellipsis),
              ),
          ],
          onChanged: disabled
              ? null
              : (value) {
                  if (value != null) setState(() => _values[id] = value);
                },
        ),
      );
    }

    if (type == 'date' && !widget.pairedPhone && !disabled) {
      final current = '${_values[id] ?? field['value'] ?? ''}'.trim();
      if (!_values.containsKey(id) && current.isNotEmpty) {
        _values[id] = current;
      }
      return ListTile(
        dense: true,
        contentPadding: EdgeInsets.zero,
        title: Text(label),
        subtitle: Text(current.isEmpty
            ? mozeT(context, 'Tap to pick date', '点击选择日期')
            : current),
        trailing: const AppIcon(Icons.calendar_today_outlined, size: 18),
        onTap: () async {
          final picked = await showDatePicker(
            context: context,
            firstDate: DateTime(1900),
            lastDate: DateTime(2200),
            initialDate: DateTime.tryParse(current) ?? DateTime.now(),
          );
          if (picked != null && mounted) {
            setState(
                () => _values[id] = picked.toIso8601String().split('T').first);
          }
        },
      );
    }

    final initialStr = '${field['value'] ?? ''}';
    if (!_values.containsKey(id) && initialStr.isNotEmpty) {
      _values[id] = initialStr;
    }
    final controller = _controllers.putIfAbsent(
        id, () => TextEditingController(text: initialStr));
    return Padding(
      padding: const EdgeInsets.only(top: 8),
      child: TextField(
        controller: controller,
        enabled: !disabled,
        readOnly: disabled,
        keyboardType: type == 'number'
            ? const TextInputType.numberWithOptions(decimal: true, signed: true)
            : (type == 'textarea' ? TextInputType.multiline : null),
        minLines: type == 'textarea' ? 3 : 1,
        maxLines: type == 'textarea' ? 6 : 1,
        decoration: InputDecoration(
            labelText: label, hintText: '${field['placeholder'] ?? ''}'),
        onChanged: disabled ? null : (value) => _values[id] = value,
      ),
    );
  }

  List<Widget> _quiz(List<Map<String, Object?>> questions,
      {bool isFlashcards = false}) {
    if (questions.isEmpty) return [_fallbackText(_root)];
    final scheme = Theme.of(context).colorScheme;
    final total = questions.length;
    var answeredCount = 0;
    var correctCount = 0;
    var hasGradedOptions = false;

    for (var i = 0; i < total; i++) {
      final opts = _items(questions[i]['options']);
      final correctIdx = _resolveQuizCorrectIndex(questions[i], opts);
      if (correctIdx != null) hasGradedOptions = true;
      if (opts.isEmpty) {
        if (_values['reveal_$i'] == true) answeredCount++;
      } else if (_quizAnswers.containsKey('q$i')) {
        answeredCount++;
        if (correctIdx != null && _quizAnswers['q$i'] == correctIdx) {
          correctCount++;
        }
      }
    }

    return [
      if (total > 1 || answeredCount > 0)
        Padding(
          padding: const EdgeInsets.only(bottom: 4),
          child: Text(
            hasGradedOptions
                ? mozeT(
                    context,
                    'Answered $answeredCount/$total · Correct $correctCount',
                    '已作答 $answeredCount/$total · 正确 $correctCount',
                  )
                : isFlashcards
                    ? mozeT(
                        context,
                        'Reviewed $answeredCount/$total cards',
                        '已看 $answeredCount/$total 张',
                      )
                    : mozeT(
                        context,
                        'Answered $answeredCount/$total',
                        '已查看 $answeredCount/$total',
                      ),
            style: Theme.of(context)
                .textTheme
                .labelSmall
                ?.copyWith(color: scheme.onSurfaceVariant),
          ),
        ),
      for (var i = 0; i < total; i++) ...[
        if (i > 0)
          Divider(
              height: 16,
              color: scheme.outlineVariant.withValues(alpha: 0.28)),
        _quizQuestionItem(context, questions[i], i),
      ],
    ];
  }

  int? _resolveQuizCorrectIndex(
      Map<String, Object?> question, List<Map<String, Object?>> opts) {
    final rawIdx = question['correctIndex'];
    if (rawIdx is num) {
      final idx = rawIdx.toInt();
      if (idx >= 0 && idx < opts.length) return idx;
    }
    for (var j = 0; j < opts.length; j++) {
      if (opts[j]['correct'] == true) return j;
    }
    return null;
  }

  Widget _quizQuestionItem(
      BuildContext context, Map<String, Object?> q, int i) {
    final scheme = Theme.of(context).colorScheme;
    final opts = _items(q['options']);
    final hint = '${q['hint'] ?? ''}'.trim();
    final explanation = '${q['explanation'] ?? ''}'.trim();
    final openAnswer = '${q['a'] ?? explanation}'.trim();
    final promptText = '${q['q'] ?? ''}'.trim();
    final hintVisible = _revealedQuizHints.contains(i);

    if (opts.isEmpty && openAnswer.isNotEmpty) {
      final revealed = _values['reveal_$i'] == true;
      return Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Padding(
            padding: const EdgeInsets.only(top: 4, bottom: 6),
            child: Text(promptText,
                style: Theme.of(context).textTheme.titleSmall),
          ),
          if (hint.isNotEmpty) ...[
            TextButton.icon(
              style: TextButton.styleFrom(
                padding: const EdgeInsets.symmetric(horizontal: 4, vertical: 2),
                visualDensity: VisualDensity.compact,
              ),
              onPressed: () => setState(() {
                if (!_revealedQuizHints.remove(i)) _revealedQuizHints.add(i);
              }),
              icon: const AppIcon(Icons.lightbulb_outline, size: 15),
              label: Text(hintVisible
                  ? mozeT(context, 'Hide hint', '收起提示')
                  : mozeT(context, 'Hint', '提示')),
            ),
            if (hintVisible)
              Padding(
                padding: const EdgeInsets.only(bottom: 6),
                child: Text(hint,
                    style: Theme.of(context)
                        .textTheme
                        .bodySmall
                        ?.copyWith(color: scheme.onSurfaceVariant)),
              ),
          ],
          Container(
            padding: const EdgeInsets.fromLTRB(14, 14, 14, 10),
            decoration: BoxDecoration(
              color: IuiTokens.softSurface(scheme),
              borderRadius: BorderRadius.circular(IuiTokens.surfaceRadius),
            ),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                if (revealed)
                  Padding(
                    padding: const EdgeInsets.only(bottom: 10),
                    child: MozeSelectableText(openAnswer,
                        style: IuiTokens.bodyStyle(context)),
                  )
                else
                  Padding(
                    padding: const EdgeInsets.only(bottom: 10),
                    child: Text(
                      mozeT(context, 'Tap below to reveal definition',
                          '轻点下方查看释义'),
                      style: IuiTokens.metaStyle(context),
                    ),
                  ),
                const IuiDivider(height: 12),
                Wrap(
                  spacing: 8,
                  runSpacing: 4,
                  children: [
                    IuiQuietChip(
                      dense: true,
                      leading: AppIcon(
                        revealed
                            ? Icons.visibility_off_outlined
                            : Icons.visibility_outlined,
                        size: 15,
                        color: scheme.onSurfaceVariant,
                      ),
                      label: revealed
                          ? mozeT(context, 'Hide answer', '收起答案')
                          : mozeT(context, 'Reveal answer', '查看答案'),
                      selected: revealed,
                      onTap: () {
                        setState(() =>
                            _recordInteractiveValue('reveal_$i', !revealed));
                        unawaited(_saveState());
                      },
                    ),
                    if (!widget.previewOnly && promptText.isNotEmpty)
                      IuiQuietChip(
                        dense: true,
                        label: mozeT(context, 'Ask bot to explain', '让助手讲解'),
                        selected: false,
                        onTap: () => widget.onPrompt(
                          mozeT(context, 'Explain: $promptText',
                              '请详细解释这道题：$promptText'),
                        ),
                      ),
                  ],
                ),
              ],
            ),
          ),
        ],
      );
    }

    final picked = _quizAnswers['q$i'];
    final answered = picked != null;
    final correctIdx = _resolveQuizCorrectIndex(q, opts);

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Padding(
          padding: const EdgeInsets.only(top: 4, bottom: 4),
          child: Text(promptText,
              style: Theme.of(context).textTheme.titleSmall),
        ),
        if (hint.isNotEmpty && !answered) ...[
          Align(
            alignment: Alignment.centerLeft,
            child: TextButton.icon(
              style: TextButton.styleFrom(
                padding: const EdgeInsets.symmetric(horizontal: 4, vertical: 2),
                visualDensity: VisualDensity.compact,
              ),
              onPressed: () => setState(() {
                if (!_revealedQuizHints.remove(i)) _revealedQuizHints.add(i);
              }),
              icon: const AppIcon(Icons.lightbulb_outline, size: 15),
              label: Text(hintVisible
                  ? mozeT(context, 'Hide hint', '收起提示')
                  : mozeT(context, 'Hint', '提示')),
            ),
          ),
          if (hintVisible)
            Padding(
              padding: const EdgeInsets.only(bottom: 6),
              child: Text(hint,
                  style: Theme.of(context)
                      .textTheme
                      .bodySmall
                      ?.copyWith(color: scheme.onSurfaceVariant)),
            ),
        ],
        for (var j = 0; j < opts.length; j++)
          Padding(
            padding: const EdgeInsets.only(top: 5),
            child: () {
              final optText =
                  '${opts[j]['text'] ?? opts[j]['label'] ?? ''}'.trim();
              final isPicked = picked == j;
              final isCorrect = correctIdx == j;
              Color? borderColor;
              Color? bgColor;
              IconData? trailingIcon;
              Color? iconColor;
              if (answered) {
                if (correctIdx != null && isCorrect) {
                  borderColor = scheme.success;
                  bgColor = scheme.success.withValues(alpha: 0.12);
                  trailingIcon = Icons.check_circle_outline;
                  iconColor = scheme.success;
                } else if (isPicked && correctIdx != null && !isCorrect) {
                  borderColor = scheme.error;
                  bgColor = scheme.error.withValues(alpha: 0.10);
                  trailingIcon = Icons.cancel_outlined;
                  iconColor = scheme.error;
                } else if (isPicked) {
                  borderColor = scheme.primary;
                  bgColor = scheme.primary.withValues(alpha: 0.08);
                }
              }
              return OutlinedButton(
                onPressed: (answered || widget.previewOnly)
                    ? null
                    : () {
                        setState(() {
                          _dirtyStateKeys.add('q$i');
                          _quizAnswers['q$i'] = j;
                        });
                        unawaited(_saveState());
                      },
                style: OutlinedButton.styleFrom(
                  alignment: Alignment.centerLeft,
                  padding:
                      const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
                  backgroundColor: bgColor,
                  side: borderColor != null
                      ? BorderSide(color: borderColor, width: 1.6)
                      : null,
                ),
                child: Row(
                  children: [
                    Expanded(
                      child: Text(
                        optText,
                        style: Theme.of(context)
                            .textTheme
                            .bodyMedium
                            ?.copyWith(color: scheme.onSurface),
                      ),
                    ),
                    if (trailingIcon != null) ...[
                      const SizedBox(width: 8),
                      AppIcon(trailingIcon, size: 18, color: iconColor),
                    ],
                  ],
                ),
              );
            }(),
          ),
        if (answered && explanation.isNotEmpty)
          Padding(
            padding: const EdgeInsets.only(top: 6),
            child: Text(
              explanation,
              style: Theme.of(context)
                  .textTheme
                  .bodySmall
                  ?.copyWith(color: scheme.onSurfaceVariant),
            ),
          ),
        if (answered && !widget.previewOnly && promptText.isNotEmpty)
          Align(
            alignment: Alignment.centerRight,
            child: TextButton(
              onPressed: () => widget.onPrompt(
                mozeT(context, 'Explain: $promptText', '请详细讲解这题：$promptText'),
              ),
              child: Text(mozeT(context, 'Ask bot to explain', '让助手讲解')),
            ),
          ),
      ],
    );
  }

  Color _statusToneColor(BuildContext context, String state) {
    final scheme = Theme.of(context).colorScheme;
    switch (state.toLowerCase()) {
      case 'ok':
      case 'done':
      case 'ready':
      case 'success':
        return scheme.success;
      case 'warn':
      case 'warning':
      case 'running':
      case 'pending':
        return scheme.warning;
      case 'error':
      case 'failed':
      case 'down':
        return scheme.error;
      default:
        return scheme.primary;
    }
  }

  IconData _statusToneIcon(String state) {
    switch (state.toLowerCase()) {
      case 'ok':
      case 'done':
      case 'ready':
      case 'success':
        return Icons.check_circle_outline;
      case 'warn':
      case 'warning':
        return Icons.warning_amber_rounded;
      case 'error':
      case 'failed':
      case 'down':
        return Icons.error_outline;
      case 'running':
        return Icons.autorenew;
      default:
        return Icons.info_outline;
    }
  }

  Widget _statusCard(Map<String, Object?> root) {
    final scheme = Theme.of(context).colorScheme;
    final summary = '${root['summary'] ?? ''}'.trim();
    final items = _items(root['items']);
    if (summary.isEmpty && items.isEmpty) return _fallbackText(root);
    return Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
      if (summary.isNotEmpty)
        Padding(
          padding: const EdgeInsets.only(bottom: 8),
          child: Text(summary, style: Theme.of(context).textTheme.bodyMedium),
        ),
      for (final item in items)
        Padding(
          padding: const EdgeInsets.symmetric(vertical: 4),
          child: Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Padding(
                padding: const EdgeInsets.only(top: 2),
                child: AppIcon(
                  _statusToneIcon('${item['state'] ?? 'info'}'),
                  size: 16,
                  color: _statusToneColor(context, '${item['state'] ?? 'info'}'),
                ),
              ),
              const SizedBox(width: 8),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Wrap(
                      spacing: 8,
                      runSpacing: 4,
                      crossAxisAlignment: WrapCrossAlignment.center,
                      children: [
                        Text(
                          '${item['label'] ?? ''}',
                          style:
                              Theme.of(context).textTheme.bodyMedium?.copyWith(
                                    fontWeight: FontWeight.w600,
                                  ),
                        ),
                        if ('${item['value'] ?? ''}'.trim().isNotEmpty)
                          Container(
                            padding: const EdgeInsets.symmetric(
                                horizontal: 8, vertical: 2),
                            decoration: BoxDecoration(
                              color: _statusToneColor(
                                      context, '${item['state'] ?? 'info'}')
                                  .withValues(alpha: 0.14),
                              borderRadius: BorderRadius.circular(999),
                            ),
                            child: Text(
                              '${item['value']}',
                              style: Theme.of(context)
                                  .textTheme
                                  .labelSmall
                                  ?.copyWith(
                                    color: _statusToneColor(context,
                                        '${item['state'] ?? 'info'}'),
                                    fontWeight: FontWeight.w700,
                                  ),
                            ),
                          ),
                      ],
                    ),
                    if ('${item['detail'] ?? ''}'.trim().isNotEmpty)
                      Padding(
                        padding: const EdgeInsets.only(top: 2),
                        child: Text(
                          '${item['detail']}',
                          style: Theme.of(context)
                              .textTheme
                              .bodySmall
                              ?.copyWith(color: scheme.onSurfaceVariant),
                        ),
                      ),
                  ],
                ),
              ),
            ],
          ),
        ),
    ]);
  }

  Widget _kvCard(Map<String, Object?> root) {
    final scheme = Theme.of(context).colorScheme;
    final items = _items(root['items']);
    final note = '${root['note'] ?? ''}'.trim();
    if (items.isEmpty && note.isEmpty) return _fallbackText(root);

    return LayoutBuilder(builder: (context, constraints) {
      final scale = MediaQuery.textScalerOf(context).scale(14) / 14.0;
      // On phone-width cards the measured value needs the full line. Keep
      // label over value below 420dp instead of squeezing the right column.
      final narrow = constraints.maxWidth < 420 || scale > 1.35;

      return Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        for (var i = 0; i < items.length; i++) ...[
          if (i > 0)
            Divider(
                height: 10,
                color: scheme.outlineVariant.withValues(alpha: 0.24)),
          () {
            final item = items[i];
            final label = '${item['label'] ?? ''}'.trim();
            final val = '${item['value'] ?? '—'}'.trim();
            final displayVal = val.isEmpty ? '—' : val;
            final copyBtn = (item['copyable'] == true && val.isNotEmpty)
                ? IconButton(
                    visualDensity: VisualDensity.compact,
                    tooltip: mozeT(context, 'Copy', '复制'),
                    icon: const AppIcon(Icons.copy, size: 15),
                    onPressed: () {
                      unawaited(Clipboard.setData(ClipboardData(text: val)));
                      ScaffoldMessenger.maybeOf(context)?.showSnackBar(SnackBar(
                          content: Text(mozeT(context, 'Copied', '已复制')),
                          duration: const Duration(seconds: 2)));
                    },
                  )
                : null;
            if (narrow || label.length > 18 || displayVal.length > 26) {
              return Padding(
                padding: const EdgeInsets.symmetric(vertical: 4),
                child: Row(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(
                            label,
                            style: Theme.of(context)
                                .textTheme
                                .bodySmall
                                ?.copyWith(color: scheme.onSurfaceVariant),
                          ),
                          const SizedBox(height: 2),
                          MozeSelectableText(
                            displayVal,
                            style: Theme.of(context)
                                .textTheme
                                .bodyMedium
                                ?.copyWith(fontWeight: FontWeight.w600),
                          ),
                        ],
                      ),
                    ),
                    if (copyBtn != null) copyBtn,
                  ],
                ),
              );
            }
            return Padding(
              padding: const EdgeInsets.symmetric(vertical: 4),
              child: Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Expanded(
                    flex: 4,
                    child: Text(
                      label,
                      style: Theme.of(context)
                          .textTheme
                          .bodySmall
                          ?.copyWith(color: scheme.onSurfaceVariant),
                    ),
                  ),
                  const SizedBox(width: 16),
                  Expanded(
                    flex: 6,
                    child: MozeSelectableText(
                      displayVal,
                      textAlign: TextAlign.end,
                      style: Theme.of(context)
                          .textTheme
                          .bodyMedium
                          ?.copyWith(fontWeight: FontWeight.w600),
                    ),
                  ),
                  if (copyBtn != null) copyBtn,
                ],
              ),
            );
          }(),
        ],
        if (note.isNotEmpty)
          Padding(
            padding: const EdgeInsets.only(top: 8),
            child: Text(note,
                style: Theme.of(context)
                    .textTheme
                    .bodySmall
                    ?.copyWith(color: scheme.onSurfaceVariant)),
          ),
      ]);
    });
  }

  Widget _progressCard(Map<String, Object?> root) {
    final scheme = Theme.of(context).colorScheme;
    final pctNum = iuiAsFiniteDouble(root['percent']);
    final summary = '${root['summary'] ?? ''}'.trim();
    final steps = _items(root['steps']);
    if (pctNum == null && summary.isEmpty && steps.isEmpty) {
      return _fallbackText(root);
    }
    return Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
      if (pctNum != null) ...[
        Row(children: [
          Expanded(
            child: ClipRRect(
              borderRadius: BorderRadius.circular(999),
              child: LinearProgressIndicator(
                value: (pctNum / 100.0).clamp(0.0, 1.0),
                minHeight: 7,
              ),
            ),
          ),
          const SizedBox(width: 10),
          Text('${pctNum.round()}%',
              style: Theme.of(context).textTheme.labelMedium),
        ]),
        const SizedBox(height: 8),
      ],
      if (summary.isNotEmpty)
        Padding(
          padding: const EdgeInsets.only(bottom: 6),
          child: Text(summary, style: Theme.of(context).textTheme.bodyMedium),
        ),
      for (final step in steps)
        Padding(
          padding: const EdgeInsets.symmetric(vertical: 3),
          child: Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
            Padding(
              padding: const EdgeInsets.only(top: 2),
              child: AppIcon(
                _statusToneIcon('${step['state'] ?? 'pending'}'),
                size: 16,
                color: _statusToneColor(context, '${step['state'] ?? 'pending'}'),
              ),
            ),
            const SizedBox(width: 8),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text('${step['label'] ?? ''}',
                      style: Theme.of(context).textTheme.bodyMedium),
                  if ('${step['detail'] ?? ''}'.trim().isNotEmpty)
                    Text('${step['detail']}',
                        style: Theme.of(context)
                            .textTheme
                            .bodySmall
                            ?.copyWith(color: scheme.onSurfaceVariant)),
                ],
              ),
            ),
          ]),
        ),
    ]);
  }

  Widget _metricCard(Map<String, Object?> root) {
    final scheme = Theme.of(context).colorScheme;
    final value = iuiDisplayValue(root['value'], emptyFallback: '—');
    final unit = '${root['unit'] ?? ''}'.trim();
    final delta = '${root['delta'] ?? ''}'.trim();
    final trend = '${root['trend'] ?? ''}'.toLowerCase();
    final detail = '${root['detail'] ?? ''}'.trim();
    final deltaColor = trend == 'down'
        ? scheme.error
        : trend == 'up'
            ? scheme.success
            : scheme.primary;
    return Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
      Wrap(
        spacing: 8,
        runSpacing: 4,
        crossAxisAlignment: WrapCrossAlignment.center,
        children: [
          Text(
            value,
            style: Theme.of(context)
                .textTheme
                .headlineSmall
                ?.copyWith(fontWeight: FontWeight.w700),
          ),
          if (unit.isNotEmpty)
            Text(unit,
                style: Theme.of(context)
                    .textTheme
                    .bodyMedium
                    ?.copyWith(color: scheme.onSurfaceVariant)),
          if (delta.isNotEmpty)
            Container(
              padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 2),
              decoration: BoxDecoration(
                color: deltaColor.withValues(alpha: 0.14),
                borderRadius: BorderRadius.circular(999),
              ),
              child: Text(
                delta,
                style: Theme.of(context).textTheme.labelSmall?.copyWith(
                      color: deltaColor,
                      fontWeight: FontWeight.w700,
                    ),
              ),
            ),
        ],
      ),
      if (detail.isNotEmpty)
        Padding(
          padding: const EdgeInsets.only(top: 6),
          child: Text(detail,
              style: Theme.of(context)
                  .textTheme
                  .bodySmall
                  ?.copyWith(color: scheme.onSurfaceVariant)),
        ),
    ]);
  }

  Widget _usageCard(Map<String, Object?> root) {
    final scheme = Theme.of(context).colorScheme;
    final service = '${root['service'] ?? ''}'.trim();
    final badge = '${root['badge'] ?? root['status'] ?? ''}'.trim();
    final meters = _items(root['meters']);
    final note = '${root['note'] ?? ''}'.trim();
    if (service.isEmpty && badge.isEmpty && meters.isEmpty) {
      return _fallbackText(root);
    }
    return Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
      if (service.isNotEmpty || badge.isNotEmpty)
        Padding(
          padding: const EdgeInsets.only(bottom: 8),
          child: Wrap(
            spacing: 8,
            runSpacing: 4,
            crossAxisAlignment: WrapCrossAlignment.center,
            children: [
              if (service.isNotEmpty)
                Text(service,
                    style: Theme.of(context)
                        .textTheme
                        .titleSmall
                        ?.copyWith(fontWeight: FontWeight.w700)),
              if (badge.isNotEmpty)
                Container(
                  padding:
                      const EdgeInsets.symmetric(horizontal: 8, vertical: 2),
                  decoration: BoxDecoration(
                    color: scheme.primaryContainer,
                    borderRadius: BorderRadius.circular(999),
                  ),
                  child: Text(badge,
                      style: Theme.of(context)
                          .textTheme
                          .labelSmall
                          ?.copyWith(color: scheme.onPrimaryContainer)),
                ),
            ],
          ),
        ),
      for (final meter in meters) ...[
        Padding(
          padding: const EdgeInsets.only(top: 4),
          child: Row(children: [
            Expanded(
              child: Text('${meter['label'] ?? ''}',
                  style: Theme.of(context).textTheme.bodyMedium),
            ),
            if ('${meter['usedText'] ?? ''}'.trim().isNotEmpty) ...[
              const SizedBox(width: 8),
              Text('${meter['usedText']}',
                  style: Theme.of(context)
                      .textTheme
                      .labelMedium
                      ?.copyWith(color: scheme.onSurfaceVariant)),
            ],
          ]),
        ),
        if (iuiAsFiniteDouble(meter['percent']) != null)
          Padding(
            padding: const EdgeInsets.symmetric(vertical: 4),
            child: ClipRRect(
              borderRadius: BorderRadius.circular(999),
              child: LinearProgressIndicator(
                value: (iuiAsFiniteDouble(meter['percent'])! / 100.0)
                    .clamp(0.0, 1.0),
                minHeight: 6,
                color: _statusToneColor(context, '${meter['tone'] ?? 'info'}'),
              ),
            ),
          ),
        if ('${meter['detail'] ?? meter['resetsAt'] ?? ''}'.trim().isNotEmpty)
          Text(
            '${meter['detail'] ?? meter['resetsAt']}',
            style: Theme.of(context)
                .textTheme
                .bodySmall
                ?.copyWith(color: scheme.onSurfaceVariant),
          ),
      ],
      if (note.isNotEmpty)
        Padding(
          padding: const EdgeInsets.only(top: 8),
          child: Text(note,
              style: Theme.of(context)
                  .textTheme
                  .bodySmall
                  ?.copyWith(color: scheme.onSurfaceVariant)),
        ),
    ]);
  }

  Widget _linkCard(Map<String, Object?> root) {
    final url = '${root['url'] ?? ''}'.trim();
    final label = '${root['label'] ?? url}'.trim();
    if (widget.pairedPhone || widget.previewOnly) {
      final host = Uri.tryParse(url)?.host ?? '';
      return Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          AppIcon(Icons.link_outlined,
              size: 16, color: Theme.of(context).colorScheme.onSurfaceVariant),
          const SizedBox(width: 6),
          Flexible(
            child: Text(
              [label.isEmpty ? url : label, if (host.isNotEmpty) host]
                  .join(' · '),
              style: IuiTokens.bodyStyle(context, muted: true)
                  .copyWith(fontSize: 14.5),
            ),
          ),
        ],
      );
    }
    final safeUrl = normalizeExternalUrl(url);
    return Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
      if (url.isNotEmpty)
        Wrap(spacing: 8, runSpacing: 6, children: [
          if (safeUrl != null)
            FilledButton.tonalIcon(
              onPressed: () {
                unawaited(mozeFrontendChannel
                    .invokeMethod('openExternalUrl', {'url': safeUrl})
                    .catchError((_) => null));
              },
              icon: const AppIcon(Icons.open_in_new, size: 16),
              label: Text(label.isEmpty ? url : label),
            )
          else
            Text(label.isEmpty ? url : label),
          IconButton(
            tooltip: mozeT(context, 'Copy link', '复制链接'),
            onPressed: () {
              unawaited(Clipboard.setData(ClipboardData(text: url)));
              ScaffoldMessenger.maybeOf(context)?.showSnackBar(SnackBar(
                  content: Text(mozeT(context, 'Link copied', '已复制链接')),
                  duration: const Duration(seconds: 2)));
            },
            icon: const AppIcon(Icons.copy, size: 16),
          ),
        ]),
    ]);
  }

  Widget _taskView(List<Map<String, Object?>> items) {
    if (items.isEmpty) return _fallbackText(_root);
    final scheme = Theme.of(context).colorScheme;
    var doneCount = 0;
    for (var i = 0; i < items.length; i++) {
      final done = _values['d$i'] as bool? ?? items[i]['done'] == true;
      if (done) doneCount++;
    }
    final visibleCount = _tasksExpanded || items.length <= 8 ? items.length : 8;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Row(
          children: [
            Expanded(
              child: ClipRRect(
                borderRadius: BorderRadius.circular(999),
                child: LinearProgressIndicator(
                  value: items.isEmpty ? 0 : doneCount / items.length,
                  minHeight: 5,
                ),
              ),
            ),
            const SizedBox(width: 10),
            Text(
              '$doneCount/${items.length}',
              style: Theme.of(context)
                  .textTheme
                  .labelSmall
                  ?.copyWith(color: scheme.onSurfaceVariant),
            ),
          ],
        ),
        const SizedBox(height: 4),
        for (var i = 0; i < visibleCount; i++)
          CheckboxListTile(
            dense: true,
            contentPadding: EdgeInsets.zero,
            value: _values['d$i'] as bool? ?? items[i]['done'] == true,
            title: Text('${items[i]['label'] ?? ''}'),
            onChanged: widget.previewOnly
                ? null
                : (value) {
                    setState(() =>
                        _recordInteractiveValue('d$i', value ?? false));
                    unawaited(_saveState());
                  },
          ),
        if (items.length > 8)
          Align(
            alignment: Alignment.centerLeft,
            child: TextButton(
              onPressed: () => setState(() => _tasksExpanded = !_tasksExpanded),
              child: Text(_tasksExpanded
                  ? mozeT(context, 'Show fewer tasks', '收起更多任务')
                  : mozeT(context, 'Show all ${items.length} tasks',
                      '展开全部 ${items.length} 项')),
            ),
          ),
      ],
    );
  }

  Widget _calculator(Map<String, Object?> root) {
    final scheme = Theme.of(context).colorScheme;
    final sliders = _items(root['sliders']);
    final readouts = _items(root['readouts']);
    final breakdown = _items(root['breakdown']);
    final values = <String, double>{};
    var hasDirtySlider = false;

    for (var i = 0; i < sliders.length; i++) {
      final slider = sliders[i];
      final id = '${slider['id'] ?? 'v$i'}';
      final min = iuiAsFiniteDouble(slider['min']) ?? 0;
      final max = iuiAsFiniteDouble(slider['max']) ?? 1;
      final defaultVal = iuiAsFiniteDouble(slider['value']) ?? min;
      final rawVal = iuiAsFiniteDouble(_values[id]) ?? defaultVal;
      final step = iuiAsFiniteDouble(slider['step']);
      final effectiveStep = (step != null && step > 0)
          ? step
          : (max > min &&
                  (max - min) <= 500 &&
                  min == min.roundToDouble() &&
                  max == max.roundToDouble() &&
                  rawVal == rawVal.roundToDouble())
              ? 1.0
              : null;
      final snapped = _snapSliderValue(rawVal, min, max, effectiveStep);
      values[id] = snapped;
      if (_values.containsKey(id) &&
          (snapped - _snapSliderValue(defaultVal, min, max, effectiveStep))
                  .abs() >
              1e-6) {
        hasDirtySlider = true;
      }
    }

    final scope = Map<String, double>.from(values);
    final readoutValues = <double?>[];
    for (final readout in readouts) {
      final result = evaluateMathExpression(
          '${readout['expr'] ?? readout['expression'] ?? readout['formula'] ?? ''}',
          scope);
      readoutValues.add(result);
      final key = _calculatorKey(readout);
      if (key != null && result != null) scope[key] = result;
    }
    final breakdownValues = <double?>[];
    for (final row in breakdown) {
      final result = evaluateMathExpression(
          '${row['expr'] ?? row['expression'] ?? row['formula'] ?? ''}',
          scope);
      breakdownValues.add(result);
      final key = _calculatorKey(row);
      if (key != null && result != null) scope[key] = result;
    }

    String formatReadout(Map<String, Object?> row, double? value) {
      if (value == null || !value.isFinite) return '—';
      final unit = '${row['unit'] ?? ''}'.trim();
      final fmt = row['format'];
      String formatted = value.toStringAsFixed(value % 1 == 0 ? 0 : 2);
      if (fmt is String && fmt.contains('%')) {
        final match = RegExp(r'%(\.\d+)?f').firstMatch(fmt);
        if (match != null) {
          final dec = match.group(1) != null
              ? int.tryParse(match.group(1)!.substring(1)) ?? 2
              : 2;
          formatted = fmt.replaceFirst(match.group(0)!, value.toStringAsFixed(dec));
        }
      }
      return unit.isEmpty ? formatted : '$formatted $unit';
    }

    return Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
      for (var i = 0; i < sliders.length; i++)
        Builder(builder: (context) {
          final slider = sliders[i];
          final id = '${slider['id'] ?? 'v$i'}';
          final min = iuiAsFiniteDouble(slider['min']) ?? 0;
          final max = iuiAsFiniteDouble(slider['max']) ?? 1;
          final effectiveMax = max > min ? max : min + 1;
          final step = iuiAsFiniteDouble(slider['step']);
          final initVal = iuiAsFiniteDouble(slider['value']) ?? min;
          final effectiveStep = (step != null && step > 0)
              ? step
              : (max > min &&
                      (max - min) <= 500 &&
                      min == min.roundToDouble() &&
                      max == max.roundToDouble() &&
                      initVal == initVal.roundToDouble())
                  ? 1.0
                  : null;
          final divisions = effectiveStep != null &&
                  ((effectiveMax - min) / effectiveStep).round() >= 1 &&
                  ((effectiveMax - min) / effectiveStep).round() <= 500
              ? ((effectiveMax - min) / effectiveStep).round()
              : null;
          final value = (values[id] ?? min).clamp(min, effectiveMax).toDouble();
          final decimals = value == value.roundToDouble()
              ? 0
              : (effectiveStep != null && effectiveStep < 1 ? 2 : 1);
          final unit = '${slider['unit'] ?? ''}'.trim();
          return IuiQuietSlider(
            label: '${slider['label'] ?? id}',
            value: value,
            valueText: IuiFormat.unit(value, unit, maxDecimals: decimals),
            min: min,
            max: effectiveMax,
            divisions: divisions,
            onChanged: (next) => setState(() => _values[id] =
                _snapSliderValue(next, min, effectiveMax, effectiveStep)),
          );
        }),
      if (hasDirtySlider)
        Align(
          alignment: Alignment.centerRight,
          child: TextButton(
            style: TextButton.styleFrom(
              padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
              visualDensity: VisualDensity.compact,
            ),
            onPressed: () => setState(() {
              for (var i = 0; i < sliders.length; i++) {
                _values.remove('${sliders[i]['id'] ?? 'v$i'}');
              }
            }),
            child: Text(mozeT(context, 'Reset values', '重置参数')),
          ),
        ),
      for (var i = 0; i < readouts.length; i++)
        _factRow(
          '${readouts[i]['label'] ?? readouts[i]['id'] ?? ''}',
          formatReadout(readouts[i], readoutValues[i]),
        ),
      if (breakdown.isNotEmpty)
        Divider(height: 18, color: scheme.outlineVariant.withValues(alpha: 0.35)),
      for (var i = 0; i < breakdown.length; i++)
        _factRow(
          '${breakdown[i]['label'] ?? breakdown[i]['id'] ?? ''}',
          formatReadout(breakdown[i], breakdownValues[i]),
        ),
    ]);
  }

  String? _calculatorKey(Map<String, Object?> row) {
    final id = '${row['id'] ?? row['name'] ?? row['key'] ?? ''}'.trim();
    if (id.isNotEmpty) return id;
    final label = '${row['label'] ?? ''}'.trim();
    return RegExp(r'^[A-Za-z_][A-Za-z0-9_]*$').hasMatch(label) ? label : null;
  }

  Widget _factRow(String label, String value) {
    final scheme = Theme.of(context).colorScheme;
    return LayoutBuilder(builder: (context, constraints) {
      final narrow = constraints.maxWidth < 420 ||
          MediaQuery.textScalerOf(context).scale(14) / 14.0 > 1.35;
      if (narrow) {
        return Padding(
          padding: const EdgeInsets.symmetric(vertical: 4),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(label,
                  style: Theme.of(context)
                      .textTheme
                      .bodySmall
                      ?.copyWith(color: scheme.onSurfaceVariant)),
              const SizedBox(height: 2),
              Text(value, style: Theme.of(context).textTheme.titleSmall),
            ],
          ),
        );
      }
      return Padding(
        padding: const EdgeInsets.symmetric(vertical: 3),
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Expanded(flex: 4, child: Text(label)),
            const SizedBox(width: 16),
            Expanded(
              flex: 6,
              child: Align(
                alignment: AlignmentDirectional.centerEnd,
                child: Text(
                  value,
                  textAlign: TextAlign.end,
                  style: Theme.of(context).textTheme.titleSmall,
                ),
              ),
            ),
          ],
        ),
      );
    });
  }

  Widget _cardsView(List<Map<String, Object?>> cards,
      {required bool isComparison}) {
    if (cards.isEmpty) return _fallbackText(_root);
    final scheme = Theme.of(context).colorScheme;

    Set<String> differingLabels = {};
    if (isComparison && cards.length >= 2) {
      final byLabel = <String, Set<String>>{};
      for (final card in cards) {
        for (final f in _items(card['fields'])) {
          final lbl = '${f['label'] ?? ''}'.trim();
          if (lbl.isEmpty) continue;
          byLabel.putIfAbsent(lbl, () => <String>{}).add(
              iuiDisplayValue(f['value'], emptyFallback: '—').toLowerCase());
        }
      }
      differingLabels = {
        for (final e in byLabel.entries)
          if (e.value.length > 1) e.key,
      };
    }

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        if (isComparison && cards.length >= 2)
          Padding(
            padding: const EdgeInsets.only(bottom: 6),
            child: Align(
              alignment: Alignment.centerLeft,
              child: IuiChoice(
                toggle: true,
                label: Text(mozeT(context, 'Differences only', '只看差异')),
                selected: _comparisonDiffOnly,
                onSelected: (v) => setState(() => _comparisonDiffOnly = v),
              ),
            ),
          ),
        for (var i = 0; i < cards.length; i++) ...[
          if (i > 0)
            Divider(
                height: 16,
                color: scheme.outlineVariant.withValues(alpha: 0.28)),
          _singleCardBlock(
            context,
            cards[i],
            differingLabels:
                _comparisonDiffOnly ? differingLabels : null,
          ),
        ],
      ],
    );
  }

  Widget _singleCardBlock(
    BuildContext context,
    Map<String, Object?> item, {
    Set<String>? differingLabels,
  }) {
    final scheme = Theme.of(context).colorScheme;
    final title = '${item['title'] ?? ''}'.trim();
    final badge = item['badge']?.toString().trim() ?? '';
    final subtitle = '${item['subtitle'] ?? ''}'.trim();
    final fields = [
      for (final f in _items(item['fields']))
        if (differingLabels == null ||
            differingLabels.contains('${f['label'] ?? ''}'.trim()))
          f,
    ];
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 4),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Wrap(
            spacing: 8,
            runSpacing: 4,
            crossAxisAlignment: WrapCrossAlignment.center,
            children: [
              if (title.isNotEmpty)
                Text(title,
                    style: Theme.of(context)
                        .textTheme
                        .titleSmall
                        ?.copyWith(fontWeight: FontWeight.w600)),
              if (badge.isNotEmpty)
                Container(
                  padding:
                      const EdgeInsets.symmetric(horizontal: 8, vertical: 2),
                  decoration: BoxDecoration(
                    color: scheme.primaryContainer.withValues(alpha: 0.55),
                    borderRadius: BorderRadius.circular(999),
                  ),
                  child: Text(
                    badge,
                    style: Theme.of(context).textTheme.labelSmall?.copyWith(
                          color: scheme.onPrimaryContainer,
                          fontWeight: FontWeight.w600,
                        ),
                  ),
                ),
            ],
          ),
          if (subtitle.isNotEmpty)
            Padding(
              padding: const EdgeInsets.only(top: 2),
              child: Text(subtitle,
                  style: Theme.of(context)
                      .textTheme
                      .bodySmall
                      ?.copyWith(color: scheme.onSurfaceVariant)),
            ),
          if (fields.isNotEmpty) const SizedBox(height: 4),
          for (final field in fields)
            _fieldFact('${field['label'] ?? ''}', field['value']),
          if (!widget.previewOnly &&
              '${item['actionPrompt'] ?? ''}'.trim().isNotEmpty)
            Builder(builder: (context) {
              final actionPrompt = '${item['actionPrompt']}'.trim();
              return Padding(
                padding: const EdgeInsets.only(top: 8),
                child: DecoratedBox(
                  decoration: BoxDecoration(
                    color: Theme.of(context)
                        .colorScheme
                        .surfaceContainerHighest
                        .withValues(alpha: .45),
                    borderRadius: BorderRadius.circular(12),
                  ),
                  child: Padding(
                    padding: const EdgeInsets.fromLTRB(10, 8, 8, 8),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: [
                        Text(
                          mozeT(context, 'Sends this request',
                              '点击后将发送此请求'),
                          style: Theme.of(context)
                              .textTheme
                              .labelSmall
                              ?.copyWith(
                                  color: Theme.of(context)
                                      .colorScheme
                                      .onSurfaceVariant),
                        ),
                        const SizedBox(height: 3),
                        Text(actionPrompt,
                            style: Theme.of(context).textTheme.bodyMedium),
                        const SizedBox(height: 6),
                        Align(
                          alignment: AlignmentDirectional.centerEnd,
                          child: FilledButton.tonalIcon(
                            onPressed: () => widget.onPrompt(actionPrompt),
                            icon: const AppIcon(Icons.send_rounded, size: 16),
                            label: Text(
                                mozeT(context, 'Send request', '发送请求')),
                          ),
                        ),
                      ],
                    ),
                  ),
                ),
              );
            }),
        ],
      ),
    );
  }

  Widget _fieldFact(String label, Object? raw) {
    final text = iuiDisplayValue(raw, emptyFallback: '—');
    if (text.contains('\n') || text.length > 48) {
      return Padding(
        padding: const EdgeInsets.symmetric(vertical: 5),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(label, style: Theme.of(context).textTheme.labelMedium),
            const SizedBox(height: 3),
            MozeSelectableText(text,
                style: Theme.of(context).textTheme.bodyMedium),
          ],
        ),
      );
    }
    return _factRow(label, text);
  }

  List<Widget> _accordion(List<Map<String, Object?>> sections) {
    if (sections.isEmpty) return [_fallbackText(_root)];
    return [
      for (final section in sections)
        ExpansionTile(
          tilePadding: EdgeInsets.zero,
          title: Text('${section['title'] ?? ''}'),
          children: [
            Padding(
              padding: const EdgeInsets.only(bottom: 10),
              child: _markdown(data: '${section['body'] ?? ''}'),
            ),
          ],
        ),
    ];
  }

  Widget _chart(Map<String, Object?> root) {
    return IuiChartView(
      root: root,
      sliderValues: _sliderScope(root),
      onSliderChanged: (id, value) => setState(() => _values[id] = value),
    );
  }

  Widget _enlargeButton(String title, Widget Function() buildChild) =>
      IconButton(
        tooltip: mozeT(context, 'Enlarge $title', '放大$title'),
        visualDensity: VisualDensity.compact,
        onPressed: () => showDialog<void>(
          context: context,
          builder: (dialogContext) => Dialog.fullscreen(
            child: SafeArea(
              child: Column(children: [
                Row(children: [
                  const SizedBox(width: 12),
                  Expanded(
                      child: Text(title,
                          style: Theme.of(dialogContext).textTheme.titleLarge)),
                  IconButton(
                    tooltip: mozeT(dialogContext, 'Close', '关闭'),
                    onPressed: () => Navigator.pop(dialogContext),
                    icon: const AppIcon(Icons.close),
                  ),
                ]),
                Expanded(
                  child: SingleChildScrollView(
                    child: Padding(
                      padding: const EdgeInsets.all(20),
                      child: buildChild(),
                    ),
                  ),
                ),
              ]),
            ),
          ),
        ),
        icon: const AppIcon(Icons.open_in_full, size: 18),
      );

  Widget _previewable(String title, Widget child) =>
      widget.pairedPhone ? child : Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Align(
            alignment: Alignment.centerRight,
            child: _enlargeButton(title, () => child),
          ),
          child,
        ],
      );

  Widget _table(Map<String, Object?> root) {
    final columns = (root['columns'] as List?)?.map((e) => '$e').toList() ??
        const <String>[];
    final rows = root['rows'] as List? ?? const [];
    if (columns.isEmpty) return _fallbackText(root);
    if (rows.isEmpty) {
      return Text(mozeT(context, 'No table rows', '暂无表格数据'));
    }

    const previewLimit = 5;
    final hasMore = rows.length > previewLimit;
    final visibleRows =
        (_tableExpanded || !hasMore) ? rows : rows.take(previewLimit).toList();

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        SingleChildScrollView(
          scrollDirection: Axis.horizontal,
          child: DataTable(
            horizontalMargin: 8,
            columnSpacing: 16,
            dataRowMinHeight: 40,
            dataRowMaxHeight: double.infinity,
            columns: [
              for (final name in columns)
                DataColumn(
                  label: ConstrainedBox(
                    constraints: const BoxConstraints(maxWidth: 200),
                    child: Text(
                      name,
                      softWrap: true,
                      style: Theme.of(context).textTheme.labelLarge?.copyWith(
                            fontWeight: FontWeight.w700,
                          ),
                    ),
                  ),
                ),
            ],
            rows: [
              for (final row in visibleRows)
                DataRow(cells: [
                  for (var i = 0; i < columns.length; i++)
                    DataCell(
                      ConstrainedBox(
                        constraints: const BoxConstraints(maxWidth: 220),
                        child: Padding(
                          padding: const EdgeInsets.symmetric(vertical: 6),
                          child: MozeSelectableText(
                            row is List && i < row.length
                                ? iuiDisplayValue(row[i], emptyFallback: '—')
                                : '—',
                          ),
                        ),
                      ),
                    ),
                ]),
            ],
          ),
        ),
        if (hasMore)
          Align(
            alignment: Alignment.centerLeft,
            child: TextButton(
              key: const ValueKey('iui-table-expand'),
              onPressed: () => setState(() => _tableExpanded = !_tableExpanded),
              child: Text(_tableExpanded
                  ? mozeT(context, 'Show compact preview', '收起为紧凑预览')
                  : mozeT(
                      context,
                      'Show all ${rows.length} rows',
                      '展开全部 ${rows.length} 行',
                    )),
            ),
          ),
      ],
    );
  }

  Widget _dashboard(Map<String, Object?> root) {
    final scheme = Theme.of(context).colorScheme;
    final metrics = _items(root['metrics']);
    final note = '${root['note'] ?? ''}'.trim();
    if (metrics.isEmpty && note.isEmpty) return _fallbackText(root);

    return LayoutBuilder(builder: (context, constraints) {
      final w = constraints.maxWidth.isFinite && constraints.maxWidth > 0
          ? constraints.maxWidth
          : 320.0;
      final scale = MediaQuery.textScalerOf(context).scale(14) / 14.0;
      final cols = (w < 250 || (w < 320 && scale > 1.35))
          ? 1
          : (w >= 520 ? 3 : 2);
      const spacing = 12.0;
      final tileW = (w - spacing * (cols - 1)) / cols;

      return Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        Wrap(spacing: spacing, runSpacing: 10, children: [
          for (final item in metrics)
            SizedBox(
              width: tileW,
              child: Padding(
                padding: const EdgeInsets.symmetric(vertical: 4),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text('${item['label'] ?? ''}',
                        style: Theme.of(context)
                            .textTheme
                            .labelMedium
                            ?.copyWith(color: scheme.onSurfaceVariant)),
                    const SizedBox(height: 2),
                    Text(
                      iuiDisplayValue(item['value'], emptyFallback: '—'),
                      style: Theme.of(context)
                          .textTheme
                          .titleLarge
                          ?.copyWith(fontWeight: FontWeight.w700),
                    ),
                    if (item['delta'] != null &&
                        '${item['delta']}'.trim().isNotEmpty)
                      Text(
                        '${item['delta']}',
                        style: Theme.of(context).textTheme.labelSmall?.copyWith(
                              color: item['tone'] == 'up'
                                  ? scheme.success
                                  : item['tone'] == 'down'
                                      ? scheme.error
                                      : scheme.onSurfaceVariant,
                              fontWeight: FontWeight.w600,
                            ),
                      ),
                  ],
                ),
              ),
            ),
        ]),
        if (note.isNotEmpty)
          Padding(
            padding: const EdgeInsets.only(top: 8),
            child: Text(note,
                style: Theme.of(context)
                    .textTheme
                    .bodySmall
                    ?.copyWith(color: scheme.onSurfaceVariant)),
          ),
      ]);
    });
  }

  Map<String, double> _sliderScope(Map<String, Object?> root) {
    final sliders = _items(root['sliders']);
    final scope = <String, double>{};
    for (var i = 0; i < sliders.length; i++) {
      final s = sliders[i];
      final id = '${s['id'] ?? 'v$i'}';
      final min = iuiAsFiniteDouble(s['min']) ?? 0;
      scope[id] = iuiAsFiniteDouble(_values[id]) ??
          iuiAsFiniteDouble(s['value']) ??
          min;
    }
    return scope;
  }

  Widget _function(Map<String, Object?> root) {
    final rawFormula =
        '${root['formula'] ?? root['expression'] ?? root['expr'] ?? ''}'.trim();
    final hasSliders = _items(root['sliders']).isNotEmpty ||
        _items(root['readouts']).isNotEmpty;
    return Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
      if (rawFormula.isNotEmpty)
        Padding(
          padding: const EdgeInsets.only(bottom: 8),
          child: Text(rawFormula,
              style: Theme.of(context)
                  .textTheme
                  .titleSmall
                  ?.copyWith(fontFamily: 'monospace')),
        ),
      if (hasSliders) _calculator(root),
      _previewable(
        mozeT(context, 'Function plot', '函数图像'),
        IuiFunctionPlot(root: root, params: _sliderScope(root)),
      ),
    ]);
  }

  Widget _formula(Map<String, Object?> root) {
    final kind = '${root['kind'] ?? ''}'.toLowerCase();
    var formula =
        '${root['formula'] ?? root['expression'] ?? root['text'] ?? ''}'.trim();
    if (formula.isEmpty && kind == 'math-explorer') {
      formula = r'z^n = r^n(\cos(n\theta) + i\sin(n\theta))';
    }
    if (formula.isNotEmpty &&
        !formula.startsWith(r'$$') &&
        !formula.startsWith(r'\[')) {
      formula = '\$\$\n$formula\n\$\$';
    }
    final steps = _items(root['steps']);
    final hasCalculator = _items(root['sliders']).isNotEmpty ||
        _items(root['readouts']).isNotEmpty;
    final isComplexPolar = root['plot'] is Map &&
        '${(root['plot'] as Map)['mode'] ?? ''}' == 'complex-polar';
    return Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
      if (formula.isNotEmpty) _markdown(data: formula),
      if (hasCalculator) _calculator(root),
      if (isComplexPolar)
        _complexPlot(root, Map<String, Object?>.from(root['plot'] as Map))
      else if (hasPlottableFunctionSpec(root))
        Padding(
          padding: const EdgeInsets.only(top: 8),
          child: _previewable(
            mozeT(context, 'Function plot', '函数图像'),
            IuiFunctionPlot(root: root, params: _sliderScope(root)),
          ),
        ),
      for (final step in steps)
        Padding(
          padding: const EdgeInsets.only(top: 6),
          child: _markdown(data: '${step['text'] ?? step['label'] ?? ''}'),
        ),
    ]);
  }

  Widget _complexPlot(Map<String, Object?> root, Map<String, Object?> plot) {
    final scheme = Theme.of(context).colorScheme;
    final sliders = _items(root['sliders']);
    double valueOf(String key, double fallback) {
      final item = sliders.firstWhere(
        (entry) => '${entry['id'] ?? ''}' == key,
        orElse: () => const {},
      );
      return iuiAsFiniteDouble(_values[key]) ??
          iuiAsFiniteDouble(item['value']) ??
          fallback;
    }

    final radius = valueOf('${plot['r'] ?? 'r'}', 1);
    final thetaName = '${plot['theta'] ?? 'theta'}';
    final thetaItem = sliders.firstWhere(
      (entry) => '${entry['id'] ?? ''}' == thetaName,
      orElse: () => const {},
    );
    var theta = valueOf(thetaName, 0);
    if ('${thetaItem['unit'] ?? ''}'.toLowerCase() == 'deg') {
      theta *= math.pi / 180;
    }
    final power = valueOf('${plot['n'] ?? 'n'}', 1);
    final endAngle = theta * power;
    final rawPowR = math.pow(radius.abs(), power).toDouble();
    final resultRadius = rawPowR.isFinite ? rawPowR.clamp(0.0, 1e6) : 1.0;
    final maxRadius = math.max(1.0, math.max(radius.abs(), resultRadius));
    final zx = radius * math.cos(theta);
    final zy = radius * math.sin(theta);
    final wx = resultRadius * math.cos(endAngle);
    final wy = resultRadius * math.sin(endAngle);

    String fmtComplex(double re, double im) =>
        '${iuiFormatNumber(re)} ${im < 0 ? '−' : '+'} ${iuiFormatNumber(im.abs())}i';

    return Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
      const SizedBox(height: 8),
      SizedBox(
        height: 180,
        width: double.infinity,
        child: CustomPaint(
          painter: _ComplexPlotPainter(
            start: Offset(zx, zy),
            end: Offset(wx, wy),
            maxRadius: maxRadius,
            startColor: scheme.onSurfaceVariant,
            endColor: scheme.primary,
            axisColor: scheme.outlineVariant,
          ),
        ),
      ),
      const SizedBox(height: 6),
      Wrap(spacing: 14, runSpacing: 4, children: [
        _plotLegend(
            context, 'z = ${fmtComplex(zx, zy)}', scheme.onSurfaceVariant),
        _plotLegend(
            context,
            '${mozeT(context, 'z^n', 'z 的 n 次方')} = ${fmtComplex(wx, wy)}',
            scheme.primary),
      ]),
    ]);
  }

  Widget _plotLegend(BuildContext context, String label, Color color) => Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          AppIcon(Icons.circle, size: 8, color: color),
          const SizedBox(width: 5),
          Text(label, style: Theme.of(context).textTheme.labelSmall),
        ],
      );

  Widget _code(Map<String, Object?> root) {
    final scheme = Theme.of(context).colorScheme;
    final lang = '${root['lang'] ?? ''}'.trim();
    final code = '${root['code'] ?? ''}';
    if (code.trim().isEmpty) return _fallbackText(root);

    final lines = code.split('\n');
    final longCode = lines.length > 14;
    final displayed = (!longCode || _codeExpanded)
        ? code
        : lines.take(14).join('\n');

    return Container(
      decoration: BoxDecoration(
        color: scheme.surfaceContainerHighest.withValues(alpha: 0.45),
        borderRadius: BorderRadius.circular(14),
      ),
      padding: const EdgeInsets.fromLTRB(12, 8, 12, 10),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(
            children: [
              Expanded(
                child: Text(
                  lang.isEmpty
                      ? '${lines.length} ${mozeT(context, 'lines', '行')}'
                      : '$lang · ${lines.length} ${mozeT(context, 'lines', '行')}',
                  style: Theme.of(context)
                      .textTheme
                      .labelSmall
                      ?.copyWith(color: scheme.onSurfaceVariant),
                ),
              ),
              TextButton(
                style: TextButton.styleFrom(
                  padding:
                      const EdgeInsets.symmetric(horizontal: 8, vertical: 2),
                  visualDensity: VisualDensity.compact,
                ),
                onPressed: () => setState(() => _codeWrap = !_codeWrap),
                child: Text(_codeWrap
                    ? mozeT(context, 'Scroll', '横向滚动')
                    : mozeT(context, 'Wrap', '自动换行')),
              ),
              IconButton(
                tooltip: mozeT(context, 'Copy code', '复制代码'),
                visualDensity: VisualDensity.compact,
                iconSize: 16,
                onPressed: () {
                  unawaited(Clipboard.setData(ClipboardData(text: code)));
                  ScaffoldMessenger.maybeOf(context)?.showSnackBar(SnackBar(
                    content: Text(mozeT(context, 'Copied code', '已复制代码')),
                    duration: const Duration(seconds: 2),
                  ));
                },
                icon: const AppIcon(Icons.copy, size: 16),
              ),
            ],
          ),
          const SizedBox(height: 4),
          if (_codeWrap)
            MozeSelectableText(
              displayed,
              style: Theme.of(context)
                  .textTheme
                  .bodySmall
                  ?.copyWith(fontFamily: 'monospace', height: 1.45),
            )
          else
            SingleChildScrollView(
              scrollDirection: Axis.horizontal,
              child: MozeSelectableText(
                displayed,
                style: Theme.of(context).textTheme.bodySmall?.copyWith(
                    fontFamily: 'monospace',
                    fontFamilyFallback: const [
                      'Roboto Mono',
                      'Menlo',
                      'GoogleSans',
                      'NotoSansSC',
                      'sans-serif'
                    ],
                    height: 1.45),
              ),
            ),
          if (longCode)
            Align(
              alignment: Alignment.centerLeft,
              child: TextButton(
                onPressed: () => setState(() => _codeExpanded = !_codeExpanded),
                child: Text(_codeExpanded
                    ? mozeT(context, 'Collapse code', '收起代码')
                    : mozeT(context, 'Show all ${lines.length} lines',
                        '展开全部 ${lines.length} 行')),
              ),
            ),
        ],
      ),
    );
  }

  Widget _diagram(Map<String, Object?> root) {
    final nodes = _items(root['nodes']);
    final scheme = Theme.of(context).colorScheme;
    final accent = IuiTokens.dataPalette(scheme).first;
    if (nodes.isEmpty) return _fallbackText(root);
    return Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
      for (var i = 0; i < nodes.length; i++)
        IntrinsicHeight(
          child: Row(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
            SizedBox(
              width: 24,
              child: Column(children: [
                Container(
                  width: 8,
                  height: 8,
                  margin: const EdgeInsets.only(top: 6),
                  decoration: BoxDecoration(
                    color: i == nodes.length - 1
                        ? accent
                        : scheme.onSurface.withValues(alpha: 0.72),
                    shape: BoxShape.circle,
                  ),
                ),
                if (i < nodes.length - 1)
                  Expanded(
                    child: Container(
                      width: 1.4,
                      margin: const EdgeInsets.symmetric(vertical: 4),
                      color: IuiTokens.hairline(scheme),
                    ),
                  ),
              ]),
            ),
            const SizedBox(width: 8),
            Expanded(
              child: Padding(
                padding: EdgeInsets.only(bottom: i == nodes.length - 1 ? 2 : 14),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      '${nodes[i]['label'] ?? nodes[i]['title'] ?? nodes[i]['name'] ?? ''}',
                      style: IuiTokens.subtitleStyle(context)
                          .copyWith(fontSize: 15),
                    ),
                    if ('${nodes[i]['detail'] ?? nodes[i]['description'] ?? ''}'
                        .trim()
                        .isNotEmpty)
                      Padding(
                        padding: const EdgeInsets.only(top: 2),
                        child: Text(
                          '${nodes[i]['detail'] ?? nodes[i]['description']}',
                          style: IuiTokens.metaStyle(context),
                        ),
                      ),
                  ],
                ),
              ),
            ),
          ]),
        ),
    ]);
  }

  bool get _canInlineHtml {
    if (widget.inlineHtmlPreview != null) return widget.inlineHtmlPreview!;
    if (!FlutterIuiCard.defaultInlineHtmlPreview) return false;
    final bindingName = WidgetsBinding.instance.runtimeType.toString();
    return defaultTargetPlatform == TargetPlatform.android &&
        !bindingName.contains('Test');
  }

  Widget _htmlNotice(Map<String, Object?> root) {
    if (widget.pairedPhone) {
      return Text(mozeT(context, 'Preview HTML on your phone.', '请在手机上预览 HTML。'));
    }
    final html = '${root['html'] ?? root['content'] ?? ''}'.trim();
    final summary =
        '${root['summary'] ?? root['caption'] ?? ''}'.trim().isNotEmpty
            ? '${root['summary'] ?? root['caption']}'.trim()
            : _plainHtml(html);
    if (html.isEmpty) {
      return Text(
          mozeT(context, 'This HTML card has no content.', '这个 HTML 卡片没有内容。'));
    }
    final scheme = Theme.of(context).colorScheme;
    final rawH = iuiAsFiniteDouble(root['height']);
    final frameHeight =
        rawH != null && rawH > 0 ? rawH.clamp(180.0, 420.0) : 260.0;
    return Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
      if (summary.isNotEmpty)
        Padding(
          padding: const EdgeInsets.only(top: 2),
          child: Text(
            summary,
            maxLines: 3,
            overflow: TextOverflow.ellipsis,
            style: Theme.of(context)
                .textTheme
                .bodySmall
                ?.copyWith(color: scheme.onSurfaceVariant),
          ),
        ),
      if (_canInlineHtml) ...[
        const SizedBox(height: 8),
        ClipRRect(
          borderRadius: const BorderRadius.all(Radius.circular(16)),
          child: Container(
            decoration: BoxDecoration(
              color: scheme.surfaceContainerLowest,
              border: Border.all(
                  color: scheme.outlineVariant.withValues(alpha: .55)),
              borderRadius: const BorderRadius.all(Radius.circular(16)),
            ),
            child: Column(
              children: [
                InkWell(
                  onTap: () => setState(
                      () => _inlineHtmlExpanded = !_inlineHtmlExpanded),
                  child: Padding(
                    padding: const EdgeInsets.fromLTRB(12, 6, 8, 6),
                    child: Row(children: [
                      AppIcon(Icons.web_asset, size: 15, color: scheme.primary),
                      const SizedBox(width: 6),
                      Expanded(
                        child: Text(
                          _inlineHtmlExpanded
                              ? mozeT(context, 'Interactive preview', '内嵌交互预览')
                              : mozeT(
                                  context,
                                  'Preview collapsed · Tap to expand',
                                  '预览已收起 · 点击展开'),
                          style: Theme.of(context).textTheme.labelMedium,
                        ),
                      ),
                      AppIcon(
                        _inlineHtmlExpanded
                            ? Icons.expand_less
                            : Icons.expand_more,
                        size: 18,
                        color: scheme.onSurfaceVariant,
                      ),
                    ]),
                  ),
                ),
                if (_inlineHtmlExpanded)
                  SizedBox(
                    height: frameHeight,
                    width: double.infinity,
                    child: defaultTargetPlatform == TargetPlatform.macOS
                        ? AppKitView(
                            viewType: 'moze/app-frame',
                            creationParams: {
                              'html': html,
                              'height': frameHeight.round(),
                            },
                            creationParamsCodec: const StandardMessageCodec(),
                          )
                        : defaultTargetPlatform == TargetPlatform.android
                            ? AndroidView(
                                viewType: 'moze/app-frame',
                                creationParams: {
                                  'html': html,
                                  'height': frameHeight.round(),
                                },
                                creationParamsCodec:
                                    const StandardMessageCodec(),
                              )
                            : Center(
                                child: Text(
                                  mozeT(context, 'Tap Open interactive view below.',
                                      '请点击下方“打开交互视图”。'),
                                  style: Theme.of(context).textTheme.bodySmall,
                                ),
                              ),
                  ),
              ],
            ),
          ),
        ),
      ],
      const SizedBox(height: 10),
      Wrap(spacing: 8, runSpacing: 6, children: [
        FilledButton.tonalIcon(
          key: const ValueKey('iui-html-open'),
          onPressed: () => unawaited(_openIuiHtml(root, split: false)),
          icon: const AppIcon(Icons.open_in_full, size: 16),
          label: Text(mozeT(context, 'Open interactive view', '打开交互视图')),
        ),
        OutlinedButton.icon(
          key: const ValueKey('iui-html-split'),
          onPressed: () => unawaited(_openIuiHtml(root, split: true)),
          icon: const AppIcon(Icons.vertical_split_outlined, size: 16),
          label: Text(mozeT(context, 'Open in split', '在分屏打开')),
        ),
        TextButton.icon(
          key: const ValueKey('iui-html-copy'),
          onPressed: () {
            unawaited(Clipboard.setData(ClipboardData(text: html)));
            ScaffoldMessenger.maybeOf(context)?.showSnackBar(SnackBar(
                content: Text(mozeT(context, 'HTML copied', '已复制 HTML')),
                duration: const Duration(seconds: 2)));
          },
          icon: const AppIcon(Icons.copy, size: 16),
          label: Text(mozeT(context, 'Copy HTML', '复制 HTML')),
        ),
      ]),
    ]);
  }

  Future<void> _openIuiHtml(Map<String, Object?> root,
      {required bool split}) async {
    final html = '${root['html'] ?? root['content'] ?? ''}'.trim();
    if (html.isEmpty) return;
    final title = '${root['title'] ?? ''}'.trim().isEmpty
        ? mozeT(context, 'Interactive HTML', '交互式 HTML')
        : '${root['title']}';
    if (widget.onOpenHtml != null) {
      await widget.onOpenHtml!(title, html, split);
      return;
    }
    try {
      final opened = await mozeFrontendChannel.invokeMethod<bool>('openIuiHtml', {
        'title': title,
        'html': html,
        'split': split,
      });
      if (!mounted) return;
      if (opened == false) {
        ScaffoldMessenger.maybeOf(context)?.showSnackBar(SnackBar(
            content: Text(mozeT(
                context,
                'Could not open the split view. Try the full preview.',
                '无法打开分屏预览，请改用交互视图。'))));
      }
    } on MissingPluginException {
      if (mounted) {
        ScaffoldMessenger.maybeOf(context)?.showSnackBar(SnackBar(
            content: Text(mozeT(context, 'This build cannot preview HTML yet.',
                '这个版本暂不支持预览 HTML。'))));
      }
    } on PlatformException catch (error) {
      if (mounted) {
        ScaffoldMessenger.maybeOf(context)?.showSnackBar(SnackBar(
            content: Text(error.message ??
                mozeT(context, 'Could not open this HTML card.',
                    '无法打开这个 HTML 卡片。'))));
      }
    }
  }

  bool _isWidgetTree(Map<String, Object?> root) => const {
        'Card',
        'Col',
        'Box',
        'Row',
        'Form',
        'ListView',
        'Text',
        'Title',
        'Caption',
        'Markdown',
        'Label',
        'Button',
        'Input',
      }.contains('${root['type'] ?? ''}');

  Widget _fallbackText(Map<String, Object?> root) {
    final captionShown = '${root['caption'] ?? root['subtitle'] ?? ''}'.trim();
    final text =
        '${root['fallback_text'] ?? root['note'] ?? root['text'] ?? root['body'] ?? root['summary'] ?? ''}'
            .trim();
    if (text.isNotEmpty && text != captionShown) return _markdown(data: text);
    if (captionShown.isNotEmpty) return const SizedBox.shrink();
    return Text(
      mozeT(context, 'No card content available.', '暂无可显示的卡片内容。'),
      style: Theme.of(context)
          .textTheme
          .bodySmall
          ?.copyWith(color: Theme.of(context).colorScheme.onSurfaceVariant),
    );
  }

  List<Widget> _gallery(Map<String, Object?> root) {
    final items = _items(root['items']);
    if (items.isEmpty) return [_fallbackText(root)];
    final scheme = Theme.of(context).colorScheme;
    return [
      for (var i = 0; i < items.length; i++) ...[
        if (i > 0)
          Divider(
              height: 12,
              color: scheme.outlineVariant.withValues(alpha: 0.25)),
        Padding(
          padding: const EdgeInsets.symmetric(vertical: 4),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Wrap(
                spacing: 8,
                runSpacing: 4,
                crossAxisAlignment: WrapCrossAlignment.center,
                children: [
                  Text('${items[i]['title'] ?? items[i]['label'] ?? ''}',
                      style: Theme.of(context).textTheme.bodyLarge),
                  if ('${items[i]['tag'] ?? ''}'.trim().isNotEmpty)
                    Text('${items[i]['tag']}',
                        style: Theme.of(context)
                            .textTheme
                            .labelSmall
                            ?.copyWith(color: scheme.primary)),
                ],
              ),
              if ('${items[i]['subtitle'] ?? ''}'.trim().isNotEmpty)
                Padding(
                  padding: const EdgeInsets.only(top: 2),
                  child: Text('${items[i]['subtitle']}',
                      style: Theme.of(context)
                          .textTheme
                          .bodySmall
                          ?.copyWith(color: scheme.onSurfaceVariant)),
                ),
            ],
          ),
        ),
      ],
    ];
  }

  Widget _map(Map<String, Object?> root) {
    final markers = _items(root['markers']);
    if (markers.isEmpty) return _fallbackText(root);
    final scheme = Theme.of(context).colorScheme;
    final points = <({double x, double y, int index})>[];
    for (var i = 0; i < markers.length; i++) {
      final x = iuiAsFiniteDouble(markers[i]['x']);
      final y = iuiAsFiniteDouble(markers[i]['y']);
      if (x != null && y != null) points.add((x: x, y: y, index: i));
    }
    Widget canvas = const SizedBox.shrink();
    if (points.isNotEmpty) {
      final minX = points.map((p) => p.x).reduce(math.min);
      final maxX = points.map((p) => p.x).reduce(math.max);
      final minY = points.map((p) => p.y).reduce(math.min);
      final maxY = points.map((p) => p.y).reduce(math.max);
      canvas = RepaintBoundary(
        child: AspectRatio(
          aspectRatio: 1.75,
          child: ClipRRect(
            borderRadius: BorderRadius.circular(IuiTokens.surfaceRadius),
            child: Container(
              color: IuiTokens.softSurface(scheme),
              child: CustomPaint(
                painter: _RouteMapPainter(
                  points: [
                    for (final pt in points)
                      (
                        x: pt.x,
                        y: pt.y,
                        index: pt.index,
                        label:
                            '${markers[pt.index]['label'] ?? markers[pt.index]['title'] ?? ''}',
                      ),
                  ],
                  minX: minX,
                  maxX: maxX,
                  minY: minY,
                  maxY: maxY,
                  accent: IuiTokens.dataPalette(scheme).first,
                  gridColor: IuiTokens.hairline(scheme),
                  surfaceColor: scheme.surface,
                  textColor: scheme.onSurface,
                  labelStyle: Theme.of(context).textTheme.labelSmall,
                ),
              ),
            ),
          ),
        ),
      );
    }
    return Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
      if (points.isNotEmpty) ...[
        canvas,
        const SizedBox(height: 10),
      ],
      for (var i = 0; i < markers.length; i++)
        Padding(
          padding: const EdgeInsets.symmetric(vertical: 3),
          child: Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
            Container(
              width: 20,
              height: 20,
              margin: const EdgeInsets.only(top: 1),
              decoration:
                  BoxDecoration(color: scheme.primary, shape: BoxShape.circle),
              alignment: Alignment.center,
              child: Text('${i + 1}',
                  style: TextStyle(
                      fontSize: 10,
                      color: scheme.onPrimary,
                      fontWeight: FontWeight.w700)),
            ),
            const SizedBox(width: 8),
            Expanded(
              child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text('${markers[i]['label'] ?? markers[i]['title'] ?? ''}',
                        style: Theme.of(context).textTheme.bodyMedium),
                    if ('${markers[i]['detail'] ?? markers[i]['subtitle'] ?? ''}'
                        .trim()
                        .isNotEmpty)
                      Text('${markers[i]['detail'] ?? markers[i]['subtitle']}',
                          style: Theme.of(context)
                              .textTheme
                              .bodySmall
                              ?.copyWith(color: scheme.onSurfaceVariant)),
                  ]),
            ),
          ]),
        ),
    ]);
  }

  List<Widget> _writing(Map<String, Object?> root) {
    final body = '${root['body'] ?? root['text'] ?? ''}';
    return [
      if (body.trim().isEmpty)
        _fallbackText(root)
      else
        _markdown(data: body),
      Align(
        alignment: Alignment.centerLeft,
        child: TextButton.icon(
          onPressed: () {
            unawaited(Clipboard.setData(ClipboardData(text: body)));
            ScaffoldMessenger.maybeOf(context)?.showSnackBar(SnackBar(
                content: Text(mozeT(context, 'Copied', '已复制')),
                duration: const Duration(seconds: 2)));
          },
          icon: const AppIcon(Icons.copy, size: 18),
          label: Text(mozeT(context, 'Copy text', '复制正文')),
        ),
      ),
    ];
  }

  Widget _unknownKind(Map<String, Object?> root) {
    final fallback =
        '${root['fallback_text'] ?? root['summary'] ?? root['text'] ?? ''}';
    if (fallback.trim().isNotEmpty) return _markdown(data: fallback);
    final children = _items(root['children']);
    if (children.isNotEmpty) {
      return Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [for (final child in children) _node(child)]);
    }
    final genericRows = _items(root['items']).isNotEmpty
        ? _items(root['items'])
        : _items(root['cards']).isNotEmpty
            ? _items(root['cards'])
            : _items(root['fields']).isNotEmpty
                ? _items(root['fields'])
                : _items(root['steps']);
    if (genericRows.isNotEmpty) {
      return _statusCard({
        'items': [
          for (final row in genericRows)
            {
              'label':
                  '${row['label'] ?? row['title'] ?? row['q'] ?? row['name'] ?? ''}',
              'value': '${row['value'] ?? row['a'] ?? row['status'] ?? ''}',
              'detail':
                  '${row['detail'] ?? row['subtitle'] ?? row['text'] ?? row['body'] ?? ''}',
              'state': '${row['state'] ?? row['tone'] ?? 'info'}',
            }
        ]
      });
    }
    final kind = '${root['kind'] ?? root['type'] ?? '?'}';
    final pretty = const JsonEncoder.withIndent('  ').convert(root);
    return ExpansionTile(
      dense: true,
      tilePadding: EdgeInsets.zero,
      childrenPadding: EdgeInsets.zero,
      leading: const AppIcon(Icons.widgets_outlined, size: 20),
      title: Text(mozeT(
          context, 'Card type not supported yet: $kind', '暂不支持的卡片类型：$kind')),
      subtitle: Text(mozeT(context, 'Show raw data', '查看原始数据'),
          style: Theme.of(context).textTheme.labelSmall),
      children: [
        Container(
          width: double.infinity,
          padding: const EdgeInsets.all(10),
          decoration: BoxDecoration(
              color: Theme.of(context).colorScheme.surfaceContainerHighest,
              borderRadius: BorderRadius.circular(12)),
          child: MozeSelectableText(pretty,
              style: Theme.of(context)
                  .textTheme
                  .bodySmall
                  ?.copyWith(fontFamily: 'monospace')),
        ),
        Align(
          alignment: Alignment.centerRight,
          child: Padding(
            padding: const EdgeInsets.all(6),
            child: TextButton.icon(
              key: const ValueKey('iui-unknown-retry-copy'),
              onPressed: () {
                unawaited(Clipboard.setData(ClipboardData(text: pretty)));
                ScaffoldMessenger.maybeOf(context)?.showSnackBar(SnackBar(
                    content:
                        Text(mozeT(context, 'Copied raw card', '已复制原始内容')),
                    duration: const Duration(seconds: 2)));
              },
              icon: const AppIcon(Icons.copy, size: 16),
              label: Text(mozeT(context, 'Retry copy', '重试复制')),
            ),
          ),
        ),
      ],
    );
  }

  Widget _node(Map<String, Object?> node, {String? settled}) {
    final type = '${node['type'] ?? ''}';
    final children = _items(node['children']);
    switch (type) {
      case 'Card':
      case 'Col':
      case 'Box':
      case 'Form':
        return Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          if ('${node['title'] ?? ''}'.isNotEmpty)
            Text('${node['title']}',
                style: Theme.of(context).textTheme.titleSmall),
          if ('${node['caption'] ?? ''}'.isNotEmpty) Text('${node['caption']}'),
          for (var i = 0; i < children.length; i++)
            _node(children[i], settled: settled),
          if (!widget.previewOnly &&
              type == 'Form' &&
              node['onSubmitAction'] != null &&
              settled == null)
            Padding(
              padding: const EdgeInsets.only(top: 6),
              child: FilledButton(
                onPressed: () => _press('${node['id'] ?? 'submit'}'),
                child: Text(mozeT(context, 'Submit', '提交')),
              ),
            ),
          if (!widget.previewOnly &&
              type == 'Card' &&
              settled == null &&
              node['confirm'] is Map)
            Padding(
              padding: const EdgeInsets.only(top: 6),
              child: FilledButton(
                onPressed: () => _press('confirm'),
                child: Text(
                    '${(node['confirm'] as Map)['label'] ?? 'Continue'}'),
              ),
            ),
          if (!widget.previewOnly &&
              type == 'Card' &&
              settled == null &&
              node['cancel'] is Map)
            TextButton(
              onPressed: () => _press('cancel'),
              child:
                  Text('${(node['cancel'] as Map)['label'] ?? 'Cancel'}'),
            ),
        ]);
      case 'Row':
        return Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
          for (final child in children)
            Expanded(child: _node(child, settled: settled))
        ]);
      case 'ListView':
        return Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          if ('${node['title'] ?? ''}'.isNotEmpty)
            Text('${node['title']}',
                style: Theme.of(context).textTheme.titleSmall),
          for (final item in children)
            ListTile(
              dense: true,
              contentPadding: EdgeInsets.zero,
              title: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  if ('${item['title'] ?? item['label'] ?? ''}'.isNotEmpty)
                    Text('${item['title'] ?? item['label']}'),
                  for (final child in _items(item['children']))
                    _node(child, settled: settled),
                ],
              ),
              subtitle: iuiString(item['subtitle']).isEmpty ? null : Text(iuiString(item['subtitle'])),
              onTap: (!widget.previewOnly &&
                      settled == null &&
                      item['id'] != null)
                  ? () {
                      final name = '${node['name'] ?? ''}';
                      if (name.isNotEmpty && item['value'] != null) {
                        _values[name] = item['value'];
                      }
                      unawaited(_press('${item['id']}'));
                    }
                  : null,
            ),
        ]);
      case 'Text':
      case 'Title':
      case 'Caption':
      case 'Markdown':
      case 'Label':
        return Padding(
          padding: const EdgeInsets.symmetric(vertical: 3),
          child: _markdown(
              data:
                  '${node['text'] ?? node['content'] ?? node['label'] ?? ''}'),
        );
      case 'Button':
        if (widget.previewOnly) {
          return Text('${node['label'] ?? node['title'] ?? ''}');
        }
        final action = node['onClickAction'];
        final isUrl = action is Map && action['type'] == 'open_url';
        return Padding(
          padding: const EdgeInsets.only(top: 4),
          child: FilledButton.tonal(
            onPressed: settled == null
                ? () {
                    if (!widget.pairedPhone &&
                        isUrl &&
                        action['payload'] is Map) {
                      final rawUrl = '${(action['payload'] as Map)['url'] ?? ''}';
                      final safe = normalizeExternalUrl(rawUrl);
                      if (safe != null) {
                        unawaited(mozeFrontendChannel.invokeMethod<void>(
                            'openExternalUrl', {'url': safe}));
                      }
                    } else {
                      unawaited(_press('${node['id'] ?? ''}'));
                    }
                  }
                : null,
            child: Text('${node['label'] ?? node['title'] ?? 'Continue'}'),
          ),
        );
      case 'Input':
      case 'Textarea':
      case 'Select':
        return _field(node, 0);
      case 'Checkbox':
        final id = '${node['name'] ?? node['id'] ?? 'check'}';
        return CheckboxListTile(
          contentPadding: EdgeInsets.zero,
          value: _values[id] as bool? ?? node['value'] == true,
          title: Text('${node['label'] ?? ''}'),
          onChanged: widget.previewOnly
              ? null
              : (value) => setState(() => _values[id] = value ?? false),
        );
      case 'RadioGroup':
        final id = '${node['name'] ?? node['id'] ?? 'radio'}';
        final options = node['options'] is List
            ? (node['options'] as List)
                .map((e) => e is Map ? '${e['label'] ?? e['value']}' : '$e')
                .toList()
            : <String>[];
        return Wrap(spacing: 6, runSpacing: 4, children: [
          for (final option in options)
            IuiChoice(
              label: Text(option),
              selected: _values[id] == option,
              onSelected: widget.previewOnly
                  ? null
                  : (selected) => setState(
                      () => _values[id] = selected ? option : _values[id]),
            ),
        ]);
      case 'DatePicker':
        final id = '${node['name'] ?? node['id'] ?? 'date'}';
        if (widget.pairedPhone || widget.previewOnly) {
          return _field({...node, 'type': 'text', 'id': id}, 0);
        }
        return ListTile(
          dense: true,
          contentPadding: EdgeInsets.zero,
          title: Text('${node['label'] ?? mozeT(context, 'Date', '日期')}'),
          subtitle: Text('${_values[id] ?? node['value'] ?? ''}'),
          trailing: const AppIcon(Icons.calendar_today_outlined),
          onTap: () async {
            final picked = await showDatePicker(
                context: context,
                firstDate: DateTime(1900),
                lastDate: DateTime(2200),
                initialDate: DateTime.tryParse('${node['value'] ?? ''}') ??
                    DateTime.now());
            if (picked != null && mounted) {
              setState(
                  () => _values[id] = picked.toIso8601String().split('T').first);
            }
          },
        );
      case 'TimePicker':
        final id = '${node['name'] ?? node['id'] ?? 'time'}';
        if (widget.pairedPhone || widget.previewOnly) {
          return _field({...node, 'type': 'text', 'id': id}, 0);
        }
        return ListTile(
          dense: true,
          contentPadding: EdgeInsets.zero,
          title: Text('${node['label'] ?? mozeT(context, 'Time', '时间')}'),
          subtitle: Text('${_values[id] ?? node['value'] ?? ''}'),
          trailing: const AppIcon(Icons.schedule_outlined),
          onTap: () async {
            final picked = await showTimePicker(
                context: context,
                initialTime: const TimeOfDay(hour: 9, minute: 0));
            if (picked != null && mounted) {
              setState(() => _values[id] = picked.format(context));
            }
          },
        );
      case 'DayPicker':
        final id = '${node['name'] ?? node['id'] ?? 'day'}';
        final days = (node['days'] as List?)?.map((e) => '$e').toList() ??
            const ['Mon', 'Tue', 'Wed', 'Thu', 'Fri', 'Sat', 'Sun'];
        return Wrap(spacing: 4, runSpacing: 4, children: [
          for (final day in days)
            IuiChoice(
              toggle: true,
              label: Text(day),
              selected: (_values[id] as List? ?? const []).contains(day),
              onSelected: widget.previewOnly
                  ? null
                  : (selected) {
                      final next =
                          List<String>.from(_values[id] as List? ?? const []);
                      if (selected) {
                        next.add(day);
                      } else {
                        next.remove(day);
                      }
                      setState(() => _values[id] = next);
                    },
            ),
        ]);
      case 'Chart':
        return IuiChartView(root: normalizeIuiSpec(node));
      case 'Divider':
        return const Divider();
      case 'Spacer':
        return const SizedBox(height: 8);
      case 'Badge':
        return Chip(label: Text('${node['label'] ?? ''}'));
      case 'Progress':
        return LinearProgressIndicator(
          value: iuiAsFiniteDouble(node['value'])?.clamp(0.0, 1.0),
        );
      default:
        return Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          for (final child in children) _node(child, settled: settled)
        ]);
    }
  }
}

class _ComplexPlotPainter extends CustomPainter {
  const _ComplexPlotPainter({
    required this.start,
    required this.end,
    required this.maxRadius,
    required this.startColor,
    required this.endColor,
    required this.axisColor,
  });
  final Offset start;
  final Offset end;
  final double maxRadius;
  final Color startColor;
  final Color endColor;
  final Color axisColor;

  @override
  void paint(Canvas canvas, Size size) {
    final origin = Offset(size.width / 2, size.height / 2);
    final scale = (size.height * .38 / maxRadius).clamp(1.0, 120.0);
    final axis = Paint()
      ..color = axisColor
      ..strokeWidth = 1;
    canvas.drawLine(
        Offset(12, origin.dy), Offset(size.width - 12, origin.dy), axis);
    canvas.drawLine(
        Offset(origin.dx, 8), Offset(origin.dx, size.height - 8), axis);
    canvas.drawCircle(
        origin, size.height * .27, axis..style = PaintingStyle.stroke);
    _arrow(canvas, origin, start, scale, startColor);
    _arrow(canvas, origin, end, scale, endColor);
    final tickStyle = TextStyle(fontSize: 10.5, color: axisColor.withValues(alpha: 0.9));
    for (final entry in [
      ('1', Offset(origin.dx + size.height * .27 + 6, origin.dy + 4)),
      ('i', Offset(origin.dx + 6, origin.dy - size.height * .27 - 14)),
      ('−1', Offset(origin.dx - size.height * .27 - 18, origin.dy + 4)),
      ('−i', Offset(origin.dx + 6, origin.dy + size.height * .27 + 2)),
    ]) {
      final tp = TextPainter(
        text: TextSpan(text: entry.$1, style: tickStyle),
        textDirection: TextDirection.ltr,
      )..layout();
      tp.paint(canvas, entry.$2);
    }
    final aStart = math.atan2(-start.dy, start.dx);
    if (aStart.abs() > 0.05) {
      canvas.drawArc(
        Rect.fromCircle(center: origin, radius: 26),
        0,
        aStart,
        false,
        Paint()
          ..color = endColor.withValues(alpha: 0.45)
          ..style = PaintingStyle.stroke
          ..strokeWidth = 1.4,
      );
    }
  }

  void _arrow(
      Canvas canvas, Offset origin, Offset vector, double scale, Color color) {
    final point =
        Offset(origin.dx + vector.dx * scale, origin.dy - vector.dy * scale);
    final paint = Paint()
      ..color = color
      ..strokeWidth = 3
      ..strokeCap = StrokeCap.round;
    canvas.drawLine(origin, point, paint);
    canvas.drawCircle(point, 4, Paint()..color = color);
  }

  @override
  bool shouldRepaint(covariant _ComplexPlotPainter old) =>
      old.start != start ||
      old.end != end ||
      old.maxRadius != maxRadius ||
      old.startColor != startColor ||
      old.endColor != endColor ||
      old.axisColor != axisColor;
}

class _RouteMapPainter extends CustomPainter {
  const _RouteMapPainter({
    required this.points,
    required this.minX,
    required this.maxX,
    required this.minY,
    required this.maxY,
    required this.accent,
    required this.gridColor,
    required this.surfaceColor,
    required this.textColor,
    this.labelStyle,
  });

  final List<({double x, double y, int index, String label})> points;
  final double minX, maxX, minY, maxY;
  final Color accent, gridColor, surfaceColor, textColor;
  final TextStyle? labelStyle;

  @override
  void paint(Canvas canvas, Size size) {
    final gp = Paint()..color = gridColor.withValues(alpha: 0.55)..strokeWidth = 0.8;
    for (var i = 1; i < 6; i++) {
      final x = size.width * i / 6;
      canvas.drawLine(Offset(x, 0), Offset(x, size.height), gp);
    }
    for (var i = 1; i < 4; i++) {
      final y = size.height * i / 4;
      canvas.drawLine(Offset(0, y), Offset(size.width, y), gp);
    }
    // Subtle schematic river contour band.
    final river = Path()
      ..moveTo(0, size.height * 0.72)
      ..cubicTo(size.width * 0.35, size.height * 0.52, size.width * 0.65,
          size.height * 0.85, size.width, size.height * 0.62);
    canvas.drawPath(
      river,
      Paint()
        ..color = accent.withValues(alpha: 0.10)
        ..style = PaintingStyle.stroke
        ..strokeWidth = 18
        ..strokeCap = StrokeCap.round,
    );

    const padX = 44.0;
    const padY = 30.0;
    Offset toPx(double x, double y) => Offset(
          padX +
              ((x - minX) / (maxX == minX ? 1 : maxX - minX)) *
                  math.max(1.0, size.width - padX * 2),
          padY +
              ((y - minY) / (maxY == minY ? 1 : maxY - minY)) *
                  math.max(1.0, size.height - padY * 2),
        );

    final mapped = [for (final p in points) toPx(p.x, p.y)];
    if (mapped.length >= 2) {
      final route = Path()..moveTo(mapped.first.dx, mapped.first.dy);
      for (var i = 1; i < mapped.length; i++) {
        final prev = mapped[i - 1];
        final cur = mapped[i];
        final mid = Offset((prev.dx + cur.dx) / 2, (prev.dy + cur.dy) / 2 - 12);
        route.quadraticBezierTo(mid.dx, mid.dy, cur.dx, cur.dy);
      }
      canvas.drawPath(
        route,
        Paint()
          ..color = accent.withValues(alpha: 0.72)
          ..style = PaintingStyle.stroke
          ..strokeWidth = 2.4
          ..strokeCap = StrokeCap.round,
      );
    }
    for (var i = 0; i < points.length; i++) {
      final c = mapped[i];
      canvas.drawCircle(c, 11, Paint()..color = accent);
      canvas.drawCircle(
        c,
        11,
        Paint()
          ..color = surfaceColor
          ..style = PaintingStyle.stroke
          ..strokeWidth = 2,
      );
      final numTp = TextPainter(
        text: TextSpan(
          text: '${points[i].index + 1}',
          style: (labelStyle ?? const TextStyle()).copyWith(
            fontSize: 10.5,
            color: Colors.white,
            fontWeight: FontWeight.w700,
          ),
        ),
        textDirection: TextDirection.ltr,
      )..layout();
      numTp.paint(canvas, c - Offset(numTp.width / 2, numTp.height / 2));

      if (points[i].label.isNotEmpty) {
        final lblTp = TextPainter(
          text: TextSpan(
            text: points[i].label,
            style: (labelStyle ?? const TextStyle()).copyWith(
              fontSize: 11,
              color: textColor,
              fontWeight: FontWeight.w600,
            ),
          ),
          textDirection: TextDirection.ltr,
        )..layout(maxWidth: 96);
        final ly = c.dy > size.height * 0.65 ? c.dy - 26 : c.dy + 14;
        final lx = (c.dx - lblTp.width / 2).clamp(6.0, size.width - lblTp.width - 6);
        lblTp.paint(canvas, Offset(lx, ly));
      }
    }
  }

  @override
  bool shouldRepaint(covariant _RouteMapPainter old) =>
      old.points != points || old.labelStyle != labelStyle;
}

class IuiStreamingPlaceholder extends StatelessWidget {
  const IuiStreamingPlaceholder({super.key});

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 6),
      child: Padding(
        key: const ValueKey('iui-streaming-placeholder'),
        padding: const EdgeInsets.symmetric(vertical: 4),
        child: Row(children: [
          const SizedBox(
              width: 16,
              height: 16,
              child: CircularProgressIndicator(strokeWidth: 2)),
          const SizedBox(width: 10),
          Expanded(
            child: Text(
              mozeT(context, 'Generating an interactive card…', '正在生成交互卡片…'),
              style: Theme.of(context).textTheme.bodySmall,
            ),
          ),
        ]),
      ),
    );
  }
}

class IuiBrokenCard extends StatelessWidget {
  const IuiBrokenCard({required this.raw, super.key});

  final String raw;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return Card(
      elevation: 0,
      shadowColor: Colors.transparent,
      margin: const EdgeInsets.symmetric(vertical: 4),
      color: scheme.errorContainer.withValues(alpha: .25),
      child: ExpansionTile(
        dense: true,
        leading: AppIcon(Icons.broken_image_outlined, color: scheme.error),
        title: Text(
            mozeT(context, 'Could not read this interactive card', '交互卡片无法解析')),
        subtitle: Text(mozeT(context, 'Show raw content', '查看原始内容'),
            style: Theme.of(context).textTheme.labelSmall),
        children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(14, 0, 14, 8),
            child: MozeSelectableText(raw,
                style: Theme.of(context)
                    .textTheme
                    .bodySmall
                    ?.copyWith(fontFamily: 'monospace')),
          ),
          Align(
            alignment: Alignment.centerRight,
            child: Padding(
              padding: const EdgeInsets.only(right: 8, bottom: 8),
              child: TextButton.icon(
                onPressed: () {
                  unawaited(Clipboard.setData(ClipboardData(text: raw)));
                  ScaffoldMessenger.maybeOf(context)?.showSnackBar(SnackBar(
                      content:
                          Text(mozeT(context, 'Copied raw card', '已复制原始内容')),
                      duration: const Duration(seconds: 2)));
                },
                icon: const AppIcon(Icons.copy, size: 16),
                label: Text(mozeT(context, 'Retry copy', '重试复制')),
              ),
            ),
          ),
        ],
      ),
    );
  }
}

String _plainHtml(String html, [int limit = 220]) {
  final text = html
      .replaceAll(
          RegExp(r'<(script|style)[^>]*>.*?</\1>',
              caseSensitive: false, multiLine: true, dotAll: true),
          ' ')
      .replaceAll(RegExp(r'<[^>]+>'), ' ')
      .replaceAll('&nbsp;', ' ')
      .replaceAll('&lt;', '<')
      .replaceAll('&gt;', '>')
      .replaceAll('&amp;', '&')
      .replaceAll(RegExp(r'\s+'), ' ')
      .trim();
  if (text.length <= limit) return text;
  return '${text.substring(0, limit).trimRight()}…';
}

double _snapSliderValue(double raw, double min, double max, double? step) {
  final clamped = raw.clamp(min, max > min ? max : min).toDouble();
  if (step == null || step <= 0) return clamped;
  final snapped = min + ((clamped - min) / step).round() * step;
  return snapped.clamp(min, max).toDouble();
}
