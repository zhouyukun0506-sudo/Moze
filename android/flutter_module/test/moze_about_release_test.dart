import 'dart:io';
import 'dart:ui' as ui;

import 'package:cupertino_ui/cupertino_ui.dart' as cupertino;
import 'package:flutter/foundation.dart'
    show debugDefaultTargetPlatformOverride;
import 'package:flutter/rendering.dart' show RenderRepaintBoundary;
import 'package:flutter/services.dart';
import 'package:flutter_localizations/flutter_localizations.dart'
    hide GlobalMaterialLocalizations, GlobalCupertinoLocalizations;
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:openmausbot_flutter/core/moze_bridge.dart';
import 'package:openmausbot_flutter/main.dart' show HelpAboutPage;
import 'package:openmausbot_flutter/widgets/moze_theme.dart';

const _boundary = ValueKey('about-frame');
const _channel = SystemChannels.platform;

Future<void> _capture(WidgetTester tester, String filename) async {
  final directory = Platform.environment['MOZE_ABOUT_CAPTURE'];
  if (directory == null) return;
  final view =
      tester.renderObject<RenderRepaintBoundary>(find.byKey(_boundary));
  await tester.runAsync(() async {
    final image = await view.toImage(pixelRatio: 1.5);
    try {
      final data = await image.toByteData(format: ui.ImageByteFormat.png);
      await File('$directory/$filename.png')
          .writeAsBytes(data!.buffer.asUint8List());
    } finally {
      image.dispose();
    }
  });
}

Future<void> _tap(WidgetTester tester, String title) async {
  final finder = find.text(title);
  await Scrollable.ensureVisible(tester.element(finder), alignment: .35);
  await tester.pumpAndSettle();
  await tester.tap(finder);
  await tester.pumpAndSettle();
  expect(tester.takeException(), isNull);
}

void main() {
  for (final (name, size, scale, mac, zh, black) in [
    ('android', const Size(390, 844), 1.0, false, true, false),
    ('compact', const Size(320, 680), 2.0, false, true, true),
    ('compact-en', const Size(320, 680), 2.0, false, false, false),
    ('desktop', const Size(980, 780), 1.0, true, true, false),
    ('desktop-en', const Size(860, 680), 1.0, true, false, true),
  ]) {
    testWidgets('About $name: upstream, offline notices and safe diagnostics',
        (t) async {
      final messenger = t.binding.defaultBinaryMessenger;
      final links = <String>[];
      final clipboard = <String>[];
      addTearDown(() {
        messenger.setMockMethodCallHandler(mozeFrontendChannel, null);
        messenger.setMockMethodCallHandler(_channel, null);
        t.view.reset();
        t.platformDispatcher.clearTextScaleFactorTestValue();
        debugDefaultTargetPlatformOverride = null;
      });
      final os = mac ? 'macOS' : 'Android';
      debugDefaultTargetPlatformOverride =
          mac ? TargetPlatform.macOS : TargetPlatform.android;
      t.view.devicePixelRatio = 1;
      t.view.physicalSize = size;
      t.platformDispatcher.textScaleFactorTestValue = scale;
      messenger.setMockMethodCallHandler(mozeFrontendChannel, (call) async {
        if (call.method == 'openExternalUrl') {
          links.add((call.arguments as Map)['url'] as String);
          return null;
        }
        if (call.method == 'getDiagnosticsPreview') {
          return <String, Object?>{
            'appVersion': '0.5.4',
            'buildNumber': 504,
            'platform': mac ? 'macos' : 'android',
            'osVersion': mac ? '27.0' : '16',
            'sdk': mac ? null : '36',
            'clientType': 'daily',
            'sourceCommit': '48977be',
            'serviceStatus': 'connected',
            'serverVersion': '0.1.184',
            'recentErrorCategory': 'network',
          };
        }
        if (call.method != 'getAboutInfo') return null;
        return <String, Object?>{
          'appVersion': '0.5.4',
          'versionCode': 504,
          'android': '16',
          'sdk': mac ? 'macOS 27.0' : 36,
          'serverVersion': '0.1.184',
          'harnessPhase': 'READY',
          'harnessPort': 3000,
          'manufacturer': 'EvilCorp',
          'model': 'private-device-name',
          'address': 'http://127.0.0.1:3000',
          'workspace': '/Users/alice/private-workspace',
          'secret': 'sk-synthetic-SECRET-1234567890',
          'message': 'synthetic private message body',
          'sourceUrl': 'https://example.invalid',
          if (!mac) 'fork': {'upstreamBase': 'desktop app'},
        };
      });
      messenger.setMockMethodCallHandler(_channel, (call) async {
        if (call.method == 'Clipboard.setData') {
          clipboard.add((call.arguments as Map)['text'] as String);
        }
        return null;
      });
      await t.runAsync(() async {
        for (final family in ['GoogleSans', 'NotoSansSC', 'MaterialIcons']) {
          final path = family == 'MaterialIcons'
              ? 'fonts/MaterialIcons-Regular.otf'
              : 'assets/fonts/$family-Variable.ttf';
          await (FontLoader(family)..addFont(rootBundle.load(path))).load();
        }
      });
      await t.pumpWidget(RepaintBoundary(
        key: _boundary,
        child: MaterialApp(
          debugShowCheckedModeBanner: false,
          locale: zh ? const Locale('zh', 'CN') : const Locale('en'),
          supportedLocales: const [Locale('zh', 'CN'), Locale('en')],
          localizationsDelegates: const [
            GlobalMaterialLocalizations.delegate,
            GlobalWidgetsLocalizations.delegate,
            cupertino.GlobalCupertinoLocalizations.delegate,
          ],
          theme: buildMozeTheme(black ? Brightness.dark : Brightness.light,
              amoled: black),
          home: const HelpAboutPage(),
        ),
      ));
      await t.pumpAndSettle();
      expect(t.takeException(), isNull);
      expect(find.textContaining('0.5.4 (504)'), findsWidgets);
      expect(find.textContaining(zh ? '源码尚未公开' : 'has not been published'),
          findsOneWidget);
      expect(find.textContaining('v0.9.6-pre.4'), findsOneWidget);
      expect(find.textContaining('private-'), findsNothing);
      expect(links, isEmpty);
      expect(clipboard, isEmpty);
      await _capture(t, '$name-about');
      await _tap(t, zh ? 'OpenMausBot 上游源码' : 'OpenMausBot source');
      await _tap(t, zh ? 'FlClash 上游源码' : 'FlClash source');
      await _tap(t, zh ? 'OpenMausBot 官网' : 'OpenMausBot website');
      expect(links, [
        'https://github.com/milind-soni/OpenMausBot/tree/f750ddc7ab2a3938c017389197335c23b8d82b6c',
        'https://github.com/concord-net/FlClash/tree/8cd5c451af22fc4293e435b0b262262211f93486',
        'https://www.openmausbot.com',
      ]);
      await _tap(t, zh ? '许可与声明' : 'Licenses and notices');
      await _capture(t, '$name-notices');
      for (final (doc, token) in [
        ('OpenMausBot · Apache 2.0', 'Version 2.0, January 2004'),
        ('OpenMausBot · NOTICE', 'Copyright 2026 Milind Soni'),
        (
          zh ? 'OpenMausBot · 许可范围' : 'OpenMausBot · License scope',
          'carve-out'
        ),
        ('FlClash · GPLv3', 'GNU GENERAL PUBLIC LICENSE'),
        (zh ? 'FlClash · Moze 改动记录' : 'FlClash · Changes in Moze', '8cd5c451'),
        ('Google Sans · OFL', 'OPEN FONT LICENSE'),
        ('Noto Sans SC · OFL', 'OPEN FONT LICENSE'),
      ]) {
        await _tap(t, doc);
        expect(t.widget<SelectableText>(find.byType(SelectableText)).data,
            contains(token));
        await t.binding.handlePopRoute();
        await t.pumpAndSettle();
      }
      await t.binding.handlePopRoute();
      await t.pumpAndSettle();
      // The redacted preview is visible locally by default without writing the clipboard.
      expect(clipboard, isEmpty);
      await t.scrollUntilVisible(
        find.text(zh ? '脱敏诊断预览' : 'Redacted diagnostics preview'),
        200,
        scrollable: find.byType(Scrollable).first,
      );
      await t.pumpAndSettle();
      expect(find.byKey(const ValueKey('diagnostics-preview-card')), findsOneWidget);
      final previewFinder = find.byKey(const ValueKey('diagnostics-preview'));
      final previewText = t.widget<SelectableText>(previewFinder).data!;
      expect(previewText, contains('Moze 0.5.4 (504)'));
      expect(previewText, contains(zh ? '客户端类型：日用版' : 'Client type: Daily'));
      expect(previewText, contains('48977be'));
      expect(previewText, contains('0.1.184'));
      expect(previewText, contains(zh ? '网络' : 'Network'));
      for (final secret in [
        'private-workspace',
        'private-device-name',
        'EvilCorp',
        'sk-synthetic-SECRET',
        'synthetic private message',
        '/Users/alice',
      ]) {
        expect(previewText, isNot(contains(secret)));
      }
      await _tap(t, zh ? '复制版本摘要' : 'Copy version summary');
      expect(clipboard, hasLength(1));
      final summaryLines = clipboard.single.split('\n');
      expect(summaryLines.first, 'Moze 0.5.4 (504) · $os');
      expect(summaryLines, contains('channel: unknown'));
      await _tap(t, zh ? '复制脱敏诊断' : 'Copy redacted diagnostics');
      expect(clipboard, hasLength(2));
      expect(clipboard.last, contains('Moze 0.5.4 (504)'));
      expect(clipboard.last, contains('48977be'));
      expect(clipboard.last, contains(zh ? '已连接' : 'Connected'));
      for (final secret in [
        'private-workspace',
        'private-device-name',
        'EvilCorp',
        'sk-synthetic-SECRET',
        'synthetic private message',
        '/Users/alice',
      ]) {
        expect(clipboard.last, isNot(contains(secret)));
      }
      if (!mac) {
        await _tap(t, zh ? '回滚' : 'Rollback');
        expect(clipboard.last, startsWith('scripts/moze-rollback.sh'));
      }
    });
  }
}
