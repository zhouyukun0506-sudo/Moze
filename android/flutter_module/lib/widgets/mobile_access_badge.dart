import 'package:fl_clash/ui/shape.dart';
import 'package:fl_clash/ui/surface.dart';
import 'package:material_ui/material_ui.dart';

import 'moze_product_components.dart';

/// The text and glyph carry the state even in monochrome. The tint is only
/// reinforcement; a waiting or unknown connection is never shown as active.
class MozeAccessBadge extends StatelessWidget {
  const MozeAccessBadge(this.label,
      {required this.icon, required this.tone, super.key});
  final String label;
  final IconData icon;
  final MozeTone tone;
  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final layer = context.raisedSurfaceLevel;
    return Align(
      alignment: AlignmentDirectional.centerStart,
      heightFactor: 1,
      child: DecoratedBox(
        decoration: ShapeDecoration(
          shape: AppShape.md,
          color: layer.colorOf(scheme),
        ),
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 9, vertical: 5),
          child: MozeStatusLabel(label, icon: icon, tone: tone),
        ),
      ),
    );
  }
}
