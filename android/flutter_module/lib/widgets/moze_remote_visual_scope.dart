import 'package:flutter/widgets.dart';

/// Explicit 406 visual fallback while remote-specific ergonomics stay frozen.
class MozeRemoteVisualScope extends InheritedTheme {
  const MozeRemoteVisualScope({super.key, required super.child});

  static bool active(BuildContext context) =>
      context.dependOnInheritedWidgetOfExactType<MozeRemoteVisualScope>() !=
      null;

  @override
  Widget wrap(BuildContext context, Widget child) =>
      MozeRemoteVisualScope(child: child);

  @override
  bool updateShouldNotify(MozeRemoteVisualScope oldWidget) => false;
}

// Captured once at predictive-gesture start. While any remote view remains
// mounted we conservatively keep 406 preview behavior, including on sheets
// composed above the remote viewport.
abstract final class MozeRemoteVisualActivity {
  static int _mounted = 0;
  static bool get isMounted => _mounted > 0;
  static void enter() => _mounted++;
  static void leave() {
    assert(_mounted > 0);
    if (_mounted > 0) _mounted--;
  }
}
