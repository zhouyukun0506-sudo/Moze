import 'package:material_ui/material_ui.dart';

import 'app_icon.dart';

typedef AvatarPress = Widget Function(Widget child);

class AvatarChoice {
  const AvatarChoice({
    required this.label,
    required this.art,
    required this.selected,
    required this.onSelected,
  });

  final String label;
  final Widget art;
  final bool selected;
  final VoidCallback onSelected;
}

/// A single editor surface with visual selectors and a separate photo route.
class AvatarEditorPanel extends StatelessWidget {
  const AvatarEditorPanel({
    required this.botName,
    required this.preview,
    required this.photoMode,
    required this.onModeChanged,
    required this.onReset,
    required this.onSave,
    required this.onCustomColor,
    required this.expressions,
    required this.shapes,
    required this.colors,
    required this.finishes,
    required this.photoControls,
    required this.press,
    this.saving = false,
    super.key,
  });

  final String botName;
  final Widget preview;
  final bool photoMode;
  final ValueChanged<bool> onModeChanged;
  final VoidCallback onReset;
  final VoidCallback onSave;
  final VoidCallback onCustomColor;
  final List<AvatarChoice> expressions;
  final List<AvatarChoice> shapes;
  final List<AvatarChoice> colors;
  final Widget finishes;
  final Widget photoControls;
  final AvatarPress press;
  final bool saving;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final columns = MediaQuery.sizeOf(context).width >= 340 ? 5 : 4;
    return Scaffold(
      appBar: AppBar(
        title: Text(_label(context, 'Avatar', '头像')),
        actions: [
          press(IconButton(
            tooltip: _label(context, 'Reset appearance', '重置头像'),
            onPressed: saving ? null : onReset,
            icon: const AppIcon(Icons.restart_alt),
          )),
          Padding(
            padding: const EdgeInsetsDirectional.only(start: 4, end: 16),
            child: press(FilledButton.tonal(
              onPressed: saving ? null : onSave,
              child: Text(_label(context, 'Save', '保存')),
            )),
          ),
        ],
      ),
      body: SafeArea(
        top: false,
        child: LayoutBuilder(
          builder: (context, constraints) {
            final gutter = constraints.maxWidth >= 460 ? 24.0 : 16.0;
            final wide = constraints.maxWidth >= 600;
            return SingleChildScrollView(
              padding: EdgeInsets.fromLTRB(gutter, 12, gutter, 24),
              child: Align(
                alignment: Alignment.topCenter,
                child: ConstrainedBox(
                  constraints: BoxConstraints(maxWidth: wide ? 720 : 500),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      Material(
                        color: scheme.surfaceContainerLow,
                        shape: const RoundedSuperellipseBorder(
                          borderRadius: BorderRadius.all(Radius.circular(24)),
                        ),
                        clipBehavior: Clip.antiAlias,
                        child: Padding(
                          padding: const EdgeInsets.fromLTRB(16, 16, 16, 8),
                          child: LayoutBuilder(
                            builder: (context, header) {
                              final previewPane = _PreviewPane(
                                botName: botName,
                                preview: preview,
                                photoMode: photoMode,
                                saving: saving,
                                onModeChanged: onModeChanged,
                                press: press,
                              );
                              if (header.maxWidth < 520 || photoMode) {
                                return Column(
                                  crossAxisAlignment:
                                      CrossAxisAlignment.stretch,
                                  children: [
                                    previewPane,
                                    if (!photoMode) ...[
                                      const Divider(height: 24),
                                      finishes,
                                    ],
                                  ],
                                );
                              }
                              return Row(
                                crossAxisAlignment: CrossAxisAlignment.start,
                                children: [
                                  SizedBox(width: 224, child: previewPane),
                                  const SizedBox(width: 20),
                                  Expanded(child: finishes),
                                ],
                              );
                            },
                          ),
                        ),
                      ),
                      const SizedBox(height: 14),
                      if (photoMode)
                        Material(
                          color: scheme.surfaceContainerLow,
                          shape: const RoundedSuperellipseBorder(
                            borderRadius: BorderRadius.all(Radius.circular(24)),
                          ),
                          clipBehavior: Clip.antiAlias,
                          child: Padding(
                            padding: const EdgeInsets.all(16),
                            child: photoControls,
                          ),
                        )
                      else
                        Material(
                          color: scheme.surfaceContainerLow,
                          shape: const RoundedSuperellipseBorder(
                            borderRadius: BorderRadius.all(Radius.circular(24)),
                          ),
                          clipBehavior: Clip.antiAlias,
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.stretch,
                            children: [
                              _PaletteSection(
                                title: _label(context, 'Expression', '表情'),
                                choices: expressions,
                                columns: columns,
                                press: press,
                              ),
                              const _PaletteDivider(),
                              _PaletteSection(
                                title: _label(context, 'Shape', '轮廓'),
                                choices: shapes,
                                columns: columns,
                                press: press,
                              ),
                              const _PaletteDivider(),
                              _PaletteSection(
                                title: _label(context, 'Color', '身体颜色'),
                                choices: colors,
                                columns:
                                    constraints.maxWidth >= 340 ? 6 : 5,
                                press: press,
                                action: IconButton(
                                  tooltip: _label(
                                    context,
                                    'Custom body color',
                                    '自定义身体颜色',
                                  ),
                                  onPressed: saving ? null : onCustomColor,
                                  icon: const AppIcon(
                                    Icons.colorize,
                                    size: 18,
                                  ),
                                ),
                              ),
                            ],
                          ),
                        ),
                    ],
                  ),
                ),
              ),
            );
          },
        ),
      ),
    );
  }
}

class _PreviewPane extends StatelessWidget {
  const _PreviewPane({
    required this.botName,
    required this.preview,
    required this.photoMode,
    required this.saving,
    required this.onModeChanged,
    required this.press,
  });

  final String botName;
  final Widget preview;
  final bool photoMode;
  final bool saving;
  final ValueChanged<bool> onModeChanged;
  final AvatarPress press;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Row(
          children: [
            SizedBox.square(
              dimension: 84,
              child: Center(child: preview),
            ),
            const SizedBox(width: 16),
            Expanded(
              child: Text(
                botName,
                style: theme.textTheme.titleMedium,
                maxLines: 2,
                overflow: TextOverflow.ellipsis,
              ),
            ),
          ],
        ),
        const SizedBox(height: 14),
        SegmentedButton<bool>(
          showSelectedIcon: false,
          segments: [
            ButtonSegment(
              value: false,
              label: Text(_label(context, 'Mascot', '组合形象')),
              icon: const AppIcon(Icons.smart_toy_outlined),
            ),
            ButtonSegment(
              value: true,
              label: Text(_label(context, 'Photo', '自选图片')),
              icon: const AppIcon(Icons.image_outlined),
            ),
          ],
          selected: {photoMode},
          onSelectionChanged:
              saving ? null : (selection) => onModeChanged(selection.single),
        ),
      ],
    );
  }
}

class _PaletteSection extends StatelessWidget {
  const _PaletteSection({
    required this.title,
    required this.choices,
    required this.columns,
    required this.press,
    this.action,
  });

  final String title;
  final List<AvatarChoice> choices;
  final int columns;
  final AvatarPress press;
  final Widget? action;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    String? selected;
    for (final choice in choices) {
      if (choice.selected) {
        selected = choice.label;
        break;
      }
    }
    return Padding(
      padding: const EdgeInsets.fromLTRB(12, 11, 12, 12),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Padding(
            padding: const EdgeInsetsDirectional.only(start: 4),
            child: Row(
              children: [
                Text(title, style: theme.textTheme.titleSmall),
                const SizedBox(width: 8),
                Expanded(
                  child: Text(
                    selected ?? '',
                    textAlign: TextAlign.end,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: theme.textTheme.labelMedium?.copyWith(
                      color: scheme.onSurfaceVariant,
                    ),
                  ),
                ),
                if (action != null) ...[
                  const SizedBox(width: 4),
                  press(action!),
                ],
              ],
            ),
          ),
          const SizedBox(height: 5),
          LayoutBuilder(
            builder: (context, constraints) {
              const gap = 4.0;
              final extent =
                  (constraints.maxWidth - (columns - 1) * gap) / columns;
              final height = extent.clamp(46.0, 55.0).toDouble();
              return Wrap(
                spacing: gap,
                runSpacing: gap,
                children: [
                  for (final choice in choices)
                    SizedBox(
                      width: extent,
                      height: height,
                      child: press(_OptionTile(choice: choice)),
                    ),
                ],
              );
            },
          ),
        ],
      ),
    );
  }
}

class _OptionTile extends StatelessWidget {
  const _OptionTile({required this.choice});
  final AvatarChoice choice;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final shape = RoundedSuperellipseBorder(
      borderRadius: const BorderRadius.all(Radius.circular(13)),
      side: BorderSide(
        color: choice.selected ? scheme.outline : Colors.transparent,
        width: .85,
      ),
    );
    return Semantics(
      label: choice.label,
      selected: choice.selected,
      button: true,
      child: Tooltip(
        message: choice.label,
        excludeFromSemantics: true,
        child: Material(
          color: choice.selected
              ? scheme.surfaceContainerHigh
              : Colors.transparent,
          shape: shape,
          clipBehavior: Clip.antiAlias,
          child: InkWell(
            customBorder: shape,
            onTap: choice.onSelected,
            child: Center(child: ExcludeSemantics(child: choice.art)),
          ),
        ),
      ),
    );
  }
}

class _PaletteDivider extends StatelessWidget {
  const _PaletteDivider();

  @override
  Widget build(BuildContext context) => Padding(
        padding: const EdgeInsets.symmetric(horizontal: 16),
        child: Divider(
            height: 1, color: Theme.of(context).colorScheme.outlineVariant),
      );
}

String _label(BuildContext context, String en, String zh) =>
    Localizations.localeOf(context).languageCode == 'zh' ? zh : en;
