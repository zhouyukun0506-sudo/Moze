import 'dart:io';

import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

import 'package:flutter_test/flutter_test.dart';
import 'package:openmausbot_flutter/bridge/bridge_contract.dart';
import 'package:openmausbot_flutter/features/iui/iui_chart.dart';
import 'package:openmausbot_flutter/features/v060/compare_view.dart';
import 'package:openmausbot_flutter/features/v060/answer_compare.dart';

void main() {
  Widget wrap(Widget child) => MaterialApp(
        locale: const Locale('zh'),
        supportedLocales: const [Locale('en'), Locale('zh')],
        localizationsDelegates: GlobalMaterialLocalizations.delegates,
        home: Scaffold(body: child),
      );

  group('802 第二批-b 桌面壳与键盘', () {
    testWidgets('方案对照 Esc 逐层关闭归还焦点，内部重复返回按钮可按桌面壳参数隐藏', (tester) async {
      const c1 = MozeCompareCandidate(
        id: 'a',
        workspace: 'local',
        threadId: 't1',
        messageId: 'm1',
        threadTitle: 'Thread A',
        assistantName: 'Alpha',
        timestampMs: 100,
        text: 'Alpha line\n\nValue is 10.',
      );
      const c2 = MozeCompareCandidate(
        id: 'b',
        workspace: 'local',
        threadId: 't2',
        messageId: 'm2',
        threadTitle: 'Thread B',
        assistantName: 'Beta',
        timestampMs: 200,
        text: 'Alpha line\n\nValue is 20.',
      );
      final session = MozeCompareSessionState(left: c1, right: c2);
      var closed = 0;
      await tester.pumpWidget(wrap(SizedBox(
        width: 1100,
        height: 760,
        child: MozeComparePane(
          session: session,
          showInternalBackButton: false,
          onClose: () => closed++,
          onJumpToSource: (_) {},
        ),
      )));
      await tester.pumpAndSettle();

      expect(find.byTooltip('返回对话'), findsNothing,
          reason: '外层壳已有返回按钮时，内部不再重复渲染第二个返回按钮');

      await tester.sendKeyEvent(LogicalKeyboardKey.escape);
      await tester.pumpAndSettle();
      expect(closed, 1, reason: 'Esc 应触发方案对照关闭（返回对话）');

      // 默认参数下内部返回按钮仍存在，保持移动端兼容
      await tester.pumpWidget(wrap(SizedBox(
        width: 700,
        height: 700,
        child: MozeComparePane(
          session: session,
          onClose: () => closed++,
          onJumpToSource: (_) {},
        ),
      )));
      await tester.pumpAndSettle();
      expect(find.byTooltip('返回对话'), findsOneWidget);
    });

    test('branchLeafId 在分叉请求中传消息 ID（msgId）而非线程 ID', () {
      final src = File('lib/chat_page.dart').readAsStringSync();
      expect("branchLeafId: msgId,".allMatches(src).length, greaterThanOrEqualTo(2));
      expect(src.contains("branchLeafId: originTid,"), isFalse);
      expect(src.contains("branchLeafId: threadId,"), isFalse);
      final payload = buildForkThreadAction(
        botId: 'bot-1',
        threadId: 'thread-1',
        messageId: 'msg-1',
        branchLeafId: 'msg-1',
      );
      expect(payload['messageId'], 'msg-1');
      expect(payload['branchLeafId'], 'msg-1');
      expect(
        () => buildForkThreadAction(
          botId: 'bot-1',
          threadId: 'thread-1',
          messageId: 'thread-1',
          branchLeafId: 'thread-1',
        ),
        throwsA(isA<BridgeContractError>()
            .having((e) => e.code, 'code', 'invalid_fork_target')),
      );
    });
  });

  group('802 M079 图表触点标线跟手', () {
    testWidgets('折线图横向拖动时读数实时跟手更新到对应槽位', (tester) async {
      const root = <String, Object?>{
        'type': 'line',
        'labels': ['09:00', '10:00', '11:00', '12:00'],
        'series': [
          {
            'name': '步数',
            'type': 'line',
            'data': [100, 250, 480, 900],
          }
        ],
      };
      await tester.pumpWidget(wrap(SizedBox(
        width: 520,
        child: IuiChartView(root: root),
      )));
      await tester.pumpAndSettle();

      final hintFinder = find.textContaining('图表查看对应读数').evaluate().isNotEmpty
          ? find.textContaining('图表查看对应读数')
          : find.text('Tap or drag across chart to inspect values');
      expect(hintFinder, findsOneWidget, reason: '未找到初始提示，当前 Text 有: ' + find.byType(Text).evaluate().map((e) => (e.widget as Text).data).whereType<String>().take(12).join(' | '));

      final gestureFinder = find.byWidgetPredicate(
          (w) => w is GestureDetector && w.onHorizontalDragUpdate != null);
      expect(gestureFinder, findsWidgets);

      // 先用一次真实拖动从图左拖到图中偏右位置，观察读数跟手变化
      final center = tester.getCenter(gestureFinder.first);
      final g = await tester.startGesture(Offset(center.dx - 120, center.dy));
      await tester.pump(const Duration(milliseconds: 30));
      await g.moveBy(const Offset(40, 0));
      await tester.pump(const Duration(milliseconds: 30));
      await g.moveBy(const Offset(80, 0));
      await tester.pump(const Duration(milliseconds: 30));
      await g.up();
      await tester.pumpAndSettle();

      final hintStillThere = hintFinder.evaluate().isNotEmpty;
      expect(hintStillThere, isFalse, reason: '横向拖动后必须进入选中读数态（跟手标线生效）');
    });
  });
}
