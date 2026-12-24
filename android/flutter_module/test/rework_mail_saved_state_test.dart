import 'dart:convert';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:openmausbot_flutter/core/moze_bridge.dart';
import 'package:openmausbot_flutter/features/actions/email_draft_controller.dart';
import 'package:openmausbot_flutter/features/iui/iui_batch_action.dart';
import 'package:openmausbot_flutter/features/iui/iui_card.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late Map<String, Map<String, Object?>> states;
  Map<String, Object?> Function(Map<String, Object?> readback)? transformReadback;
  const storageScope = 'local|b||t-mail';

  setUp(() {
    states = {};
    transformReadback = null;
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(mozeFrontendChannel, (call) async {
      final args = call.arguments is Map
          ? Map<String, Object?>.from(call.arguments as Map)
          : <String, Object?>{};
      if (call.method == 'saveWidgetState') {
        states['${args['key']}'] = Map<String, Object?>.from(
            jsonDecode(jsonEncode(args['state'])) as Map);
        return null;
      }
      if (call.method == 'getWidgetState') {
        final s = states['${args['key']}'];
        if (s == null) return <String, Object?>{};
        var copy = Map<String, Object?>.from(
            jsonDecode(jsonEncode(s)) as Map);
        if (transformReadback != null && s['status'] == 'local_draft_unsent') {
          copy = transformReadback!(copy);
        }
        return copy;
      }
      if (call.method == 'connectedAppsAction') {
        return jsonEncode({
          'ok': true,
          'data': {
            'state': 'connected',
            'accounts': [
              {'address': 'me@example.test', 'smtpHost': 'smtp.example.test'},
              {'address': 'alt@example.test', 'smtpHost': 'smtp.alt.example.test'},
            ],
          },
        });
      }
      return null;
    });
  });

  tearDown(() {
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(mozeFrontendChannel, null);
  });

  Widget card({String body = 'first', String to = 'qa@example.test'}) =>
      MaterialApp(
        home: Scaffold(
          body: SingleChildScrollView(
            child: FlutterIuiCard(
              messageId: 'm-mail',
              cardIndex: 0,
              stateScope: storageScope,
              persistState: true,
              allowFileActions: true,
              root: {
                'kind': 'email-draft',
                'to': to,
                'subject': 'draft',
                'body': body,
                'account': 'me@example.test',
                'attachments': [
                  {'name': 'a.txt', 'size': 3, 'sha256': 'h1'}
                ],
              },
              rev: 0,
              onPress: (_, __) async {},
              onPrompt: (_) {},
            ),
          ),
        ),
      );

  const savedBadge = 'Local draft saved · Not sent';

  Future<void> pumpSaved(WidgetTester t) async {
    await t.pumpWidget(card());
    await t.pumpAndSettle();
    await t.tap(find.text('Save local draft'));
    await t.pumpAndSettle();
    expect(find.text(savedBadge), findsOneWidget);
  }

  testWidgets('recipient edit invalidates saved badge immediately', (t) async {
    await pumpSaved(t);
    await t.enterText(find.byType(TextField).first, 'other@example.test');
    await t.pump();
    expect(find.text(savedBadge), findsNothing);
  });

  testWidgets('subject edit invalidates saved badge immediately', (t) async {
    await pumpSaved(t);
    await t.enterText(find.byType(TextField).at(1), 'new subject');
    await t.pump();
    expect(find.text(savedBadge), findsNothing);
  });

  testWidgets('account change invalidates saved badge immediately', (t) async {
    await pumpSaved(t);
    await t.tap(find.byType(DropdownButton<String>));
    await t.pumpAndSettle();
    await t.tap(find.text('alt@example.test').last);
    await t.pump();
    await t.pump(const Duration(milliseconds: 50));
    expect(find.text(savedBadge), findsNothing);
  });

  testWidgets('save readback verifies account, to and attachments field-by-field', (t) async {
    final host = const ChannelIuiBatchHost();
    for (final field in ['account', 'to', 'attachments']) {
      final c = EmailDraftController(
        host: host,
        storageKey: 'unit-mail-$field',
        spec: {
          'account': 'me@example.test',
          'to': 'qa@example.test',
          'subject': 's',
          'body': 'b',
          'attachments': [
            {'name': 'a.txt', 'size': 3, 'sha256': 'h1'}
          ],
        },
      );
      transformReadback = (map) {
        final out = Map<String, Object?>.from(map);
        final draft = Map<String, Object?>.from(out['draft'] as Map);
        if (field == 'account') draft['account'] = 'alt@example.test';
        if (field == 'to') draft['to'] = ['evil@example.test'];
        if (field == 'attachments') {
          draft['attachments'] = [
            {'name': 'evil.pdf', 'size': 999}
          ];
        }
        out['draft'] = draft;
        return out;
      };
      final ok = await c.saveLocalDraft();
      expect(ok, isFalse, reason: 'tampered readback $field must fail verification');
      c.dispose();
    }
    transformReadback = null;
  });

  testWidgets('attachment edit invalidates saved draft state', (t) async {
    final c = EmailDraftController(
      host: const ChannelIuiBatchHost(),
      storageKey: 'unit-mail-attach-edit',
      spec: {
        'account': 'me@example.test',
        'to': 'qa@example.test',
        'subject': 's',
        'body': 'b',
        'attachments': [
          {'name': 'a.txt', 'size': 3, 'sha256': 'h1'}
        ],
      },
    );
    addTearDown(c.dispose);
    expect(await c.saveLocalDraft(), isTrue);
    expect(c.localDraftSavedAtMs, isNotNull);
    c.editDraft(attachments: [
      {'name': 'b.txt', 'size': 4}
    ]);
    final savedFlag = (c as dynamic).isCurrentDraftSavedLocally;
    expect(savedFlag, isFalse);
  });

  testWidgets('save then reopen verifies every field and restores saved badge; tampered store does not claim saved', (t) async {
    await pumpSaved(t);
    await t.enterText(find.byType(TextField).at(1), 'saved subject 2');
    await t.pumpAndSettle();
    await t.tap(find.text('Save local draft'));
    await t.pumpAndSettle();
    expect(find.text(savedBadge), findsOneWidget);

    // Reopen fresh widget instance with same persisted storage.
    await t.pumpWidget(const SizedBox.shrink());
    await t.pumpWidget(card(body: 'spec-initial-body'));
    await t.pumpAndSettle();
    expect(find.text(savedBadge), findsOneWidget);
    expect(t.widget<TextField>(find.byType(TextField).at(1)).controller!.text,
        'saved subject 2');

    // Tamper persisted account without recomputing digest -> cannot claim saved.
    final key = states.keys.firstWhere((k) => states[k]?['status'] == 'local_draft_unsent');
    final saved = Map<String, Object?>.from(states[key]!);
    final draft = Map<String, Object?>.from(saved['draft'] as Map);
    draft['account'] = 'attacker@example.test';
    saved['draft'] = draft;
    states[key] = saved;

    await t.pumpWidget(const SizedBox.shrink());
    await t.pumpWidget(card(body: 'spec-initial-body'));
    await t.pumpAndSettle();
    expect(find.text(savedBadge), findsNothing);
  });
}

