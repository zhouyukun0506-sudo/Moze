import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:openmausbot_flutter/computer_workspace_page.dart';
import 'package:openmausbot_flutter/widgets/moze_theme.dart';

const _channel = MethodChannel('com.openmausbot.android/frontend');
const _assistant = 'Workspace Assistant for Demonstration';
const _error =
    'This computer is temporarily offline. Check that both devices are '
    'connected to the same Wi-Fi network and verify your current workspace '
    'before retrying.';
const _draft = '草稿 • only on this device';
const _composer = ValueKey('remote-mac-composer');

Future<List<MethodCall>> _mount(WidgetTester t, {required bool offline}) async {
  t.view.devicePixelRatio = 3;
  t.view.physicalSize = const Size(960, 2190);
  addTearDown(() {
    t.view.resetPhysicalSize();
    t.view.resetDevicePixelRatio();
  });
  await t.runAsync(() async {
    for (final entry in {
      'GoogleSans': 'assets/fonts/GoogleSans-Variable.ttf',
      'NotoSansSC': 'assets/fonts/NotoSansSC-Variable.ttf',
      'MaterialIcons': 'fonts/MaterialIcons-Regular.otf',
    }.entries) {
      await (FontLoader(
        entry.key,
      )..addFont(rootBundle.load(entry.value))).load();
    }
  });
  final calls = <MethodCall>[];
  final messenger = t.binding.defaultBinaryMessenger;
  messenger.setMockMethodCallHandler(_channel, (call) async {
    calls.add(call);
    if (call.method != 'getComputerThreadMessages') {
      fail('Unexpected request: ${call.method}');
    }
    expect(call.arguments['id'], 'isolated');
    expect(call.arguments['threadId'], 'w');
    if (offline && calls.length == 1) {
      throw PlatformException(code: 'offline', message: _error);
    }
    return {
      'threadId': 'w',
      'messages': [
        {
          'id': 'one',
          'role': 'assistant',
          'senderName': _assistant,
          'at': 1234,
          'text': 'Ready.',
        },
      ],
    };
  });
  addTearDown(() => messenger.setMockMethodCallHandler(_channel, null));
  await t.pumpWidget(
    MaterialApp(
      theme: buildMozeTheme(
        Brightness.light,
        amoled: false,
        platform: TargetPlatform.android,
      ),
      builder: (context, child) => MediaQuery(
        data: MediaQuery.of(context)
            .copyWith(textScaler: const TextScaler.linear(2)),
        child: child!,
      ),
      home: RemoteMacThreadPage(
        computer: const {'id': 'isolated', 'label': 'Studio Mac'},
        botId: 'mock',
        botName: _assistant,
        threadId: 'w',
        title: 'Sample',
        renderMarkdown: Text.new,
      ),
    ),
  );
  await t.pumpAndSettle();
  final context = t.element(find.byType(RemoteMacThreadPage));
  expect(MediaQuery.sizeOf(context).width, 320);
  expect(MediaQuery.textScalerOf(context).scale(16), 32);
  return calls;
}

void main() {
  testWidgets(
    'Mac thread 320dp/200%: full error, visible retry and preserved draft',
    (t) async {
      final calls = await _mount(t, offline: true);
      expect(t.takeException(), isNull);
      final line = find.text(_error);
      expect(line, findsOneWidget);
      expect(t.widget<Text>(line).maxLines, isNull);
      final field = find.byKey(_composer);
      expect(field.hitTestable(), findsOneWidget);
      await t.enterText(field, _draft);
      await t.pumpAndSettle();
      final retry = find.widgetWithText(TextButton, 'Retry');
      await t.ensureVisible(retry);
      await t.pumpAndSettle();
      expect(retry.hitTestable(), findsOneWidget);
      expect(
        t.getBottomRight(retry).dy,
        lessThanOrEqualTo(t.getTopLeft(field).dy),
      );
      await t.tap(retry);
      await t.pumpAndSettle();
      expect(calls, hasLength(2));
      expect(line, findsNothing);
      expect(find.text('Ready.'), findsOneWidget);
      expect(t.widget<TextField>(field).controller!.text, _draft);
      expect(t.takeException(), isNull);
    },
  );
  testWidgets(
    'Mac thread 320dp/200%: wrap full sender and timestamp within card',
    (t) async {
      final calls = await _mount(t, offline: false);
      expect(t.takeException(), isNull);
      final who = find.text(_assistant);
      final time = find.textContaining(
        RegExp(r'\d{2}-\d{2} \d{2}:\d{2}:\d{2}'),
      );
      expect(who, findsOneWidget);
      expect(time, findsOneWidget);
      expect(find.text('$_assistant · Mac'), findsOneWidget);
      final card = t.getRect(
        find.ancestor(of: who, matching: find.byType(Card)).first,
      );
      final sender = t.getRect(who);
      final timestamp = t.getRect(time);
      expect(sender.right, lessThanOrEqualTo(card.right));
      expect(timestamp.right, lessThanOrEqualTo(card.right));
      expect(timestamp.top, greaterThanOrEqualTo(sender.bottom));
      expect(find.text('Ready.'), findsOneWidget);
      expect(calls, hasLength(1));
    },
  );
}
