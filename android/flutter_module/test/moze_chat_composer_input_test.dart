import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:openmausbot_flutter/chat_composer_layout.dart';
import 'package:openmausbot_flutter/widgets/moze_chat_composer.dart';

class _Host {
  final input = TextEditingController();
  final focus = FocusNode();
  int sent = 0;
  int stopped = 0;
  int picks = 0;
  int previews = 0;
  int removals = 0;

  void dispose() {
    input.dispose();
    focus.dispose();
  }

  Future<void> mount(
    WidgetTester tester, {
    bool busy = false,
    bool sending = false,
    bool follow = false,
    bool extra = false,
    bool reduced = false,
    bool alternateOrder = false,
    double scale = 1,
  }) async {
    final commands = MozeComposerCommands(
      controller: input,
      hasAttachments: extra,
      hasThread: true,
      busy: busy,
      sending: sending,
      followUp: follow,
      onSend: () => sent++,
      onStop: () => stopped++,
      onFiles: () => picks++,
      onVoice: () {},
    );
    await tester.pumpWidget(MaterialApp(
      builder: (context, child) => MediaQuery(
        data: MediaQuery.of(context).copyWith(
          disableAnimations: reduced,
          textScaler: TextScaler.linear(scale),
        ),
        child: child!,
      ),
      home: Scaffold(
        body: LayoutBuilder(builder: (context, space) {
          final height = space.maxHeight;
          return Column(children: [
            const Expanded(child: SizedBox.shrink()),
            ChatComposerLayout(
              focusNode: focus,
              availableHeight: height,
              tools: const Icon(Icons.add),
              slotOrder: alternateOrder
                  ? const ['action', 'field', 'tools']
                  : const ['tools', 'field', 'action'],
              contextRows: extra ? [const SizedBox(height: 85)] : [],
              attachmentStrip: extra
                  ? Align(
                      alignment: Alignment.centerLeft,
                      child: DraftImageTile(
                        path: '/synthetic/test.png',
                        name: 'test.png',
                        removeLabel: 'Remove',
                        onRemove: () => removals++,
                        onPreview: () => previews++,
                      ),
                    )
                  : null,
              field: MozeComposerField(
                commands: commands,
                focusNode: focus,
                availableHeight: height,
              ),
              action: MozeComposerActions(commands: commands),
            ),
          ]);
        }),
      ),
    ));
  }
}

Future<void> _command(WidgetTester tester, LogicalKeyboardKey key) async {
  final modifier = LogicalKeyboardKey.metaLeft;
  await tester.sendKeyDownEvent(modifier);
  await tester.sendKeyEvent(key);
  await tester.sendKeyUpEvent(modifier);
  await tester.pump();
}

void main() {
  testWidgets(
      'a held send never becomes stop when a stream starts under the pointer',
      (tester) async {
    final host = _Host();
    addTearDown(host.dispose);
    await host.mount(tester);
    await tester.enterText(find.byType(TextField), 'keep');
    await tester.pump();
    final gesture =
        await tester.startGesture(tester.getCenter(find.byTooltip('Send')));
    await tester.pump(const Duration(milliseconds: 32));
    await host.mount(tester, busy: true);
    await gesture.up();
    await tester.pump();
    expect(host.stopped, 0);
    expect(host.sent, 0);
    await tester.tap(find.byTooltip('Stop'));
    expect(host.stopped, 1);
  });

  testWidgets(
      'Mac native paste replaces selected text without submitting or opening a picker',
      (tester) async {
    final host = _Host();
    addTearDown(host.dispose);
    final messenger = tester.binding.defaultBinaryMessenger;
    messenger.setMockMethodCallHandler(SystemChannels.platform, (call) async {
      if (call.method == 'Clipboard.getData') return {'text': '示例\n附件'};
      if (call.method == 'Clipboard.hasStrings') return {'value': true};
      return null;
    });
    addTearDown(() =>
        messenger.setMockMethodCallHandler(SystemChannels.platform, null));
    await host.mount(tester);
    await tester.showKeyboard(find.byType(TextField));
    host.input.value = const TextEditingValue(
        text: 'a old b',
        selection: TextSelection(baseOffset: 2, extentOffset: 5));
    await tester.pump();
    await _command(tester, LogicalKeyboardKey.keyV);
    await tester.pump();
    expect(host.input.text, 'a 示例\n附件 b');
    expect(host.input.selection, const TextSelection.collapsed(offset: 7));
    expect(host.sent, 0);
    expect(host.picks, 0);
    expect(host.focus.hasFocus, isTrue);
  }, variant: TargetPlatformVariant.only(TargetPlatform.macOS));

  testWidgets(
      'IME survives attachment, layout and busy transitions; neither send path commits a candidate',
      (tester) async {
    final host = _Host();
    addTearDown(host.dispose);
    await host.mount(tester);
    await tester.showKeyboard(find.byType(TextField));
    const edit = TextEditingValue(
      text: '你好shijie',
      selection: TextSelection.collapsed(offset: 8),
      composing: TextRange(start: 2, end: 8),
    );
    tester.testTextInput.updateEditingValue(edit);
    await tester.pump();
    final editable = tester.state<EditableTextState>(find.byType(EditableText));
    await tester.tap(find.byTooltip('Send'));
    await _command(tester, LogicalKeyboardKey.enter);
    await _command(tester, LogicalKeyboardKey.keyO);
    expect(host.sent, 0);
    expect(host.picks, 0);
    await host.mount(tester, busy: true, extra: true, alternateOrder: true);
    await tester.pump(const Duration(milliseconds: 24));
    await host.mount(tester, busy: false);
    await tester.pump(const Duration(milliseconds: 145));
    expect(tester.state(find.byType(EditableText)), same(editable));
    expect(host.focus.hasFocus, isTrue);
    expect(host.input.value, edit);
    tester.testTextInput.updateEditingValue(const TextEditingValue(
      text: '你好世界',
      selection: TextSelection.collapsed(offset: 4),
    ));
    await tester.pump();
    await _command(tester, LogicalKeyboardKey.enter);
    expect(host.sent, 1);
    await _command(tester, LogicalKeyboardKey.keyO);
    expect(host.picks, 1);
    expect(host.input.text, '你好世界');
  }, variant: TargetPlatformVariant.only(TargetPlatform.macOS));

  testWidgets(
      'typing while streaming cannot submit a second prompt without follow-up mode',
      (tester) async {
    final host = _Host();
    addTearDown(host.dispose);
    await host.mount(tester, busy: true);
    await tester.enterText(find.byType(TextField), 'next prompt');
    await _command(tester, LogicalKeyboardKey.enter);
    expect(host.sent, 0);
    expect(find.byTooltip('Stop'), findsOneWidget);
    expect(find.byTooltip('Send'), findsNothing);
    await tester.tap(find.byTooltip('Stop'));
    expect(host.stopped, 1);
    await host.mount(tester, busy: true, follow: true);
    await tester.tap(find.byTooltip('Send'));
    expect(host.sent, 1);
    await host.mount(tester, sending: true);
    await tester.pump(const Duration(milliseconds: 30));
    await tester.tap(find.byTooltip('Send'));
    await _command(tester, LogicalKeyboardKey.enter);
    expect(host.sent, 1);
    expect(host.input.text, 'next prompt');
    expect(host.focus.hasFocus, isTrue);
  });

  testWidgets(
      'multiline grows, follows each IME inset once, fits a short 200% landscape window',
      (tester) async {
    final host = _Host();
    addTearDown(host.dispose);
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(346, 688);
    addTearDown(tester.view.resetDevicePixelRatio);
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetViewInsets);
    await host.mount(tester);
    final editor = find.byType(TextField);
    final start = tester.getSize(editor).height;
    final state = tester.state<EditableTextState>(find.byType(EditableText));
    final longText = List.generate(14, (i) => 'line $i 中文').join('\n');
    await tester.enterText(editor, longText);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 170));
    expect(tester.getSize(editor).height, greaterThan(start));
    expect(tester.getSize(editor).height, lessThanOrEqualTo(148));
    for (final inset in [88.0, 218.0, 90.0, 0.0]) {
      tester.view.viewInsets = FakeViewPadding(bottom: inset);
      await tester.pump();
      expect(tester.getBottomLeft(find.byType(ChatComposerLayout)).dy,
          closeTo(688 - inset, .1));
    }
    tester.view.physicalSize = const Size(688, 346);
    tester.view.viewInsets = const FakeViewPadding(bottom: 208);
    await host.mount(tester,
        scale: 2, extra: true, busy: true, follow: true, reduced: true);
    await tester.pump();
    expect(tester.takeException(), isNull);
    expect(tester.getBottomRight(editor).dy, lessThanOrEqualTo(138));
    expect(tester.state(find.byType(EditableText)), same(state));
    expect(host.input.text, longText);
    expect(host.focus.hasFocus, isTrue);
  });

  testWidgets('preview and remove are distinct even without a native thumbnail',
      (tester) async {
    final host = _Host();
    addTearDown(host.dispose);
    await host.mount(tester, extra: true);
    await tester.pump();
    await tester.tapAt(tester.getBottomLeft(find.byType(DraftImageTile)) +
        const Offset(20, -18));
    expect(host.previews, 1);
    expect(host.removals, 0);
    await tester.tap(find.byTooltip('Remove'));
    expect(host.removals, 1);
    expect(host.previews, 1);
    expect(tester.takeException(), isNull);
  });
}
