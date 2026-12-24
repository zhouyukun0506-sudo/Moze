typedef IuiSample = Map<String, Object?>;

Map<String, String> iuiGroups(bool zh) => {
      'assistant': zh ? '助理规划' : 'Assistant',
      'charts': zh ? '图表表达' : 'Charts',
      'facts': zh ? '事实卡片' : 'Facts',
      'study': zh ? '解题讲解' : 'Study',
      'travel': zh ? '行程与跟进' : 'Travel',
      'writing': zh ? '写作与文件' : 'Documents',
      'tools': zh ? '计算与练习' : 'Practice',
      'inputs': zh ? '选择与填写' : 'Inputs',
      'system': zh ? '设备与进度' : 'Devices',
      'reading': zh ? '阅读与比较' : 'Reading',
    };

List<IuiSample> extraSamples(String group, bool zh) {
  String t(String a, String b) => zh ? a : b;
  IuiSample item(String kind, String title, IuiSample args) =>
      {'kind': kind, 'title': title, ...args};
  final train = t('城际列车', 'Rail'),
      bus = t('巴士', 'Bus'),
      hotel = t('住宿', 'Lodging'),
      food = t('餐饮', 'Food');
  final a = t('北站', 'North Station'),
      b = t('美术馆', 'Art museum'),
      c = t('江边书店', 'Riverside books');
  final plans = [
    {
      'title': train,
      'subtitle': '09:10 – 09:45',
      'price': '¥ 60',
      'tag': t('直达', 'Direct')
    },
    {'title': bus, 'subtitle': '08:50 – 10:05', 'price': '¥ 25'}
  ];
  final metrics = [
    {'label': t('专注', 'Focus'), 'value': '2 h'},
    {'label': t('步数', 'Steps'), 'value': '8,250'},
    {'label': t('阅读', 'Reading'), 'value': '35 min'}
  ];
  final before = t('周三交付，运费包含在内。', 'Delivery Wednesday, shipping included.');
  final after = t('周二交付，运费另计。', 'Delivery Tuesday, shipping extra.');
  final input = {
    'id': 'n',
    'label': t('人数', 'People'),
    'min': 1,
    'max': 10,
    'value': 4,
    'step': 1
  };
  switch (group) {
    case 'charts':
      return [
        for (final pair in [
          ('bar', t('各项开销', 'Expenses')),
          ('pie', t('开销占比', 'Spend share')),
          ('line', t('每周步行距离', 'Walking distance')),
          ('area', t('每周骑行距离', 'Cycling distance'))
        ])
          item('chart', pair.$2, {
            'type': pair.$1,
            'labels': ['bar', 'pie'].contains(pair.$1)
                ? [train, hotel, food, bus]
                : ['03/01', '03/08', '03/15', '03/22'],
            'series': [
              {
                'name': ['pie', 'bar'].contains(pair.$1) ? 'CNY' : 'km',
                'type': pair.$1,
                'data': ['bar', 'pie'].contains(pair.$1)
                    ? [120, 320, 165, 35]
                    : [12, 22, 16, 30]
              }
            ]
          }),
        item('table', t('往返车次', 'Train times'), {
          'columns': [t('车次', 'Train'), t('出发', 'Depart'), t('到达', 'Arrive')],
          'rows': [
            ['G12', '08:15', '09:40'],
            ['G27', '17:15', '18:40']
          ]
        }),
        item('diagram', t('从草稿到交付', 'Review process'), {
          'nodes': [
            t('整理初稿', 'Draft'),
            t('核对引用', 'Verify sources'),
            t('确认后提交', 'Confirm and submit')
          ]
        }),
      ];
    case 'facts':
      return [
        item('finance', t('本月储蓄', 'Savings'), {
          'currency': 'CNY',
          'items': [
            {
              'label': t('旅行基金', 'Travel fund'),
              'value': '2,400',
              'amount': 2400
            },
            {'label': t('购书基金', 'Books'), 'value': '450', 'amount': 450}
          ]
        }),
        item('shopping', t('通勤背包', 'Commuter bags'), {
          'currency': 'CNY',
          'products': [
            {'name': t('轻量款 18L', 'Light 18L'), 'price': 189, 'rating': 4.6},
            {'name': t('防雨款 22L', 'Rainproof 22L'), 'price': 269, 'rating': 4.8}
          ]
        }),
        item('restaurant', t('展馆附近午餐', 'Lunch nearby'), {
          'restaurants': [
            {
              'name': t('青禾面馆', 'Garden noodles'),
              'cuisine': t('面食', 'Noodles'),
              'distance': '350 m',
              'rating': 4.7
            },
            {'name': t('小巷咖啡', 'Lane Café'), 'distance': '600 m', 'rating': 4.5}
          ]
        }),
      ];
    case 'travel':
      return [
        item('itinerary', t('周末半日游', 'Weekend trip'), {
          'origin': a,
          'destination': c,
          'legs': [
            {
              'title': bus,
              'from': a,
              'to': b,
              'time': '09:15',
              'duration': '25 min'
            },
            {
              'title': t('步行', 'Walk'),
              'from': b,
              'to': c,
              'time': '11:20',
              'duration': '15 min'
            }
          ]
        }),
        item('map', t('沿江路线示意', 'Route sketch'), {
          'markers': [
            {'label': a, 'x': 1, 'y': 4},
            {'label': b, 'x': 3, 'y': 2},
            {'label': c, 'x': 6, 'y': 3}
          ]
        }),
        item('tasks', t('行前准备', 'Before departure'), {
          'items': [
            {'label': t('预约展览', 'Reserve tickets'), 'done': true},
            {'label': t('下载离线地图', 'Download offline map')}
          ]
        }),
        item('follow-up', t('等待确认', 'Pending replies'), {
          'items': [
            {
              'title': t('民宿能否提前入住', 'Early check-in'),
              'status': 'needs-reply',
              'due': '16:00'
            },
            {'title': t('门票已出票', 'Tickets issued'), 'status': 'done'}
          ]
        }),
        item('answer', t('两人出行预算', 'Trip for two'), {
          'blocks': [
            {
              'kind': 'choice',
              'id': 'fare',
              'label': t('交通方式', 'Transport'),
              'options': [
                {'label': train, 'value': 60},
                {'label': bus, 'value': 25}
              ]
            },
            {
              'kind': 'bar',
              'label': t('两人往返', 'Round trip'),
              'expr': 'fare*4',
              'max': 300,
              'unit': ' CNY'
            },
            {
              'kind': 'detail',
              'label': t('怎么计算的？', 'Show calculation'),
              'text': t('单程票价 × 2 人 × 2 趟。',
                  'Single fare × two people × two journeys.')
            }
          ]
        })
      ];
    case 'writing':
      return [
        item('writing', t('给供应商的回信', 'Reply draft'), {
          'body': t('你好，\n请确认最晚发货时间，并将加急费用单独列在报价单里。谢谢！',
              'Please confirm dispatch time and itemize the express fee. Thank you.')
        }),
        item('answer', t('修改前后', 'Compare drafts'), {
          'blocks': [
            {'kind': 'revision', 'before': before, 'after': after}
          ]
        }),
        item('file-diff', t('交付条款', 'Delivery terms'), {
          'files': [
            {'path': 'order.md', 'before': before, 'after': after}
          ]
        }),
        item('sources', t('核对依据', 'Evidence'), {
          'items': [
            {'title': t('报价单 · 第 2 页', 'Quote · page 2'), 'snippet': after},
            {'title': t('订单初稿 · 第 3 条', 'Draft · clause 3'), 'snippet': before}
          ]
        }),
        item('code', t('计算含税价格', 'Price with tax'), {
          'lang': 'python',
          'code':
              'def total(price, rate):\n    return round(price * (1 + rate), 2)'
        }),
        item('link', t('参考页面', 'Reference'), {
          'url': 'https://example.invalid/guide',
          'label': t('示例链接', 'Example link')
        }),
        item('html', t('离线文档摘要', 'Offline preview'), {
          'summary': t('示例仅展示摘要，不加载网页。', 'Summary only. No page is loaded.'),
          'html': '<p>Demo</p>'
        }),
      ];
    case 'tools':
      return [
        item('calculator', t('聚餐分摊', 'Split the bill'), {
          'sliders': [input],
          'readouts': [
            {'label': t('每人', 'Per person'), 'expr': '360/n', 'unit': 'CNY'}
          ]
        }),
        item('formula', t('平均速度', 'Mean speed'), {
          'formula': r'v = \frac{s}{t}',
          'steps': [
            {'text': t('总路程除以总时间。', 'Divide total distance by total time.')}
          ]
        }),
        item('math-explorer', t('圆的面积', 'Circle area'), {
          'formula': r'A = \pi r^2',
          'sliders': [
            {...input, 'id': 'r', 'label': t('半径', 'Radius')}
          ],
          'readouts': [
            {'label': t('面积', 'Area'), 'expr': 'pi*r^2'}
          ]
        }),
        item('math-explorer', t('复数的旋转与乘方', 'Complex powers'), {
          'plot': {'mode': 'complex-polar'},
          'sliders': [
            {
              'id': 'theta',
              'label': t('辐角', 'Angle'),
              'unit': 'deg',
              'min': 0,
              'max': 360,
              'step': 5,
              'value': 45
            },
            {
              'id': 'n',
              'label': t('指数', 'Power'),
              'min': 1,
              'max': 5,
              'step': 1,
              'value': 2
            }
          ]
        }),
        item('function', t('正弦曲线', 'Sine wave'), {
          'expression': 'sin(x)',
          'domain': [-6.28, 6.28]
        }),
        item('quiz', t('心算练习', 'Mental maths'), {
          'questions': [
            {
              'question': '36 × 12 = ?',
              'q': '36 × 12 = ?',
              'options': ['412', '432', '462'],
              'correctIndex': 1,
              'explanation': '360 + 72 = 432'
            }
          ]
        }),
        item('flashcards', t('词汇复习', 'Vocabulary'), {
          'cards': [
            {'q': 'itinerary', 'a': t('旅行计划，行程单', 'A planned route or journey')}
          ]
        }),
      ];
    case 'inputs':
      return [
        item('actions', t('下一步', 'Next step'), {
          'actions': [
            {'label': t('先看时间表', 'View schedule'), 'prompt': 'Schedule'},
            {'label': t('比较预算', 'Compare costs'), 'prompt': 'Compare'}
          ]
        }),
        item('form', t('会议准备', 'Meeting details'), {
          'fields': [
            {'name': 'subject', 'label': t('主题', 'Subject'), 'type': 'text'},
            {'name': 'note', 'label': t('备注', 'Notes'), 'type': 'textarea'}
          ],
          'submitLabel': t('生成草稿', 'Draft')
        }),
        {
          'type': 'Col',
          'title': t('提醒设置', 'Reminders'),
          'children': [
            {
              'type': 'Checkbox',
              'name': 'notify',
              'label': t('提前通知', 'Notify in advance')
            },
            {'type': 'DatePicker', 'name': 'day', 'label': t('日期', 'Date')},
            {'type': 'TimePicker', 'name': 'hour', 'label': t('时间', 'Time')}
          ]
        },
        {
          'type': 'Form',
          'title': t('活动报名', 'Event registration'),
          'children': [
            {'type': 'Input', 'id': 'name', 'label': t('称呼', 'Name')},
            {
              'type': 'Select',
              'id': 'mode',
              'label': t('参会方式', 'Attendance'),
              'options': [t('现场', 'In person'), t('线上', 'Online')]
            },
            {'type': 'Textarea', 'id': 'needs', 'label': t('其他需求', 'Requests')},
            {
              'type': 'Button',
              'id': 'draft',
              'label': t('预览报名信息', 'Preview registration'),
              'onClickAction': {'type': 'submit'}
            }
          ]
        },
        {
          'type': 'Box',
          'title': t('重复计划', 'Recurring plan'),
          'children': [
            {'type': 'Label', 'text': t('每周哪几天提醒？', 'Which days?')},
            {
              'type': 'DayPicker',
              'days': zh
                  ? ['一', '二', '三', '四', '五', '六', '日']
                  : ['M', 'Tu', 'W', 'Th', 'F', 'Sa', 'Su']
            },
            {'type': 'Divider'},
            {'type': 'Text', 'text': t('提醒方式', 'Delivery')},
            {
              'type': 'RadioGroup',
              'name': 'channel',
              'options': [t('静音', 'Silent'), t('响铃', 'Sound')]
            }
          ]
        },
        {
          'type': 'ListView',
          'title': t('本周资料', 'Reading list'),
          'children': [
            {'id': 'a', 'title': 'brief.pdf', 'subtitle': '2.5 MB'},
            {'id': 'b', 'title': 'notes.md', 'subtitle': '12 KB'}
          ]
        },
        {
          'type': 'Card',
          'title': t('备份概览', 'Backup status'),
          'children': [
            {
              'type': 'Row',
              'children': [
                {'type': 'Title', 'text': t('本地快照', 'Local snapshot')},
                {'type': 'Badge', 'label': t('备份中', 'Saving')}
              ]
            },
            {'type': 'Spacer'},
            {'type': 'Progress', 'value': 0.6},
            {'type': 'Caption', 'text': '3 GB / 5 GB'},
            {
              'type': 'Markdown',
              'text': t('剩余 **2 GB**。', '**2 GB** remaining.')
            },
            {
              'type': 'Chart',
              'labels': ['1', '2', '3', '4'],
              'series': [
                {
                  'type': 'bar',
                  'name': 'GB',
                  'data': [1, 2, 4, 3]
                }
              ]
            }
          ]
        },
      ];
    case 'system':
      return [
        item('status', t('设备连接', 'Devices'), {
          'items': [
            {'label': 'Mac', 'state': 'ready', 'value': t('已连接', 'Connected')},
            {
              'label': 'Android',
              'state': 'pending',
              'value': t('等待配对', 'Waiting')
            }
          ]
        }),
        item('kv', t('传输信息', 'Transfer details'), {
          'items': [
            {'label': t('文件', 'File'), 'value': 'notes.pdf'},
            {'label': t('大小', 'Size'), 'value': '2.1 MB'}
          ]
        }),
        item('progress', t('整理文件', 'Organizing files'), {
          'percent': 65,
          'steps': [
            {'label': t('扫描', 'Scan'), 'state': 'done'},
            {'label': t('归类', 'Sort'), 'state': 'running'}
          ]
        }),
        item('metric', t('今日步数', 'Steps today'),
            {'value': '8,250', 'delta': '+12%', 'trend': 'up'}),
        item('usage', t('硬盘空间', 'Storage'), {
          'service': t('移动硬盘', 'External drive'),
          'meters': [
            {
              'label': t('已用', 'Used'),
              'percent': 42,
              'usedText': '210 / 500 GB'
            }
          ]
        }),
        item('dashboard', t('今天的活动', 'Today'), {'metrics': metrics})
      ];
    case 'reading':
      return [
        item('text', t('阅读摘要', 'Summary'), {
          'text': t('**三点前**取票。凭预约码入场，记得带证件。',
              'Collect tickets **before 3 pm** and bring ID.')
        }),
        for (final k in ['cards', 'comparison', 'gallery'])
          item(
              k,
              k == 'cards'
                  ? t('出行方案', 'Options')
                  : k == 'gallery'
                      ? t('收藏路线', 'Saved routes')
                      : t('交通对比', 'Compare routes'),
              {'items': plans, 'cards': plans}),
        item('accordion', t('参观须知', 'Visitor guide'), {
          'sections': [
            {
              'title': t('如何入场？', 'Entry'),
              'body': t('出示预约码。', 'Show your booking code.')
            },
            {
              'title': t('可以拍照吗？', 'Photography'),
              'body': t('请关闭闪光灯。', 'Turn off flash.')
            }
          ]
        })
      ];
    default:
      return [];
  }
}
