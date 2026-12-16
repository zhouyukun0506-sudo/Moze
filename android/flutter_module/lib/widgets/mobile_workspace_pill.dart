import 'package:fl_clash/ui/shape.dart';
import 'package:fl_clash/ui/typography.dart';
import 'package:material_ui/material_ui.dart';

import '../app_icon.dart';
import '../core/moze_bridge.dart';
import 'mobile_chrome.dart';
import 'moze_primitives.dart';

/// The app bar already reserves the actions' width. Collapse the leading
/// artwork first, never the connection status or the workspace hit target.
class MozeMobileWorkspacePill extends StatelessWidget {
  const MozeMobileWorkspacePill({
    required this.label,
    required this.hasTarget,
    required this.online,
    required this.onTap,
    super.key,
  });
  final String label;
  final bool hasTarget;
  final bool online;
  final VoidCallback? onTap;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final status = online
        ? mozeT(context, 'Online', '在线')
        : mozeT(context, 'Unavailable', '暂不可用');
    final description = hasTarget ? '$label · $status' : label;
    final scaler = MediaQuery.textScalerOf(context);
    final large = scaler.scale(16) >= 24;
    return Tooltip(
      message: description,
      excludeFromSemantics: true,
      child: Semantics(
        label: description,
        button: onTap != null,
        onTap: onTap,
        excludeSemantics: true,
        child: ElasticPress(
          enabled: onTap != null,
          child: MozeMobileControl(
            child: InkWell(
              key: const ValueKey('workspace-switcher'),
              onTap: onTap,
              customBorder: AppShape.full,
              child: ConstrainedBox(
                constraints: const BoxConstraints(minHeight: 44, minWidth: 44),
                child: LayoutBuilder(builder: (context, box) {
                  final tight = box.maxWidth < 194 || large;
                  final face =
                      tight ? AppTextStyle.subheadline : AppTextStyle.callout;
                  // An AppBar clamps its title scale and can pass unbounded
                  // height. Reserve the text first; the logo and then the
                  // disclosure glyph yield before a local name is truncated.
                  final titleWidth = hasTarget
                      ? scaler.scale(face.size) * 2
                      : scaler.scale(face.size) * label.characters.length;
                  final inset = (tight ? 9.0 : 12.0) + (onTap == null ? 12 : 8);
                  final spare =
                      box.maxWidth - inset - titleWidth - (hasTarget ? 22 : 0);
                  final showChevron = onTap != null && spare >= 20;
                  final showMark = (!hasTarget || !tight) &&
                      spare >= (tight ? 24 : 30) + (showChevron ? 20 : 0);
                  final toolbarHeight = box.hasBoundedHeight
                      ? box.maxHeight
                      : context
                              .findAncestorWidgetOfExactType<AppBar>()
                              ?.toolbarHeight ??
                          AppBarTheme.of(context).toolbarHeight ??
                          kToolbarHeight;
                  final twoLines = (spare < 0 ||
                          toolbarHeight > kToolbarHeight) &&
                      toolbarHeight >=
                          (scaler.scale(face.size) * face.leading / face.size)
                                      .ceil() *
                                  2 +
                              8;
                  return Padding(
                    padding: EdgeInsetsDirectional.fromSTEB(
                      tight ? 9 : 12,
                      4,
                      onTap == null ? 12 : 8,
                      4,
                    ),
                    child: Row(mainAxisSize: MainAxisSize.min, children: [
                      if (showMark) ...[
                        MozeMark(size: tight ? 18 : 22),
                        SizedBox(width: tight ? 6 : 8),
                      ],
                      if (hasTarget && box.maxWidth >= 44) ...[
                        Icon(
                          online ? Icons.check_circle_outline : Icons.wifi_off,
                          key: const ValueKey('selected-computer-status'),
                          size: 16,
                          color:
                              online ? scheme.primary : scheme.onSurfaceVariant,
                        ),
                        const SizedBox(width: 6),
                      ],
                      Flexible(
                        child: Text(
                          label,
                          maxLines: twoLines ? 2 : 1,
                          softWrap: twoLines,
                          overflow: TextOverflow.ellipsis,
                          style: face
                              .of(context, emphasized: true)
                              .copyWith(color: scheme.onSurface),
                        ),
                      ),
                      if (showChevron) ...[
                        const SizedBox(width: 4),
                        AppIcon(Icons.unfold_more,
                            size: 16, color: scheme.onSurfaceVariant),
                      ],
                    ]),
                  );
                }),
              ),
            ),
          ),
        ),
      ),
    );
  }
}
