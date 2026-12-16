// FlClash lib/ui/card.dart, list.dart and surface.dart: grouped runs step away
// from the enclosing surface; siblings share a fill, not a border or shadow.
import 'package:fl_clash/ui/shape.dart';
import 'package:fl_clash/ui/surface.dart';
import 'package:material_ui/material_ui.dart';

import 'moze_product_components.dart';

/// Give detail routes a readable measure even inside a resized desktop pane.
/// Keep one list element across size changes (including the software keyboard).
class SettingsPaneList extends StatelessWidget {
  const SettingsPaneList({
    required this.children,
    this.padding = const EdgeInsets.fromLTRB(16, 8, 16, 28),
    super.key,
  });

  final List<Widget> children;
  final EdgeInsets padding;

  @override
  Widget build(BuildContext context) => SafeArea(
        top: false,
        bottom: false,
        child: Align(
          alignment: Alignment.topCenter,
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 840),
            child: ListView(
              padding: padding.copyWith(
                bottom: padding.bottom + MediaQuery.paddingOf(context).bottom,
              ),
              children: children,
            ),
          ),
        ),
      );
}

/// Split a lazy group across rows without eagerly building the model catalog.
/// Inner rows have square edges, and only the two outer ends need a clip.
class SettingsGroup extends StatelessWidget {
  const SettingsGroup({
    required this.child,
    this.first = true,
    this.last = true,
    super.key,
  });

  final Widget child;
  final bool first;
  final bool last;

  @override
  Widget build(BuildContext context) {
    final level = context.raisedSurfaceLevel;
    final corner = MozeStyle.corner(level);
    final shape = RoundedSuperellipseBorder(
      borderRadius: AppRadius.vertical(
        top: first ? corner : 0,
        bottom: last ? corner : 0,
      ),
    );
    return Material(
      color: level.colorOf(Theme.of(context).colorScheme),
      shape: shape,
      clipBehavior: first || last ? Clip.antiAlias : Clip.none,
      child: SurfaceScope(level: level, child: child),
    );
  }
}

/// Choose by the actual pane, not the screen: a sidebar or large accessibility
/// font can leave too little room for a path, a command or a device name.
/// Changing the direction never replaces the field, focus node or controller.
class SettingsActionLine extends StatelessWidget {
  const SettingsActionLine({
    required this.content,
    required this.action,
    this.threshold = 340,
    this.equalWidths = false,
    super.key,
  });
  final Widget content;
  final Widget action;
  final double threshold;
  final bool equalWidths;

  @override
  Widget build(BuildContext context) {
    final scale = MediaQuery.textScalerOf(context).scale(14) / 14;
    return LayoutBuilder(builder: (context, bounds) {
      final stack = bounds.maxWidth < threshold * scale.clamp(1.0, 2.0);
      return Flex(
        direction: stack ? Axis.vertical : Axis.horizontal,
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment:
            stack ? CrossAxisAlignment.stretch : CrossAxisAlignment.center,
        spacing: MozeStyle.gap,
        children: [
          Flexible(
            flex: stack ? 0 : 1,
            fit: stack ? FlexFit.loose : FlexFit.tight,
            child: content,
          ),
          Flexible(
            flex: stack || !equalWidths ? 0 : 1,
            fit: equalWidths && !stack ? FlexFit.tight : FlexFit.loose,
            child: action,
          ),
        ],
      );
    });
  }
}

/// Keep values selectable when a caller supplies a SelectableText. Tall labels
/// and opaque identifiers wrap onto their own line instead of pushing siblings
/// off screen. A stable label column aligns neighbouring rows at regular sizes.
class SettingsDetail extends StatelessWidget {
  const SettingsDetail(this.label, this.value, {super.key});
  final String label;
  final Widget value;

  @override
  Widget build(BuildContext context) {
    final scale = MediaQuery.textScalerOf(context).scale(14) / 14;
    final caption = Text(label, style: MozeStyle.metadata(context));
    final stacked = Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      mainAxisSize: MainAxisSize.min,
      spacing: 3,
      children: [caption, value],
    );
    // Dialog content must answer intrinsic width queries; a LayoutBuilder
    // cannot do that. Use the full dialog width for long checksums and paths.
    if (ModalRoute.of(context) is PopupRoute) return stacked;
    return LayoutBuilder(builder: (context, bounds) {
      if (bounds.maxWidth < 287 * scale.clamp(1.0, 2.0)) return stacked;
      return Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        spacing: MozeStyle.inset,
        children: [
          SizedBox(
              width: (bounds.maxWidth * .34).clamp(100.0, 190.0),
              child: caption),
          Expanded(child: value),
        ],
      );
    });
  }
}

AppBar settingsPageBar(BuildContext context,{required String title,List<Widget>? actions, Widget? leading}) =>
 AppBar(title:Text(title),actions:actions,leading:leading);
