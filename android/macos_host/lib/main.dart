import 'package:openmausbot_flutter/main.dart' as shared;
import 'package:openmausbot_flutter/widgets/moze_desktop_tools.dart' as desktop;

Future<void> main() => shared.main();

// macOS FlutterEngine.run(withEntrypoint:) resolves the host library only.
@pragma('vm:entry-point')
Future<void> mozeDetachedMain() => desktop.runMozeDetachedWindow();
