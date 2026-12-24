import 'dart:convert';
import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter_math_fork/flutter_math.dart' as fm;
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:openmausbot_flutter/core/moze_bridge.dart';
import 'package:openmausbot_flutter/features/iui/iui_card.dart';
import 'package:openmausbot_flutter/features/v070/v070.dart';
import 'package:openmausbot_flutter/iui_math_plot.dart';
import 'package:openmausbot_flutter/main.dart'
    show AiSettingsPage, FlutterChatPage;
import 'package:openmausbot_flutter/widgets/chat_markdown.dart';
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

Future<void> _noopPress(String _, Map<String, Object?> __) async {}
void _noopPrompt(String _) {}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  final messenger =
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;

  setUp(() {
    MozeAssistant700Store.shared.resetForTest();
    MozeV070IslandCoordinator.shared.resetForTest();
    MozeV070VoiceService.shared.clearCandidate();
  });

  tearDown(() async {
    MozeAssistant700Store.shared.resetForTest();
    MozeV070IslandCoordinator.shared.resetForTest();
    MozeV070VoiceService.shared.clearCandidate();
    await MozeV070Native.disposeForTest();
    messenger.setMockMethodCallHandler(mozeFrontendChannel, null);
    for (final suffix in ['chat-events', 'v070-events']) {
      messenger.setMockMethodCallHandler(
        MethodChannel('com.openmausbot.android/frontend/$suffix'),
        null,
      );
    }
  });

  group('Math parser & 4 visual plans verification', () {
    test(
        'evaluateMathExpression evaluates formulas accurately and enforces complexity bounds',
        () {
      expect(evaluateMathExpression('3*x^2 + 2*x', {'x': 0}), closeTo(0, 1e-6));
      expect(evaluateMathExpression('3*x^2 + 2*x', {'x': 0.5}),
          closeTo(1.75, 1e-6));
      expect(
          evaluateMathExpression('3*x^2 + 2*x', {'x': 1}), closeTo(5.0, 1e-6));
      expect(evaluateMathExpression('1/0', const {}), isNull);
      expect(
          evaluateMathExpression('${'(' * 40}1${')' * 40}', const {}), isNull);
      expect(evaluateMathExpression('1+${'1+' * 300}1', const {}), isNull);
    });

    test(
        'buildIuiVisualPlan computes true coordinates for function, geometry, vector, and number-line and rejects invalid geometry/intervals',
        () {
      // 1) Function with shaded integral and numerical tangent
      final fnPlan = buildIuiVisualPlan({
        'type': 'function',
        'curves': [
          {'expr': '3*x^2 + 2*x', 'label': 'y = 3x² + 2x'},
        ],
        'shade': [
          {'from': 0, 'to': 1, 'expr': '3*x^2 + 2*x', 'label': 'S = 2'},
        ],
        'tangents': [
          {'at': 1, 'expr': '3*x^2 + 2*x', 'label': 'tangent at x=1'},
        ],
        'points': [
          {'x': 1, 'label': '(1, 5)'},
        ],
        'domain': [-0.5, 1.5],
      });
      expect(fnPlan, isA<IuiFunctionVisualPlan>());
      final fn = fnPlan as IuiFunctionVisualPlan;
      expect(fn.shades.first.upper.first.dx, closeTo(0, 1e-6));
      expect(fn.shades.first.upper.first.dy, closeTo(0, 1e-6));
      expect(fn.shades.first.upper.last.dx, closeTo(1, 1e-6));
      expect(fn.shades.first.upper.last.dy, closeTo(5, 1e-6));
      // Derivative of 3x^2 + 2x at x=1 is 6(1)+2 = 8
      expect(fn.tangents.first.atY, closeTo(5.0, 1e-4));
      expect(fn.tangents.first.slope, closeTo(8.0, 1e-2));
      expect(fn.points.first.y, closeTo(5.0, 1e-6));

      // 2) Geometry right triangle + rejection of non-90 rightAngle
      final geoPlan = buildIuiVisualPlan({
        'type': 'geometry',
        'points': [
          {'id': 'C', 'x': 0, 'y': 0},
          {'id': 'B', 'x': 4, 'y': 0},
          {'id': 'A', 'x': 0, 'y': 3},
        ],
        'polygons': [
          {
            'points': ['C', 'B', 'A']
          },
        ],
        'rightAngles': [
          {'vertex': 'C', 'p1': 'B', 'p2': 'A'},
        ],
      });
      expect(geoPlan, isA<IuiGeometryVisualPlan>());
      expect((geoPlan as IuiGeometryVisualPlan).rightAngles, hasLength(1));

      final fakeRightAngle = buildIuiVisualPlan({
        'type': 'geometry',
        'points': [
          {'id': 'C', 'x': 0, 'y': 0},
          {'id': 'B', 'x': 4, 'y': 0},
          {'id': 'A', 'x': 4, 'y': 3}, // angle at C is ~37 deg, NOT 90 deg!
        ],
        'rightAngles': [
          {'vertex': 'C', 'p1': 'B', 'p2': 'A'},
        ],
      });
      expect(fakeRightAngle, isA<IuiInvalidVisualPlan>());

      // 3) Vector magnitude/angle decomposition & zero vector rejection
      final vecPlan = buildIuiVisualPlan({
        'type': 'vector',
        'vectors': [
          {
            'id': 'F',
            'label': 'F = 20 N',
            'magnitude': 20,
            'angleDeg': 30,
            'components': true
          },
        ],
      });
      expect(vecPlan, isA<IuiVectorVisualPlan>());
      final vec = (vecPlan as IuiVectorVisualPlan).vectors.first;
      expect(vec.dx, closeTo(17.3205, 1e-3));
      expect(vec.dy, closeTo(10.0, 1e-3));

      expect(
        buildIuiVisualPlan({
          'type': 'vector',
          'vectors': [
            {'id': 'Z', 'dx': 0, 'dy': 0},
          ],
        }),
        isA<IuiInvalidVisualPlan>(),
      );

      // 4) Number line intervals + invalid interval rejection
      final nlPlan = buildIuiVisualPlan({
        'type': 'number-line',
        'intervals': [
          {'from': null, 'to': -1, 'rightOpen': true},
          {'from': 3, 'to': null, 'leftOpen': true},
        ],
        'regions': [
          {'from': null, 'to': -1, 'sign': '+'},
          {'from': -1, 'to': 3, 'sign': '-'},
          {'from': 3, 'to': null, 'sign': '+'},
        ],
      });
      expect(nlPlan, isA<IuiNumberLineVisualPlan>());
      final nl = nlPlan as IuiNumberLineVisualPlan;
      expect(nl.intervals[0].from, isNull);
      expect(nl.intervals[0].to, -1);
      expect(nl.intervals[0].rightOpen, isTrue);
      expect(nl.intervals[1].leftOpen, isTrue);
      expect(nl.regions, hasLength(3));

      expect(
        buildIuiVisualPlan({
          'type': 'number-line',
          'intervals': [
            {'from': 5, 'to': 1},
          ],
        }),
        isA<IuiInvalidVisualPlan>(),
      );
      expect(
        buildIuiVisualPlan({'type': 'unknown-3d', 'points': []}),
        isA<IuiInvalidVisualPlan>(),
      );
    });

    test('normalizeIuiSpec maps visual and standalone visual aliases properly',
        () {
      final geo = normalizeIuiSpec({
        'kind': 'geometry',
        'points': [
          {'id': 'A', 'x': 0, 'y': 0},
          {'id': 'B', 'x': 3, 'y': 0},
        ],
      });
      expect(geo['kind'], 'visual');
      expect(geo['visualType'], 'geometry');

      final nl = normalizeIuiSpec({
        'kind': 'number-line',
        'intervals': [
          {'from': -1, 'to': 2, 'leftOpen': true},
        ],
      });
      expect(nl['kind'], 'visual');
      expect(nl['visualType'], 'number-line');
    });

    test(
        'SkillSeeder built-in Intelligence UI JSON examples parse and normalize cleanly',
        () {
      final seederFile = File(
        '${Directory.current.path}/../app/src/main/java/com/openmausbot/android/SkillSeeder.kt',
      );
      expect(seederFile.existsSync(), isTrue);
      final source = seederFile.readAsStringSync();
      final matches = RegExp(
        r'```intelligence-ui\s*([\s\S]*?)```',
      ).allMatches(source);
      expect(matches.length, greaterThanOrEqualTo(2));
      var foundStudy = false;
      for (final m in matches) {
        final rawJson = m.group(1)!.trim();
        final decoded = jsonDecode(rawJson);
        expect(decoded, isA<Map>());
        final norm =
            normalizeIuiSpec(Map<String, Object?>.from(decoded as Map));
        if (norm['kind'] == 'study-steps') {
          foundStudy = true;
          final steps = norm['steps'] as List;
          final fig = (steps.first as Map)['figure'] as Map;
          expect(
            buildIuiVisualPlan(Map<String, Object?>.from(fig)),
            isA<IuiFunctionVisualPlan>(),
          );
        }
      }
      expect(foundStudy, isTrue);
    });
  });

  group(
      'study-steps continuous default, inline order, practice switch & isolation',
      () {
    testWidgets(
        'plain legacy study-steps and rich new study-steps default to continuous full explanation without interruption',
        (t) async {
      await t.pumpWidget(_host(Column(
        children: const [
          FlutterIuiCard(
            messageId: 'legacy-plain',
            rev: 0,
            persistState: false,
            onPress: _noopPress,
            onPrompt: _noopPrompt,
            root: {
              'kind': 'study-steps',
              'title': '旧格式连续讲解',
              'problem': '求 2x + 3 = 7 的解',
              'steps': [
                {'title': '移项', 'content': '2x = 4'},
                {'title': '求解', 'content': 'x = 2'},
              ],
              'answer': '最终解为 x = 2',
            },
          ),
          FlutterIuiCard(
            messageId: 'rich-integral',
            rev: 0,
            persistState: false,
            onPress: _noopPress,
            onPrompt: _noopPrompt,
            root: {
              'kind': 'study-steps',
              'title': '定积分讲解',
              'problem': r'求定积分 $\int_0^1 (3x^2 + 2x)\,dx$。',
              'given': r'被积函数 $f(x)=3x^2+2x$，区间 $[0,1]$',
              'goal': '计算曲线与 x 轴围成的面积',
              'approach': '直接求原函数再用牛顿—莱布尼茨公式最简洁。',
              'steps': [
                {
                  'title': '1. 看清阴影面积并求原函数',
                  'content': '先通过图像确认积分区间上的非负曲边梯形面积。',
                  'figure': {
                    'type': 'function',
                    'curves': [
                      {'expr': '3*x^2 + 2*x', 'label': 'y = 3x² + 2x'},
                    ],
                    'shade': [
                      {
                        'from': 0,
                        'to': 1,
                        'expr': '3*x^2 + 2*x',
                        'label': '面积 = 2'
                      },
                    ],
                    'domain': [-0.3, 1.4],
                    'caption': '图 1：曲线下方的阴影面积',
                  },
                  'formula': r'F(x) = x^3 + x^2',
                  'result': '原函数为 x³ + x²',
                  'why': '常数 C 在 F(1) - F(0) 做差时会相互抵消。',
                  'alt': '连接 (0,0) 与 (1,5) 的梯形面积是 2.5，结果 2 略小于 2.5 合理。',
                },
              ],
              'answer': '定积分的结果为 **2**。',
              'check': '求导验算：(x³ + x²)\' = 3x² + 2x，与被积函数一致。',
              'pitfall': '切勿忘记除以新幂次。',
            },
          ),
        ],
      )));
      await t.pumpAndSettle();

      // Both old & new default to continuous: all steps and answers visible, no forced Next Step button!
      expect(find.byKey(const ValueKey('iui-study-next')), findsNothing);
      expect(find.text('移项'), findsOneWidget);
      expect(find.text('求解'), findsOneWidget);
      expect(find.textContaining('最终解为 x = 2'), findsOneWidget);

      expect(find.text('1. 看清阴影面积并求原函数'), findsOneWidget);
      expect(find.textContaining('直接求原函数再用牛顿—莱布尼茨公式'), findsOneWidget);
      expect(find.textContaining('定积分的结果为'), findsOneWidget);
      expect(find.textContaining('求导验算'), findsOneWidget);
      expect(find.textContaining('切勿忘记除以新幂次'), findsOneWidget);
      expect(find.byType(fm.Math), findsWidgets);

      // Verify exact inline reading order: text -> figure -> derivation -> answer
      final textTop = t.getTopLeft(find.textContaining('先通过图像确认积分区间')).dy;
      final figTop = t.getTopLeft(find.byType(IuiStudyVisual)).dy;
      final formulaTop = t.getTopLeft(find.byType(fm.Math).last).dy;
      final answerTop = t.getTopLeft(find.textContaining('定积分的结果为')).dy;
      expect(textTop, lessThan(figTop));
      expect(figTop, lessThan(formulaTop));
      expect(formulaTop, lessThan(answerTop));

      // In-place "为什么" & "换个角度" expand without losing existing content
      expect(find.textContaining('常数 C 在 F(1) - F(0)'), findsNothing);
      await t.ensureVisible(find.byKey(const ValueKey('iui-study-why-0')).last);
      await t.tap(find.byKey(const ValueKey('iui-study-why-0')).last);
      await t.pumpAndSettle();
      expect(find.textContaining('常数 C 在 F(1) - F(0)'), findsOneWidget);
      expect(find.textContaining('定积分的结果为'), findsOneWidget);

      await t.ensureVisible(find.byKey(const ValueKey('iui-study-alt-0')).last);
      await t.tap(find.byKey(const ValueKey('iui-study-alt-0')).last);
      await t.pumpAndSettle();
      expect(find.textContaining('梯形面积是 2.5'), findsOneWidget);

      // Open zoom dialog on inline figure and return cleanly
      await t.ensureVisible(find.byKey(const ValueKey('iui-visual-zoom')));
      await t.tap(find.byKey(const ValueKey('iui-visual-zoom')));
      await t.pumpAndSettle();
      expect(find.byType(InteractiveViewer), findsOneWidget);
      await t.tap(find.byKey(const ValueKey('iui-visual-zoom-close')));
      await t.pumpAndSettle();
      expect(find.byType(InteractiveViewer), findsNothing);
      expect(find.textContaining('定积分的结果为'), findsOneWidget);
    });

    testWidgets(
        'mode:hint respects spoiler-free prompt; English card uses English labels',
        (t) async {
      await t.pumpWidget(_host(Column(
        children: const [
          FlutterIuiCard(
            messageId: 'hint-only',
            rev: 0,
            persistState: false,
            onPress: _noopPress,
            onPrompt: _noopPrompt,
            root: {
              'kind': 'study-steps',
              'mode': 'hint',
              'problem': '只给思路先别说答案：解 x^2 - 5x + 6 = 0',
              'approach': '想想哪两个数相加得 5、相乘得 6。',
              'steps': [
                {
                  'title': '因式分解',
                  'hint': '写成 (x - a)(x - b) = 0 的形式',
                  'content': '(x-2)(x-3)=0'
                },
              ],
              'answer': 'x = 2 或 x = 3',
            },
          ),
          FlutterIuiCard(
            messageId: 'en-study',
            rev: 0,
            persistState: false,
            onPress: _noopPress,
            onPrompt: _noopPrompt,
            root: {
              'kind': 'study-steps',
              'lang': 'en',
              'problem': 'Solve 3x - 6 = 0.',
              'given': 'Linear equation 3x - 6 = 0',
              'goal': 'Find x',
              'steps': [
                {'title': 'Isolate x', 'content': 'Add 6 and divide by 3.'},
              ],
              'answer': 'x = 2',
            },
          ),
        ],
      )));
      await t.pumpAndSettle();

      // Hint-only hides answer & derivation body by default
      expect(find.textContaining('想想哪两个数相加得 5'), findsOneWidget);
      expect(find.text('x = 2 或 x = 3'), findsNothing);
      expect(find.text('(x-2)(x-3)=0'), findsNothing);

      // English card inside zh MaterialApp uses English labels
      expect(find.text('Try myself'), findsOneWidget);
      expect(find.textContaining('Given:'), findsOneWidget);
      expect(find.textContaining('Goal:'), findsOneWidget);
    });

    testWidgets(
        'switching explain <-> practice persists progress, legacy saved progress restores without reset, and multi-cards isolate',
        (t) async {
      final savedByKey = <String, Map<String, Object?>>{
        'study-legacy-saved': {'study_steps': 2, 'study_answer': false},
      };

      messenger.setMockMethodCallHandler(mozeFrontendChannel, (call) async {
        if (call.method == 'getWidgetState') {
          final key = (call.arguments as Map)['key'] as String;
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

      // 1) Two study-steps cards in same message + one legacy saved card
      await t.pumpWidget(_host(Column(
        children: const [
          FlutterIuiCard(
            messageId: 'multi-study',
            cardIndex: 0,
            stateScope: 'ws1',
            rev: 0,
            onPress: _noopPress,
            onPrompt: _noopPrompt,
            root: {
              'kind': 'study-steps',
              'problem': '卡片一：解 x + 1 = 3',
              'steps': [
                {'title': '卡一步骤一', 'content': '移项'},
                {'title': '卡一步骤二', 'content': '得 x = 2'},
                {'title': '卡一步骤三', 'content': '检验 2 + 1 = 3'},
              ],
              'answer': '卡一答案 x = 2',
            },
          ),
          FlutterIuiCard(
            messageId: 'multi-study',
            cardIndex: 1,
            stateScope: 'ws1',
            rev: 0,
            onPress: _noopPress,
            onPrompt: _noopPrompt,
            root: {
              'kind': 'study-steps',
              'problem': '卡片二：解 y + 4 = 9',
              'steps': [
                {'title': '卡二步骤一', 'content': '移项'},
                {'title': '卡二步骤二', 'content': '得 y = 5'},
              ],
              'answer': '卡二答案 y = 5',
            },
          ),
          FlutterIuiCard(
            messageId: 'legacy-saved',
            cardIndex: 0,
            stateScope: 'ws1',
            rev: 0,
            onPress: _noopPress,
            onPrompt: _noopPrompt,
            root: {
              'kind': 'study-steps',
              'problem': '旧保存进度卡',
              'steps': [
                {'title': '旧步骤一', 'content': '第一步'},
                {'title': '旧步骤二', 'content': '第二步'},
                {'title': '旧步骤三', 'content': '第三步'},
              ],
              'answer': '旧卡最终答案',
            },
          ),
        ],
      )));
      await t.pumpAndSettle();

      // Legacy saved card automatically resumed practice at step 2 without reset!
      expect(find.text('旧步骤一'), findsOneWidget);
      expect(find.text('旧步骤二'), findsOneWidget);
      expect(find.text('旧步骤三'), findsNothing);
      expect(find.text('旧卡最终答案'), findsNothing);

      // Card 0 & Card 1 start in continuous mode
      expect(find.text('卡一步骤三'), findsOneWidget);
      expect(find.text('卡二步骤二'), findsOneWidget);

      // Switch Card 0 to "自己试" -> collapses to step 1, Card 1 stays continuous!
      await t.ensureVisible(
          find.byKey(const ValueKey('iui-study-mode-toggle')).first);
      await Scrollable.ensureVisible(
          t.element(find.byKey(const ValueKey('iui-study-mode-toggle')).first),
          alignment: .5);
      await t.pumpAndSettle();
      expect(
          find
              .byKey(const ValueKey('iui-study-mode-toggle'))
              .first
              .hitTestable(),
          findsOneWidget);
      await t.tap(find.byKey(const ValueKey('iui-study-mode-toggle')).first);
      await t.pumpAndSettle();
      expect(find.text('卡一步骤二'), findsNothing);
      expect(find.text('卡二步骤二'), findsOneWidget);

      // Step Card 0 to step 2 -> switch back to full -> switch back to practice -> remembers step 2!
      await Scrollable.ensureVisible(
          t.element(find.byKey(const ValueKey('iui-study-next')).first),
          alignment: .5);
      await t.pumpAndSettle();
      expect(find.byKey(const ValueKey('iui-study-next')).first.hitTestable(),
          findsOneWidget);
      await t.tap(find.byKey(const ValueKey('iui-study-next')).first);
      await t.pumpAndSettle();
      expect(find.text('卡一步骤二'), findsOneWidget);

      await Scrollable.ensureVisible(
          t.element(find.byKey(const ValueKey('iui-study-mode-toggle')).first),
          alignment: .5);
      await t.pumpAndSettle();
      expect(
          find
              .byKey(const ValueKey('iui-study-mode-toggle'))
              .first
              .hitTestable(),
          findsOneWidget);
      await t.tap(find.byKey(const ValueKey('iui-study-mode-toggle')).first);
      await t.pumpAndSettle();
      expect(find.text('卡一步骤三'), findsOneWidget);

      await Scrollable.ensureVisible(
          t.element(find.byKey(const ValueKey('iui-study-mode-toggle')).first),
          alignment: .5);
      await t.pumpAndSettle();
      expect(
          find
              .byKey(const ValueKey('iui-study-mode-toggle'))
              .first
              .hitTestable(),
          findsOneWidget);
      await t.tap(find.byKey(const ValueKey('iui-study-mode-toggle')).first);
      await t.pumpAndSettle();
      expect(find.text('卡一步骤二'), findsOneWidget);
      expect(find.text('卡一步骤三'), findsNothing);

      final k0 = iuiScopeStateKey(
        kind: 'study-steps',
        messageId: 'multi-study',
        cardIndex: 0,
        stateScope: 'ws1',
      );
      expect(savedByKey[k0]?['study_mode'], 'practice');
      expect(savedByKey[k0]?['study_steps'], 2);
    });
  });

  group(
      'Broken figures, 4 standalone visuals, FlutterChatPage reading flow, paired safety & Settings preview',
      () {
    testWidgets(
        'malformed visual fails safely without losing surrounding study steps or answer',
        (t) async {
      await t.pumpWidget(_host(FlutterIuiCard(
        messageId: 'bad-fig',
        rev: 0,
        persistState: false,
        onPress: _noopPress,
        onPrompt: _noopPrompt,
        root: const {
          'kind': 'study-steps',
          'problem': '题干：验证图坏时讲题仍完整。',
          'steps': [
            {
              'title': '推导步骤',
              'content': '这里的文字说明依然保持完整。',
              'figure': {
                'type': 'geometry',
                'points': [
                  {'id': 'A', 'x': 0, 'y': 0},
                  {'id': 'B', 'x': 4, 'y': 0},
                  {'id': 'C', 'x': 4, 'y': 3},
                ],
                'rightAngles': [
                  {'vertex': 'A', 'p1': 'B', 'p2': 'C'}, // Not 90 deg at A!
                ],
                'alt': '直角标注数据存在矛盾',
              },
              'formula': r'x^2 + y^2 = r^2',
            },
          ],
          'answer': '最终答案完整保留。',
        },
      )));
      await t.pumpAndSettle();

      expect(
          find.byKey(const ValueKey('iui-visual-unavailable')), findsOneWidget);
      expect(find.text('直角标注数据存在矛盾'), findsOneWidget);
      expect(find.text('这里的文字说明依然保持完整。'), findsOneWidget);
      expect(find.textContaining('最终答案完整保留。'), findsOneWidget);
      expect(t.takeException(), isNull);
    });

    testWidgets(
        'standalone visual kinds (function, geometry, vector, number-line) render and interact cleanly',
        (t) async {
      await t.pumpWidget(_host(Column(
        children: const [
          FlutterIuiCard(
            messageId: 'v-fn',
            rev: 0,
            persistState: false,
            onPress: _noopPress,
            onPrompt: _noopPrompt,
            root: {
              'kind': 'visual',
              'type': 'function',
              'title': '定积分曲线',
              'curves': [
                {'expr': '3*x^2 + 2*x', 'label': 'y = 3x²+2x'},
              ],
              'shade': [
                {'from': 0, 'to': 1, 'expr': '3*x^2 + 2*x', 'label': 'S = 2'},
              ],
              'domain': [-0.4, 1.4],
            },
          ),
          FlutterIuiCard(
            messageId: 'v-geo',
            rev: 0,
            persistState: false,
            onPress: _noopPress,
            onPrompt: _noopPrompt,
            root: {
              'kind': 'geometry',
              'title': '直角三角形',
              'points': [
                {'id': 'C', 'x': 0, 'y': 0, 'label': 'C'},
                {'id': 'B', 'x': 4, 'y': 0, 'label': 'B'},
                {'id': 'A', 'x': 0, 'y': 3, 'label': 'A'},
              ],
              'polygons': [
                {
                  'points': ['C', 'B', 'A']
                },
              ],
              'rightAngles': [
                {'vertex': 'C', 'p1': 'B', 'p2': 'A'},
              ],
            },
          ),
          FlutterIuiCard(
            messageId: 'v-vec',
            rev: 0,
            persistState: false,
            onPress: _noopPress,
            onPrompt: _noopPrompt,
            root: {
              'kind': 'vector',
              'title': '受力分解',
              'body': {'type': 'block', 'label': 'm'},
              'vectors': [
                {
                  'id': 'F',
                  'label': 'F = 20 N',
                  'magnitude': 20,
                  'angleDeg': 30,
                  'components': true
                },
              ],
            },
          ),
          FlutterIuiCard(
            messageId: 'v-nl',
            rev: 0,
            persistState: false,
            onPress: _noopPress,
            onPrompt: _noopPrompt,
            root: {
              'kind': 'number-line',
              'title': '解集数轴',
              'intervals': [
                {'from': null, 'to': -1, 'rightOpen': true, 'label': 'x < -1'},
                {'from': 3, 'to': null, 'leftOpen': true, 'label': 'x > 3'},
              ],
            },
          ),
        ],
      )));
      await t.pumpAndSettle();

      expect(find.byType(IuiStudyVisual), findsNWidgets(4));
      expect(find.text('y = 3x²+2x'), findsOneWidget);
      expect(find.text('F = 20 N'), findsOneWidget);
      expect(find.text('x < -1'), findsOneWidget);

      // Tap legend item on vector diagram -> shows component readout
      await t.ensureVisible(find.text('F = 20 N'));
      await t.tap(find.text('F = 20 N'));
      await t.pumpAndSettle();
      expect(find.textContaining('θ=30°'), findsOneWidget);
      expect(t.takeException(), isNull);
    });

    testWidgets(
        'FlutterChatPage renders multi-fence study walkthrough, reaches first & last, and scrolling down never jumps back to bottom',
        (t) async {
      final msgJson = jsonEncode({
        'kind': 'study-steps',
        'title': '定积分完整推导',
        'problem': r'已知 $f(x) = 3x^2 + 2x$，求 $\int_0^1 f(x)\,dx$。',
        'given': r'$f(x)=3x^2+2x$，积分区间 $[0, 1]$',
        'goal': '求定积分精确值',
        'approach': '利用幂函数求原函数，再代入上下限作差。',
        'steps': [
          {
            'title': '求原函数并看图像阴影',
            'content': '曲线在 [0,1] 上非负，积分即阴影曲边梯形面积。',
            'figure': {
              'type': 'function',
              'curves': [
                {'expr': '3*x^2 + 2*x', 'label': 'y = 3x² + 2x'},
              ],
              'shade': [
                {'from': 0, 'to': 1, 'expr': '3*x^2 + 2*x', 'label': '面积 = 2'},
              ],
              'domain': [-0.3, 1.4],
              'caption': '图 1：阴影区域',
            },
            'formula':
                r'F(x) = \int (3x^2 + 2x)\,dx = x^3 + x^2 + C_0 - C_0 = x^3 + x^2',
            'why': '为什么常数会消掉？因为 F(1)-F(0) 作差抵消了常数项。',
          },
          {
            'title': '代入上下限',
            'content': '分别代入 x = 1 与 x = 0 后作差。',
            'formula': r'F(1) - F(0) = (1 + 1) - 0 = 2',
          },
          {
            'title': '补充几何对比',
            'content': '下方是直角三角形几何比对示例，确保长文多图也能流畅向下阅读。',
            'figure': {
              'type': 'geometry',
              'points': [
                {'id': 'C', 'x': 0, 'y': 0, 'label': 'C'},
                {'id': 'B', 'x': 4, 'y': 0, 'label': 'B'},
                {'id': 'A', 'x': 0, 'y': 3, 'label': 'A'},
              ],
              'polygons': [
                {
                  'points': ['C', 'B', 'A']
                },
              ],
              'rightAngles': [
                {'vertex': 'C', 'p1': 'B', 'p2': 'A'},
              ],
              'caption': '图 2：几何示例',
            },
          },
        ],
        'answer': '最终结果等于 2。',
        'check': '求导验算得到 3x² + 2x，结果正确。',
      });

      messenger.setMockMethodCallHandler(mozeFrontendChannel, (call) async {
        switch (call.method) {
          case 'getActiveWorkspace':
            return {'mode': 'local'};
          case 'getChatSnapshot':
            return {
              'threadId': 't-study',
              'botId': 'b1',
              'ownerName': '学习助手',
              'threads': [
                {'threadId': 't-study', 'title': '数学讲解', 'busy': false}
              ],
              'messages': [
                {
                  'id': 'u1',
                  'role': 'user',
                  'kind': 'text',
                  'text': '请详细讲解这道定积分题目',
                  'createdAt': 1000,
                },
                {
                  'id': 'b1',
                  'role': 'assistant',
                  'kind': 'text',
                  'text': '下面按完整思路一步步讲清楚：\n\n```intelligence-ui\n$msgJson\n```',
                  'createdAt': 2000,
                },
              ],
              'busy': false,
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

      t.view.devicePixelRatio = 1;
      t.view.physicalSize = const Size(390, 844);
      addTearDown(t.view.reset);

      await t.pumpWidget(MaterialApp(
        locale: const Locale('zh'),
        supportedLocales: const [Locale('en'), Locale('zh')],
        localizationsDelegates: GlobalMaterialLocalizations.delegates,
        theme: buildMozeTheme(Brightness.light, amoled: false),
        home: const FlutterChatPage(botId: 'b1', threadId: 't-study'),
      ));
      for (var i = 0; i < 10; i++) {
        await t.pump(const Duration(milliseconds: 50));
      }

      // Scrollable in reverse list: initially at bottom (answer visible)
      final scrollable =
          t.state<ScrollableState>(find.byType(Scrollable).first);
      final maxExtent = scrollable.position.maxScrollExtent;
      expect(maxExtent, greaterThan(100));
      expect(find.textContaining('最终结果等于 2'), findsOneWidget);

      // Scroll UP to the very top of the study message (first element visible!)
      await t.drag(find.byType(ListView).first, const Offset(0, 900));
      for (var i = 0; i < 8; i++) {
        await t.pump(const Duration(milliseconds: 50));
      }
      await t.drag(find.byType(ListView).first, const Offset(0, 900));
      for (var i = 0; i < 8; i++) {
        await t.pump(const Duration(milliseconds: 50));
      }
      expect(find.text('定积分完整推导'), findsOneWidget);
      final topOffset = scrollable.position.pixels;
      expect(topOffset, greaterThan(200));

      // Scroll DOWNWARD partway to read Step 1 & bring "为什么" into mid-viewport
      await t.drag(find.byType(ListView).first, const Offset(0, -320));
      for (var i = 0; i < 8; i++) {
        await t.pump(const Duration(milliseconds: 50));
      }
      final midOffset = scrollable.position.pixels;
      expect(midOffset, greaterThan(50));

      await t.tap(find.byKey(const ValueKey('iui-study-why-0')));
      await t.pumpAndSettle();
      expect(find.textContaining('为什么常数会消掉'), findsOneWidget);
      // Must NOT jump back to bottom (pixels == 0)
      expect(scrollable.position.pixels, greaterThan(40));

      // Open zoom dialog and close -> must stay at exact reading position, NOT jump to bottom
      await t
          .ensureVisible(find.byKey(const ValueKey('iui-visual-zoom')).first);
      await t.pumpAndSettle();
      final offsetBeforeZoom = scrollable.position.pixels;
      expect(offsetBeforeZoom, greaterThan(40));
      await t.tap(find.byKey(const ValueKey('iui-visual-zoom')).first);
      await t.pumpAndSettle();
      await t.tap(find.byKey(const ValueKey('iui-visual-zoom-close')));
      await t.pumpAndSettle();
      expect(
          (scrollable.position.pixels - offsetBeforeZoom).abs(), lessThan(2));
      expect(scrollable.position.pixels, greaterThan(40));
      expect(t.takeException(), isNull);
    });

    testWidgets(
        'pairedPhone isolates study-steps and blocks malicious oversized visual payloads',
        (t) async {
      final writes = <String>[];
      messenger.setMockMethodCallHandler(mozeFrontendChannel, (call) async {
        writes.add(call.method);
        return null;
      });

      final hugePoints = [
        for (var i = 0; i < 80; i++) {'id': 'P$i', 'x': i, 'y': i},
      ];
      final badPayload = '''```intelligence-ui
${jsonEncode({'kind': 'visual', 'type': 'geometry', 'points': hugePoints})}
```''';

      final validStudy = '''```intelligence-ui
${jsonEncode({
            'kind': 'study-steps',
            'problem': '求 1 + 1',
            'steps': [
              {
                'title': '直接相加',
                'content': '结果如下',
                'figure': {
                  'type': 'number-line',
                  'intervals': [
                    {'from': 0, 'to': 2, 'leftOpen': false, 'rightOpen': true},
                  ],
                },
              },
            ],
            'answer': '2',
          })}
```''';

      await t.pumpWidget(_host(Column(
        children: [
          MozePairedMessageContent(
            messageId: 'peer-bad',
            text: badPayload,
            own: false,
            onUseDraft: null,
          ),
          MozePairedMessageContent(
            messageId: 'peer-ok',
            text: validStudy,
            own: false,
            onUseDraft: null,
          ),
        ],
      )));
      await t.pumpAndSettle();

      // Oversized visual is rejected safely as IuiBrokenCard
      expect(find.byType(IuiBrokenCard), findsOneWidget);
      // Valid read-only study walkthrough renders with figure and never persists state
      expect(find.text('直接相加'), findsOneWidget);
      expect(find.byType(IuiStudyVisual), findsOneWidget);
      expect(writes, isEmpty);
    });

    testWidgets(
        'Settings -> AI -> Intelligence UI -> Preview examples Study area has >=3 illustrated examples, all 4 visual types, English entry, and zero persistence',
        (t) async {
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
        if (call.method == 'saveIuiFrequency' ||
            call.method == 'saveWidgetState' ||
            call.method == 'sendMessage') {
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

      await t
          .ensureVisible(find.byKey(const ValueKey('iui-examples-tab-study')));
      await t.tap(find.byKey(const ValueKey('iui-examples-tab-study')));
      await t.pumpAndSettle();

      // Default Study view shows first illustrated example immediately, and all 4 exist in list
      expect(find.text('定积分与曲边梯形面积'), findsOneWidget);
      expect(find.byType(IuiStudyVisual), findsWidgets);

      // Direct entry chips for all 4 types + English version work cleanly
      for (final tag in ['vector', 'geometry', 'number-line', 'alt_lang']) {
        await t.ensureVisible(find.byKey(ValueKey('iui-study-filter-$tag')));
        await t.tap(find.byKey(ValueKey('iui-study-filter-$tag')));
        await t.pumpAndSettle();
        expect(find.byType(IuiStudyVisual), findsWidgets);
      }

      // English entry actually renders English example content & labels
      expect(
          find.text('Definite Integral & Area Under a Curve'), findsOneWidget);
      expect(find.text('Reverse the derivative to find F(x)'), findsOneWidget);
      expect(find.text('从导数反推原函数'), findsNothing);
      expect(find.text('Try myself'), findsWidgets);
      for (final card in find.byType(FlutterIuiCard).evaluate()) {
        for (final tx in find
            .descendant(
              of: find.byWidget(card.widget),
              matching: find.byType(Text),
            )
            .evaluate()) {
          final w = tx.widget as Text;
          final s = w.data ?? w.textSpan?.toPlainText() ?? '';
          expect(
            RegExp(r'[\u4e00-\u9fff]').hasMatch(s),
            isFalse,
            reason: 'English study sample leaked Chinese text: $s',
          );
        }
      }

      // Interact inside preview without writing to WidgetStore or sending messages
      await Scrollable.ensureVisible(
          t.element(find.byKey(const ValueKey('iui-study-mode-toggle')).first),
          alignment: .5);
      await t.pumpAndSettle();
      expect(
          find
              .byKey(const ValueKey('iui-study-mode-toggle'))
              .first
              .hitTestable(),
          findsOneWidget);
      await t.tap(find.byKey(const ValueKey('iui-study-mode-toggle')).first);
      await t.pumpAndSettle();
      expect(writes, isEmpty);
      expect(t.takeException(), isNull);
    });

    testWidgets(
        'narrow 280dp, 320dp, wide 900dp, large text 1.85x, dark AMOLED & wide formulas render without overflow',
        (t) async {
      for (final size in [
        const Size(280, 640),
        const Size(320, 680),
        const Size(900, 760),
      ]) {
        t.view.devicePixelRatio = 1;
        t.view.physicalSize = size;
        await t.pumpWidget(_host(
          const FlutterIuiCard(
            messageId: 'resp-study',
            rev: 0,
            persistState: false,
            onPress: _noopPress,
            onPrompt: _noopPrompt,
            root: {
              'kind': 'study-steps',
              'title': '窄屏大字与过宽公式测试：定积分 ∫₀¹(3x²+2x)dx 与数轴区间的完整显示',
              'problem':
                  r'已知 $f(x)=3x^2+2x$，在窄屏下测试中文英文混排与长公式 $\frac{1}{1+x}+\frac{2}{2+x}+\frac{3}{3+x}+\frac{4}{4+x}=S$ 的横向滚动。',
              'given': r'$a=0$, $b=1$, $f(x)=3x^2+2x \ge 0$',
              'goal': '验证标题、公式、图与结论不被裁剪',
              'steps': [
                {
                  'title': '积分曲线与阴影',
                  'content': '函数图像如下，所有标签与坐标刻度自动避让或移至图例。',
                  'figure': {
                    'type': 'function',
                    'curves': [
                      {'expr': '3*x^2 + 2*x', 'label': 'y = 3x²+2x'},
                    ],
                    'shade': [
                      {
                        'from': 0,
                        'to': 1,
                        'expr': '3*x^2 + 2*x',
                        'label': 'Area=2'
                      },
                    ],
                    'points': [
                      {'x': 1, 'y': 5, 'label': '(1,5)', 'dropLines': true},
                    ],
                    'domain': [-0.3, 1.4],
                    'caption': '图 1：窄屏下标签自动避让',
                  },
                  'formula':
                      r'\int_0^1 (3x^2 + 2x)\,dx = \left[x^3 + x^2\right]_0^1 = (1^3 + 1^2) - (0^3 + 0^2) = 2',
                },
                {
                  'title': '数轴开闭区间',
                  'content': '负无穷与正无穷方向箭头及空心端点在窄屏下仍可区分。',
                  'figure': {
                    'type': 'number-line',
                    'range': [-4, 6],
                    'intervals': [
                      {
                        'from': null,
                        'to': -1,
                        'rightOpen': true,
                        'label': 'x < -1'
                      },
                      {
                        'from': 3,
                        'to': null,
                        'leftOpen': true,
                        'label': 'x > 3'
                      },
                    ],
                  },
                },
              ],
              'answer': r'最终结果 **2** 与解集 $(-\infty,-1)\cup(3,+\infty)$ 均完整可读。',
            },
          ),
          brightness: Brightness.dark,
          amoled: true,
          textScale: size.width <= 320 ? 1.85 : 1.0,
        ));
        await t.pumpAndSettle();
        expect(t.takeException(), isNull);
      }
      addTearDown(t.view.reset);
    });
  });

  group(
      'Typography hierarchy, clean answer formatting, hint reveal, equation wrapping & mixed CJK/Latin',
      () {
    testWidgets(
        'enforces 22sp/700 title > 18sp/600 step heading > 16.5sp body, left alignment, bottom toggle, and zero box/asterisks on conclusion/given/insight',
        (t) async {
      await t.pumpWidget(_host(const FlutterIuiCard(
        messageId: 'typo-check',
        rev: 0,
        persistState: false,
        onPress: _noopPress,
        onPrompt: _noopPrompt,
        root: {
          'kind': 'study-steps',
          'title': '电流和末速度',
          'problem': '导体棒从静止开始，位移不变，忽略阻力。',
          'given': r'已知：$B$ 与 $I$ 成正比',
          'approach': '先看磁场力随电流如何变化，再由动能定理判断末速度。',
          'steps': [
            {
              'title': '先看磁场力',
              'content': '电流翻倍时，题中磁场强度也翻倍，所以安培力变成原来的 4 倍。',
              'formula': r'F = BIL,\quad B \propto I',
              'why': r'这里 $B$ 和 $I$ 同时翻倍，乘积变为 $2\times 2=4$ 倍。',
            },
            {
              'title': '再看动能',
              'content': r'相同位移下，力做的功变成 4 倍，而动能正比于 $v^2$。',
              'formula': r'Fs = \frac{1}{2}mv^2',
              'result': 'v 变为原来的 2 倍',
            },
          ],
          'answer': '**末速度是原来的 2 倍。** 变为 4 倍的是动能。',
          'check': r"代入 $I'=2I$ 得 $v'=2v$，验证无误。",
          'pitfall': '不要把动能翻 4 倍直接当成速度翻 4 倍。',
        },
      )));
      await t.pumpAndSettle();

      final titleFinder = find.text('电流和末速度');
      final stepFinder = find.text('先看磁场力');
      final bodyFinder = find.textContaining('导体棒从静止开始');
      final toggleFinder = find.byKey(const ValueKey('iui-study-mode-toggle'));
      final conclusionFinder =
          find.byKey(const ValueKey('iui-study-conclusion'));

      final titleWidget = t.widget<Text>(titleFinder);
      final stepWidget = t.widget<Text>(stepFinder);
      final bodyTextWidget = t.widget<Text>(bodyFinder);
      final titleSize = titleWidget.style!.fontSize!;
      final stepSize = stepWidget.style!.fontSize!;
      final bodySize = bodyTextWidget.style!.fontSize!;

      expect(titleSize, 22);
      expect(titleWidget.style!.fontWeight, FontWeight.w700);
      expect(stepSize, 18);
      expect(stepWidget.style!.fontWeight, FontWeight.w600);
      expect(bodySize, 16.5); // 802 reading typography: non-macOS body 16.5sp
      expect(titleSize, greaterThan(stepSize));
      expect(stepSize, greaterThan(bodySize));

      // Title, step index/heading, and body share left alignment; 14px gap below title
      final titleRect = t.getRect(titleFinder);
      final stepNumRect = t.getRect(find.text('1. '));
      final bodyRect = t.getRect(bodyFinder);
      expect((titleRect.left - stepNumRect.left).abs(), lessThan(1.5));
      expect((titleRect.left - bodyRect.left).abs(), lessThan(1.5));
      expect(bodyRect.top - titleRect.bottom, greaterThanOrEqualTo(12.0));

      // "自己试" stays at the very bottom below conclusion, never squeezing title
      final conclusionRect = t.getRect(conclusionFinder);
      final toggleRect = t.getRect(toggleFinder);
      expect(toggleRect.top, greaterThanOrEqualTo(conclusionRect.bottom));

      // No duplicate "已知：已知："
      expect(find.textContaining('已知：已知'), findsNothing);

      // Expand "为什么" and verify no Container/DecoratedBox boxes or vertical bars inside IuiStudyStepsView
      await t.ensureVisible(find.byKey(const ValueKey('iui-study-why-0')));
      await t.tap(find.byKey(const ValueKey('iui-study-why-0')));
      await t.pumpAndSettle();
      expect(find.textContaining('乘积变为'), findsOneWidget);

      final studyViewFinder = find.byType(IuiStudyStepsView);
      expect(
        find.descendant(
          of: studyViewFinder,
          matching: find.byWidgetPredicate(
            (w) => w is Container && w.decoration != null,
          ),
        ),
        findsNothing,
      );
      expect(
        find.descendant(
          of: studyViewFinder,
          matching: find.byWidgetPredicate(
            (w) => w is DecoratedBox && w.decoration is BoxDecoration,
          ),
        ),
        findsNothing,
      );

      // Conclusion renders bold without raw Markdown asterisks and without a boxed "结论：" prefix
      final conclusionText = t.widgetList<Text>(
        find.descendant(of: conclusionFinder, matching: find.byType(Text)),
      );
      final combined = conclusionText
          .map((w) => w.data ?? w.textSpan?.toPlainText() ?? '')
          .join();
      expect(combined, contains('末速度是原来的 2 倍。'));
      expect(combined, isNot(contains('*')));
      expect(combined, isNot(contains('结论：')));
      expect(combined, isNot(contains('Conclusion:')));
      expect(find.byType(Card), findsNothing);
    });

    testWidgets(
        'study-steps uses Moze mobile rounded reading surface in FlutterChatPage without nested Card',
        (t) async {
      final jsonPayload = jsonEncode({
        'kind': 'study-steps',
        'title': '动能定理应用',
        'problem': '物体受恒力作用由静止加速，位移相同。',
        'steps': [
          {
            'title': '列动能定理',
            'content': '合外力做功等于动能变化量。',
            'formula': r'Fs = \frac{1}{2}mv^2'
          },
        ],
        'answer': '**速度与拉力的平方根成正比。**',
      });
      for (final suffix in ['chat-events', 'v070-events']) {
        messenger.setMockMethodCallHandler(
          MethodChannel('com.openmausbot.android/frontend/$suffix'),
          (_) async => null,
        );
      }
      messenger.setMockMethodCallHandler(mozeFrontendChannel, (call) async {
        switch (call.method) {
          case 'getActiveWorkspace':
            return {'mode': 'local'};
          case 'getChatSnapshot':
            return {
              'threadId': 't-reading-surface',
              'botId': 'b1',
              'ownerName': 'Moze 助理',
              'threads': [
                {'threadId': 't-reading-surface', 'title': '物理', 'busy': false}
              ],
              'messages': [
                {
                  'id': 'u1',
                  'role': 'user',
                  'kind': 'text',
                  'text': '为什么速度只翻倍？',
                  'createdAt': 1000
                },
                {
                  'id': 'a1',
                  'role': 'assistant',
                  'kind': 'text',
                  'text': '```intelligence-ui\n$jsonPayload\n```',
                  'createdAt': 2000
                },
              ],
              'busy': false,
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

      t.view.devicePixelRatio = 1;
      t.view.physicalSize = const Size(390, 844);
      addTearDown(t.view.reset);

      await t.pumpWidget(MaterialApp(
        locale: const Locale('zh'),
        supportedLocales: const [Locale('en'), Locale('zh')],
        localizationsDelegates: GlobalMaterialLocalizations.delegates,
        theme: buildMozeTheme(Brightness.light, amoled: false),
        home: const FlutterChatPage(botId: 'b1', threadId: 't-reading-surface'),
      ));
      for (var i = 0; i < 10; i++) {
        await t.pump(const Duration(milliseconds: 50));
      }

      final readingCardPredicate = find.byWidgetPredicate((w) {
        if (w is! DecoratedBox || w.decoration is! ShapeDecoration) {
          return false;
        }
        final shape = (w.decoration as ShapeDecoration).shape;
        return shape is RoundedSuperellipseBorder &&
            shape.borderRadius == BorderRadius.circular(22);
      });
      expect(
        find.ancestor(
            of: find.byType(IuiStudyStepsView), matching: readingCardPredicate),
        findsOneWidget,
      );
      expect(
        find.ancestor(
            of: find.byType(IuiStudyStepsView), matching: find.byType(Card)),
        findsNothing,
      );
    });

    testWidgets(
        'hint mode keeps hints & answer hidden until tapped, preserves 18sp step headings, and switches cleanly to full solution',
        (t) async {
      await t.pumpWidget(_host(const FlutterIuiCard(
        messageId: 'hint-interaction',
        rev: 0,
        persistState: false,
        onPress: _noopPress,
        onPrompt: _noopPrompt,
        root: {
          'kind': 'study-steps',
          'mode': 'hint',
          'title': '因式分解提示',
          'problem': r'解方程 $x^2 - 5x + 6 = 0$，先只给提示。',
          'hint': '找两个和为 5、积为 6 的数。',
          'steps': [
            {
              'title': '分解二次三项式',
              'hint': '试一试 2 和 3 的乘积。',
              'content': '(x - 2)(x - 3) = 0',
              'formula': r'(x - 2)(x - 3) = 0',
            },
          ],
          'answer': '方程的解为 **x = 2 或 x = 3**。',
          'check': '代回原式：2² - 10 + 6 = 0。',
        },
      )));
      await t.pumpAndSettle();

      // Hint mode heading matches 18sp/600 hierarchy
      final stepTitle = t.widget<Text>(find.text('分解二次三项式'));
      expect(stepTitle.style?.fontSize, 18);
      expect(stepTitle.style?.fontWeight, FontWeight.w600);

      // Unrevealed hint, derivation content, and answer stay hidden initially
      expect(find.textContaining('找两个和为 5'), findsOneWidget);
      expect(find.text('试一试 2 和 3 的乘积。'), findsNothing);
      expect(find.text('(x - 2)(x - 3) = 0'), findsNothing);
      expect(find.textContaining('x = 2 或 x = 3'), findsNothing);
      expect(find.textContaining('代回原式'), findsNothing);

      // Reveal step hint, then hide
      await t.tap(find.byKey(const ValueKey('iui-study-hint-0')));
      await t.pumpAndSettle();
      expect(find.text('试一试 2 和 3 的乘积。'), findsOneWidget);
      await t.tap(find.byKey(const ValueKey('iui-study-hint-0')));
      await t.pumpAndSettle();
      expect(find.text('试一试 2 和 3 的乘积。'), findsNothing);

      // Reveal answer & check cleanly without asterisks
      await t.tap(find.byKey(const ValueKey('iui-study-answer-toggle')));
      await t.pumpAndSettle();
      expect(find.textContaining('x = 2 或 x = 3'), findsOneWidget);
      expect(find.textContaining('代回原式'), findsOneWidget);
      expect(find.textContaining('*'), findsNothing);

      // Switch to full solution -> full derivation appears
      await t.tap(find.byKey(const ValueKey('iui-study-mode-toggle')));
      await t.pumpAndSettle();
      expect(find.text('(x - 2)(x - 3) = 0'), findsOneWidget);
    });

    testWidgets(
        'StudyEquation wraps chained equalities, exposes one semantics label, copies full LaTeX on long press, and scrolls single wide terms',
        (t) async {
      final clipboardWrites = <String>[];
      messenger.setMockMethodCallHandler(SystemChannels.platform, (call) async {
        if (call.method == 'Clipboard.setData') {
          final args = call.arguments as Map;
          clipboardWrites.add('${args['text']}');
        }
        return null;
      });
      addTearDown(
        () => messenger.setMockMethodCallHandler(SystemChannels.platform, null),
      );

      const chained =
          r'\int_0^1 (3x^2 + 2x)\,dx = F(1) - F(0) = (1^3 + 1^2) - (0^3 + 0^2) = 2';
      const wideSingle =
          r'\frac{a_1+a_2+a_3+a_4+a_5+a_6+a_7+a_8+a_9+a_{10}}{b_1+b_2+b_3+b_4+b_5+b_6}';

      t.view.devicePixelRatio = 1;
      t.view.physicalSize = const Size(280, 720);
      addTearDown(t.view.reset);

      await t.pumpWidget(_host(const Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          StudyEquation(chained),
          SizedBox(height: 12),
          StudyEquation(wideSingle),
          SizedBox(height: 12),
          ChatMarkdown(
            data:
                r'中文与 English 混排：$F = 20\text{ N}$，$\theta = 30^\circ$，价格 $12.50 与 100。',
          ),
        ],
      )));
      await t.pumpAndSettle();

      // Chained equation splits at top-level `=` into 4 wrapped segments
      expect(
          find.descendant(
            of: find.byType(StudyEquation).first,
            matching: find.byType(fm.Math),
          ),
          findsNWidgets(4));

      // Single Semantics announcement for the whole chained equation
      final semanticsHandle = t.ensureSemantics();
      expect(find.bySemanticsLabel('\$\$$chained\$\$'), findsOneWidget);
      semanticsHandle.dispose();

      // Long-pressing the last wrapped segment copies the FULL LaTeX equation
      await t.longPress(
        find
            .descendant(
              of: find.byType(StudyEquation).first,
              matching: find.byType(GestureDetector),
            )
            .last,
      );
      await t.pumpAndSettle();
      expect(clipboardWrites, ['\$\$$chained\$\$']);

      // Mixed Chinese + English + numeric currency $12.50 stays intact and overflow-free
      expect(find.textContaining(r'$12.50'), findsOneWidget);
      expect(t.takeException(), isNull);
    });
  });
}
