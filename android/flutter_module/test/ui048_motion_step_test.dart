// Replacement regression based on the historical test topic, not recovered source.
import 'package:flutter_test/flutter_test.dart';
import 'package:openmausbot_flutter/widgets/moze_product_motion.dart';

void main() {
  testWidgets('Reduced motion commits at most once', (t) async {
    final m = MozePanelMotion(vsync: const TestVSync());
    addTearDown(m.dispose);
    m.open(reduced: true);
    expect(await m.close(reduced: true, commit: true), isTrue);
    expect(await m.close(reduced: true, commit: true), isFalse);
    expect(m.value, 0);
  });
}
