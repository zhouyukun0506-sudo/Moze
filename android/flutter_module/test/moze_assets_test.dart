import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:openmausbot_flutter/moze_assets.dart';

class _PackagedAssets extends CachingAssetBundle {
  _PackagedAssets(this.prefix);

  final String prefix;

  @override
  Future<ByteData> load(String key) async {
    expect(key, 'AssetManifest.bin');
    return const StandardMessageCodec().encodeMessage({
      for (final path in [
        'assets/brand/moze_logo.svg',
        'assets/icons/home.svg',
        'assets/data/mascots.json',
      ])
        '$prefix$path': <Object>[],
    })!;
  }
}

void main() {
  test('resolves branding, icons and mascot catalog for both hosts', () async {
    for (final prefix in ['packages/openmausbot_flutter/', '']) {
      await MozeAssets.initialize(_PackagedAssets(prefix));
      for (final path in [
        'assets/brand/moze_logo.svg',
        'assets/icons/home.svg',
        'assets/data/mascots.json',
      ]) {
        expect(MozeAssets.key(path), '$prefix$path');
      }
    }
  });

  test('offline SVGs use clean symmetrical paths without transforms', () {
    for (final path in [
      'assets/icons/link-off.svg',
      'assets/icons/cloud-off.svg',
      'assets/icons/wifi-off.svg',
    ]) {
      final svg = File(path).readAsStringSync();
      expect(svg, contains('<svg'));
      expect(svg, isNot(contains('transform=')));
    }
  });
}
