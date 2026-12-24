import 'iui_catalog.dart';

/// Intelligence UI 2.0 expanded showcase catalog:
/// Preserves all 68 baseline examples (in `iui_catalog.dart` + `iui_examples.dart`)
/// and adds 90 genuinely distinct examples across editorial, advanced charts,
/// science/math/physics, life/schedule, office/productivity, learning, dev-ops,
/// micro-tools, OpenAI-reference-inspired interactive tools, and composite answers.
Map<String, String> iuiGroupsV2(bool zh) => {
      'editorial': zh ? '内容与阅读' : 'Editorial',
      'pro_charts': zh ? '高级图表' : 'Pro Charts',
      'science': zh ? '科学模拟' : 'Science',
      'life': zh ? '生活与日程' : 'Life & Plan',
      'office': zh ? '办公协作' : 'Office',
      'learning': zh ? '知识学习' : 'Learning',
      'devops': zh ? '代码与设备' : 'Dev & Device',
      'microtools': zh ? '实用微工具' : 'Micro Tools',
      'composite': zh ? '复合回答' : 'Composite',
    };

List<IuiSample> iuiSamplesV2(String group, bool zh) {
  String t(String a, String b) => zh ? a : b;
  IuiSample s(String kind, String title, IuiSample body) =>
      {'kind': kind, 'title': title, ...body};

  switch (group) {
    case 'editorial':
      return [
        s('answer', t('行内可调数值（贝果配方）', 'Inline bagel scaler'), {
          'schemaVersion': 2,
          'blocks': [
            {'kind': 'text', 'text': t('要烤多少个贝果？点击下方数字直接按比例换算用料。', 'Scale the classic 3-bagel dough formula live:')},
            {'kind': 'inline-var', 'id': 'qty', 'prefix': t('烘烤数量', 'Bake'), 'suffix': t('个贝果', 'bagels'), 'min': 1, 'max': 24, 'value': 7, 'step': 1},
            {'kind': 'result', 'label': t('高筋面粉', 'Bread flour'), 'expr': 'qty*75', 'unit': 'g'},
            {'kind': 'result', 'label': t('温水', 'Water'), 'expr': 'qty*45', 'unit': 'g'},
            {'kind': 'result', 'label': t('海盐', 'Salt'), 'expr': 'qty*2', 'unit': 'g'},
            {'kind': 'result', 'label': t('酵母', 'Yeast'), 'expr': 'round(qty*0.6, 1)', 'unit': 'g'},
          ],
        }),
        s('glossary', t('摄影曝光术语速查', 'Exposure glossary'), {
          'terms': [
            {'term': t('光圈 (f-stop)', 'Aperture'), 'definition': t('镜头通光孔径大小，数值越小进光越多、景深越浅。', 'Opening controlling light and depth of field.')},
            {'term': t('快门速度', 'Shutter speed'), 'definition': t('感光元件暴露在光线下的时长，决定动态凝结或拖影。', 'Duration the sensor collects light.')},
            {'term': 'ISO', 'definition': t('感光度增益。提高 ISO 可提亮暗部，但会增加噪点。', 'Digital gain balancing brightness against noise.')},
          ],
        }),
        s('callout', t('重要假设说明', 'Key assumption note'), {
          'tone': 'info',
          'label': t('计算前提', 'Model assumption'),
          'text': t('以下通勤耗时按工作日早 08:30 非雨天估算；如遇暴雨请额外预留 **15 分钟**。', 'Travel time assumes dry weekday traffic; add **15 min** in heavy rain.'),
        }),
        s('callout', t('风险警示标注', 'Caution annotation'), {
          'tone': 'warn',
          'label': t('不可逆操作', 'Irreversible step'),
          'text': t('清理缓存不会影响聊天记录，但会移除未上传的离线缩略图草稿。', 'Clearing cache preserves messages but drops unsynced draft thumbnails.'),
        }),
        s('toc', t('长篇技术报告目录', 'Report table of contents'), {
          'sections': [
            {'level': 1, 'title': t('核心结论与指标概览', 'Executive overview'), 'meta': '2 min', 'summary': t('先用三行总结本月关键变化，方便快速决策。', 'Three-line synthesis of key changes.')},
            {'level': 2, 'title': t('成本结构拆分', 'Cost breakdown'), 'meta': '4 min', 'summary': t('对比服务器、模型调用与存储三项占比。', 'Compute, model, and storage breakdown.')},
            {'level': 2, 'title': t('延迟与稳定性验证', 'Latency validation'), 'meta': '3 min', 'summary': t('给出 p50 / p95 响应时间分布。', 'p50 and p95 latency profile.')},
            {'level': 1, 'title': t('下季度行动建议', 'Next quarter plan'), 'meta': '2 min', 'summary': t('列出按优先级排序的 4 项改进措施。', 'Four prioritized engineering initiatives.')},
          ],
        }),
        s('bilingual', t('中英双语段落对照', 'Bilingual passage compare'), {
          'sourceLang': 'English',
          'targetLang': t('中文', 'Chinese'),
          'pairs': [
            {'source': 'Strong defaults let the model focus on judgment instead of styling boilerplate.', 'target': '优秀的默认设计让模型专注于表达判断，而不是反复编写样式样板。', 'note': t('注意 judgment 在此指“何时用何种界面”的取舍能力。', 'Judgment refers to choosing the right medium.')},
            {'source': 'State must survive streaming updates without snapping controls back.', 'target': '流式输出过程中必须保持交互状态，不能让控件弹回初始值。'},
          ],
        }),
        s('editable-snippet', t('可编辑周报片段', 'Editable weekly update'), {
          'text': t('本周完成了 Intelligence UI 2.0 核心编译器与响应式运行时重构，并补充了 90+ 个真实场景组件预览。', 'Completed the Intelligence UI 2.0 compiler, reactive runtime, and 90+ new native component examples.'),
        }),
        s('ask-followup', t('局部追问建议', 'Contextual follow-ups'), {
          'quote': t('“先确定问题是否需要交互，再决定使用文字、图表还是小工具。”', '"Decide whether interaction helps before choosing charts or tools."'),
          'prompts': [
            {'label': t('给我看反例', 'Show anti-patterns'), 'prompt': 'Show anti-patterns where prose beats widgets'},
            {'label': t('精简成 3 条准则', 'Summarize in 3 rules'), 'prompt': 'Summarize these UI rules in 3 bullets'},
            {'label': t('结合代码说明', 'Show code example'), 'prompt': 'Show a minimal v2 answer JSON example'},
          ],
        }),
        s('heading', t('排版层级示例', 'Typography hierarchy'), {
          'text': t('标题层级清晰可见', 'Clear typographic hierarchy'),
        }),
        s('answer', t('原文/改动/改稿三态对照', 'Draft revision 3-mode'), {
          'blocks': [
            {'kind': 'revision', 'before': 'Launch moves to Tuesday. Engineering signs off before noon.', 'after': 'Launch moves to Thursday. Engineering and Support sign off before noon.'},
          ],
        }),
      ];

    case 'pro_charts':
      return [
        s('radar', t('两款耳机多维评分', 'Headphones radar compare'), {
          'axes': [t('降噪', 'ANC'), t('音质', 'Sound'), t('舒适', 'Comfort'), t('续航', 'Battery'), t('通话', 'Calls')],
          'max': 100,
          'series': [
            {'name': t('轻量款 A', 'Model A'), 'data': [88, 82, 94, 76, 85]},
            {'name': t('旗舰款 B', 'Model B'), 'data': [95, 92, 78, 90, 88]},
          ],
        }),
        s('heatmap', t('一周专注时段热力图', 'Weekly focus heatmap'), {
          'unit': 'm',
          'rows': [t('上午', 'AM'), t('下午', 'PM'), t('晚间', 'Eve')],
          'columns': [t('一', 'Mon'), t('二', 'Tue'), t('三', 'Wed'), t('四', 'Thu'), t('五', 'Fri')],
          'values': [
            [85, 95, 60, 110, 75],
            [40, 55, 90, 70, 50],
            [30, 20, 45, 60, 15],
          ],
        }),
        s('box-plot', t('各线路通勤耗时分布', 'Commute latency box plot'), {
          'unit': 'min',
          'groups': [
            {'label': t('地铁 2 号线', 'Metro 2'), 'min': 32, 'q1': 35, 'median': 38, 'q3': 41, 'max': 45},
            {'label': t('公交快线', 'Express Bus'), 'min': 28, 'q1': 38, 'median': 46, 'q3': 56, 'max': 72},
            {'label': t('打车直达', 'Ride-hail'), 'min': 22, 'q1': 31, 'median': 42, 'q3': 58, 'max': 80},
          ],
        }),
        s('waterfall', t('月度预算结余桥图', 'Monthly cashflow waterfall'), {
          'unit': '¥',
          'steps': [
            {'label': t('月预算', 'Budget'), 'value': 12000, 'total': true},
            {'label': t('房租水电', 'Housing'), 'value': -4200},
            {'label': t('餐饮日用', 'Dining'), 'value': -2450},
            {'label': t('交通出行', 'Transit'), 'value': -680},
            {'label': t('退税补贴', 'Refund'), 'value': 450},
            {'label': t('月底结余', 'Remaining'), 'total': true},
          ],
        }),
        s('treemap', t('硬盘空间占用占比', 'Disk usage treemap'), {
          'unit': 'GB',
          'items': [
            {'label': t('项目代码', 'Projects'), 'value': 82},
            {'label': t('照片视频', 'Media'), 'value': 64},
            {'label': t('模型缓存', 'Models'), 'value': 48},
            {'label': t('模拟器', 'Emulators'), 'value': 34},
            {'label': t('文档资料', 'Docs'), 'value': 16},
          ],
        }),
        s('sankey', t('家庭能源去向流图', 'Household energy flow'), {
          'unit': 'kWh',
          'links': [
            {'from': t('市电', 'Grid'), 'to': t('空调', 'HVAC'), 'value': 140},
            {'from': t('市电', 'Grid'), 'to': t('厨电', 'Kitchen'), 'value': 65},
            {'from': t('光伏', 'Solar'), 'to': t('厨电', 'Kitchen'), 'value': 35},
            {'from': t('光伏', 'Solar'), 'to': t('照明', 'Lighting'), 'value': 40},
            {'from': t('光伏', 'Solar'), 'to': t('储能', 'Battery'), 'value': 55},
          ],
        }),
        s('gantt', t('重构里程碑甘特图', 'Refactor milestone Gantt'), {
          'unit': 'd',
          'tasks': [
            {'label': t('协议与编译器', 'Compiler'), 'start': 0, 'end': 4, 'progress': 1.0},
            {'label': t('响应式运行时', 'Runtime'), 'start': 2, 'end': 7, 'progress': 0.9},
            {'label': t('组件重构', 'Components'), 'start': 4, 'end': 11, 'progress': 0.75},
            {'label': t('四端图集验收', 'Visual QA'), 'start': 9, 'end': 14, 'progress': 0.4},
          ],
        }),
        s('calendar-heatmap', t('30 天阅读打卡热力', '30-day reading heatmap'), {
          'unit': 'min',
          'days': [
            for (var d = 1; d <= 30; d++)
              {'date': '12/$d', 'value': (d % 7 == 0) ? 0 : ((d * 17) % 65 + 10)},
          ],
        }),
        s('chart', t('多序列分组柱状图', 'Grouped bar comparison'), {
          'type': 'bar',
          'labels': ['Q1', 'Q2', 'Q3', 'Q4'],
          'series': [
            {'name': t('今年', '2026'), 'type': 'bar', 'data': [120, 145, 162, 190]},
            {'name': t('去年', '2025'), 'type': 'bar', 'data': [98, 130, 140, 155]},
          ],
        }),
        s('chart', t('营收增速折线面积图', 'Multi-line trend'), {
          'type': 'line',
          'labels': ['W1', 'W2', 'W3', 'W4', 'W5', 'W6'],
          'series': [
            {'name': t('移动端', 'Mobile'), 'type': 'area', 'data': [42, 49, 55, 61, 68, 74]},
            {'name': t('桌面端', 'Desktop'), 'type': 'line', 'data': [30, 34, 33, 41, 46, 52]},
          ],
        }),
        s('answer', t('八次 5 公里配速追踪', 'Last eight 5K runs'), {
          'blocks': [
            {'kind': 'text', 'text': t('从 28:10 提升到了 25:40。拖动折线查看每次跑步详情：', 'You improved from 28:10 to 25:40. Scrub any run:')},
            {'kind': 'trend', 'id': 'run', 'label': t('5K 用时', '5K time'), 'unit': ' min', 'points': [['#1', 28.17], ['#2', 27.9], ['#3', 27.8], ['#4', 27.3], ['#5', 26.8], ['#6', 26.4], ['#7', 26.0], ['#8', 25.67]]},
            {'kind': 'result', 'label': t('比首次快了', 'Faster than Run 1'), 'expr': '28.17-run', 'unit': ' min'},
          ],
        }),
      ];

    case 'science':
      return [
        s('parametric', t('利萨如参数曲线', 'Lissajous parametric curve'), {
          'xExpr': 'sin(a*t)',
          'yExpr': 'sin(b*t)',
          'tMin': 0,
          'tMax': 6.283,
          'sliders': [
            {'id': 'a', 'label': 'a', 'min': 1, 'max': 5, 'value': 3, 'step': 1},
            {'id': 'b', 'label': 'b', 'min': 1, 'max': 5, 'value': 2, 'step': 1},
          ],
        }),
        s('parametric', t('极坐标玫瑰线', 'Polar rose curve'), {
          'mode': 'polar',
          'rExpr': 'cos(k*theta)',
          'tMin': 0,
          'tMax': 6.283,
          'sliders': [
            {'id': 'k', 'label': t('瓣数参数 k', 'Petals k'), 'min': 2, 'max': 7, 'value': 4, 'step': 1},
          ],
        }),
        s('surface-3d', t('三维波纹曲面（可拖动旋转）', '3D wave surface'), {
          'expr': 'sin(sqrt(x^2+y^2))',
        }),
        s('surface-3d', t('三维马鞍面', '3D saddle surface'), {
          'expr': '(x^2 - y^2) / 5',
        }),
        s('schematic', t('欧姆定律可调电路', 'Interactive Ohm circuit'), {
          'schematic': 'circuit',
          'voltage': 12,
          'resistance': 6,
        }),
        s('schematic', t('凸透镜成像光路', 'Thin-lens optics ray trace'), {
          'schematic': 'optics',
          'focalLength': 20,
          'objectDistance': 45,
        }),
        s('schematic', t('斜抛运动轨迹模拟', 'Projectile trajectory sim'), {
          'schematic': 'mechanics',
          'speed': 26,
          'angleDeg': 42,
        }),
        s('animator', t('行波传播动态演示', 'Traveling wave animator'), {
          'expr': 'sin(x - t)',
          'label': t('相位 t', 'Phase t'),
          'min': 0,
          'max': 6.28,
          'durationSec': 4,
        }),
        s('canvas', t('星轨曝光时长示意', 'Star trail exposure'), {
          'aspectRatio': 1.5,
          'primitives': [
            {'type': 'circle', 'cx': 50, 'cy': 50, 'r': 42, 'color': 'muted'},
            {'type': 'circle', 'cx': 50, 'cy': 50, 'r': 28, 'color': 'accent'},
            {'type': 'circle', 'cx': 50, 'cy': 50, 'r': 14, 'color': 'ok'},
            {'type': 'circle', 'cx': 50, 'cy': 50, 'r': 2, 'fill': true, 'color': 'accent'},
            {'type': 'text', 'x': 50, 'y': 92, 'text': t('北天极 · 固定机位', 'Celestial pole · fixed camera')},
          ],
        }),
        s('answer', t('日落方位角季节模拟', 'Seasonal sunset bearing'), {
          'blocks': [
            {'kind': 'text', 'text': t('地球自转轴倾角使日落方向在一年内约 240° 至 300° 间摆动。', 'Axial tilt swings sunset bearing roughly between 240° and 300° across the year.')},
            {'kind': 'choice', 'id': 'season', 'label': t('选择节气', 'Season'), 'options': [{'label': t('冬至', 'Winter'), 'value': 240}, {'label': t('春/秋分', 'Equinox'), 'value': 270}, {'label': t('夏至', 'Summer'), 'value': 300}]},
            {'kind': 'result', 'label': t('日落方位角', 'Sunset bearing'), 'expr': 'season', 'unit': '°'},
            {'kind': 'sketch', 'label': t('西侧地平线日落方向示意', 'Western horizon bearing'), 'lines': [[10, 80, 90, 80], [50, 80, 50, 15], [50, 80, '50+(season-270)*0.9', 30]]},
          ],
        }),
        s('function', t('阻尼振动包络曲线', 'Damped oscillation'), {
          'functions': [
            {'expr': 'exp(-0.2*x)*cos(3*x)', 'label': 'e^(-0.2x) cos(3x)'},
            {'expr': 'exp(-0.2*x)', 'label': '+e^(-0.2x)'},
            {'expr': '-exp(-0.2*x)', 'label': '-e^(-0.2x)'},
          ],
          'domain': [0, 12],
        }),
      ];

    case 'life':
      return [
        s('week-plan', t('本周日程与冲突标记', 'Weekly plan with conflicts'), {
          'mode': 'suggested',
          'days': [
            {'day': t('周一', 'Mon'), 'events': [{'time': '09:30', 'title': t('产品周会', 'Product sync')}, {'time': '15:00', 'title': t('牙医复诊', 'Dentist'), 'note': t('提前 25 分钟出发', 'Leave 25m early')}]},
            {'day': t('周二', 'Tue'), 'conflict': true, 'events': [{'time': '14:00', 'title': t('客户评审', 'Client review'), 'status': 'conflict', 'note': t('与 14:30 设计对齐重叠', 'Overlaps 14:30 design sync')}, {'time': '14:30', 'title': t('设计对齐', 'Design sync'), 'status': 'conflict'}]},
            {'day': t('周三', 'Wed'), 'events': [{'time': '19:00', 'title': t('夜跑 5 公里', 'Evening 5K run')}]},
          ],
        }),
        s('habit-tracker', t('每日习惯与连续天数', 'Habit streak tracker'), {
          'habits': [
            {'label': t('深度阅读 30 分钟', 'Read 30 min'), 'streak': 12, 'doneToday': true, 'week': [true, true, true, false, true, true, true]},
            {'label': t('力量或慢跑', 'Exercise'), 'streak': 4, 'doneToday': false, 'week': [true, false, true, true, true, false, false]},
            {'label': t('睡前断网', 'Screen-free wind-down'), 'streak': 7, 'doneToday': true, 'week': [true, true, true, true, true, true, true]},
          ],
        }),
        s('weather-compare', t('西雅图与波特兰天气对比', 'Seattle vs Portland weather'), {
          'source': t('示例气象数据', 'Sample weather feed'),
          'cities': [
            {'city': t('西雅图', 'Seattle'), 'condition': t('阴', 'Cloudy'), 'lo': 7, 'hi': 12, 'temp': 11},
            {'city': t('波特兰', 'Portland'), 'condition': t('晴间多云', 'Partly sunny'), 'lo': 9, 'hi': 16, 'temp': 14},
            {'city': t('旧金山', 'San Francisco'), 'condition': t('微风', 'Breezy'), 'lo': 11, 'hi': 19, 'temp': 17},
          ],
        }),
        s('booking', t('往返航班与高铁对比', 'Flight & rail compare'), {
          'route': t('上海 → 北京', 'SHA → PEK'),
          'currency': '¥',
          'options': [
            {'title': t('高铁 G12', 'Rail G12'), 'time': '08:15 – 12:38', 'duration': '4h 23m', 'durationMin': 263, 'stops': t('直达', 'Direct'), 'price': 553},
            {'title': t('航班 MU5103', 'Flight MU5103'), 'time': '09:00 – 11:20', 'duration': '2h 20m', 'durationMin': 140, 'stops': t('直飞', 'Nonstop'), 'price': 860},
            {'title': t('高铁 G20', 'Rail G20'), 'time': '14:00 – 18:18', 'duration': '4h 18m', 'durationMin': 258, 'stops': t('直达', 'Direct'), 'price': 610},
          ],
        }),
        s('recipe', t('番茄炖牛腩（按人数换算）', 'Tomato beef stew scaler'), {
          'servings': 3,
          'ingredients': [
            {'name': t('牛腩', 'Beef brisket'), 'qty': 600, 'unit': 'g'},
            {'name': t('熟番茄', 'Ripe tomatoes'), 'qty': 3, 'unit': t('个', 'pcs')},
            {'name': t('土豆', 'Potatoes'), 'qty': 300, 'unit': 'g'},
            {'name': t('生抽', 'Soy sauce'), 'qty': 2, 'unit': t('勺', 'tbsp')},
          ],
          'steps': [
            {'text': t('牛腩焯水撇浮沫，控干备用。', 'Blanch beef brisket and drain.'), 'timerSec': 300},
            {'text': t('番茄炒出红汁，下牛腩翻炒均匀。', 'Sauté tomatoes until saucy, add beef.')},
            {'text': t('加水没过食材，小火慢炖 45 分钟。', 'Simmer gently for 45 minutes.'), 'timerSec': 2700},
          ],
        }),
        s('goal-review', t('季度个人目标复盘', 'Quarterly goal review'), {
          'goals': [
            {'title': t('完成 12 本非虚构阅读', 'Read 12 non-fiction books'), 'progress': 75, 'reflection': t('本月已读 9 本，保持周末早晨阅读节奏。', '9 complete; morning weekends worked best.')},
            {'title': t('半程马拉松备赛', 'Half-marathon training'), 'progress': 52, 'reflection': t('配速稳步上升，注意膝关节恢复。', 'Pace improving steadily; watch recovery.')},
            {'title': t('整理个人知识库', 'Organize personal notes'), 'progress': 88, 'reflection': t('仅剩旅行档案待归类。', 'Only travel archive remaining.')},
          ],
        }),
        s('answer', t('聚餐账单AA分摊计算', 'Dinner bill splitter'), {
          'blocks': [
            {'kind': 'range', 'id': 'bill', 'label': t('餐费总额', 'Bill total'), 'min': 100, 'max': 2000, 'value': 640, 'divisions': 38, 'unit': '¥'},
            {'kind': 'range', 'id': 'ppl', 'label': t('人数', 'People'), 'min': 2, 'max': 12, 'value': 4, 'divisions': 10, 'unit': t('人', 'ppl')},
            {'kind': 'choice', 'id': 'tip', 'label': t('服务费', 'Tip'), 'options': [{'label': '0%', 'value': 0}, {'label': '10%', 'value': 0.1}, {'label': '15%', 'value': 0.15}]},
            {'kind': 'result', 'label': t('每人应付', 'Per person'), 'expr': 'bill*(1+tip)/ppl', 'unit': ' CNY'},
          ],
        }),
        s('tasks', t('周末露营清单', 'Weekend camping checklist'), {
          'items': [
            {'label': t('帐篷与地钉', 'Tent and stakes'), 'done': true},
            {'label': t('防潮垫与睡袋', 'Sleeping pad and bag'), 'done': true},
            {'label': t('头灯与备用电池', 'Headlamp and batteries')},
            {'label': t('离线地图与充电宝', 'Offline maps and power bank')},
          ],
        }),
        s('decision', t('三方案桌面端对比', '3-option Mac comparison'), {
          'recommendation': t('均衡需求优先选方案 B', 'Option B balances battery and speed'),
          'options': [
            {'title': t('轻量本 A', 'Ultralight A'), 'fields': [{'label': t('重量', 'Weight'), 'value': '1.1 kg'}, {'label': t('续航', 'Battery'), 'value': '14 h'}, {'label': t('价格', 'Price'), 'value': '¥6,999'}]},
            {'title': t('全能本 B', 'All-round B'), 'recommended': true, 'badge': t('推荐', 'Pick'), 'fields': [{'label': t('重量', 'Weight'), 'value': '1.4 kg'}, {'label': t('续航', 'Battery'), 'value': '18 h'}, {'label': t('价格', 'Price'), 'value': '¥8,499'}]},
            {'title': t('工作站 C', 'Studio C'), 'fields': [{'label': t('重量', 'Weight'), 'value': '2.1 kg'}, {'label': t('续航', 'Battery'), 'value': '12 h'}, {'label': t('价格', 'Price'), 'value': '¥12,999'}]},
          ],
        }),
        s('budget', t('年度旅行预算超支预警', 'Travel budget over-alert'), {
          'currency': '¥',
          'mode': 'estimate',
          'period': '2026',
          'totalBudget': 10000,
          'spent': 10850,
          'categories': [
            {'label': t('机票交通', 'Flights'), 'allocated': 4500, 'spent': 5100},
            {'label': t('酒店住宿', 'Lodging'), 'allocated': 3500, 'spent': 3650},
            {'label': t('当地餐饮', 'Meals'), 'allocated': 2000, 'spent': 2100},
          ],
        }),
      ];

    case 'office':
      return [
        s('email-draft', t('延期沟通邮件草稿与对比', 'Email draft & diff'), {
          'to': 'vendor@example.invalid',
          'subject': t('关于周五交付时间的确认', 'Confirming Friday delivery window'),
          'before': t('您好，我们要改到周五交付，请尽快确认。', 'Hi, we need to move delivery to Friday. Please confirm ASAP.'),
          'body': t('您好，因需求微调，原定周四的交付希望顺延至周五 17:00 前。若会产生加急费用请提前单独列出，感谢支持！', 'Hi team, due to a minor scope adjustment, could we shift delivery from Thursday to Friday by 17:00? Please flag any extra fee separately. Thanks!'),
        }),
        s('file-preview', t('合同附件摘要预览', 'Contract excerpt preview'), {
          'filename': '2026-service-agreement-v3.pdf',
          'mime': 'PDF',
          'size': '1.4 MB',
          'updatedAt': '2026-12-20',
          'excerpt': t('第 4.2 条：双方确认所有定制交付物均在验收通过后 15 个工作日内完成结算，变更须以书面形式确认。', 'Clause 4.2: Custom deliverables settle within 15 business days after acceptance; scope changes require written sign-off.'),
        }),
        s('doc-review', t('文档段落修改与逐项采纳', 'Document edit review'), {
          'edits': [
            {'section': t('开篇摘要', 'Executive summary'), 'before': t('本方案可能可以节省一些时间。', 'This approach might possibly save some time.'), 'after': t('本方案预计减少约 30% 的重复配置步骤。', 'This approach cuts repetitive setup steps by ~30%.')},
            {'section': t('风险条款', 'Risk note'), 'before': t('没有重大风险。', 'No major risks.'), 'after': t('离线模式下需提前缓存字体与静态资源。', 'Offline mode requires pre-cached fonts and assets.')},
          ],
        }),
        s('spreadsheet', t('季度费用可编辑公式表', 'Live formula spreadsheet'), {
          'columns': [t('项目', 'Item'), t('单价', 'Unit'), t('数量', 'Qty'), t('小计', 'Total')],
          'rows': [
            [t('域名续费', 'Domains'), '85', '3', '=B1*C1'],
            [t('对象存储', 'Storage'), '120', '2', '=B2*C2'],
            [t('备份盘', 'Backup'), '490', '1', '=B3*C3'],
            [t('合计', 'Sum'), '', '', '=SUM(D1:D3)'],
          ],
        }),
        s('meeting-notes', t('产品评审会议纪要', 'Product review notes'), {
          'decisions': [
            t('保留原有底部导航与输入框布局，仅重构消息内渲染层。', 'Preserve bottom nav and composer; refactor message renderer only.'),
            t('图集扩充至 150+ 示例并覆盖手机/Mac 浅深四套主题。', 'Expand showcase to 150+ samples across 4 device/theme pairs.'),
          ],
          'actions': [
            {'task': t('完成编译器循环依赖检测', 'Finish compiler cycle detection'), 'owner': 'A', 'due': '12/23'},
            {'task': t('复核暗色模式对比度', 'Audit dark mode contrast'), 'owner': 'B', 'due': '12/24'},
            {'task': t('输出离线图集并核查', 'Generate offline gallery'), 'owner': 'C', 'due': '12/25'},
          ],
        }),
        s('source-matrix', t('多来源事实交叉核对', 'Cross-source fact check'), {
          'sources': ['Doc A', 'Doc B', 'Quote C'],
          'claims': [
            {'claim': t('支持离线渲染', 'Offline rendering'), 'states': {'Doc A': 'verified', 'Doc B': 'verified', 'Quote C': 'verified'}},
            {'claim': t('含加急运费', 'Express shipping included'), 'states': {'Doc A': 'agree', 'Doc B': 'conflict', 'Quote C': 'partial'}},
            {'claim': t('默认启用云同步', 'Cloud sync on by default'), 'states': {'Doc A': '—', 'Doc B': 'conflict', 'Quote C': '—'}},
          ],
        }),
        s('report', t('月度体验分析报告', 'UX metrics report'), {
          'mode': 'simulated',
          'metrics': [
            {'label': t('首字可见', 'First text'), 'value': '180 ms'},
            {'label': t('控件可用', 'Interactive'), 'value': '420 ms'},
            {'label': t('回归通过', 'Tests'), 'value': '100%'},
          ],
          'summary': t('通过增量块编译，首段文字与已完成控件可在流式输出中途立即使用。', 'Incremental block compilation keeps early prose and controls usable mid-stream.'),
          'sections': [
            {'heading': t('关键发现', 'Key findings'), 'body': t('将 harsh Material 默认蓝替换为低饱和数据色板后，图表噪声显著下降。', 'Replacing saturated Material defaults with muted tones reduced visual clutter.')},
          ],
        }),
        s('batch-preview', t('批量文件归档确认', 'Batch archive preview'), {
          'risk': 'low',
          'items': [
            {'label': 'draft-01.md', 'detail': t('移至 archive/2026/', 'Move to archive/2026/')},
            {'label': 'notes-old.txt', 'detail': t('移至 archive/2026/', 'Move to archive/2026/')},
            {'label': 'temp-export.csv', 'detail': t('移至 archive/2026/', 'Move to archive/2026/'), 'selected': false},
          ],
        }),
        s('file-diff', t('多文件代码差异审阅', 'Multi-file diff review'), {
          'files': [
            {'path': 'lib/tokens.dart', 'hunks': [{'header': '@@ -12,3 +12,3 @@', 'lines': [' final gap = 12;', '-final accent = Colors.blue;', '+final accent = _calmAccent(seed);']}]},
            {'path': 'lib/chart.dart', 'before': 'palette = defaultBlue;', 'after': 'palette = IuiTokens.dataPalette(scheme);'},
          ],
        }),
        s('sources', t('引用溯源列表（含核对）', 'Verified sources list'), {
          'claim': t('关于流式自动闭合与状态保持的设计参考', 'Reference notes on streaming & state'),
          'verifiedAt': '2026-12-22',
          'items': [
            {'id': '1', 'title': 'How we built Intelligent UI in ChatGPT', 'source': 'OpenAI Engineering', 'date': '2026-12-18', 'verified': true, 'quote': 'Components render as native views and preserve identity across streaming updates.'},
            {'id': '2', 'title': 'Moze Local Regression Suite', 'source': 'Workspace', 'date': '2026-12-22', 'verified': true},
          ],
        }),
      ];

    case 'learning':
      return [
        s('mind-map', t('微积分知识结构导图', 'Calculus concept map'), {
          'root': t('一元微积分', 'Single-variable calculus'),
          'branches': [
            {
              'label': t('极限与连续', 'Limits'),
              'note': t('刻画无限趋近时的局部行为', 'Describes local behavior near a point'),
              'children': [
                {'label': t('夹逼准则', 'Squeeze theorem')},
                {'label': t('洛必达法则', "L'Hôpital's rule")},
              ],
            },
            {
              'label': t('导数', 'Derivatives'),
              'note': t('瞬时变化率与切线斜率', 'Instantaneous rate of change'),
              'children': [
                {'label': t('链式法则', 'Chain rule')},
                {'label': t('极值与拐点', 'Extrema & inflection')},
              ],
            },
            {
              'label': t('积分', 'Integrals'),
              'note': t('连续量的累积面积', 'Continuous accumulation'),
              'children': [
                {'label': t('微积分基本定理', 'FTC')},
                {'label': t('分部积分', 'Integration by parts')},
              ],
            },
          ],
        }),
        s('language-study', t('日语短句逐词语法解析', 'Japanese phrase breakdown'), {
          'phrase': '電車が遅れています',
          'reading': 'でんしゃ が おくれて います',
          'translation': t('电车晚点了。', 'The train is running late.'),
          'tokens': [
            {'word': '電車', 'pos': t('名词', 'noun'), 'meaning': t('电车', 'train')},
            {'word': 'が', 'pos': t('助词', 'particle'), 'meaning': t('提示主语', 'subject marker')},
            {'word': '遅れて', 'pos': t('动词て形', 'te-form'), 'meaning': t('迟到/延误', 'be delayed')},
            {'word': 'います', 'pos': t('补助动词', 'aux'), 'meaning': t('持续状态', 'ongoing state')},
          ],
          'grammar': t('「て形 + います」表示动作结果产生的持续状态（电车处于晚点中）。', 'Te-form + imasu expresses a continuing resultant state.'),
        }),
        s('language-study', t('英文词汇深解与例句', 'English idiom study'), {
          'phrase': 'Trade-off',
          'reading': '/ˈtreɪd.ɔːf/',
          'translation': t('权衡；取舍', 'A balance achieved between two incompatible features'),
          'tokens': [
            {'word': 'trade', 'pos': 'verb', 'meaning': t('交换', 'exchange')},
            {'word': 'off', 'pos': 'particle', 'meaning': t('抵消', 'offset')},
          ],
          'grammar': t('例句：Every UI format comes with a speed-vs-expressivity trade-off.', 'Example: Every UI format comes with a speed-vs-expressivity trade-off.'),
        }),
        s('history-timeline', t('计算机界面演进时间轴', 'Computing UI chronology'), {
          'events': [
            {'year': '1968', 'region': 'Menlo Park', 'title': t('鼠标与超文本演示', 'The Mother of All Demos'), 'detail': t('首次展示鼠标、窗口、超链接与协同编辑。', 'Introduced mouse, windows, hypertext, and live collaboration.')},
            {'year': '1984', 'region': 'Cupertino', 'title': t('桌面图形界面普及', 'Desktop GUI era'), 'detail': t('隐喻化的桌面、菜单栏与直接操作进入个人电脑。', 'Direct manipulation and menus reached personal computers.')},
            {'year': '2007', 'region': 'Global', 'title': t('多点触控移动时代', 'Multi-touch mobile'), 'detail': t('手势、物理惯性与原生应用重新定义交互。', 'Gestures and physics-driven native UI defined smartphones.')},
            {'year': '2026', 'region': 'Global', 'title': t('生成式原生交互界面', 'Generative native UI'), 'detail': t('模型在对话中按需组合文字、图表与原生交互控件。', 'Models compose prose, visuals, and native controls dynamically.')},
          ],
        }),
        s('answer', t('三对二复合节奏拍手训练', '3-against-2 polyrhythm trainer'), {
          'blocks': [
            {'kind': 'text', 'text': t('左手打 2 拍，右手打 3 拍。用“下一步”逐拍感受错位合奏：', 'Left hand plays 2, right hand plays 3. Step through 6 pulses:')},
            {'kind': 'guide', 'id': 'beat', 'label': t('节拍脉冲', 'Pulse'), 'steps': [
              t('**第 1 拍**：双手同时拍（L + R）', '**Pulse 1**: Both hands (L + R)'),
              t('**第 2 拍**：休息（—）', '**Pulse 2**: Rest (—)'),
              t('**第 3 拍**：右手拍（R）', '**Pulse 3**: Right hand (R)'),
              t('**第 4 拍**：左手拍（L）', '**Pulse 4**: Left hand (L)'),
              t('**第 5 拍**：右手拍（R）', '**Pulse 5**: Right hand (R)'),
              t('**第 6 拍**：休息（—），循环回到第 1 拍', '**Pulse 6**: Rest (—), loop back'),
            ]},
          ],
        }),
        s('quiz', t('错误定位交互练习', 'Instant feedback quiz'), {
          'questions': [
            {
              'q': t('若直线斜率为 -2 且过 (0, 3)，方程是？', 'Line with slope −2 through (0, 3):'),
              'options': ['y = 2x + 3', 'y = -2x + 3', 'y = 3x - 2'],
              'correctIndex': 1,
              'hint': t('斜截式为 y = kx + b，k 是斜率，b 是 y 轴截距。', 'Slope-intercept form is y = mx + b.'),
              'explanation': t('斜率 k = -2，截距 b = 3，因此为 y = -2x + 3。', 'm = −2 and b = 3 give y = −2x + 3.'),
            },
          ],
        }),
        s('flashcards', t('专业术语闪卡（干净版式）', 'Focused vocab flashcard'), {
          'cards': [
            {'q': 'Idempotency', 'a': t('幂等性：同一操作重复执行多次，结果与执行一次相同（防止网络重发导致重复扣款或发信）。', 'Executing the same action multiple times yields the exact same result as executing it once.')},
          ],
        }),
        s('formula', t('正态分布概率密度公式', 'Gaussian PDF formula'), {
          'formula': r'f(x) = \frac{1}{\sigma\sqrt{2\pi}} e^{-\frac{(x-\mu)^2}{2\sigma^2}}',
          'steps': [
            {'text': t(r'参数 $\mu$ 决定峰值中心位置，$\sigma$ 决定曲线胖瘦（离散程度）。', r'$\mu$ shifts the center; $\sigma$ controls the spread.')},
          ],
        }),
        s('function', t('二次函数参数探索', 'Quadratic explorer'), {
          'formula': r'y = ax^2 + bx + c',
          'expression': 'a*x^2 + b*x + c',
          'domain': [-5, 5],
          'sliders': [
            {'id': 'a', 'label': 'a', 'min': -3, 'max': 3, 'step': 0.5, 'value': 1},
            {'id': 'b', 'label': 'b', 'min': -4, 'max': 4, 'step': 0.5, 'value': 0},
            {'id': 'c', 'label': 'c', 'min': -4, 'max': 4, 'step': 0.5, 'value': -1},
          ],
        }),
      ];

    case 'devops':
      return [
        s('code-tabs', t('多文件代码查看与语法高亮', 'Multi-file syntax viewer'), {
          'files': [
            {'path': 'lib/iui_runtime.dart', 'code': 'class IuiRuntime {\n  // Notify only bound listeners\n  void set(String id, Object? value) {\n    final changed = _vars[id] != value;\n    if (changed) notifyListeners();\n  }\n}', 'note': t('细粒度通知避免整条消息反复重绘。', 'Fine-grained notification avoids full message rebuilds.')},
            {'path': 'server/compiler.ts', 'code': 'export function resolveKind(raw: string): string {\n  const key = raw.trim().toLowerCase();\n  return KIND_ALIASES[key] ?? key;\n}', 'note': t('服务端与客户端共用规范化别名表。', 'Shared canonical alias resolution.')},
          ],
        }),
        s('file-tree', t('IUI 2.0 模块文件树', 'IUI 2.0 module tree'), {
          'nodes': [
            {
              'name': 'lib/features/iui/',
              'type': 'dir',
              'children': [
                {'name': 'iui_tokens.dart', 'status': 'A'},
                {'name': 'iui_protocol.dart', 'status': 'A'},
                {'name': 'iui_compiler.dart', 'status': 'A'},
                {'name': 'iui_runtime.dart', 'status': 'A'},
                {'name': 'iui_card.dart', 'status': 'M'},
                {'name': 'iui_chart.dart', 'status': 'M'},
              ],
            },
            {
              'name': 'upstream/server/iui/',
              'type': 'dir',
              'children': [
                {'name': 'compiler.ts', 'status': 'A'},
              ],
            },
          ],
        }),
        s('task-log', t('构建进度与可筛选日志', 'Build task & log tail'), {
          'mode': 'simulated',
          'steps': [
            {'label': t('语法与静态分析', 'Analyze'), 'state': 'done', 'duration': '3.1s'},
            {'label': t('回归测试套件', 'Test suite'), 'state': 'done', 'duration': '10.4s'},
            {'label': t('渲染四端图集', 'Render catalog'), 'state': 'running', 'duration': '—'},
          ],
          'logs': [
            {'level': 'info', 'text': 'Compiling 158 showcase examples...'},
            {'level': 'warn', 'text': 'External runtime.tar.zst not found locally'},
            {'level': 'info', 'text': '103/103 baseline tests passed'},
            {'level': 'error', 'text': 'Sample error filter line (demo only)'},
          ],
        }),
        s('error-card', t('编译错误定位与修复建议', 'Error locator card'), {
          'location': 'iui_flow.dart:42',
          'message': 'Unused local variable "blocks" after compiler migration.',
          'hint': t('改用 IuiCompiler.compile(spec).blocks 后移除旧的局部变量引用。', 'Remove the unused local reference after migrating to IuiCompiler.'),
          'actionPrompt': 'Fix unused variable warning in iui_flow.dart',
        }),
        s('device-status', t('本机与移动硬盘资源状态', 'Device & disk telemetry'), {
          'device': 'MacBook Pro · MozeDev',
          'mode': 'simulated',
          'meters': [
            {'label': t('MozeDev 磁盘', 'MozeDev SSD'), 'percent': 90, 'value': '286 / 320 GB'},
            {'label': t('内存占用', 'Memory'), 'percent': 58, 'value': '18.5 / 32 GB'},
            {'label': t('电池电量', 'Battery'), 'percent': 84, 'value': '84%'},
          ],
        }),
        s('handoff', t('手机与 Mac 文件交接队列', 'Phone ↔ Mac handoff'), {
          'from': 'Android',
          'to': 'Mac',
          'mode': 'preview',
          'files': [
            {'name': 'receipt-2026-12.pdf', 'size': '1.2 MB', 'state': 'done'},
            {'name': 'meeting-audio.m4a', 'size': '14.8 MB', 'state': 'queued'},
          ],
        }),
        s('permission-confirm', t('远程设备权限确认', 'Remote permission gate'), {
          'target': 'Android · Download/',
          'risk': 'high',
          'scopes': [
            t('读取选定的 3 个 PDF 文件', 'Read 3 selected PDF files'),
            t('在当前工作区创建摘要副本（不改动原件）', 'Write summary copy without modifying originals'),
          ],
        }),
        s('status', t('组件服务健康检查', 'Service health status'), {
          'items': [
            {'label': t('本地编译器', 'Local compiler'), 'state': 'ready', 'value': 'OK'},
            {'label': t('HTML 沙箱', 'HTML sandbox'), 'state': 'ready', 'value': 'Isolated'},
            {'label': t('外部网络直连', 'Direct network'), 'state': 'done', 'value': 'Blocked'},
          ],
        }),
        s('kv', t('发布包校验摘要', 'Build digest summary'), {
          'items': [
            {'label': 'Protocol', 'value': 'v2.0 (v1 compatible)'},
            {'label': 'Snapshot', 'value': 'iui-2.0-backup-20261222', 'copyable': true},
            {'label': 'Status', 'value': 'Local preview only'},
          ],
        }),
      ];

    case 'microtools':
      return [
        s('unit-converter', t('长度单位双向换算', 'Length converter'), {
          'category': 'length',
          'from': 'km',
          'to': 'mi',
          'value': 10,
          'max': 100,
        }),
        s('unit-converter', t('温度单位即时换算', 'Temperature converter'), {
          'category': 'temperature',
          'from': '°C',
          'to': '°F',
          'value': 22,
        }),
        s('unit-converter', t('存储容量换算', 'Data size converter'), {
          'category': 'data',
          'from': 'GB',
          'to': 'MB',
          'value': 34,
          'max': 128,
        }),
        s('date-calc', t('日期与工作日推算', 'Date & weekday calculator'), {
          'startDate': '2026-12-22',
          'days': 21,
        }),
        s('timezone', t('跨国会议多时区对照', 'Global timezone overlap'), {
          'utcHour': 13.0,
          'zones': [
            {'city': 'San Francisco', 'offset': -8},
            {'city': 'New York', 'offset': -5},
            {'city': 'London', 'offset': 0},
            {'city': 'Shanghai', 'offset': 8},
            {'city': 'Tokyo', 'offset': 9},
          ],
        }),
        s('dynamic-form', t('条件联动差旅申请表', 'Conditional travel form'), {
          'fields': [
            {'id': 'mode', 'label': t('出行方式', 'Transport'), 'type': 'select', 'options': [t('高铁', 'Rail'), t('航班', 'Flight')]},
            {'id': 'baggage', 'label': t('需要托运行李', 'Checked baggage'), 'type': 'switch', 'when': 'mode == "航班" || mode == "Flight"'},
            {'id': 'note', 'label': t('备注偏好', 'Seat / timing preference'), 'type': 'text'},
          ],
        }),
        s('wizard', t('多步骤备份向导', 'Multi-step backup wizard'), {
          'steps': [
            {'title': t('1. 选择范围', '1. Select scope'), 'body': t('勾选要备份的工作区与关键设置，自动跳过缓存目录。', 'Pick workspaces and settings; caches are excluded.')},
            {'title': t('2. 核对目标盘', '2. Check disk'), 'body': t('确认移动硬盘 MozeDev 剩余空间充足（建议 ≥ 5 GB）。', 'Verify MozeDev has sufficient free space.')},
            {'title': t('3. 预览并确认', '3. Review'), 'body': t('检查摘要后再手动触发写入。', 'Review summary before writing.')},
          ],
        }),
        s('timer', t('专注倒计时与番茄钟', 'Focus Pomodoro timer'), {
          'label': t('深度工作', 'Deep focus'),
          'seconds': 1500,
          'presets': [300, 900, 1500],
        }),
        s('calculator', t('房贷月供试算（本地估算）', 'Loan estimate calculator'), {
          'sliders': [
            {'id': 'amt', 'label': t('贷款本金', 'Principal'), 'min': 20, 'max': 200, 'step': 10, 'value': 80, 'unit': t('万', '0k')},
            {'id': 'rate', 'label': t('年利率', 'APR'), 'min': 2, 'max': 6, 'step': 0.25, 'value': 3.5, 'unit': '%'},
          ],
          'readouts': [
            {'label': t('30年月供估算', 'Est. 30y monthly'), 'expr': 'amt*10000*(rate/1200)/(1-(1+rate/1200)^(-360))', 'unit': ' CNY'},
          ],
        }),
        s('timer', t('手冲咖啡分段计时', 'Pour-over coffee timer'), {
          'label': t('闷蒸阶段', 'Bloom'),
          'seconds': 45,
          'presets': [45, 120, 180],
        }),
      ];

    case 'composite':
      return [
        s('answer', t('周末双城对比（并排组合）', 'Split comparison answer'), {
          'schemaVersion': 2,
          'blocks': [
            {'kind': 'text', 'text': t('桌面端自动并排展示，手机端自动纵向堆叠，减少无效滚动。', 'Side-by-side on Mac; stacked cleanly on phone.')},
            {
              'kind': 'split',
              'children': [
                {'kind': 'metric', 'label': t('高铁方案', 'Rail'), 'value': '3h 40m', 'delta': '¥298'},
                {'kind': 'metric', 'label': t('自驾方案', 'Drive'), 'value': '4h 15m', 'delta': '¥360'},
              ],
            },
            {'kind': 'range', 'id': 'people', 'label': t('同行人数', 'Travelers'), 'min': 1, 'max': 5, 'value': 2, 'divisions': 4, 'unit': t('人', 'ppl')},
            {'kind': 'result', 'label': t('高铁总价', 'Rail total'), 'expr': 'people*298', 'unit': ' CNY'},
            {'kind': 'result', 'label': t('自驾均摊', 'Drive per person'), 'expr': '360/people', 'unit': ' CNY'},
            {'kind': 'text', 'when': 'people-2', 'text': t('当前为 **{{people}} 人**出行：自驾比高铁共节省 **{{people*298-360}} 元**。', 'At **{{people}} travelers**, driving saves **{{people*298-360}} CNY** total.')},
          ],
        }),
        s('answer', t('动态循环清单（each 模板展开）', 'Loop-generated checklist'), {
          'schemaVersion': 2,
          'blocks': [
            {'kind': 'text', 'text': t('使用协议 v2 的 `each` 模板自动展开同类项，大幅降低 Token 消耗。', 'Rendered via protocol v2 `each` loop template.')},
            {'kind': 'each', 'items': [t('核对护照有效期', 'Check passport expiry'), t('下载离线翻译包', 'Download offline translation'), t('确认充电转换头', 'Pack power adapter')], 'template': {'kind': 'check', 'label': r'$num. $item'}},
          ],
        }),
        s('answer', t('推导与图形联动回答', 'Math + visual composite'), {
          'schemaVersion': 2,
          'blocks': [
            {'kind': 'text', 'text': t(r'改变半径 $r$ 观察圆面积如何随平方增长。', r'Drag radius $r$ to observe quadratic area growth.')},
            {'kind': 'range', 'id': 'r', 'label': t('半径 r', 'Radius r'), 'min': 1, 'max': 10, 'value': 4, 'divisions': 9, 'unit': ' cm'},
            {'kind': 'bar', 'label': t('面积 πr²', 'Area πr²'), 'expr': 'pi*r^2', 'max': 320, 'unit': ' cm²'},
            {'kind': 'callout', 'tone': 'info', 'label': t('规律提示', 'Key insight'), 'text': t('半径翻倍时，面积会变为原来的 **4 倍**。', 'Doubling the radius quadruples the area.')},
          ],
        }),
        s('answer', t('空状态展示', 'Empty state showcase'), {
          'blocks': [
            {'kind': 'text', 'text': t('当数据源暂无记录时，应保持克制提示而非报错或留白。', 'Empty states stay calm and clear.')},
            {'kind': 'table', 'columns': [t('日期', 'Date'), t('项目', 'Item')], 'rows': []},
          ],
        }),
        s('answer', t('错误恢复与降级展示', 'Local error recovery'), {
          'blocks': [
            {'kind': 'text', 'text': t('上方正常段落不受下方异常块影响，支持局部降级。', 'Valid prose survives even when one sibling block fails.')},
            {'kind': 'unknown-future-block', 'fallback': t('该高级组件暂未受当前版本支持，已平滑降级为说明文字。', 'Unsupported future widget gracefully degraded to text.')},
            {'kind': 'result', 'label': t('后续正常计算', 'Healthy calc'), 'expr': '42*2', 'unit': ''},
          ],
        }),
        s('answer', t('长数值与窄屏边界测试', 'Extreme values stress test'), {
          'blocks': [
            {'kind': 'kv', 'items': [
              {'label': t('超长标识', 'Long identifier'), 'value': 'moze-iui-v2-20261222-build-sha256-9a8f7e6d5c4b3a210'},
              {'label': t('极值数值', 'Large number'), 'value': '1,234,567,890.45 CNY'},
            ]},
            {'kind': 'text', 'text': t('验证窄屏下长单词与大数字不发生横向溢出或截断。', 'Verifies narrow viewports wrap cleanly without overflow.')},
          ],
        }),
        s('answer', t('只读与来源标识', 'Read-only & provenance'), {
          'provenance': 'simulated',
          'blocks': [
            {'kind': 'callout', 'tone': 'warn', 'label': t('模拟数据声明', 'Simulated preview'), 'text': t('下列数据仅用于展示界面结构，不代表实时账户余额或系统执行结果。', 'Displayed values are simulated UI previews only.')},
            {'kind': 'metric', 'label': t('示例指标', 'Sample KPI'), 'value': '98.4', 'unit': '%', 'delta': '+2.1%'},
          ],
        }),
        s('answer', t('数据分析完整回答流', 'Data analysis flow'), {
          'blocks': [
            {'kind': 'text', 'text': t('近四周响应延迟平稳下降，但第 3 周出现了短暂尖峰。', 'Latency trended down over 4 weeks with a brief spike in week 3.')},
            {'kind': 'waterfall', 'unit': 'ms', 'steps': [{'label': 'W1', 'value': 420, 'total': true}, {'label': t('缓存命中', 'Cache'), 'value': -90}, {'label': t('并发峰值', 'Spike'), 'value': 45}, {'label': t('增量解析', 'Streaming'), 'value': -115}, {'label': 'W4', 'total': true}]},
            {'kind': 'ask-followup', 'prompts': [{'label': t('查看第 3 周日志', 'Inspect W3 logs'), 'prompt': 'Inspect week 3 spike logs'}, {'label': t('对比手机端数据', 'Compare mobile'), 'prompt': 'Compare mobile vs desktop latency'}]},
          ],
        }),
        s('answer', t('开发排查闭环回答', 'Debug loop composite'), {
          'blocks': [
            {'kind': 'error-card', 'location': 'iui_chart.dart:819', 'message': 'Axis ticks produced awkward labels (5100, 2400, -300).', 'hint': t('切换为 niceTicks() 生成整洁刻度。', 'Use niceTicks() for human-readable intervals.')},
            {'kind': 'file-diff', 'path': 'iui_chart.dart', 'before': 'final minValue = math.min(0.0, rawMin);', 'after': 'final ticks = IuiFormat.niceTicks(rawMin, rawMax);'},
          ],
        }),
        s('answer', t('旅行规划综合回答', 'Trip planning composite'), {
          'blocks': [
            {'kind': 'text', 'text': t('上午先逛美术馆避开人流，午后沿江步行去书店。', 'Visit the museum first to avoid crowds, then stroll by the river.')},
            {'kind': 'weather-compare', 'cities': [{'city': t('出发地', 'Origin'), 'condition': t('多云', 'Cloudy'), 'lo': 14, 'hi': 21}, {'city': t('目的地', 'Dest'), 'condition': t('晴', 'Clear'), 'lo': 16, 'hi': 24}]},
            {'kind': 'map', 'markers': [{'label': t('北站', 'North Stn'), 'x': 1, 'y': 4}, {'label': t('美术馆', 'Museum'), 'x': 3, 'y': 2}, {'label': t('江边书店', 'Bookshop'), 'x': 6, 'y': 3}]},
          ],
        }),
      ];

    default:
      return [];
  }
}
