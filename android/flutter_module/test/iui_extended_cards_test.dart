import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:openmausbot_flutter/features/iui/iui_card.dart';

Widget _wrap(Widget child) => MaterialApp(
      locale: const Locale('zh'),
      supportedLocales: const [Locale('en'), Locale('zh')],
      localizationsDelegates: GlobalMaterialLocalizations.delegates,
      home: Scaffold(body: SingleChildScrollView(child: child)),
    );

void main() {
  testWidgets(
      'FlutterIuiCard renders status, kv, progress, metric, usage, checklist, link, flashcards & card-style quiz without unsupported warnings',
      (tester) async {
    final cards = <Map<String, Object?>>[
      {
        'kind': 'status',
        'title': '当前状态',
        'items': [
          {'label': '对话', 'state': 'ok', 'value': '正常'},
          {'label': '本地服务', 'state': 'error', 'value': '已停止', 'detail': '点击启动'},
        ],
      },
      {
        'kind': 'kv',
        'title': '连接信息',
        'items': [
          {'label': '端点', 'value': 'https://sites.example.test', 'copyable': true},
        ],
        'note': '仅限本机访问',
      },
      {
        'kind': 'progress',
        'title': '部署进度',
        'percent': 75,
        'summary': '构建完成',
        'steps': [
          {'label': '上传静态文件', 'state': 'done'},
          {'label': '健康检查', 'state': 'running'},
        ],
      },
      {
        'kind': 'metric',
        'title': '生成速度',
        'value': '18.4',
        'unit': 'tok/s',
        'delta': '+25%',
        'trend': 'up',
        'detail': 'Flash-Attn + KV Q8',
      },
      {
        'kind': 'usage',
        'title': '配额状态',
        'service': 'VPS 节点',
        'badge': '在线',
        'meters': [
          {'label': '内存', 'percent': 42, 'usedText': '420MB / 1024MB'},
        ],
      },
      {
        'kind': 'checklist',
        'title': '待办事项',
        'items': [
          {'id': '1', 'text': '核对站点域名', 'done': true},
        ],
      },
      {
        'kind': 'link',
        'title': '线上预览',
        'url': 'https://sites.example.test/s/demo/',
        'label': '打开预览页',
      },
      {
        'kind': 'quiz',
        'title': '积分自查法',
        'cards': [
          {'q': '如何验算不定积分？', 'a': '求导回去验证是否等于被积函数。'},
        ],
      },
    ];

    await tester.pumpWidget(_wrap(Column(
      children: [
        for (var i = 0; i < cards.length; i++)
          FlutterIuiCard(
            messageId: 'iui-ext-$i',
            rev: 0,
            inlineHtmlPreview: false,
            onPress: (_, __) async {},
            onPrompt: (_) {},
            root: cards[i],
          ),
      ],
    )));
    await tester.pumpAndSettle();

    expect(find.textContaining('暂不支持的卡片类型'), findsNothing);
    expect(find.text('当前状态'), findsOneWidget);
    expect(find.text('正常'), findsOneWidget);
    expect(find.text('仅限本机访问'), findsOneWidget);
    expect(find.text('75%'), findsOneWidget);
    expect(find.text('18.4'), findsOneWidget);
    expect(find.text('420MB / 1024MB'), findsOneWidget);
    expect(find.text('核对站点域名'), findsOneWidget);
    expect(find.text('打开预览页'), findsOneWidget);
    expect(find.text('如何验算不定积分？'), findsOneWidget);

    await tester.ensureVisible(find.text('查看答案'));
    await tester.tap(find.text('查看答案'));
    await tester.pumpAndSettle();
    expect(find.textContaining('求导回去'), findsOneWidget);
  });
}
