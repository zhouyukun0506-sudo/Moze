import 'package:fl_clash/ui/shape.dart';
import 'package:fl_clash/ui/surface.dart';
import 'package:fl_clash/ui/typography.dart';
import 'package:material_ui/material_ui.dart';

import '../app_icon.dart';
import 'moze_product_motion.dart';

/// FlClash sidebar rhythm: 24-point icon lane, 12-point gutter, 10-point
/// continuous shape. Only the disclosure is animated, never a stale phone
/// subtree after access expires. The section never changes workspace itself.
class MozeDeskSection extends StatefulWidget {
  const MozeDeskSection({
    required this.name,
    required this.title,
    required this.icon,
    required this.child,
    this.actions = const [],
    this.active = false,
    super.key,
  });
  final String name, title;
  final IconData icon;
  final Widget child;
  final List<Widget> actions;
  final bool active;

  @override
  State<MozeDeskSection> createState() => _MozeDeskSectionState();
}

class _MozeDeskSectionState extends State<MozeDeskSection> {
  bool _expanded = true;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _expanded = PageStorage.maybeOf(context)
            ?.readState(context, identifier: widget.name) !=
        false;
  }

  void _toggle() {
    setState(() => _expanded = !_expanded);
    PageStorage.maybeOf(context)
        ?.writeState(context, _expanded, identifier: widget.name);
  }

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final shape = AppShape.all(10);
    final tint = widget.active ? scheme.primary : scheme.onSurfaceVariant;
    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Divider(
            height: 13,
            thickness: 0,
            indent: 10,
            endIndent: 10,
            color: scheme.onSurface.withValues(alpha: .12)),
        MozeDisclosure(
          expanded: _expanded,
          headerBuilder: (context, exposure) => Row(
            children: [
              Expanded(
                child: Semantics(
                    button: true,
                    expanded: _expanded,
                    child: FocusRing(
                        shape: shape,
                        child: Material(
                            shape: shape,
                            color: Colors.transparent,
                            child: InkWell(
                                key: ValueKey('desk-section-${widget.name}'),
                                onTap: _toggle,
                                customBorder: shape,
                                splashFactory: NoSplash.splashFactory,
                                hoverColor:
                                    scheme.onSurface.withValues(alpha: .04),
                                highlightColor:
                                    scheme.onSurface.withValues(alpha: .06),
                                child: ConstrainedBox(
                                  constraints:
                                      const BoxConstraints(minHeight: 44),
                                  child: Padding(
                                      padding: const EdgeInsetsDirectional.only(
                                          start: 10, end: 4),
                                      child: Row(children: [
                                        SizedBox(
                                            width: 24,
                                            child: Center(
                                                child: AppIcon(widget.icon,
                                                    size: 17, color: tint))),
                                        const SizedBox(width: 8),
                                        Expanded(
                                            child: Tooltip(
                                                message: widget.title,
                                                child: Text(widget.title,
                                                    maxLines: 1,
                                                    overflow:
                                                        TextOverflow.ellipsis,
                                                    style: AppTextStyle.footnote
                                                        .of(context,
                                                            emphasized: true)
                                                        .copyWith(
                                                            color: tint)))),
                                        const SizedBox(width: 4),
                                        RotationTransition(
                                            turns: exposure.drive(
                                                Tween(begin: -.25, end: 0.0)),
                                            child: AppIcon(Icons.expand_more,
                                                size: 15, color: tint)),
                                      ])),
                                ))))),
              ),
              ...widget.actions,
            ],
          ),
          child: widget.child,
        ),
      ],
    );
  }
}
