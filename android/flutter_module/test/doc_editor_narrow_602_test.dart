import 'dart:async';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:openmausbot_flutter/core/moze_bridge.dart';
import 'package:openmausbot_flutter/features/v060/v060.dart';

class _DocHost {
  String writeStatus = 'saved';
  Completer<void>? writeGate;
  bool failConflict = false;
  final List<MethodCall> calls = <MethodCall>[];
  Map<String, Object?> Function(Map<String, Object?> args)? onExport;

  Future<Object?> onCall(MethodCall call) async {
    calls.add(call);
    final args = call.arguments is Map
        ? Map<String, Object?>.from(call.arguments as Map)
        : <String, Object?>{};
    switch (call.method) {
      case 'readEditableDocs':
        return null;
      case 'writeEditableDocs':
        if (writeGate != null) await writeGate!.future;
        if (failConflict) {
          return {
            'status': 'revision_conflict',
            'diskState': {
              'schemaVersion': 1,
              'docs': [
                {
                  'schemaVersion': 1,
                  'id': 'doc_other',
                  'workspace': args['workspace'],
                  'title': 'Other window copy',
                  'paragraphs': [
                    {'id': 'p_other', 'text': 'Modified elsewhere'}
                  ],
                  'versions': <Object?>[],
                  'createdAtMs': 1,
                  'updatedAtMs': 2,
                }
              ],
            },
          };
        }
        if (writeStatus == 'disk_full') {
          return {'status': 'disk_full', 'error': 'Disk space full'};
        }
        if (writeStatus == 'failed') {
          return {'status': 'failed'};
        }
        return {'status': 'saved', 'revision': 1};
      case 'exportEditableDocument':
        if (onExport != null) return onExport!(args);
        return {
          'ok': true,
          'status': 'exported',
          'fileName': 'synthetic-export.md',
          'path': '/isolated/exports/synthetic-export.md',
        };
      default:
        return null;
    }
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  final messenger =
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
  late _DocHost host;

  setUp(() {
    host = _DocHost();
    MozeEditableDocStore.shared.resetForTest();
    messenger.setMockMethodCallHandler(mozeFrontendChannel, host.onCall);
  });

  tearDown(() {
    messenger.setMockMethodCallHandler(mozeFrontendChannel, null);
    MozeEditableDocStore.shared.resetForTest();
  });

  MozeEditableDoc makeDoc({String title = 'Synthetic narrow split document'}) {
    final store = MozeEditableDocStore.shared;
    final doc = store.createFromSegments(
      workspace: 'local',
      title: title,
      segments: [
        (
          text: 'Synthetic paragraph one body text.',
          source: const MozeSourceRef(
            workspace: 'local',
            threadId: 'thread_synth',
            messageId: 'm1',
            displayTitle: 'Synthetic Chat',
          ),
        ),
        (text: 'Synthetic paragraph two body text.', source: null),
      ],
    );
    return store.docById('local', doc.id)!;
  }

  Widget app({
    required MozeEditableDoc doc,
    required double width,
    double textScale = 1,
    bool zh = false,
    Brightness brightness = Brightness.light,
    bool allCapabilities = true,
    VoidCallback? onCreateBlankDoc,
    void Function(MozeEditableDoc, MozeDocVersion?)? onRemind,
    ValueChanged<MozeEditableDoc>? onContinue,
    VoidCallback? onClose,
  }) {
    return MaterialApp(
      locale: Locale(zh ? 'zh' : 'en'),
      supportedLocales: const [Locale('en'), Locale('zh')],
      localizationsDelegates: GlobalMaterialLocalizations.delegates,
      theme: ThemeData(brightness: brightness),
      home: Scaffold(
        body: MediaQuery(
          data: MediaQueryData(size: Size(width, 760)),
          child: SizedBox(
            width: width,
            height: 760,
            child: Builder(builder: (context) {
              return MediaQuery(
                data: MediaQuery.of(context)
                    .copyWith(textScaler: TextScaler.linear(textScale)),
                child: MozeEditableDocView(
                  store: MozeEditableDocStore.shared,
                  workspaceScope: 'local',
                  docId: doc.id,
                  onClose: onClose ?? () {},
                  onCreateBlankDoc:
                      allCapabilities ? (onCreateBlankDoc ?? () {}) : null,
                  onRemindDocVersion:
                      allCapabilities ? (onRemind ?? (_, __) {}) : null,
                  onContinueOnDevice:
                      allCapabilities ? (onContinue ?? (_) {}) : null,
                ),
              );
            }),
          ),
        ),
      ),
    );
  }

  Future<void> setSize(WidgetTester tester, Size size) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = size;
  }

  Future<void> pumpAt(
    WidgetTester tester,
    Widget widget,
  ) async {
    await tester.pumpWidget(widget);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 50));
  }

  bool hasDirect(WidgetTester tester, String action) =>
      find.byKey(ValueKey('doc-action-$action')).evaluate().isNotEmpty;

  Future<void> openMenu(WidgetTester tester) async {
    await tester.tap(find.byKey(const ValueKey('doc-more-menu')));
    await tester.pumpAndSettle();
  }

  Future<bool> reachableInMenu(WidgetTester tester, String action) async {
    await openMenu(tester);
    final found =
        find.byKey(ValueKey('doc-menu-$action')).evaluate().isNotEmpty;
    // Close without selecting (menu cancel must preserve state).
    await tester.tapAt(const Offset(2, 2));
    await tester.pumpAndSettle();
    return found;
  }

  Future<void> tapAction(
      WidgetTester tester, String action, {required bool zh}) async {
    if (hasDirect(tester, action)) {
      await tester.tap(find.byKey(ValueKey('doc-action-$action')));
      await tester.pumpAndSettle();
      return;
    }
    await openMenu(tester);
    final item = find.byKey(ValueKey('doc-menu-$action'));
    expect(item, findsOneWidget, reason: 'menu item $action');
    // ignore: avoid_print
    await tester.tap(item);
    await tester.pumpAndSettle();
  }

  group('602 items 13-16: document narrow split layout', () {
    testWidgets(
        'matrix widths 280..840, zh/en, 200% text, light/dark, long title: no overflow, every action reachable, 48dp targets',
        (tester) async {
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      const widths = <double>[280, 320, 360, 412, 600, 840];
      const actions = <String>[
        'preview',
        'saveVersion',
        'newBlank',
        'remind',
        'continueDevice',
        'history',
        'export',
      ];
      final summary = <String, Object?>{};
      for (final width in widths) {
        final doc = makeDoc(
            title: 'A deliberately very long synthetic Chinese-English document title that must stay editable in narrow split view');
        for (final zh in [false, true]) {
          for (final scale in [1.0, 2.0]) {
            for (final brightness in [Brightness.light, Brightness.dark]) {
              await setSize(tester, Size(width, 760));
              MozeEditableDocStore.shared.resetForTest();
              final current = makeDoc(
                  title: doc.title);
              await pumpAt(
                  tester,
                  app(
                    doc: current,
                    width: width,
                    textScale: scale,
                    zh: zh,
                    brightness: brightness,
                  ));
              expect(tester.takeException(), isNull,
                  reason: 'overflow/exception at w=$width zh=$zh '
                      'scale=$scale $brightness');
              expect(find.byKey(const ValueKey('doc-back-button')),
                  findsOneWidget);
              expect(find.byKey(const ValueKey('doc-title-field')),
                  findsOneWidget);
              expect(find.byKey(const ValueKey('doc-more-menu')),
                  findsOneWidget);
              final backSize =
                  tester.getSize(find.byKey(const ValueKey('doc-back-button')));
              expect(backSize.width, greaterThanOrEqualTo(48));
              expect(backSize.height, greaterThanOrEqualTo(48));
              final moreSize =
                  tester.getSize(find.byKey(const ValueKey('doc-more-menu')));
              expect(moreSize.width, greaterThanOrEqualTo(48));
              expect(moreSize.height, greaterThanOrEqualTo(48));
              // Title field stays editable and has usable width.
              final titleSize =
                  tester.getSize(find.byKey(const ValueKey('doc-title-field')));
              expect(titleSize.width, greaterThanOrEqualTo(40));
              final reachable = <String>[];
              for (final action in actions) {
                if (hasDirect(tester, action)) {
                  final size = tester.getSize(
                      find.byKey(ValueKey('doc-action-$action')));
                  expect(size.width, greaterThanOrEqualTo(48),
                      reason: '$action target width at $width');
                  expect(size.height, greaterThanOrEqualTo(48),
                      reason: '$action target height at $width');
                  reachable.add(action);
                } else if (await reachableInMenu(tester, action)) {
                  reachable.add(action);
                }
              }
              expect(reachable, actions,
                  reason: 'all available actions must be reachable at '
                      'w=$width zh=$zh scale=$scale');
              if (scale == 1.0 && brightness == Brightness.light) {
                final direct = [
                  for (final a in actions)
                    if (hasDirect(tester, a)) a
                ];
                summary['${width.toInt()}-${zh ? 'zh' : 'en'}'] = direct;
              }
            }
          }
        }
      }
      // ignore: avoid_print
      print('doc-narrow-matrix ${summary.entries.map((e) => '${e.key}=${(e.value as List).join('+')}').join('; ')}');
    });

    testWidgets(
        'narrow 280/360 zh+en: click every available action reaches its dialog/sheet/callback through shared callbacks',
        (tester) async {
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      for (final width in [280.0, 360.0]) {
        for (final zh in [false, true]) {
          await setSize(tester, Size(width, 760));
          MozeEditableDocStore.shared.resetForTest();
          final doc = makeDoc(title: 'Narrow doc ${width.toInt()}');
          var created = 0;
          MozeEditableDoc? remindedDoc;
          MozeEditableDoc? continuedDoc;
          var closed = 0;
          await pumpAt(
              tester,
              app(
                doc: doc,
                width: width,
                zh: zh,
                onCreateBlankDoc: () => created++,
                onRemind: (d, v) => remindedDoc = d,
                onContinue: (d) => continuedDoc = d,
                onClose: () => closed++,
              ));
          // preview toggle (direct or menu) then switch back.
          await tapAction(tester, 'preview', zh: zh);
          expect(
              find.byKey(ValueKey('doc-preview-list-${doc.id}')),
              findsOneWidget,
              reason: 'preview body visible');
          await tapAction(tester, 'preview', zh: zh);
          expect(find.byKey(const ValueKey('doc-editor-list')),
              findsOneWidget);
          // save version dialog -> save named version.
          await tapAction(tester, 'saveVersion', zh: zh);
          expect(
              find.text(zh ? '保存命名版本' : 'Save named version'),
              findsOneWidget);
          await tester.tap(find.widgetWithText(
              FilledButton, zh ? '保存' : 'Save'));
          await tester.pumpAndSettle();
          expect(find.textContaining('v2'), findsWidgets);
          // new blank doc callback.
          await tapAction(tester, 'newBlank', zh: zh);
          expect(created, 1);
          // remind callback.
          await tapAction(tester, 'remind', zh: zh);
          expect(remindedDoc?.id, doc.id);
          // continue callback.
          await tapAction(tester, 'continueDevice', zh: zh);
          expect(continuedDoc?.id, doc.id);
          // history opens a sheet on narrow widths.
          await tapAction(tester, 'history', zh: zh);
          expect(find.byKey(const ValueKey('doc-history-sheet')),
              findsOneWidget);
          await tester.tap(find.byType(CloseButton).last);
          await tester.pumpAndSettle();
          expect(find.byKey(const ValueKey('doc-history-sheet')),
              findsNothing);
          // export dialog -> cancel.
          await tapAction(tester, 'export', zh: zh);
          expect(
              find.text(zh ? '导出文稿（已脱敏）' : 'Export document (redacted)'),
              findsOneWidget);
          await tester.tap(find.text(zh ? '取消' : 'Cancel'));
          await tester.pumpAndSettle();
          // back button calls onClose.
          await tester.tap(find.byKey(const ValueKey('doc-back-button')));
          await tester.pumpAndSettle();
          expect(closed, 1);
          expect(tester.takeException(), isNull);
        }
      }
    });

    testWidgets(
        'export dialog passes open-after-export to the native entry and surfaces same-name conflicts with Save As',
        (tester) async {
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      await setSize(tester, const Size(600, 760));
      final doc = makeDoc(title: 'Synthetic Export');
      await pumpAt(tester, app(doc: doc, width: 600));
      // First attempt: conflict -> error + suggested alternative, no silent overwrite.
      host.onExport = (args) => {
            'ok': false,
            'status': 'file_exists',
            'fileName': 'Synthetic Export.md',
            'suggestedAlternative': 'Synthetic Export (1).md',
          };
      await tapAction(tester, 'export', zh: false);
      expect(find.text('Export document (redacted)'), findsOneWidget);
      await tester.tap(find.byKey(const ValueKey('doc-export-open-after')));
      await tester.pump();
      await tester.tap(find.text('Export file'));
      await tester.pumpAndSettle();
      final firstCall = host.calls.lastWhere(
          (c) => c.method == 'exportEditableDocument');
      expect((firstCall.arguments as Map)['openAfterExport'], isTrue);
      expect(find.textContaining('already exists'), findsOneWidget);
      expect(find.text('Save as Synthetic Export (1).md'), findsOneWidget);
      // Cancel closes the dialog and keeps the draft.
      await tester.tap(find.text('Cancel'));
      await tester.pumpAndSettle();
      expect(find.text('Export document (redacted)'), findsNothing);
      // Save-as succeeds and tells the native side to open/reveal it.
      host.onExport = (args) => {
            'ok': true,
            'status': 'exported',
            'fileName': '${args['suggestedFileName']}',
          };
      await tapAction(tester, 'export', zh: false);
      await tester.tap(find.byKey(const ValueKey('doc-export-open-after')));
      await tester.pump();
      await tester.tap(find.text('Export file'));
      await tester.pumpAndSettle();
      final secondCall = List<MethodCall>.from(host.calls)
          .lastWhere((c) => c.method == 'exportEditableDocument');
      expect((secondCall.arguments as Map)['openAfterExport'], isTrue);
      expect(find.textContaining('Exported'), findsOneWidget);
    });

    testWidgets(
        'optional capabilities missing: new/remind/continue absent from both toolbar and menu; still no overflow at 280',
        (tester) async {
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      await setSize(tester, const Size(280, 760));
      final doc = makeDoc();
      await pumpAt(tester,
          app(doc: doc, width: 280, allCapabilities: false));
      expect(tester.takeException(), isNull);
      for (final action in [
        'newBlank',
        'remind',
        'continueDevice',
      ]) {
        expect(hasDirect(tester, action), isFalse);
        expect(await reachableInMenu(tester, action), isFalse);
      }
      // Remaining core actions are still reachable.
      for (final action in [
        'preview',
        'saveVersion',
        'history',
        'export',
      ]) {
        expect(hasDirect(tester, action) ||
            await reachableInMenu(tester, action), isTrue, reason: action);
      }
    });

    testWidgets(
        'fixed 96 status slot: stable while saving, saved fades then returns width to title, failure stays visible and retryable',
        (tester) async {
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      await setSize(tester, const Size(320, 760));
      final doc = makeDoc(title: 'Status slot doc');
      await pumpAt(tester, app(doc: doc, width: 320));
      await tester.pump(const Duration(milliseconds: 50));
      // Start a save that stays in saving state behind a gate.
      host.writeGate = Completer<void>();
      final body = find.byKey(const ValueKey('doc-body-field'));
      await tester.enterText(body, 'Updated body text for saving state.');
      final titleBeforeSaving =
          tester.getSize(find.byKey(const ValueKey('doc-title-field'))).width;
      // Debounce (900ms) -> editing then saving.
      await tester.pump(const Duration(milliseconds: 950));
      await tester.pump();
      final savingTitleWidth =
          tester.getSize(find.byKey(const ValueKey('doc-title-field'))).width;
      final moreDuringSaving =
          tester.getTopLeft(find.byKey(const ValueKey('doc-more-menu')));
      // While saving, the slot is fixed: title width does not change frame to
      // frame and button positions stay put.
      await tester.pump(const Duration(milliseconds: 50));
      expect(tester.getSize(find.byKey(const ValueKey('doc-title-field'))).width,
          savingTitleWidth);
      expect(tester.getTopLeft(find.byKey(const ValueKey('doc-more-menu'))),
          moreDuringSaving);
      expect(savingTitleWidth, lessThanOrEqualTo(titleBeforeSaving));
      // Complete save -> saved chip appears then fades out.
      host.writeGate!.complete();
      host.writeGate = null;
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 50));
      expect(find.text('Saved'), findsOneWidget);
      final savedTitleWidth =
          tester.getSize(find.byKey(const ValueKey('doc-title-field'))).width;
      await tester.pump(const Duration(milliseconds: 1500));
      await tester.pump(const Duration(milliseconds: 300));
      await tester.pump(const Duration(milliseconds: 50));
      expect(find.text('Saved'), findsNothing);
      final afterFadeTitleWidth =
          tester.getSize(find.byKey(const ValueKey('doc-title-field'))).width;
      expect(afterFadeTitleWidth, greaterThan(savedTitleWidth),
          reason: 'after fade the 96dp slot is returned to the title');
      // Failure stays visible and retryable.
      host.writeStatus = 'disk_full';
      await tester.enterText(body, 'Updated body text that fails to save.');
      await tester.pump(const Duration(milliseconds: 950));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 50));
      expect(find.text('Disk full'), findsOneWidget);
      expect(find.text('Retry save'), findsOneWidget);
      final failedTitleWidth =
          tester.getSize(find.byKey(const ValueKey('doc-title-field'))).width;
      await tester.pump(const Duration(milliseconds: 1600));
      await tester.pump(const Duration(milliseconds: 300));
      expect(find.text('Disk full'), findsOneWidget,
          reason: 'failure status must persist, not fade');
      expect(tester.getSize(find.byKey(const ValueKey('doc-title-field'))).width,
          failedTitleWidth);
      // Retry succeeds.
      host.writeStatus = 'saved';
      await tester.tap(find.text('Retry save'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 50));
      expect(find.text('Saved'), findsOneWidget);
      expect(find.text('Disk full'), findsNothing);
    });

    testWidgets(
        'title composition, body cursor, named version and scroll offset survive expand/collapse/rotate and menu cancel; Escape closes preview/history/back on Mac',
        (tester) async {
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      await setSize(tester, const Size(600, 760));
      final doc = makeDoc(title: 'Preserve state doc');
      // Many paragraphs so the editor body scrolls.
      final longBody = [
        for (var i = 1; i <= 30; i++) 'Paragraph $i with enough text for scroll offset.'
      ].join('\n\n');
      await pumpAt(tester, app(doc: doc, width: 600));
      final body = find.byKey(const ValueKey('doc-body-field'));
      await tester.enterText(body, longBody);
      await tester.pump(const Duration(milliseconds: 950));
      await tester.pump(const Duration(milliseconds: 50));
      // Save a named version (v2) via dialog.
      await tapAction(tester, 'saveVersion', zh: false);
      await tester.tap(find.widgetWithText(FilledButton, 'Save'));
      await tester.pumpAndSettle();
      // Put cursor inside body text and scroll editor list.
      final bodyField = tester.widget<TextField>(body);
      bodyField.controller!.selection =
          const TextSelection.collapsed(offset: 42);
      final listFinder = find.byKey(const ValueKey('doc-editor-list'));
      await tester.drag(listFinder, const Offset(0, -180));
      await tester.pump(const Duration(milliseconds: 100));
      final scrollBefore = tester
          .widget<ListView>(listFinder)
          .controller!
          .offset;
      expect(scrollBefore, greaterThan(0));
      // Title edit + Chinese pinyin composition.
      final titleField = find.byKey(const ValueKey('doc-title-field'));
      await tester.tap(titleField);
      await tester.pump();
      tester.testTextInput.updateEditingValue(const TextEditingValue(
        text: 'ni',
        selection: TextSelection.collapsed(offset: 2),
        composing: TextRange(start: 0, end: 2),
      ));
      await tester.pump();
      // Expand -> collapse -> rotate (different widths).
      await setSize(tester, const Size(840, 500));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 50));
      await setSize(tester, const Size(320, 760));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 50));
      await setSize(tester, const Size(412, 760));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 50));
      final titleAfter = tester.widget<TextField>(titleField).controller!;
      expect(titleAfter.value.composing.isValid &&
          !titleAfter.value.composing.isCollapsed, isTrue,
          reason: 'pinyin composition preserved across layout changes');
      final bodyAfter = tester.widget<TextField>(body).controller!;
      expect(bodyAfter.text, contains('Paragraph 30'));
      expect(bodyAfter.selection.baseOffset, 42);
      expect(
          MozeEditableDocStore.shared
              .docById('local', doc.id)!
              .versions
              .any((v) => v.label == 'v2'),
          isTrue,
          reason: 'named version saved through the toolbar dialog survives');
      await tapAction(tester, 'history', zh: false);
      expect(find.byKey(const ValueKey('doc-history-sheet')), findsOneWidget);
      expect(find.text('v2'), findsWidgets);
      await tester.tap(find.byType(CloseButton).last);
      await tester.pumpAndSettle();
      // Body scroll state retained across layout changes.
      expect(
          tester
              .widget<ListView>(find.byKey(const ValueKey('doc-editor-list')))
              .controller!
              .offset,
          closeTo(scrollBefore, 0.5));
      // Open and cancel the More menu: state unchanged.
      await openMenu(tester);
      await tester.sendKeyEvent(LogicalKeyboardKey.escape);
      await tester.pumpAndSettle();
      expect(tester.widget<TextField>(titleField).controller!.value.text, 'ni');
      // Escape closes preview first, then root calls onClose.
      var closed = 0;
      MozeEditableDocStore.shared.resetForTest();
      final doc2 = makeDoc(title: 'Escape doc');
      await setSize(tester, const Size(840, 760));
      await pumpAt(tester,
          app(doc: doc2, width: 840, onClose: () => closed++));
      await tapAction(tester, 'preview', zh: false);
      expect(find.byKey(ValueKey('doc-preview-list-${doc2.id}')),
          findsOneWidget);
      await tester.sendKeyEvent(LogicalKeyboardKey.escape);
      await tester.pumpAndSettle();
      expect(find.byKey(const ValueKey('doc-editor-list')), findsOneWidget);
      expect(closed, 0);
      // Wide history side panel, Escape closes history first.
      await tapAction(tester, 'history', zh: false);
      expect(find.byType(CloseButton), findsNothing);
      expect(find.text('v1'), findsWidgets,
          reason: 'wide panel shows version history inline');
      await tester.sendKeyEvent(LogicalKeyboardKey.escape);
      await tester.pumpAndSettle();
      expect(find.text('v1'), findsNothing,
          reason: 'Escape closes the inline history panel first');
      expect(closed, 0);
      await tester.sendKeyEvent(LogicalKeyboardKey.escape);
      await tester.pumpAndSettle();
      expect(closed, 1);
      expect(tester.takeException(), isNull);
    });
  });
}
