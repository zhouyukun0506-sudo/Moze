import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:openmausbot_flutter/bot_edit_page.dart';
import 'package:openmausbot_flutter/local_llm_page.dart';
import 'package:openmausbot_flutter/productivity_501.dart';
import 'package:openmausbot_flutter/widgets/moze_desktop_tools.dart';
import 'package:openmausbot_flutter/widgets/moze_privacy_curtain.dart';
import 'package:openmausbot_flutter/widgets/moze_theme.dart';
import 'package:openmausbot_flutter/widgets/phone_share_photos.dart';

const _front = MethodChannel('com.openmausbot.android/frontend');
const _board = MethodChannel('com.openmausbot.android/moze-board');

void _narrow(WidgetTester t) {
  t.view.physicalSize = const Size(320, 760);
  t.view.devicePixelRatio = 1;
  addTearDown(t.view.resetPhysicalSize);
  addTearDown(t.view.resetDevicePixelRatio);
}

Widget _app(Widget page,
        {bool dark = false, double scale = 1, bool reduced = false}) =>
    MaterialApp(
      theme: buildMozeTheme(dark ? Brightness.dark : Brightness.light,
          amoled: dark),
      builder: (context, child) => MediaQuery(
          data: MediaQuery.of(context).copyWith(
              textScaler: TextScaler.linear(scale), disableAnimations: reduced),
          child: child!),
      home: page,
    );

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  final messenger =
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
  tearDown(() {
    messenger.setMockMethodCallHandler(_front, null);
    messenger.setMockMethodCallHandler(_board, null);
  });

  testWidgets('33 exact token split, including a reported zero', (t) async {
    for (final item in [(23, 9, 23 / 32), (0, 0, 0.0), (7, 0, 1.0)]) {
      await t.pumpWidget(_app(
          Scaffold(body: MozeRunTokenBar(input: item.$1, output: item.$2))));
      final bar = t.widget<LinearProgressIndicator>(
          find.byKey(const ValueKey('run-token-ratio')));
      expect(bar.value, item.$3);
      expect(bar.color, isNot(bar.backgroundColor));
    }
  });

  test(
      '34 file hint requires an explicit GGUF token, never infers from model name',
      () {
    expect(mozeGgufQuantizationHint('Qwen-q35-4b-Q4_K_M.gguf'), 'Q4_K_M');
    expect(mozeGgufQuantizationHint('alfa-iq2_xxs.GGUF'), 'IQ2_XXS');
    expect(mozeGgufQuantizationHint('Qwen-q35-4b.gguf'), isNull);
    expect(mozeGgufQuantizationHint('Model-Q8_0.bin'), isNull);
  });

  testWidgets(
      '34 320dp at 200% shows real status; no implied capabilities while starting',
      (t) async {
    _narrow(t);
    const name = 'model-2026-q35-local-Q4_K_M.gguf';
    messenger.setMockMethodCallHandler(_front, (call) async {
      if (call.method == 'getActiveWorkspace') return {'mode': 'local'};
      if (call.method == 'localLlmStatus') {
        return {
          'supported': true,
          'state': 'starting',
          'activeModelName': name,
          'ctxSize': 8192,
          'models': [
            {'name': name, 'path': '/synthetic/model.gguf', 'deletable': true}
          ]
        };
      }
      throw MissingPluginException();
    });
    messenger.setMockMethodCallHandler(_board, (c) async {
      expect(c.method, 'localLlmConfig');
      return {
        'config': {'ctxSize': 8192}
      };
    });
    await t.pumpWidget(_app(const LocalLlmPage(), scale: 2, dark: true));
    await t.pump(const Duration(milliseconds: 300));
    await t.pump();
    expect(find.text('Loading…'), findsOneWidget);
    expect(find.text('File · Q4_K_M'), findsOneWidget);
    expect(find.byKey(const ValueKey('local-engine-progress')), findsOneWidget);
    expect(find.text('KV Q8'), findsNothing);
    expect(t.takeException(), isNull);
    // Startup keeps its progress indicator running. Advance frames explicitly
    // while moving the lazy list all the way through the tuning controls.
    await t.scrollUntilVisible(find.text('Humanize Now'), 350,
        scrollable: find.byType(Scrollable).first, maxScrolls: 45);
    await t.pump(const Duration(milliseconds: 150));
    expect(find.text('Humanize Now'), findsOneWidget);
    expect(t.takeException(), isNull);
    await t.pumpWidget(const SizedBox.shrink());
  });

  testWidgets(
      '35 editing a prompt survives visiting workspace tools and never writes on navigation',
      (t) async {
    _narrow(t);
    final writes = <String>[];
    messenger.setMockMethodCallHandler(_front, (call) async {
      if (call.method == 'getBotEditData') {
        return {
          'id': 'test',
          'name': 'Test',
          'soul': 'Initial',
          'description': 'Demo',
          'color': 'blue',
          'mascotBody': 'hexagon',
          'mascotExpression': 'idle',
        };
      }
      if (call.method == 'getBotModelCatalog') return {'instances': []};
      writes.add(call.method);
      return null;
    });
    await t.pumpWidget(_app(
        BotEditPage(
          botId: 'test',
          featuresBuilder: (_) =>
              Scaffold(appBar: AppBar(title: const Text('Shared settings'))),
          toolsBuilder: (_) => const Scaffold(body: Text('Shared approvals')),
        ),
        scale: 2));
    await t.pumpAndSettle();
    final soul = find.byKey(const ValueKey('bot-edit-soul'));
    final flags = find.byKey(const ValueKey('bot-edit-features'));
    Future<void> scrollTo(Finder target, double delta) async {
      await t.scrollUntilVisible(target, delta,
          scrollable: find.byType(Scrollable).first);
      await t.pumpAndSettle();
    }

    await scrollTo(soul, 200);
    await t.enterText(soul, 'Only this bot');
    await t.pump();
    await scrollTo(flags, 180);
    await t.tap(flags);
    await t.pumpAndSettle();
    expect(find.text('Shared settings'), findsOneWidget);
    await t.pageBack();
    await t.pumpAndSettle();
    await scrollTo(soul, -200);
    expect(t.widget<TextField>(soul).controller!.text, 'Only this bot');
    expect(writes, isEmpty);
    expect(t.takeException(), isNull);
    await t.pumpWidget(const SizedBox.shrink());
  });

  testWidgets(
      '36 fold and expand complete context without modifying the review or invoking restore',
      (t) async {
    final first = List.generate(24, (i) => 'line $i');
    final current = [...first]..[11] = 'changed';
    final all =
        mozeReviewDiff(first.join('\n'), current.join('\n'), fullContext: true);
    final copy = [...all];
    var restores = 0;
    await t.pumpWidget(_app(Scaffold(
        body: MozeReviewBody(
            lines: all, changed: true, onRevert: () => restores++))));
    expect(find.text('line 0'), findsNothing);
    expect(find.text('changed'), findsOneWidget);
    expect(find.text('line 11'), findsOneWidget);
    expect(find.text('+1'), findsOneWidget);
    expect(find.text('−1'), findsOneWidget);
    final anchor = find.byKey(const ValueKey('review-fold-0'));
    await t.tap(anchor);
    await t.pumpAndSettle();
    expect(find.text('line 0'), findsOneWidget);
    await t.tap(anchor);
    await t.pumpAndSettle();
    expect(find.text('line 0'), findsNothing);
    expect(restores, 0);
    expect(all, copy);
    await t.tap(find.byTooltip('Revert to the bound version'));
    expect(restores, 1);
  });

  testWidgets(
      '37 wizard progress uses the verified stage without revealing paths',
      (t) async {
    _narrow(t);
    await t.pumpWidget(_app(
        const Scaffold(
            body: AlertDialog(
                scrollable: true,
                content: MozeTransferSteps(
                    step: 2, label: 'Review verified contents'))),
        scale: 2,
        dark: true));
    expect(find.text('2 / 3  ·  Review verified contents'), findsOneWidget);
    expect(t.takeException(), isNull);
  });

  testWidgets(
      '38 literal unicode highlights retain original content and independent filters',
      (t) async {
    _narrow(t);
    String origin = 'all';
    const original = '🍑 [a+] 你好 [A+]';
    await t.pumpWidget(_app(
        Scaffold(
            body: Column(children: [
          const MozeHitText(original, query: '[a+]', lines: 4),
          MozeSearchScopeBar(
              labels: const {'all': 'All', 'phone': 'Phone'},
              selected: origin,
              onSelected: (next) => origin = next),
        ])),
        dark: true,
        scale: 2));
    final label = t.widget<Text>(find.text(original));
    final spans = (label.textSpan! as TextSpan).children!.cast<TextSpan>();
    expect(
        spans
            .where((s) => s.style?.backgroundColor != null)
            .map((s) => s.text)
            .toList(),
        ['[a+]', '[A+]']);
    expect(label.semanticsLabel, original);
    await t.ensureVisible(find.byKey(const ValueKey('scope-phone')));
    await t.tap(find.byKey(const ValueKey('scope-phone')));
    await t.pumpAndSettle();
    expect(origin, 'phone');
    expect(t.takeException(), isNull);
  });

  testWidgets(
      '39 privacy is opaque at first frame and throughout motion, reduced motion exposes no filter',
      (t) async {
    _narrow(t);
    int resumes = 0;
    for (final reduced in [false, true]) {
      await t.pumpWidget(_app(
          Scaffold(
              body: MozePrivacyCurtain(
                  key: ValueKey(reduced), onResume: () => resumes++)),
          scale: 2,
          dark: reduced,
          reduced: reduced));
      final shield = find.byKey(const ValueKey('remote-privacy-opaque'));
      final action = find.byKey(const ValueKey('remote-privacy-resume'));
      expect(t.widget<ColoredBox>(shield).color.a, 1);
      expect(t.getSize(shield), const Size(320, 760));
      expect(find.byType(BackdropFilter), findsNothing);
      if (reduced) {
        expect(find.byType(ImageFiltered), findsNothing);
      } else {
        expect(find.byType(ImageFiltered), findsOneWidget);
      }
      await t.pump(const Duration(milliseconds: 75));
      expect(t.widget<ColoredBox>(shield).color.a, 1);
      await t.pumpAndSettle();
      expect((t.getCenter(action).dx - 160).abs(), lessThan(1));
      await t.tap(action);
      await t.pumpAndSettle();
      expect(t.takeException(), isNull);
    }
    expect(resumes, 2);
  });

  testWidgets(
      '39 consented photo count resets between peers; revoke targets the current peer',
      (t) async {
    _narrow(t);
    final calls = <String>[];
    messenger.setMockMethodCallHandler(_front, (call) async {
      calls.add('${call.method}:${(call.arguments as Map)['id']}');
      return call.method == 'chooseRelayPhotos' ? 2 : true;
    });
    Widget form(String peer) =>
        _app(Scaffold(body: PhoneSharePhotoButton(macId: peer)), scale: 2);
    await t.pumpWidget(form('a'));
    await t.tap(find.text('Choose photos for Mac'));
    await t.pumpAndSettle();
    expect(find.text('2 selected · 5 min'), findsOneWidget);
    await t.pumpWidget(form('b'));
    await t.pumpAndSettle();
    expect(find.text('2 selected · 5 min'), findsNothing);
    await t.tap(find.byTooltip('Withdraw photo selection'));
    await t.pumpAndSettle();
    expect(calls, ['chooseRelayPhotos:a', 'clearRelayPhotos:b']);
    expect(t.takeException(), isNull);
  });

  test(
      '40 every referenced AppIcon SVG resolves, including remote fallback assets',
      () {
    final source = File('lib/app_icon.dart').readAsStringSync();
    final mapping = source.split(' _assets = {').last.split('};').first;
    final names = RegExp(r"""Icons\.[a-z0-9_]+:\s*['"]([a-zA-Z0-9_-]+)['"]""")
        .allMatches(mapping)
        .map((m) => m.group(1)!)
        .toSet();
    expect(names, isNotEmpty,
        reason:
            'Detect a changed registry schema instead of silently passing.');
    final literals = RegExp(r"""AppIcon\.named\(\s*['"]([a-zA-Z0-9_-]+)['"]""");
    for (final file in Directory('lib')
        .listSync(recursive: true, followLinks: false)
        .whereType<File>()) {
      if (!file.path.endsWith('.dart')) continue;
      names.addAll(
          literals.allMatches(file.readAsStringSync()).map((m) => m.group(1)!));
    }
    for (final name in names) {
      final svg = File('assets/icons/$name.svg');
      expect(svg.existsSync(), isTrue, reason: 'Missing $name.svg');
      expect(svg.readAsStringSync(), contains('<svg'));
    }
  });
}
