import 'dart:async';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:openmausbot_flutter/moze_boards_page.dart';
import 'package:openmausbot_flutter/moze_selectable_text.dart';

const channel = MethodChannel('com.openmausbot.android/moze-board');

const longTitle =
    'Moze 画板排版验收：这是一张名字非常长的画板，用来检查标题换行、十六像素边距和完整标题的查看入口 '
    'averylongunbrokenenglishwordthatcannotwrap';

Map<String, Object?> boardRow(String id, String title,
        {List<Map<String, Object?>> blocks = const [],
        List<String> routineIds = const []}) =>
    {
      'id': id,
      'title': title,
      'revision': 1,
      'updatedAt': 1796724000000,
      'routineIds': routineIds,
      'blocks': blocks,
    };

Widget app({
  String? boardId,
  String? threadId,
  String? routineId,
  bool embedded = false,
  TextScaler textScaler = TextScaler.noScaling,
  Locale? locale,
  Future<void> Function(String threadId, String prompt)? onSendPrompt,
}) =>
    MaterialApp(
      locale: locale,
      localizationsDelegates:
          locale == null ? null : GlobalMaterialLocalizations.delegates,
      supportedLocales: locale == null
          ? const [Locale('en')]
          : const [Locale('en'), Locale('zh')],
      builder: (context, child) => MediaQuery(
        data: MediaQuery.of(context).copyWith(textScaler: textScaler),
        child: child!,
      ),
      home: MozeBoardsPage(
        boardId: boardId,
        threadId: threadId,
        routineId: routineId,
        embedded: embedded,
        renderMarkdown: Text.new,
        renderInteractive: (spec) => Text('${spec['kind']}'),
        onSendPrompt: onSendPrompt,
      ),
    );

void main() {
  testWidgets('applies a live block replacement and keeps the user note',
      (tester) async {
    final messenger = tester.binding.defaultBinaryMessenger;
    final change = Completer<Map<String, Object?>>();
    final idle = Completer<Map<String, Object?>>();
    messenger.setMockMethodCallHandler(channel, (call) async {
      switch (call.method) {
        case 'get':
          return {
            'board': {
              'id': 'qa-board',
              'title': 'Daily board',
              'revision': 1,
              'blocks': [
                {
                  'id': 'note',
                  'type': 'note',
                  'title': 'Private note',
                  'content': {'markdown': 'Leave this in place'},
                },
                {
                  'id': 'agent',
                  'type': 'metric',
                  'title': 'Progress',
                  'content': {'value': 'Queued'},
                },
              ],
            }
          };
        case 'changes':
          final args = call.arguments as Map;
          return args['after'] == 1 ? change.future : idle.future;
        default:
          throw PlatformException(code: 'unexpected', message: call.method);
      }
    });
    await tester.pumpWidget(app(boardId: 'qa-board'));
    await tester.pump();
    expect(find.text('Leave this in place'), findsOneWidget);
    expect(find.text('Queued'), findsOneWidget);
    change.complete({
      'revision': 2,
      'changes': [
        {
          'revision': 2,
          'block': {
            'id': 'agent',
            'type': 'metric',
            'title': 'Progress',
            'content': {'value': 'Complete'},
          },
        }
      ],
    });
    await tester.pump();
    expect(find.text('Complete'), findsOneWidget);
    expect(find.text('Queued'), findsNothing);
    expect(find.text('Leave this in place'), findsOneWidget);
    await tester.pumpWidget(const SizedBox.shrink());
    idle.complete({'revision': 2, 'changes': []});
    await tester.pump();
  });

  testWidgets('usage card displays official windows and refreshes without chat',
      (tester) async {
    final messenger = tester.binding.defaultBinaryMessenger;
    final idle = Completer<Map<String, Object?>>();
    final refreshes = <bool>[];
    Map<String, Object?> meter(int percent) => {
          'percent': percent,
          'status': 'ok',
          'resetsAt': '2026-12-09T10:00:00Z',
        };
    messenger.setMockMethodCallHandler(channel, (call) async {
      if (call.method == 'get') {
        return {
          'board': {
            'id': 'qa-board',
            'title': 'Budget',
            'revision': 1,
            'blocks': [
              {
                'id': 'go',
                'type': 'opencode-go',
                'title': 'OpenCode Go',
                'content': <String, Object?>{},
              },
            ],
          },
        };
      }
      if (call.method == 'changes') return idle.future;
      if (call.method == 'getUsage') {
        final refresh = (call.arguments as Map)['refresh'] == true;
        refreshes.add(refresh);
        return {
          'status': refresh ? 'stale' : 'ok',
          'checkedAt': 1796724000000,
          'usage': {
            'rolling': meter(12),
            'weekly': meter(34),
            'monthly': meter(56)
          },
        };
      }
      throw PlatformException(code: 'unexpected', message: call.method);
    });
    await tester.pumpWidget(app(boardId: 'qa-board'));
    await tester.pump();
    await tester.pump();
    expect(find.text('5 hours'), findsOneWidget);
    expect(find.text('This week'), findsOneWidget);
    expect(find.text('This month'), findsOneWidget);
    expect(find.text('12% used'), findsOneWidget);
    await tester.tap(find.byTooltip('Refresh usage'));
    await tester.pump();
    await tester.pump();
    expect(refreshes, [false, true]);
    expect(find.text('Offline · showing saved usage'), findsOneWidget);
    expect(find.text('12% used'), findsOneWidget);
    await tester.pumpWidget(const SizedBox.shrink());
    idle.complete({'revision': 1, 'changes': []});
    await tester.pump();
  });

  testWidgets('board list uses the sixteen pixel margin and per-row menu',
      (tester) async {
    final messenger = tester.binding.defaultBinaryMessenger;
    messenger.setMockMethodCallHandler(channel, (call) async {
      if (call.method == 'list') {
        return {
          'boards': [
            boardRow('b1', 'Weekly review'),
            boardRow('b2', longTitle),
          ],
        };
      }
      throw PlatformException(code: 'unexpected', message: call.method);
    });
    addTearDown(() => messenger.setMockMethodCallHandler(channel, null));
    await tester.pumpWidget(app());
    await tester.pump();
    expect(find.text('Boards'), findsOneWidget);
    expect(tester.getTopLeft(find.text('Boards')).dx, greaterThanOrEqualTo(16));
    expect(find.text('Weekly review'), findsOneWidget);
    expect(find.byTooltip('Boards menu'), findsOneWidget);
    expect(find.byTooltip('Board options'), findsNWidgets(2));
    expect(tester.getTopLeft(find.text('Weekly review')).dx,
        greaterThanOrEqualTo(16));
    await tester.tap(find.byTooltip('Board options').last);
    await tester.pumpAndSettle();
    expect(find.text('Open board'), findsOneWidget);
    expect(find.text('View full title'), findsOneWidget);
    expect(find.text('Delete board'), findsOneWidget);
    await tester.tapAt(const Offset(4, 4));
    await tester.pumpAndSettle();
    expect(find.text('Delete board'), findsNothing);
  });

  testWidgets('long board title stays readable on a narrow large-text screen',
      (tester) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(320, 640);
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    final messenger = tester.binding.defaultBinaryMessenger;
    final idle = Completer<Map<String, Object?>>();
    final board = boardRow('qa-board', longTitle, blocks: [
      {
        'id': 'note',
        'type': 'note',
        'title': 'Summary 摘要：一段很长的笔记标题用来检查换行',
        'content': {
          'markdown': '这是一段用于检查长文本换行的笔记。'
              'It includes averylongunbrokenenglishwordthatcannotwrap '
              'and more text to force wrapping on a narrow screen.',
        },
      },
      {
        'id': 'table',
        'type': 'table',
        'title': 'Regional retention 区域留存',
        'content': {
          'columns': ['Region 区域', 'D30 retention', 'Revenue 收入', 'Notes 备注'],
          'rows': [
            ['APAC', '42%', r'$12,340', 'A fairly long note cell'],
            ['EMEA', '37%', r'$9,800', 'Another long note cell'],
            ['Americas', '45%', r'$21,000', 'Third long note cell'],
          ],
        },
      },
      {
        'id': 'files',
        'type': 'attachment',
        'title': 'Files 文件',
        'content': {
          'attachments': [
            {
              'name': '季度业务回顾与下季度计划-final-v17-very-long-file-name.pdf',
              'path': '/tmp/a.pdf',
              'mime': 'application/pdf',
            }
          ],
        },
      },
      {
        'id': 'metric',
        'type': 'metric',
        'title': 'Weekly active creators',
        'content': {
          'value': 12480,
          'unit': 'creators',
          'detail': 'Up 8.2% week over week, driven by the new template gallery',
        },
      },
      {
        'id': 'checklist',
        'type': 'checklist',
        'title': 'Next steps 下一步',
        'content': {
          'items': [
            {'id': 'item-0', 'text': 'Ship the layout rework 完成排版改造', 'done': false},
            {'id': 'item-1', 'text': 'Verify large fonts 验证大字体', 'done': true},
          ],
        },
      },
    ]);
    messenger.setMockMethodCallHandler(channel, (call) async {
      if (call.method == 'get') return {'board': board};
      if (call.method == 'changes') return idle.future;
      throw PlatformException(code: 'unexpected', message: call.method);
    });
    addTearDown(() => messenger.setMockMethodCallHandler(channel, null));

    for (final scale in [1.3, 2.0]) {
      await tester.pumpWidget(app(
          boardId: 'qa-board',
          embedded: true,
          textScaler: TextScaler.linear(scale)));
      await tester.pump();
      expect(tester.takeException(), isNull, reason: 'scale $scale');
      expect(find.text(longTitle), findsOneWidget);
      expect(tester.getTopLeft(find.text(longTitle)).dx,
          greaterThanOrEqualTo(16));
      expect(find.byTooltip('All boards'), findsOneWidget);
      expect(find.byTooltip('Add to board'), findsOneWidget);
      expect(find.byTooltip('Board options'), findsOneWidget);
      expect(find.byIcon(Icons.tune), findsNothing);
      expect(find.byIcon(Icons.fullscreen), findsNothing);
      final list = tester.widget<ListView>(find.byType(ListView));
      final padding = list.padding! as EdgeInsets;
      expect(padding.bottom, greaterThanOrEqualTo(96));
      expect(padding.left, greaterThanOrEqualTo(16));
    }

    await tester.tap(find.byTooltip('Board options'));
    await tester.pumpAndSettle();
    expect(find.text('View full title'), findsOneWidget);
    expect(find.text('Edit board layout'), findsOneWidget);
    expect(find.text('Full screen'), findsOneWidget);
    expect(find.text('Delete board'), findsOneWidget);
    expect(tester.takeException(), isNull);
    await tester.tapAt(const Offset(4, 4));
    await tester.pumpAndSettle();
    await tester.pumpWidget(const SizedBox.shrink());
    idle.complete({'revision': 1, 'changes': []});
    await tester.pump();
  });

  testWidgets('full-screen header wraps the title and keeps one menu row',
      (tester) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(320, 640);
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    final messenger = tester.binding.defaultBinaryMessenger;
    final idle = Completer<Map<String, Object?>>();
    messenger.setMockMethodCallHandler(channel, (call) async {
      if (call.method == 'get') {
        return {
          'board': boardRow('qa-board', longTitle, blocks: [
            {
              'id': 'note',
              'type': 'note',
              'title': 'Summary',
              'content': {'markdown': 'Body'},
            },
          ]),
        };
      }
      if (call.method == 'changes') return idle.future;
      throw PlatformException(code: 'unexpected', message: call.method);
    });
    addTearDown(() => messenger.setMockMethodCallHandler(channel, null));
    await tester.pumpWidget(app(
        boardId: 'qa-board', textScaler: const TextScaler.linear(2)));
    await tester.pump();
    expect(tester.takeException(), isNull);
    expect(find.text(longTitle), findsOneWidget);
    expect(find.byType(AppBar), findsOneWidget);
    expect(tester.widget<AppBar>(find.byType(AppBar)).toolbarHeight,
        greaterThan(56));
    expect(find.byTooltip('Add to board'), findsOneWidget);
    expect(find.byTooltip('Board options'), findsOneWidget);
    expect(find.byIcon(Icons.tune), findsNothing);
    expect(find.byIcon(Icons.fullscreen), findsNothing);
    final list = tester.widget<ListView>(find.byType(ListView));
    final padding = list.padding! as EdgeInsets;
    expect(padding.bottom, greaterThanOrEqualTo(16));
    expect(padding.left, greaterThanOrEqualTo(16));
    await tester.pumpWidget(const SizedBox.shrink());
    idle.complete({'revision': 1, 'changes': []});
    await tester.pump();
  });

  testWidgets('very narrow board pane keeps the title readable', (tester) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(220, 640);
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    final messenger = tester.binding.defaultBinaryMessenger;
    final idle = Completer<Map<String, Object?>>();
    messenger.setMockMethodCallHandler(channel, (call) async {
      if (call.method == 'get') {
        return {
          'board': boardRow('qa-board', longTitle, blocks: [
            {
              'id': 'note',
              'type': 'note',
              'title': 'Summary',
              'content': {'markdown': 'Body'},
            },
          ]),
        };
      }
      if (call.method == 'changes') return idle.future;
      throw PlatformException(code: 'unexpected', message: call.method);
    });
    addTearDown(() => messenger.setMockMethodCallHandler(channel, null));
    await tester.pumpWidget(app(boardId: 'qa-board', embedded: true));
    await tester.pump();
    expect(tester.takeException(), isNull);
    expect(find.text(longTitle), findsOneWidget);
    expect(tester.getSize(find.text(longTitle)).width,
        greaterThanOrEqualTo(120));
    expect(find.byTooltip('All boards'), findsOneWidget);
    expect(find.byTooltip('Add to board'), findsOneWidget);
    expect(find.byTooltip('Board options'), findsOneWidget);
    await tester.pumpWidget(const SizedBox.shrink());
    idle.complete({'revision': 1, 'changes': []});
    await tester.pump();
  });

  testWidgets('empty board list centers with page margins on a narrow screen',
      (tester) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(320, 640);
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    final messenger = tester.binding.defaultBinaryMessenger;
    messenger.setMockMethodCallHandler(channel, (call) async {
      if (call.method == 'list') return {'boards': <Object?>[]};
      throw PlatformException(code: 'unexpected', message: call.method);
    });
    addTearDown(() => messenger.setMockMethodCallHandler(channel, null));
    await tester.pumpWidget(
        app(embedded: true, textScaler: const TextScaler.linear(2)));
    await tester.pump();
    expect(tester.takeException(), isNull);
    expect(find.text('Boards'), findsOneWidget);
    expect(tester.getTopLeft(find.text('Boards')).dx, greaterThanOrEqualTo(16));
    expect(find.text('New board'), findsOneWidget);
  });

  testWidgets('board options expose the full title and a delete entry',
      (tester) async {
    final messenger = tester.binding.defaultBinaryMessenger;
    final idle = Completer<Map<String, Object?>>();
    messenger.setMockMethodCallHandler(channel, (call) async {
      if (call.method == 'get') {
        return {
          'board': boardRow('qa-board', longTitle, blocks: [
            {
              'id': 'note',
              'type': 'note',
              'title': 'Summary',
              'content': {'markdown': 'Body'},
            },
          ]),
        };
      }
      if (call.method == 'changes') return idle.future;
      throw PlatformException(code: 'unexpected', message: call.method);
    });
    addTearDown(() => messenger.setMockMethodCallHandler(channel, null));
    await tester.pumpWidget(app(boardId: 'qa-board'));
    await tester.pump();
    await tester.tap(find.byTooltip('Board options'));
    await tester.pumpAndSettle();
    expect(find.text('View full title'), findsOneWidget);
    await tester.tap(find.text('View full title'));
    await tester.pumpAndSettle();
    expect(find.text('Full title'), findsOneWidget);
    expect(find.text(longTitle), findsWidgets);
    expect(find.byType(MozeSelectableText), findsWidgets);
    await tester.tap(find.text('Close'));
    await tester.pumpAndSettle();
    await tester.pumpWidget(const SizedBox.shrink());
    idle.complete({'revision': 1, 'changes': []});
    await tester.pump();
  });

  testWidgets('delete asks first and cancel keeps the board untouched',
      (tester) async {
    final messenger = tester.binding.defaultBinaryMessenger;
    final idle = Completer<Map<String, Object?>>();
    final calls = <String>[];
    messenger.setMockMethodCallHandler(channel, (call) async {
      calls.add(call.method);
      if (call.method == 'get') {
        return {'board': boardRow('qa-board', longTitle)};
      }
      if (call.method == 'changes') return idle.future;
      if (call.method == 'delete') return {'deleted': true};
      throw PlatformException(code: 'unexpected', message: call.method);
    });
    addTearDown(() => messenger.setMockMethodCallHandler(channel, null));
    await tester.pumpWidget(app(boardId: 'qa-board'));
    await tester.pump();
    await tester.tap(find.byTooltip('Board options'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Delete board'));
    await tester.pumpAndSettle();
    expect(find.text('Delete this board?'), findsOneWidget);
    expect(find.text(longTitle), findsWidgets);
    expect(find.textContaining('Home pins'), findsOneWidget);
    expect(find.textContaining('cannot be undone'), findsOneWidget);
    await tester.tap(find.text('Cancel'));
    await tester.pumpAndSettle();
    expect(calls.where((method) => method == 'delete'), isEmpty);
    expect(find.text(longTitle), findsOneWidget);
    await tester.pumpWidget(const SizedBox.shrink());
    idle.complete({'revision': 1, 'changes': []});
    await tester.pump();
  });

  testWidgets('deleting an embedded board returns to a refreshed list',
      (tester) async {
    final messenger = tester.binding.defaultBinaryMessenger;
    final idle = Completer<Map<String, Object?>>();
    final calls = <String>[];
    final arguments = <Object?>[];
    messenger.setMockMethodCallHandler(channel, (call) async {
      calls.add(call.method);
      if (call.method == 'get') {
        return {'board': boardRow('qa-board', 'Board A')};
      }
      if (call.method == 'changes') return idle.future;
      if (call.method == 'delete') {
        arguments.add(call.arguments);
        return {'deleted': true, 'ok': true, 'removedBoardId': 'qa-board'};
      }
      if (call.method == 'list') {
        return {
          'boards': [boardRow('b2', 'Board B')],
        };
      }
      throw PlatformException(code: 'unexpected', message: call.method);
    });
    addTearDown(() => messenger.setMockMethodCallHandler(channel, null));
    await tester.pumpWidget(app(boardId: 'qa-board', embedded: true));
    await tester.pump();
    expect(find.text('Board A'), findsOneWidget);
    await tester.tap(find.byTooltip('Board options'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Delete board'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Delete'));
    await tester.pumpAndSettle();
    expect(calls, contains('delete'));
    expect((arguments.single as Map)['boardId'], 'qa-board');
    expect(find.text('Board B'), findsOneWidget);
    expect(find.text('Board A'), findsNothing);
    expect(find.text('Board “Board A” deleted'), findsOneWidget);
    await tester.pumpWidget(const SizedBox.shrink());
    idle.complete({'revision': 1, 'changes': []});
    await tester.pump();
  });

  testWidgets('deleting a full-screen board pops back to the page below',
      (tester) async {
    final messenger = tester.binding.defaultBinaryMessenger;
    final idle = Completer<Map<String, Object?>>();
    messenger.setMockMethodCallHandler(channel, (call) async {
      if (call.method == 'get') {
        return {'board': boardRow('qa-board', 'Board A')};
      }
      if (call.method == 'changes') return idle.future;
      if (call.method == 'delete') return {'deleted': true};
      throw PlatformException(code: 'unexpected', message: call.method);
    });
    addTearDown(() => messenger.setMockMethodCallHandler(channel, null));
    await tester.pumpWidget(MaterialApp(
      home: Builder(
        builder: (context) => Scaffold(
          body: Center(
            child: TextButton(
              onPressed: () => Navigator.of(context).push<void>(
                  MaterialPageRoute(
                      builder: (_) => MozeBoardsPage(
                            boardId: 'qa-board',
                            renderMarkdown: Text.new,
                            renderInteractive: (spec) =>
                                Text('${spec['kind']}'),
                          ))),
              child: const Text('open board'),
            ),
          ),
        ),
      ),
    ));
    await tester.tap(find.text('open board'));
    await tester.pumpAndSettle();
    expect(find.text('Board A'), findsOneWidget);
    await tester.tap(find.byTooltip('Board options'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Delete board'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Delete'));
    await tester.pumpAndSettle();
    expect(find.text('open board'), findsOneWidget);
    expect(find.text('Board A'), findsNothing);
    expect(find.text('Board “Board A” deleted'), findsOneWidget);
    await tester.pumpWidget(const SizedBox.shrink());
    idle.complete({'revision': 1, 'changes': []});
    await tester.pump();
  });

  testWidgets('a failed delete keeps the board and shows the server message',
      (tester) async {
    final messenger = tester.binding.defaultBinaryMessenger;
    final idle = Completer<Map<String, Object?>>();
    messenger.setMockMethodCallHandler(channel, (call) async {
      if (call.method == 'get') {
        return {'board': boardRow('qa-board', 'Board A')};
      }
      if (call.method == 'changes') return idle.future;
      if (call.method == 'delete') {
        throw PlatformException(
          code: 'moze_board',
          message: 'This board changed. Refresh it before deleting.',
          details: {'status': 409},
        );
      }
      throw PlatformException(code: 'unexpected', message: call.method);
    });
    addTearDown(() => messenger.setMockMethodCallHandler(channel, null));
    await tester.pumpWidget(app(boardId: 'qa-board'));
    await tester.pump();
    await tester.tap(find.byTooltip('Board options'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Delete board'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Delete'));
    await tester.pumpAndSettle();
    expect(find.text('This board changed. Refresh it before deleting.'),
        findsOneWidget);
    expect(find.text('Board A'), findsOneWidget);
    expect(find.byTooltip('Board options'), findsOneWidget);
    await tester.pumpWidget(const SizedBox.shrink());
    idle.complete({'revision': 1, 'changes': []});
    await tester.pump();
  });

  testWidgets('a 404 on changes shows the deleted state and stops polling',
      (tester) async {
    final messenger = tester.binding.defaultBinaryMessenger;
    var polls = 0;
    messenger.setMockMethodCallHandler(channel, (call) async {
      if (call.method == 'get') {
        return {'board': boardRow('qa-board', 'Board A')};
      }
      if (call.method == 'changes') {
        polls++;
        throw PlatformException(
          code: 'moze_board',
          message: 'No such board.',
          details: {'status': 404},
        );
      }
      if (call.method == 'list') return {'boards': <Object?>[]};
      throw PlatformException(code: 'unexpected', message: call.method);
    });
    addTearDown(() => messenger.setMockMethodCallHandler(channel, null));
    await tester.pumpWidget(app(boardId: 'qa-board', embedded: true));
    await tester.pump();
    await tester.pump();
    expect(find.text('This board was deleted'), findsOneWidget);
    expect(find.text('Back to boards'), findsOneWidget);
    expect(find.byTooltip('Board options'), findsNothing);
    final initialPolls = polls;
    await tester.pump(const Duration(seconds: 5));
    expect(polls, initialPolls);
    await tester.tap(find.text('Back to boards'));
    await tester.pumpAndSettle();
    expect(find.text('Boards'), findsOneWidget);
  });

  testWidgets('a board deleted between list and open is dropped from the list',
      (tester) async {
    final messenger = tester.binding.defaultBinaryMessenger;
    final idle = Completer<Map<String, Object?>>();
    messenger.setMockMethodCallHandler(channel, (call) async {
      if (call.method == 'list') {
        return {
          'boards': [
            boardRow('gone', 'Gone board'),
            boardRow('alive', 'Alive board'),
          ],
        };
      }
      if (call.method == 'get') {
        final boardId = (call.arguments as Map)['boardId'];
        if (boardId == 'gone') {
          throw PlatformException(
            code: 'moze_board',
            message: 'No such board.',
            details: {'status': 404},
          );
        }
        return {'board': boardRow('alive', 'Alive board')};
      }
      if (call.method == 'changes') return idle.future;
      throw PlatformException(code: 'unexpected', message: call.method);
    });
    addTearDown(() => messenger.setMockMethodCallHandler(channel, null));
    await tester.pumpWidget(app(embedded: true));
    await tester.pump();
    await tester.pump();
    expect(find.text('Alive board'), findsOneWidget);
    expect(find.text('This board was deleted'), findsNothing);
    await tester.pumpWidget(const SizedBox.shrink());
    idle.complete({'revision': 1, 'changes': []});
    await tester.pump();
  });

  testWidgets('chinese board menu and delete dialog stay localized',
      (tester) async {
    final messenger = tester.binding.defaultBinaryMessenger;
    final idle = Completer<Map<String, Object?>>();
    messenger.setMockMethodCallHandler(channel, (call) async {
      if (call.method == 'get') {
        return {
          'board': boardRow('qa-board', '本周画板', routineIds: ['routine-1']),
        };
      }
      if (call.method == 'changes') return idle.future;
      throw PlatformException(code: 'unexpected', message: call.method);
    });
    addTearDown(() => messenger.setMockMethodCallHandler(channel, null));
    await tester.pumpWidget(
        app(boardId: 'qa-board', locale: const Locale('zh')));
    await tester.pump();
    await tester.tap(find.byTooltip('画板选项'));
    await tester.pumpAndSettle();
    expect(find.text('重命名'), findsOneWidget);
    expect(find.text('查看完整标题'), findsOneWidget);
    expect(find.text('删除画板'), findsOneWidget);
    await tester.tap(find.text('删除画板'));
    await tester.pumpAndSettle();
    expect(find.text('删除这张画板？'), findsOneWidget);
    expect(find.text('本周画板'), findsWidgets);
    expect(find.textContaining('已关联的任务会保留'), findsOneWidget);
    expect(find.text('取消'), findsOneWidget);
    await tester.tap(find.text('取消'));
    await tester.pumpAndSettle();
    expect(find.text('本周画板'), findsOneWidget);
    await tester.pumpWidget(const SizedBox.shrink());
    idle.complete({'revision': 1, 'changes': []});
    await tester.pump();
  });

  testWidgets('renders usage, status, kv, progress, and metric blocks and triggers refresh',
      (tester) async {
    final messenger = tester.binding.defaultBinaryMessenger;
    const quotaChannel = MethodChannel('com.openmausbot.android/frontend');
    final idle = Completer<Map<String, Object?>>();
    final prompts = <(String, String)>[];
    Map<String, Object?>? savedPutPayload;
    var putCalls = 0;
    addTearDown(() =>
        messenger.setMockMethodCallHandler(quotaChannel, null));
    messenger.setMockMethodCallHandler(quotaChannel, (call) async {
      if (call.method == 'getWidgetState') return null;
      if (call.method == 'saveWidgetState') return null;
      if (call.method == 'getPlanUsage') {
        return {
          'fetchedAt': '2026-12-24T00:00:00Z',
          'providers': [
            {
              'id': 'codex', 'name': 'ChatGPT', 'driver': 'codex', 'ok': true,
              'error': null, 'plan': 'Plus',
              'fiveHour': {'available': true, 'usedPercent': 42, 'remainingPercent': 58},
              'weekly': {'available': true, 'usedPercent': 55, 'remainingPercent': 45},
              'extra': [], 'models': [],
            }
          ]
        };
      }
      return null;
    });
    messenger.setMockMethodCallHandler(channel, (call) async {
      switch (call.method) {
        case 'putBlock':
          putCalls++;
          savedPutPayload = Map<String, Object?>.from((call.arguments as Map)['payload'] as Map);
          final content = Map<String, Object?>.from(savedPutPayload!['content'] as Map);
          return {
            'block': {
              'id': 'chatgpt',
              'type': 'usage',
              'title': 'ChatGPT',
              'version': 2,
              'content': content,
            },
            'revision': 2,
          };
        case 'get':
          return {
            'board': {
              ...boardRow('board-1', 'Quota & Health', blocks: [
                {
                  'id': 'chatgpt',
                  'type': 'usage',
                  'title': 'ChatGPT',
                  'author': 'agent',
                  'sourceThreadId': 'thread-emoze',
                  'version': 1,
                  'content': {
                    'service': 'ChatGPT',
                    'badge': 'Plus',
                    'status': 'warning',
                    'meters': [
                      {
                        'label': '5小时',
                        'percent': 1,
                        'resetsAt': '12/12 14:23',
                        'tone': 'good',
                      },
                      {
                        'label': '7天',
                        'percent': 89,
                        'usedText': '已用 89% · 剩 11%',
                        'resetsAt': '12/12 21:28',
                        'tone': 'warn',
                      },
                    ],
                    'updatedAt': 1797039074360,
                    'refreshPrompt': '刷新 ChatGPT 额度',
                  },
                },
                {
                  'id': 'health',
                  'type': 'status',
                  'title': 'Services',
                  'author': 'agent',
                  'version': 1,
                  'content': {
                    'summary': 'All core relays online',
                    'items': [
                      {'label': 'Example VPS', 'state': 'ok', 'value': '32ms'},
                    ],
                  },
                },
                {
                  'id': 'info',
                  'type': 'kv',
                  'title': 'Endpoints',
                  'author': 'agent',
                  'version': 1,
                  'content': {
                    'items': [
                      {'label': 'IP', 'value': '203.0.113.10', 'copyable': true},
                    ],
                  },
                },
                {
                  'id': 'deploy',
                  'type': 'progress',
                  'title': 'Rollout',
                  'author': 'agent',
                  'version': 1,
                  'content': {
                    'percent': 60,
                    'summary': 'Step 2/3',
                    'steps': [
                      {'label': 'Build server', 'state': 'done'},
                      {'label': 'Install APK', 'state': 'active'},
                    ],
                  },
                },
                {
                  'id': 'latency',
                  'type': 'metric',
                  'title': 'Latency',
                  'author': 'agent',
                  'version': 1,
                  'content': {'value': 32, 'unit': 'ms', 'delta': '-8ms', 'trend': 'up'},
                },
              ]),
              'threadId': 'thread-emoze',
            },
          };
        case 'changes':
          return idle.future;
      }
      return null;
    });
    addTearDown(() => messenger.setMockMethodCallHandler(channel, null));

    await tester.pumpWidget(app(
      boardId: 'board-1',
      locale: const Locale('zh'),
      onSendPrompt: (threadId, prompt) async {
        prompts.add((threadId, prompt));
      },
    ));
    await tester.pumpAndSettle();

    expect(find.text('ChatGPT'), findsWidgets);
    expect(find.text('Plus'), findsOneWidget);
    expect(find.text('偏高'), findsOneWidget);
    expect(find.text('5小时'), findsOneWidget);
    expect(find.text('已用 89% · 剩 11%'), findsOneWidget);
    expect(find.text('All core relays online'), findsOneWidget);
    expect(find.text('Example VPS'), findsOneWidget);
    expect(find.text('203.0.113.10'), findsOneWidget);
    expect(find.text('Step 2/3'), findsOneWidget);
    expect(find.text('-8ms'), findsOneWidget);

    await tester.tap(find.byTooltip('直接从接口刷新额度').first);
    await tester.pumpAndSettle();
    expect(prompts, isEmpty, reason: '额度卡片刷新不得向助手发送提示词');
    expect(putCalls, 1);
    final meters = (savedPutPayload!['content'] as Map)['meters'] as List;
    expect(meters.any((m) => (m as Map)['percent'] == 42), isTrue);
    expect((savedPutPayload!['content'] as Map).containsKey('refreshPrompt'), isFalse);
    expect(find.text('已用 42%'), findsWidgets);

    await tester.pumpWidget(const SizedBox.shrink());
    idle.complete({'revision': 1, 'changes': []});
    await tester.pump();
  });
}
