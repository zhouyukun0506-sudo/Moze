// Replacement regression based on the historical test topic, not recovered source.
import 'package:flutter_test/flutter_test.dart';
import 'package:openmausbot_flutter/widgets/chat_markdown.dart';

void main() {
  testWidgets('Unsafe and punctuated chat links', (t) async {
    expect(normalizeExternalUrl('javascript:alert(1)'), isNull);
    expect(normalizeExternalUrl('https://example.org/path。'),
        'https://example.org/path');
  });
}
