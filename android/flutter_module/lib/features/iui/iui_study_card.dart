import 'package:material_ui/material_ui.dart';

import '../../app_icon.dart';
import '../../widgets/chat_markdown.dart' show StudyEquation;
import 'iui_spec.dart';
import 'iui_visual.dart';

typedef IuiStudyMarkdownBuilder = Widget Function(String data);

class IuiStudyStepsView extends StatefulWidget {
  const IuiStudyStepsView({
    required this.root,
    required this.previewOnly,
    required this.pairedPhone,
    required this.markdownBuilder,
    this.stateValues = const {},
    this.onStateChanged,
    super.key,
  });

  final Map<String, Object?> root;
  final bool previewOnly;
  final bool pairedPhone;
  final IuiStudyMarkdownBuilder markdownBuilder;
  final Map<String, Object?> stateValues;
  final void Function(String key, Object? value)? onStateChanged;

  @override
  State<IuiStudyStepsView> createState() => _IuiStudyStepsViewState();
}

class _IuiStudyStepsViewState extends State<IuiStudyStepsView> {
  String? _modeOverride;
  int _revealedSteps = 1;
  bool _showFinalAnswer = false;
  final Set<int> _revealedHints = <int>{};
  final Set<int> _openWhy = <int>{};
  final Set<int> _openAlt = <int>{};
  final Set<int> _openStepPitfall = <int>{};

  @override
  void initState() {
    super.initState();
    _syncFromExternalState();
  }

  @override
  void didUpdateWidget(IuiStudyStepsView oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (!_deepSpecEquals(oldWidget.root, widget.root)) {
      _revealedHints.clear();
      _openWhy.clear();
      _openAlt.clear();
      _openStepPitfall.clear();
      _modeOverride = null;
      _revealedSteps = 1;
      _showFinalAnswer = false;
    }
    _syncFromExternalState();
  }

  static bool _deepSpecEquals(Object? a, Object? b) {
    if (identical(a, b)) return true;
    if (a is Map && b is Map) {
      if (a.length != b.length) return false;
      for (final entry in a.entries) {
        if (!b.containsKey(entry.key) ||
            !_deepSpecEquals(entry.value, b[entry.key])) {
          return false;
        }
      }
      return true;
    }
    if (a is List && b is List) {
      if (a.length != b.length) return false;
      for (var i = 0; i < a.length; i++) {
        if (!_deepSpecEquals(a[i], b[i])) return false;
      }
      return true;
    }
    return a == b;
  }

  void _syncFromExternalState() {
    final savedMode = widget.stateValues['study_mode'];
    if (savedMode is String &&
        (savedMode == 'explain' ||
            savedMode == 'practice' ||
            savedMode == 'hint')) {
      _modeOverride = savedMode;
    }
    final sCount = widget.stateValues['study_steps'];
    if (sCount is num && sCount.toInt() >= 1) {
      _revealedSteps = sCount.toInt();
    }
    final sAns = widget.stateValues['study_answer'];
    if (sAns is bool) {
      _showFinalAnswer = sAns;
    }
  }

  String _effectiveMode() {
    final r = widget.root;
    final rawMode = iuiString(r['mode']).toLowerCase();
    final specPractice = rawMode == 'practice' ||
        rawMode == 'quiz' ||
        rawMode == 'interactive' ||
        r['practice'] == true;
    final specHintOnly = rawMode == 'hint' ||
        rawMode == 'hint-only' ||
        rawMode == 'no-answer' ||
        rawMode == 'socratic' ||
        r['hintsOnly'] == true ||
        r['hideAnswer'] == true ||
        r['spoilerFree'] == true;

    if (_modeOverride != null) return _modeOverride!;

    final savedMode = widget.stateValues['study_mode'];
    if (savedMode is String &&
        (savedMode == 'explain' ||
            savedMode == 'practice' ||
            savedMode == 'hint')) {
      return savedMode;
    }

    // Legacy saved progress without study_mode stays in practice mode without resetting.
    final hasLegacySaved = widget.stateValues['study_steps'] is num ||
        widget.stateValues['study_answer'] is bool;
    if (hasLegacySaved) return 'practice';

    if (specHintOnly) return 'hint';
    if (specPractice) return 'practice';
    return 'explain';
  }

  bool _useZh(BuildContext context) {
    final r = widget.root;
    final explicit = iuiString(r['lang'] ?? r['language']).toLowerCase();
    if (explicit.startsWith('en')) return false;
    if (explicit.startsWith('zh')) return true;

    final buf = StringBuffer()
      ..write(iuiString(r['title']))
      ..write(iuiString(r['problem'] ?? r['question']))
      ..write(iuiString(r['approach'] ?? r['strategy']))
      ..write(iuiString(r['answer'] ?? r['conclusion']));
    for (final s in iuiMapList(r['steps'], stringKey: 'title').take(2)) {
      buf
        ..write(iuiString(s['title']))
        ..write(iuiString(s['content'] ?? s['explain']));
    }
    final sample = buf.toString();
    if (RegExp(r'[\u4e00-\u9fff]').hasMatch(sample)) return true;
    if (RegExp(r'[A-Za-z]').hasMatch(sample)) return false;
    return Localizations.localeOf(context)
        .languageCode
        .toLowerCase()
        .startsWith('zh');
  }

  String _tr(BuildContext context, String en, String zh) =>
      _useZh(context) ? zh : en;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final r = widget.root;
    final zh = _useZh(context);

    final problem = _firstNonEmpty([r['problem'], r['question'], r['prompt']]);
    final given = _formatStructuredText(r['given'] ?? r['known']);
    final goal = _formatStructuredText(r['goal'] ?? r['target'] ?? r['find']);
    final approach = _firstNonEmpty([
      r['approach'],
      r['whyMethod'],
      r['strategy'],
      r['method'],
      r['idea'],
    ]);
    final generalHint = iuiString(r['hint']);
    final steps = iuiMapList(r['steps'], stringKey: 'title');
    final answer = _firstNonEmpty([r['answer'], r['conclusion']]);
    final check = _firstNonEmpty([r['check'], r['verify'], r['verification']]);
    final units = _firstNonEmpty([r['units'], r['unit']]);
    final pitfall = _firstNonEmpty(
        [r['pitfall'], r['pitfalls'], r['mistake'], r['mistakes']]);
    final topFigure = _extractFigureMap(r);

    if (problem.isEmpty &&
        given.isEmpty &&
        goal.isEmpty &&
        approach.isEmpty &&
        steps.isEmpty &&
        answer.isEmpty &&
        topFigure == null) {
      final fallback = _firstNonEmpty(
          [r['fallback_text'], r['note'], r['text'], r['summary']]);
      if (fallback.isNotEmpty) return widget.markdownBuilder(fallback);
      return Text(
        _tr(context, 'No study walkthrough details available.',
            '暂无可展示的解题讲解内容。'),
        style: Theme.of(context)
            .textTheme
            .bodySmall
            ?.copyWith(color: scheme.onSurfaceVariant),
      );
    }

    final mode = _effectiveMode();
    final isExplain = mode == 'explain';
    final isPractice = mode == 'practice';
    final isHint = mode == 'hint';

    final canPractice = steps.isNotEmpty || answer.isNotEmpty;
    final clampedRevealed =
        steps.isEmpty ? 0 : _revealedSteps.clamp(1, steps.length);
    final showAnswerNow =
        isExplain || ((isPractice || isHint) && _showFinalAnswer);

    var figureOrdinal = 0;
    String nextFigureLabel() {
      figureOrdinal++;
      return zh ? '图 $figureOrdinal' : 'Fig. $figureOrdinal';
    }

    final topFigureLabel = topFigure != null ? nextFigureLabel() : null;

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        if (problem.isNotEmpty) ...[
          widget.markdownBuilder(problem),
          const SizedBox(height: 10),
        ],
        if (given.isNotEmpty || goal.isNotEmpty) ...[
          _buildGivenGoalBlock(context, given: given, goal: goal),
          const SizedBox(height: 10),
        ],
        if (approach.isNotEmpty && (!isHint || generalHint.isEmpty)) ...[
          widget.markdownBuilder(approach),
          const SizedBox(height: 10),
        ] else if (generalHint.isNotEmpty) ...[
          _buildIdeaBlock(context, generalHint, isExplain: isExplain),
          const SizedBox(height: 10),
        ],
        if (topFigure != null && !isHint) ...[
          IuiStudyVisual(
            spec: topFigure,
            figureLabel: topFigureLabel,
            previewOnly: widget.previewOnly,
            pairedPhone: widget.pairedPhone,
            preferZh: zh,
          ),
          const SizedBox(height: 12),
        ],
        if (isHint) ...[
          _buildHintModeBody(context, steps, answer),
        ] else if (steps.isNotEmpty) ...[
          const SizedBox(height: 8),
          for (var i = 0;
              i < (isExplain ? steps.length : clampedRevealed);
              i++) ...[
            if (i > 0) const SizedBox(height: 20),
            _buildStepBlock(
              context,
              steps[i],
              index: i,
              zh: zh,
              practiceMode: isPractice,
              figureLabel: _extractFigureMap(steps[i]) != null
                  ? nextFigureLabel()
                  : null,
            ),
          ],
          if (isPractice) ...[
            const SizedBox(height: 12),
            _buildPracticeControls(
                context, steps.length, clampedRevealed, answer),
          ],
        ] else if (isPractice && answer.isNotEmpty) ...[
          Align(
            alignment: Alignment.centerLeft,
            child: TextButton(
              key: const ValueKey('iui-study-answer-toggle'),
              onPressed: () {
                final next = !_showFinalAnswer;
                setState(() => _showFinalAnswer = next);
                widget.onStateChanged?.call('study_answer', next);
              },
              child: Text(_showFinalAnswer
                  ? _tr(context, 'Hide answer', '收起答案')
                  : _tr(context, 'Reveal answer', '查看最终答案')),
            ),
          ),
        ],
        if (showAnswerNow && answer.isNotEmpty) ...[
          const SizedBox(height: 12),
          _buildConclusionBlock(answer),
        ],
        if (showAnswerNow &&
            (check.isNotEmpty || units.isNotEmpty || pitfall.isNotEmpty)) ...[
          const SizedBox(height: 10),
          _buildClosingNotes(
            context,
            check: check,
            units: units,
            pitfall: pitfall,
          ),
        ],
        if (canPractice) ...[
          const SizedBox(height: 6),
          _modeAction(context, mode),
        ],
      ],
    );
  }

  Widget _modeAction(BuildContext context, String mode) {
    final scheme = Theme.of(context).colorScheme;
    final actionText = switch (mode) {
      'practice' => _tr(context, 'Full explanation', '切回完整讲解'),
      'hint' => _tr(context, 'Show full solution', '查看完整讲解'),
      _ => _tr(context, 'Try myself', '自己试'),
    };

    return Align(
      alignment: AlignmentDirectional.centerStart,
      child: TextButton(
        key: const ValueKey('iui-study-mode-toggle'),
        style: TextButton.styleFrom(
          foregroundColor: scheme.onSurfaceVariant,
          padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 2),
          minimumSize: const Size(44, 40),
          visualDensity: VisualDensity.compact,
        ),
        onPressed: () {
          if (mode == 'explain') {
            final hasPrior = widget.stateValues['study_steps'] is num;
            final targetStep = hasPrior
                ? (widget.stateValues['study_steps'] as num).toInt()
                : 1;
            final targetAns =
                widget.stateValues['study_answer'] as bool? ?? false;
            setState(() {
              _modeOverride = 'practice';
              _revealedSteps = targetStep;
              _showFinalAnswer = targetAns;
            });
            widget.onStateChanged?.call('study_mode', 'practice');
            if (!hasPrior) {
              widget.onStateChanged?.call('study_steps', 1);
              widget.onStateChanged?.call('study_answer', false);
            }
          } else {
            setState(() => _modeOverride = 'explain');
            widget.onStateChanged?.call('study_mode', 'explain');
          }
          // Changing the mode may remove an entire screen of text.
          // Bring the first line of this lesson back into view only for
          // an explicit mode switch, never on a streamed update.
          WidgetsBinding.instance.addPostFrameCallback((_) {
            if (mounted && Scrollable.maybeOf(context) != null) {
              Scrollable.ensureVisible(context, alignment: 0.15);
            }
          });
        },
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            AppIcon(
                mode == 'explain'
                    ? Icons.edit_outlined
                    : Icons.menu_book_outlined,
                size: 16),
            const SizedBox(width: 6),
            Flexible(child: Text(actionText)),
          ],
        ),
      ),
    );
  }

  Widget _buildGivenGoalBlock(
    BuildContext context, {
    required String given,
    required String goal,
  }) {
    final zh = _useZh(context);
    final hasGivenLabel =
        RegExp(r'^(?:已知|Given)\s*[:：]', caseSensitive: false).hasMatch(given);
    final hasGoalLabel =
        RegExp(r'^(?:目标|Goal)\s*[:：]', caseSensitive: false).hasMatch(goal);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        if (given.isNotEmpty)
          widget.markdownBuilder(
            hasGivenLabel ? given : (zh ? '已知：$given' : 'Given: $given'),
          ),
        if (goal.isNotEmpty) ...[
          if (given.isNotEmpty) const SizedBox(height: 4),
          widget.markdownBuilder(
            hasGoalLabel || zh ? goal : 'Goal: $goal',
          ),
        ],
      ],
    );
  }

  Widget _buildIdeaBlock(BuildContext context, String hint,
      {required bool isExplain}) {
    final zh = _useZh(context);
    final hasPrefix = RegExp(
      r'^(?:思路|思路提示|Idea|Hint)\s*[:：]',
      caseSensitive: false,
    ).hasMatch(hint);
    final prefix =
        isExplain ? (zh ? '思路：' : 'Idea: ') : (zh ? '思路提示：' : 'Hint: ');
    return widget.markdownBuilder(hasPrefix ? hint : '$prefix$hint');
  }

  Widget _buildHintModeBody(
    BuildContext context,
    List<Map<String, Object?>> steps,
    String answer,
  ) {
    final scheme = Theme.of(context).colorScheme;
    if (steps.isEmpty) {
      return Text(
        _tr(
          context,
          'Think through the conditions above first; tap "Show full solution" when ready.',
          '先结合上面的条件试着推一步，想好后再查看完整讲解。',
        ),
        style: Theme.of(context)
            .textTheme
            .bodySmall
            ?.copyWith(color: scheme.onSurfaceVariant),
      );
    }
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        for (var i = 0; i < steps.length; i++) ...[
          if (i > 0) const SizedBox(height: 14),
          () {
            final hint = _firstNonEmpty([
              steps[i]['hint'],
              steps[i]['why'],
              steps[i]['transition'],
            ]);
            final open = _revealedHints.contains(i);
            return Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Semantics(
                  header: true,
                  child: _buildStepHeadingRow(context, steps[i], i),
                ),
                if (hint.isNotEmpty) ...[
                  Align(
                    alignment: Alignment.centerLeft,
                    child: TextButton.icon(
                      key: ValueKey('iui-study-hint-$i'),
                      style: TextButton.styleFrom(
                        padding: const EdgeInsets.symmetric(
                            horizontal: 4, vertical: 2),
                        minimumSize: const Size(44, 40),
                        visualDensity: VisualDensity.compact,
                      ),
                      onPressed: () => setState(() {
                        if (!_revealedHints.remove(i)) _revealedHints.add(i);
                      }),
                      icon: const AppIcon(Icons.lightbulb_outline, size: 15),
                      label: Text(open
                          ? _tr(context, 'Hide hint', '收起提示')
                          : _tr(context, 'Hint', '提示')),
                    ),
                  ),
                  if (open) widget.markdownBuilder(hint),
                ],
              ],
            );
          }(),
        ],
        if (answer.isNotEmpty) ...[
          const SizedBox(height: 8),
          Align(
            alignment: Alignment.centerLeft,
            child: TextButton(
              key: const ValueKey('iui-study-answer-toggle'),
              onPressed: () {
                final next = !_showFinalAnswer;
                setState(() => _showFinalAnswer = next);
                widget.onStateChanged?.call('study_answer', next);
              },
              child: Text(_showFinalAnswer
                  ? _tr(context, 'Hide answer', '收起答案')
                  : _tr(context, 'Check final answer', '核对最终答案')),
            ),
          ),
        ],
      ],
    );
  }

  Widget _buildStepBlock(
    BuildContext context,
    Map<String, Object?> step, {
    required int index,
    required bool zh,
    required bool practiceMode,
    String? figureLabel,
  }) {
    final body = _firstNonEmpty([
      step['content'],
      step['explain'],
      step['explanation'],
      step['body'],
      step['detail'],
      step['text'],
      step['narrative'],
    ]);
    final hint = iuiString(step['hint']);
    final formulaList = _extractFormulas(step);
    final substitution = iuiString(step['substitution'] ?? step['calculation']);
    final result =
        iuiString(step['result'] ?? step['intermediate'] ?? step['output']);
    final why = _firstNonEmpty([step['why'], step['insight'], step['reason']]);
    final alt = _firstNonEmpty([
      step['alt'],
      step['alternative'],
      step['otherAngle'],
      step['anotherWay']
    ]);
    final stepPitfall =
        _firstNonEmpty([step['pitfall'], step['mistake'], step['caution']]);
    final transition =
        _firstNonEmpty([step['transition'], step['bridge'], step['next']]);
    final figure = _extractFigureMap(step);

    final hintOpen = _revealedHints.contains(index);
    final whyOpen = _openWhy.contains(index);
    final altOpen = _openAlt.contains(index);
    final pitfallOpen = _openStepPitfall.contains(index);

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Semantics(
            header: true, child: _buildStepHeadingRow(context, step, index)),
        if (practiceMode && hint.isNotEmpty) ...[
          Align(
            alignment: Alignment.centerLeft,
            child: TextButton.icon(
              key: ValueKey('iui-study-hint-$index'),
              style: TextButton.styleFrom(
                padding: const EdgeInsets.symmetric(horizontal: 4, vertical: 2),
                minimumSize: const Size(44, 40),
                visualDensity: VisualDensity.compact,
              ),
              onPressed: () => setState(() {
                if (!_revealedHints.remove(index)) _revealedHints.add(index);
              }),
              icon: const AppIcon(Icons.lightbulb_outline, size: 15),
              label: Text(hintOpen
                  ? _tr(context, 'Hide hint', '收起提示')
                  : _tr(context, 'Hint', '提示')),
            ),
          ),
          if (hintOpen)
            Padding(
              padding: const EdgeInsets.only(bottom: 6),
              child: widget.markdownBuilder(hint),
            ),
        ],
        // 1) Narrative explanation
        if (body.isNotEmpty) ...[
          const SizedBox(height: 6),
          widget.markdownBuilder(body),
        ] else if (!practiceMode && hint.isNotEmpty) ...[
          // Legacy explain-mode cards may only carry a short hint + formula
          const SizedBox(height: 6),
          widget.markdownBuilder(hint),
        ],
        // 2) Inline figure at the turning point
        if (figure != null) ...[
          const SizedBox(height: 10),
          IuiStudyVisual(
            spec: figure,
            figureLabel: figureLabel,
            captionOverride: iuiString(step['figureCaption']),
            previewOnly: widget.previewOnly,
            pairedPhone: widget.pairedPhone,
            preferZh: zh,
          ),
        ],
        // 3) Formulas and substitutions (horizontally scrollable when wide)
        for (final f in formulaList)
          if (_normalizeDisplayLatex(f) case final tex when tex.isNotEmpty) ...[
            const SizedBox(height: 8),
            StudyEquation(tex),
          ],
        if (_normalizeDisplayLatex(substitution) case final subTex
            when subTex.isNotEmpty) ...[
          const SizedBox(height: 6),
          StudyEquation(subTex),
        ],
        if (result.isNotEmpty &&
            (formulaList.isEmpty ||
                !formulaList.last.trim().endsWith('= $result'))) ...[
          const SizedBox(height: 6),
          widget.markdownBuilder(result),
        ],
        // 5) Optional in-place disclosures ("Why?" / "Another angle" / step pitfall)
        if (why.isNotEmpty || alt.isNotEmpty || stepPitfall.isNotEmpty) ...[
          const SizedBox(height: 6),
          Wrap(
            spacing: 8,
            runSpacing: 4,
            children: [
              if (why.isNotEmpty)
                _insightToggle(
                  context,
                  key: ValueKey('iui-study-why-$index'),
                  open: whyOpen,
                  label: whyOpen
                      ? _tr(context, 'Hide why', '收起“为什么”')
                      : _tr(context, 'Why?', '为什么'),
                  onTap: () => setState(() {
                    if (!_openWhy.remove(index)) _openWhy.add(index);
                  }),
                ),
              if (alt.isNotEmpty)
                _insightToggle(
                  context,
                  key: ValueKey('iui-study-alt-$index'),
                  open: altOpen,
                  label: altOpen
                      ? _tr(context, 'Hide alternative', '收起“换个角度”')
                      : _tr(context, 'Another angle', '换个角度'),
                  onTap: () => setState(() {
                    if (!_openAlt.remove(index)) _openAlt.add(index);
                  }),
                ),
              if (stepPitfall.isNotEmpty)
                _insightToggle(
                  context,
                  key: ValueKey('iui-study-pitfall-$index'),
                  open: pitfallOpen,
                  label: pitfallOpen
                      ? _tr(context, 'Hide pitfall', '收起易错提醒')
                      : _tr(context, 'Common pitfall', '易错提醒'),
                  onTap: () => setState(() {
                    if (!_openStepPitfall.remove(index)) {
                      _openStepPitfall.add(index);
                    }
                  }),
                ),
            ],
          ),
          if (whyOpen && why.isNotEmpty) _insightBody(why),
          if (altOpen && alt.isNotEmpty) _insightBody(alt),
          if (pitfallOpen && stepPitfall.isNotEmpty) _insightBody(stepPitfall),
        ],
        // 6) Narrative transition to next step
        if (transition.isNotEmpty)
          Padding(
            padding: const EdgeInsets.only(top: 8),
            child: widget.markdownBuilder(transition),
          ),
      ],
    );
  }

  Widget _insightToggle(
    BuildContext context, {
    required Key key,
    required bool open,
    required String label,
    required VoidCallback onTap,
  }) {
    final scheme = Theme.of(context).colorScheme;
    return TextButton(
      key: key,
      style: TextButton.styleFrom(
        padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 2),
        minimumSize: const Size(0, 32),
        visualDensity: VisualDensity.compact,
        foregroundColor: open ? scheme.primary : scheme.onSurfaceVariant,
      ),
      onPressed: onTap,
      child: Text(label),
    );
  }

  // The disclosure itself names the aside. Keep the explanation in the
  // reading column without another heading or an embedded notification.
  Widget _insightBody(String body) => Padding(
        padding: const EdgeInsets.only(top: 4, bottom: 6),
        child: widget.markdownBuilder(body),
      );

  Widget _buildPracticeControls(
      BuildContext context, int total, int revealed, String answer) {
    return Wrap(
      spacing: 8,
      runSpacing: 6,
      children: [
        if (revealed < total)
          FilledButton.tonal(
            key: const ValueKey('iui-study-next'),
            onPressed: () {
              final next = revealed + 1;
              setState(() => _revealedSteps = next);
              widget.onStateChanged?.call('study_steps', next);
            },
            child: Text(
              _tr(
                context,
                'Next step ($revealed/$total)',
                '下一步 ($revealed/$total)',
              ),
            ),
          ),
        if (revealed < total)
          TextButton(
            onPressed: () {
              setState(() => _revealedSteps = total);
              widget.onStateChanged?.call('study_steps', total);
            },
            child: Text(_tr(context, 'Show all steps', '展开全部步骤')),
          )
        else if (total > 1)
          TextButton(
            onPressed: () {
              setState(() => _revealedSteps = 1);
              widget.onStateChanged?.call('study_steps', 1);
            },
            child: Text(_tr(context, 'Collapse to step 1', '收回到第 1 步')),
          ),
        if (answer.isNotEmpty)
          TextButton(
            key: const ValueKey('iui-study-answer-toggle'),
            onPressed: () {
              final next = !_showFinalAnswer;
              setState(() => _showFinalAnswer = next);
              widget.onStateChanged?.call('study_answer', next);
            },
            child: Text(_showFinalAnswer
                ? _tr(context, 'Hide answer', '收起答案')
                : _tr(context, 'Reveal answer', '查看最终答案')),
          ),
      ],
    );
  }

  // Pass the answer through intact. Prefixing generated Markdown with
  // emphasis markers can leave a literal ** before an already bold result.
  Widget _buildConclusionBlock(String answer) => Semantics(
        key: const ValueKey('iui-study-conclusion'),
        container: true,
        child: widget.markdownBuilder(answer),
      );

  Widget _buildClosingNotes(
    BuildContext context, {
    required String check,
    required String units,
    required String pitfall,
  }) {
    final zh = _useZh(context);
    final parts = <String>[
      if (check.isNotEmpty) check,
      if (units.isNotEmpty)
        units.startsWith(
                RegExp(r'^(?:\*\*)?(?:单位|条件|Units?)', caseSensitive: false))
            ? units
            : (zh ? '单位：$units' : 'Units: $units'),
      if (pitfall.isNotEmpty) pitfall,
    ];
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        for (var i = 0; i < parts.length; i++) ...[
          if (i > 0) const SizedBox(height: 6),
          widget.markdownBuilder(parts[i]),
        ],
      ],
    );
  }

  Widget _buildStepHeadingRow(
      BuildContext context, Map<String, Object?> step, int index) {
    final scheme = Theme.of(context).colorScheme;
    final raw = _firstNonEmpty([step['title'], step['label'], step['heading']]);
    final titleText = raw.isNotEmpty
        ? raw
        : (_useZh(context) ? '第 ${index + 1} 步' : 'Step ${index + 1}');
    final alreadyNumbered = RegExp(
      r'^(?:\d+[\.\)、\s:·]|第\s*[0-9一二三四五六七八九十]+\s*步|step\s*\d+)',
      caseSensitive: false,
    ).hasMatch(raw);
    final titleStyle = Theme.of(context)
        .textTheme
        .titleMedium
        ?.copyWith(fontSize: 18, height: 1.35, fontWeight: FontWeight.w600);
    if (raw.isEmpty || alreadyNumbered) {
      return Text(titleText, style: titleStyle);
    }
    return Row(
      crossAxisAlignment: CrossAxisAlignment.baseline,
      textBaseline: TextBaseline.alphabetic,
      children: [
        Text(
          '${index + 1}. ',
          style: titleStyle?.copyWith(color: scheme.onSurfaceVariant),
        ),
        Expanded(
          child: Text(titleText, style: titleStyle),
        ),
      ],
    );
  }

  Map<String, Object?>? _extractFigureMap(Map<String, Object?> source) {
    final raw = source['figure'] ??
        source['visual'] ??
        source['plot'] ??
        source['diagram'];
    if (raw is Map) {
      return Map<String, Object?>.from(raw);
    }
    return null;
  }

  List<String> _extractFormulas(Map<String, Object?> step) {
    final out = <String>[];
    final single = iuiString(step['formula'] ??
        step['equation'] ??
        step['math'] ??
        step['derivation']);
    if (single.isNotEmpty) out.add(single);
    final multi = step['formulas'] ?? step['equations'];
    if (multi is List) {
      for (final f in multi) {
        final s = iuiString(f);
        if (s.isNotEmpty) out.add(s);
      }
    }
    return out;
  }

  String _normalizeDisplayLatex(String raw) {
    var s = raw.trim();
    if (s.startsWith(r'$$') && s.endsWith(r'$$') && s.length >= 4) {
      s = s.substring(2, s.length - 2).trim();
    } else if (s.startsWith(r'\[') && s.endsWith(r'\]') && s.length >= 4) {
      s = s.substring(2, s.length - 2).trim();
    } else if (s.startsWith(r'$') &&
        s.endsWith(r'$') &&
        !s.startsWith(r'$$') &&
        s.length >= 2) {
      s = s.substring(1, s.length - 1).trim();
    }
    return s;
  }

  String _formatStructuredText(Object? raw) {
    if (raw == null) return '';
    if (raw is String) return raw.trim();
    if (raw is List) {
      final parts = <String>[];
      for (final item in raw) {
        if (item is Map) {
          final lbl =
              iuiString(item['label'] ?? item['name'] ?? item['symbol']);
          final val = iuiString(item['value'] ?? item['text']);
          if (lbl.isNotEmpty && val.isNotEmpty) {
            parts.add('$lbl = $val');
          } else if (lbl.isNotEmpty) {
            parts.add(lbl);
          } else if (val.isNotEmpty) {
            parts.add(val);
          }
        } else {
          final s = iuiString(item);
          if (s.isNotEmpty) parts.add(s);
        }
      }
      return parts.join(_useZh(context) ? '，' : ', ');
    }
    if (raw is Map) {
      return [
        for (final entry in raw.entries)
          if (iuiString(entry.value).isNotEmpty)
            '${entry.key}: ${iuiString(entry.value)}',
      ].join(_useZh(context) ? '，' : ', ');
    }
    return iuiString(raw);
  }

  String _firstNonEmpty(List<Object?> candidates) {
    for (final c in candidates) {
      final s = iuiString(c);
      if (s.isNotEmpty) return s;
    }
    return '';
  }
}
