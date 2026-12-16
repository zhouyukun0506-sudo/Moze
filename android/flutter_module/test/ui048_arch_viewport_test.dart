// Replacement regression based on the historical test topic, not recovered source.
import 'package:flutter/foundation.dart' show debugDefaultTargetPlatformOverride;
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:openmausbot_flutter/core/workspace_viewport.dart';

void main() {
  testWidgets('Phone split threshold and narrow desktop', (t) async {
    debugDefaultTargetPlatformOverride = TargetPlatform.android;
    try {
      expect(usesMozeDesktop(839), isFalse);
      expect(usesMozeDesktop(840), isTrue);
      debugDefaultTargetPlatformOverride = TargetPlatform.macOS;
      expect(usesMozeDesktop(320), isTrue);
    } finally {
      debugDefaultTargetPlatformOverride = null;
    }
  });
}
