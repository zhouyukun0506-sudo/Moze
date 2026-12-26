import 'dart:async';
import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:openmausbot_flutter/remote_desktop_page.dart';

const _desktopVideoEvents =
    EventChannel('com.openmausbot.android/frontend/desktop-video-events');

void main() {
  const channel = MethodChannel('com.openmausbot.android/frontend');
  const streamChannel =
      EventChannel('com.openmausbot.android/frontend/desktop-stream');
  // A valid 1x1 transparent PNG: enough for the codec used by RawImage.
  final png = Uint8List.fromList(base64Decode(
      'iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR4nGP4z8DwHwAFAAH/iZk9HQAAAABJRU5ErkJggg=='));

  tearDown(() {
    final messenger =
        TestWidgetsFlutterBinding.ensureInitialized().defaultBinaryMessenger;
    messenger.setMockMethodCallHandler(channel, null);
    messenger.setMockStreamHandler(streamChannel, null);
    messenger.setMockStreamHandler(_desktopVideoEvents, null);
  });

  testWidgets('manual desktop never substitutes another Mac or opens one implicitly',
      (tester) async {
    final a = <String, Object?>{'id': 'a', 'label': 'Office', 'online': true};
    final b = <String, Object?>{'id': 'b', 'label': 'Study', 'online': true};
    await tester.pumpWidget(const MaterialApp(home: Scaffold(body: SizedBox())));
    final context = tester.element(find.byType(Scaffold));
    const selected = {'mode': 'mac', 'id': 'a'};
    expect(await chooseDesktopTarget(context, selected, [b, a]), same(a));
    expect(await chooseDesktopTarget(context, selected, [b]), isNull);
    expect(await chooseDesktopTarget(context, selected, [b, {...a, 'online': false}]), isNull);
    expect(await chooseDesktopTarget(context, null, [b]), isNull);
    expect(await chooseDesktopTarget(context, const {'mode':'local'}, [b], displayedId:'a'), isNull);
    expect(await chooseDesktopTarget(context, const {'mode':'local'}, [a], displayedId:'a'), same(a));
    expect(await chooseDesktopTarget(context, selected, [b, a], displayedId:'b'), isNull);
    expect(await chooseDesktopTarget(context, selected, [b, a], displayedId:'a'), same(a));
    final pick = chooseDesktopTarget(context, const {'mode': 'local'}, [b, a]);
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('remote-pick-a')));
    await tester.pumpAndSettle();
    expect(await pick, same(a));
    await tester.pumpWidget(const SizedBox());
  });

  for (final size in [const Size(320,640),const Size(390,844),const Size(844,390)]) {
    for (final scale in [1.0, 2.0]) {
      testWidgets('reachable keyboard and fit at $size x$scale', (t) async {
        t.view.devicePixelRatio=1;
        t.view.physicalSize=size;
        addTearDown(t.view.resetPhysicalSize);
        addTearDown(t.view.resetDevicePixelRatio);
        final m=t.binding.defaultBinaryMessenger;
        late MockStreamHandlerEventSink video;
        var focus=0;
        m.setMockStreamHandler(_desktopVideoEvents,MockStreamHandler.inline(onListen:(_,s){video=s;}));
        m.setMockMethodCallHandler(channel,(c)async{
          if(c.method=='getComputerDesktopInfo') return {'running':true,'screenRecording':true,'accessibility':true};
          if(c.method=='startDesktopVideo') return {'textureId':12};
          if(c.method=='getComputerDesktopWindows') return {'activeWindowId':0,'windows':[
            {'appName':'Safari','windowId':2},{'appName':'Safari','windowId':3}]};
          if(c.method=='focusComputerDesktopWindow') {focus++;return {'ok':true};}
          if(c.method=='sendComputerDesktopInput') return {'ok':true,'applied':1,'editor':{'mode':'legacy'}};
          return null;
        });
        await t.pumpWidget(MaterialApp(builder:(c,w)=>MediaQuery(data:MediaQuery.of(c).copyWith(
          textScaler:TextScaler.linear(scale)),child:w!),home:const RemoteDesktopPage(computer:{
            'id':'fixture','label':'Mac with an extremely long label for accessibility testing'})));
        await t.pump();
        void render(int i) => video.success({'textureId':12,'rendered':1,'seq':i,'width':1280,'height':832});
        render(1);await t.pump();
        Finder key(String id)=>find.byKey(ValueKey(id));
        final surface=key('mac-desktop-surface');
        final height=t.getSize(surface).height;
        expect(height,greaterThanOrEqualTo(size.height-96));
        expect(key('remote-upload'),findsNothing); await t.tap(find.byKey(const ValueKey('remote-windows'))); await t.pump();
        for(final name in ['remote-mode','right-click','drag-lock-toggle','remote-local-fit','remote-touch','remote-upload','remote-shortcuts','remote-fit-phone','remote-keyboard-toggle']){
          expect(key(name).hitTestable(),findsOneWidget);
          expect(t.getSize(key(name)).shortestSide,greaterThanOrEqualTo(48));
        }
        await t.tap(key('remote-keyboard-toggle'));await t.pump();await t.pump();
        expect(key('mac-desktop-keyboard'),findsOneWidget);
        expect(t.widget<TextField>(key('mac-desktop-keyboard')).focusNode!.hasFocus,isTrue);
        t.view.viewInsets=FakeViewPadding(bottom: size.height<400?215:280);
        await t.pump();await t.pump();
        expect(key('remote-return-to-screen').hitTestable(),findsOneWidget);
        await t.tap(key('remote-return-to-screen'));t.view.resetViewInsets();await t.pump();
        expect(t.getSize(surface).height,height);
        var sample = 1;
        await t.tap(find.byKey(const ValueKey('remote-windows'))); await t.pump();
        for(final mode in ['fill','actual','fit']){
          await t.tap(key('remote-local-fit'));await t.pumpAndSettle();
          expect(key('resize-mac-window'),findsNothing);
          await t.tap(key('fit-$mode')); await t.pumpAndSettle();
          render(++sample);
          await t.pump();
          if (mode=='actual') expect(t.getSize(key('mac-desktop-texture')).width,1280);
          if (mode=='fit') expect(t.getSize(key('mac-desktop-texture')).width,lessThanOrEqualTo(size.width));
        }
        expect(focus,0);
        await t.tap(key('remote-shortcuts'));await t.pump();
        expect(key('shortcut-copy').hitTestable(),findsOneWidget);
        await t.pumpWidget(const SizedBox());
      });
    }
  }

  testWidgets('privacy pause stops the viewer, discards the texture and requires a fresh frame',
      (t) async {
    debugDefaultTargetPlatformOverride = TargetPlatform.android;
    addTearDown(() => debugDefaultTargetPlatformOverride = null);
    final m = t.binding.defaultBinaryMessenger;
    late MockStreamHandlerEventSink video;
    var starts = 0, stops = 0, inputs = 0, pauseCalls = 0, resumeCalls = 0;
    m.setMockStreamHandler(_desktopVideoEvents,
        MockStreamHandler.inline(onListen: (_, sink) { video = sink; }));
    m.setMockMethodCallHandler(channel, (call) async {
      switch (call.method) {
        case 'getComputerDesktopInfo':
          return {'running': true, 'screenRecording': true, 'accessibility': true};
        case 'startDesktopVideo':
          return {'textureId': ++starts};
        case 'stopDesktopVideo':
          stops++;
        case 'pausePhoneCollaboration':
          pauseCalls++;
          expect(call.arguments, isEmpty);
          return {'paused': true, 'manualClosed': true, 'activeCount': 0};
        case 'resumePhoneCollaboration':
          resumeCalls++;
          return null;
        case 'sendComputerDesktopInput':
          if (((call.arguments as Map)['events'] as List).first['type'] == 'mouse') inputs++;
          return {'ok': true, 'applied': 1};
      }
      return null;
    });
    await t.pumpWidget(const MaterialApp(
        home: RemoteDesktopPage(computer: {'id': 'fixture'})));
    await t.pump();
    video.success({'textureId': 1, 'rendered': 1, 'width': 1280, 'height': 832, 'seq': 1});
    await t.pump();
    await t.tap(find.byKey(const ValueKey('remote-privacy-mask')));
    await t.pump();
    expect(stops, 1);
    expect(pauseCalls, 1);
    expect(find.byKey(const ValueKey('mac-desktop-texture')), findsNothing);
    expect(find.byKey(const ValueKey('right-click')), findsNothing);
    t.binding.handleAppLifecycleStateChanged(AppLifecycleState.paused);
    t.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    await t.pump();
    expect(starts, 1);
    await t.tap(find.byKey(const ValueKey('remote-privacy-resume')));
    await t.pump();
    expect(starts, 2);
    expect(resumeCalls, 0);
    await t.tap(find.byKey(const ValueKey('right-click')));
    await t.pump();
    expect(inputs, 0);
    video.success({'textureId': 2, 'rendered': 1, 'seq': 1});
    await t.pump();
    await t.tap(find.byKey(const ValueKey('right-click')));
    await t.pump();
    expect(inputs, 1);
    await t.pumpWidget(const SizedBox());
  });

  testWidgets('stationary samples stay usable, silence and previous texture stay locked; video recovers', (t)async{
    final m=t.binding.defaultBinaryMessenger;
    late MockStreamHandlerEventSink video;
    var starts=0, inputs=0;
    m.setMockStreamHandler(_desktopVideoEvents,MockStreamHandler.inline(onListen:(_,s){video=s;}));
    m.setMockStreamHandler(streamChannel,MockStreamHandler.inline(onListen:(_,s){}));
    m.setMockMethodCallHandler(channel,(c)async{
      if(c.method=='getComputerDesktopInfo') return {'running':true,'screenRecording':true,'accessibility':true};
      if(c.method=='startDesktopVideo') return {'textureId':++starts};
      if(c.method=='sendComputerDesktopInput'){
        if(((c.arguments as Map)['events'] as List).first['type']=='mouse') inputs++;
        return {'ok':true,'applied':1};
      }
      return null;
    });
    await t.pumpWidget(const MaterialApp(home:RemoteDesktopPage(computer:{'id':'fixture'})));
    await t.pump();
    final stale=find.byKey(const ValueKey('mac-desktop-stale'));
    final right=find.byKey(const ValueKey('right-click'));
      for(var seq=1;seq<=80;seq++){
      video.success({'textureId':1,'rendered':1,'seq':seq});
      await t.pump();await t.pump(const Duration(milliseconds:750));
      expect(stale,findsNothing);
    }
    expect(starts,1);
    video.success({'textureId':1,'seq':80,'rendered':1});
    await t.pump(const Duration(milliseconds:3600));
    expect(stale,findsOneWidget);
    await t.tap(right);await t.pump();expect(inputs,0);
    await t.pump(const Duration(milliseconds:1100));
    await t.tap(find.byKey(const ValueKey('remote-status-expand'))); await t.pump();
    expect(find.textContaining('MJPEG'),findsOneWidget);
    await t.pump(const Duration(milliseconds:3100));await t.pump();
    expect(starts,2);
    video.success({'textureId':1,'seq':81,'rendered':1});
    await t.pump();await t.tap(right);await t.pump();expect(inputs,0);
    video.success({'textureId':2,'seq':1,'rendered':1});
    await t.pump();expect(stale,findsNothing);
    await t.tap(right);await t.pump();expect(inputs,1);
    video.error(code:'computer_offline');await t.pump();
    expect(find.byKey(const ValueKey('remote-retry-video')).hitTestable(),findsOneWidget);
    await t.tap(find.byKey(const ValueKey('remote-retry-video')));await t.pump();
    expect(starts,3);
    await t.pumpWidget(const SizedBox());
  });

  testWidgets('legacy JPEG generation accepts 9000 to 1 to 2 only after genuine advance', (t)async{
    final m=t.binding.defaultBinaryMessenger;
    late MockStreamHandlerEventSink jpeg;
    m.setMockStreamHandler(_desktopVideoEvents,MockStreamHandler.inline(onListen:(_,s)=>s.error(code:'stream_unsupported')));
    m.setMockStreamHandler(streamChannel,MockStreamHandler.inline(onListen:(_,s){jpeg=s;}));
    m.setMockMethodCallHandler(channel,(c)async{
      if(c.method=='getComputerDesktopInfo') return {'running':true,'screenRecording':true,'accessibility':true};
      return null;
    });
    await t.pumpWidget(const MaterialApp(home:RemoteDesktopPage(computer:{'id':'fixture'})));
    await t.pump();
    Future<void> emit(int seq)async{
      jpeg.success({'bytes':png,'sequence':seq});
      await t.pump();
      await t.runAsync(()=>Future<void>.delayed(const Duration(milliseconds:80)));await t.pump();
    }
    final stale=find.byKey(const ValueKey('mac-desktop-stale'));
    await emit(8999);await emit(9000);
    expect(find.byKey(const ValueKey('mac-desktop-frame')),findsOneWidget);
    t.binding.handleAppLifecycleStateChanged(AppLifecycleState.paused);
    await t.pump(const Duration(seconds: 26));
    t.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);await t.pump();
    await emit(1);await emit(1);expect(stale,findsOneWidget);
    await emit(2);expect(stale,findsNothing);
    await t.pumpWidget(const SizedBox());
  });

  for (final hasFrame in [false, true]) {
    testWidgets('H.264 falls back after ${hasFrame ? "stalled video" : "init without output"}',
        (tester) async {
      final messenger = tester.binding.defaultBinaryMessenger;
      late MockStreamHandlerEventSink sink;
      var stops = 0;
      var polls = 0;
      messenger.setMockStreamHandler(_desktopVideoEvents,
          MockStreamHandler.inline(onListen: (_, events) { sink = events; }));
      messenger.setMockStreamHandler(streamChannel, MockStreamHandler.inline(
          onListen: (_, events) => events.error(code: 'stream_unsupported')));
      messenger.setMockMethodCallHandler(channel, (call) async {
        if (call.method == 'getComputerDesktopInfo') {
          return {'running': true, 'screenRecording': true, 'accessibility': true,
            'width': 1280, 'height': 832};
        }
        if (call.method == 'startDesktopVideo') return {'textureId': 12};
        if (call.method == 'stopDesktopVideo') stops++;
        if (call.method == 'getComputerDesktopFrame') polls++;
        return null;
      });
      await tester.pumpWidget(const MaterialApp(
        home: RemoteDesktopPage(computer: {'id': 'test', 'label': 'Mac'})));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 2500));
      sink.success({
        'textureId': 12, 'fps': 30, 'outputs': 15, 'rendered': hasFrame ? 15 : 0,
      });
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 2200));
      expect(stops, hasFrame ? 0 : 1);
      if (hasFrame) {
        sink.success({'textureId': 12, 'fps': 0, 'rendered': 0});
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 2500));
      }
      await tester.pump();
      expect(stops, 1);
      expect(polls, greaterThan(0));
      await tester.pumpWidget(const SizedBox());
    });
  }

  testWidgets('input requires a rendered frame from this texture and stops before fallback',
      (tester) async {
    final messenger = tester.binding.defaultBinaryMessenger;
    late MockStreamHandlerEventSink video;
    final sent = <Map>[];
    messenger.setMockStreamHandler(_desktopVideoEvents,
        MockStreamHandler.inline(onListen: (_, sink) { video = sink; }));
    messenger.setMockMethodCallHandler(channel, (call) async {
      if (call.method == 'getComputerDesktopInfo') {
        return {'running': true, 'screenRecording': true, 'accessibility': true};
      }
      if (call.method == 'startDesktopVideo') return {'textureId': 7};
      if (call.method == 'sendComputerDesktopInput') {
        final batch = (call.arguments as Map)['events'] as List;
        sent.addAll(batch.cast<Map>());
        return {'ok': true, 'applied': batch.length};
      }
      return null;
    });
    await tester.pumpWidget(const MaterialApp(
        home: RemoteDesktopPage(computer: {'id': 'test'})));
    await tester.pump();
    final stale = find.byKey(const ValueKey('mac-desktop-stale'));
    final drag = find.byKey(const ValueKey('drag-lock-toggle'));
    final surface = find.byKey(const ValueKey('mac-desktop-surface'));
    video.success({'textureId': 7, 'fps': 30, 'outputs': 15});
    video.success({'textureId': 5, 'rendered': 1});
    await tester.pump();
    expect(stale, findsOneWidget);
    await tester.tap(drag);
    final gesture = await tester.startGesture(tester.getCenter(surface));
    await tester.pump();
    expect(sent, isEmpty);

    video.success({'textureId': 7, 'seq': 42, 'rendered': 1,
      'receivedAt': DateTime.now().millisecondsSinceEpoch - 4000});
    await tester.pump();
    expect(stale, findsOneWidget);
    // A real first picture may have no rate sample yet.
    video.success({'textureId': 7, 'rendered': 1, 'fps': 0, 'firstRenderMs': 110,
      'width': 1280, 'height': 832});
    await tester.pump();
    await gesture.up();
    await tester.pump();
    expect(stale, findsNothing);
    expect(sent.where((event) => event['type'] == 'mouse'), isEmpty);
    video.success({'textureId': 7, 'rendered': 15, 'fps': 30, 'renderIntervalMs': 33.3});
    await tester.pump();
    await tester.tap(find.byKey(const ValueKey('remote-status-expand'))); await tester.pump();
    await tester.tap(find.byKey(const ValueKey('remote-status-collapse')));
    await tester.pump();
    await tester.tap(find.byKey(const ValueKey('remote-status-expand')));
    await tester.pump();
    expect(find.textContaining('Frame interval 33.3ms'), findsOneWidget);
    expect(find.textContaining('H.264 · 30fps'), findsOneWidget);
    expect(find.textContaining('Mac'), findsWidgets);
    expect(tester.getSize(drag).height, greaterThanOrEqualTo(48));
    await tester.tap(drag);
    await tester.pump();
    expect(sent.last['action'], 'down');
    await tester.pump(const Duration(milliseconds: 3501));
    expect(stale, findsOneWidget);
    expect(sent.last['action'], 'up');
    sent.clear();
    await tester.tap(drag);
    await tester.tap(surface);
    await tester.tap(find.byTooltip('Keyboard'));
    await tester.pump(const Duration(milliseconds: 310));
    expect(sent, isEmpty);

    video.success({'textureId': 7, 'rendered': 4, 'fps': 8});
    await tester.pump();
    expect(stale, findsNothing);
    video.success({'textureId': 7, 'rendered': 0, 'fps': 0});
    await tester.pump();
    expect(stale, findsOneWidget);
    expect(find.textContaining('H.264 · 0fps'), findsOneWidget);
    video.error(code: 'computer_revoked', message: 'Test pairing revoked');
    await tester.pump();
    expect(find.text('Test pairing revoked'), findsOneWidget);
    expect(find.byKey(const ValueKey('mac-desktop-texture')), findsNothing);
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('MJPEG close and cached JPEG polls stay gated until a fresh decode',
      (tester) async {
    final messenger = tester.binding.defaultBinaryMessenger;
    late MockStreamHandlerEventSink stream;
    var seq = 1;
    var ageMs = 0;
    var polls = 0;
    final sent = <Map>[];
    messenger.setMockStreamHandler(_desktopVideoEvents, MockStreamHandler.inline(
        onListen: (_, sink) => sink.error(code: 'stream_unsupported')));
    messenger.setMockStreamHandler(streamChannel,
        MockStreamHandler.inline(onListen: (_, sink) { stream = sink; }));
    messenger.setMockMethodCallHandler(channel, (call) async {
      if (call.method == 'getComputerDesktopInfo') {
        return {'running': true, 'screenRecording': true, 'accessibility': true};
      }
      if (call.method == 'getComputerDesktopFrame') {
        polls++;
        return {'bytes': png, 'sequence': seq, 'hostAgeMs': ageMs};
      }
      if (call.method == 'sendComputerDesktopInput') {
        final batch = (call.arguments as Map)['events'] as List;
        sent.addAll(batch.cast<Map>());
        return {'ok': true, 'applied': batch.length};
      }
      return null;
    });
    await tester.pumpWidget(const MaterialApp(
        home: RemoteDesktopPage(computer: {'id': 'test'})));
    await tester.pump();
    final stale = find.byKey(const ValueKey('mac-desktop-stale'));
    final drag = find.byKey(const ValueKey('drag-lock-toggle'));
    Future<void> waitForDecode() async {
      for (var i = 0; i < 40; i++) {
        await tester.pump(const Duration(milliseconds: 60));
        await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 25)));
        await tester.pump();
        if (find.byKey(const ValueKey('mac-desktop-frame')).evaluate().isNotEmpty &&
            stale.evaluate().isEmpty) {
          return;
        }
      }
      fail('A fresh JPEG was not displayed');
    }
    // Stale initial cache, even with a valid image and never-seen sequence.
    stream.success({'bytes': png, 'sequence': 1, 'hostAgeMs': 4100});
    await tester.pump(const Duration(milliseconds: 120));
    await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 60)));
    await tester.pump();
    await tester.tap(drag);
    expect(sent, isEmpty);
    expect(find.byKey(const ValueKey('mac-desktop-frame')), findsNothing);
    stream.success({'bytes': png, 'sequence': 1, 'hostAgeMs': 30});
    await waitForDecode();
    await tester.tap(drag);
    await tester.pump();
    expect(sent.last['action'], 'down');
    await messenger.handlePlatformMessage(streamChannel.name, null, null);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 240));
    expect(polls, greaterThan(0));
    expect(sent.last['action'], 'up');
    expect(stale, findsOneWidget);
    seq++;
    ageMs = 2000;
    await waitForDecode();
    await tester.tap(drag);
    await tester.pump();
    expect(sent.last['action'], 'down');
    // The outgoing frame was already 2s old. It only has 1s left to live.
    await tester.pump(const Duration(milliseconds: 1100));
    expect(sent.last['action'], 'up');
    expect(stale, findsOneWidget);
    sent.clear();
    await tester.tap(drag);
    await tester.pump(const Duration(milliseconds: 300));
    expect(sent, isEmpty);
    seq++;
    ageMs = 0;
    await waitForDecode();
    await tester.tap(drag);
    await tester.pump();
    expect(sent.last['action'], 'down');
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('embedded desktop renders a frame and the virtual mouse sends input',
      (tester) async {
    final calls = <MethodCall>[];
    var mockCursorShape = 'arrow';
    var seq = 0;
    bool allowSync = false;
    tester.binding.defaultBinaryMessenger.setMockStreamHandler(
      streamChannel,
      MockStreamHandler.inline(
        onListen: (arguments, events) {
          events.error(code: 'stream_unsupported');
        },
      ),
    );
    tester.binding.defaultBinaryMessenger.setMockStreamHandler(
      _desktopVideoEvents,
      MockStreamHandler.inline(
        onListen: (arguments, events) {
          events.error(code: 'stream_unsupported');
        },
      ),
    );
    tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(channel,
        (call) async {
      calls.add(call);
      return switch (call.method) {
        'getComputerDesktopInfo' => {
            'ok': true,
            'running': true,
            'screenRecording': true,
            'accessibility': true,
            'width': 1280,
            'height': 832,
          },
        'getComputerDesktopWindows' => {
            'ok': true,
            'activeWindowId': 0,
            'windows': [
              {
                'windowId': 42,
                'pid': 777,
                'appName': 'Cursor',
                'bundleId': 'com.todesktop.230313mzl4w4u92',
                'title': 'main.dart',
                'width': 1200,
                'height': 800,
                'onScreen': true,
              }
            ],
          },
        'focusComputerDesktopWindow' => {'ok': true, 'activeWindowId': 42},
        'getComputerDesktopFrame' => {
            'bytes': png,
            'width': 1280,
            'height': 832,
            'sequence': ++seq,
            'at': 0,
          },
        'sendComputerDesktopInput' => () {
            final evs = (call.arguments as Map?)?['events'] as List? ?? [];
            if (allowSync && evs.first['type'] == 'openEditor') {
              return {'ok': true, 'applied': 1, 'editor': {
                'mode': 'sync', 'app': 'Fixture', 'target': 'fixture-target',
                'text': '你好世界', 'start': 1, 'count': 1,
              }};
            }
            if (evs.any((e) => e is Map && e['type'] == 'mouse')) {
              mockCursorShape = 'resizeEW';
            }
            return {
              'ok': true,
              'applied': evs.length,
              'cursor': mockCursorShape,
            };
          }(),
        _ => null,
      };
    });

    await tester.pumpWidget(MaterialApp(
      home: RemoteDesktopPage(computer: const {'id': 'paired-1', 'label': 'Moze Mac'}),
    ));
    for (var i = 0; i < 6; i++) {
      await tester.pump(const Duration(milliseconds: 450));
    }
    await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 80)));
    await tester.pump();
    expect(find.byKey(const ValueKey('mac-desktop-frame')), findsOneWidget);
    expect(find.text('Mouse'), findsOneWidget);
    expect(find.text('Right'), findsOneWidget);
    expect(find.byKey(const ValueKey('drag-lock-toggle')), findsOneWidget);
    await tester.tap(find.byKey(const ValueKey('remote-status-expand'))); await tester.pump();
    await tester.tap(find.byKey(const ValueKey('remote-status-collapse')));
    await tester.pump();
    await tester.tap(find.byKey(const ValueKey('remote-status-expand')));
    await tester.pump();
    expect(find.byKey(const ValueKey('cursor-style-pill')), findsOneWidget);
    expect(find.byKey(const ValueKey('remote-cursor-windows-arrow')), findsOneWidget);

    final surface = find.byKey(const ValueKey('mac-desktop-surface'));
    expect(surface, findsOneWidget);
    final center = tester.getCenter(surface);
    // Drag: moves the virtual pointer without pressing a button.
    final gesture = await tester.startGesture(center);
    await gesture.moveBy(const Offset(24, 16));
    await gesture.up();
    for (var i = 0; i < 5; i++) {
      await tester.pump(const Duration(milliseconds: 60));
    }
    // Tap: a single click at the virtual pointer.
    await tester.tapAt(center);
    for (var i = 0; i < 5; i++) {
      await tester.pump(const Duration(milliseconds: 60));
    }
    final inputCalls = calls
        .where((call) => call.method == 'sendComputerDesktopInput')
        .toList();
    expect(inputCalls, isNotEmpty);
    final events = inputCalls
        .expand((call) =>
            ((call.arguments as Map)['events'] as List).cast<Map>())
        .toList();
    expect(
        events.any((event) =>
            event['type'] == 'mouse' && event['action'] == 'move'),
        isTrue);
    expect(
        events.any((event) =>
            event['type'] == 'mouse' && event['action'] == 'click'),
        isTrue);
    expect(find.byKey(const ValueKey('remote-cursor-windows-resizeEW')),
        findsOneWidget);

    // Switch cursor style to macOS Classic (Black) -> sends cursorConfig showHostCursor: false
    await tester.tap(find.byKey(const ValueKey('cursor-style-pill')));
    await tester.pumpAndSettle();
    await tester.tap(find.text('macOS Classic (Black)'));
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('remote-cursor-macos-resizeEW')),
        findsOneWidget);

    // Drag-Lock toggle sends mouse down -> move becomes drag -> toggle off sends up
    await tester.tap(find.byKey(const ValueKey('drag-lock-toggle')));
    await tester.pump(const Duration(milliseconds: 60));
    final dragG = await tester.startGesture(center);
    await dragG.moveBy(const Offset(36, 0));
    await dragG.up();
    await tester.pump(const Duration(milliseconds: 60));
    await tester.tap(find.byKey(const ValueKey('drag-lock-toggle')));
    await tester.pump(const Duration(milliseconds: 60));
    final dragEvents = calls
        .where((call) => call.method == 'sendComputerDesktopInput')
        .expand((call) =>
            ((call.arguments as Map)['events'] as List).cast<Map>())
        .toList();
    expect(
        dragEvents.any((e) => e['type'] == 'mouse' && e['action'] == 'down'),
        isTrue);
    expect(
        dragEvents.any((e) => e['type'] == 'mouse' && e['action'] == 'drag'),
        isTrue);
    expect(
        dragEvents.any((e) => e['type'] == 'mouse' && e['action'] == 'up'),
        isTrue);

    expect(find.text('Ultra 2.5K · target 60fps'), findsOneWidget);
    await tester.tap(find.text('Ultra 2.5K · target 60fps'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 120));
    await tester.pump(const Duration(milliseconds: 120));
    await tester.pump(const Duration(milliseconds: 120));
    expect(find.text('HD 1080p · target 60fps'), findsOneWidget);
    final frameWidths = calls
        .where((call) => call.method == 'getComputerDesktopFrame')
        .map((call) => (call.arguments as Map)['maxWidth'])
        .toList();
    expect(frameWidths, contains(1920));

    for (var i = 0; i < 40 &&
        find.byKey(const ValueKey('mac-desktop-stale')).evaluate().isNotEmpty; i++) {
      await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 25)));
      await tester.pump(const Duration(milliseconds: 50));
    }
    await tester.tap(find.byKey(const ValueKey('remote-windows'))); await tester.pump();
    expect(find.byKey(const ValueKey('remote-upload')).hitTestable(), findsOneWidget);
    await tester.pump();
    expect(find.text('Cursor'), findsOneWidget);
    await tester.tap(find.text('Cursor'));
    await tester.pump(const Duration(milliseconds: 120));
    final focused = calls.lastWhere((call) => call.method == 'focusComputerDesktopWindow');
    expect((focused.arguments as Map)['fitAspect'], isPositive);

    for (var i = 0; i < 4; i++) {
      await tester.pump(const Duration(milliseconds: 100));
      await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 40)));
    }
    await tester.pump();
    expect(find.byKey(const ValueKey('remote-upload')).hitTestable(), findsOneWidget);
    await tester.pump();
    expect(find.text('Shortcuts'), findsOneWidget);
    await tester.tap(find.text('Shortcuts'));
    await tester.pump(const Duration(milliseconds: 80));

    expect(find.text('Copy'), findsOneWidget);
    await tester.tap(find.text('Copy'));
    await tester.pump(const Duration(milliseconds: 80));
    final shortcutEvents = calls
        .where((call) => call.method == 'sendComputerDesktopInput')
        .expand((call) =>
            ((call.arguments as Map)['events'] as List).cast<Map>())
        .toList();
    expect(
      shortcutEvents.any((event) =>
          event['type'] == 'key' &&
          event['key'] == 'c' &&
          (event['modifiers'] as List?)?.contains('cmd') == true),
      isTrue,
    );

    tester.view.physicalSize = const Size(390, 800);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    await tester.pump();
    await tester.tap(find.byKey(const ValueKey('remote-windows'))); await tester.pump();
    expect(find.byTooltip('Upload to Mac'), findsOneWidget);
    await tester.tap(find.byTooltip('Keyboard'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 150));
    final field = find.byKey(const ValueKey('mac-desktop-keyboard'));
    await tester.showKeyboard(field);
    await tester.enterText(field, '文字');
    await tester.pump(const Duration(milliseconds: 30));
    tester.testTextInput.updateEditingValue(TextEditingValue.empty);
    await tester.pump(const Duration(milliseconds: 50));
    final typing = calls.where((c) => c.method == 'sendComputerDesktopInput')
        .expand((c) => ((c.arguments as Map)['events'] as List).cast<Map>())
        .where((e) => e['type'] == 'text' || e['key'] == 'backspace');
    expect(typing.toList(), [
      {'type': 'text', 'text': '文字'},
      {'type': 'key', 'key': 'backspace'},
    ]);

    await tester.tap(find.byKey(const ValueKey('remote-return-to-screen')));
    await tester.pump();
    allowSync = true;
    await tester.tap(surface);
    await tester.pump(const Duration(milliseconds: 250));
    await tester.pump();
    await tester.pump();
    final sync = find.byKey(const ValueKey('mac-synced-editor'));
    expect(sync, findsOneWidget);
    expect(tester.widget<TextField>(sync).controller!.selection,
        const TextSelection(baseOffset: 1, extentOffset: 2));
    await tester.enterText(sync, '你世界');
    await tester.pump(const Duration(milliseconds: 100));
    await tester.pump();
    final changes = calls.where((c) => c.method == 'sendComputerDesktopInput')
        .expand((c) => ((c.arguments as Map)['events'] as List).cast<Map>())
        .where((e) => e['type'] == 'edit');
    expect(changes.single, {'type':'edit','target':'fixture-target','seq':1,
      'from':1,'length':1,'insert':'','start':3,'count':0});
    await tester.tap(find.text('Live'));
    await tester.pump();
    expect(field, findsOneWidget);
    await tester.pump();
    await tester.showKeyboard(field);
    await tester.enterText(field, 'A');
    await tester.pump(const Duration(milliseconds: 50));
    expect(typing.last['seq'], 2);
    expect(typing.last['target'], 'fixture-target');

    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('unreadable Mac text opens guarded live input without replacing its text',
      (tester) async {
    final m = tester.binding.defaultBinaryMessenger;
    late MockStreamHandlerEventSink video;
    final input = <Map>[];
    m.setMockStreamHandler(_desktopVideoEvents,
        MockStreamHandler.inline(onListen: (_, sink) { video = sink; }));
    m.setMockMethodCallHandler(channel, (call) async {
      switch (call.method) {
        case 'getComputerDesktopInfo':
          return {'running': true, 'screenRecording': true, 'accessibility': true};
        case 'startDesktopVideo':
          return {'textureId': 17};
        case 'sendComputerDesktopInput':
          final batch = ((call.arguments as Map)['events'] as List).cast<Map>();
          input.addAll(batch);
          if (batch.first['type'] == 'openEditor') {
            return {'ok': true, 'applied': 1, 'editor': {
              'mode': 'live', 'reason': 'text_unavailable',
              'target': 'current-field', 'app': 'Fixture',
            }};
          }
          return {'ok': true, 'applied': batch.length};
      }
      return null;
    });
    await tester.pumpWidget(const MaterialApp(
      home: RemoteDesktopPage(computer: {'id': 'paired-fixture'}),
    ));
    await tester.pump();
    video.success({'textureId': 17, 'rendered': 1, 'seq': 1, 'width': 1280, 'height': 832});
    await tester.pump();
    await tester.tap(find.byKey(const ValueKey('mac-desktop-surface')));
    await tester.pump(const Duration(milliseconds: 250));
    await tester.pump();
    final live = find.byKey(const ValueKey('mac-desktop-keyboard'));
    expect(live, findsOneWidget);
    expect(find.textContaining('Existing Mac text'), findsOneWidget);
    expect(find.byKey(const ValueKey('mac-synced-editor')), findsNothing);
    expect(input.any((event) => event['type'] == 'openEditor' && event['auto'] == true), isTrue);
    await tester.showKeyboard(live);
    await tester.enterText(live, '新输入');
    await tester.pump(const Duration(milliseconds: 60));
    expect(input.where((event) => event['type'] == 'text').last,
        {'type': 'text', 'text': '新输入', 'target': 'current-field', 'seq': 1});
    expect(input.where((event) => event['type'] == 'edit'), isEmpty);
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('active drag lock releases mouse up when app pauses or disposes',
      (tester) async {
    final sentEvents = <Map>[];
    var seq = 0;
    tester.binding.defaultBinaryMessenger.setMockStreamHandler(
      streamChannel,
      MockStreamHandler.inline(
        onListen: (arguments, events) {
          events.error(code: 'stream_unsupported');
        },
      ),
    );
    tester.binding.defaultBinaryMessenger.setMockStreamHandler(
      _desktopVideoEvents,
      MockStreamHandler.inline(
        onListen: (arguments, events) {
          events.error(code: 'stream_unsupported');
        },
      ),
    );
    tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(channel,
        (call) async {
      if (call.method == 'getComputerDesktopInfo') {
        return {
          'ok': true,
          'running': true,
          'screenRecording': true,
          'accessibility': true,
          'width': 1280,
          'height': 832,
        };
      }
      if (call.method == 'getComputerDesktopWindows') {
        return {'ok': true, 'activeWindowId': 0, 'windows': const []};
      }
      if (call.method == 'getComputerDesktopFrame') {
        return {'bytes': png, 'width': 1280, 'height': 832, 'sequence': ++seq, 'at': 0};
      }
      if (call.method == 'sendComputerDesktopInput') {
        final evs = (call.arguments as Map?)?['events'] as List? ?? [];
        sentEvents.addAll(evs.cast<Map>());
        return {'ok': true, 'applied': evs.length, 'cursor': 'arrow'};
      }
      return null;
    });

    await tester.pumpWidget(MaterialApp(
      home: RemoteDesktopPage(
          computer: const {'id': 'paired-1', 'label': 'Moze Mac'}),
    ));
    for (var i = 0; i < 6; i++) {
      await tester.pump(const Duration(milliseconds: 450));
    }

    // A paused session retains its last image. Wait for a newly decoded frame
    // before tapping, just as the UI blocks input during reconnection.
    final frame = find.byKey(const ValueKey('mac-desktop-frame'));
    Future<void> waitForFrame({Object? previous}) async {
      for (var i = 0; i < 80; i++) {
        await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 25)));
        await tester.pump(const Duration(milliseconds: 25));
        if (frame.evaluate().isNotEmpty && tester.widget<RawImage>(frame).image != previous) return;
      }
      fail('Remote desktop did not decode a fresh frame');
    }
    await waitForFrame();
    final firstImage = tester.widget<RawImage>(frame).image;
    await tester.tap(find.byKey(const ValueKey('drag-lock-toggle')));
    await tester.pump(const Duration(milliseconds: 60));
    expect(
        sentEvents.any((e) => e['type'] == 'mouse' && e['action'] == 'down'),
        isTrue);

    sentEvents.clear();
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.paused);
    await tester.pump(const Duration(milliseconds: 60));
    expect(
        sentEvents.any((e) => e['type'] == 'mouse' && e['action'] == 'up'),
        isTrue);

    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    await tester.pump(const Duration(milliseconds: 60));
    sentEvents.clear();
    await waitForFrame(previous: firstImage);
    await tester.tap(find.byKey(const ValueKey('drag-lock-toggle')));
    await tester.pump(const Duration(milliseconds: 60));
    expect(
        sentEvents.any((e) => e['type'] == 'mouse' && e['action'] == 'down'),
        isTrue);
    sentEvents.clear();
    await tester.pumpWidget(const SizedBox());
    await tester.pump(const Duration(milliseconds: 60));
    expect(
        sentEvents.any((e) => e['type'] == 'mouse' && e['action'] == 'up'),
        isTrue);
  });

  testWidgets('Android edge swipe guard ignores <24dp edge and Navigator pops back cleanly',
      (tester) async {
    debugDefaultTargetPlatformOverride = TargetPlatform.android;
    addTearDown(() => debugDefaultTargetPlatformOverride = null);

    final sentEvents = <Map>[];
    tester.binding.defaultBinaryMessenger.setMockStreamHandler(
      streamChannel,
      MockStreamHandler.inline(
        onListen: (arguments, events) {
          events.error(code: 'stream_unsupported');
        },
      ),
    );
    tester.binding.defaultBinaryMessenger.setMockStreamHandler(
      _desktopVideoEvents,
      MockStreamHandler.inline(
        onListen: (arguments, events) {
          events.error(code: 'stream_unsupported');
        },
      ),
    );
    tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(channel,
        (call) async {
      if (call.method == 'getComputerDesktopInfo') {
        return {
          'ok': true,
          'running': true,
          'screenRecording': true,
          'accessibility': true,
          'width': 1280,
          'height': 832,
        };
      }
      if (call.method == 'getComputerDesktopWindows') {
        return {'ok': true, 'activeWindowId': 0, 'windows': const []};
      }
      if (call.method == 'getComputerDesktopFrame') {
        return {'bytes': png, 'width': 1280, 'height': 832, 'sequence': 1, 'at': 0};
      }
      if (call.method == 'sendComputerDesktopInput') {
        final evs = (call.arguments as Map?)?['events'] as List? ?? [];
        sentEvents.addAll(evs.cast<Map>());
        return {'ok': true, 'applied': evs.length, 'cursor': 'arrow'};
      }
      return null;
    });

    await tester.pumpWidget(MaterialApp(
      home: Builder(
        builder: (context) => Scaffold(
          body: TextButton(
            onPressed: () => Navigator.of(context).push(MaterialPageRoute<void>(
              builder: (_) => const RemoteDesktopPage(
                computer: {'id': 'paired-1', 'label': 'Moze Mac'},
              ),
            )),
            child: const Text('Open Remote'),
          ),
        ),
      ),
    ));

    await tester.tap(find.text('Open Remote'));
    for (var i = 0; i < 6; i++) {
      await tester.pump(const Duration(milliseconds: 450));
    }
    expect(find.byType(RemoteDesktopPage), findsOneWidget);

    sentEvents.clear();
    final surface = find.byKey(const ValueKey('mac-desktop-surface'));
    final rect = tester.getRect(surface);
    final edgeSwipe = await tester.startGesture(Offset(rect.left + 6, rect.center.dy));
    await edgeSwipe.moveBy(const Offset(40, 0));
    await edgeSwipe.up();
    await tester.pump(const Duration(milliseconds: 60));
    expect(sentEvents, isEmpty);

    final rightSwipe = await tester.startGesture(Offset(rect.right - 6, rect.center.dy));
    await rightSwipe.moveBy(const Offset(-50, 0));
    await rightSwipe.cancel();
    final interrupted = await tester.startGesture(rect.center);
    await interrupted.cancel();
    await tester.pump(const Duration(milliseconds: 300));
    expect(sentEvents, isEmpty);

    await tester.binding.handlePopRoute();
    await tester.pumpAndSettle();
    expect(find.byType(RemoteDesktopPage), findsNothing);
    expect(find.text('Open Remote'), findsOneWidget);
  });

  testWidgets('picture stays live while control is off; toolbar separates status and re-check keeps the stream',
      (tester) async {
    final host = _FakeHost(
        info: const {
          'running': true,
          'screenRecording': true,
          'accessibility': false,
          'controlAvailable': false,
        });
    host.install(tester.binding);
    await tester.pumpWidget(const MaterialApp(
        home: RemoteDesktopPage(computer: {'id': 'fixture', 'label': 'Mac'})));
    await tester.pump();
    expect(host.starts, 1);
    host.frame(seq: 1);
    await tester.pump();
    expect(find.byKey(const ValueKey('mac-desktop-texture')), findsOneWidget);
    expect(find.text('Mac needs two macOS permissions'), findsNothing);
    await tester.tap(find.byKey(const ValueKey('remote-status-expand'))); await tester.pump();
    expect(
        tester
            .widget<Text>(find.byKey(const ValueKey('remote-picture-status')))
            .data,
        contains('Live'));
    expect(
        tester
            .widget<Text>(find.byKey(const ValueKey('remote-control-status')))
            .data,
        contains('Mac accessibility off'));
    expect(
        tester
            .widget<Text>(find.byKey(const ValueKey('remote-last-confirmed')))
            .data,
        contains('None yet'));
    expect(find.byKey(const ValueKey('remote-control-blocked')), findsOneWidget);
    final hint = tester
        .widget<Text>(find.byKey(const ValueKey('remote-control-restore-hint')))
        .data!;
    expect(hint, contains('System Settings'));
    expect(hint, contains('Accessibility'));
    expect(hint, contains('Moze'));

    // Input is disabled immediately while the picture keeps streaming.
    for (final key in [
      'right-click',
      'drag-lock-toggle',
      'remote-keyboard-toggle',
    ]) {
      await tester.tap(find.byKey(ValueKey(key)));
      await tester.pump();
    }
    await tester.tap(find.byKey(const ValueKey('remote-shortcuts')));
    await tester.pump();
    await tester.tap(find.byKey(const ValueKey('shortcut-copy')));
    await tester.pump();
    await tester.tap(find.byKey(const ValueKey('mac-desktop-surface')));
    await tester.pump(const Duration(milliseconds: 250));
    expect(host.actionEvents(), isEmpty);
    expect(find.byKey(const ValueKey('mac-desktop-keyboard')), findsNothing);

    // Permission restored on the Mac: re-check updates control without restarting video.
    host.info = const {
      'running': true,
      'screenRecording': true,
      'accessibility': true,
      'controlAvailable': true,
    };
    await tester.tap(find.byKey(const ValueKey('remote-control-check')));
    await tester.pump();
    await tester.pump();
    expect(host.starts, 1);
    await tester.tap(find.byKey(const ValueKey('remote-status-expand'))); await tester.pump();
    expect(
        tester
            .widget<Text>(find.byKey(const ValueKey('remote-control-status')))
            .data,
        contains('Available'));
    expect(find.byKey(const ValueKey('remote-control-blocked')), findsNothing);
    await _letNoticePass(tester, host);
    await tester.tap(find.byKey(const ValueKey('right-click')));
    await tester.pump();
    expect(
        host.actionEvents().where((event) =>
            event['type'] == 'mouse' && event['action'] == 'click'),
        hasLength(1));
    expect(
        tester
            .widget<Text>(find.byKey(const ValueKey('remote-last-confirmed')))
            .data,
        isNot(contains('None yet')));
    await tester.pumpWidget(const SizedBox());
    await tester.pump(const Duration(seconds: 2));
  });

  testWidgets('revoked control during live video disables input at once and keeps the picture',
      (tester) async {
    final host = _FakeHost();
    host.install(tester.binding);
    host.inputHandler = (events, args) async {
      throw PlatformException(
          code: 'computer_permission',
          message:
              'browser control is off for this device — enable it in Remote access settings on the host computer');
    };
    await tester.pumpWidget(const MaterialApp(
        home: RemoteDesktopPage(computer: {'id': 'fixture', 'label': 'Mac'})));
    await tester.pump();
    host.frame(seq: 1);
    await tester.pump();
    await tester.tap(find.byKey(const ValueKey('right-click')));
    await tester.pump();
    await tester.pump();
    expect(find.byKey(const ValueKey('mac-desktop-texture')), findsOneWidget);
    expect(find.text('The Mac did not grant this'), findsNothing);
    await tester.tap(find.byKey(const ValueKey('remote-status-expand'))); await tester.pump();
    expect(
        tester
            .widget<Text>(find.byKey(const ValueKey('remote-control-status')))
            .data,
        contains('Permission revoked'));
    expect(
        tester
            .widget<Text>(find.byKey(const ValueKey('remote-control-restore-hint')))
            .data,
        contains('Remote access'));
    expect(
        tester
            .widget<Text>(find.byKey(const ValueKey('remote-last-confirmed')))
            .data,
        contains('None yet'));
    host.reset();
    await tester.tap(find.byKey(const ValueKey('right-click')));
    await tester.pump();
    await tester.tap(find.byKey(const ValueKey('drag-lock-toggle')));
    await tester.pump();
    expect(host.inputCalls, isEmpty);
    expect(host.starts, 1);
    await tester.pumpWidget(const SizedBox());
    await tester.pump(const Duration(seconds: 2));
  });

  testWidgets('partial, empty, timeout and exception input results give feedback without replay',
      (tester) async {
    final host = _FakeHost();
    host.install(tester.binding);
    Completer<Map<String, Object?>>? heldDown;
    host.inputHandler = (events, args) async {
      if (events.first['type'] == 'mouse' && events.first['action'] == 'down') {
        heldDown = Completer<Map<String, Object?>>();
        return heldDown!.future;
      }
      if (events.any((e) => e['action'] == 'drag')) {
        return {'ok': true, 'applied': 1};
      }
      return {'ok': true, 'applied': events.length};
    };
    await tester.pumpWidget(const MaterialApp(
        home: RemoteDesktopPage(computer: {'id': 'fixture', 'label': 'Mac'})));
    await tester.pump();
    host.frame(seq: 1);
    await tester.pump();
    await tester.tap(find.byKey(const ValueKey('drag-lock-toggle')));
    await tester.pump();
    expect(heldDown, isNotNull);
    final surface = find.byKey(const ValueKey('mac-desktop-surface'));
    final gesture = await tester.startGesture(tester.getCenter(surface));
    await gesture.moveBy(const Offset(12, 0));
    await gesture.moveBy(const Offset(12, 0));
    heldDown!.complete({'ok': true, 'applied': 1});
    await tester.pump(const Duration(milliseconds: 30));
    await tester.pump();
    expect(find.textContaining('Only 1 of 2 input actions were confirmed'),
        findsOneWidget);
    final dragSent = host
        .actionEvents()
        .where((e) => e['type'] == 'mouse' && e['action'] == 'drag')
        .length;
    expect(dragSent, 2);
    await tester.pump(const Duration(milliseconds: 500));
    expect(
        host
            .actionEvents()
            .where((e) => e['type'] == 'mouse' && e['action'] == 'drag')
            .length,
        dragSent);
    await _letNoticePass(tester, host);
    await tester.tap(find.byKey(const ValueKey('drag-lock-toggle')));
    await tester.pump();
    await gesture.up();
    await tester.pump(const Duration(milliseconds: 30));

    // Empty response: unconfirmed notice, no automatic replay.
    host.reset();
    host.inputHandler = (events, args) async => null;
    await tester.tap(find.byKey(const ValueKey('right-click')));
    await tester.pump();
    await tester.pump();
    expect(find.textContaining('Input not confirmed'), findsOneWidget);
    var clicks = host
        .actionEvents()
        .where((e) => e['type'] == 'mouse' && e['action'] == 'click')
        .length;
    expect(clicks, 1);
    await tester.pump(const Duration(milliseconds: 600));
    expect(
        host
            .actionEvents()
            .where((e) => e['type'] == 'mouse' && e['action'] == 'click')
            .length,
        clicks);
    await _letNoticePass(tester, host);

    // Timeout: reported, never replayed.
    host.reset();
    host.inputHandler = (events, args) async =>
        throw TimeoutException('no answer');
    await tester.tap(find.byKey(const ValueKey('right-click')));
    await tester.pump();
    await tester.pump();
    expect(find.textContaining('Input timed out'), findsOneWidget);
    clicks = host
        .actionEvents()
        .where((e) => e['type'] == 'mouse' && e['action'] == 'click')
        .length;
    expect(clicks, 1);
    // Rate limit: a different failure within the notice window is not shown.
    host.inputHandler = (events, args) async =>
        throw PlatformException(code: 'computer_offline', message: 'offline');
    final surfaceCenter = tester.getCenter(
        find.byKey(const ValueKey('mac-desktop-surface')));
    await tester.tapAt(surfaceCenter);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 300));
    expect(find.textContaining('Input timed out'), findsOneWidget);
    expect(find.textContaining('Input not sent'), findsNothing);
    expect(
        host
            .actionEvents()
            .where((e) => e['type'] == 'mouse' && e['action'] == 'click')
            .length,
        2);
    await _letNoticePass(tester, host);

    // PlatformException on a shortcut (copy) is reported too and not replayed.
    host.reset();
    host.inputHandler = (events, args) async =>
        throw PlatformException(code: 'computer_offline', message: 'offline');
    await tester.tap(find.byKey(const ValueKey('remote-shortcuts')));
    await tester.pump();
    await tester.tap(find.byKey(const ValueKey('shortcut-copy')));
    await tester.pump();
    await tester.pump();
    expect(find.textContaining('Input not sent'), findsOneWidget);
    final keySent = host
        .actionEvents()
        .where((e) => e['type'] == 'key' && e['key'] == 'c')
        .length;
    expect(keySent, 1);
    await tester.pump(const Duration(milliseconds: 600));
    expect(
        host
            .actionEvents()
            .where((e) => e['type'] == 'key' && e['key'] == 'c')
            .length,
        keySent);
    await tester.pumpWidget(const SizedBox());
    await tester.pump(const Duration(seconds: 2));
  });

  testWidgets('stale response arriving after reconnect is fenced and cannot block new input',
      (tester) async {
    final host = _FakeHost();
    host.install(tester.binding);
    final firstClick = Completer<Map<String, Object?>>();
    final secondClick = Completer<Map<String, Object?>>();
    var clicks = 0;
    host.inputHandler = (events, args) {
      if (events.any((e) => e['type'] == 'mouse')) {
        clicks++;
        return clicks == 1 ? firstClick.future : secondClick.future;
      }
      return Future.value({'ok': true, 'applied': events.length});
    };
    await tester.pumpWidget(const MaterialApp(
        home: RemoteDesktopPage(computer: {'id': 'fixture', 'label': 'Mac'})));
    await tester.pump();
    host.frame(seq: 1);
    await tester.pump();
    await tester.tap(find.byKey(const ValueKey('right-click')));
    await tester.pump();
    expect(clicks, 1);
    // Background/lock interrupts the in-flight request.
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.hidden);
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.paused);
    await tester.pump();
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.hidden);
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    await tester.pump();
    await tester.pump();
    await tester.pump();
    host.frame(seq: 1);
    await tester.pump();
    // A new session registers and sends even though the old response is pending.
    await tester.tap(find.byKey(const ValueKey('right-click')));
    await tester.pump();
    expect(clicks, 2);
    secondClick.complete({'ok': true, 'applied': 1, 'cursor': 'notAllowed'});
    await tester.pump();
    expect(find.byKey(const ValueKey('remote-cursor-windows-notAllowed')),
        findsOneWidget);
    await tester.tap(find.byKey(const ValueKey('remote-status-expand'))); await tester.pump();
    final confirmedBefore = tester
        .widget<Text>(find.byKey(const ValueKey('remote-last-confirmed')))
        .data;
    // Old response arrives late and out of order: ignored completely.
    firstClick.complete({'ok': false, 'applied': 0, 'cursor': 'pointer'});
    await tester.pump();
    expect(find.byKey(const ValueKey('remote-cursor-windows-notAllowed')),
        findsOneWidget);
    expect(find.textContaining('Input not confirmed'), findsNothing);
    expect(
        tester
            .widget<Text>(find.byKey(const ValueKey('remote-last-confirmed')))
            .data,
        isNot(contains('None yet')));
    expect(confirmedBefore, isNotNull);
    final sessions = host.allEvents
        .where((e) => e['type'] == 'control')
        .map((e) => e['session'])
        .toSet();
    expect(sessions.length, greaterThanOrEqualTo(2));
    await tester.pumpWidget(const SizedBox());
    await tester.pump(const Duration(seconds: 2));
  });

  testWidgets('short background switch keeps H.264 stream alive without stopping',
      (tester) async {
    final messenger = tester.binding.defaultBinaryMessenger;
    late MockStreamHandlerEventSink video;
    var starts = 0;
    var stops = 0;
    messenger.setMockStreamHandler(_desktopVideoEvents,
        MockStreamHandler.inline(onListen: (_, sink) { video = sink; }));
    messenger.setMockStreamHandler(streamChannel,
        MockStreamHandler.inline(onListen: (_, sink) {}));
    messenger.setMockMethodCallHandler(channel, (call) async {
      if (call.method == 'getComputerDesktopInfo') {
        return {'running': true, 'screenRecording': true, 'accessibility': true};
      }
      if (call.method == 'startDesktopVideo') return {'textureId': ++starts};
      if (call.method == 'stopDesktopVideo') {
        stops++;
        return null;
      }
      return null;
    });
    await tester.pumpWidget(const MaterialApp(
        home: RemoteDesktopPage(computer: {'id': 'fixture', 'label': 'Mac'})));
    await tester.pump();
    video.success({'textureId': 1, 'rendered': 1, 'width': 1280, 'height': 832, 'seq': 1});
    await tester.pump();
    expect(starts, 1);
    expect(stops, 0);

    // Transient inactive / short background (< 25s) must keep the live stream intact.
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.hidden);
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.paused);
    await tester.pump(const Duration(seconds: 3));
    expect(stops, 0);

    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    await tester.pump();
    expect(stops, 0);
    expect(starts, 1);
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('rotation and device switch release held input and fence the old Mac',
      (tester) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(400, 800);
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    final host = _FakeHost();
    host.install(tester.binding);
    final oldClick = Completer<Map<String, Object?>>();
    var clickCount = 0;
    host.inputHandler = (events, args) {
      if (events.any(
          (e) => e['type'] == 'mouse' && e['action'] == 'click')) {
        clickCount++;
        if (clickCount == 1) return oldClick.future;
        return Future.value({'ok': true, 'applied': events.length});
      }
      return Future.value({'ok': true, 'applied': events.length});
    };
    await tester.pumpWidget(const MaterialApp(
        home: RemoteDesktopPage(
            computer: {'id': 'mac-A', 'label': 'Mac A'})));
    await tester.pump();
    await tester.pump();
    host.frame(seq: 1);
    await tester.pump();
    await tester.tap(find.byKey(const ValueKey('drag-lock-toggle')));
    await tester.pump();
    expect(
        host.actionEvents().any(
            (e) => e['type'] == 'mouse' && e['action'] == 'down'),
        isTrue);
    // Rotation releases the active drag and sends a release fence.
    final beforeRotation = host.inputCalls.length;
    tester.view.physicalSize = const Size(800, 400);
    await tester.pump();
    await tester.pump();
    final rotatedEvents = host.inputCalls
        .skip(beforeRotation)
        .expand((c) => (c['events'] as List).cast<Map<String, Object?>>())
        .toList();
    expect(rotatedEvents.any((e) => e['type'] == 'release'), isTrue);
    expect(
        rotatedEvents
            .where((e) => e['type'] == 'mouse')
            .last['action'],
        'up');
    expect(
        rotatedEvents.any(
            (e) => e['type'] == 'mouse' && e['action'] == 'down'),
        isFalse);

    // Start an input on Mac A that will answer after switching to Mac B.
    tester.view.physicalSize = const Size(400, 800);
    await tester.pump();
    await tester.pump();
    host.frame(seq: 2);
    await tester.pump();
    await tester.tap(find.byKey(const ValueKey('right-click')));
    await tester.pump();
    expect(clickCount, 1);
    host.inputCalls.clear();

    await tester.pumpWidget(const MaterialApp(
        home: RemoteDesktopPage(
            computer: {'id': 'mac-B', 'label': 'Mac B'})));
    await tester.pump();
    final releasedToOld = host.inputCalls
        .where((c) => c['id'] == 'mac-A')
        .expand((c) => (c['events'] as List).cast<Map<String, Object?>>())
        .toList();
    expect(releasedToOld.any((e) => e['type'] == 'release'), isTrue);
    expect(
        host.inputCalls.any((c) => c['id'] == 'mac-B'), isFalse);

    // Mac B needs its own fresh frame before input is accepted.
    await tester.tap(find.byKey(const ValueKey('right-click')));
    await tester.pump();
    expect(host.inputCalls.where((c) => c['id'] == 'mac-B'), isEmpty);
    host.frame(seq: 1);
    await tester.pump();
    await tester.tap(find.byKey(const ValueKey('right-click')));
    await tester.pump();
    final toB = host.inputCalls
        .where((c) => c['id'] == 'mac-B')
        .expand((c) => (c['events'] as List).cast<Map<String, Object?>>())
        .toList();
    expect(
        toB.where((e) =>
            e['type'] == 'mouse' &&
            e['action'] == 'click' &&
            e['button'] == 'right'),
        hasLength(1));
    expect(
        host.actionEvents().where((e) => e['type'] == 'mouse' && e['action'] == 'down'),
        isEmpty);
    // The old Mac response arriving late must not affect Mac B's screen.
    oldClick.complete({'ok': false, 'applied': 0});
    await tester.pump();
    expect(find.textContaining('Input not confirmed'), findsNothing);
    await tester.pumpWidget(const SizedBox());
    await tester.pump(const Duration(seconds: 2));
  });
}

class _FakeHost {
  _FakeHost({Map<String, Object?>? info})
      : info = info ??
            const {
              'running': true,
              'screenRecording': true,
              'accessibility': true,
              'controlAvailable': true,
            };
  Map<String, Object?> info;
  final inputCalls = <Map<String, Object?>>[];
  Future<Object?> Function(List<Map<String, Object?>> events, Map args)?
      inputHandler;
  int starts = 0;
  int frameSeq = 0;
  late MockStreamHandlerEventSink video;
  static const _channel = MethodChannel('com.openmausbot.android/frontend');
  static const _videoEvents =
      EventChannel('com.openmausbot.android/frontend/desktop-video-events');
  static const _stream =
      EventChannel('com.openmausbot.android/frontend/desktop-stream');

  void install(TestWidgetsFlutterBinding binding) {
    final messenger = binding.defaultBinaryMessenger;
    messenger.setMockStreamHandler(
        _stream,
        MockStreamHandler.inline(onListen: (_, sink) {
          sink.error(code: 'stream_unsupported');
        }));
    messenger.setMockStreamHandler(
        _videoEvents,
        MockStreamHandler.inline(onListen: (_, sink) {
          video = sink;
        }));
    messenger.setMockMethodCallHandler(_channel, (call) async {
      switch (call.method) {
        case 'getComputerDesktopInfo':
          return info;
        case 'startDesktopVideo':
          return {'textureId': ++starts};
        case 'stopDesktopVideo':
          return null;
        case 'getComputerDesktopWindows':
          return {'activeWindowId': 0, 'windows': const []};
        case 'focusComputerDesktopWindow':
          return {'ok': true};
        case 'sendComputerDesktopInput':
          final args = Map<String, Object?>.from(call.arguments as Map);
          final events = (args['events'] as List? ?? const [])
              .map((e) => Map<String, Object?>.from(e as Map))
              .toList();
          inputCalls.add({'id': args['id'], 'events': events});
          if (events.every(
              (e) => e['type'] == 'control' || e['type'] == 'release')) {
            return {'ok': true, 'applied': 0};
          }
          if (inputHandler != null) return inputHandler!(events, args);
          return {'ok': true, 'applied': events.length};
      }
      return null;
    });
  }

  void frame({int? seq}) {
    final next = seq ?? ++frameSeq;
    if (next > frameSeq) frameSeq = next;
    video.success({
      'textureId': starts,
      'rendered': 1,
      'seq': next,
      'width': 1280,
      'height': 832,
      'fps': 30,
    });
  }

  List<Map<String, Object?>> get allEvents => inputCalls
      .expand((call) => (call['events'] as List).cast<Map<String, Object?>>())
      .toList();

  List<Map<String, Object?>> actionEvents() => allEvents
      .where((e) => e['type'] != 'control' && e['type'] != 'release' && e['type'] != 'cursorConfig')
      .toList();

  void reset() {
    inputCalls.clear();
    inputHandler = null;
  }
}

Future<void> _letNoticePass(WidgetTester tester, _FakeHost host) async {
  // Keep the picture fresh while the SnackBar's own 4s timer runs out.
  for (var i = 0; i < 12; i++) {
    host.frame();
    await tester.pump(const Duration(milliseconds: 450));
  }
  await tester.pump(const Duration(milliseconds: 300));
}
