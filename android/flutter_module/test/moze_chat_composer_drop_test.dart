import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:openmausbot_flutter/widgets/moze_chat_composer.dart';

import 'chat_draft_race_test.dart' show Harness;

const _drop = MethodChannel('app.moze.macos/chat-attachment-drop');
const _fixture = {
  'id': 'one',
  'kind': 'file',
  'path': '/attachments/demo.txt',
  'name': 'demo.txt',
};

void main() {
  testWidgets(
      'Mac drop is scoped to the actual editor, current local draft and one request',
      (t) async {
    final h = Harness();
    final messenger = t.binding.defaultBinaryMessenger;
    final requests = <MethodCall>[];
    messenger.setMockMethodCallHandler(_drop, (call) async {
      requests.add(call);
      return null;
    });
    addTearDown(() => messenger.setMockMethodCallHandler(_drop, null));
    await h.mount(t);
    await h.type(t, 'do not send');
    final arm = requests.lastWhere((e) => e.method == 'arm').arguments as Map;
    final token = arm['token'];
    final editor = t.getRect(find.byType(MozeComposerField));
    final bounds =
        Rect.fromLTWH(arm['x'], arm['y'], arm['width'], arm['height']);
    expect(bounds.contains(editor.center), isTrue);
    expect(bounds.contains(Offset(1, editor.center.dy)), isFalse);
    Future<bool> receive(String name, String id, Offset point) async {
      bool? accepted;
      final call = MethodCall(name, {
        'token': token,
        'request': id,
        'x': point.dx,
        'y': point.dy,
        if (name == 'deliver') 'files': [_fixture],
      });
      await messenger.handlePlatformMessage(
          _drop.name, _drop.codec.encodeMethodCall(call), (bytes) {
        if (bytes != null) accepted = _drop.codec.decodeEnvelope(bytes) == true;
      });
      await t.pump();
      return accepted == true;
    }

    final target = editor.center;
    expect(await receive('authorize', 'a', Offset.zero), isFalse);
    expect(await receive('deliver', 'a', target), isFalse);
    expect(await receive('authorize', 'b', target), isTrue);
    h.workspace = 'another';
    expect(await receive('recheck', 'b', target), isFalse);
    expect(await receive('deliver', 'b', target), isFalse);
    expect(h.files, isEmpty);
    h.workspace = 'local';
    expect(await receive('authorize', 'c', target), isTrue);
    expect(await receive('recheck', 'c', target), isTrue);
    expect(await receive('deliver', 'c', target), isTrue);
    expect(await receive('deliver', 'c', target), isFalse);
    await h.flush(t);
    expect(find.text('demo.txt'), findsOneWidget);
    expect(h.files['local/a'], [_fixture]);
    expect(find.text('do not send'), findsOneWidget);
    expect(h.sends, 0);
  }, variant: TargetPlatformVariant.only(TargetPlatform.macOS));
}
