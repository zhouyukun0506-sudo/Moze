import 'dart:async';

import 'dart:math' as math;

import 'package:fl_clash/ui/shape.dart';
import 'package:fl_clash/ui/surface.dart';
import 'package:fl_clash/ui/typography.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_markdown_plus/flutter_markdown_plus.dart';
import 'package:flutter_math_fork/flutter_math.dart' as fm;
import 'package:markdown/markdown.dart' as md;
import 'package:material_ui/material_ui.dart';

import '../app/moze_error_boundary.dart';
import '../app_icon.dart';
import '../core/moze_bridge.dart';
import '../design_system/moze_style.dart';
import 'moze_diff_mermaid_widgets.dart';
import 'moze_image_lightbox.dart';
import 'moze_primitives.dart';
import 'moze_product_motion.dart';
import '../core/moze_diagnostics_log.dart';


/// Normalizes a web link tapped in chat or cards into an `http://` or
/// `https://` URL, trimming surrounding whitespace and trailing punctuation.
String _bareUrlText(String raw) {
  var cleaned = raw.trim();
  while (cleaned.isNotEmpty &&
      '.,;:!?)]}，。！？；：、）】》」』"\''.contains(cleaned[cleaned.length - 1])) {
    final last = cleaned[cleaned.length - 1];
    if (last == ')') {
      final opens = '('.allMatches(cleaned).length;
      final closes = ')'.allMatches(cleaned).length;
      if (closes <= opens) break;
    }
    cleaned = cleaned.substring(0, cleaned.length - 1);
  }
  return cleaned;
}

String? normalizeExternalUrl(String raw) => _webUrl(_bareUrlText(raw));

String? _webUrl(String cleaned) {
  if (cleaned.isEmpty || cleaned.contains(RegExp(r'\s'))) return null;
  if (cleaned.toLowerCase().startsWith('www.')) {
    cleaned = 'https://$cleaned';
  }
  final uri = Uri.tryParse(cleaned);
  if (uri == null || !uri.hasScheme) return null;
  final scheme = uri.scheme.toLowerCase();
  if ((scheme != 'http' && scheme != 'https') || uri.host.isEmpty) {
    return null;
  }
  return uri.toString();
}

Widget _buildChatDocumentBody(
  BuildContext context, {
  required String data,
  required bool compact,
  required bool allowExternalResources,
}) {
  final scheme = Theme.of(context).colorScheme;
  final text = Theme.of(context).textTheme;
  final scaler = MediaQuery.textScalerOf(context);
  final fontFamily = text.bodyLarge?.fontFamily ?? 'GoogleSans';
  final fontFallback =
      text.bodyLarge?.fontFamilyFallback ?? const ['NotoSansSC'];
  final isMac = Theme.of(context).platform == TargetPlatform.macOS;
  final paragraph = AppTextStyle.callout.of(context).copyWith(
        fontSize: isMac ? 15.5 : 16.5,
        fontFamily: fontFamily,
        fontFamilyFallback: fontFallback,
        height: compact ? 1.52 : (isMac ? 1.58 : 1.62),
        letterSpacing: compact ? null : 0.1,
        color: scheme.onSurface,
      );
  // Leaf fast path for markup-free paragraphs: keeps a plain Text widget while
  // the outer ChatMarkdown -> SelectionArea -> _StreamingBlocks tree stays
  // identical across streaming, handoff, and settled states.
  if (!ChatMarkdown._markup.hasMatch(data)) {
    final hl = _CarryHighlightScope.of(context);
    if (hl != null) {
      final wrapped = hl.highlightInPlainText(data, paragraph, null);
      if (wrapped != null) return wrapped;
    }
    return Text(data, style: paragraph);
  }
  final listMarker = paragraph.copyWith(
    fontWeight: FontWeight.w500,
    fontFeatures: MozeStyle.figures,
  );
  final listIndent = math.max(28.0, scaler.scale(28.0));
  return _ChatDocument(
  data: data,
  fitContent: compact,
  selectable: false,
  extensionSet: ChatMarkdown._extensions,
  builders: {
    'pre': _ChatCodeBlockBuilder(),
    'table': _ChatTableBuilder(),
    'math-inline': _MathElementBuilder(display: false),
    'math-block': _MathElementBuilder(display: true),
  },
  styleSheet: MarkdownStyleSheet(
    p: paragraph,
    blockSpacing: compact ? 6 : 12,
    pPadding: EdgeInsets.zero,
    strong: const TextStyle(fontWeight: FontWeight.w700),
    a: paragraph.copyWith(
      color: Theme.of(context)
              .textButtonTheme
              .style
              ?.foregroundColor
              ?.resolve(const <WidgetState>{}) ??
          scheme.primary,
      decoration: TextDecoration.underline,
      decorationColor: scheme.primary.withValues(alpha: 0.55),
    ),
    h1: AppTextStyle.title2
        .of(context, emphasized: true)
        .copyWith(fontSize: isMac ? 21 : 22, fontWeight: FontWeight.w600, color: scheme.onSurface),
    h2: AppTextStyle.title3
        .of(context, emphasized: true)
        .copyWith(fontSize: isMac ? 20 : 21, fontWeight: FontWeight.w600, color: scheme.onSurface),
    h3: AppTextStyle.headline
        .of(context, emphasized: true)
        .copyWith(fontSize: isMac ? 19 : 20, fontWeight: FontWeight.w600, color: scheme.onSurface),
    h1Padding: const EdgeInsets.only(top: 18, bottom: 6),
    h2Padding: const EdgeInsets.only(top: 16, bottom: 6),
    h3Padding: const EdgeInsets.only(top: 14, bottom: 5),
    listBullet: listMarker,
    listBulletPadding: const EdgeInsets.only(right: 6),
    listIndent: listIndent,
    horizontalRuleDecoration: BoxDecoration(
      border: Border(
        top: BorderSide(
          color: scheme.outlineVariant.withValues(alpha: 0.28),
          width: 1,
        ),
      ),
    ),
    tableHead: AppTextStyle.subheadline.of(context, emphasized: true),
    tableBody: text.bodyMedium?.copyWith(color: scheme.onSurface),
    tableBorder: TableBorder.all(
        color: scheme.outlineVariant.withValues(alpha: 0.45)),
    tableColumnWidth: const IntrinsicColumnWidth(),
    code: text.bodyMedium?.copyWith(
        fontFamily: 'monospace',
        fontFamilyFallback: text.bodyMedium?.fontFamilyFallback,
        backgroundColor: SurfaceLevel.inset.colorOf(scheme)),
    codeblockDecoration: const BoxDecoration(),
    codeblockPadding: EdgeInsets.zero,
    blockquote: paragraph.copyWith(color: scheme.onSurfaceVariant),
    blockquotePadding:
        const EdgeInsets.symmetric(horizontal: 14, vertical: 8),
    blockquoteDecoration: BoxDecoration(
      color: context.raisedSurfaceLevel
          .colorOf(scheme)
          .withValues(alpha: 0.65),
      borderRadius: AppRadius.sm,
      border: Border(
        left: BorderSide(
          color: scheme.primary.withValues(alpha: 0.35),
          width: 2.5,
        ),
      ),
    ),
  ),
  imageBuilder: allowExternalResources
      ? (uri, title, alt) {
          final safeUrl = normalizeExternalUrl(uri.toString());
          if (safeUrl == null) {
            return Text(alt?.trim().isNotEmpty == true
                ? alt!
                : mozeT(context, 'Image blocked', '已拦截非安全图片链接'));
          }
          return MouseRegion(
            cursor: SystemMouseCursors.click,
            child: GestureDetector(
              onTap: () {
                final carry = context
                    .findAncestorWidgetOfExactType<ChatMarkdown>()
                    ?.onCarryAsk;
                unawaited(Navigator.of(context).push<void>(
                  MozePageRoute<void>(
                    fullscreenDialog: true,
                    builder: (_) => MozeImageCropLightbox(
                      imageUrl: safeUrl,
                      alt: alt,
                      onAskRegion: carry == null
                          ? null
                          : (_, snippet) => carry(snippet),
                    ),
                  ),
                ));
              },
              child: ClipRRect(
                borderRadius: AppRadius.sm,
                child: Image.network(
                  safeUrl,
                  fit: BoxFit.contain,
                  errorBuilder: (_, __, ___) => Text(
                    alt?.trim().isNotEmpty == true
                        ? alt!
                        : mozeT(context, 'Image unavailable', '图片无法加载'),
                  ),
                ),
              ),
            ),
          );
        }
      : (_, __, alt) => Text(alt?.trim().isNotEmpty == true
          ? alt!
          : mozeT(context, 'Image on phone', '图片在手机上')),
  onTapLink: (label, href, title) {
    if (!allowExternalResources) return;
    final normalized = href == null ? null : _webUrl(href.trim());
    if (normalized == null) return;
    unawaited(() async {
      try {
        await mozeFrontendChannel
            .invokeMethod<void>('openExternalUrl', {'url': normalized});
      } on PlatformException catch (error) {
        if (!context.mounted) return;
        ScaffoldMessenger.maybeOf(context)?.showSnackBar(SnackBar(
          content: Text(error.message ?? normalized),
        ));
      } catch (_) {
        if (!context.mounted) return;
        ScaffoldMessenger.maybeOf(context)?.showSnackBar(SnackBar(
          content: Text(normalized),
        ));
      }
    }());
  },
  );
}

TextStyle _chatParagraphStyle(BuildContext context, bool compact) {
  final text = Theme.of(context).textTheme;
  final fontFamily = text.bodyLarge?.fontFamily ?? 'GoogleSans';
  final fontFallback =
      text.bodyLarge?.fontFamilyFallback ?? const ['NotoSansSC'];
  return AppTextStyle.callout.of(context).copyWith(
        fontFamily: fontFamily,
        fontFamilyFallback: fontFallback,
        height: compact ? 1.44 : 1.60,
        letterSpacing: compact ? null : 0.1,
        color: Theme.of(context).colorScheme.onSurface,
      );
}

class ChatMarkdown extends StatelessWidget {
  const ChatMarkdown({
    required this.data,
    this.selectable = true,
    this.compact = false,
    this.streaming = false,
    this.allowExternalResources = true,
    this.documentOnly = false,
    this.onCarryAsk,
    this.onScheduleAsk,
    this.highlightExcerpt,
    this.highlightStart,
    this.highlightTick = 0,
    super.key,
  });
  final String data;
  final bool selectable;
  final bool compact;
  final bool streaming;
  final bool documentOnly;

  /// 选中正文后浮动工具栏上的「带着问」入口：把精确选段交给外层草稿引用，原文不动。
  final void Function(
    String selectedText, {
    int? rangeStart,
    int? rangeEnd,
    String? sourceText,
  })? onCarryAsk;

  /// 选区菜单「安排」：把精确选段转成可修改的本地待办草案（不自动发信）。
  final void Function(
    String selectedText, {
    int? rangeStart,
    int? rangeEnd,
    String? sourceText,
  })? onScheduleAsk;

  /// 回跳原文时的精确选段高亮（同句多次出现时按 highlightStart 定位正确那次）。
  final String? highlightExcerpt;
  final int? highlightStart;
  final int highlightTick;

  /// Paired transcripts contain user-supplied markup. Keep its images, links
  /// and local paths inert even when embedded inside a native card.
  final bool allowExternalResources;

  static final _markup = RegExp(
    r'[\n\r`*_$\[\]<>|~\\&#]|https?://|www\.|^\s*([-+>]|\d+[.)])\s',
    caseSensitive: false,
  );
  static final _extensions = md.ExtensionSet(
    [...md.ExtensionSet.gitHubFlavored.blockSyntaxes, const _MathBlockSyntax()],
    [
      _BareUrlInlineSyntax(),
      ...md.ExtensionSet.gitHubFlavored.inlineSyntaxes,
      _MathInlineSyntax()
    ],
  );

  @override
  Widget build(BuildContext context) {
    Widget wrap(Widget content) {
      return _CarrySelectionArea(
        selectable: selectable,
        fullText: data,
        onCarryAsk: onCarryAsk,
        onScheduleAsk: onScheduleAsk,
        highlightExcerpt: highlightExcerpt,
        highlightStart: highlightStart,
        highlightTick: highlightTick,
        child: content,
      );
    }
    if (documentOnly) {
      return wrap(_buildChatDocumentBody(
        context,
        data: data,
        compact: compact,
        allowExternalResources: allowExternalResources,
      ));
    }
    if (compact || !allowExternalResources) {
      if (!_markup.hasMatch(data)) {
        return wrap(Text(data, style: _chatParagraphStyle(context, compact)));
      }
      return wrap(_buildChatDocumentBody(
        context,
        data: data,
        compact: compact,
        allowExternalResources: allowExternalResources,
      ));
    }
    // Non-compact chat bodies ALWAYS use the same incremental block renderer
    // (whether streaming, plain text or settled) so switching to a persisted
    // row or seeing the first markdown marker never swaps the widget tree.
    return wrap(_StreamingBlocks(
      data: data,
      fadeTail: streaming,
      allowExternalResources: allowExternalResources,
    ));
  }
}

/// Parse as one document even for long answers: links and tables may refer to
/// text outside the visible section. Batch only the *already built* blocks,
/// so repainting one code toolbar need not repaint the entire message.
class _ChatDocument extends MarkdownBody {
  const _ChatDocument({
    required super.data,
    required super.fitContent,
    required super.selectable,
    required super.extensionSet,
    required super.builders,
    required super.styleSheet,
    required super.onTapLink,
    required super.imageBuilder,
  });

  @override
  Widget build(BuildContext context, List<Widget>? children) {
    final hl = _CarryHighlightScope.of(context);
    final stabilized = children == null
        ? null
        : [
            for (final child in children)
              _highlightOrStabilize(child, hl)
          ];
    const batch = 12;
    if (fitContent || stabilized == null || stabilized.length < batch * 3) {
      return super.build(context, stabilized);
    }
    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        for (var i = 0; i < stabilized.length; i += batch)
          RepaintBoundary(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: stabilized.sublist(
                  i, (i + batch).clamp(0, stabilized.length)),
            ),
          ),
      ],
    );
  }
}

Widget _highlightOrStabilize(Widget child, _CarryHighlightWalker? hl) {
  final s = _stabilizeMathTextKeys(child);
  if (hl == null) return s;
  return hl.highlightWidgetTree(s) ?? s;
}

bool _hasWidgetSpan(InlineSpan span) {
  if (span is WidgetSpan) return true;
  if (span is TextSpan && span.children != null) {
    return span.children!.any(_hasWidgetSpan);
  }
  return false;
}

/// flutter_markdown_plus attaches UniqueKey() to merged Text.rich blocks,
/// which would otherwise remount inline math WidgetSpans on every streaming delta.
Widget _stabilizeMathTextKeys(Widget w) {
  if (w is Text && w.key is UniqueKey && w.textSpan != null) {
    if (_hasWidgetSpan(w.textSpan!)) {
      return Text.rich(
        w.textSpan!,
        style: w.style,
        strutStyle: w.strutStyle,
        textAlign: w.textAlign,
        textDirection: w.textDirection,
        locale: w.locale,
        softWrap: w.softWrap,
        overflow: w.overflow,
        textScaler: w.textScaler,
        maxLines: w.maxLines,
        semanticsLabel: w.semanticsLabel,
        textWidthBasis: w.textWidthBasis,
        textHeightBehavior: w.textHeightBehavior,
        selectionColor: w.selectionColor,
      );
    }
    return w;
  }
  if (w is Wrap) {
    return Wrap(
      key: w.key,
      direction: w.direction,
      alignment: w.alignment,
      spacing: w.spacing,
      runAlignment: w.runAlignment,
      runSpacing: w.runSpacing,
      crossAxisAlignment: w.crossAxisAlignment,
      textDirection: w.textDirection,
      verticalDirection: w.verticalDirection,
      clipBehavior: w.clipBehavior,
      children: [for (final c in w.children) _stabilizeMathTextKeys(c)],
    );
  }
  if (w is Padding && w.child != null) {
    return Padding(
      key: w.key,
      padding: w.padding,
      child: _stabilizeMathTextKeys(w.child!),
    );
  }
  if (w is Container && w.child != null) {
    return Container(
      key: w.key,
      alignment: w.alignment,
      padding: w.padding,
      color: w.decoration == null ? w.color : null,
      decoration: w.decoration,
      margin: w.margin,
      constraints: w.constraints,
      child: _stabilizeMathTextKeys(w.child!),
    );
  }
  if (w is Column) {
    return Column(
      key: w.key,
      mainAxisAlignment: w.mainAxisAlignment,
      mainAxisSize: w.mainAxisSize,
      crossAxisAlignment: w.crossAxisAlignment,
      textDirection: w.textDirection,
      verticalDirection: w.verticalDirection,
      textBaseline: w.textBaseline,
      children: [for (final c in w.children) _stabilizeMathTextKeys(c)],
    );
  }
  if (w is Row) {
    return Row(
      key: w.key,
      mainAxisAlignment: w.mainAxisAlignment,
      mainAxisSize: w.mainAxisSize,
      crossAxisAlignment: w.crossAxisAlignment,
      textDirection: w.textDirection,
      verticalDirection: w.verticalDirection,
      textBaseline: w.textBaseline,
      children: [for (final c in w.children) _stabilizeMathTextKeys(c)],
    );
  }
  if (w is Expanded) {
    return Expanded(
      key: w.key,
      flex: w.flex,
      child: _stabilizeMathTextKeys(w.child),
    );
  }
  return w;
}

/// Shared for both streaming and settled non-compact chat answers: completed
/// paragraphs freeze at blank lines (never inside code/math fences or link
/// reference definitions) into immutable, stably-keyed Markdown subtrees, and
/// only the active tail re-renders. No per-character widget or timer exists.
class _StreamingBlocks extends StatefulWidget {
  const _StreamingBlocks({
    required this.data,
    required this.fadeTail,
    this.allowExternalResources = true,
  });
  final String data;
  final bool fadeTail;
  final bool allowExternalResources;
  @override
  State<_StreamingBlocks> createState() => _StreamingBlocksState();
}

class _StreamingBlocksState extends State<_StreamingBlocks>
    with SingleTickerProviderStateMixin {
  final _complete = <String>[];
  final _completeOffsets = <int>[];
  final _completeWidgets = <Widget>[];
  ThemeData? _groupTheme;
  TextScaler? _groupScale;
  bool? _groupAllowExternal;
  int _start = 0;
  int _cursor = 0;
  String? _close;
  AnimationController? _tailFade;
  int _lastFadeStartMs = 0;
  static final _fence = RegExp(r'^\s{0,3}(`{3,}|~{3,}|\$\$|\\\[)');
  static final _reference = RegExp(r'^\s*\[[^\]]+\]:', multiLine: true);

  void _syncFadeAnimation() {
    final disabled = MediaQuery.disableAnimationsOf(context);
    if (widget.fadeTail && !disabled) {
      _tailFade ??= AnimationController(
        vsync: this,
        duration: MozeMotion.press,
        value: 1,
      );
    } else if (_tailFade != null && _tailFade!.value != 1) {
      _tailFade!.value = 1;
    }
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _syncFadeAnimation();
  }

  @override
  void didUpdateWidget(_StreamingBlocks oldWidget) {
    super.didUpdateWidget(oldWidget);
    _syncFadeAnimation();
    if (!widget.data.startsWith(oldWidget.data)) {
      _start = _cursor = 0;
      _complete.clear();
      _completeOffsets.clear();
      _completeWidgets.clear();
      _close = null;
      _tailFade?.value = 1;
      return;
    }
    if (widget.fadeTail &&
        _tailFade != null &&
        !MediaQuery.disableAnimationsOf(context) &&
        widget.data.length > oldWidget.data.length) {
      // Restart from 0.72 -> 1 over 80ms, coalesced during rapid bursts so
      // back-to-back frames never hold text dim or strobe.
      final controller = _tailFade!;
      final now = DateTime.now().millisecondsSinceEpoch;
      if (controller.isCompleted ||
          controller.value >= 0.85 ||
          now - _lastFadeStartMs >= MozeMotion.press.inMilliseconds * 2) {
        _lastFadeStartMs = now;
        controller.forward(from: 0);
      }
    }
  }

  @override
  void dispose() {
    _tailFade?.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final data = widget.data;
    if (_reference.hasMatch(data)) {
      return _buildChatDocumentBody(
        context,
        data: data,
        compact: false,
        allowExternalResources: widget.allowExternalResources,
      );
    }
    while (_cursor < data.length) {
      final end = data.indexOf('\n', _cursor);
      if (end < 0) break;
      final line = data.substring(_cursor, end).trimRight();
      _cursor = end + 1;
      final closing = _close;
      if (closing != null) {
        if (line.trimLeft().startsWith(closing) ||
            ((closing == r'$$' || closing == r'\]') &&
                line.endsWith(closing))) {
          _close = null;
        }
        continue;
      }
      final marker = _fence.firstMatch(line)?.group(1);
      if (marker != null) {
        final close = marker == r'\[' ? r'\]' : marker;
        if (line.indexOf(close, line.indexOf(marker) + marker.length) == -1) {
          _close = close;
        }
      } else if (line.isEmpty) {
        final group = data.substring(_start, end).trimRight();
        if (group.isNotEmpty) {
          _completeOffsets.add(_start);
          _complete.add(group);
        }
        _start = _cursor;
      }
    }
    // Reuse frozen group widget instances verbatim while the tail grows (or a
    // new group freezes, or theme/scaler changes). This keeps element subtrees
    // and parsed ASTs untouched for every completed paragraph.
    final theme = Theme.of(context);
    final scaler = MediaQuery.textScalerOf(context);
    if (_completeWidgets.length != _complete.length ||
        !identical(theme, _groupTheme) ||
        scaler != _groupScale ||
        widget.allowExternalResources != _groupAllowExternal) {
      _groupTheme = theme;
      _groupScale = scaler;
      _groupAllowExternal = widget.allowExternalResources;
      _completeWidgets
        ..clear()
        ..addAll([
          for (final group in _complete)
            _buildChatDocumentBody(
              context,
              data: group,
              compact: false,
              allowExternalResources: widget.allowExternalResources,
            ),
        ]);
    }
    final hasTail = _start < data.length;
    final tailText = hasTail ? data.substring(_start) : '';
    final fade = _tailFade;
    return Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
      for (var i = 0; i < _complete.length; i++) ...[
        KeyedSubtree(
          key: ValueKey('md-group-${_completeOffsets[i]}'),
          child: _completeWidgets[i],
        ),
        if (i < _complete.length - 1 || hasTail)
          const SizedBox(height: 12),
      ],
      if (hasTail)
        AnimatedBuilder(
          animation: fade ?? const AlwaysStoppedAnimation<double>(1),
          child: KeyedSubtree(
            key: const ValueKey('md-tail'),
            child: _buildChatDocumentBody(
              context,
              data: tailText,
              compact: false,
              allowExternalResources: widget.allowExternalResources,
            ),
          ),
          builder: (_, child) {
            final value = (fade != null && widget.fadeTail)
                ? 0.72 + 0.28 * Curves.easeOut.transform(fade.value)
                : 1.0;
            return Opacity(
              opacity: value,
              alwaysIncludeSemantics: true,
              child: child,
            );
          },
        ),
    ]);
  }
}

class _BareUrlInlineSyntax extends md.InlineSyntax {
  _BareUrlInlineSyntax()
      : super(
          r'''(?:https?://|www\.)[^\s<>"'`，。！？；：、（）【】《》「」『』]+''',
          caseSensitive: false,
        );

  @override
  bool onMatch(md.InlineParser parser, Match match) {
    final display = _bareUrlText(match.group(0)!);
    final normalized = _webUrl(display);
    if (normalized == null) {
      parser.addNode(md.Text(match.group(0)!));
      return true;
    }
    final anchor = md.Element.text('a', display);
    anchor.attributes['href'] = normalized;
    parser
      ..addNode(anchor)
      ..consume(display.length);
    return false;
  }
}

class _MathInlineSyntax extends md.InlineSyntax {
  _MathInlineSyntax()
      : super(r'(?<!\$)\$(?!\$)([^\n$]+?)\$(?!\$)|\\\(([^\n]+?)\\\)');

  @override
  bool onMatch(md.InlineParser parser, Match match) {
    final expression = (match.group(1) ?? match.group(2) ?? '').trim();
    if (expression.isEmpty ||
        RegExp(r'^\d+(?:[.,]\d+)?$').hasMatch(expression)) {
      parser.addNode(md.Text(match.group(0)!));
      return true;
    }
    parser.addNode(md.Element.text('math-inline', expression));
    return true;
  }
}

class _MathBlockSyntax extends md.BlockSyntax {
  const _MathBlockSyntax();

  @override
  RegExp get pattern => RegExp(r'^\s*(\$\$|\\\[)');

  @override
  md.Node parse(md.BlockParser parser) {
    final opening = pattern.firstMatch(parser.current.content)!.group(1)!;
    final closing = opening == r'$$' ? r'$$' : r'\]';
    final firstLine = parser.current.content.trim();
    var body = firstLine.substring(firstLine.indexOf(opening) + opening.length);
    final sameLineEnd = body.indexOf(closing);
    if (sameLineEnd >= 0) {
      body = body.substring(0, sameLineEnd).trim();
      parser.advance();
      return md.Element.text('math-block', body);
    }
    final lines = <String>[];
    if (body.isNotEmpty) lines.add(body);
    parser.advance();
    var closed = false;
    while (!parser.isDone) {
      final line = parser.current.content;
      final end = line.indexOf(closing);
      if (end >= 0) {
        if (line.substring(0, end).isNotEmpty) {
          lines.add(line.substring(0, end));
        }
        parser.advance();
        closed = true;
        break;
      }
      if (line.trim().isEmpty) break;
      lines.add(line);
      parser.advance();
    }
    final expression = lines.join('\n').trim();
    return md.Element.text(closed ? 'math-block' : 'p',
        closed ? expression : '$opening$expression');
  }
}

class _MathElementBuilder extends MarkdownElementBuilder {
  _MathElementBuilder({required this.display});
  final bool display;

  @override
  bool isBlockElement() => display;

  @override
  Widget visitElementAfterWithContext(BuildContext context, md.Element element,
      TextStyle? preferredStyle, TextStyle? parentStyle) {
    final math = _Formula(source: element.textContent, display: display);
    if (!display) {
      return Text.rich(
        WidgetSpan(
          alignment: PlaceholderAlignment.middle,
          child: FittedBox(
            fit: BoxFit.scaleDown,
            alignment: Alignment.centerLeft,
            child: math,
          ),
        ),
      );
    }
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 10),
      child: SingleChildScrollView(
        scrollDirection: Axis.horizontal,
        child: Center(child: math),
      ),
    );
  }
}

/// Wrap derivations at equalities, never inside a fraction, a subscript
/// or a delimiter pair. Keep a single long operand horizontally scrollable.
class StudyEquation extends StatelessWidget {
  const StudyEquation(this.source, {super.key});
  final String source;

  static List<String> _parts(String tex) {
    if (tex.contains(r'\begin') || tex.contains(r'\left') ||
        tex.contains(r'\\') || tex.contains('&') || tex.length > 1200) {
      return [tex];
    }
    final parts = <String>[];
    int depth = 0, start = 0;
    for (int i = 0; i < tex.length; i++) {
      final c = tex[i];
      if (c == r'\') {
        i++;
      } else if ('{[('.contains(c)) {
        depth++;
      } else if ('}])'.contains(c)) {
        if (--depth < 0) return [tex];
      } else if (c == '=' && depth == 0 && i > 0 &&
          !'<>!=:'.contains(tex[i - 1]) && i + 1 < tex.length) {
        if (parts.length >= 12 || tex[i + 1] == '=') return [tex];
        parts.add(tex.substring(start, i).trim());
        start = i;
      }
    }
    if (depth != 0 || parts.isEmpty) return [tex];
    return [...parts, tex.substring(start).trim()];
  }

  @override
  Widget build(BuildContext context) {
    final parts = _parts(source);
    final equation = Padding(
      padding: const EdgeInsets.symmetric(vertical: 6),
      child: Wrap(
        spacing: 5,
        runSpacing: 8,
        crossAxisAlignment: WrapCrossAlignment.center,
        children: [
          for (final part in parts)
            SingleChildScrollView(
              scrollDirection: Axis.horizontal,
              child: _Formula(source: part, display: true, copySource: source),
            ),
        ],
      ),
    );
    if (parts.length <= 1) return equation;
    return Semantics(
      label: '\$\$$source\$\$',
      container: true,
      child: ExcludeSemantics(child: equation),
    );
  }
}

/// Math.tex parses eagerly and the resulting tree can contain GlobalKeys.
/// Cache one occurrence per mounted element, never across rows or threads.
/// Appending prose to a streaming paragraph must not reparse its formulas.
class _Formula extends StatefulWidget {
  const _Formula({required this.source, required this.display, this.copySource});
  final String? copySource;
  final String source;
  final bool display;

  @override
  State<_Formula> createState() => _FormulaState();
}

class _FormulaState extends State<_Formula> {
  fm.Math? _rendered;

  @override
  void didUpdateWidget(_Formula oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.source != widget.source ||
        oldWidget.display != widget.display) {
      _rendered = null;
    }
  }

  @override
  Widget build(BuildContext context) {
    final base = Theme.of(context).textTheme.bodyLarge;
    final text = base?.color != null
        ? base
        : base?.copyWith(color: Theme.of(context).colorScheme.onSurface);
    if (_rendered?.textStyle != text) _rendered = null;
    final source = widget.source;
    final mathWidget = _rendered ??= fm.Math.tex(
      source,
      mathStyle: widget.display ? fm.MathStyle.display : fm.MathStyle.text,
      textStyle: text,
      onErrorFallback: (_) => Text(source, style: text),
    );
    final full = widget.copySource ?? source;
    final rawLatex = widget.display ? '\$\$$full\$\$' : '\$$full\$';
    return Semantics(
      label: rawLatex,
      child: GestureDetector(
        behavior: HitTestBehavior.opaque,
        onLongPress: () {
          unawaited(Clipboard.setData(ClipboardData(text: rawLatex)));
          ScaffoldMessenger.maybeOf(context)?.showSnackBar(
            SnackBar(
              duration: const Duration(seconds: 2),
              content: Text(mozeT(context, 'Formula copied', '已复制公式源码')),
            ),
          );
        },
        child: Tooltip(
          message: widget.display
              ? mozeT(context, 'Long press to copy LaTeX', '长按复制 LaTeX 公式')
              : rawLatex,
          triggerMode: TooltipTriggerMode.manual,
          excludeFromSemantics: true,
          child: mathWidget,
        ),
      ),
    );
  }
}

/// D06: Strips accidental leading line numbers (e.g. "12 | foo" or "12: foo")
/// only when all non-empty lines share consistent numeric line prefixes.
String mozeStripCodeLineNumbers(String code) {
  final lines = code.split('\n');
  final nonEmpty = lines.where((l) => l.trim().isNotEmpty).toList();
  if (nonEmpty.length < 2) return code;
  final prefixRe = RegExp(r'^\s*\d{1,5}(?:\s*[|:]|\t)\s?');
  if (!nonEmpty.every(prefixRe.hasMatch)) return code;
  return lines
      .map((l) => l.trim().isEmpty ? l : l.replaceFirst(prefixRe, ''))
      .join('\n');
}

class _ChatTableBuilder extends MarkdownElementBuilder {
  @override
  bool isBlockElement() => true;

  @override
  Widget visitElementAfterWithContext(BuildContext context, md.Element element,
      TextStyle? preferredStyle, TextStyle? parentStyle) {
    final rows = <List<String>>[];
    var headerCount = 0;
    for (final section in element.children ?? const <md.Node>[]) {
      if (section is! md.Element) continue;
      final isHead = section.tag == 'thead';
      for (final tr in section.children ?? const <md.Node>[]) {
        if (tr is! md.Element || tr.tag != 'tr') continue;
        final cells = <String>[];
        for (final cell in tr.children ?? const <md.Node>[]) {
          if (cell is md.Element) {
            cells.add(cell.textContent.trim());
          }
        }
        if (cells.isNotEmpty) {
          rows.add(cells);
          if (isHead) headerCount++;
        }
      }
    }
    if (rows.isEmpty) return const SizedBox.shrink();
    final colCount = rows.fold<int>(
        1, (prev, row) => row.length > prev ? row.length : prev);
    final scheme = Theme.of(context).colorScheme;
    final headStyle = AppTextStyle.subheadline.of(context, emphasized: true);
    final bodyStyle =
        Theme.of(context).textTheme.bodyMedium?.copyWith(color: scheme.onSurface);

    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 6),
      child: SingleChildScrollView(
        scrollDirection: Axis.horizontal,
        child: Table(
          defaultColumnWidth: const IntrinsicColumnWidth(),
          border: TableBorder.all(
            color: scheme.outlineVariant.withValues(alpha: 0.6),
          ),
          children: [
            for (var r = 0; r < rows.length; r++)
              TableRow(
                decoration: r < headerCount
                    ? BoxDecoration(
                        color: scheme.surfaceContainerHighest
                            .withValues(alpha: 0.4),
                      )
                    : null,
                children: [
                  for (var c = 0; c < colCount; c++)
                    InkWell(
                      onLongPress: () {
                        final rowText = '| ${rows[r].join(' | ')} |';
                        unawaited(
                            Clipboard.setData(ClipboardData(text: rowText)));
                        ScaffoldMessenger.maybeOf(context)?.showSnackBar(
                          SnackBar(
                            duration: const Duration(seconds: 2),
                            content: Text(
                              mozeT(context, 'Row copied', '已复制这一行'),
                            ),
                          ),
                        );
                      },
                      child: Padding(
                        padding: const EdgeInsets.symmetric(
                          horizontal: 10,
                          vertical: 7,
                        ),
                        child: Text(
                          c < rows[r].length ? rows[r][c] : '',
                          style: r < headerCount ? headStyle : bodyStyle,
                        ),
                      ),
                    ),
                ],
              ),
          ],
        ),
      ),
    );
  }
}

class _ChatCodeBlockBuilder extends MarkdownElementBuilder {
  @override
  bool isBlockElement() => true;

  @override
  Widget visitElementAfterWithContext(BuildContext context, md.Element element,
      TextStyle? preferredStyle, TextStyle? parentStyle) {
    final code = element.textContent.trimRight();
    final codeElement = element.children?.whereType<md.Element>().firstOrNull;
    final languageClass = codeElement?.attributes['class'] ?? '';
    final language =
        languageClass.startsWith('language-') ? languageClass.substring(9) : '';
    final normalizedLang = language.trim().toLowerCase();
    if (normalizedLang == 'diff' || normalizedLang == 'patch') {
      return MozeDiffCodePanel(code: code, language: normalizedLang);
    }
    if (normalizedLang == 'mermaid') {
      return MozeMermaidPanel(code: code);
    }
    return _CodePanel(language: language, code: code);
  }
}

class _CodePanel extends StatefulWidget {
  const _CodePanel({required this.language, required this.code});
  final String language;
  final String code;

  @override
  State<_CodePanel> createState() => _CodePanelState();
}

class _CodePanelState extends State<_CodePanel> {
  bool? _wrap;
  // A streaming paragraph can reparse an earlier fence with identical code.
  // Keep only this mounted occurrence; the LayoutBuilder still listens to
  // constraints, theme and inherited font changes independently.
  Widget? _panel;

  @override
  void didUpdateWidget(_CodePanel oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.code != oldWidget.code ||
        widget.language != oldWidget.language) {
      _panel = null;
    }
  }

  @override
  Widget build(BuildContext context) {
    return _panel ??= LayoutBuilder(builder: (context, bounds) {
      final code = widget.code;
      final language = widget.language;
      final scheme = Theme.of(context).colorScheme;
      final compact = bounds.maxWidth < 480;
      final wrap = _wrap ?? compact;
      final level = context.raisedSurfaceLevel;
      final scaledSize =
          MediaQuery.textScalerOf(context).scale(AppTextStyle.footnote.size);
      final narrowTools = bounds.maxWidth < 142 + scaledSize * 6;
      final codeText = Text(
        code,
        softWrap: wrap,
        style: (compact ? AppTextStyle.footnote : AppTextStyle.subheadline)
            .of(context)
            .copyWith(
              fontFamily: 'monospace',
              fontFamilyFallback:
                  Theme.of(context).textTheme.bodyMedium?.fontFamilyFallback,
              height: 1.5,
            ),
      );
      return Container(
        width: double.infinity,
        margin: const EdgeInsets.symmetric(vertical: 2),
        decoration: ShapeDecoration(
          color: level.colorOf(scheme),
          shape: AppShape.md,
        ),
        child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Container(
            decoration: ShapeDecoration(
              color: level.next.colorOf(scheme),
              shape: AppShape.top(AppCorner.md),
            ),
            padding: const EdgeInsets.fromLTRB(14, 0, 6, 0),
            child: Row(children: [
              Expanded(
                child: Text(
                  language.isEmpty ? mozeT(context, 'Code', '代码') : language,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: Theme.of(context).textTheme.labelMedium?.copyWith(
                        color: scheme.onSurfaceVariant,
                        fontWeight: FontWeight.w600,
                      ),
                ),
              ),
              if (bounds.maxWidth >= 136)
                IconButton(
                  tooltip: wrap
                      ? mozeT(context, 'Show full lines', '按原行显示')
                      : mozeT(context, 'Wrap code', '代码自动换行'),
                  onPressed: () => setState(() {
                    _wrap = !wrap;
                    _panel = null;
                  }),
                  color: wrap ? scheme.primary : scheme.onSurfaceVariant,
                  icon: const AppIcon(Icons.wrap_text, size: 18),
                ),
              _CopyCodeButton(code: code, iconOnly: narrowTools),
            ]),
          ),
          Padding(
            padding: const EdgeInsets.fromLTRB(14, 10, 14, 12),
            child: SelectionArea(
              child: wrap
                  ? codeText
                  : SingleChildScrollView(
                      scrollDirection: Axis.horizontal, child: codeText),
            ),
          ),
        ]),
      );
    });
  }
}

class _CopyCodeButton extends StatefulWidget {
  const _CopyCodeButton({required this.code, required this.iconOnly});
  final bool iconOnly;
  final String code;

  @override
  State<_CopyCodeButton> createState() => _CopyCodeButtonState();
}

class _CopyCodeButtonState extends State<_CopyCodeButton> {
  bool _copied = false;
  Timer? _timer;

  @override
  void dispose() {
    _timer?.cancel();
    super.dispose();
  }

  @override
  void didUpdateWidget(_CopyCodeButton oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.code != oldWidget.code) {
      _timer?.cancel();
      _copied = false;
    }
  }

  void _copy() {
    unawaited(Clipboard.setData(
        ClipboardData(text: mozeStripCodeLineNumbers(widget.code))));
    _timer?.cancel();
    setState(() => _copied = true);
    _timer = Timer(const Duration(milliseconds: 1600), () {
      if (mounted) setState(() => _copied = false);
    });
  }

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final label = _copied
        ? mozeT(context, 'Copied', '已复制')
        : mozeT(context, 'Copy', '复制');
    final icon = AppIcon(_copied ? Icons.check : Icons.copy_outlined, size: 16);
    if (widget.iconOnly) {
      return ElasticPress(
          child: IconButton(
        tooltip: label,
        onPressed: _copy,
        color: _copied ? scheme.primary : scheme.onSurfaceVariant,
        icon: icon,
      ));
    }
    return ElasticPress(
      child: TextButton.icon(
        style: TextButton.styleFrom(
          minimumSize: Size(
              48, Theme.of(context).platform == TargetPlatform.macOS ? 32 : 48),
          visualDensity: VisualDensity.standard,
          padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
          foregroundColor: _copied ? scheme.primary : scheme.onSurfaceVariant,
        ),
        onPressed: _copy,
        icon: icon,
        label: Text(
          label,
          style: AppTextStyle.footnote.of(context).copyWith(
                color: _copied ? scheme.primary : scheme.onSurfaceVariant,
              ),
        ),
      ),
    );
  }
}


/// 在 [full] 中查找 [excerpt] 的全部精确出现位置。
List<int> carryExcerptExactOccurrences(String full, String excerpt) {
  final out = <int>[];
  if (excerpt.isEmpty) return out;
  var from = 0;
  while (from <= full.length - excerpt.length) {
    final idx = full.indexOf(excerpt, from);
    if (idx < 0) break;
    out.add(idx);
    from = idx + 1;
  }
  return out;
}

String _carryNorm(String s) =>
    s.replaceAll(RegExp(r'[^\p{L}\p{N}]', unicode: true), '');

/// 把 [full] 过滤为字母数字汉字序列，同时返回每个字符对应的原字符串下标。
(String, List<int>) _carryNormWithMap(String full) {
  final buf = StringBuffer();
  final map = <int>[];
  final re = RegExp(r'[\p{L}\p{N}]', unicode: true);
  for (var i = 0; i < full.length; i++) {
    final ch = full[i];
    if (re.hasMatch(ch)) {
      buf.write(ch);
      map.add(i);
    }
  }
  return (buf.toString(), map);
}

/// 解析引用片段在完整原文中的精确起始偏移：
/// 优先从精确出现位置中挑出离渲染段落锚点估算位置最近的一次（解决同句两次）。
/// 跨段或含 Markdown 标记导致字面不完全相等时，用段落纯文本规范化锚点反查原文位置。
int? resolveCarryRangeStart(
  String full,
  String excerpt, {
  String? paragraphPlainText,
  int? offsetInParagraph,
}) {
  if (full.isEmpty || excerpt.trim().isEmpty) return null;
  final exact = carryExcerptExactOccurrences(full, excerpt);
  final (paraFullNorm, fullRawMap) = _carryNormWithMap(full);
  int? approxRaw;

  if (paragraphPlainText != null &&
      offsetInParagraph != null &&
      paragraphPlainText.isNotEmpty) {
    final paraNorm = _carryNorm(paragraphPlainText);
    if (paraNorm.isNotEmpty) {
      // 段落纯文本在全文规范化流中的起始位置（多次出现时，结合偏移在候选里挑合理的）
      final paraStarts = <int>[];
      var from = 0;
      while (from <= paraFullNorm.length - paraNorm.length) {
        final idx = paraFullNorm.indexOf(paraNorm, from);
        if (idx < 0) break;
        paraStarts.add(idx);
        from = idx + 1;
      }
      // 若整段未命中（跨段拼接差异），退化用段落前 24 个规范化字符定位
      var effectiveParaStarts = paraStarts;
      if (effectiveParaStarts.isEmpty) {
        final probe = paraNorm.substring(0, math.min(24, paraNorm.length));
        var pFrom = 0;
        while (pFrom <= paraFullNorm.length - probe.length) {
          final idx = paraFullNorm.indexOf(probe, pFrom);
          if (idx < 0) break;
          effectiveParaStarts.add(idx);
          pFrom = idx + 1;
        }
      }
      if (effectiveParaStarts.isNotEmpty) {
        final leadNormLen = _carryNorm(paragraphPlainText
                .substring(0, offsetInParagraph.clamp(0, paragraphPlainText.length)))
            .length;
        // 估算每个候选段落起点对应的选区起点，后面取候选 closest 的 exact
        if (exact.isNotEmpty) {
          int bestExact = exact.first;
          int bestDist = 1 << 30;
          for (final ps in effectiveParaStarts) {
            final estNorm = ps + leadNormLen;
            for (final e in exact) {
              final eNorm = _carryNorm(full.substring(0, e)).length;
              final dist = (eNorm - estNorm).abs();
              if (dist < bestDist) {
                bestDist = dist;
                bestExact = e;
              }
            }
          }
          return bestExact;
        }
        final estNorm = effectiveParaStarts.first + leadNormLen;
        if (estNorm >= 0 && estNorm < fullRawMap.length) {
          approxRaw = fullRawMap[estNorm];
        } else if (estNorm >= fullRawMap.length) {
          approxRaw = full.length;
        }
      }
    }
  }

  if (exact.isNotEmpty) return exact.first;
  return approxRaw;
}

/// 根据提示偏移，从 [full] 中挑离提示最近的 [excerpt] 出现位置。
int? resolveCarryStartWithHint(String full, String excerpt, int? hintStart) {
  final exact = carryExcerptExactOccurrences(full, excerpt);
  if (exact.isEmpty) return hintStart;
  if (hintStart == null) return exact.first;
  var best = exact.first;
  var bestDist = (best - hintStart).abs();
  for (final e in exact) {
    final d = (e - hintStart).abs();
    if (d < bestDist) {
      best = e;
      bestDist = d;
    }
  }
  return best;
}

class _CarrySelectionArea extends StatefulWidget {
  const _CarrySelectionArea({
    required this.selectable,
    required this.fullText,
    required this.onCarryAsk,
    this.onScheduleAsk,
    required this.highlightExcerpt,
    required this.highlightStart,
    required this.highlightTick,
    required this.child,
  });

  final bool selectable;
  final String fullText;
  final void Function(String selectedText,
      {int? rangeStart, int? rangeEnd, String? sourceText})? onCarryAsk;
  final void Function(String selectedText,
      {int? rangeStart, int? rangeEnd, String? sourceText})? onScheduleAsk;
  final String? highlightExcerpt;
  final int? highlightStart;
  final int highlightTick;
  final Widget child;

  @override
  State<_CarrySelectionArea> createState() => _CarrySelectionAreaState();
}

class _CarrySelectionAreaState extends State<_CarrySelectionArea> {
  // 存放在 State 字段中：widget rebuild（流式追加、滚动、父组件 setState）不会清空选区。
  String _selectedText = '';
  SelectableRegionState? _lastRegionState;
  _CarryHighlightWalker? _highlightWalker;
  int _lastHighlightTick = -1;
  String? _lastHighlightExcerpt;
  int? _lastHighlightStart;
  Timer? _highlightClearTimer;

  @override
  void dispose() {
    _highlightClearTimer?.cancel();
    super.dispose();
  }

  /// 用选区起点所在的 RenderParagraph 反推选区在 fullText 中的精确区间。
  ({int? start, int? end}) _estimateRange(SelectableRegionState regionState, String raw) {
    try {
      final points = regionState.selectionEndpoints;
      final obj = regionState.context.findRenderObject();
      if (points.isEmpty || obj is! RenderBox) return (start: null, end: null);
      final globals = [for (final p in points) obj.localToGlobal(p.point)]
        ..sort((a, b) {
          final c = a.dy.compareTo(b.dy);
          return c != 0 ? c : a.dx.compareTo(b.dx);
        });
      final gStart = globals.first;
      final paragraphs = <RenderParagraph>[];
      void visit(Element e) {
        final ro = e.renderObject;
        if (ro is RenderParagraph) {
          if (ro.attached) paragraphs.add(ro);
          return;
        }
        e.visitChildElements(visit);
      }
      regionState.context.visitChildElements(visit);

      RenderParagraph? best;
      TextPosition? bestPos;
      double bestScore = double.infinity;
      for (final p in paragraphs) {
        if (!p.attached) continue;
        final local = p.globalToLocal(gStart);
        final dxOk = local.dx >= -8 && local.dx <= p.size.width + 8;
        final dyOk = local.dy >= -6 && local.dy <= p.size.height + 6;
        if (!dxOk || !dyOk) continue;
        final dyDist = local.dy < 0
            ? -local.dy
            : (local.dy > p.size.height ? local.dy - p.size.height : 0.0);
        final score = dyDist * 10 + local.dx.abs();
        if (score < bestScore) {
          bestScore = score;
          best = p;
          bestPos = p.getPositionForOffset(local);
        }
      }
      if (best != null && bestPos != null) {
        final plain = best.text.toPlainText(includeSemanticsLabels: false);
        final start = resolveCarryRangeStart(
          widget.fullText,
          raw.trim(),
          paragraphPlainText: plain,
          offsetInParagraph: bestPos.offset,
        );
        if (start != null) {
          final end = math.min(widget.fullText.length, start + raw.length);
          return (start: start, end: end);
        }
      }
    } catch (e, st) {
          // 选区几何尚未完成布局时安全回退到首个精确匹配
          mozeLog.warn('chat_markdown', 'caught exception in chat_markdown.min', e, st);
        }
    return (start: null, end: null);
  }

  @override
  Widget build(BuildContext context) {
    final hl = widget.highlightExcerpt;
    _CarryHighlightWalker? walker;
    if (hl != null && hl.isNotEmpty) {
      final changed = _highlightWalker == null ||
          widget.highlightTick != _lastHighlightTick ||
          hl != _lastHighlightExcerpt ||
          widget.highlightStart != _lastHighlightStart;
      if (changed) {
        _highlightClearTimer?.cancel();
        final scheme = Theme.of(context).colorScheme;
        walker = _CarryHighlightWalker(
          fullText: widget.fullText,
          excerpt: hl,
          start: widget.highlightStart,
          color: scheme.primary.withValues(alpha: 0.28),
        );
        _highlightWalker = walker;
        _lastHighlightTick = widget.highlightTick;
        _lastHighlightExcerpt = hl;
        _lastHighlightStart = widget.highlightStart;
        final capturedWalker = walker;
        WidgetsBinding.instance.addPostFrameCallback((_) {
          if (!mounted) return;
          final ctx = capturedWalker.highlightKey.currentContext;
          if (ctx != null) {
            Scrollable.ensureVisible(ctx, alignment: 0.3,
                duration: const Duration(milliseconds: 200));
          }
        });
        _highlightClearTimer = Timer(const Duration(milliseconds: 2600), () {
          if (!mounted || !identical(_highlightWalker, capturedWalker)) return;
          setState(() {
            _highlightWalker = null;
            _lastHighlightExcerpt = null;
            _lastHighlightStart = null;
          });
        });
      } else {
        walker = _highlightWalker;
      }
    }

    Widget child = widget.child;
    if (walker != null) {
      child = _CarryHighlightScope(walker: walker, child: child);
    }
    if (!widget.selectable) return child;

    return SelectionArea(
      onSelectionChanged: (content) {
        final plain = content?.plainText ?? '';
        if (plain.isNotEmpty) {
          _selectedText = plain;
        } else {
          final rs = _lastRegionState;
          if (rs == null || rs.selectionEndpoints.isEmpty) {
            _selectedText = '';
          }
        }
      },
      contextMenuBuilder: (menuCtx, regionState) {
        _lastRegionState = regionState;
        final selectedText = _selectedText;
        final askCb = widget.onCarryAsk;
        final scheduleCb = widget.onScheduleAsk;
        final items = <ContextMenuButtonItem>[
          if (askCb != null)
            ContextMenuButtonItem(
              label: mozeT(menuCtx, 'Ask with this', '带着问'),
              onPressed: selectedText.trim().isEmpty
                  ? null
                  : () {
                      ContextMenuController.removeAny();
                      final range = _estimateRange(regionState, selectedText);
                      askCb(
                        selectedText,
                        rangeStart: range.start,
                        rangeEnd: range.end,
                        sourceText: widget.fullText,
                      );
                    },
            ),
          if (scheduleCb != null)
            ContextMenuButtonItem(
              label: mozeT(menuCtx, 'Schedule', '安排'),
              onPressed: selectedText.trim().isEmpty
                  ? null
                  : () {
                      ContextMenuController.removeAny();
                      final range = _estimateRange(regionState, selectedText);
                      scheduleCb(
                        selectedText,
                        rangeStart: range.start,
                        rangeEnd: range.end,
                        sourceText: widget.fullText,
                      );
                    },
            ),
          ...regionState.contextMenuButtonItems,
        ];
        return AdaptiveTextSelectionToolbar.buttonItems(
          anchors: regionState.contextMenuAnchors,
          buttonItems: items,
        );
      },
      child: child,
    );
  }
}

class _CarryHighlightScope extends InheritedWidget {
  const _CarryHighlightScope({required this.walker, required super.child});
  final _CarryHighlightWalker walker;

  static _CarryHighlightWalker? of(BuildContext context) {
    return context
        .dependOnInheritedWidgetOfExactType<_CarryHighlightScope>()
        ?.walker;
  }

  @override
  bool updateShouldNotify(covariant _CarryHighlightScope oldWidget) =>
      !identical(walker, oldWidget.walker);
}

/// 按文档顺序消耗规范化文本游标，把目标区间精确映射回各 Text 块的高亮 span。
class _CarryHighlightWalker {
  _CarryHighlightWalker({
    required String fullText,
    required String excerpt,
    required int? start,
    required this.color,
  }) : fullNorm = _carryNormWithMap(fullText).$1,
       fullRawMap = _carryNormWithMap(fullText).$2 {
    final resolved = resolveCarryStartWithHint(fullText, excerpt, start);
    if (resolved != null) {
      final s = resolved.clamp(0, fullText.length);
      final e = (resolved + excerpt.length).clamp(s, fullText.length);
      targetNormStart = _carryNorm(fullText.substring(0, s)).length;
      targetNormEnd = _carryNorm(fullText.substring(0, e)).length;
      if (targetNormEnd <= targetNormStart) {
        targetNormEnd = targetNormStart + math.max(1, _carryNorm(excerpt).length);
      }
    } else {
      final n = _carryNorm(excerpt).length;
      targetNormStart = 0;
      targetNormEnd = math.max(1, n);
    }
  }

  final String fullNorm;
  final List<int> fullRawMap;
  final Color color;
  late final int targetNormStart;
  late final int targetNormEnd;
  int cursorNorm = 0;
  final GlobalKey highlightKey = GlobalKey();

  Text? highlightInPlainText(String s, TextStyle style, Text? source) {
    final n = _carryNorm(s);
    if (n.isEmpty || fullNorm.isEmpty) return null;
    var pos = fullNorm.indexOf(n, cursorNorm);
    if (pos < 0) pos = fullNorm.indexOf(n);
    if (pos < 0) return null;
    cursorNorm = pos + n.length;

    final a = math.max(pos, targetNormStart);
    final b = math.min(pos + n.length, targetNormEnd);
    if (a >= b) return null;

    // 映射 s 中第 a-pos 个规范化字符到原字符串下标
    final sNormMap = <int>[];
    final re = RegExp(r'[\p{L}\p{N}]', unicode: true);
    for (var i = 0; i < s.length; i++) {
      if (re.hasMatch(s[i])) sNormMap.add(i);
    }
    if (sNormMap.isEmpty) return null;
    final localStart = sNormMap[(a - pos).clamp(0, sNormMap.length - 1)];
    final localEnd = (b - pos) < sNormMap.length
        ? sNormMap[b - pos]
        : s.length;
    if (localEnd <= localStart) return null;
    final hlSpan = TextSpan(
      text: s.substring(localStart, localEnd),
      style: style.copyWith(backgroundColor: color),
    );
    return Text.rich(
      TextSpan(children: [
        TextSpan(text: s.substring(0, localStart), style: style),
        hlSpan,
        TextSpan(text: s.substring(localEnd), style: style),
      ]),
      key: const ValueKey('carry-highlight-target'),
      textAlign: source?.textAlign,
      softWrap: source?.softWrap ?? true,
    );
  }

  bool _tagged = false;

  Widget? highlightWidgetTree(Widget w) {
    if (w is Text) {
      final s = w.data ?? w.textSpan?.toPlainText(includeSemanticsLabels: false);
      if (s == null || s.isEmpty) return null;
      final style = w.style ??
          w.textSpan?.style ??
          const TextStyle();
      final out = highlightInPlainText(s, style, w);
      if (out != null && !_tagged) {
        _tagged = true;
        return KeyedSubtree(key: highlightKey, child: out);
      }
      return out;
    }
    if (w is Padding && w.child != null) {
      final c = highlightWidgetTree(w.child!);
      if (c != null) return Padding(padding: w.padding, child: c);
      return null;
    }
    if (w is RepaintBoundary && w.child != null) {
      final c = highlightWidgetTree(w.child!);
      if (c != null) return RepaintBoundary(key: w.key, child: c);
      return null;
    }
    if (w is KeyedSubtree && w.child != null) {
      final c = highlightWidgetTree(w.child!);
      if (c != null) return KeyedSubtree(key: w.key, child: c);
      return null;
    }
    if (w is Column) {
      var changed = false;
      final kids = <Widget>[];
      for (final k in w.children) {
        final nk = highlightWidgetTree(k);
        if (nk != null) {
          changed = true;
          kids.add(nk);
        } else {
          kids.add(k);
        }
      }
      return changed
          ? Column(
              key: w.key,
              mainAxisAlignment: w.mainAxisAlignment,
              mainAxisSize: w.mainAxisSize,
              crossAxisAlignment: w.crossAxisAlignment,
              textDirection: w.textDirection,
              verticalDirection: w.verticalDirection,
              children: kids,
            )
          : null;
    }
    return null;
  }
}
