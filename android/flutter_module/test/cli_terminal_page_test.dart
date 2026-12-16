import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:openmausbot_flutter/cli_terminal_page.dart';
import 'package:openmausbot_flutter/main.dart' show SettingsHubPage;

const _channel = MethodChannel('com.openmausbot.android/cli-tools');

const _app = <String, Object?>{
  'packageName': 'app.moze.android',
  'versionName': '0.2.1+android.1',
  'versionCode': 211,
  'signerSha256': ['aabbccddeeff00112233445566778899'],
  'shortSigner': ['aabbccddeeff0011'],
  'installer': 'adb',
};

const _workDirs = <Map<String, Object?>>[
  {
    'id': 'workspace',
    'label': 'This device',
    'path': '/data/user/0/app.moze.android/files/workspaces/default',
  },
  {
    'id': 'home',
    'label': 'Home',
    'path': '/data/user/0/app.moze.android/files/home',
  },
];

const _bundled = <Map<String, Object?>>[
  {
    'id': 'node',
    'label': 'Node.js',
    'version': 'v24.22.3',
    'available': true,
    'managedBy': 'apk',
    'path': 'libnode.so',
  },
  {
    'id': 'codex',
    'label': 'Codex',
    'version': 'codex-cli 0.2.1',
    'available': true,
    'managedBy': 'apk',
    'path': 'libcodex.so',
  },
];

Map<String, Object?> _runResult({
  String command = 'node --version',
  String stdout = 'v24.22.3\n',
  String stderr = '',
  int exitCode = 0,
  bool cancelled = false,
  bool timedOut = false,
  bool truncated = false,
}) =>
    <String, Object?>{
      'command': command,
      'cwd': '/data/user/0/app.moze.android/files/workspaces/default',
      'resolved': 'bundled node',
      'exitCode': exitCode,
      'stdout': stdout,
      'stderr': stderr,
      'truncated': truncated,
      'stdoutTruncated': truncated,
      'stderrTruncated': false,
      'timedOut': timedOut,
      'cancelled': cancelled,
      'timeoutMs': 30000,
      'durationMs': 42,
      'finishedAt': 1700000000000,
    };

Widget _app0(Widget child, {Locale locale = const Locale('zh')}) => MaterialApp(
      locale: locale,
      localizationsDelegates: GlobalMaterialLocalizations.delegates,
      supportedLocales: const [Locale('en'), Locale('zh')],
      home: child,
    );

/// The page is long, so tests use a tall viewport and the real sections are all
/// laid out; nothing here depends on a hidden shortcut in production code.
Future<void> _pumpPage(WidgetTester tester, {Locale locale = const Locale('zh')}) async {
  tester.view.physicalSize = const Size(1200, 4600);
  tester.view.devicePixelRatio = 1.0;
  addTearDown(tester.view.resetPhysicalSize);
  addTearDown(tester.view.resetDevicePixelRatio);
  await tester.pumpWidget(_app0(const TerminalCliPage(), locale: locale));
  await tester.pumpAndSettle();
}

void main() {
  late List<String> calls;
  late List<MethodCall> invocations;
  late List<Map<String, Object?>> tools;
  late List<Map<String, Object?>> history;
  bool canInstallPackages = true;
  Object? Function(MethodCall call)? override;

  Future<Object?> handler(MethodCall call) async {
    calls.add(call.method);
    invocations.add(call);
    final overrideResult = override?.call(call);
    if (overrideResult != null) return overrideResult;
    switch (call.method) {
      case 'getTerminalState':
        return <String, Object?>{
          'app': _app,
          'workDirs': _workDirs,
          'running': false,
          'canInstallPackages': canInstallPackages,
          'limits': <String, Object?>{
            'maxOutputBytes': 131072,
            'historyLimit': 30,
            'defaultTimeoutMs': 30000,
            'minTimeoutMs': 1000,
            'maxTimeoutMs': 180000,
          },
        };
      case 'getBundledClis':
        return <String, Object?>{'items': _bundled, 'app': _app};
      case 'listCliTools':
        return <String, Object?>{'items': List<Map<String, Object?>>.from(tools)};
      case 'terminalHistory':
        return <String, Object?>{'items': List<Map<String, Object?>>.from(history)};
      case 'clearTerminalHistory':
        history = <Map<String, Object?>>[];
        return null;
      case 'runCommand':
        return _runResult(command: call.arguments['command'] as String? ?? '');
      case 'cancelCommand':
        return <String, Object?>{'cancelled': true};
      case 'removeJsCli':
        final name = (call.arguments as Map)['name'] as String? ?? '';
        tools = tools.where((tool) => tool['name'] != name).toList();
        return <String, Object?>{'ok': true, 'items': tools};
      case 'installJsCli':
        final arguments = call.arguments as Map;
        final name = arguments['name'] as String? ?? '';
        final installed = <String, Object?>{
          'name': name,
          'sha256': 'f' * 64,
          'shortSha256': 'ffffffffffffffff',
          'bytes': 512,
          'installedAt': 1700000000000,
          'sourceName': 'cli.js',
          'runtime': 'node',
          'entryName': 'entry.js',
          'command': name,
        };
        tools = [
          installed,
          ...tools.where((tool) => tool['name'] != name),
        ];
        return <String, Object?>{'ok': true, 'tool': installed, 'items': tools};
      case 'pickApkForUpdate':
        return <String, Object?>{
          'picked': true,
          'ok': true,
          'packageName': 'app.moze.android',
          'versionName': '0.2.2+android.2',
          'versionCode': 212,
          'signerSha256': ['aabbccddeeff00112233445566778899'],
          'shortSigner': ['aabbccddeeff0011'],
          'sameSigner': true,
          'newer': true,
          'bytes': 184549376,
        };
      case 'installPickedApk':
        return <String, Object?>{'launched': true};
      case 'openInstallSettings':
        return <String, Object?>{'opened': true};
    }
    return null;
  }

  setUp(() {
    calls = <String>[];
    invocations = <MethodCall>[];
    tools = <Map<String, Object?>>[];
    history = <Map<String, Object?>>[];
    canInstallPackages = true;
    override = null;
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(_channel, handler);
  });

  tearDown(() {
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(_channel, null);
  });

  testWidgets('loads bundled CLI versions without running any command',
      (tester) async {
    await _pumpPage(tester);

    expect(calls, contains('getTerminalState'));
    expect(calls, contains('getBundledClis'));
    expect(calls, contains('listCliTools'));
    expect(calls, contains('terminalHistory'));
    expect(calls, isNot(contains('runCommand')),
        reason: 'loading the page must never execute anything');

    expect(find.text('终端与 CLI'), findsOneWidget);
    expect(find.text('Node.js'), findsOneWidget);
    expect(find.text('v24.22.3'), findsOneWidget);
    expect(find.text('Codex'), findsOneWidget);
    expect(find.text('codex-cli 0.2.1'), findsOneWidget);
    expect(find.text('0.2.1+android.1 (211)'), findsOneWidget);
    expect(find.textContaining('不需要 root'), findsOneWidget);
  });

  testWidgets('runs a typed command in the selected folder and shows output',
      (tester) async {
    history = <Map<String, Object?>>[_runResult()];
    await _pumpPage(tester);

    await tester.enterText(
        find.byKey(const ValueKey('cli-command')), 'node --version');
    await tester.tap(find.byKey(const ValueKey('cli-run')));
    await tester.pumpAndSettle();

    final run = invocations.firstWhere((call) => call.method == 'runCommand');
    final arguments = run.arguments as Map;
    expect(arguments['command'], 'node --version');
    expect(arguments['cwd'],
        '/data/user/0/app.moze.android/files/workspaces/default');
    expect(arguments['timeoutMs'], 30000);

    expect(find.byKey(const ValueKey('cli-result')), findsOneWidget);
    expect(find.text('v24.22.3\n'), findsOneWidget);
    expect(find.text('退出码 0'), findsOneWidget);
    expect(find.text('最近命令（仅内存）'), findsOneWidget);
  });

  testWidgets('a running command can be stopped from the page', (tester) async {
    final completer = Completer<Object?>();
    override = (call) =>
        call.method == 'runCommand' ? completer.future : null;

    await _pumpPage(tester);

    await tester.enterText(
        find.byKey(const ValueKey('cli-command')), 'sleep 600');
    await tester.tap(find.byKey(const ValueKey('cli-run')));
    await tester.pump();

    expect(find.byKey(const ValueKey('cli-cancel')), findsOneWidget);
    expect(find.text('正在运行…'), findsOneWidget);

    await tester.tap(find.byKey(const ValueKey('cli-cancel')));
    await tester.pump();
    expect(calls, contains('cancelCommand'));

    completer.complete(_runResult(
      command: 'sleep 600',
      stdout: '',
      cancelled: true,
    ));
    await tester.pumpAndSettle();
    expect(find.text('已停止'), findsOneWidget);
  });

  testWidgets('a platform error from runCommand is shown instead of crashing',
      (tester) async {
    override = (call) => call.method == 'runCommand'
        ? throw PlatformException(
            code: 'terminal_denied', message: '该命令在此不允许。')
        : null;

    await _pumpPage(tester);

    await tester.enterText(find.byKey(const ValueKey('cli-command')), 'rm -rf /');
    await tester.tap(find.byKey(const ValueKey('cli-run')));
    await tester.pumpAndSettle();

    expect(find.text('该命令在此不允许。'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('installs a picked JS CLI only after a confirmed dialog',
      (tester) async {
    override = (call) => call.method == 'pickJsCli'
        ? <String, Object?>{
            'picked': true,
            'ok': true,
            'token': 'stage-token',
            'sourceName': 'hello.js',
            'sha256': 'abc123def456abc123def456abc123def456abc123def456abc123def456abcd',
            'shortSha256': 'abc123def456abc1',
            'bytes': 512,
            'suggestedName': 'hello',
            'verifiedSyntax': true,
          }
        : null;

    await _pumpPage(tester);

    await tester.tap(find.byKey(const ValueKey('cli-install-script')));
    await tester.pumpAndSettle();

    expect(find.text('安装命令？'), findsOneWidget);
    expect(
        find.text(
            'abc123def456abc123def456abc123def456abc123def456abc123def456abcd'),
        findsOneWidget);
    expect(find.text('已用内置 Node 检查通过'), findsOneWidget);
    expect(calls, isNot(contains('installJsCli')),
        reason: 'nothing is installed before the person confirms');

    await tester.tap(find.byKey(const ValueKey('cli-install-confirm')));
    await tester.pumpAndSettle();

    final install =
        invocations.firstWhere((call) => call.method == 'installJsCli');
    final arguments = install.arguments as Map;
    expect(arguments['name'], 'hello');
    expect(arguments['token'], 'stage-token');
    expect(arguments['confirmed'], true);
    expect(find.text('hello'), findsWidgets);
  });

  testWidgets('updating an installed CLI reuses its command name',
      (tester) async {
    tools = <Map<String, Object?>>[
      <String, Object?>{
        'name': 'hello',
        'sha256': '1' * 64,
        'shortSha256': '1111111111111111',
        'bytes': 256,
        'installedAt': 1700000000000,
        'sourceName': 'hello.js',
        'runtime': 'node',
        'entryName': 'entry.js',
        'command': 'hello',
      },
    ];
    override = (call) => call.method == 'pickJsCli'
        ? <String, Object?>{
            'picked': true,
            'ok': true,
            'token': 'stage-token-2',
            'sourceName': 'hello-v2.js',
            'sha256': 'b' * 64,
            'shortSha256': 'bbbbbbbbbbbbbbbb',
            'bytes': 1024,
            'suggestedName': 'hello-v2',
            'verifiedSyntax': true,
          }
        : null;

    await _pumpPage(tester);

    await tester.tap(find.byKey(const ValueKey('cli-update-hello')));
    await tester.pumpAndSettle();

    expect(find.text('更新 “hello”？'), findsOneWidget);
    final field =
        tester.widget<TextField>(find.byKey(const ValueKey('cli-install-name')));
    expect(field.controller?.text, 'hello');

    await tester.tap(find.byKey(const ValueKey('cli-install-confirm')));
    await tester.pumpAndSettle();
    final install =
        invocations.firstWhere((call) => call.method == 'installJsCli');
    expect((install.arguments as Map)['name'], 'hello');
    expect((install.arguments as Map)['replaceDigest'], '1' * 64);
    expect(field.enabled, false);
  });

  testWidgets('removing a CLI requires confirmation', (tester) async {
    tools = <Map<String, Object?>>[
      <String, Object?>{
        'name': 'hello',
        'sha256': '2' * 64,
        'shortSha256': '2222222222222222',
        'bytes': 256,
        'installedAt': 1700000000000,
        'sourceName': 'hello.js',
        'runtime': 'node',
        'entryName': 'entry.js',
        'command': 'hello',
      },
    ];
    await _pumpPage(tester);

    await tester.tap(find.byKey(const ValueKey('cli-remove-hello')));
    await tester.pumpAndSettle();
    expect(calls, isNot(contains('removeJsCli')));

    await tester.tap(find.byKey(const ValueKey('cli-remove-confirm')));
    await tester.pumpAndSettle();

    final remove =
        invocations.firstWhere((call) => call.method == 'removeJsCli');
    expect((remove.arguments as Map)['name'], 'hello');
    expect((remove.arguments as Map)['confirmed'], true);
    expect(find.text('尚未安装本地 CLI。'), findsOneWidget);
  });

  testWidgets('a verified local APK is handed to the system installer',
      (tester) async {
    await _pumpPage(tester);

    await tester.tap(find.byKey(const ValueKey('cli-pick-apk')));
    await tester.pumpAndSettle();

    expect(find.text('安装此更新？'), findsOneWidget);
    expect(find.text('0.2.1+android.1 (211)'), findsWidgets);
    expect(find.text('0.2.2+android.2 (212)'), findsOneWidget);
    expect(calls, isNot(contains('installPickedApk')));

    await tester.tap(find.byKey(const ValueKey('cli-apk-install')));
    await tester.pumpAndSettle();

    final install =
        invocations.firstWhere((call) => call.method == 'installPickedApk');
    expect((install.arguments as Map)['confirmed'], true);
    expect(find.text('已打开系统安装器。'), findsOneWidget);
  });

  testWidgets('an APK with the wrong signer is refused before installing',
      (tester) async {
    override = (call) => call.method == 'pickApkForUpdate'
        ? <String, Object?>{
            'picked': true,
            'ok': false,
            'reason': '该 APK 的签名证书不同，系统会拒绝安装。',
            'packageName': 'app.moze.android',
            'versionName': '0.2.2',
            'versionCode': 212,
            'signerSha256': <String>['ffff'],
            'shortSigner': <String>['ffff'],
            'sameSigner': false,
            'newer': true,
            'bytes': 1024,
          }
        : null;

    await _pumpPage(tester);

    await tester.tap(find.byKey(const ValueKey('cli-pick-apk')));
    await tester.pumpAndSettle();

    expect(find.text('该 APK 的签名证书不同，系统会拒绝安装。'), findsOneWidget);
    expect(calls, isNot(contains('installPickedApk')));
    expect(find.text('安装此更新？'), findsNothing);
  });

  testWidgets('renders in English when the app language is English',
      (tester) async {
    await _pumpPage(tester, locale: const Locale('en'));

    expect(find.text('Terminal & CLI'), findsOneWidget);
    expect(find.text('Bundled CLIs (APK-managed)'), findsOneWidget);
    expect(find.text('Local JS CLIs'), findsOneWidget);
    expect(find.text('Run'), findsOneWidget);
    expect(find.text('Choose local APK…'), findsOneWidget);
  });

  testWidgets('Settings → Tools and data exposes Terminal & CLI on Android',
      (tester) async {
    debugDefaultTargetPlatformOverride = TargetPlatform.android;
    addTearDown(() => debugDefaultTargetPlatformOverride = null);

    const frontend = MethodChannel('com.openmausbot.android/frontend');
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(frontend, (call) async {
      if (call.method == 'getAllFilesAccess') return false;
      if (call.method == 'getActiveWorkspace') return null;
      return null;
    });
    addTearDown(() => TestDefaultBinaryMessengerBinding.instance
        .defaultBinaryMessenger
        .setMockMethodCallHandler(frontend, null));

    String? openedRoute;
    tester.view.physicalSize = const Size(1200, 4600);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    await tester.pumpWidget(_app0(SettingsHubPage(
      running: true,
      language: 'zh',
      onLanguageChanged: (_) {},
      showToolCalls: false,
      onShowToolCallsChanged: (_) {},
      onOpenNativeRoute: (route) => openedRoute = route,
      onOpenAppearance: () {},
    )));
    await tester.pumpAndSettle();

    final row = find.text('终端与 CLI');
    expect(row, findsOneWidget);
    expect(find.text('工具与数据'), findsOneWidget);

    await tester.tap(row);
    await tester.pumpAndSettle();
    expect(openedRoute, 'terminal-cli');
  });

  testWidgets('all sections lay out on a phone-sized screen', (tester) async {
    tester.view.physicalSize = const Size(360, 800);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    await tester.pumpWidget(_app0(const TerminalCliPage()));
    await tester.pumpAndSettle();

    await tester.scrollUntilVisible(
      find.byKey(const ValueKey('cli-install-script')),
      400,
      scrollable: find.byType(Scrollable).first,
      maxScrolls: 80,
    );
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);
    expect(find.byKey(const ValueKey('cli-install-script')), findsOneWidget);

    // The confirmation carries a full SHA-256; it must wrap, not overflow.
    override = (call) => call.method == 'pickJsCli'
        ? <String, Object?>{
            'picked': true,
            'ok': true,
            'token': 'phone-token',
            'sourceName': 'hello.js',
            'sha256': 'c' * 64,
            'shortSha256': 'cccccccccccccccc',
            'bytes': 512,
            'suggestedName': 'hello',
            'verifiedSyntax': true,
          }
        : null;
    await tester.tap(find.byKey(const ValueKey('cli-install-script')));
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('cli-install-name')), findsOneWidget);
    expect(tester.takeException(), isNull);

    await tester.tap(find.text('取消'));
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);
  });
}
