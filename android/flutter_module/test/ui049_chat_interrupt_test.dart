// Replacement regression based on the historical test topic, not recovered source.
import 'package:flutter_test/flutter_test.dart';
import 'package:openmausbot_flutter/widgets/moze_product_motion.dart';

void main() {
  testWidgets('Reopening during dismissal cancels stale close', (t) async {
    final m = MozePanelMotion(vsync: const TestVSync());
    addTearDown(m.dispose);
    m.open(reduced: true);
    final old = m.close(reduced: false, commit: false);
    await t.pump();
    await t.pump(const Duration(milliseconds: 40));
    m.open(reduced: false);
    await t.pumpAndSettle();
    expect(await old, isFalse);
    expect(m.value, 1);
  });
}
