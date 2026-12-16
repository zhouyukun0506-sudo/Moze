// Replacement regression based on the historical test topic, not recovered source.
import 'package:flutter_test/flutter_test.dart';
import 'package:openmausbot_flutter/widgets/moze_chat_inbox.dart';

void main() {
  testWidgets('Inbox timestamps handle invalid dates and midnight', (t) async {
    String at(Object? v) =>
        mozeInboxTime(v, DateTime(2026, 12, 14, 0, 1), (e, z) => e);
    for (final v in [null, -1, 0, double.nan, double.infinity]) {
      expect(at(v), isEmpty);
    }
    expect(
        at(DateTime(2026, 12, 13, 23, 59).millisecondsSinceEpoch).toLowerCase(),
        contains('yesterday'));
  });
}
