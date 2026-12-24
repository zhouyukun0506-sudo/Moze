import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:openmausbot_flutter/widgets/moze_composer_input_island.dart';

void main() {
  testWidgets(
      'composer island keeps quote, attachments, folder and destination in one expandable input surface',
      (tester) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(412, 820);
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    var expanded = false;
    var replyCancelled = 0;
    var folderInspected = 0;
    var folderCleared = 0;
    await tester.pumpWidget(MaterialApp(
      locale: const Locale('zh'),
      supportedLocales: const [Locale('en'), Locale('zh')],
      localizationsDelegates: GlobalMaterialLocalizations.delegates,
      home: Scaffold(
        body: StatefulBuilder(
          builder: (context, setState) => Center(
            child: Padding(
              padding: const EdgeInsets.all(12),
              child: MozeComposerInputIsland(
                destination: '供应商会议助手',
                workspaceLabel: '本机',
                modelLabel: '当前模型',
                expanded: expanded,
                onToggleExpanded: () => setState(() => expanded = !expanded),
                replyPreview: '供应商说周五下午再确认',
                onCancelReply: () => replyCancelled++,
                attachmentCount: 2,
                attachmentStrip: const SizedBox(
                  key: ValueKey('synthetic-attachment-strip'),
                  height: 42,
                  child: Text('report.pdf · quote.pdf'),
                ),
                folderName: '报价材料',
                folderCount: 2,
                folderScope: 'local',
                onInspectFolder: () => folderInspected++,
                onClearFolder: () => folderCleared++,
                goalMode: true,
              ),
            ),
          ),
        ),
      ),
    ));
    await tester.pump();

    expect(find.byKey(const ValueKey('v070-composer-input-island')),
        findsOneWidget);
    expect(
      tester
          .widget<Text>(
              find.byKey(const ValueKey('v070-composer-summary-label')))
          .data,
      contains('引用 1'),
    );
    expect(
      tester
          .widget<Text>(find.byKey(const ValueKey('v070-composer-destination')))
          .data,
      contains('供应商会议助手 · 当前模型'),
    );
    expect(
        find.byKey(const ValueKey('v070-composer-summary-body')), findsNothing);

    await tester
        .tap(find.byKey(const ValueKey('v070-composer-summary-toggle')));
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('v070-composer-summary-body')),
        findsOneWidget);
    expect(find.byKey(const ValueKey('synthetic-attachment-strip')),
        findsOneWidget);
    expect(find.byKey(const ValueKey('v070-composer-quote')), findsOneWidget);
    expect(
        find.byKey(const ValueKey('v070-composer-scope-note')), findsOneWidget);
    expect(find.textContaining('报价材料'), findsWidgets);
    expect(find.textContaining('去向: 本机 · 供应商会议助手'), findsOneWidget);
    expect(tester.takeException(), isNull);

    await tester.tap(find.byKey(const ValueKey('v070-composer-cancel-reply')));
    await tester.pump();
    expect(replyCancelled, 1);

    await tester.tap(find.text('检查'));
    await tester.tap(find.text('移除资料夹'));
    await tester.pump();
    expect(folderInspected, 1);
    expect(folderCleared, 1);
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets(
      'composer island stays readable and actionable at 280dp split view and 200% text',
      (tester) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(280, 620);
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    await tester.pumpWidget(MaterialApp(
      builder: (context, child) => MediaQuery(
        data: MediaQuery.of(context).copyWith(
          textScaler: const TextScaler.linear(2),
        ),
        child: child!,
      ),
      home: Scaffold(
        body: SingleChildScrollView(
          padding: const EdgeInsets.all(8),
          child: MozeComposerInputIsland(
            destination: '一个名称非常长的会议准备助手',
            workspaceLabel: 'Mac 工作区',
            modelLabel: '默认模型',
            expanded: true,
            onToggleExpanded: () {},
            replyPreview: '周五下午三点去 A 楼开会，提前十分钟到，带最新报价单',
            onCancelReply: () {},
            attachmentCount: 3,
            attachmentStrip: const SizedBox(height: 48, child: Text('附件预览')),
            folderName: '共享目录里的报价材料',
            folderCount: 3,
            folderScope: 'mac:studio',
            onInspectFolder: () {},
            onClearFolder: () {},
            followUpMode: 'queue',
          ),
        ),
      ),
    ));
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('v070-composer-summary-body')),
        findsOneWidget);
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(const SizedBox());
  });
}
