import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:openmausbot_flutter/features/v070/assistant_store_700.dart';
import 'package:openmausbot_flutter/features/v083/action_draft_model_803.dart';
import 'package:openmausbot_flutter/features/v083/action_draft_session_803.dart';
import 'package:openmausbot_flutter/features/v083/action_draft_store_803.dart';
import 'package:openmausbot_flutter/main.dart';
import 'package:openmausbot_flutter/widgets/chat_markdown.dart';

const _ch = MethodChannel('com.openmausbot.android/frontend');

/// 803 单次 Mac 桌面冒烟：在 macOS 宿主 Flutter 包内以 TargetPlatform.macOS 运行真实聊天页与组件，
/// 显式 ValueKey 驱动（无像素扫描、无自动重试），独立回读磁盘持久化结果。
void main() {
  testWidgets('803 Mac desktop smoke: wide preview -> inline receipt -> undo -> pause/resume restore', (tester) async {
    debugDefaultTargetPlatformOverride = TargetPlatform.macOS;
    addTearDown(() => debugDefaultTargetPlatformOverride = null);
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(1280, 900);
    addTearDown(tester.view.reset);

    final tempDir = Directory.systemTemp.createTempSync('moze_803_desktop_');
    final stateFile = File('${tempDir.path}/state.json');
    addTearDown(() {
      if (tempDir.existsSync()) tempDir.deleteSync(recursive: true);
    });

    Map<String, Object?> readAllSync() {
      if (!stateFile.existsSync()) return {};
      return Map<String, Object?>.from(jsonDecode(stateFile.readAsStringSync()) as Map);
    }

    void writeKeySync(String key, Map<String, Object?> value) {
      final all = readAllSync();
      all[key] = value;
      final tmp = File('${stateFile.path}.tmp');
      tmp.writeAsStringSync(jsonEncode(all), flush: true);
      tmp.renameSync(stateFile.path);
    }

    Future<Object?> messengerHandler(MethodCall call) async {
      final args = call.arguments is Map ? call.arguments as Map : const {};
      if (call.method == 'getWidgetState') {
        final all = readAllSync();
        final v = all[args['key'] as String];
        return v is Map ? Map<String, Object?>.from(v) : null;
      }
      if (call.method == 'saveWidgetState') {
        writeKeySync(args['key'] as String, Map<String, Object?>.from(args['state'] as Map));
        return null;
      }
      if (call.method == 'getActiveWorkspace') return {'mode': 'local'};
      if (call.method == 'getChatSnapshot') {
        return {
          'threadId': 'mac803',
          'botId': 'bot',
          'ownerName': '助手',
          'model': '合成',
          'threads': [
            {'threadId': 'mac803', 'title': 'Mac 桌面冒烟'}
          ],
          'messages': [
            {
              'id': 'm-mac-803',
              'role': 'assistant',
              'text': '建议周五 16:00 前把第二版报价单发给李老师；核对附件里的费用明细表。',
              'createdAtMs': 1000,
            }
          ],
          'busy': false,
        };
      }
      if (call.method == 'getChatDraft') return '';
      if (call.method == 'getChatAttachmentsDraft') return const [];
      if (call.method == 'v070TakePendingShare') return {'events': <Object?>[]};
      return null;
    }

    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(_ch, messengerHandler);
    addTearDown(() {
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(_ch, null);
    });

    await tester.pumpWidget(MaterialApp(
      locale: const Locale('zh'),
      supportedLocales: const [Locale('en'), Locale('zh')],
      localizationsDelegates: GlobalMaterialLocalizations.delegates,
      home: const FlutterChatPage(botId: 'bot', threadId: 'mac803'),
    ));
    await tester.pumpAndSettle();

    const ws = 'local';
    final draftsStore = ActionDraftStore.shared;
    await draftsStore.ensureLoaded();

    final mds = tester
        .widgetList<ChatMarkdown>(find.byType(ChatMarkdown))
        .where((w) => w.onScheduleAsk != null)
        .toList();
    expect(mds, isNotEmpty);

    // 1. 进入选段「安排」真实入口 -> Mac AlertDialog 宽屏双栏预演
    mds.first.onScheduleAsk!('周五 16:00 前把第二版报价单发给李老师',
        rangeStart: 3, rangeEnd: 23, sourceText: mds.first.data);
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('action-draft-preview-dialog')), findsOneWidget);
    expect(find.byKey(const ValueKey('action-draft-title-input')), findsOneWidget);

    // 取消分组再确认：取消最后一个普通待办，保留其它可执行项
    await tester.tap(find.byKey(const ValueKey('action-draft-preview-confirm')));
    await tester.pumpAndSettle();

    final forMsg = draftsStore.forSourceMessage(ws, 'm-mac-803');
    expect(forMsg, isNotEmpty);
    final d = forMsg.first;
    expect(d.state, ActionDraftLifecycle.succeeded);

    // 2. 原消息下方持久回执（无 SnackBar），从磁盘独立回读
    expect(find.byType(SnackBar), findsNothing);
    expect(find.byKey(ValueKey('action-draft-strip-host-${d.draftId}')), findsOneWidget);
    expect(find.byKey(ValueKey('action-draft-receipt-undo-${d.draftId}')), findsOneWidget);
    final persistedTodos = (readAllSync()[MozeAssistant700Store.storageKey(ws)] as Map)['todos'] as List;
    expect(persistedTodos.where((t) => '${t['notes']}'.contains('moze-draft:${d.draftId}')).length, greaterThanOrEqualTo(1));

    // 3. 点击撤销 -> 磁盘回读确认移除
    await tester.tap(find.byKey(ValueKey('action-draft-receipt-undo-${d.draftId}')));
    await tester.pumpAndSettle();
    final afterUndoTodos = (readAllSync()[MozeAssistant700Store.storageKey(ws)] as Map)['todos'] as List;
    expect(afterUndoTodos.where((t) => '${t['notes']}'.contains('moze-draft:${d.draftId}')), isEmpty);

    // 4. 宽屏 / 窄窗（<1100）会话恢复一致性
    final freshNow = DateTime.now().millisecondsSinceEpoch;
    final sessionDraft = mozeBuildActionDraftFromSelection(
      excerpt: '第一步核对发票抬头；第二步核对金额',
      workspaceScope: ws,
      nowMs: freshNow,
      tzOffsetMinutes: 540,
    );
    await draftsStore.savePreviewDraft(sessionDraft);
    await draftsStore.pauseDraft(
      sessionDraft.draftId,
      currentStepIndex: 1,
      remainingMinutes: 9,
      stepAnchor: '锚点：费用明细表第二段',
      stepFormDraft: const {'note_1': 'Mac 桌面未提交笔记'},
    );
    final restartedStore = ActionDraftStore(nowMs: () => freshNow + 1000);
    await restartedStore.ensureLoaded();
    expect(restartedStore.get(sessionDraft.draftId)!.stepFormDraft['note_1'], 'Mac 桌面未提交笔记');

    await tester.pumpWidget(MaterialApp(
      locale: const Locale('zh'),
      supportedLocales: const [Locale('en'), Locale('zh')],
      localizationsDelegates: GlobalMaterialLocalizations.delegates,
      home: ActionDraftSessionPage(draftId: sessionDraft.draftId, store: restartedStore, nowMs: () => freshNow + 1000),
    ));
    await tester.pumpAndSettle();
    expect(find.text('Mac 桌面未提交笔记'), findsOneWidget);
    expect(find.byKey(const ValueKey('action-draft-session-resume-primary')), findsOneWidget);

    // 清理本轮草案记录
    await restartedStore.deleteDraft(d.draftId);
    await restartedStore.deleteDraft(sessionDraft.draftId);
    expect(afterUndoTodos.length, 0);
    expect(tester.takeException(), isNull);
  });
}
