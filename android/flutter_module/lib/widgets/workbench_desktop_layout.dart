import 'package:fl_clash/ui/shape.dart';
import 'package:fl_clash/ui/surface.dart';
import 'package:fl_clash/ui/typography.dart';
import '../app_icon.dart';
import 'moze_product_components.dart';
import 'package:material_ui/material_ui.dart';

/// Present only a task supplied by the current, filtered list. No implicit
/// selection: loading a detail may also change the caller's navigation state.
class WorkbenchDesktopOverview extends StatelessWidget {
  const WorkbenchDesktopOverview({
    super.key,
    required this.title,
    required this.hint,
    this.taskTitle,
    this.taskMeta,
    this.onOpen,
    this.onSearch,
  });

  final String title, hint;
  final String? taskTitle, taskMeta;
  final VoidCallback? onOpen, onSearch;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    final caption = AppTextStyle.subheadline.of(context).copyWith(
          color: colors.onSurfaceVariant,
        );
    final task = taskTitle?.trim();
    final meta = taskMeta?.trim();
    return Align(
      alignment: const Alignment(0, -.22),
      child: SingleChildScrollView(
        primary: false,
        padding: const EdgeInsets.all(20),
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 388),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Semantics(
                header: true,
                child: Text(title,
                    style: AppTextStyle.title3.of(context, emphasized: true)),
              ),
              if (task != null && task.isNotEmpty && onOpen != null) ...[
                const SizedBox(height: 12),
                Material(
                  color: SurfaceLevel.block.colorOf(colors),
                  shape: AppShape.md,
                  child: InkWell(
                    key: const ValueKey('work-overview-open'),
                    customBorder: AppShape.md,
                    hoverColor: colors.onSurface.withValues(alpha: .045),
                    focusColor: colors.primary.withValues(alpha: .14),
                    onTap: onOpen,
                    child: Padding(
                      padding: const EdgeInsets.symmetric(
                          horizontal: 14, vertical: 12),
                      child: Row(children: [
                        Expanded(
                          child: Text.rich(
                            TextSpan(
                              text: task,
                              children: [
                                if (meta != null && meta.isNotEmpty)
                                  TextSpan(text: '\n$meta', style: caption),
                              ],
                            ),
                            maxLines: 4,
                            overflow: TextOverflow.ellipsis,
                            style: MozeStyle.title(context),
                          ),
                        ),
                        const SizedBox(width: 12),
                        AppIcon(Icons.chevron_right,
                            size: 20, color: colors.onSurfaceVariant),
                      ]),
                    ),
                  ),
                ),
              ],
              const SizedBox(height: 8),
              Row(children: [
                Expanded(child: Text(hint, style: caption)),
                if (onSearch != null) ...[
                  const SizedBox(width: 8),
                  TextButton.icon(
                    key: const ValueKey('work-overview-search'),
                    onPressed: onSearch,
                    icon: const AppIcon(Icons.search, size: 17),
                    label: const Text('⌘F'),
                  ),
                ],
              ]),
            ],
          ),
        ),
      ),
    );
  }
}

/// Keep the action rail adjacent to the activity, without a nested scroll area
/// or eagerly laying out a hundred records. A single viewport survives resize.
class WorkbenchDesktopBody extends StatelessWidget {
  const WorkbenchDesktopBody({
    super.key,
    this.header = const [],
    required this.content,
    required this.tools,
  });

  final List<Widget> header, content, tools;

  @override
  Widget build(BuildContext context) {
    final border = BorderSide(
        color: Theme.of(context).colorScheme.onSurface.withValues(alpha: .11),
        width: 0);
    final scale = MediaQuery.textScalerOf(context).scale(14) / 14;
    return LayoutBuilder(builder: (context, box) {
      final split = tools.isNotEmpty &&
          content.isNotEmpty &&
          box.maxWidth >= 716 &&
          scale <= 1.25;
      final inset = box.maxWidth >= 640 ? 20.0 : 16.0;
      final activity = SliverList.list(children: content);
      return CustomScrollView(
        primary: false,
        physics: const AlwaysScrollableScrollPhysics(),
        slivers: [
          SliverPadding(
            padding: EdgeInsets.fromLTRB(inset, 12, inset, 24),
            sliver: SliverMainAxisGroup(slivers: [
              if (header.isNotEmpty) SliverList.list(children: header),
              if (split)
                SliverCrossAxisGroup(slivers: [
                  SliverCrossAxisExpanded(flex: 1, sliver: activity),
                  SliverConstrainedCrossAxis(
                    maxExtent: 248,
                    sliver: SliverToBoxAdapter(
                      child: Padding(
                        padding: const EdgeInsetsDirectional.only(start: 16),
                        child: Container(
                          key: const ValueKey('work-detail-inspector'),
                          decoration: BoxDecoration(
                            border: BorderDirectional(start: border),
                          ),
                          padding: const EdgeInsetsDirectional.only(start: 16),
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.stretch,
                            children: tools,
                          ),
                        ),
                      ),
                    ),
                  ),
                ])
              else ...[
                activity,
                if (tools.isNotEmpty)
                  SliverList.list(children: [
                    if (content.isNotEmpty)
                      Divider(height: 28, color: border.color),
                    ...tools,
                  ]),
              ],
            ]),
          ),
        ],
      );
    });
  }
}

/// A desktop action is sized by its label. Wrapping keeps enlarged text and
/// the secondary action usable even when a pane contracts mid-interaction.
class WorkbenchDesktopFooter extends StatelessWidget {
  const WorkbenchDesktopFooter({
    super.key,
    required this.label,
    required this.onPressed,
    this.secondary,
  });

  final String label;
  final VoidCallback? onPressed;
  final Widget? secondary;

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    final scale = MediaQuery.textScalerOf(context).scale(14) / 14;
    return DecoratedBox(
      decoration: BoxDecoration(
          color: SurfaceLevel.card.colorOf(colors),
          border: Border(
              top: BorderSide(
                  color: colors.onSurface.withValues(alpha: .11), width: 0))),
      child: SafeArea(
        top: false,
        minimum: const EdgeInsets.symmetric(horizontal: 18, vertical: 10),
        child: Wrap(
          alignment: WrapAlignment.end,
          crossAxisAlignment: WrapCrossAlignment.center,
          spacing: 8,
          runSpacing: 6,
          children: [
            if (secondary != null) secondary!,
            FilledButton(
              key: const ValueKey('work-detail-primary'),
              onPressed: onPressed,
              style: FilledButton.styleFrom(
                visualDensity: VisualDensity.standard,
                tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                minimumSize: const Size(112, 36),
                maximumSize: Size(176 * scale.clamp(1.0, 2.0), double.infinity),
                padding:
                    const EdgeInsets.symmetric(horizontal: 14, vertical: 7),
                shape: AppShape.full,
              ),
              child: Text(label, textAlign: TextAlign.center),
            ),
          ],
        ),
      ),
    );
  }
}
