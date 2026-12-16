import 'package:material_ui/material_ui.dart';
import 'package:flutter_localizations/flutter_localizations.dart'
    hide GlobalMaterialLocalizations, GlobalCupertinoLocalizations;
import 'package:flutter_test/flutter_test.dart';
import 'package:openmausbot_flutter/main.dart';

void main() {
  testWidgets('Bot avatar editor renders canonical previews and fields',
      (tester) async {
    await tester.pumpWidget(MaterialApp(
        localizationsDelegates: const [
          GlobalMaterialLocalizations.delegate,
          GlobalWidgetsLocalizations.delegate,
        ],
        supportedLocales: const [
          Locale('en')
        ],
        home: BotAvatarEditorPage(bot: {
          'id': 'qa-avatar-fixture',
          'name': 'QA Avatar',
          'initials': 'QA',
          'color': 'blue',
          'mascotBody': 'hexagon',
          'mascotExpression': 'smile',
          'mascotFaceColor': 'white',
          'mascotBodyColor': null,
          'mascotMaterial': 'matte',
          'avatarUrl': null,
          'avatarCrop': 'mascot',
          'avatarZoom': 1.0,
          'avatarFocusX': .5,
          'avatarFocusY': .5,
        })));
    await tester.pumpAndSettle();
    expect(find.text('Avatar'), findsOneWidget);
    expect(find.text('Shape'), findsOneWidget);
    expect(find.byTooltip('Reset appearance'), findsOneWidget);
  });
}
