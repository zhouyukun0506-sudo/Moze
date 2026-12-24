import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:openmausbot_flutter/features/v070/island_shell_700.dart';
import 'package:openmausbot_flutter/remote_desktop_page.dart';
import 'package:openmausbot_flutter/remote_file_transfer.dart';

void main() {
  const channel = MethodChannel('com.openmausbot.android/frontend');
  const streamChannel =
      EventChannel('com.openmausbot.android/frontend/desktop-stream');
  const videoChannel =
      EventChannel('com.openmausbot.android/frontend/desktop-video-events');

  setUp(() {
    MozeV070IslandCoordinator.shared.resetForTest();
    MozeRemoteTransferMonitor.shared.resetForTest();
  });

  tearDown(() {
    final messenger =
        TestWidgetsFlutterBinding.ensureInitialized().defaultBinaryMessenger;
    messenger.setMockMethodCallHandler(channel, null);
    messenger.setMockStreamHandler(streamChannel, null);
    messenger.setMockStreamHandler(videoChannel, null);
    MozeV070IslandCoordinator.shared.resetForTest();
    MozeRemoteTransferMonitor.shared.resetForTest();
  });

  testWidgets(
      'remote island shows device permissions and real transfer bytes, stops through the real cancel path, and never leaks taps to the desktop',
      (tester) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(412, 900);
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    final messenger = tester.binding.defaultBinaryMessenger;
    late MockStreamHandlerEventSink video;
    var starts = 0;
    var cancels = 0;
    var bytes = 0;
    final inputCalls = <Map<Object?, Object?>>[];
    final upload = Completer<Map<String, Object?>>();

    messenger.setMockStreamHandler(
      videoChannel,
      MockStreamHandler.inline(onListen: (_, sink) {
        video = sink;
      }),
    );
    messenger.setMockStreamHandler(
        streamChannel, MockStreamHandler.inline(onListen: (_, __) {}));
    messenger.setMockMethodCallHandler(channel, (call) async {
      switch (call.method) {
        case 'getComputerDesktopInfo':
          return {
            'running': true,
            'screenRecording': true,
            'accessibility': true,
            'controlAvailable': true,
          };
        case 'startDesktopVideo':
          return {'textureId': ++starts};
        case 'pickDesktopFiles':
          return [
            {
              'handle': 'handle-1',
              'name': 'report.pdf',
              'size': 1000,
              'modified': 1790000000000,
            }
          ];
        case 'uploadDesktopFile':
          return upload.future;
        case 'desktopUploadProgress':
          return bytes;
        case 'cancelDesktopUpload':
          cancels++;
          if (!upload.isCompleted) {
            upload.completeError(
              PlatformException(
                code: 'desktop_cancelled',
                message: 'cancelled: stopped on phone',
              ),
            );
          }
          return null;
        case 'sendComputerDesktopInput':
          for (final raw in ((call.arguments as Map)['events'] as List)) {
            inputCalls.add(Map<Object?, Object?>.from(raw as Map));
          }
          return {'ok': true, 'applied': 1};
      }
      return null;
    });

    await tester.pumpWidget(MaterialApp(
      locale: const Locale('zh'),
      supportedLocales: const [Locale('en'), Locale('zh')],
      localizationsDelegates: GlobalMaterialLocalizations.delegates,
      home: const RemoteDesktopPage(
        computer: {'id': 'fixture', 'label': 'Office Mac'},
      ),
    ));
    await tester.pump();
    await tester.pump();
    video.success({
      'textureId': 1,
      'rendered': 1,
      'seq': 1,
      'width': 1280,
      'height': 832,
      'fps': 30,
    });
    await tester.pump();

    await tester.tap(find.byKey(const ValueKey('remote-status-expand'))); await tester.pump();
    expect(find.byKey(const ValueKey('remote-permission-picture')),
        findsOneWidget);
    expect(
        find.byKey(const ValueKey('remote-permission-input')), findsOneWidget);
    expect(find.textContaining('画面 · 已授权'), findsOneWidget);
    expect(find.textContaining('输入 · 可用'), findsOneWidget);

    await tester.tap(find.byKey(const ValueKey('remote-windows'))); await tester.pump();
    await tester.tap(find.byKey(const ValueKey('remote-upload')));
    await tester.pump();
    await tester.pump();
    expect(find.byType(AlertDialog), findsNothing,
        reason: 'remote upload belongs to the inline island');
    expect(find.byKey(const ValueKey('remote-upload-island-surface')),
        findsOneWidget);
    expect(find.byKey(const ValueKey('confirm-mac-upload')), findsOneWidget);

    await tester.tap(find.byKey(const ValueKey('confirm-mac-upload')));
    await tester.pump();
    expect(find.byKey(const ValueKey('stop-mac-upload')), findsOneWidget);

    bytes = 250;
    await tester.pump(const Duration(milliseconds: 360));
    await tester.pump();
    expect(
      tester
          .widget<Text>(find.byKey(const ValueKey('remote-upload-summary')))
          .data,
      contains('250 B / 1000 B'),
    );
    expect(MozeRemoteTransferMonitor.shared.snapshot?.uploadedBytes, 250);

    // A tap on the island is consumed by the island and never becomes a
    // remote mouse click on the desktop surface beneath it.
    inputCalls.clear();
    await tester.tap(find.byKey(const ValueKey('remote-upload-summary')));
    await tester.pump();
    expect(inputCalls.where((event) => event['type'] == 'mouse'), isEmpty);

    // Expanding the device status island uses the single-active coordinator
    // and collapses the transfer island instead of stacking two panels.
    await tester.tap(find.byKey(const ValueKey('remote-status-expand')));
    await tester.pump();
    expect(
      MozeV070IslandCoordinator.shared.activeId,
      'remote-status:fixture',
    );
    expect(
      find.byKey(const ValueKey('remote-transfer-summary')),
      findsOneWidget,
    );
    expect(
      find.byKey(const ValueKey('remote-transfer-progress')),
      findsOneWidget,
    );
    expect(
      find.byKey(const ValueKey('remote-upload-summary')),
      findsOneWidget,
      reason: 'the inline panel remains available as a collapsed summary',
    );

    await tester.tap(find.byKey(const ValueKey('remote-transfer-stop')));
    await tester.pump();
    await tester.pump();
    expect(cancels, greaterThanOrEqualTo(1));
    expect(find.textContaining('已停止'), findsWidgets);
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets(
      'privacy curtain removes picture and transfer previews, keeps cancellation reachable, and rebuilds on resume',
      (tester) async {
    debugDefaultTargetPlatformOverride = TargetPlatform.android;
    addTearDown(() => debugDefaultTargetPlatformOverride = null);
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(412, 900);
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    final messenger = tester.binding.defaultBinaryMessenger;
    late MockStreamHandlerEventSink video;
    var starts = 0;
    var stops = 0;
    var cancels = 0;
    var pauseCalls = 0;
    final upload = Completer<Map<String, Object?>>();

    messenger.setMockStreamHandler(
      videoChannel,
      MockStreamHandler.inline(onListen: (_, sink) {
        video = sink;
      }),
    );
    messenger.setMockStreamHandler(
        streamChannel, MockStreamHandler.inline(onListen: (_, __) {}));
    messenger.setMockMethodCallHandler(channel, (call) async {
      switch (call.method) {
        case 'getComputerDesktopInfo':
          return {
            'running': true,
            'screenRecording': true,
            'accessibility': true,
          };
        case 'startDesktopVideo':
          return {'textureId': ++starts};
        case 'stopDesktopVideo':
          stops++;
        case 'pickDesktopFiles':
          return [
            {
              'handle': 'h1',
              'name': 'private-quote.pdf',
              'size': 2048,
            }
          ];
        case 'uploadDesktopFile':
          return upload.future;
        case 'desktopUploadProgress':
          return 512;
        case 'pausePhoneCollaboration':
          pauseCalls++;
          return {'paused': true, 'manualClosed': true};
        case 'cancelDesktopUpload':
          cancels++;
          return null;
      }
      return null;
    });

    await tester.pumpWidget(MaterialApp(
      locale: const Locale('zh'),
      supportedLocales: const [Locale('en'), Locale('zh')],
      localizationsDelegates: GlobalMaterialLocalizations.delegates,
      home: const RemoteDesktopPage(
        computer: {'id': 'private-mac', 'label': 'Studio Mac'},
      ),
    ));
    await tester.pump();
    await tester.pump();
    video.success({
      'textureId': 1,
      'rendered': 1,
      'seq': 1,
      'width': 1280,
      'height': 832,
      'fps': 30,
    });
    await tester.pump();
    expect(find.byKey(const ValueKey('mac-desktop-texture')), findsOneWidget);

    await tester.tap(find.byKey(const ValueKey('remote-windows'))); await tester.pump();
    await tester.tap(find.byKey(const ValueKey('remote-upload')));
    await tester.pump();
    await tester.pump();
    await tester.tap(find.byKey(const ValueKey('confirm-mac-upload')));
    await tester.pump();
    expect(find.text('private-quote.pdf'), findsOneWidget);

    await tester.tap(find.byKey(const ValueKey('remote-privacy-mask')));
    await tester.pump();
    expect(stops, 1);
    expect(pauseCalls, 1);
    expect(find.byKey(const ValueKey('remote-privacy-opaque')), findsOneWidget);
    expect(find.byKey(const ValueKey('mac-desktop-texture')), findsNothing);
    expect(find.text('private-quote.pdf'), findsNothing);
    expect(find.byKey(const ValueKey('remote-upload-island-surface')),
        findsNothing);
    expect(find.textContaining('正在传输'), findsOneWidget);

    await tester.tap(find.byKey(const ValueKey('remote-privacy-resume')));
    await tester.pump();
    await tester.pump();
    expect(starts, 2);
    video.success({
      'textureId': 2,
      'rendered': 1,
      'seq': 1,
      'width': 1280,
      'height': 832,
      'fps': 30,
    });
    await tester.pump();
    expect(find.byKey(const ValueKey('mac-desktop-texture')), findsOneWidget);
    expect(find.byKey(const ValueKey('remote-upload-island-surface')),
        findsOneWidget);
    expect(find.text('private-quote.pdf'), findsOneWidget);

    await tester.tap(find.byKey(const ValueKey('stop-mac-upload')));
    await tester.pump();
    expect(cancels, greaterThanOrEqualTo(1));
    await tester.pumpWidget(const SizedBox());
  });
}
