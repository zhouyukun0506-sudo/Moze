import 'package:material_ui/material_ui.dart';

import 'moze_remote_visual_scope.dart';

/// Preserve the framework's native inertia, reverse-list direction and
/// ScrollPosition (especially the chat reading anchor). Flutter's standard
/// Android stretch inserts and removes its clip at zero: shadows may pop out
/// for one frame on short panes. Hold one viewport clip across the gesture,
/// and keep the platform's interruptible spring inside that same boundary.
class MozeScrollBehavior extends MaterialScrollBehavior {
  const MozeScrollBehavior();

  @override
  Widget buildOverscrollIndicator(
      BuildContext context, Widget child, ScrollableDetails details) {
    if (getPlatform(context) != TargetPlatform.android ||
        MozeRemoteVisualScope.active(context)) {
      return super.buildOverscrollIndicator(context, child, details);
    }
    if (axisDirectionToAxis(details.direction) == Axis.horizontal) {
      // Do not stretch horizontal terminal text, tab strips or IME fields.
      return child;
    }
    final reduced = MediaQuery.disableAnimationsOf(context);
    return ClipRect(
      clipBehavior: details.decorationClipBehavior ?? Clip.hardEdge,
      child: StretchingOverscrollIndicator(
        axisDirection: details.direction,
        clipBehavior: Clip.none,
        notificationPredicate: (event) =>
            !reduced &&
            event.depth == 0 &&
            event.metrics.viewportDimension > 0 &&
            event.metrics.viewportDimension.isFinite,
        child: child,
      ),
    );
  }
}
