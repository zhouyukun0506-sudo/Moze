import 'dart:async';

import 'package:fl_clash/ui/shape.dart';
import 'package:fl_clash/ui/surface.dart';
import 'package:fl_clash/ui/typography.dart';
import 'package:flutter/services.dart';
import 'package:flutter_markdown_plus/flutter_markdown_plus.dart';
import 'package:flutter_math_fork/flutter_math.dart' as fm;
import 'package:markdown/markdown.dart' as md;
import 'package:material_ui/material_ui.dart';

import '../app_icon.dart';
import '../core/moze_bridge.dart';
import 'moze_primitives.dart';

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

class ChatMarkdown extends StatelessWidget {
  const ChatMarkdown({
    required this.data,
    this.selectable = true,
    this.compact = false,
    this.streaming = false,
    this.allowExternalResources = true,
    super.key,
  });
  final String data;
  final bool selectable;
  final bool compact;
  final bool streaming;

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
    final scheme = Theme.of(context).colorScheme;
    final text = Theme.of(context).textTheme;
    // FlClash callout metrics with additional leading for reading long answers.
    final paragraph = AppTextStyle.callout.of(context).copyWith(
          height: compact ? 1.42 : 1.55,
          color: scheme.onSurface,
        );
    Widget wrap(Widget content) =>
        selectable ? SelectionArea(child: content) : content;
    if (!_markup.hasMatch(data)) return wrap(Text(data, style: paragraph));
    if (streaming && !compact && allowExternalResources) {
      return wrap(_StreamingBlocks(data: data));
    }
    final body = _ChatDocument(
      data: data,
      fitContent: compact,
      selectable: false,
      extensionSet: _extensions,
      builders: {
        'pre': _ChatCodeBlockBuilder(),
        'math-inline': _MathElementBuilder(display: false),
        'math-block': _MathElementBuilder(display: true),
      },
      styleSheet: MarkdownStyleSheet(
        p: paragraph,
        blockSpacing: compact ? 6 : 10,
        pPadding: EdgeInsets.zero,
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
        h1: AppTextStyle.title2.of(context, emphasized: true),
        h2: AppTextStyle.title3.of(context, emphasized: true),
        h3: AppTextStyle.headline.of(context),
        h1Padding: const EdgeInsets.only(top: 12, bottom: 6),
        h2Padding: const EdgeInsets.only(top: 10, bottom: 5),
        h3Padding: const EdgeInsets.only(top: 8, bottom: 4),
        listIndent: 22,
        horizontalRuleDecoration: BoxDecoration(
          border: Border(
            top: BorderSide(
              color: scheme.outlineVariant.withValues(alpha: 0.5),
              width: 1,
            ),
          ),
        ),
        tableHead: AppTextStyle.subheadline.of(context, emphasized: true),
        tableBody: text.bodyMedium?.copyWith(color: scheme.onSurface),
        tableBorder: TableBorder.all(
            color: scheme.outlineVariant.withValues(alpha: 0.6)),
        tableColumnWidth: const IntrinsicColumnWidth(),
        code: text.bodyMedium?.copyWith(
            fontFamily: 'monospace',
            backgroundColor: SurfaceLevel.inset.colorOf(scheme)),
        codeblockDecoration: const BoxDecoration(),
        codeblockPadding: EdgeInsets.zero,
        blockquote: paragraph.copyWith(color: scheme.onSurfaceVariant),
        blockquotePadding:
            const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
        blockquoteDecoration: BoxDecoration(
            color: context.raisedSurfaceLevel.colorOf(scheme),
            borderRadius: AppRadius.sm),
      ),
      imageBuilder: allowExternalResources
          ? null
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
    return wrap(body);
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
    const batch = 12;
    if (fitContent || children == null || children.length < batch * 3) {
      return super.build(context, children);
    }
    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        for (var i = 0; i < children.length; i += batch)
          RepaintBoundary(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children:
                  children.sublist(i, (i + batch).clamp(0, children.length)),
            ),
          ),
      ],
    );
  }
}

/// While text is appended, reuse immutable Markdown subtrees for completed
/// paragraph groups. Never split fenced code, math blocks or reference-style
/// links at a blank line. A settled response is parsed as a single document.
class _StreamingBlocks extends StatefulWidget {
  const _StreamingBlocks({required this.data});
  final String data;
  @override
  State<_StreamingBlocks> createState() => _StreamingBlocksState();
}

class _StreamingBlocksState extends State<_StreamingBlocks> {
  final _complete = <Widget>[];
  int _start = 0;
  int _cursor = 0;
  String? _close;
  static final _fence = RegExp(r'^\s{0,3}(`{3,}|~{3,}|\$\$|\\\[)');
  static final _reference = RegExp(r'^\s*\[[^\]]+\]:', multiLine: true);

  @override
  void didUpdateWidget(_StreamingBlocks oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (!widget.data.startsWith(oldWidget.data)) {
      _start = _cursor = 0;
      _complete.clear();
      _close = null;
    }
  }

  @override
  Widget build(BuildContext context) {
    final data = widget.data;
    if (_reference.hasMatch(data)) {
      return ChatMarkdown(data: data, selectable: false);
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
      } else if (line.isEmpty && _cursor - _start >= 128) {
        final group = data.substring(_start, end).trimRight();
        if (group.isNotEmpty) {
          _complete.add(ChatMarkdown(data: group, selectable: false));
        }
        _start = _cursor;
      }
    }
    return Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
      for (final group in _complete) ...[group, const SizedBox(height: 10)],
      if (_start < data.length)
        ChatMarkdown(data: data.substring(_start), selectable: false),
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
      return false;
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
    if (!display) return math;
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 10),
      child: SingleChildScrollView(
        scrollDirection: Axis.horizontal,
        child: Center(child: math),
      ),
    );
  }
}

/// Math.tex parses eagerly and the resulting tree can contain GlobalKeys.
/// Cache one occurrence per mounted element, never across rows or threads.
/// Appending prose to a streaming paragraph must not reparse its formulas.
class _Formula extends StatefulWidget {
  const _Formula({required this.source, required this.display});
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
    final text = Theme.of(context).textTheme.bodyLarge;
    if (_rendered?.textStyle != text) _rendered = null;
    final source = widget.source;
    return _rendered ??= fm.Math.tex(
      source,
      mathStyle: widget.display ? fm.MathStyle.display : fm.MathStyle.text,
      textStyle: text,
      onErrorFallback: (_) => Text(source, style: text),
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
            .copyWith(fontFamily: 'monospace', height: 1.5),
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
    unawaited(Clipboard.setData(ClipboardData(text: widget.code)));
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
