import 'package:material_ui/material_ui.dart';

/// A quiet inline choice. Only the current selection has a filled surface.
/// A stand-alone switch shows its state even if the user cannot see colour.
class IuiChoice extends StatelessWidget {
  const IuiChoice({
    super.key,
    required this.label,
    required this.selected,
    required this.onSelected,
    this.toggle = false,
  });

  final Widget label;
  final bool selected;
  final ValueChanged<bool>? onSelected;
  final bool toggle;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final visible = selected || MediaQuery.highContrastOf(context);
    final foreground = onSelected == null
        ? scheme.onSurface.withValues(alpha: .55)
        : visible
            ? scheme.onSurface
            : scheme.onSurfaceVariant;
    return Semantics(
      selected: toggle ? null : selected,
      toggled: toggle ? selected : null,
      button: true,
      enabled: onSelected != null,
      child: InkWell(
        borderRadius: BorderRadius.circular(10),
        onTap: onSelected == null ? null : () => onSelected!(!selected),
        child: ConstrainedBox(
          constraints: const BoxConstraints(minHeight: 44, minWidth: 44),
          child: Center(
            widthFactor: 1,
            heightFactor: 1,
            child: DecoratedBox(
              decoration: BoxDecoration(
                color: selected && !toggle
                    ? scheme.onSurface.withValues(
                        alpha: theme.brightness == Brightness.dark ? .13 : .07)
                    : Colors.transparent,
                borderRadius: BorderRadius.circular(10),
              ),
              child: Padding(
                padding: EdgeInsets.symmetric(
                    horizontal: toggle ? 2 : 10, vertical: 6),
                child: DefaultTextStyle(
                  style: (theme.textTheme.labelLarge ?? const TextStyle())
                      .copyWith(
                    color: foreground,
                    fontWeight: selected ? FontWeight.w700 : FontWeight.w500,
                  ),
                  child: toggle
                      ? Row(mainAxisSize: MainAxisSize.min, children: [
                          Icon(
                              selected
                                  ? Icons.check_circle
                                  : Icons.radio_button_unchecked,
                              color: selected ? scheme.primary : foreground,
                              size: 17),
                          const SizedBox(width: 6),
                          Flexible(child: label),
                        ])
                      : label,
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}
