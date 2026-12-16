import 'dart:async';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:openmausbot_flutter/main.dart' show WorkbenchPage;

void main() {
  const channel = MethodChannel('com.openmausbot.android/frontend');
  final calls = <Map>[];
  final delayed = Completer<Map>();
  bool breakNext = false;
  const task = {
    'threadId': 'old',
    'botId': 'b',
    'projectId': 'p',
    'botName': 'Teacher',
    'title': 'Archived result',
    'status': 'failed',
    'historyRef': 'fixture'
  };
  setUp(() {
    calls.clear();
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(channel, (call) async {
      if (call.method != 'mozeWorkbench') return null;
      final a = call.arguments as Map;
      calls.add(a);
      if (a['action'] == 'list') {
        return {
          'tasks': [
            {...task, 'status': 'older', 'title': 'Old'}
          ],
          'bots': [
            {
              'id': 'b',
              'name': 'Teacher',
              'projects': [
                {'id': 'p', 'name': 'Physics'}
              ]
            }
          ],
        };
      }
      if (a['action'] == 'detail') {
        return {
          ...task,
          'events': [],
          'handoffSource': {'origin': 'local'}
        };
      }
      if (a['action'] == 'history') {
        if (a['query'] == 'late') return delayed.future;
        if (a['query'] == 'new') {
          return {
            'tasks': [
              {...task, 'title': 'Fresh'}
            ]
          };
        }
        if (a['status'] == 'failed') {
          return {
            'tasks': [task]
          };
        }
        if (a['cursor'] == null) return {'tasks': [], 'cursor': 'c1'};
        if (a['cursor'] == 'c1') {
          return {
            'tasks': [task],
            'cursor': 'c2'
          };
        }
        if (breakNext) {
          breakNext = false;
          throw PlatformException(code:'offline',message:'Offline');
        }
        return {
          'tasks': [
            task,
            {...task, 'threadId': 'later', 'title': 'Next row'}
          ]
        };
      }
      throw StateError('Unexpected action');
    });
  });
  tearDown(() => TestDefaultBinaryMessengerBinding
      .instance.defaultBinaryMessenger
      .setMockMethodCallHandler(channel, null));
  Future<void> start(WidgetTester tester, {bool project = false}) async {
    tester.view.physicalSize = const Size(360, 780);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    await tester.pumpWidget(MaterialApp(
        home: Scaffold(
            body: WorkbenchPage(
                active: true,
                initialProject: project,
                onChat: (_, __) async {},
                onRoute: (_) async {},
                onTemplate: (_) async {}))));
    await tester.pumpAndSettle();
    if (project) {
      await tester.tap(find.text('Physics').first);
      await tester.pumpAndSettle();
    }
    await tester.tap(find.byKey(const ValueKey('open-task-history')));
    await tester.pumpAndSettle();
  }

  testWidgets(
      'project scope survives empty scans; load more deduplicates and filters reset the cursor',
      (tester) async {
    await start(tester, project: true);
    expect(find.text('Archived result'), findsOneWidget);
    final requests = calls.where((a) => a['action'] == 'history');
    expect(requests.every((a) => a['botId'] == 'b' && a['projectId'] == 'p'),
        isTrue);
    expect(requests.last['cursor'], 'c1');
    await tester.tap(find.text('Search older tasks'));
    await tester.pumpAndSettle();
    expect(find.text('Next row'), findsOneWidget);
    expect(find.text('Archived result'), findsOneWidget);
    await tester.tap(find.text('Failed').first);
    await tester.pumpAndSettle();
    expect(requests.last['cursor'], isNull);
    expect(requests.last['status'], 'failed');
    await tester.tap(find.text('Archived result'));
    await tester.pumpAndSettle();
    expect(calls.firstWhere((a) => a['action'] == 'detail')['historyRef'],
        'fixture');
    expect(find.text('Task details'), findsOneWidget);
    expect(
        calls.every((a) => ['history', 'list', 'detail'].contains(a['action'])),
        isTrue);
    await tester.pumpWidget(const SizedBox());
  });
  testWidgets('third page retry keeps query, earlier results and cursor',(tester)async{
    await start(tester);
    breakNext = true;
    await tester.tap(find.text('Search older tasks'));
    await tester.pumpAndSettle();
    expect(find.text('Archived result'),findsOneWidget);
    await tester.tap(find.text('Retry this page'));
    await tester.pumpAndSettle();
    expect(calls.where((a)=>a['action']=='history').map((a)=>a['cursor']), [null,'c1','c2','c2']);
    expect(find.text('Next row'),findsOneWidget);
    expect(find.text('Archived result'),findsOneWidget);
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('idle host polls metadata, keeps a bounded first page and refreshes upon approval',(tester)async{
    var revision = 'a';
    var lists=0, checks=0;
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger.setMockMethodCallHandler(channel,(call)async{
      final a = call.arguments as Map;
      if(a['action']=='reviewPulse'){checks++;return {'reviewPulse':revision};}
      expect(a['action'],'list');
      lists++;
      return {
        'bots':[{'id':'b','name':'Lab'}], 'tasks':[
          task,if(a['cursor']=='more'){...task,'threadId':'second','title':'Other'}
        ],
        if(a['cursor']==null)'cursor':'more','total':2,'capabilities':{'listPages':1},
        'reviewPulse':revision,
        if(revision=='b')'reviews':[{'botId':'b','threadId':'old','unknown':true}],
      };
    });
    await tester.pumpWidget(MaterialApp(home:Scaffold(body:WorkbenchPage(
      active:true,initialProject:false,onChat:(_,__)async{},onRoute:(_)async{},onTemplate:(_)async{}))));
    await tester.pumpAndSettle();
    for(int i=0;i<188;i++){await tester.pump(const Duration(milliseconds:1600));}
    expect(lists,1);
    expect(checks,greaterThan(180));
    await tester.tap(find.byKey(const ValueKey('more-workbench')));
    await tester.pumpAndSettle();
    expect(find.text('Other'),findsOneWidget);
    expect(find.text('Archived result'),findsOneWidget);
    revision='b';
    await tester.pump(const Duration(milliseconds:1600));
    await tester.pumpAndSettle();
    expect(find.text('Check draft result'),findsOneWidget);
    expect(lists,3);
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('an older response cannot replace the current search',
      (tester) async {
    await start(tester);
    final query = find.byKey(const ValueKey('history-search'));
    await tester.enterText(query, 'late');
    await tester.pump(const Duration(milliseconds: 320));
    await tester.enterText(query, 'new');
    await tester.pump(const Duration(milliseconds: 320));
    await tester.pumpAndSettle();
    delayed.complete({
      'tasks': [task]
    });
    await tester.pumpAndSettle();
    expect(find.text('Fresh'), findsOneWidget);
    expect(find.text('Archived result'), findsNothing);
    await tester.pumpWidget(const SizedBox());
  });
}
