import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:openmausbot_flutter/vps_sites_page.dart';

const _channel = MethodChannel('com.openmausbot.android/moze-board');

void main() {
  testWidgets('VpsSitesPage renders host telemetry, static/dynamic sites, and actions',
      (tester) async {
    final messenger = tester.binding.defaultBinaryMessenger;
    final calls = <String>[];
    messenger.setMockMethodCallHandler(_channel, (call) async {
      calls.add(call.method);
      switch (call.method) {
        case 'vpsConfig':
          return {
            'config': {
              'configured': true,
              'endpoint': 'https://vps.example.invalid',
              'label': 'Example VPS',
              'hasToken': true,
            },
          };
        case 'vpsOverview':
          return {
            'domain': 'vps.example.invalid',
            'host': {
              'memTotalMb': 968,
              'memUsedMb': 540,
              'memAvailableMb': 428,
              'swapTotalMb': 1024,
              'swapUsedMb': 140,
              'diskTotalGb': 14.5,
              'diskAvailGb': 6.4,
              'loadAvg': [0.12, 0.10, 0.08],
            },
            'limits': {
              'maxRunningDynamic': 2,
              'runningDynamicCount': 1,
              'dynamicMemoryMaxMb': 128,
            },
            'sites': [
              {
                'slug': 'landing',
                'type': 'static',
                'title': 'Landing Page',
                'url': 'https://vps.example.invalid/s/landing/',
                'status': 'active',
                'diskKb': 42,
              },
              {
                'slug': 'api-demo',
                'type': 'dynamic',
                'title': 'API Demo',
                'runtime': 'node',
                'url': 'https://vps.example.invalid/app/api-demo/',
                'status': 'running',
                'rssMb': 24.5,
                'diskKb': 128,
              },
            ],
          };
        case 'vpsSiteAction':
          return {
            'site': {'slug': 'api-demo', 'status': 'stopped'}
          };
        case 'vpsSiteLogs':
          return {'slug': 'api-demo', 'logs': 'Server listening on 127.0.0.1:21001'};
      }
      return null;
    });
    addTearDown(() => messenger.setMockMethodCallHandler(_channel, null));

    await tester.pumpWidget(const MaterialApp(
      locale: Locale('zh'),
      localizationsDelegates: GlobalMaterialLocalizations.delegates,
      supportedLocales: [Locale('en'), Locale('zh')],
      home: VpsSitesPage(),
    ));
    await tester.pumpAndSettle();

    expect(find.text('VPS 网站托管'), findsOneWidget);
    expect(find.text('Example VPS'), findsOneWidget);
    expect(find.text('动态运行 1/2'), findsOneWidget);
    expect(find.text('Landing Page'), findsOneWidget);
    expect(find.text('API Demo'), findsOneWidget);
    expect(find.text('24.5MB RAM'), findsOneWidget);

    final link = find.text('https://vps.example.invalid/s/landing/');
    await tester.ensureVisible(link);
    await tester.tap(link);
    await tester.pump();
    expect(calls, contains('openLink'));

    final logsChip = find.widgetWithText(ActionChip, '日志');
    await tester.ensureVisible(logsChip);
    await tester.pumpAndSettle();
    await tester.tap(logsChip);
    await tester.pumpAndSettle();
    expect(find.textContaining('21001'), findsOneWidget);
    expect(calls, contains('vpsSiteLogs'));
  });

  testWidgets('VpsSitesPage(embedded: true) renders without a nested AppBar',
      (tester) async {
    final messenger = tester.binding.defaultBinaryMessenger;
    messenger.setMockMethodCallHandler(_channel, (call) async {
      return switch (call.method) {
        'vpsConfig' => {
            'config': {'configured': false, 'hasToken': false}
          },
        _ => null,
      };
    });
    addTearDown(() => messenger.setMockMethodCallHandler(_channel, null));

    await tester.pumpWidget(const MaterialApp(
      locale: Locale('zh'),
      localizationsDelegates: GlobalMaterialLocalizations.delegates,
      supportedLocales: [Locale('en'), Locale('zh')],
      home: Scaffold(body: VpsSitesPage(embedded: true)),
    ));
    await tester.pumpAndSettle();
    expect(find.byType(AppBar), findsNothing);
    expect(find.text('VPS 网站托管'), findsOneWidget);
    expect(find.text('配置连接'), findsOneWidget);
  });

  testWidgets('unconfigured VPS dialog starts empty with a neutral example',
      (tester) async {
    final messenger = tester.binding.defaultBinaryMessenger;
    messenger.setMockMethodCallHandler(_channel, (call) async {
      if (call.method == 'vpsConfig') {
        return {
          'config': {'configured': false, 'hasToken': false}
        };
      }
      return null;
    });
    addTearDown(() => messenger.setMockMethodCallHandler(_channel, null));

    await tester.pumpWidget(const MaterialApp(
      locale: Locale('zh'),
      localizationsDelegates: GlobalMaterialLocalizations.delegates,
      supportedLocales: [Locale('en'), Locale('zh')],
      home: VpsSitesPage(),
    ));
    await tester.pumpAndSettle();
    await tester.tap(find.text('配置连接'));
    await tester.pumpAndSettle();

    final fields = tester.widgetList<TextField>(find.byType(TextField)).toList();
    expect(fields, hasLength(3));
    expect(fields[0].controller?.text, isEmpty);
    expect(fields[1].controller?.text, isEmpty);
    expect(fields[0].decoration?.hintText, 'https://vps.example.invalid');
    expect(find.textContaining('sslip'), findsNothing);
  });
}
