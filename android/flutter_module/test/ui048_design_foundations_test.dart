// Replacement regression based on the historical test topic, not recovered source.
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:openmausbot_flutter/design_system/moze_style.dart';

void main() {
  testWidgets('Platform touch sizes', (t) async {
    expect(MozeStyle.controlTarget(TargetPlatform.android),
        greaterThanOrEqualTo(48));
    expect(MozeStyle.controlTarget(TargetPlatform.macOS), 44);
  });
}
