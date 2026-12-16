import 'dart:async';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:openmausbot_flutter/fusion_tile.dart';

typedef Snapshot = Map<String, Object?>;
const rebase = 'Continue editing against latest version';

Future<void> open(
  WidgetTester tester, {
  required Future<void> Function(Snapshot) save,
  required Future<Snapshot> Function() reload,
  VoidCallback? saved,
}) async {
  await tester.pumpWidget(MaterialApp(
    home: Scaffold(
        body: FusionTile(
      supported: true,
      busy: false,
      fusion: const {'revision': 7, 'enabled': true, 'note': 'original'},
      onSave: save,
      onReload: reload,
      onSaved: saved,
    )),
  ));
  await tap(tester, 'Fusion mode');
}

Future<void> tap(WidgetTester tester, String label) async {
  final target = find.text(label);
  await tester.ensureVisible(target);
  await tester.pumpAndSettle();
  await tester.tap(target);
  await tester.pumpAndSettle();
}

void main() {
  testWidgets(
      'local edit retains a concurrent switch change without silently saving',
      (tester) async {
    final writes = <Snapshot>[];
    await open(
      tester,
      save: (value) async {
        writes.add(value);
        if (writes.length == 1) throw PlatformException(code: 'conflict');
      },
      reload: () async => {'revision': 8, 'enabled': false, 'note': 'original'},
    );
    await tester.enterText(find.byType(TextFormField), 'from phone');
    await tap(tester, 'Save');
    expect(tester.widget<FilledButton>(find.byType(FilledButton)).onPressed,
        isNull);
    expect(find.text('Latest saved summary · v8 · Off'), findsOneWidget);
    await tap(tester, rebase);
    expect(writes, hasLength(1));
    expect(tester.widget<Switch>(find.byType(Switch)).value, isFalse);
    await tap(tester, 'Save');
    expect(
        writes.last, {'revision': 8, 'enabled': false, 'note': 'from phone'});
  });

  testWidgets('switch-only edit automatically keeps the other summary',
      (tester) async {
    final writes = <Snapshot>[];
    await open(
      tester,
      save: (value) async {
        writes.add(value);
        if (writes.length == 1) throw PlatformException(code: 'conflict');
      },
      reload: () async => {'revision': 9, 'enabled': true, 'note': 'from Mac'},
    );
    await tester.tap(find.byType(Switch));
    await tap(tester, 'Save');
    await tap(tester, rebase);
    expect(find.text('from Mac'), findsOneWidget);
    await tap(tester, 'Save');
    expect(writes.last, {'revision': 9, 'enabled': false, 'note': 'from Mac'});
  });

  testWidgets(
      'copy, append and recheck after a second remote edit on a narrow screen',
      (tester) async {
    await tester.binding.setSurfaceSize(const Size(360, 680));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    final messenger = tester.binding.defaultBinaryMessenger;
    String? copied;
    messenger.setMockMethodCallHandler(SystemChannels.platform, (call) async {
      if (call.method == 'Clipboard.setData') {
        copied = call.arguments['text'] as String;
      }
      return null;
    });
    addTearDown(() =>
        messenger.setMockMethodCallHandler(SystemChannels.platform, null));
    final writes = <Snapshot>[];
    await open(
      tester,
      save: (value) async {
        writes.add(value);
        if (writes.length < 3) throw PlatformException(code: 'conflict');
      },
      reload: () async => {
        'revision': 7 + writes.length,
        'enabled': writes.length == 1,
        'note': 'remote ${writes.length}',
      },
    );
    await tester.enterText(find.byType(TextFormField), 'draft');
    await tap(tester, 'Save');
    await tap(tester, 'Copy my draft');
    expect(copied, 'draft');
    expect(find.text('Copied'), findsOneWidget);
    await tap(tester, 'Append my draft');
    expect(find.text('remote 1\n\ndraft'), findsOneWidget);
    await tap(tester, 'Save');
    expect(find.text('remote 2'), findsOneWidget);
    expect(find.text('remote 1\n\ndraft'), findsOneWidget);
    await tester.enterText(find.byType(TextFormField), 'reviewed');
    await tap(tester, rebase);
    await tap(tester, 'Save');
    expect(writes.map((w) => w['revision']), [7, 8, 9]);
    expect(writes.last, {'revision': 9, 'enabled': false, 'note': 'reviewed'});
    expect(tester.takeException(), isNull);
  });

  testWidgets('adopting the saved version refreshes without a redundant write',
      (tester) async {
    var writes = 0;
    var refreshes = 0;
    await open(
      tester,
      save: (_) async {
        writes++;
        throw PlatformException(code: 'conflict');
      },
      reload: () async => {'revision': 10, 'enabled': false, 'note': 'saved'},
      saved: () => refreshes++,
    );
    await tester.enterText(find.byType(TextFormField), 'local');
    await tap(tester, 'Save');
    await tap(tester, 'Use saved summary');
    expect(find.text('saved'), findsOneWidget);
    await tap(tester, 'Save');
    expect(writes, 1);
    expect(refreshes, 1);
  });

  testWidgets(
      'lost save acknowledgement checks matching snapshot instead of resubmitting',
      (tester) async {
    var refreshes = 0;
    await open(
      tester,
      save: (_) async => throw PlatformException(code: 'timeout'),
      reload: () async => {'revision': 8, 'enabled': true, 'note': 'draft'},
      saved: () => refreshes++,
    );
    await tester.enterText(find.byType(TextFormField), 'draft');
    await tap(tester, 'Save');
    expect(refreshes, 1);
    expect(find.byType(AlertDialog), findsNothing);
  });

  testWidgets(
      'stale and failed refreshes retain the starting revision and draft',
      (tester) async {
    final writes = <Snapshot>[];
    await open(
      tester,
      save: (value) async {
        writes.add(value);
        if (writes.length < 3) throw PlatformException(code: 'offline');
      },
      reload: () async {
        if (writes.length == 1) throw PlatformException(code: 'offline');
        return {'revision': 5, 'enabled': false, 'note': 'old'};
      },
    );
    await tester.enterText(find.byType(TextFormField), 'draft');
    for (var i = 0; i < 2; i++) {
      await tap(tester, 'Save');
      expect(find.text(rebase), findsNothing);
      expect(find.text('draft'), findsOneWidget);
    }
    await tap(tester, 'Save');
    expect(writes.map((w) => w['revision']), [7, 7, 7]);
    expect(find.byType(AlertDialog), findsNothing);
  });

  testWidgets(
      'UTF-16 limit prevents oversized saves and merges without truncating',
      (tester) async {
    var writes = 0;
    await open(
      tester,
      save: (_) async {
        writes++;
        throw PlatformException(code: 'conflict');
      },
      reload: () async => {'revision': 8, 'enabled': false, 'note': 'saved'},
    );
    final long = '😀' * 1000;
    await tester.enterText(find.byType(TextFormField), '${long}x');
    await tester.pumpAndSettle();
    expect(tester.widget<FilledButton>(find.byType(FilledButton)).onPressed,
        isNull);
    expect(find.text('${long}x'), findsOneWidget);
    await tester.enterText(find.byType(TextFormField), long);
    await tap(tester, 'Save');
    expect(writes, 1);
    expect(find.text('Append my draft'), findsNothing);
    expect(find.text(long), findsOneWidget);
  });

  testWidgets('restore my draft after choosing the other version',
      (tester) async {
    final writes = <Snapshot>[];
    await open(
      tester,
      save: (value) async {
        writes.add(value);
        if (writes.length == 1) throw PlatformException(code: 'conflict');
      },
      reload: () async => {'revision': 8, 'enabled': false, 'note': 'saved'},
    );
    await tester.enterText(find.byType(TextFormField), 'draft');
    await tap(tester, 'Save');
    await tap(tester, 'Use saved summary');
    await tap(tester, 'Restore my draft');
    expect(find.text('draft'), findsOneWidget);
    expect(writes, hasLength(1));
    await tap(tester, 'Save');
    expect(writes.last, {'revision': 8, 'enabled': false, 'note': 'draft'});
  });

  testWidgets('saving locks the editor and back navigation', (tester) async {
    final pending = Completer<void>();
    await open(tester, save: (_) => pending.future, reload: () async => {});
    await tester.enterText(find.byType(TextFormField), 'draft');
    await tester.tap(find.text('Save'));
    await tester.pump();
    await tester.binding.handlePopRoute();
    await tester.pumpAndSettle();
    expect(find.byType(AlertDialog), findsOneWidget);
    expect(tester.widget<TextField>(find.byType(TextField)).readOnly, isTrue);
    pending.complete();
    await tester.pumpAndSettle();
    expect(find.byType(AlertDialog), findsNothing);
  });
}
