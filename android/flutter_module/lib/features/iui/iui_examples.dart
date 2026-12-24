import 'package:material_ui/material_ui.dart';

import '../../app_icon.dart';
import '../../core/moze_bridge.dart';
import 'iui_choice.dart';
import 'iui_catalog.dart';
import 'iui_catalog_v2.dart';
import 'iui_card.dart' show FlutterIuiCard;
export 'iui_catalog.dart';
export 'iui_catalog_v2.dart';

Future<void> showIuiExamplesSheet(BuildContext context) async {
  await showModalBottomSheet<void>(
    context: context,
    isScrollControlled: true,
    useSafeArea: true,
    showDragHandle: true,
    builder: (sheetContext) => const _IuiExamplesSheet(),
  );
}

class _IuiExamplesSheet extends StatefulWidget {
  const _IuiExamplesSheet();

  @override
  State<_IuiExamplesSheet> createState() => _IuiExamplesSheetState();
}

class _IuiExamplesSheetState extends State<_IuiExamplesSheet> {
  String _group = 'assistant';
  String _studyFilter = 'all';
  String _query = '';
  final TextEditingController _searchCtrl = TextEditingController();

  @override
  void dispose() {
    _searchCtrl.dispose();
    super.dispose();
  }

  void _previewOnlyNotice(BuildContext context) {
    ScaffoldMessenger.maybeOf(context)
      ?..hideCurrentSnackBar()
      ..showSnackBar(
        SnackBar(
          content: Text(
            mozeT(
              context,
              'Synthetic preview only — nothing is saved or sent.',
              '仅作合成示例预览，不会保存状态或发送消息。',
            ),
          ),
          duration: const Duration(seconds: 2),
        ),
      );
  }

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final zh = Localizations.localeOf(context).languageCode == 'zh';
    final groups = {
      'all': zh ? '全部样式' : 'All styles',
      ...iuiGroups(zh),
      ...iuiGroupsV2(zh),
    };
    final rawSamples = _group == 'all'
        ? [
            ...iuiSamples('all', zh),
            for (final g in iuiGroupsV2(zh).keys) ...iuiSamplesV2(g, zh),
          ]
        : iuiGroupsV2(zh).containsKey(_group)
            ? iuiSamplesV2(_group, zh)
            : iuiSamples(_group, zh, studyFilter: _studyFilter);
    final q = _query.trim().toLowerCase();
    final samples = q.isEmpty
        ? rawSamples
        : rawSamples
            .where((s) =>
                '${s['title'] ?? ''} ${s['kind'] ?? ''} ${s['type'] ?? ''}'
                    .toLowerCase()
                    .contains(q))
            .toList();
    return FractionallySizedBox(
      heightFactor: 0.88,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(20, 0, 20, 8),
            child: Row(
              children: [
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        mozeT(context, 'Intelligence UI Examples', '智能卡片示例预览'),
                        style: Theme.of(context).textTheme.titleLarge,
                      ),
                      const SizedBox(height: 2),
                      Text(
                        mozeT(
                          context,
                          'Examples only. Nothing is saved or sent.',
                          '仅供预览，不会保存状态或发送消息。',
                        ),
                        style: Theme.of(context)
                            .textTheme
                            .bodySmall
                            ?.copyWith(color: scheme.onSurfaceVariant),
                      ),
                    ],
                  ),
                ),
                PopupMenuButton<String>(
                    tooltip: zh ? '全部样式' : 'All styles',
                    icon: const Icon(Icons.view_list_outlined),
                    onSelected: (value) => setState(() => _group = value),
                    itemBuilder: (_) => [
                          for (final g in groups.entries)
                            CheckedPopupMenuItem(
                                value: g.key,
                                checked: g.key == _group,
                                child: Text(g.value))
                        ]),
                IconButton(
                  tooltip: mozeT(context, 'Close', '关闭'),
                  onPressed: () => Navigator.pop(context),
                  icon: const AppIcon(Icons.close),
                ),
              ],
            ),
          ),
          Padding(
            padding: const EdgeInsets.fromLTRB(20, 0, 20, 6),
            child: TextField(
              controller: _searchCtrl,
              decoration: InputDecoration(
                isDense: true,
                prefixIcon: const Icon(Icons.search, size: 18),
                hintText: zh
                    ? '搜索 158 个示例或组件类型…'
                    : 'Search 158 examples or component kinds…',
                border: OutlineInputBorder(
                  borderRadius: BorderRadius.circular(12),
                  borderSide: BorderSide.none,
                ),
                filled: true,
              ),
              onChanged: (v) => setState(() => _query = v),
            ),
          ),
          SingleChildScrollView(
            scrollDirection: Axis.horizontal,
            padding: const EdgeInsets.symmetric(horizontal: 20, vertical: 4),
            child: Row(
              children: [
                for (final entry in groups.entries.map((e) => (e.key, e.value)))
                  Padding(
                    padding: const EdgeInsets.only(right: 8),
                    child: IuiChoice(
                      key: ValueKey('iui-examples-tab-${entry.$1}'),
                      label: Text(entry.$2),
                      selected: _group == entry.$1,
                      onSelected: (_) => setState(() => _group = entry.$1),
                    ),
                  ),
              ],
            ),
          ),
          if (_group == 'study')
            Padding(
            padding: const EdgeInsets.fromLTRB(20, 0, 20, 6),
            child: TextField(
              controller: _searchCtrl,
              decoration: InputDecoration(
                isDense: true,
                prefixIcon: const Icon(Icons.search, size: 18),
                hintText: zh
                    ? '搜索 158 个示例或组件类型…'
                    : 'Search 158 examples or component kinds…',
                border: OutlineInputBorder(
                  borderRadius: BorderRadius.circular(12),
                  borderSide: BorderSide.none,
                ),
                filled: true,
              ),
              onChanged: (v) => setState(() => _query = v),
            ),
          ),
          SingleChildScrollView(
              scrollDirection: Axis.horizontal,
              padding: const EdgeInsets.fromLTRB(20, 0, 20, 6),
              child: Row(
                children: [
                  for (final entry in [
                    ('all', mozeT(context, 'All 4 figures', '全部 4 类图解')),
                    ('function', mozeT(context, 'Integral curve', '函数阴影')),
                    ('vector', mozeT(context, 'Force vectors', '受力分解')),
                    ('geometry', mozeT(context, 'Right triangle', '几何直角')),
                    ('number-line', mozeT(context, 'Inequality line', '数轴区间')),
                    (
                      'alt_lang',
                      Localizations.localeOf(context)
                              .languageCode
                              .toLowerCase()
                              .startsWith('zh')
                          ? 'English'
                          : '中文示例'
                    ),
                  ])
                    Padding(
                      padding: const EdgeInsets.only(right: 6),
                      child: IuiChoice(
                        key: ValueKey('iui-study-filter-${entry.$1}'),
                        label: Text(entry.$2),
                        selected: _studyFilter == entry.$1,
                        onSelected: (_) =>
                            setState(() => _studyFilter = entry.$1),
                      ),
                    ),
                ],
              ),
            ),
          const Divider(height: 1),
          Expanded(
            child: ListView.separated(
              key: ValueKey('catalog-$_group-$_studyFilter'),
              padding: const EdgeInsets.fromLTRB(20, 14, 20, 28),
              itemCount: samples.length,
              separatorBuilder: (_, __) => const Divider(height: 28),
              itemBuilder: (context, index) => FlutterIuiCard(
                key: ValueKey('iui-sample-$_group-$_studyFilter-$index'),
                messageId: 'sample-$_group-$_studyFilter-$index',
                cardIndex: index,
                stateScope: 'sample-preview',
                persistState: false,
                inlineHtmlPreview: false,
                previewOnly: samples[index]['kind'] == 'link',
                root: samples[index],
                rev: 0,
                onPress: (_, __) async => _previewOnlyNotice(context),
                onPrompt: (_) => _previewOnlyNotice(context),
              ),
            ),
          ),
        ],
      ),
    );
  }
}

List<IuiSample> iuiSamples(String group, bool zh,
    {String studyFilter = 'all'}) {
  if (group == 'all') {
    return [for (final g in iuiGroups(zh).keys) ...iuiSamples(g, zh)];
  }
  final extra = extraSamples(group, zh);
  if (group == 'tools') {
    final labels = zh
        ? ['面积示意', '受力分解', '直角三角形', '不等式数轴']
        : ['Area sketch', 'Force vectors', 'Right triangle', 'Intervals'];
    final figures = [
      for (final example in _studySamples(zh: zh))
        Map<String, Object?>.from((example['steps'] as List)
            .firstWhere((step) => step['figure'] != null)['figure'] as Map)
    ];
    return [
      ...extra,
      for (var i = 0; i < figures.length; i++)
        {...figures[i], 'kind': 'visual', 'title': labels[i]},
      {
        'kind': 'answer',
        'title': zh ? '斜率怎样影响直线？' : 'How does slope change a line?',
        'blocks': [
          {
            'kind': 'text',
            'text': zh
                ? '每向右走一步，高度增加两格。'
                : 'Each step right adds two units of height.'
          },
          {
            'kind': 'function',
            'expression': '2*x',
            'domain': [-3, 3]
          },
          {'kind': 'heading', 'text': zh ? '用三个点核对' : 'Check three points'},
          {
            'kind': 'table',
            'columns': ['x', 'y'],
            'rows': [
              ['0', '0'],
              ['1', '2'],
              ['2', '4']
            ]
          }
        ]
      },
      {
        'kind': 'answer',
        'title': zh ? '通勤方式调查' : 'Commute survey',
        'blocks': [
          {
            'kind': 'diagram',
            'nodes': [
              zh ? '收集记录' : 'Collect',
              zh ? '分类计数' : 'Group',
              zh ? '计算占比' : 'Compare'
            ]
          },
          {
            'kind': 'chart',
            'labels': zh ? ['步行', '骑车', '地铁'] : ['Walk', 'Bike', 'Metro'],
            'series': [
              {
                'type': 'bar',
                'name': zh ? '人数' : 'People',
                'data': [12, 8, 20]
              }
            ]
          },
          {
            'kind': 'text',
            'text':
                zh ? '40 人中有 20 人坐地铁，占一半。' : 'Half of 40 people take the metro.'
          }
        ]
      },
      {
        'kind': 'answer',
        'title': zh ? '区间的端点' : 'Interval endpoints',
        'blocks': [
          {...figures.last, 'kind': 'visual'},
          {
            'kind': 'text',
            'text': zh
                ? '空心圆表示不包含端点，实心圆表示包含。'
                : 'An open circle excludes the endpoint. A filled circle includes it.'
          }
        ]
      }
    ];
  }
  if (!{'assistant', 'charts', 'study', 'facts'}.contains(group)) return extra;
  if (group == 'charts') {
    return [
      {
        'kind': 'chart',
        'title': zh ? '月度收支趋势（柱状 + 折线）' : 'Monthly budget trend',
        'labels': zh ? ['1月', '2月', '3月', '4月'] : ['Jan', 'Feb', 'Mar', 'Apr'],
        'series': [
          {
            'name': zh ? '支出' : 'Spend',
            'type': 'bar',
            'data': [4200, 3800, 5100, 4450],
          },
          {
            'name': zh ? '净结余' : 'Net',
            'type': 'line',
            'data': [1800, 2200, -300, 1550],
          },
        ],
      },
      {
        'kind': 'chart',
        'title': zh ? '时间分配（环形图）' : 'Time allocation (donut)',
        'type': 'donut',
        'labels':
            zh ? ['深度工作', '会议沟通', '学习整理'] : ['Focus', 'Meetings', 'Study'],
        'series': [
          {
            'name': zh ? '小时' : 'Hours',
            'type': 'donut',
            'data': [18, 9, 5],
          },
        ],
      },
      {
        'kind': 'chart',
        'title': zh ? '通勤耗时与发车时间（散点）' : 'Commute vs departure (scatter)',
        'type': 'scatter',
        'series': [
          {
            'name': zh ? '实测记录' : 'Trips',
            'type': 'scatter',
            'data': [
              [7.5, 28],
              [8.0, 42],
              [8.5, 51],
              [9.5, 31],
            ],
          },
        ],
      },
      ...extra,
    ];
  }
  if (group == 'facts') {
    return [
      {
        'kind': 'weather',
        'title': zh ? '今日天气参考' : 'Weather snapshot',
        'location': zh ? '杭州 · 西湖区' : 'Hangzhou',
        'temp': 18,
        'unit': '°C',
        'condition': zh ? '多云' : 'Cloudy',
        'feelsLike': 17,
        'humidity': '62%',
        'source': zh ? '示例气象数据' : 'Sample weather feed',
        'asOf': '08:00',
        'hours': [
          {'time': '09:00', 'temp': 18, 'condition': zh ? '多云' : 'Cloudy'},
          {'time': '12:00', 'temp': 22, 'condition': zh ? '晴' : 'Clear'},
          {'time': '15:00', 'temp': 23, 'condition': zh ? '晴' : 'Clear'},
          {'time': '18:00', 'temp': 19, 'condition': zh ? '阴' : 'Overcast'},
        ],
        'days': [
          {
            'day': zh ? '今天' : 'Today',
            'condition': zh ? '多云转晴' : 'Clearing',
            'lo': 14,
            'hi': 23
          },
          {
            'day': zh ? '明天' : 'Tomorrow',
            'condition': zh ? '小雨' : 'Light rain',
            'lo': 12,
            'hi': 18
          },
        ],
      },
      {
        'kind': 'sports',
        'title': zh ? '赛事比分示例' : 'Match scoreboard sample',
        'league': zh ? '示例联赛' : 'Sample League',
        'asOf': 'FT',
        'matches': [
          {
            'home': zh ? '蓝鲸队' : 'Blue Whales',
            'away': zh ? '北风队' : 'North Wind',
            'homeScore': 0,
            'awayScore': 0,
            'status': zh ? '完场' : 'Final',
            'time': '19:30',
            'note': zh ? '双方零封战平' : 'Scoreless draw',
          },
        ],
      },
      ...extra,
    ];
  }
  if (group == 'study') {
    final useAltLang = studyFilter == 'alt_lang';
    final sampleZh = useAltLang ? !zh : zh;
    final allStudy = _studySamples(zh: sampleZh);
    if (studyFilter == 'all' || studyFilter == 'alt_lang') {
      return allStudy;
    }
    return [
      for (final item in allStudy)
        if (item['_visualTag'] == studyFilter) item,
    ];
  }
  return [
    {
      'kind': 'answer',
      'title': zh ? '周五的项目讨论会' : 'Friday project meeting',
      'blocks': [
        {
          'kind': 'text',
          'text': zh
              ? '会议 15:00 在 A 楼开始。提前 10 分钟到，留出时间核对报价单。'
              : 'Meet at 15:00 in Building A. Arrive ten minutes early to review the quote.'
        },
        {
          'kind': 'range',
          'id': 'trip',
          'label': zh ? '预计路程' : 'Journey',
          'min': 10,
          'max': 60,
          'value': 35,
          'divisions': 10,
          'unit': zh ? ' 分钟' : ' min'
        },
        {'kind': 'time', 'label': zh ? '最晚出发' : 'Leave by', 'expr': '890-trip'},
        {
          'kind': 'time',
          'label': zh ? '到达 A 楼' : 'Arrive at Building A',
          'expr': '890'
        },
        {
          'kind': 'check',
          'label': zh ? '带上含运费的新版报价单' : 'Bring the quote with shipping'
        },
        {
          'kind': 'check',
          'label': zh ? '确认仓库周二能否收货' : 'Check Tuesday delivery availability'
        },
        {
          'kind': 'revision',
          'before': zh ? '周三送达，免运费。' : 'Wednesday delivery, free shipping.',
          'after':
              zh ? '周二送达，加急运费 320 元。' : 'Tuesday delivery, CNY 320 express fee.'
        },
      ],
    },
    {
      'kind': 'answer',
      'title': zh ? '书桌放得下吗？' : 'Will the desk fit?',
      'blocks': [
        {
          'kind': 'text',
          'text': zh
              ? '窗边有 2 米宽。调整桌面宽度，蓝线标出桌边，右侧留给书架。'
              : 'The wall is two metres wide. Move the desk edge in blue to leave room for a shelf.'
        },
        {
          'kind': 'range',
          'id': 'desk',
          'label': zh ? '桌宽' : 'Desk width',
          'min': 80,
          'max': 180,
          'value': 120,
          'divisions': 10,
          'unit': ' cm'
        },
        {
          'kind': 'sketch',
          'label': zh ? '左侧书桌，右侧剩余空间' : 'Desk at left, free space at right',
          'lines': [
            [0, 20, 100, 20],
            [100, 20, 100, 80],
            [100, 80, 0, 80],
            [0, 80, 0, 20],
            ['desk/2', 20, 'desk/2', 80]
          ]
        },
        {
          'kind': 'result',
          'label': zh ? '剩余宽度' : 'Space left',
          'expr': '200-desk',
          'unit': ' cm'
        },
      ],
    },
    {
      'kind': 'answer',
      'title': zh ? '每周专注回顾' : 'Weekly focus review',
      'blocks': [
        {
          'kind': 'trend',
          'label': zh ? '专注时长' : 'Focus time',
          'id': 'work',
          'unit': zh ? ' 小时' : ' h',
          'points': [
            [zh ? '周一' : 'Mon', 1.5],
            [zh ? '周二' : 'Tue', 2],
            [zh ? '周三' : 'Wed', 1],
            [zh ? '周四' : 'Thu', 3.5],
            [zh ? '周五' : 'Fri', 3],
            [zh ? '周六' : 'Sat', 1],
            [zh ? '周日' : 'Sun', 2.5]
          ]
        },
        {
          'kind': 'text',
          'text': zh
              ? '{{label:work}}专注了 **{{work*60}} 分钟**。按每段 30 分钟算，相当于 {{work*2}} 段。'
              : '{{label:work}} had **{{work*60}} minutes** of focus, equivalent to {{work*2}} half-hour blocks.'
        },
        {
          'kind': 'text',
          'when': 'work-2',
          'text': zh
              ? '超过了每天 2 小时的目标，多出 {{work*60-120}} 分钟。'
              : 'You exceeded your two-hour goal by {{work*60-120}} minutes.'
        },
        {
          'kind': 'guide',
          'label': zh ? '每周复盘' : 'Review',
          'steps': zh
              ? ['选中专注时间最长的一天，回想当时的环境。', '找一个能重复的条件，把它用在下一次专注时段。']
              : [
                  'Select the longest day and recall your surroundings.',
                  'Choose one thing you can repeat next time.'
                ]
        },
      ],
    },
    {
      'kind': 'agenda',
      'title': zh ? '今日外出与出发建议' : 'Today agenda & leave-by',
      'date': zh ? '周三 · 合成示例' : 'Wed · Sample',
      'mode': 'suggested',
      'items': [
        {
          'time': '09:30 - 10:30',
          'leaveAt': '08:45',
          'title': zh ? '项目季度评审会' : 'Quarterly review meeting',
          'location': zh ? '滨江园区 B 座' : 'Building B',
          'travel': zh ? '地铁约 35 分钟' : '35 min metro',
          'status': 'confirmed',
          'note': zh ? '建议携带纸质报价单备份。' : 'Bring printed quote summary.',
        },
        {
          'time': '14:00 - 15:00',
          'title': zh ? '牙科复诊（待改期）' : 'Dentist follow-up (tentative)',
          'status': 'conflict',
          'note': zh ? '与 14:30 线上同步重叠，需确认是否改期。' : 'Overlaps with 14:30 sync.',
        },
      ],
    },
    {
      'kind': 'decision',
      'title': zh ? '通勤方式对比' : 'Commute comparison',
      'recommendation':
          zh ? '早高峰优先选地铁，时间更稳定' : 'Metro is more predictable at peak hour',
      'options': [
        {
          'title': zh ? '地铁 2 号线' : 'Metro Line 2',
          'recommended': true,
          'badge': zh ? '推荐' : 'Preferred',
          'fields': [
            {'label': zh ? '预计耗时' : 'Duration', 'value': '38 min'},
            {'label': zh ? '费用' : 'Cost', 'value': '¥5'},
            {'label': zh ? '换乘次数' : 'Transfers', 'value': 1},
          ],
          'pros': [zh ? '不受路面拥堵影响' : 'Unaffected by traffic'],
          'cons': [zh ? '早高峰较拥挤' : 'Crowded at 8:30'],
        },
        {
          'title': zh ? '打车直达' : 'Ride-hail',
          'fields': [
            {'label': zh ? '预计耗时' : 'Duration', 'value': '30–55 min'},
            {'label': zh ? '费用' : 'Cost', 'value': '¥42'},
            {'label': zh ? '换乘次数' : 'Transfers', 'value': 1},
          ],
          'pros': [zh ? '点对点少步行' : 'Door-to-door'],
          'cons': [zh ? '桥面高峰易堵车' : 'Bridge bottleneck'],
        },
      ],
    },
    {
      'kind': 'budget',
      'title': zh ? '本月差旅预算示例' : 'Trip budget sample',
      'currency': '¥',
      'period': zh ? '示例周期' : 'Sample period',
      'totalBudget': 3000,
      'spent': 2150,
      'categories': [
        {'label': zh ? '交通高铁' : 'Rail', 'allocated': 1200, 'spent': 980},
        {'label': zh ? '住宿' : 'Hotel', 'allocated': 1200, 'spent': 920},
        {'label': zh ? '餐饮杂项' : 'Meals', 'allocated': 600, 'spent': 250},
      ],
    },
  ];
}

List<Map<String, Object?>> _studySamples({required bool zh}) {
  if (!zh) {
    return [
      {
        '_visualTag': 'function',
        'kind': 'study-steps',
        'lang': 'en',
        'title': 'Definite Integral & Area Under a Curve',
        'problem':
            r'Evaluate the definite integral $\int_0^1 (3x^2 + 2x)\,dx$.',
        'approach':
            'Inspect the shaded region on the graph first, then find an antiderivative to compute its exact area.',
        'steps': [
          {
            'title': 'See the interval of integration',
            'content':
                r'From $x = 0$ to $x = 1$, the curve stays at or above the x-axis. Along the horizontal axis, the shaded region is the exact area to compute.',
            'figure': {
              'type': 'function',
              'lang': 'en',
              'curves': [
                {'expr': '3*x^2 + 2*x', 'label': 'y = 3x² + 2x'},
              ],
              'shade': [
                {
                  'from': 0,
                  'to': 1,
                  'expr': '3*x^2 + 2*x',
                  'label': 'Area to find',
                },
              ],
              'points': [
                {'x': 0, 'y': 0, 'label': '(0, 0)'},
                {'x': 1, 'y': 5, 'label': '(1, 5)', 'dropLines': true},
              ],
              'domain': [-0.35, 1.45],
              'range': [-0.5, 6.2],
              'caption':
                  'The right endpoint has height 5; integration gives the shaded area.',
            },
          },
          {
            'title': 'Reverse the derivative to find F(x)',
            'content':
                r'Which expression differentiates to $3x^2$? The power drops from 3 to 2 and the factor 3 comes directly from differentiation, so that term is $x^3$. Likewise, $2x$ comes from $x^2$.',
            'formula': r'F(x) = x^3 + x^2',
            'why':
                'Why omit + C? Any constant C cancels out when subtracting F(1) - F(0): (F(1) + C) - (F(0) + C).',
          },
          {
            'title': 'Subtract the lower-limit value from the upper limit',
            'content':
                r'Substitute $x = 1$ and $x = 0$ into $F(x)$ and take the difference.',
            'formula':
                r'\int_0^1 (3x^2 + 2x)\,dx = F(1) - F(0) = (1^3 + 1^2) - (0^3 + 0^2) = 2',
            'alt':
                'Connecting (0, 0) and (1, 5) forms a triangle of base 1 and height 5 with area 2.5. Because the curve bows below that segment, 2 < 2.5 makes geometric sense.',
          },
        ],
        'answer': r'The definite integral equals **2**.',
        'check':
            r"Differentiate back: $F'(x) = (x^3 + x^2)' = 3x^2 + 2x$, matching the integrand.",
        'pitfall':
            'Avoid forgetting to divide by the new power (writing 3x³ instead of x³) or reversing the limits F(0) − F(1).',
      },
      {
        '_visualTag': 'vector',
        'kind': 'study-steps',
        'lang': 'en',
        'title': 'Orthogonal Force Components',
        'problem':
            r'A block of mass $m$ is pulled by a force $F = 20\text{ N}$ at $\theta = 30^\circ$ above the horizontal. Find the horizontal component $F_x$ and vertical component $F_y$.',
        'approach':
            r'Resolve $\vec{F}$ along perpendicular $+x$ and $+y$ axes. Because $\theta = 30^\circ$ is adjacent to the horizontal axis, $F_x$ uses $\cos\theta$ while the opposite leg $F_y$ uses $\sin\theta$.',
        'steps': [
          {
            'title': 'Draw the force vector and right-triangle components',
            'content':
                r'Place the origin at the block. Sketch $\vec{F}$ at $30^\circ$ and project dashed perpendicular components $\vec{F}_x$ and $\vec{F}_y$ onto the axes.',
            'figure': {
              'type': 'vector',
              'lang': 'en',
              'body': {'type': 'block', 'label': 'm'},
              'axes': {'show': true, 'xLabel': 'x', 'yLabel': 'y'},
              'vectors': [
                {
                  'id': 'F',
                  'label': 'F = 20 N',
                  'magnitude': 20,
                  'angleDeg': 30,
                  'components': {'xLabel': 'Fx', 'yLabel': 'Fy'},
                },
              ],
              'angles': [
                {'fromAngleDeg': 0, 'toAngleDeg': 30, 'label': '30°'},
              ],
              'caption':
                  'Force F = 20 N resolved into horizontal Fx and vertical Fy',
            },
            'formula':
                r'F_x = F\cos 30^\circ = 20 \cdot \frac{\sqrt{3}}{2} = 10\sqrt{3}\text{ N} \approx 17.32\text{ N}',
            'why':
                'Why cosine for Fx? In the right triangle formed with the x-axis, Fx touches the 30° angle (adjacent leg), so Fx/F = cos 30°.',
          },
          {
            'title': 'Compute the vertical component',
            'content':
                r'The vertical projection is opposite the $30^\circ$ angle.',
            'formula':
                r'F_y = F\sin 30^\circ = 20 \cdot \frac{1}{2} = 10\text{ N}',
          },
        ],
        'answer':
            r'$F_x = 10\sqrt{3}\text{ N} \approx 17.32\text{ N}$, $F_y = 10\text{ N}$.',
        'check':
            r'Pythagorean check: $\sqrt{F_x^2 + F_y^2} = \sqrt{(10\sqrt{3})^2 + 10^2} = \sqrt{400} = 20\text{ N} = F$.',
        'units':
            'Forces in newtons (N); trigonometric ratios are dimensionless.',
        'pitfall':
            'Do not memorize "horizontal is always cos": if the angle is given from the vertical, Fx uses sin θ instead.',
      },
      {
        '_visualTag': 'geometry',
        'kind': 'study-steps',
        'lang': 'en',
        'title': 'Right Triangle Sides & Trig Ratios',
        'problem':
            r'In right triangle $\triangle ABC$ with $\angle C = 90^\circ$, $AC = 3\text{ cm}$ and $BC = 4\text{ cm}$. Find $AB$, $\sin A$, and $\cos A$.',
        'approach':
            'Apply the Pythagorean theorem at right angle C to get the hypotenuse, then identify the opposite leg (BC) and adjacent leg (AC) relative to angle A.',
        'steps': [
          {
            'title': 'Locate the right angle and solve for hypotenuse AB',
            'content':
                'Draw the triangle to scale with the right angle at vertex C. Relative to angle A, BC = 4 cm is the opposite side and AC = 3 cm is the adjacent side.',
            'figure': {
              'type': 'geometry',
              'lang': 'en',
              'points': [
                {'id': 'C', 'x': 0, 'y': 0, 'label': 'C'},
                {'id': 'B', 'x': 4, 'y': 0, 'label': 'B'},
                {'id': 'A', 'x': 0, 'y': 3, 'label': 'A'},
              ],
              'polygons': [
                {
                  'points': ['C', 'B', 'A'],
                  'fill': true
                },
              ],
              'segments': [
                {'from': 'C', 'to': 'A', 'label': 'AC = 3'},
                {'from': 'C', 'to': 'B', 'label': 'BC = 4'},
                {'from': 'A', 'to': 'B', 'label': 'AB = 5'},
              ],
              'rightAngles': [
                {'vertex': 'C', 'p1': 'B', 'p2': 'A'},
              ],
              'angles': [
                {'vertex': 'A', 'p1': 'C', 'p2': 'B', 'label': 'A'},
              ],
              'caption': 'Proportional right triangle ABC with ∠C = 90°',
            },
            'formula':
                r'AB = \sqrt{AC^2 + BC^2} = \sqrt{3^2 + 4^2} = 5\text{ cm}',
          },
          {
            'title': 'Compute sin A and cos A',
            'content':
                'Divide opposite and adjacent legs by the hypotenuse AB = 5.',
            'formula':
                r'\sin A = \frac{BC}{AB} = \frac{4}{5} = 0.8,\qquad \cos A = \frac{AC}{AB} = \frac{3}{5} = 0.6',
          },
        ],
        'answer': r'$AB = 5\text{ cm}$, $\sin A = 0.8$, $\cos A = 0.6$.',
        'check': r'Identity check: $\sin^2 A + \cos^2 A = 0.8^2 + 0.6^2 = 1$.',
        'pitfall':
            'Keep opposite and adjacent legs straight for the chosen acute angle A.',
      },
      {
        '_visualTag': 'number-line',
        'kind': 'study-steps',
        'lang': 'en',
        'title': 'Quadratic Inequality on a Number Line',
        'problem': r'Solve the inequality $x^2 - 2x - 3 > 0$.',
        'approach':
            'Factor the quadratic to find the boundary roots, test the sign on each sub-interval, and mark open circles at the roots because > excludes 0.',
        'steps': [
          {
            'title': 'Factor, mark open endpoints, and check signs',
            'content':
                r'Factoring gives $(x + 1)(x - 3) > 0$, with roots $x = -1$ and $x = 3$. Since the inequality is strict ($>$), both endpoints are open circles. Testing $x = 0$ yields $(1)(-3) = -3 < 0$, so the outer intervals are positive.',
            'figure': {
              'type': 'number-line',
              'lang': 'en',
              'range': [-4, 6],
              'ticks': [-3, -1, 0, 1, 3, 5],
              'regions': [
                {'from': null, 'to': -1, 'sign': '+', 'label': '> 0'},
                {'from': -1, 'to': 3, 'sign': '-', 'label': '< 0'},
                {'from': 3, 'to': null, 'sign': '+', 'label': '> 0'},
              ],
              'intervals': [
                {
                  'from': null,
                  'to': -1,
                  'rightOpen': true,
                  'label': 'x < -1',
                },
                {
                  'from': 3,
                  'to': null,
                  'leftOpen': true,
                  'label': 'x > 3',
                },
              ],
              'caption':
                  'Sign chart & open-endpoint solution rays (-∞, -1) ∪ (3, +∞)',
            },
            'formula': r'(x + 1)(x - 3) > 0 \implies x < -1 \text{ or } x > 3',
            'why':
                'Why hollow circles? At x = -1 and x = 3 the expression equals 0, which does not satisfy > 0.',
          },
        ],
        'answer': r'Solution set: $(-\infty, -1) \cup (3, +\infty)$.',
        'check':
            'Test x = -2 -> 5 > 0 (true); test x = 0 -> -3 > 0 (false); test x = 4 -> 5 > 0 (true).',
        'pitfall':
            'Watch whether the inequality is strict (> uses open circles) or inclusive (≥ uses solid dots).',
      },
    ];
  }

  return [
    {
      '_visualTag': 'function',
      'kind': 'study-steps',
      'lang': 'zh',
      'title': '定积分与曲边梯形面积',
      'problem': r'求定积分 $\int_0^1 (3x^2 + 2x)\,dx$ 的值。',
      'approach': '先看图，弄清要求的是哪一块面积，再用原函数把它算出来。',
      'steps': [
        {
          'title': '看清积分区间',
          'content': r'从 $x=0$ 到 $x=1$，曲线都在横轴上方或与它相交。沿着横轴看，图中的阴影就是这道题要算的面积。',
          'figure': {
            'type': 'function',
            'lang': 'zh',
            'curves': [
              {'expr': '3*x^2 + 2*x', 'label': 'y = 3x² + 2x'},
            ],
            'shade': [
              {
                'from': 0,
                'to': 1,
                'expr': '3*x^2 + 2*x',
                'label': '所求面积',
              },
            ],
            'points': [
              {'x': 0, 'y': 0, 'label': '(0, 0)'},
              {'x': 1, 'y': 5, 'label': '(1, 5)', 'dropLines': true},
            ],
            'domain': [-0.35, 1.45],
            'range': [-0.5, 6.2],
            'caption': '右端点的高度是 5，阴影的面积还要通过积分计算。',
          },
        },
        {
          'title': '从导数反推原函数',
          'content':
              r'哪一项求导后会得到 $3x^2$？幂次要从 3 降到 2，系数 3 恰好来自求导，所以这一项是 $x^3$。同理，$2x$ 来自 $x^2$。',
          'formula': r'F(x) = x^3 + x^2',
          'why': '这里可以直接选常数为零的原函数。即使加上同一个常数 C，代入上下限做减法时，它也会抵消。',
        },
        {
          'title': '用上限处的值减去下限处的值',
          'content': r'把 1 和 0 分别代入刚得到的 $F(x)$，两个数的差就是阴影面积。',
          'formula':
              r'\int_0^1 (3x^2 + 2x)\,dx = F(1) - F(0) = (1^3 + 1^2) - (0^3 + 0^2) = 2 - 0 = 2',
          'alt':
              '连接图中两端点，得到一个底为 1、高为 5 的三角形，面积是 2.5。曲线在这条线段下方，算出的 2 确实比 2.5 小。',
        },
      ],
      'answer': r'定积分的值为 **2**。',
      'check': r"求导验算：$F'(x) = (x^3 + x^2)' = 3x^2 + 2x$，与原被积函数完全一致。",
    },
    {
      '_visualTag': 'vector',
      'kind': 'study-steps',
      'lang': 'zh',
      'title': '把拉力分成水平和竖直两部分',
      'problem':
          r'质量为 $m$ 的木块受到斜向上拉力 $F = 20\text{ N}$，拉力与水平方向夹角 $\theta = 30^\circ$，求水平分力 $F_x$ 与竖直分力 $F_y$。',
      'approach': '先看图里的 30° 是从哪条轴量起的。这一步决定了哪一个分量用余弦。',
      'steps': [
        {
          'title': '先找水平分量',
          'content':
              r'从拉力箭头的尖端向水平轴作垂线。水平分力是这个直角三角形的邻边，拉力是斜边，所以 $F_x/F=\cos 30^\circ$。',
          'figure': {
            'type': 'vector',
            'lang': 'zh',
            'body': {'type': 'block', 'label': 'm'},
            'axes': {'show': true, 'xLabel': 'x', 'yLabel': 'y'},
            'vectors': [
              {
                'id': 'F',
                'label': 'F = 20 N',
                'magnitude': 20,
                'angleDeg': 30,
                'components': {'xLabel': 'Fx', 'yLabel': 'Fy'},
              },
            ],
            'angles': [
              {'fromAngleDeg': 0, 'toAngleDeg': 30, 'label': '30°'},
            ],
            'caption': '拉力 F = 20 N 及其沿 x、y 轴的正交分力 Fx、Fy',
          },
          'formula':
              r'F_x = F\cos 30^\circ = 20 \times \frac{\sqrt{3}}{2} = 10\sqrt{3}\text{ N} \approx 17.32\text{ N}',
          'why': '为什么水平方向乘 cos？在直角三角形中，Fx 紧邻 30° 角，因此 Fx / F = cos 30°。',
        },
        {
          'title': '计算竖直分力',
          'content': r'竖直分力 $F_y$ 对应 $30^\circ$ 角的对边，因此使用正弦。',
          'formula':
              r'F_y = F\sin 30^\circ = 20 \times \frac{1}{2} = 10\text{ N}',
        },
      ],
      'answer':
          r'水平分力 $F_x = 10\sqrt{3}\text{ N} \approx 17.32\text{ N}$，竖直分力 $F_y = 10\text{ N}$。',
      'check':
          r'勾股验算：$\sqrt{F_x^2 + F_y^2} = \sqrt{(10\sqrt{3})^2 + 10^2} = \sqrt{300 + 100} = 20\text{ N} = F$，合力大小还原无误。',
      'units': '力的单位为牛顿（N），三角函数比值无量纲。',
      'pitfall': '切勿死记“水平一定乘 cos”，若题干改成“与竖直方向夹角为 θ”，则水平分力要改用 sin θ。',
    },
    {
      '_visualTag': 'geometry',
      'kind': 'study-steps',
      'lang': 'zh',
      'title': '直角三角形边角关系',
      'problem':
          r'在 $\triangle ABC$ 中，$\angle C = 90^\circ$，$AC = 3\text{ cm}$，$BC = 4\text{ cm}$，求斜边 $AB$ 的长以及 $\sin A$、$\cos A$。',
      'approach': '已知两条直角边，先由勾股定理求出斜边 AB，再辨别角 A 的对边（BC）和邻边（AC），按三角函数定义代入即可。',
      'steps': [
        {
          'title': '确定直角位置并求斜边 AB',
          'content':
              r'按等比例画出 $\triangle ABC$，直角在点 $C$ 处。对 $\angle A$ 而言，对边是 $BC = 4\text{ cm}$，邻边是 $AC = 3\text{ cm}$。',
          'figure': {
            'type': 'geometry',
            'lang': 'zh',
            'points': [
              {'id': 'C', 'x': 0, 'y': 0, 'label': 'C'},
              {'id': 'B', 'x': 4, 'y': 0, 'label': 'B'},
              {'id': 'A', 'x': 0, 'y': 3, 'label': 'A'},
            ],
            'polygons': [
              {
                'points': ['C', 'B', 'A'],
                'fill': true
              },
            ],
            'segments': [
              {'from': 'C', 'to': 'A', 'label': 'AC = 3'},
              {'from': 'C', 'to': 'B', 'label': 'BC = 4'},
              {'from': 'A', 'to': 'B', 'label': 'AB = 5'},
            ],
            'rightAngles': [
              {'vertex': 'C', 'p1': 'B', 'p2': 'A'},
            ],
            'angles': [
              {'vertex': 'A', 'p1': 'C', 'p2': 'B', 'label': 'A'},
            ],
            'caption': '等比例直角三角形 △ABC（∠C = 90°，直角标记在 C 处）',
          },
          'formula':
              r'AB = \sqrt{AC^2 + BC^2} = \sqrt{3^2 + 4^2} = 5\text{ cm}',
        },
        {
          'title': '代入求 sin A 与 cos A',
          'content': '由定义：正弦 = 对边 / 斜边，余弦 = 邻边 / 斜边。',
          'formula':
              r'\sin A = \frac{BC}{AB} = \frac{4}{5} = 0.8,\qquad \cos A = \frac{AC}{AB} = \frac{3}{5} = 0.6',
        },
      ],
      'answer': r'斜边 $AB = 5\text{ cm}$，$\sin A = 0.8$，$\cos A = 0.6$。',
      'check':
          r'恒等式验算：$\sin^2 A + \cos^2 A = 0.8^2 + 0.6^2 = 0.64 + 0.36 = 1$。',
      'pitfall': '注意别把 ∠A 的对边 BC 与邻边 AC 对调。',
    },
    {
      '_visualTag': 'number-line',
      'kind': 'study-steps',
      'lang': 'zh',
      'title': '为什么取数轴两侧？',
      'problem': r'解不等式 $x^2 - 2x - 3 > 0$。',
      'approach': '把二次式写成两个因式的乘积。只要两个因式同号，乘积就是正数。',
      'steps': [
        {
          'title': '先找乘积为零的位置',
          'content':
              r'左边可以写成 $(x+1)(x-3)$。两个因式分别在 $-1$ 和 $3$ 处为零。题目要求严格大于零，所以这两个点画空心圆。',
          'figure': {
            'type': 'number-line',
            'lang': 'zh',
            'range': [-4, 6],
            'ticks': [-3, -1, 0, 1, 3, 5],
            'regions': [
              {'from': null, 'to': -1, 'sign': '+', 'label': '> 0'},
              {'from': -1, 'to': 3, 'sign': '-', 'label': '< 0'},
              {'from': 3, 'to': null, 'sign': '+', 'label': '> 0'},
            ],
            'intervals': [
              {
                'from': null,
                'to': -1,
                'rightOpen': true,
                'label': 'x < -1',
              },
              {
                'from': 3,
                'to': null,
                'leftOpen': true,
                'label': 'x > 3',
              },
            ],
            'caption': '数轴端点与正负区域（-1 与 3 为空心圈 ○，表示不含边界）',
          },
        },
        {
          'title': '看每一段的符号',
          'content': '在 −1 左边，两个因式都为负。在 3 右边，两个都为正。中间一段则是一正一负，乘积小于零，舍去。',
          'why': '为什么端点画空心？当 x = -1 或 3 时左边等于 0，不满足“严格大于 0”；若是 ≥ 0 则改画实心点。',
        },
      ],
      'answer': r'不等式的解集为 $(-\infty, -1) \cup (3, +\infty)$。',
      'check':
          '代值验算：x = -2 时得 5 > 0（成立）；x = 0 时得 -3 > 0（不成立）；x = 3 时得 0 > 0（不含边界）。',
      'pitfall': '容易在严格不等号处误写成闭区间 [ ]，或把“大于取两边”与“小于取中间”记混。',
    },
  ];
}
