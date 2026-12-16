import 'package:material_ui/material_ui.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:openmausbot_flutter/main.dart';
import 'package:openmausbot_flutter/fusion_tile.dart';

void main() {
  const channel = MethodChannel('com.openmausbot.android/frontend');
  testWidgets(
      'native window keeps a single Flutter root and dismisses the host',
      (tester) async {
    final calls = <String>[];
    final messenger = tester.binding.defaultBinaryMessenger;
    messenger.setMockMethodCallHandler(SystemChannels.platform, (call) async {
      calls.add(call.method);
      return null;
    });
    addTearDown(() =>
        messenger.setMockMethodCallHandler(SystemChannels.platform, null));
    messenger.setMockMethodCallHandler(channel, (call) async => null);
    addTearDown(() => messenger.setMockMethodCallHandler(channel, null));
    await tester
        .pumpWidget(const OpenMausBotApp(window: {'route': 'appearance'}));
    await tester.pumpAndSettle();
    final nav = tester.state<NavigatorState>(find.byType(Navigator).first);
    expect(nav.canPop(), isFalse);
    expect(await nav.maybePop(), isTrue);
    expect(calls.where((m) => m == 'SystemNavigator.pop'), hasLength(1));
  });
  testWidgets(
      'fusion editor submits the previous revision and only the working summary',
      (tester) async {
    Map<String, Object?>? saved;
    await tester.pumpWidget(MaterialApp(
        home: Scaffold(
            body: FusionTile(
                supported: true,
                busy: false,
                fusion: const {'revision': 7, 'note': 'old', 'enabled': false},
                onSave: (data) async {
                  saved = data;
                }))));
    await tester.tap(find.text('Fusion mode'));
    await tester.pumpAndSettle();
    await tester.tap(find.byType(Switch));
    await tester.enterText(find.byType(TextFormField), 'new');
    await tester.tap(find.text('Save'));
    await tester.pumpAndSettle();
    expect(saved, {'revision': 7, 'enabled': true, 'note': 'new'});
  });
  testWidgets('conflict preserves the draft and requires an explicit rebase',
      (tester) async {
    final revisions = <Object?>[];
    await tester.pumpWidget(MaterialApp(
        home: Scaffold(
            body: FusionTile(
                supported: true,
                busy: false,
                fusion: const {'revision': 7, 'note': 'old', 'enabled': true},
                onReload: () async => {'revision': 8, 'note': 'other device'},
                onSave: (data) async {
                  revisions.add(data['revision']);
                  expect(data['note'], 'my draft');
                  if (data['revision'] == 7) throw PlatformException(code: 'conflict');
                }))));
    await tester.tap(find.text('Fusion mode'));
    await tester.pumpAndSettle();
    await tester.enterText(find.byType(TextFormField), 'my draft');
    await tester.tap(find.text('Save'));
    await tester.pumpAndSettle();
    expect(find.text('my draft'), findsOneWidget);
    expect(find.text('other device'), findsOneWidget);
    final rebase = find.text('Continue editing against latest version');
    await tester.ensureVisible(rebase);
    await tester.tap(rebase);
    await tester.pumpAndSettle();
    expect(revisions, [7]);
    await tester.tap(find.text('Save'));
    await tester.pumpAndSettle();
    expect(revisions, [7, 8]);
    expect(find.byType(AlertDialog), findsNothing);
  });

  testWidgets(
      'long chat rests at a stable origin and does not scroll back after a manual drag',
      (tester) async {
    final messenger = tester.binding.defaultBinaryMessenger;
    messenger.setMockMethodCallHandler(channel, (call) async {
      if (call.method == 'getChatSnapshot') {
        return {
          'botId': 'test',
          'threadId': 'origin',
          'ownerName': 'Test',
          'threads': [],
          'messages': List.generate(
              60,
              (i) => {
                    'id': 'm$i',
                    'role': i.isEven ? 'user' : 'bot',
                    'kind': 'text',
                    'text': 'Entry $i ' + 'line '.padRight(12) * (i % 10 + 1)
                  })
        };
      }
      return null;
    });
    addTearDown(() => messenger.setMockMethodCallHandler(channel, null));
    await tester
        .pumpWidget(const MaterialApp(home: FlutterChatPage(botId: 'test')));
    await tester.pumpAndSettle();
    final list = find.byWidgetPredicate(
        (w) => w is ListView && w.reverse && w.controller != null);
    final controller = tester.widget<ListView>(list).controller!;
    expect(controller.offset, 0);
    await tester.drag(list, const Offset(0, 315));
    await tester.pumpAndSettle();
    final offset = controller.offset;
    expect(offset, greaterThan(100));
    await tester.pump(const Duration(seconds: 4));
    expect(controller.offset, offset);
  });
}
