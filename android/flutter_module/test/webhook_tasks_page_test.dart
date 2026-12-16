import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:openmausbot_flutter/webhook_tasks_page.dart';

const _channel = MethodChannel('com.openmausbot.android/frontend');

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  testWidgets('webhook address stays hidden until the person asks to copy it',
      (tester) async {
    final calls = <MethodCall>[];
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(_channel, (call) async {
      calls.add(call);
      return switch (call.method) {
        'getWebhooks' => <String, Object?>{
            'webhooks': [
              {
                'id': 'hook-1',
                'name': 'Deploy complete',
                'botId': 'bot-1',
                'prompt': 'Summarize the deployment.',
                'enabled': true,
                'eventTypes': ['deploy.finished'],
                'resultsThreadId': 'thread-1',
              }
            ],
            'attempts': <Object?>[],
            'ingress': {'available': true, 'baseUrl': 'https://hooks.example'},
          },
        'getWebhookAddress' => {
            'credential': {
              'endpointUrl': 'https://hooks.example/endpoint-1',
              'secret': 'private-secret',
              'url': 'https://hooks.example/endpoint-1/private-secret',
            },
          },
        _ => <String, Object?>{},
      };
    });
    addTearDown(() => TestDefaultBinaryMessengerBinding.instance
        .defaultBinaryMessenger
        .setMockMethodCallHandler(_channel, null));

    await tester.pumpWidget(MaterialApp(
      home: WebhookTasksPage(
        bots: const [
          {'id': 'bot-1', 'name': 'Moze'},
        ],
        onOpenThread: (_, __) async {},
      ),
    ));
    await tester.pumpAndSettle();

    expect(find.text('Deploy complete'), findsOneWidget);
    expect(find.text('https://hooks.example/endpoint-1/private-secret'), findsNothing);

    await tester.tap(find.text('Deploy complete'));
    await tester.pumpAndSettle();
    expect(find.text('Copy address'), findsOneWidget);
    await tester.tap(find.text('Copy address'));
    await tester.pumpAndSettle();

    expect(find.text('https://hooks.example/endpoint-1/private-secret'), findsOneWidget);
    expect(calls.any((call) => call.method == 'getWebhookAddress'), isTrue);
  });
}
