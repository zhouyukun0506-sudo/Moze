import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:openmausbot_flutter/widgets/moze_chat_composer.dart';

import 'chat_draft_race_test.dart' show Harness, oldFile;

void main() {
  testWidgets('anchored options stay clear of the entire multiline draft',
      (tester) async {
    final h = Harness();
    await h.mount(tester);
    await h.type(tester, 'line 1\nline 2\nline 3\nline 4');
    await h.flush(tester);
    final top = tester.getTopLeft(find.byType(MozeComposerField)).dy;
    await tester.tap(find.byTooltip('Attachments and options'));
    await h.flush(tester);
    expect(tester.getBottomLeft(find.text('Goal mode')).dy, lessThan(top));
    await tester.tapAt(const Offset(490, 40));
    await h.flush(tester);
    expect(find.text('line 1\nline 2\nline 3\nline 4'), findsOneWidget);
  });

  testWidgets(
      'preview of an unlisted file fails closed; removal persists and leaves the draft intact',
      (tester) async {
    final h = Harness();
    h.files['local/a'] = [oldFile];
    h.texts['local/a'] = 'keep me';
    await h.mount(tester);
    await tester.tap(find.text('old.txt'));
    await h.flush(tester);
    expect(find.text('Preview unavailable'), findsOneWidget);
    expect(h.calls.where((c) => c.method == 'readFilePreview'), isEmpty);
    await tester.tap(find.byType(CloseButton));
    await h.flush(tester);
    await tester.tap(find.byTooltip('Remove attachment'));
    await h.flush(tester);
    expect(find.text('old.txt'), findsNothing);
    expect(h.files['local/a'], isEmpty);
    expect(find.text('keep me'), findsOneWidget);
    expect(h.sends, 0);
  });

  testWidgets(
      'options are anchored to the composer and dismissed without committing the IME',
      (tester) async {
    final h = Harness();
    await h.mount(tester);
    final composer = find.byType(MozeComposerField);
    final field =
        find.descendant(of: composer, matching: find.byType(TextField));
    await tester.showKeyboard(field);
    const composing = TextEditingValue(
        text: '草稿ni',
        selection: TextSelection.collapsed(offset: 4),
        composing: TextRange(start: 2, end: 4));
    tester.testTextInput.updateEditingValue(composing);
    await tester.pump();
    final options = find.byTooltip('Attachments and options');
    final at = tester.getTopLeft(options);
    await tester.tap(options);
    await h.flush(tester);
    expect(tester.getBottomLeft(find.text('Photos')).dy, lessThan(at.dy));
    expect(find.text('Files'), findsOneWidget);
    await tester.tapAt(const Offset(490, 40));
    await h.flush(tester);
    final edit = tester.widget<TextField>(field);
    expect(edit.controller!.value, composing);
    expect(edit.focusNode!.hasFocus, isTrue);
    expect(h.sends, 0);
  });

  testWidgets(
      'explicit Android picker stays separate from device-wide file access',
      (tester) async {
    final h = Harness();
    await h.mount(tester);
    await tester.tap(find.byTooltip('Attachments and options'));
    await h.flush(tester);
    await tester.tap(find.text('Files'));
    await h.flush(tester);
    await h.flush(tester);
    expect(find.text('Choose files'), findsOneWidget);
    await tester.tap(find.text('Choose files'));
    await h.flush(tester);
    expect(h.calls.where((c) => c.method == 'requestAllFilesAccess'), isEmpty);
    expect(
        h.calls.where((c) => c.method == 'pickChatAttachments'), hasLength(1));
    expect(find.text('new.txt'), findsOneWidget);
    expect(h.sends, 0);
  });
}
