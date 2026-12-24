import 'package:flutter_test/flutter_test.dart';
import 'package:openmausbot_flutter/core/build_identity.dart';

void main() {
  test('build identity includes full commit and short commit line when valid', () {
    const sha = 'c9b2fb5123456789abcdef0123456789abcdef01';
    final info = <String, Object?>{
      'appVersion': '0.8.4',
      'versionCode': 804,
      'channel': 'app.moze.macos',
      'binarySha256': 'a' * 64,
      'runtimeEntrySha256': 'b' * 64,
      'sourceCommit': sha,
    };
    final summary = formatMozeBuildIdentitySummary(info, platformLabel: 'macOS');
    expect(summary, contains('Moze 0.8.4 (804) · macOS'));
    expect(summary, contains('commit: $sha'));
    expect(mozeShortBuildIdentityLine(info), contains('commit ${sha.substring(0, 12)}'));
  });

  test('build identity omits or redacts non-commit strings', () {
    final info = <String, Object?>{
      'appVersion': '0.8.4',
      'versionCode': 804,
      'channel': 'app.moze.android',
      'sourceCommit': '/Users/alice/secret-repo/.git',
    };
    expect(formatMozeBuildIdentitySummary(info), isNot(contains('commit:')));
    expect(mozeShortBuildIdentityLine(info), isNot(contains('commit')));
  });
}
