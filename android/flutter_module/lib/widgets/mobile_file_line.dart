import 'package:flutter/rendering.dart' show OverflowBoxFit;
import 'package:material_ui/material_ui.dart';

import '../app_icon.dart';
import '../design_system/moze_style.dart';

/// Presentation only. Names never feed back into a transfer or a path.
class MozeFileGlyph extends StatelessWidget {
  const MozeFileGlyph(this.name, {this.image = false, super.key});
  final String name;
  final bool image;

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    final suffix = image ? 'jpg' : name.split('.').last.toLowerCase();
    final (icon, color) = switch (suffix) {
      'png' || 'jpg' || 'jpeg' || 'heic' || 'gif' || 'webp' || 'svg' => (
          Icons.image_outlined,
          colors.tertiary
        ),
      'pdf' => (Icons.picture_as_pdf_outlined, colors.error),
      'xls' || 'xlsx' || 'ods' || 'csv' || 'tsv' => (
          Icons.table_chart_outlined,
          colors.tertiary
        ),
      'wav' || 'mp3' || 'm4a' || 'flac' => (
          Icons.audiotrack_outlined,
          colors.secondary
        ),
      'md' || 'doc' || 'docx' || 'txt' || 'rtf' => (
          Icons.description_outlined,
          colors.primary
        ),
      'zip' || 'tar' || 'gz' || '7z' => (
          Icons.folder_zip_outlined,
          colors.secondary
        ),
      'mp4' || 'mov' || 'mkv' => (Icons.movie_outlined, colors.tertiary),
      'dart' || 'js' || 'ts' || 'json' || 'py' || 'kt' || 'swift' || 'html' => (
          Icons.code_rounded,
          colors.primary
        ),
      _ => (Icons.insert_drive_file_outlined, colors.onSurfaceVariant),
    };
    return ExcludeSemantics(child: AppIcon(icon, color: color, size: 21));
  }
}

/// Start and end stay recognizable when many files share a prefix. Use
/// graphemes so the break never splits an emoji, a combining mark or a flag.
class MozeFileNameLine extends StatelessWidget {
  const MozeFileNameLine(this.name, {super.key});
  final String name;
  @override
  Widget build(BuildContext context) {
    final style = DefaultTextStyle.of(context).style;
    final scale = MediaQuery.textScalerOf(context);
    final em = scale.scale(style.fontSize ?? 16);
    final label = LayoutBuilder(builder: (context, box) {
      final full = Text(name, maxLines: 1, overflow: TextOverflow.ellipsis);
      if (!box.hasBoundedWidth || name.length * em <= box.maxWidth) return full;
      final glyphs = name.characters;
      if (glyphs.length < 3) return full;
      final painter = TextPainter(
        text: TextSpan(text: name, style: style),
        textDirection: Directionality.of(context),
        locale: Localizations.maybeLocaleOf(context),
        textScaler: scale,
        maxLines: 1,
      )..layout();
      final fits = painter.width <= box.maxWidth;
      painter.dispose();
      if (fits) return full;
      final tail = (box.maxWidth * .45 / em).floor().clamp(2, 10);
      final dot = name.lastIndexOf('.');
      final ext = dot > 0 && name.length - dot <= 9
          ? name.substring(dot).characters.length
          : 0;
      final keep = (tail > ext ? tail : ext).clamp(1, glyphs.length - 1);
      return Semantics(
        label: name,
        excludeSemantics: true,
        child: Row(textDirection: TextDirection.ltr, children: [
          Flexible(
              child: Text(glyphs.skipLast(keep).toString(),
                  textDirection: TextDirection.ltr,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis)),
          ConstrainedBox(
            constraints: BoxConstraints(maxWidth: box.maxWidth * .60),
            child: ClipRect(
              child: OverflowBox(
                alignment: Alignment.centerRight,
                fit: OverflowBoxFit.deferToChild,
                minWidth: 0,
                maxWidth: double.infinity,
                child: Text(glyphs.takeLast(keep).toString(),
                    maxLines: 1, textDirection: TextDirection.ltr),
              ),
            ),
          ),
        ]),
      );
    });
    return Theme.of(context).platform == TargetPlatform.macOS
        ? Tooltip(
            message: name,
            excludeFromSemantics: true,
            triggerMode: TooltipTriggerMode.manual,
            child: label)
        : label;
  }
}

class MozeFileMetadata extends StatelessWidget {
  const MozeFileMetadata(
      {required this.size, this.origin, this.modified, super.key});
  final String size;
  final String? origin;
  final int? modified;

  @override
  Widget build(BuildContext context) {
    final raw = modified;
    final time = raw != null && raw > 0 && raw < 8640000000000000
        ? DateTime.fromMillisecondsSinceEpoch(raw).toLocal()
        : null;
    final source = origin?.trim() ?? '';
    final meta = MozeStyle.time(context);
    final end = Wrap(
      alignment: WrapAlignment.end,
      spacing: 10,
      crossAxisAlignment: WrapCrossAlignment.center,
      children: [
        Text(size, textAlign: TextAlign.end, style: meta),
        if (time != null)
          LayoutBuilder(builder: (context, bounds) {
            final dates = MaterialLocalizations.of(context);
            final shortDate = dates.formatShortDate(time);
            // A localized long date can wrap its final 日 onto a line of its
            // own at 320dp/200%. Preserve the date and its spoken form while
            // switching to the locale's compact numeric display.
            final em = MediaQuery.textScalerOf(context).scale(meta.fontSize ?? 13);
            final compact = bounds.maxWidth < em * 9;
            return Text(compact ? dates.formatCompactDate(time) : shortDate,
                semanticsLabel: compact ? shortDate : null,
                textAlign: TextAlign.end, style: meta);
          }),
      ],
    );
    if (source.isEmpty) {
      return Align(
          alignment: AlignmentDirectional.centerEnd,
          heightFactor: 1,
          child: end);
    }
    return LayoutBuilder(builder: (_, box) {
      final compact =
          box.maxWidth < MediaQuery.textScalerOf(context).scale(248);
      final start = Text(source,
          maxLines: 1,
          overflow: TextOverflow.ellipsis,
          style: MozeStyle.metadata(context));
      if (compact) {
        return Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [if (source.isNotEmpty) start, end],
        );
      }
      return Row(children: [
        Expanded(child: start),
        const SizedBox(width: 6),
        Flexible(
            flex: 2,
            child:
                Align(alignment: AlignmentDirectional.centerEnd, child: end)),
      ]);
    });
  }
}
