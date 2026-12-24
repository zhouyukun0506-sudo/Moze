import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:openmausbot_flutter/app_icon.dart';
import 'package:openmausbot_flutter/main.dart';

const _native = MethodChannel('com.openmausbot.android/frontend');
const _events = MethodChannel('com.openmausbot.android/frontend/chat-events');

Map<String, Object?> _rescueRow(
  String id,
  String name, {
  bool settled = false,
  bool over = false,
}) =>
    <String, Object?>{
      'id': id,
      'role': 'bot',
      'kind': 'activity',
      'turnId': 'turn-1',
      'tool': <String, Object?>{
        'name': name,
        'ok': true,
        'rescue': <String, Object?>{
          'botId': 'local',
          'ai': 'OpenCode',
          'turnId': 'turn-1',
          if (settled) 'settled': true,
          if (over) 'over': true,
        },
      },
    };

Future<void> _pumpChat(
  WidgetTester tester, {
  required List<Map<String, Object?>> messages,
  bool showToolCalls = false,
}) async {
  final messenger = tester.binding.defaultBinaryMessenger;
  Future<Object?> handle(MethodCall call) async {
    switch (call.method) {
      case 'getActiveWorkspace':
        return <String, Object?>{'mode': 'local'};
      case 'getChatDraft':
        return '';
      case 'getChatAttachmentsDraft':
        return <Object?>[];
      case 'getChatSnapshot':
        return <String, Object?>{
          'ownerName': 'Maus',
          'botId': 'local',
          'groupId': '',
          'threadId': 'anchor',
          'threads': [
            <String, Object?>{'threadId': 'anchor', 'title': 'Visibility test'},
          ],
          'messages': messages,
          'showToolCalls': showToolCalls,
          'busy': false,
        };
      default:
        return null;
    }
  }

  messenger.setMockMethodCallHandler(_native, handle);
  messenger.setMockMethodCallHandler(_events, (_) async => null);
  tester.view.devicePixelRatio = 1;
  tester.view.physicalSize = const Size(420, 1500);
  addTearDown(() {
    messenger.setMockMethodCallHandler(_native, null);
    messenger.setMockMethodCallHandler(_events, null);
    tester.view.resetPhysicalSize();
    tester.view.resetDevicePixelRatio();
  });

  await tester.pumpWidget(MaterialApp(
    theme: ThemeData(platform: TargetPlatform.android),
    home: const FlutterChatPage(threadId: 'anchor', botId: 'local'),
  ));
  await tester.pump();
  await tester.pump(const Duration(milliseconds: 120));
}

AppIcon _appIconBeside(WidgetTester tester, String text) {
  final row = find
      .ancestor(of: find.text(text), matching: find.byType(Row))
      .first;
  final icon = find
      .descendant(of: row, matching: find.byType(AppIcon))
      .first;
  return tester.widget<AppIcon>(icon);
}

void main() {
  testWidgets(
      'with tool calls hidden, a slow-start waiting rescue notice shows cleanly with a live waiting icon while tool logs stay hidden',
      (tester) async {
    await _pumpChat(
      tester,
      messages: <Map<String, Object?>>[
        <String, Object?>{
          'id': 'u1',
          'role': 'user',
          'kind': 'text',
          'text': 'hi',
          'turnId': 'turn-0',
        },
        <String, Object?>{
          'id': 'tool1',
          'role': 'bot',
          'kind': 'activity',
          'turnId': 'turn-0',
          'tool': <String, Object?>{
            'name': 'shell',
            'summary': 'ORDINARY-TOOL-COMMAND-XYZ',
            'ok': true,
            'itemId': 'it-1',
          },
        },
        _rescueRow('r1', "notice: Maus hasn't heard back from OpenCode yet."),
      ],
    );

    expect(find.text("Maus hasn't heard back from OpenCode yet."), findsOneWidget);
    expect(find.textContaining('notice:'), findsNothing);
    expect(find.textContaining('ORDINARY-TOOL-COMMAND-XYZ'), findsNothing);

    final icon = _appIconBeside(
        tester, "Maus hasn't heard back from OpenCode yet.");
    expect(icon.icon, Icons.hourglass_top);
    final context = tester.element(find.text("Maus hasn't heard back from OpenCode yet."));
    expect(icon.color, Theme.of(context).colorScheme.primary);
    expect(tester.takeException(), isNull);
  });

  testWidgets(
      'with tool calls hidden, unanswered rescue, person stop and failed turn rows are all visible and never styled as green success',
      (tester) async {
    await _pumpChat(
      tester,
      messages: <Map<String, Object?>>[
        <String, Object?>{
          'id': 'u1',
          'role': 'user',
          'kind': 'text',
          'text': 'hi',
          'turnId': 'turn-0',
          'requestCancelled': true,
        },
        _rescueRow('r-over', "notice: Maus didn't hear back from OpenCode.",
            over: true),
        <String, Object?>{
          'id': 'stop1',
          'role': 'bot',
          'kind': 'activity',
          'turnId': 'turn-0',
          'stoppedBy': 'person',
          'tool': <String, Object?>{
            'name': 'stopped: You stopped this.',
            'ok': true,
          },
        },
        <String, Object?>{
          'id': 'err1',
          'role': 'bot',
          'kind': 'activity',
          'turnId': 'turn-0',
          'tool': <String, Object?>{
            'name': 'error: OpenCode stopped answering',
            'ok': false,
          },
        },
        <String, Object?>{
          'id': 'digest1',
          'role': 'bot',
          'kind': 'digest',
          'turnId': 'turn-0',
          'turnSucceeded': false,
          'text': '[digest] 52s',
        },
      ],
    );

    // Rescue over: clean words, error icon in error color.
    const overText = "Maus didn't hear back from OpenCode.";
    expect(find.text(overText), findsOneWidget);
    final overIcon = _appIconBeside(tester, overText);
    expect(overIcon.icon, Icons.error_outline);
    final context = tester.element(find.text(overText));
    final scheme = Theme.of(context).colorScheme;
    expect(overIcon.color, scheme.error);

    // Person stop: clean localized action text and neutral stop icon (not red error, not green check).
    expect(find.text('You stopped this.'), findsOneWidget);
    expect(find.text('stopped: You stopped this.'), findsNothing);
    final stopIcon = _appIconBeside(tester, 'You stopped this.');
    expect(stopIcon.icon, Icons.stop_circle_outlined);
    expect(stopIcon.color, scheme.onSurfaceVariant);

    // Failed tool/turn error rows (previously dead code behind hasInternalActivity) are visible.
    expect(find.text('error: OpenCode stopped answering'), findsOneWidget);
    final errIcon = _appIconBeside(tester, 'error: OpenCode stopped answering');
    expect(errIcon.icon, Icons.error_outline);
    expect(errIcon.color, scheme.error);

    // Raw digests remain internal even with turnSucceeded set.
    expect(find.textContaining('[digest]'), findsNothing);
    expect(tester.takeException(), isNull);
  });

  testWidgets(
      'with showToolCalls on, ordinary tool logs still appear alongside outcome notices',
      (tester) async {
    await _pumpChat(
      tester,
      showToolCalls: true,
      messages: <Map<String, Object?>>[
        <String, Object?>{
          'id': 'u1',
          'role': 'user',
          'kind': 'text',
          'text': 'hi',
          'turnId': 'turn-0',
        },
        <String, Object?>{
          'id': 'tool1',
          'role': 'bot',
          'kind': 'activity',
          'turnId': 'turn-0',
          'tool': <String, Object?>{
            'name': 'shell',
            'summary': 'ORDINARY-TOOL-COMMAND-XYZ',
            'ok': true,
            'itemId': 'it-1',
          },
        },
        <String, Object?>{
          'id': 'stop1',
          'role': 'bot',
          'kind': 'activity',
          'turnId': 'turn-0',
          'tool': <String, Object?>{
            'name': 'stopped: Stopped',
            'ok': true,
          },
        },
      ],
    );

    expect(find.textContaining('ORDINARY-TOOL-COMMAND-XYZ'), findsOneWidget);
    expect(find.text('Stopped'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });
}
