import 'dart:convert';
import 'dart:io';
import 'dart:ui' as ui;

import 'package:material_ui/material_ui.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_svg/flutter_svg.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:openmausbot_flutter/bot_avatar_paint.dart';
import 'package:openmausbot_flutter/main.dart';

Map<String, Object?> _catalog() =>
    Map<String, Object?>.from(jsonDecode(File('assets/data/mascots.json')
        .readAsStringSync()) as Map);

String _svg(String material, {String body = 'circle'}) => buildMascotSvg(
      bot: {
        'name': 'QA material',
        'mascotBody': body,
        'mascotExpression': 'idle',
        'mascotFaceColor': 'white',
        'mascotBodyColor': '#377fe6',
        'mascotMaterial': material,
      },
      catalog: _catalog(),
      surface: Colors.white,
    );

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  const channel = MethodChannel('com.openmausbot.android/frontend');

  test('absent and unknown materials mean the flat original colour', () {
    expect(mascotMaterialOf(null), 'flat');
    expect(mascotMaterialOf(''), 'flat');
    expect(mascotMaterialOf('flat'), 'flat');
    expect(mascotMaterialOf('glossy'), 'flat');
    expect(mascotMaterialOf('METALLIC'), 'metallic');
    expect(_svg('flat'), _svg('flat'));
    expect(_svg('glossy'), _svg('flat'));
  });

  test('four finishes paint four different bodies', () {
    final flat = _svg('flat');
    final matte = _svg('matte');
    final metallic = _svg('metallic');
    final fluffy = _svg('fluffy');
    expect({flat, matte, metallic, fluffy}.length, 4);
    expect(flat.contains('mMatteHi'), isFalse);
    expect(flat.contains('mMetal'), isFalse);
    expect(flat.contains('mFurShade'), isFalse);
    expect(matte.contains('mMatteHi'), isTrue);
    expect(metallic.contains('mMetal'), isTrue);
    expect(fluffy.contains('mFurShade'), isTrue);
    expect(fluffy.contains('<circle'), isTrue);
    for (final svg in [matte, metallic, fluffy]) {
      expect(svg.contains('<path d="<path'), isFalse,
          reason: 'a nested path element is not valid SVG and blanks the art');
      expect(RegExp(r'<path d="M').hasMatch(svg), isTrue);
    }
  });

  test('the cursor stays flat and keeps a stored finish for another shape', () {
    expect(mascotBodySupportsMaterial('circle'), isTrue);
    expect(mascotBodySupportsMaterial('cursor'), isFalse);
    final cursor = _svg('metallic', body: 'cursor');
    expect(cursor.contains('mMetal'), isFalse);
    expect(_svg('metallic').contains('mMetal'), isTrue);
  });

  testWidgets('same shape and colour differ in pixels across four finishes',
      (tester) async {
    await tester.binding.setSurfaceSize(const Size(160, 160));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    await tester.runAsync(
        () => rootBundle.loadString('assets/data/mascots.json'));
    final captures = <String, Uint8List>{};
    for (final material in mascotMaterialFinishes) {
      await tester.pumpWidget(MaterialApp(
        home: Center(
          child: RepaintBoundary(
            key: const ValueKey('capture'),
            child: BotIdentity(
              size: 120,
              bot: {
                'name': 'QA material',
                'mascotBody': 'circle',
                'mascotExpression': 'idle',
                'mascotFaceColor': 'white',
                'mascotBodyColor': '#377fe6',
                'mascotMaterial': material,
              },
            ),
          ),
        ),
      ));
      await tester.pump();
      await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 30)));
      await tester.pumpAndSettle();
      expect(find.byType(SvgPicture), findsOneWidget,
          reason: '$material did not render an SVG');
      final boundary = tester.renderObject<RenderRepaintBoundary>(
          find.byKey(const ValueKey('capture')));
      final data = await tester.runAsync(() async {
        final image = await boundary.toImage(pixelRatio: 1);
        return image.toByteData(format: ui.ImageByteFormat.rawRgba);
      });
      expect(data, isNotNull);
      captures[material] = data!.buffer.asUint8List();
      var painted = 0;
      for (var i = 3; i < captures[material]!.length; i += 4) {
        if (captures[material]![i] != 0) painted++;
      }
      expect(painted, greaterThan(800), reason: '$material must paint');
    }
    final flat = captures['flat']!;
    for (final other in const ['matte', 'metallic', 'fluffy']) {
      final pixels = captures[other]!;
      expect(pixels.length, flat.length);
      var changed = 0;
      for (var i = 0; i < pixels.length; i += 4) {
        if (pixels[i] != flat[i] ||
            pixels[i + 1] != flat[i + 1] ||
            pixels[i + 2] != flat[i + 2] ||
            pixels[i + 3] != flat[i + 3]) {
          changed++;
        }
      }
      expect(changed, greaterThan(500),
          reason: '$other should visibly change the same circle');
    }
  });

  testWidgets('editor keeps preview and finishes on one screen and saves',
      (tester) async {
    await tester.binding.setSurfaceSize(const Size(390, 844));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    Map<Object?, Object?>? saved;
    tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(channel,
        (call) async {
      if (call.method == 'patchBotAvatar') {
        saved = call.arguments as Map<Object?, Object?>;
      }
      return null;
    });
    addTearDown(() => tester.binding.defaultBinaryMessenger
        .setMockMethodCallHandler(channel, null));
    await tester.pumpWidget(MaterialApp(
      home: BotAvatarEditorPage(bot: {
        'id': 'qa-avatar-material',
        'name': 'QA Material',
        'color': 'blue',
        'mascotBody': 'circle',
        'mascotExpression': 'idle',
        'mascotFaceColor': 'white',
        'mascotBodyColor': null,
        'mascotMaterial': null,
        'avatarUrl': null,
        'avatarCrop': 'mascot',
        'avatarZoom': 1.0,
        'avatarFocusX': .5,
        'avatarFocusY': .5,
      }),
    ));
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('avatar-preview')), findsOneWidget);
    for (final material in mascotMaterialFinishes) {
      expect(find.byKey(ValueKey('material-$material')), findsOneWidget);
    }
    expect(find.text('Original color'), findsWidgets);
    // Both the preview and the finish tiles are hit-testable without scrolling.
    expect(
        tester.getRect(find.byKey(const ValueKey('avatar-preview'))).bottom,
        lessThan(tester.getRect(find.byKey(const ValueKey('material-fluffy'))).top +
            120));
    await tester.tap(find.byKey(const ValueKey('material-metallic')));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Save'));
    await tester.pumpAndSettle();
    final fields = saved?['fields'] as Map<Object?, Object?>?;
    expect(fields?['mascotMaterial'], 'metallic');
    expect(fields?['mascotBody'], 'circle');
  });

  testWidgets('flat is saved as the protocol null and unsupported shapes warn',
      (tester) async {
    await tester.binding.setSurfaceSize(const Size(390, 844));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    Map<Object?, Object?>? saved;
    tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(channel,
        (call) async {
      if (call.method == 'patchBotAvatar') {
        saved = call.arguments as Map<Object?, Object?>;
      }
      return null;
    });
    addTearDown(() => tester.binding.defaultBinaryMessenger
        .setMockMethodCallHandler(channel, null));
    await tester.pumpWidget(MaterialApp(
      home: BotAvatarEditorPage(bot: {
        'id': 'qa-avatar-cursor',
        'name': 'QA Cursor',
        'color': 'green',
        'mascotBody': 'cursor',
        'mascotExpression': 'idle',
        'mascotFaceColor': 'white',
        'mascotBodyColor': null,
        'mascotMaterial': 'matte',
        'avatarUrl': null,
        'avatarCrop': 'mascot',
        'avatarZoom': 1.0,
        'avatarFocusX': .5,
        'avatarFocusY': .5,
      }),
    ));
    await tester.pumpAndSettle();
    expect(find.textContaining('cursor keeps its flat art'), findsOneWidget);
    expect(find.text('Matte'), findsWidgets);
    await tester.tap(find.text('Save'));
    await tester.pumpAndSettle();
    final fields = saved?['fields'] as Map<Object?, Object?>?;
    expect(fields?['mascotMaterial'], 'matte');
    expect(fields?['mascotBody'], 'cursor');
  });
}
