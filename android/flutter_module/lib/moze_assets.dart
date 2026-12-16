import 'package:flutter/services.dart';

class MozeAssets {
  static const _packagePrefix = 'packages/openmausbot_flutter/';
  static const _brandMark = 'assets/brand/moze_logo.svg';
  static String _prefix = '';

  // Android builds the module as the root package. The Mac runner includes
  // the same module as a dependency, so Flutter prefixes its asset keys.
  static Future<void> initialize(AssetBundle bundle) async {
    final manifest = await AssetManifest.loadFromAssetBundle(bundle);
    final keys = manifest.listAssets();
    _prefix = !keys.contains(_brandMark) &&
            keys.contains('$_packagePrefix$_brandMark')
        ? _packagePrefix
        : '';
  }

  static String key(String path) => '$_prefix$path';
}
