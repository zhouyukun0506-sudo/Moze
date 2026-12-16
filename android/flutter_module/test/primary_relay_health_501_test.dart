import 'package:flutter_test/flutter_test.dart';
import 'package:openmausbot_flutter/primary_core.dart';

void main() {
  test('only a fresh exact-device relay response advertises phone online', () {
    expect(primaryPhoneRelayHealth('a', {'v': 1, 'deviceId': 'a', 'connected': true}),
        PrimaryHealth.connected);
    for (final stale in [
      null,
      {'v': 1, 'deviceId': 'b', 'connected': true},
      {'v': 1, 'deviceId': 'a', 'connected': false, 'lastSeenAt': 123000},
      {'v': '1', 'deviceId': 'a', 'connected': true},
      {'deviceId': 'a', 'paired': true, 'lastSeenAt': 123000},
    ]) {
      expect(primaryPhoneRelayHealth('a', stale), PrimaryHealth.offline);
    }
    expect(primaryPhoneRelayHealth('a', {'v': 1, 'deviceId': 'a', 'paired': false}),
        PrimaryHealth.unpaired);
    expect(primaryPhoneRelayHealth('a', {'v': 2, 'deviceId': 'a', 'connected': true}),
        PrimaryHealth.incompatible);
    expect(primaryPhoneRelayHealth('../a', {'v': 1, 'deviceId': '../a', 'connected': true}),
        PrimaryHealth.offline);
  });
}
