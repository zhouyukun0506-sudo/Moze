import 'package:flutter/foundation.dart';
// Resizing a Mac must not swap in the phone Navigator or dispose an active chat.
bool usesMozeDesktop(double width) =>
    defaultTargetPlatform == TargetPlatform.macOS || width >= 840;

