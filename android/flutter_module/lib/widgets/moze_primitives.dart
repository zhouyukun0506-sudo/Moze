import 'moze_appearance.dart';
import 'package:fl_clash/ui/navigation_dock.dart' as fl;
import 'package:fl_clash/ui/icons/icons.dart';
import 'package:flutter_svg/flutter_svg.dart';
import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

import '../app_icon.dart';
import '../moze_assets.dart';

class ElasticPress extends StatefulWidget {
  const ElasticPress(
      {required this.child, this.scale = .90, this.enabled, super.key});
  final Widget child;
  final double scale;
  final bool? enabled;
  @override
  State<ElasticPress> createState() => _ElasticPressState();
}

class _ElasticPressState extends State<ElasticPress> {
  @override
  Widget build(BuildContext context) {
    if (widget.child is ElasticPress) return widget.child;
    // Keep the same subtree when reduced motion or a command's availability
    // changes: swapping a button's parent drops focus and recognizer state.
    final active = _isEnabled && !MediaQuery.disableAnimationsOf(context);
    return Listener(
      behavior: HitTestBehavior.translucent,
      onPointerDown: active ? (_) => HapticFeedback.selectionClick() : null,
      child: fl.ElasticPress(
        enabled: active,
        pressedScale: widget.scale,
        child: widget.child,
      ),
    );
  }

  bool get _isEnabled {
    if (widget.enabled == false) return false;
    final child = widget.child;
    if (child is ButtonStyleButton) return child.enabled;
    if (child is IconButton) {
      return child.onPressed != null || child.onLongPress != null;
    }
    if (child is ListTile) {
      return child.enabled &&
          (child.onTap != null || child.onLongPress != null);
    }
    if (child is InkResponse) {
      return child.onTap != null ||
          child.onLongPress != null ||
          child.onDoubleTap != null ||
          child.onTapDown != null;
    }
    // A slider supplies thumb feedback and owns its horizontal drag.
    if (child is Slider || child is RangeSlider) return false;
    if (child is ActionChip) return child.onPressed != null;
    if (child is SwitchListTile) return child.onChanged != null;
    if (child is CheckboxListTile) {
      return child.onChanged != null && child.enabled != false;
    }
    if (child is PopupMenuButton) return child.enabled;
    if (child is ExpansionTile) return child.enabled;
    return true;
  }
}

class MozeMark extends StatelessWidget {
  const MozeMark({required this.size, super.key});

  final double size;

  @override
  Widget build(BuildContext context) => SvgPicture.asset(
        MozeAssets.key('assets/brand/moze_logo.svg'),
        width: size,
        height: size,
        excludeFromSemantics: true,
      );
}

/// Moze destinations with one sliding selection surface and a drag
/// preview. A canceled gesture always returns to the previously selected tab.
class FloatingDock extends StatefulWidget {
  const FloatingDock({
    required this.selectedIndex,
    required this.labels,
    required this.icons,
    required this.onSelected,
    super.key,
  });

  final int selectedIndex;
  final List<String> labels;
  final List<(IconData, IconData)> icons;
  final ValueChanged<int> onSelected;

  @override
  State<FloatingDock> createState() => _FloatingDockState();
}

class _FloatingDockState extends State<FloatingDock> {
  // Match the supplied icon pair, never the position in a configurable dock.
  static final _glyphs = <(IconData, IconData), Glyph>{
    (Icons.chat_bubble_outline, Icons.chat_bubble): AppIcon.chatGlyph,
    (Icons.workspaces_outlined, Icons.workspaces): AppGlyphs.dashboard,
    (Icons.task_alt_outlined, Icons.task_alt): AppGlyphs.rules,
    (Icons.devices_outlined, Icons.devices): AppGlyphs.devices,
  };

  fl.NavigationDockDestination _destination(int index) {
    final pair = widget.icons[index];
    final glyph = _glyphs[pair];
    return fl.NavigationDockDestination(
      label: widget.labels[index],
      identity: pair,
      glyph: glyph,
      iconBuilder: glyph != null
          ? null
          : (size, color, selected) =>
              AppIcon(selected ? pair.$2 : pair.$1, size: size, color: color),
    );
  }

  @override
  Widget build(BuildContext context) {
    assert(widget.labels.length == widget.icons.length);
    void handleSelected(int i) {
      widget.onSelected(i);
    }

    if (!MozeAppearanceScope.of(context).floating) {
      return NavigationBar(
        selectedIndex: widget.selectedIndex,
        onDestinationSelected: handleSelected,
        destinations: List.generate(
            widget.labels.length,
            (i) => NavigationDestination(
                  icon: AppIcon(widget.icons[i].$1),
                  selectedIcon: AppIcon(widget.icons[i].$2),
                  label: widget.labels[i],
                )),
      );
    }
    return fl.NavigationDock(
      destinations: List.generate(widget.labels.length, _destination),
      selectedIndex: widget.selectedIndex,
      onSelected: handleSelected,
    );
  }
}
