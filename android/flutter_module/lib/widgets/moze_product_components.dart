import 'package:fl_clash/ui/color.dart';
import 'package:fl_clash/ui/shape.dart';
import 'package:fl_clash/ui/surface.dart';
import 'package:fl_clash/ui/typography.dart';
import 'package:fl_clash/ui/color.dart';
import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

import '../app_icon.dart';
import 'moze_primitives.dart';
import 'moze_product_motion.dart';

import '../design_system/moze_style.dart';
export '../design_system/moze_style.dart';
export 'moze_notice.dart';
class MozeSectionHeader extends StatelessWidget {
  const MozeSectionHeader(this.title,
      {this.trailing, this.divider = false, super.key});

  final String title;
  final Widget? trailing;
  final bool divider;

  @override
  Widget build(BuildContext context) {
    final heading = Semantics(
      header: true,
      child: Text(title, style: MozeStyle.title(context)),
    );
    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        if (divider) MozeStyle.divider(context),
        Padding(
          padding: EdgeInsets.only(
            top: trailing == null ? MozeStyle.inset : 4,
            bottom: trailing == null ? MozeStyle.gap : 0,
          ),
          child: trailing == null
              ? heading
              : OverflowBar(
                  alignment: MainAxisAlignment.spaceBetween,
                  spacing: MozeStyle.inset,
                  overflowAlignment: OverflowBarAlignment.start,
                  children: [heading, trailing!],
                ),
        ),
      ],
    );
  }
}

/// Never infer availability from an avatar or "Ready" placeholder. A single
/// short pulse marks the transition to running; an idle list has no ticker.
class MozePresenceMark extends StatelessWidget {
  const MozePresenceMark({
    required this.running,
    required this.label,
    required this.compact,
    required this.background,
    super.key,
  });

  final bool running, compact;
  final String label;
  final Color background;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final size = compact ? 10.0 : 12.0;
    final mark = DecoratedBox(
      key: ValueKey(running ? 'bot-running-mark' : 'bot-online-mark'),
      decoration: BoxDecoration(
        shape: BoxShape.circle,
        border: Border.all(color: background, width: 2),
        color: running ? scheme.primary : scheme.success,
      ),
      child: SizedBox.square(dimension: size),
    );
    if (!running) return Semantics(label: label, child: mark);
    if (MediaQuery.disableAnimationsOf(context)) return mark;
    return TweenAnimationBuilder<double>(
      tween: Tween(begin: 0, end: 1),
      duration: const Duration(milliseconds: 580),
      curve: Curves.easeInOut,
      child: mark,
      builder: (_, value, child) => Transform.scale(
        // A smooth pulse with zero velocity at either end. No relayout or
        // moving the avatar hit target when a status update arrives.
        scale: 1 + 3.2 * value * value * (1 - value) * (1 - value),
        transformHitTests: false,
        child: child,
      ),
    );
  }
}

/// The caller supplies localized text. Neither the icon nor its color is
/// required to tell what state the item is in.
class MozeStatusLabel extends StatelessWidget {
  const MozeStatusLabel(
    this.label, {
    this.tone = MozeTone.neutral,
    this.icon,
    this.detail,
    this.maxLines,
    super.key,
  });

  final String label;
  final MozeTone tone;
  final IconData? icon;
  final String? detail;
  final int? maxLines;

  @override
  Widget build(BuildContext context) {
    final color = MozeStyle.color(context, tone);
    final metadata = MozeStyle.metadata(context);
    final hasDetail = detail?.isNotEmpty == true;
    final text = Text.rich(
      TextSpan(
        text: label,
        style: metadata.copyWith(color: color, fontWeight: FontWeight.w600),
        children: [
          if (hasDetail) TextSpan(text: '  ·  $detail', style: metadata),
        ],
      ),
      semanticsLabel: hasDetail ? '$label, $detail' : label,
      maxLines: maxLines,
      overflow: maxLines == null ? TextOverflow.visible : TextOverflow.ellipsis,
    );
    if (icon == null) return text;
    return Row(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        AppIcon(icon!,
            color: color,
            size: MediaQuery.textScalerOf(context).scale(MozeStyle.iconSize)),
        const SizedBox(width: 6),
        Flexible(child: text),
      ],
    );
  }
}

/// Pass plain Material controls, not Expanded children. The group wraps at
/// the actual pane boundary, including with large accessibility text.
class MozeActionRow extends StatelessWidget {
  const MozeActionRow({
    required this.children,
    this.alignment = WrapAlignment.start,
    this.maxButtonWidth,
    super.key,
  }) : assert(
            maxButtonWidth == null || maxButtonWidth >= MozeStyle.touchTarget);

  final List<Widget> children;
  final WrapAlignment alignment;
  final double? maxButtonWidth;

  @override
  Widget build(BuildContext context) {
    if (children.isEmpty) return const SizedBox.shrink();
    final desktop = Theme.of(context).platform == TargetPlatform.macOS;
    final bounds = BoxConstraints(
      minWidth: MozeStyle.touchTarget,
      minHeight: desktop ? 44 : MozeStyle.touchTarget,
      maxWidth: maxButtonWidth ?? (desktop ? 240 : double.infinity),
    );
    const shape = WidgetStatePropertyAll(AppShape.full);
    ButtonStyle compact(ButtonStyle? style) =>
        (style ?? const ButtonStyle()).copyWith(shape: shape);
    // Keep native keyboard activation, focus, hover and disabled states.
    // Change only the shape inside the action group, not the whole page.
    return FilledButtonTheme(
      data: FilledButtonThemeData(
          style: compact(FilledButtonTheme.of(context).style)),
      child: OutlinedButtonTheme(
        data: OutlinedButtonThemeData(
            style: compact(OutlinedButtonTheme.of(context).style)),
        child: TextButtonTheme(
          data: TextButtonThemeData(
              style: compact(TextButtonTheme.of(context).style)),
          child: Align(
            alignment: switch (alignment) {
              WrapAlignment.start => AlignmentDirectional.centerStart,
              WrapAlignment.end => AlignmentDirectional.centerEnd,
              _ => Alignment.center,
            },
            heightFactor: 1,
            child: Wrap(
              alignment: alignment,
              crossAxisAlignment: WrapCrossAlignment.center,
              spacing: MozeStyle.gap,
              runSpacing: 4,
              children: [
                for (final child in children)
                  ConstrainedBox(constraints: bounds, child: child),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

enum MozeFeedbackKind { empty, loading, partial, error }

/// A narrow or short screen can scroll the entire message and its action.
/// Unlike a centered Column, a retry stays reachable with a keyboard open.
class MozeStatePane extends StatelessWidget {
  const MozeStatePane({required this.child, super.key});
  final MozeFeedback child;

  @override
  Widget build(BuildContext context) => Center(
        child: SingleChildScrollView(
          primary: false,
          padding: const EdgeInsets.all(MozeStyle.gutter),
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 480),
            child: child,
          ),
        ),
      );
}

/// An inline state with one optional recovery action. Keep the action out
/// of the live region so a failed refresh doesn't announce it twice.
class MozeFeedback extends StatelessWidget {
  const MozeFeedback({
    required this.title,
    this.message,
    this.icon,
    this.actionLabel,
    this.onAction,
    this.error = false,
    this.kind = MozeFeedbackKind.empty,
    this.compact = false,
    this.titleKey,
    this.actionKey,
    super.key,
  }) : assert(onAction == null || actionLabel != null);

  final String title;
  final String? message;
  final IconData? icon;
  final String? actionLabel;
  final VoidCallback? onAction;
  final bool error;
  final MozeFeedbackKind kind;
  final bool compact;
  final Key? titleKey,actionKey;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final glyph = icon ?? (error ? Icons.error_outline : null);
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: MozeStyle.gutter),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          if (glyph != null) ...[
            AppIcon(glyph,
                size: 22,
                color: error ? scheme.error : scheme.onSurfaceVariant),
            const SizedBox(width: MozeStyle.inset),
          ],
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              mainAxisSize: MainAxisSize.min,
              children: [
                Semantics(
                  liveRegion: error,
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(title, key: titleKey, style: MozeStyle.title(context)),
                      if (message?.isNotEmpty == true) ...[
                        const SizedBox(height: 4),
                        Text(message!,
                            style: theme.textTheme.bodyMedium!
                                .copyWith(color: scheme.onSurfaceVariant)),
                      ],
                    ],
                  ),
                ),
                if (actionLabel != null) ...[
                  const SizedBox(height: MozeStyle.gap),
                  MozeActionRow(children: [
                    TextButton(
                      key: actionKey,
                      onPressed: onAction,
                      child: Text(actionLabel!, textAlign: TextAlign.center),
                    ),
                  ]),
                ],
              ],
            ),
          ),
        ],
      ),
    );
  }
}

/// The screen owns the query, selection and composing range. In particular,
/// rebuilding the result list never writes text back into the controller.
class MozeSearchField extends StatefulWidget {
  const MozeSearchField({
    required this.controller,
    required this.hint,
    this.compactHint,
    required this.onChanged,
    this.focusNode,
    this.onSubmitted,
    this.autofocus = false,
    this.onEscape,
    super.key,
  });

  final TextEditingController controller;
  final String hint;
  final String? compactHint;
  final ValueChanged<String> onChanged;
  final FocusNode? focusNode;
  final ValueChanged<String>? onSubmitted;
  final bool autofocus;
  final VoidCallback? onEscape;

  @override
  State<MozeSearchField> createState() => _MozeSearchFieldState();
}

class _MozeSearchFieldState extends State<MozeSearchField> {
  FocusNode? _owned;
  FocusNode get _focus => widget.focusNode ?? (_owned ??= FocusNode());

  @override
  void dispose() {
    _owned?.dispose();
    super.dispose();
  }

  void _clear() {
    _focus.requestFocus();
    if (widget.controller.text.isEmpty) return;
    widget.controller.clear();
    widget.onChanged('');
  }

  KeyEventResult _key(FocusNode _, KeyEvent event) {
    if (event.logicalKey != LogicalKeyboardKey.escape ||
        event is! KeyDownEvent) {
      return KeyEventResult.ignored;
    }
    final value = widget.controller.value;
    // Leave the first Escape to the composing IME, not to a parent route.
    if (value.isComposingRangeValid && !value.composing.isCollapsed) {
      return KeyEventResult.skipRemainingHandlers;
    }
    if (widget.onEscape != null) {
      widget.onEscape!();
    } else if (value.text.isNotEmpty) {
      _clear();
    } else {
      return KeyEventResult.ignored;
    }
    return KeyEventResult.handled;
  }

  @override
  Widget build(BuildContext context) {
    return LayoutBuilder(builder:(context,pane)=>_field(context,
      widget.compactHint!=null && pane.maxWidth < MediaQuery.textScalerOf(context).scale(16)*12));
  }
  Widget _field(BuildContext context,bool compact){
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final target =
        theme.platform == TargetPlatform.macOS ? 44.0 : MozeStyle.touchTarget;
    // Same raised fill and pill as FlClash FilledInputTheme. The controller,
    // composition range and Escape routing belong to the caller.
    final border = AppShape.input.copyWith(
      borderRadius: AppRadius.full,
      borderSide: BorderSide.none,
    );
    return Focus(
      canRequestFocus: false,
      onKeyEvent: _key,
      child: TextField(
        controller: widget.controller,
        focusNode: _focus,
        autofocus: widget.autofocus,
        textInputAction: TextInputAction.search,
        onChanged: widget.onChanged,
        onSubmitted: widget.onSubmitted,
        style: (theme.platform == TargetPlatform.macOS
                ? AppTextStyle.subheadline
                : AppTextStyle.body)
            .of(context),
        decoration: InputDecoration(
          floatingLabelBehavior: FloatingLabelBehavior.never,
          hoverColor: Colors.transparent,
          hintText: compact ? null : widget.hint,
          hint: compact
              ? Text(widget.compactHint!,
                  semanticsLabel: widget.hint,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis)
              : null,
          hintMaxLines: 1,
          fillColor: context.raisedSurfaceLevel.colorOf(scheme),
          filled: true,
          border: border,
          enabledBorder: border,
          focusedBorder: border.copyWith(
              borderSide: BorderSide(color: scheme.primary, width: 2)),
          isDense: true,
          contentPadding: const EdgeInsets.symmetric(vertical: MozeStyle.gap),
          prefixIconColor: WidgetStateColor.resolveWith((states) =>
              states.contains(WidgetState.focused)
                  ? scheme.primary
                  : scheme.onSurfaceVariant),
          prefixIconConstraints:
              BoxConstraints(minWidth: target, minHeight: target),
          prefixIcon: const Center(
              widthFactor: 1,
              heightFactor: 1,
              child: AppIcon(Icons.search, size: MozeStyle.iconSize)),
          // Don't reserve a blank button when there is no query.
          suffixIconConstraints:
              BoxConstraints(maxWidth: target, maxHeight: target),
          suffixIcon: ValueListenableBuilder<TextEditingValue>(
            valueListenable: widget.controller,
            builder: (context, value, _) => value.text.isEmpty
                ? const SizedBox.shrink()
                : SizedBox.square(
                    dimension: target,
                    child: IconButton(
                      tooltip:
                          MaterialLocalizations.of(context).clearButtonTooltip,
                      onPressed: _clear,
                      icon:
                          const AppIcon(Icons.close, size: MozeStyle.iconSize),
                    ),
                  ),
          ),
        ),
      ),
    );
  }
}

/// A single destination in a settings index or selector. Null onTap permits
/// a read-only summary or an independent trailing switch; enabled=false also
/// disables that switch. Text is never forced to fit a fixed tile height.
class MozeSettingRow extends StatelessWidget {
  const MozeSettingRow({
    required this.title,
    this.icon,
    this.subtitle,
    this.onTap,
    this.selected = false,
    this.enabled = true,
    this.trailing,
    this.showChevron = true,
    this.focusNode,
    super.key,
  });

  final String title;
  final IconData? icon;
  final String? subtitle;
  final VoidCallback? onTap;
  final bool selected;
  final bool enabled;
  final Widget? trailing;
  final bool showChevron;
  final FocusNode? focusNode;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final desktop = theme.platform == TargetPlatform.macOS;
    final action = enabled ? onTap : null;
    final tint = !enabled
        ? theme.disabledColor
        : selected
            ? scheme.primary
            : scheme.onSurfaceVariant;
    // A check, not a tinted rectangle, marks a selected row. A supplied
    // switch, disclosure or other explicit action always keeps its place.
    final shape = AppShape.all(MozeStyle.corner(context.raisedSurfaceLevel));
    final accessory = trailing != null && !enabled
        ? Opacity(opacity: .38, child: trailing)
        : trailing;
    final end = accessory ??
        (selected || (showChevron && onTap != null)
            ? AppIcon(selected ? Icons.check : Icons.chevron_right,
                size: MozeStyle.iconSize, color: tint)
            : null);
    final text = Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      mainAxisSize: MainAxisSize.min,
      children: [
        Text(title,
            style: (desktop ? AppTextStyle.subheadline : AppTextStyle.body)
                .of(context, emphasized: selected)
                .copyWith(
                  color: enabled ? scheme.onSurface : theme.disabledColor,
                )),
        if (subtitle?.isNotEmpty == true) ...[
          const SizedBox(height: 2),
          Text(subtitle!,
              style: MozeStyle.metadata(context).copyWith(
                color: enabled ? scheme.onSurfaceVariant : theme.disabledColor,
              )),
        ],
      ],
    );
    return Semantics(
      selected: selected ? true : null,
      enabled: enabled && onTap == null ? null : enabled,
      button: onTap == null ? null : true,
      child: ExcludeFocus(
        excluding: !enabled,
        child: IgnorePointer(
          ignoring: !enabled,
          child: ElasticPress(
            enabled: action != null && !desktop,
            scale: .988,
            child: FocusRing(
              shape: shape,
              child: Material(
                color: Colors.transparent,
                shape: shape,
                child: InkWell(
                  customBorder: shape,
                  focusNode: focusNode,
                  focusColor: scheme.primary.withValues(alpha: .16),
                  hoverColor: scheme.onSurface.withValues(alpha: .06),
                  onTap: action,
                  child: Container(
                    constraints: BoxConstraints(
                        minHeight: desktop ? 44 : MozeStyle.touchTarget),
                    padding: EdgeInsets.symmetric(
                        horizontal: MozeStyle.inset,
                        vertical: desktop ? 6 : 10),
                    child: LayoutBuilder(
                      builder: (context, bounds) {
                        final stack = trailing != null &&
                            trailing is! RotationTransition &&
                            trailing is! AppIcon &&
                            (bounds.maxWidth < 210 ||
                                (bounds.maxWidth < 340 &&
                                    MediaQuery.textScalerOf(context).scale(14) >
                                        20));
                        return Row(
                          children: [
                            if (icon != null && bounds.maxWidth >= 130) ...[
                              AppIcon(icon!, listLeading:true,
                                  size: MozeStyle.iconSize, color: tint),
                              const SizedBox(width: MozeStyle.inset),
                            ],
                            Expanded(
                              child: stack
                                  ? Column(
                                      crossAxisAlignment:
                                          CrossAxisAlignment.start,
                                      mainAxisSize: MainAxisSize.min,
                                      children: [
                                        text,
                                        const SizedBox(height: 4),
                                        accessory!
                                      ],
                                    )
                                  : text,
                            ),
                            if (end != null && !stack) ...[
                              const SizedBox(width: MozeStyle.gap),
                              ConstrainedBox(
                                constraints: BoxConstraints(
                                    maxWidth: bounds.maxWidth * .4),
                                child: end,
                              ),
                            ],
                          ],
                        );
                      },
                    ),
                  ),
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}

/// An advanced section is controlled by its owner, so search can open it
/// directly. The arrow and content share the same reversible phase.
class MozeDisclosureRow extends StatelessWidget {
  const MozeDisclosureRow({
    required this.title,
    required this.expanded,
    required this.onChanged,
    required this.child,
    this.icon,
    this.subtitle,
    this.maintainState = false,
    super.key,
  });

  final String title;
  final bool expanded;
  final ValueChanged<bool> onChanged;
  final Widget child;
  final IconData? icon;
  final String? subtitle;
  final bool maintainState;

  @override
  Widget build(BuildContext context) {
    return MozeDisclosure(
      expanded: expanded,
      maintainState: maintainState,
      headerBuilder: (context, phase) => Semantics(
        expanded: expanded,
        child: MozeSettingRow(
          title: title,
          icon: icon,
          subtitle: subtitle,
          onTap: () => onChanged(!expanded),
          trailing: RotationTransition(
            turns: Tween<double>(begin: -.25, end: 0).animate(phase),
            child: const AppIcon(Icons.expand_more, size: MozeStyle.iconSize),
          ),
        ),
      ),
      child: child,
    );
  }
}
