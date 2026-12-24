import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:openmausbot_flutter/features/v070/v070_intake.dart';
import 'package:openmausbot_flutter/features/v070/v070_platform.dart';
import 'package:openmausbot_flutter/main.dart';

const _ch = MethodChannel('com.openmausbot.android/frontend');

MozeV070Intake _syntheticIntake(
  String id,
  String source,
  List<MozeV070FileContent> files,
) {
  return MozeV070Intake(
    eventId: id,
    workspace: 'local',
    receivedAtMs: 1000,
    text: '',
    subject: '',
    files: files,
    nativePending: false,
    tzOffsetMinutes: 480,
    source: source,
  );
}

void main() {
  test('mozeChatIntakeIdsToDismissAfterSend 只清全已发的本框附件 intake', () {
    const sentRow = {
      'path': '/tmp/a.txt',
      'sha256': 'aaaa',
    };
    const remainingRow = {
      'path': '/tmp/b.txt',
      'sha256': 'bbbb',
    };
    const fileA = MozeV070FileContent(
        path: '/tmp/a.txt',
        name: 'a.txt',
        mime: 'text/plain',
        bytes: 3,
        sha256: 'aaaa');
    const fileB = MozeV070FileContent(
        path: '/tmp/b.txt',
        name: 'b.txt',
        mime: 'text/plain',
        bytes: 3,
        sha256: 'bbbb');

    final allSent = _syntheticIntake('in-sent', 'attachment', [fileA]);
    final shareSameFile = _syntheticIntake('in-share', 'share', [fileA]);
    final partialRemain =
        _syntheticIntake('in-partial', 'attachment', [fileA, fileB]);
    final untracked = _syntheticIntake('in-untracked', 'attachment', [fileA]);

    final ids = mozeChatIntakeIdsToDismissAfterSend(
      workspaceIntakes: [allSent, shareSameFile, partialRemain, untracked],
      trackedIds: {'in-sent', 'in-share', 'in-partial'},
      sentAttachments: const [sentRow],
      remainingAttachments: const [remainingRow],
    );
    expect(ids, ['in-sent']);
  });

  testWidgets('真实选附件发送成功后：聊天附件 intake 从控制器与输入岛移除，不残留面板', (tester) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(390, 844);
    addTearDown(tester.view.reset);

    final controller = MozeV070IntakeController.shared;
    Future<void> drain() async {
      for (final i in controller.intakesFor('local')) {
        await controller.dismiss(i.eventId);
      }
    }

    await drain();
    addTearDown(() async {
      await drain();
    });

    final savedAttachments = <Map<String, Object?>>[];
    var sendCalls = 0;
    const fileRow = {
      'id': 'att_quote_postsend',
      'kind': 'file',
      'name': '报价核对-802.txt',
      'path': '/tmp/报价核对-802.txt',
      'size': 128,
      'sha256':
          'dddddddddddddddddddddddddddddddddddddddddddddddddddddddddddddddd',
    };

    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(_ch, (call) async {
      final args = call.arguments is Map
          ? Map<String, Object?>.from(call.arguments as Map)
          : <String, Object?>{};
      switch (call.method) {
        case 'getActiveWorkspace':
          return {'mode': 'local'};
        case 'getChatSnapshot':
          return {
            'threadId': 'a',
            'botId': 'bot',
            'ownerName': '报价助手',
            'model': '合成模型',
            'threads': [
              {'threadId': 'a', 'title': '报价核对'}
            ],
            'messages': <Object?>[],
            'busy': false,
          };
        case 'getChatDraft':
          return '';
        case 'saveChatDraft':
          return null;
        case 'getChatAttachmentsDraft':
          return savedAttachments;
        case 'saveChatAttachmentsDraft':
          savedAttachments
            ..clear()
            ..addAll([
              for (final row in (args['attachments'] as List? ?? const []))
                Map<String, Object?>.from(row as Map),
            ]);
          return null;
        case 'getAllFilesAccess':
          return true;
        case 'pickChatAttachments':
          return [fileRow];
        case 'v070ContentAnalyze':
          return {
            'ok': true,
            'kind': 'txt',
            'text': '核对含税总价与数量',
            'pages': [
              {'page': 1, 'text': '核对含税总价与数量'}
            ],
          };
        case 'v070TakePendingShare':
          return {'events': <Object?>[]};
        case 'sendChatMessage':
          sendCalls++;
          return {'ok': true, 'threadId': 'a', 'messageId': 'ack-postsend-1'};
        default:
          return null;
      }
    });
    addTearDown(() => TestDefaultBinaryMessengerBinding
        .instance.defaultBinaryMessenger
        .setMockMethodCallHandler(_ch, null));

    await tester.pumpWidget(MaterialApp(
      locale: const Locale('zh'),
      supportedLocales: const [Locale('en'), Locale('zh')],
      localizationsDelegates: GlobalMaterialLocalizations.delegates,
      home: const FlutterChatPage(botId: 'bot', threadId: 'a'),
    ));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 450));

    await tester.tap(find.byTooltip('附件与输入选项'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('文件'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('选择本次附件'));
    await tester.pumpAndSettle();

    final staged = controller
        .intakesFor('local')
        .where((i) => i.files.any((f) => f.name == '报价核对-802.txt'))
        .toList();
    expect(staged, isNotEmpty, reason: '真实选择文件后应生成附件 intake');
    final eventId = staged.first.eventId;
    expect(find.byKey(ValueKey('v070-intake-toggle-$eventId')), findsOneWidget);
    expect(savedAttachments, isNotEmpty);

    await tester.enterText(find.byType(TextField).first, '请核对附件里的报价');
    await tester.pump();
    final sendFinder = find.byTooltip('发送').evaluate().isNotEmpty
        ? find.byTooltip('发送')
        : find.byTooltip('Send');
    await tester.tap(sendFinder);
    await tester.pumpAndSettle();
    await tester.pump(const Duration(milliseconds: 500));

    expect(sendCalls, 1);
    expect(savedAttachments, isEmpty);
    expect(controller.intakesFor('local').any((i) => i.eventId == eventId),
        isFalse,
        reason: '已发送附件对应的 intake 必须被清理');
    expect(find.byKey(ValueKey('v070-intake-toggle-$eventId')), findsNothing);
    expect(find.text('聊天附件'), findsNothing);
    expect(tester.takeException(), isNull);

    await tester.pumpWidget(const SizedBox());
    await tester.pumpAndSettle();
  });
}
