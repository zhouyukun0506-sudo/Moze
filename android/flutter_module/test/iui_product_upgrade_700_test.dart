import 'dart:async';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:openmausbot_flutter/core/moze_bridge.dart';
import 'package:openmausbot_flutter/features/iui/iui_card.dart';
import 'package:openmausbot_flutter/main.dart' show AiSettingsPage, FlutterChatPage;
import 'package:openmausbot_flutter/widgets/m502_phonechat_content.dart';
import 'package:openmausbot_flutter/widgets/moze_theme.dart';

Widget _host(
  Widget child, {
  Locale locale = const Locale('zh'),
  Brightness brightness = Brightness.light,
  bool amoled = false,
  double textScale = 1.0,
}) {
  return MaterialApp(
    locale: locale,
    supportedLocales: const [Locale('en'), Locale('zh')],
    localizationsDelegates: GlobalMaterialLocalizations.delegates,
    theme: buildMozeTheme(brightness, amoled: amoled),
    builder: (context, widget) => MediaQuery(
      data: MediaQuery.of(context).copyWith(
        textScaler: TextScaler.linear(textScale),
      ),
      child: widget!,
    ),
    home: Scaffold(body: SingleChildScrollView(child: child)),
  );
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  final messenger =
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;

  tearDown(() {
    messenger.setMockMethodCallHandler(mozeFrontendChannel, null);
    messenger.setMockMethodCallHandler(
      const MethodChannel('com.openmausbot.android/frontend/chat-events'),
      null,
    );
  });

  group('Spec, fence parsing & state isolation', () {
    test('WidgetStore state keys stay <= 80 chars, safe-charset & isolated', () {
      final longMsg =
          'msg:中文/路径/特殊字符#${List.filled(40, 'abc').join()}';
      final k0 = iuiScopeStateKey(
        kind: 'tasks',
        messageId: longMsg,
        cardIndex: 0,
        stateScope: 'mac:studio-1|botA|thread-very-long-id',
      );
      final k1 = iuiScopeStateKey(
        kind: 'tasks',
        messageId: longMsg,
        cardIndex: 1,
        stateScope: 'mac:studio-1|botA|thread-very-long-id',
      );
      final kOtherScope = iuiScopeStateKey(
        kind: 'tasks',
        messageId: longMsg,
        cardIndex: 0,
        stateScope: 'local|botA|thread-very-long-id',
      );

      final allowed = RegExp(r'^[A-Za-z0-9_-]{1,80}$');
      expect(allowed.hasMatch(k0), isTrue);
      expect(allowed.hasMatch(k1), isTrue);
      expect(allowed.hasMatch(kOtherScope), isTrue);
      expect(k0, isNot(equals(k1)));
      expect(k0, isNot(equals(kOtherScope)));
    });

    test('parseIuiMessageBlocks keeps outer fenced examples inert and handles streaming', () {
      const msg = '''
````markdown
```intelligence-ui
{"kind":"tasks","items":["do not execute"]}
```
````

```intelligence-ui
{"kind":"agenda","title":"今日安排","items":[{"time":"09:00","title":"晨会"}]}
```

```intelligence-ui
{"kind":"budget","title":"未闭合流式"''';

      final streamingBlocks = parseIuiMessageBlocks(msg, isStreaming: true);
      expect(streamingBlocks.whereType<IuiSpecSegment>(), hasLength(1));
      expect(streamingBlocks.whereType<IuiStreamingSegment>(), hasLength(1));
      expect(streamingBlocks.whereType<IuiBrokenSegment>(), isEmpty);

      final settledBlocks = parseIuiMessageBlocks(msg, isStreaming: false);
      expect(settledBlocks.whereType<IuiStreamingSegment>(), isEmpty);
      expect(settledBlocks.whereType<IuiBrokenSegment>(), hasLength(1));
    });

    test('normalizeIuiSpec unwraps spec, promotes variants & preserves quiz correctness', () {
      final wrapped = normalizeIuiSpec({
        'type': 'intelligence-ui',
        'kind': 'cards',
        'title': '本周日程',
        'spec': {
          'variant': 'agenda',
          'items': [
            {'time': '10:00', 'title': '对齐需求', 'leaveAt': '09:15'}
          ],
        },
      });
      expect(wrapped['kind'], 'agenda');
      expect(wrapped['title'], '本周日程');
      expect((wrapped['items'] as List).length, 1);

      final quiz = normalizeIuiSpec({
        'kind': 'quiz',
        'questions': [
          {
            'q': 'i^2 = ?',
            'options': [
              {'text': '-1', 'correct': true},
              {'text': '1', 'correct': false},
            ],
          }
        ],
      });
      final q0 = (quiz['questions'] as List).first as Map;
      expect(q0['correctIndex'], 0);
      expect(((q0['options'] as List).first as Map)['correct'], true);
    });
  });

  group('Domain facts & weak data', () {
    testWidgets('weather, finance, sports, shopping & restaurant preserve strings, units, zeroes & provenance', (t) async {
      String? promptSent;
      await t.pumpWidget(_host(Column(
        children: [
          FlutterIuiCard(
            messageId: 'f-weather',
            rev: 0,
            persistState: false,
            onPress: (_, __) async {},
            onPrompt: (p) => promptSent = p,
            root: const {
              'kind': 'weather',
              'title': '超长城市天气标题用于测试窄屏下完整折行而不挤截显示效果',
              'location': '哈尔滨 · 道里区',
              'temp': 0,
              'unit': '°C',
              'condition': '小雪',
              'feelsLike': -4,
              'source': '本地示例气象',
              'asOf': '08:30',
              'hours': [
                {'time': '09:00', 'temp': 0},
                {'time': '12:00', 'temp': 2},
              ],
              'days': [
                {'day': '今天', 'condition': '小雪', 'lo': -7, 'hi': 2},
              ],
            },
          ),
          FlutterIuiCard(
            messageId: 'f-finance',
            rev: 0,
            persistState: false,
            onPress: (_, __) async {},
            onPrompt: (p) => promptSent = p,
            root: const {
              'kind': 'finance',
              'title': '本月账目汇总',
              'totalLabel': '净支出',
              'total': '0.00',
              'currency': 'CNY',
              'change': '-3.2%',
              'source': '个人账本',
              'asOf': '12-20',
              'items': [
                {'label': '通勤地铁', 'sub': '交通', 'value': '128.50'},
              ],
            },
          ),
          FlutterIuiCard(
            messageId: 'f-sports',
            rev: 0,
            persistState: false,
            onPress: (_, __) async {},
            onPrompt: (p) => promptSent = p,
            root: const {
              'kind': 'sports',
              'title': '赛事比分',
              'league': '测试杯',
              'matches': [
                {
                  'home': '海风队',
                  'away': '山岳队',
                  'homeScore': 0,
                  'awayScore': 0,
                  'status': '完场',
                  'time': '20:00',
                  'note': '加时未分胜负',
                },
              ],
            },
          ),
          FlutterIuiCard(
            messageId: 'f-restaurant',
            rev: 0,
            persistState: false,
            onPress: (_, __) async {},
            onPrompt: (p) => promptSent = p,
            root: const {
              'kind': 'restaurant',
              'title': '晚餐候选',
              'restaurants': [
                {
                  'name': '梧桐小馆',
                  'cuisine': '江浙菜',
                  'price': '¥95/人',
                  'rating': '4.7',
                  'slots': ['18:30', '19:30'],
                },
              ],
            },
          ),
          FlutterIuiCard(
            messageId: 'f-weak',
            rev: 0,
            persistState: false,
            onPress: (_, __) async {},
            onPrompt: (_) {},
            root: const {
              'kind': 'weather',
              'summary': '暂无实时传感器数据，仅展示摘要。',
            },
          ),
        ],
      )));
      await t.pumpAndSettle();

      expect(find.textContaining('哈尔滨 · 道里区'), findsOneWidget);
      expect(find.text('0°C'), findsWidgets);
      expect(find.textContaining('本地示例气象'), findsOneWidget);
      expect(find.text('0.00 CNY'), findsOneWidget);
      expect(find.text('128.50 CNY'), findsOneWidget);
      expect(find.text('海风队'), findsOneWidget);
      expect(find.text('0'), findsNWidgets(2));
      expect(find.text('暂无实时传感器数据，仅展示摘要。'), findsOneWidget);

      // Tapping restaurant slot selects it and shows non-auto-booking disclaimer without sending.
      await t.ensureVisible(find.text('18:30'));
      await t.tap(find.text('18:30'));
      await t.pumpAndSettle();
      expect(promptSent, isNull);
      expect(find.textContaining('不会自动预订'), findsOneWidget);
      await t.tap(find.text('按此时段继续'));
      expect(promptSent, contains('18:30'));
    });

    testWidgets('shopping, quiz correctness & hint, calculator & math-explorer curves render accurately', (t) async {
      String? promptSent;
      await t.pumpWidget(_host(Column(
        children: [
          FlutterIuiCard(
            messageId: 'f-shop',
            rev: 0,
            persistState: false,
            onPress: (_, __) async {},
            onPrompt: (p) => promptSent = p,
            root: const {
              'kind': 'shopping',
              'title': '背包推荐',
              'currency': '¥',
              'products': [
                {
                  'name': '轻量化双肩包 20L',
                  'price': 399,
                  'originalPrice': 499,
                  'rating': '4.8',
                  'merchant': '示例旗舰店',
                  'note': '支持 16 寸笔记本独立仓',
                  'cta': '对比规格',
                  'ctaPrompt': '帮我对比轻量化双肩包 20L 的参数',
                },
              ],
            },
          ),
          FlutterIuiCard(
            messageId: 'q-graded',
            rev: 0,
            persistState: false,
            onPress: (_, __) async {},
            onPrompt: (_) {},
            root: const {
              'kind': 'quiz',
              'title': '复数小测',
              'questions': [
                {
                  'q': 'i 的平方是多少？',
                  'hint': '根据虚数单位定义',
                  'options': [
                    {'text': '-1', 'correct': true},
                    {'text': '1', 'correct': false},
                  ],
                  'explanation': '按定义 i^2 = -1。',
                },
              ],
            },
          ),
          FlutterIuiCard(
            messageId: 'math-fn',
            rev: 0,
            persistState: false,
            onPress: (_, __) async {},
            onPrompt: (_) {},
            root: const {
              'kind': 'math-explorer',
              'title': '正弦波形',
              'plot': {
                'mode': 'cartesian',
                'curves': [
                  {'fn': 'sin(x)', 'label': 'y = sin(x)'},
                ],
                'xMin': -3.14,
                'xMax': 3.14,
              },
            },
          ),
        ],
      )));
      await t.pumpAndSettle();

      expect(find.text('¥399'), findsOneWidget);
      expect(find.text('¥499'), findsOneWidget);
      await t.tap(find.text('轻量化双肩包 20L'));
      await t.pumpAndSettle();
      expect(find.text('支持 16 寸笔记本独立仓'), findsOneWidget);
      await t.tap(find.text('对比规格'));
      expect(promptSent, contains('20L'));

      // Quiz hint reveal + graded answer selection
      await t.ensureVisible(find.text('提示'));
      await t.tap(find.text('提示'));
      await t.pumpAndSettle();
      expect(find.text('根据虚数单位定义'), findsOneWidget);
      await t.tap(find.text('-1'));
      await t.pumpAndSettle();
      expect(find.text('按定义 i^2 = -1。'), findsOneWidget);
      expect(find.textContaining('正确 1'), findsOneWidget);

      // Math explorer cartesian plot with `fn` key renders CustomPaint without error
      expect(find.text('y = sin(x)'), findsOneWidget);
      expect(t.takeException(), isNull);
    });
  });

  group('Charts & tables real rendering and interactions', () {
    testWidgets('pie, donut, area, scatter, synchronized scroll & data table work safely', (t) async {
      await t.pumpWidget(_host(Column(
        children: [
          FlutterIuiCard(
            messageId: 'c-donut',
            rev: 0,
            persistState: false,
            onPress: (_, __) async {},
            onPrompt: (_) {},
            root: const {
              'kind': 'chart',
              'title': '开销占比',
              'type': 'donut',
              'labels': ['房租', '餐饮'],
              'series': [
                {'name': '金额', 'type': 'donut', 'data': [3000, 1000]}
              ],
            },
          ),
          FlutterIuiCard(
            messageId: 'c-neg-pie',
            rev: 0,
            persistState: false,
            onPress: (_, __) async {},
            onPrompt: (_) {},
            root: const {
              'kind': 'chart',
              'title': '负值饼图防护',
              'type': 'pie',
              'labels': ['盈', '亏'],
              'series': [
                {'name': '净值', 'type': 'pie', 'data': [100, -40]}
              ],
            },
          ),
          FlutterIuiCard(
            messageId: 'c-scatter',
            rev: 0,
            persistState: false,
            onPress: (_, __) async {},
            onPrompt: (_) {},
            root: const {
              'kind': 'chart',
              'title': '散点',
              'type': 'scatter',
              'series': [
                {
                  'name': '样本',
                  'type': 'scatter',
                  'data': [
                    [2.5, 14],
                    [7.5, 38],
                  ],
                }
              ],
            },
          ),
          FlutterIuiCard(
            messageId: 'c-long-bar-area',
            rev: 0,
            persistState: false,
            onPress: (_, __) async {},
            onPrompt: (_) {},
            root: {
              'kind': 'chart',
              'title': '全年走势',
              'labels': [for (var i = 1; i <= 12; i++) '$i月'],
              'series': [
                {
                  'name': '净额',
                  'type': 'area',
                  'data': [10, -5, null, 20, 0, 15, 8, -3, 12, 18, 9, 25],
                },
              ],
            },
          ),
          FlutterIuiCard(
            messageId: 't-compact',
            rev: 0,
            persistState: false,
            onPress: (_, __) async {},
            onPrompt: (_) {},
            root: {
              'kind': 'table',
              'title': '核对表',
              'columns': ['项', '启用', '值'],
              'rows': [
                for (var i = 0; i < 8; i++) ['条目$i', i.isEven, i == 0 ? 0 : null],
              ],
            },
          ),
        ],
      )));
      await t.pumpAndSettle();

      expect(find.text('4000'), findsOneWidget);
      expect(find.textContaining('75.0%'), findsOneWidget);
      // Tap slice row to focus donut center.
      await t.tap(find.text('餐饮'));
      await t.pumpAndSettle();
      expect(find.text('1000'), findsOneWidget);

      // Negative pie shows clear warning instead of fake arcs.
      expect(find.textContaining('饼图与环形图无法准确表达负值'), findsOneWidget);

      // Table starts compact (5 rows) and expands all 8 rows.
      expect(find.text('条目6'), findsNothing);
      await t.ensureVisible(find.byKey(const ValueKey('iui-table-expand')));
      await t.tap(find.byKey(const ValueKey('iui-table-expand')));
      await t.pumpAndSettle();
      expect(find.text('条目6'), findsOneWidget);
      expect(find.text('✓'), findsWidgets);

      // Synchronized data table toggle on chart works.
      await t.ensureVisible(find.byKey(const ValueKey('iui-chart-table-toggle')).last);
      await t.tap(find.byKey(const ValueKey('iui-chart-table-toggle')).last);
      await t.pumpAndSettle();
      expect(find.text('12月'), findsWidgets);
    });
  });

  group('New 8 assistant kinds & interactive state', () {
    testWidgets('all 8 assistant cards render & respond cleanly to interactions', (t) async {
      await t.pumpWidget(_host(Column(
        children: [
          FlutterIuiCard(
            messageId: 'a-1',
            rev: 0,
            persistState: false,
            onPress: (_, __) async {},
            onPrompt: (_) {},
            root: const {
              'kind': 'agenda',
              'title': '今日安排',
              'date': '周三',
              'items': [
                {'time': '09:30', 'leaveAt': '08:45', 'title': '早会', 'note': '带报价单'},
                {'time': '14:00', 'title': '体检', 'status': 'conflict'},
              ],
            },
          ),
          FlutterIuiCard(
            messageId: 'a-2',
            rev: 0,
            persistState: false,
            onPress: (_, __) async {},
            onPrompt: (_) {},
            root: const {
              'kind': 'itinerary',
              'title': '去虹桥站',
              'origin': '西湖',
              'destination': '虹桥站',
              'totalDuration': '1h 15m',
              'legs': [
                {'mode': 'metro', 'title': '地铁 2 号线', 'from': '西湖', 'to': '东站', 'buffer': '15m'},
                {'mode': 'rail', 'title': 'G124', 'from': '东站', 'to': '虹桥', 'platform': '6B'},
                {'mode': 'walk', 'title': '出站步行', 'from': '虹桥', 'to': '西厅'},
              ],
            },
          ),
          FlutterIuiCard(
            messageId: 'a-3',
            rev: 0,
            persistState: false,
            onPress: (_, __) async {},
            onPrompt: (_) {},
            root: const {
              'kind': 'decision',
              'title': '方案选择',
              'recommendation': '推荐方案 A',
              'options': [
                {
                  'title': '方案 A',
                  'fields': [
                    {'label': '网络', 'value': '离线'},
                    {'label': '耗时', 'value': '10 分钟'},
                  ],
                  'pros': ['更省心'],
                },
                {
                  'title': '方案 B',
                  'fields': [
                    {'label': '网络', 'value': '离线'},
                    {'label': '耗时', 'value': '25 分钟'},
                  ],
                },
              ],
            },
          ),
          FlutterIuiCard(
            messageId: 'a-4',
            rev: 0,
            persistState: false,
            onPress: (_, __) async {},
            onPrompt: (_) {},
            root: const {
              'kind': 'budget',
              'title': '出差预算',
              'currency': '¥',
              'totalBudget': 2000,
              'spent': 1400,
              'categories': [
                {'label': '高铁', 'allocated': 1000, 'spent': 900},
                {'label': '餐饮', 'allocated': 1000, 'spent': 500},
              ],
            },
          ),
          FlutterIuiCard(
            messageId: 'a-5',
            rev: 0,
            persistState: false,
            onPress: (_, __) async {},
            onPrompt: (_) {},
            root: const {
              'kind': 'study-steps',
              'mode': 'practice',
              'title': '逐步推导',
              'problem': '求 2x + 3 = 7 的解',
              'steps': [
                {'title': '移项', 'hint': '两边同时减 3', 'content': '2x = 4'},
                {'title': '求解', 'content': 'x = 2'},
              ],
              'answer': 'x = 2',
            },
          ),
          FlutterIuiCard(
            messageId: 'a-6',
            rev: 0,
            persistState: false,
            onPress: (_, __) async {},
            onPrompt: (_) {},
            root: const {
              'kind': 'file-diff',
              'title': '配置更新',
              'path': 'lib/config.dart',
              'lines': [' const a = 1;', '-const b = 2;', '+const b = 3;'],
            },
          ),
          FlutterIuiCard(
            messageId: 'a-7',
            rev: 0,
            persistState: false,
            onPress: (_, __) async {},
            onPrompt: (_) {},
            root: const {
              'kind': 'follow-up',
              'title': '待回信',
              'items': [
                {
                  'title': '确认周五议程',
                  'contact': '林老师',
                  'status': 'needs-reply',
                  'draft': '周五上午十点可以，请按原计划推进。',
                },
              ],
            },
          ),
          FlutterIuiCard(
            messageId: 'a-8',
            rev: 0,
            persistState: false,
            onPress: (_, __) async {},
            onPrompt: (_) {},
            root: const {
              'kind': 'sources',
              'title': '参考来源',
              'items': [
                {
                  'id': '1',
                  'title': '本地说明文档',
                  'source': 'docs/readme.md',
                  'quote': '所有本地卡片均在离线环境下完成渲染。',
                  'verified': true,
                },
              ],
            },
          ),
        ],
      )));
      await t.pumpAndSettle();

      expect(find.textContaining('出发 08:45'), findsOneWidget);
      expect(find.text('1h 15m'), findsOneWidget);
      expect(find.text('¥600'), findsOneWidget);

      // Decision: toggle differences only hides identical row "网络"
      expect(find.text('网络'), findsNWidgets(2));
      await t.ensureVisible(find.byKey(const ValueKey('iui-decision-diff-only')));
      await t.tap(find.byKey(const ValueKey('iui-decision-diff-only')));
      await t.pumpAndSettle();
      expect(find.text('网络'), findsNothing);
      expect(find.text('耗时'), findsNWidgets(2));

      // Study steps: reveal step 2 & final answer
      await t.ensureVisible(find.byKey(const ValueKey('iui-study-next')));
      await t.tap(find.byKey(const ValueKey('iui-study-next')));
      await t.pumpAndSettle();
      expect(find.text('求解'), findsOneWidget);
      await t.tap(find.byKey(const ValueKey('iui-study-answer-toggle')));
      await t.pumpAndSettle();
      expect(find.text('x = 2'), findsWidgets);

      // Follow-up: expand draft
      await t.ensureVisible(find.text('确认周五议程'));
      await t.tap(find.text('确认周五议程'));
      await t.pumpAndSettle();
      expect(find.textContaining('周五上午十点可以'), findsOneWidget);

      // Sources: expand excerpt
      await t.ensureVisible(find.text('本地说明文档'));
      await t.tap(find.text('本地说明文档'));
      await t.pumpAndSettle();
      expect(find.textContaining('离线环境下完成渲染'), findsOneWidget);
    });
  });

  group('Multi-card isolation, async restore race & legacy compatibility', () {
    testWidgets('two tasks cards in one message isolate state, legacy key restores, and async restore never overwrites user tap', (t) async {
      final delayedRestore = Completer<Map<String, Object?>?>();
      final savedByKey = <String, Map<String, Object?>>{
        'tasks-legacy1': {'d0': true},
      };

      messenger.setMockMethodCallHandler(mozeFrontendChannel, (call) async {
        if (call.method == 'getWidgetState') {
          final key = (call.arguments as Map)['key'] as String;
          if (key.contains('race1')) {
            return delayedRestore.future;
          }
          return savedByKey[key] ?? <String, Object?>{};
        }
        if (call.method == 'saveWidgetState') {
          final args = call.arguments as Map;
          savedByKey[args['key'] as String] =
              Map<String, Object?>.from(args['state'] as Map);
          return null;
        }
        return null;
      });

      // 1) Two tasks cards in same message
      await t.pumpWidget(_host(Column(
        children: [
          FlutterIuiCard(
            messageId: 'same-msg',
            cardIndex: 0,
            stateScope: 'wsA',
            rev: 0,
            onPress: (_, __) async {},
            onPrompt: (_) {},
            root: const {
              'kind': 'tasks',
              'items': [
                {'label': '第一张卡片任务', 'done': false},
              ],
            },
          ),
          FlutterIuiCard(
            messageId: 'same-msg',
            cardIndex: 1,
            stateScope: 'wsA',
            rev: 0,
            onPress: (_, __) async {},
            onPrompt: (_) {},
            root: const {
              'kind': 'tasks',
              'items': [
                {'label': '第二张卡片任务', 'done': false},
              ],
            },
          ),
        ],
      )));
      await t.pumpAndSettle();

      await t.tap(find.text('第一张卡片任务'));
      await t.pumpAndSettle();
      final boxes = t.widgetList<CheckboxListTile>(find.byType(CheckboxListTile)).toList();
      expect(boxes[0].value, isTrue);
      expect(boxes[1].value, isFalse);

      // 2) Legacy single-card compatibility
      await t.pumpWidget(_host(FlutterIuiCard(
        messageId: 'legacy1',
        cardIndex: 0,
        stateScope: 'ws-upgrade',
        rev: 0,
        onPress: (_, __) async {},
        onPrompt: (_) {},
        root: const {
          'kind': 'tasks',
          'items': [
            {'label': '旧版单卡任务', 'done': false},
          ],
        },
      )));
      await t.pumpAndSettle();
      expect(
        t.widget<CheckboxListTile>(find.byType(CheckboxListTile)).value,
        isTrue,
      );

      // 3) Async restore race: user taps d0 -> true BEFORE getWidgetState returns {d0: false, d1: true}
      await t.pumpWidget(_host(FlutterIuiCard(
        messageId: 'race1',
        cardIndex: 0,
        stateScope: 'ws-race',
        rev: 0,
        onPress: (_, __) async {},
        onPrompt: (_) {},
        root: const {
          'kind': 'tasks',
          'items': [
            {'label': '并发项0', 'done': false},
            {'label': '并发项1', 'done': false},
          ],
        },
      )));
      await t.pump();
      await t.tap(find.text('并发项0'));
      await t.pump();
      delayedRestore.complete({'d0': false, 'd1': true});
      await t.pumpAndSettle();

      final raceBoxes =
          t.widgetList<CheckboxListTile>(find.byType(CheckboxListTile)).toList();
      expect(raceBoxes[0].value, isTrue);
      expect(raceBoxes[1].value, isTrue);
    });
  });

  group('Real FlutterChatPage integration, pairedPhone safety, Settings preview & responsive themes', () {
    testWidgets('FlutterChatPage renders streaming placeholder then settles multi-card message without losing state', (t) async {
      final events = StreamController<Map<String, Object?>>.broadcast();
      addTearDown(events.close);

      var messages = <Map<String, Object?>>[
        {
          'id': 'u1',
          'role': 'user',
          'kind': 'text',
          'text': '整理今天日程和预算',
          'createdAt': 1000,
        },
        {
          'id': 'b1',
          'role': 'assistant',
          'kind': 'text',
          'text': '先看重点。\n\n```intelligence-ui\n{"kind":"agenda","title":"今日日程","items":[{"time":"10:00","leaveAt":"09:15","title":"评审会","note":"带报价单"}]}\n```\n\n```intelligence-ui\n{"kind":"budget","title":"交通预算"',
          'streaming': true,
          'createdAt': 2000,
        },
      ];

      messenger.setMockMethodCallHandler(mozeFrontendChannel, (call) async {
        switch (call.method) {
          case 'getActiveWorkspace':
            return {'mode': 'local'};
          case 'getChatSnapshot':
            return {
              'threadId': 't-iui',
              'botId': 'bot-1',
              'ownerName': '助理',
              'threads': [
                {'threadId': 't-iui', 'title': '日程与预算', 'busy': true}
              ],
              'messages': messages,
              'busy': true,
            };
          case 'getChatDraft':
            return '';
          case 'getChatAttachmentsDraft':
            return <Object?>[];
          case 'getWidgetState':
            return <String, Object?>{};
          default:
            return null;
        }
      });

      await t.pumpWidget(MaterialApp(
        locale: const Locale('zh'),
        supportedLocales: const [Locale('en'), Locale('zh')],
        localizationsDelegates: GlobalMaterialLocalizations.delegates,
        theme: buildMozeTheme(Brightness.dark, amoled: true),
        home: const FlutterChatPage(botId: 'bot-1', threadId: 't-iui'),
      ));
      for (var i = 0; i < 6; i++) {
        await t.pump(const Duration(milliseconds: 50));
      }

      expect(find.text('今日日程'), findsOneWidget);
      expect(find.byKey(const ValueKey('iui-streaming-placeholder')), findsOneWidget);
      expect(find.textContaining('"交通预算"'), findsNothing);
      expect(t.takeException(), isNull);
    });

    testWidgets('pairedPhone blocks external link opening on sources and previewOnly hides actions', (t) async {
      final methods = <String>[];
      messenger.setMockMethodCallHandler(mozeFrontendChannel, (call) async {
        methods.add(call.method);
        return null;
      });

      const payload = '''```intelligence-ui
{"kind":"sources","title":"来源","items":[{"id":"1","title":"外链文档","url":"https://example.invalid/doc","quote":"摘录"}]}
```''';

      await t.pumpWidget(_host(MozePairedMessageContent(
        messageId: 'peer-1',
        text: payload,
        own: false,
        onUseDraft: (_) => true,
      )));
      await t.pumpAndSettle();

      await t.tap(find.text('外链文档'));
      await t.pumpAndSettle();
      expect(find.text('摘录'), findsOneWidget);
      expect(find.text('Open link'), findsNothing);
      expect(find.text('打开链接'), findsNothing);
      expect(methods, isEmpty);
    });

    testWidgets('Settings Intelligence UI Preview examples opens safely without modifying frequency or WidgetStore', (t) async {
      final writes = <String>[];
      messenger.setMockMethodCallHandler(mozeFrontendChannel, (call) async {
        if (call.method == 'getActiveWorkspace') return {'mode': 'local'};
        if (call.method == 'getAiSettings') {
          return {
            'iuiFrequency': 'auto',
            'engines': [
              {
                'instanceId': 'local',
                'name': 'Local',
                'models': [
                  {'id': 'm1', 'name': 'Model 1', 'ready': true},
                ],
                'ready': true,
              },
            ],
          };
        }
        if (call.method == 'saveIuiFrequency' || call.method == 'saveWidgetState') {
          writes.add(call.method);
          return true;
        }
        if (call.method == 'getWidgetState') return <String, Object?>{};
        return null;
      });

      t.view.devicePixelRatio = 1;
      t.view.physicalSize = const Size(390, 844);
      addTearDown(t.view.reset);

      await t.pumpWidget(MaterialApp(
        locale: const Locale('zh'),
        supportedLocales: const [Locale('en'), Locale('zh')],
        localizationsDelegates: GlobalMaterialLocalizations.delegates,
        theme: buildMozeTheme(Brightness.light, amoled: false),
        home: const AiSettingsPage(),
      ));
      await t.pumpAndSettle();

      await t.tap(find.byKey(const ValueKey('model-more')));
      await t.pumpAndSettle();
      await t.tap(find.text('智能卡片'));
      await t.pumpAndSettle();
      await t.tap(find.byKey(const ValueKey('iui-preview-examples')));
      await t.pumpAndSettle();

      expect(find.text('智能卡片示例预览'), findsOneWidget);
      expect(find.textContaining('不会保存状态'), findsOneWidget);
      expect(writes, isEmpty);
    });

    testWidgets('280dp, 320dp, 900dp, 2.0x textScale and dark AMOLED render without overflow', (t) async {
      for (final size in [
        const Size(280, 640),
        const Size(320, 680),
        const Size(900, 760),
      ]) {
        t.view.devicePixelRatio = 1;
        t.view.physicalSize = size;
        await t.pumpWidget(_host(
          Column(
            children: const [
              FlutterIuiCard(
                messageId: 'resp-kv',
                rev: 0,
                persistState: false,
                onPress: _noopPress,
                onPrompt: _noopPrompt,
                root: {
                  'kind': 'kv',
                  'title': '连接端点信息（窄屏大字测试长标题折行）',
                  'items': [
                    {'label': '服务地址与端口', 'value': 'http://127.0.0.1:8801/api/v1/status', 'copyable': true},
                  ],
                },
              ),
              FlutterIuiCard(
                messageId: 'resp-dash',
                rev: 0,
                persistState: false,
                onPress: _noopPress,
                onPrompt: _noopPrompt,
                root: {
                  'kind': 'dashboard',
                  'title': '关键指标',
                  'metrics': [
                    {'label': '吞吐率', 'value': '18.4 tok/s', 'delta': '+12%', 'tone': 'up'},
                    {'label': '平均延迟', 'value': '42 ms', 'delta': '-8%', 'tone': 'up'},
                  ],
                },
              ),
              FlutterIuiCard(
                messageId: 'resp-chart',
                rev: 0,
                persistState: false,
                onPress: _noopPress,
                onPrompt: _noopPrompt,
                root: {
                  'kind': 'chart',
                  'title': '趋势',
                  'labels': ['一月', '二月', '三月'],
                  'series': [
                    {'name': '收入', 'type': 'bar', 'data': [120, 140, 160]},
                    {'name': '支出', 'type': 'line', 'data': [80, 90, 75]},
                  ],
                },
              ),
            ],
          ),
          brightness: Brightness.dark,
          amoled: true,
          textScale: size.width <= 320 ? 2.0 : 1.0,
        ));
        await t.pumpAndSettle();
        expect(t.takeException(), isNull);
      }
      addTearDown(t.view.reset);
    });
  });
}

Future<void> _noopPress(String _, Map<String, Object?> __) async {}
void _noopPrompt(String _) {}
