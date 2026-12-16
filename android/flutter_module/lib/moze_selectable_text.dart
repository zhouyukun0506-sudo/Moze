import 'package:flutter/foundation.dart';
import 'package:material_ui/material_ui.dart';

/// Selectable text with a macOS semantics shape safe for Flutter 3.50's
/// read-only AX text-field update bug.
///
/// `SelectableText` exposes read-only text as a text-field AX node on macOS.
/// Flutter 3.50's VALUE_CHANGED bridge path assumes that every such node is a
/// `FlutterTextField`; changing a SelectableText value can instead leave an
/// `AXPlatformNodeCocoa`, which does not implement `startEditing`.
/// `SelectionArea(Text)` preserves VoiceOver's static-text semantics and text
/// selection while avoiding that read-only text-field node. Other platforms
/// keep their existing SelectableText behavior.
class MozeSelectableText extends StatelessWidget {
  const MozeSelectableText(
    this.data, {
    super.key,
    this.style,
    this.textAlign,
    this.textDirection,
    this.maxLines,
    this.strutStyle,
    this.textWidthBasis,
    this.textHeightBehavior,
  });

  final String data;
  final TextStyle? style;
  final TextAlign? textAlign;
  final TextDirection? textDirection;
  final int? maxLines;
  final StrutStyle? strutStyle;
  final TextWidthBasis? textWidthBasis;
  final TextHeightBehavior? textHeightBehavior;

  @override
  Widget build(BuildContext context) {
    if (defaultTargetPlatform != TargetPlatform.macOS) {
      return SelectableText(
        data,
        style: style,
        textAlign: textAlign,
        textDirection: textDirection,
        maxLines: maxLines,
        strutStyle: strutStyle,
        textWidthBasis: textWidthBasis,
        textHeightBehavior: textHeightBehavior,
      );
    }
    return SelectionArea(
      child: Text(
        data,
        style: style,
        textAlign: textAlign,
        textDirection: textDirection,
        maxLines: maxLines,
        strutStyle: strutStyle,
        textWidthBasis: textWidthBasis,
        textHeightBehavior: textHeightBehavior,
      ),
    );
  }
}
