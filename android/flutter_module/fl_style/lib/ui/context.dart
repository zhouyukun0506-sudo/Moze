import 'package:material_ui/material_ui.dart';

extension LabUi on BuildContext {
  ColorScheme get colorScheme => Theme.of(this).colorScheme;
  bool get disableAnimations => MediaQuery.disableAnimationsOf(this);
  Duration motionDuration(Duration duration) =>
      disableAnimations ? Duration.zero : duration;
}
