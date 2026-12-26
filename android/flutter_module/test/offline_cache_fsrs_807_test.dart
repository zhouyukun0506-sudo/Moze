import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:openmausbot_flutter/core/moze_bridge.dart';
import 'package:openmausbot_flutter/core/moze_offline_cache.dart';
import 'package:openmausbot_flutter/features/v070/personal_tools_080.dart';
import 'package:openmausbot_flutter/features/v070/privacy_exclusions_080.dart';
import 'package:openmausbot_flutter/l10n/app_localizations.dart';

void main() {
  test('MozeOfflineThreadCache records snapshots, excludes incognito and enforces LRU bound', () async {
    final cache = MozeOfflineThreadCache(maxEntries: 2, maxMessagesPerThread: 3);
    await cache.record(
      workspaceScope: 'mac:mac-1',
      botId: 'bot-a',
      threadId: 'thr-1',
      title: 'Thread 1',
      messages: [
        {'id': 'm1', 'text': 'one'},
        {'id': 'm2', 'text': 'two'},
        {'id': 'm3', 'text': 'three'},
        {'id': 'm4', 'text': 'four'},
      ],
    );
    await cache.record(
      workspaceScope: 'mac:mac-1',
      botId: 'bot-a',
      threadId: 'thr-secret',
      title: 'Secret',
      messages: [
        {'id': 's1', 'text': 'private secret'},
      ],
      isIncognito: true,
    );
    expect(cache.lookup(workspaceScope: 'mac:mac-1', botId: 'bot-a', threadId: 'thr-secret'), isNull);

    final snap = cache.lookup(workspaceScope: 'mac:mac-1', botId: 'bot-a', threadId: 'thr-1');
    expect(snap, isNotNull);
    expect(snap!.messages.length, 3);
    expect(snap.messages.first['id'], 'm2');

    await cache.record(
      workspaceScope: 'mac:mac-1',
      botId: 'bot-a',
      threadId: 'thr-2',
      title: 'Thread 2',
      messages: [{'id': 'a', 'text': 'a'}],
    );
    await cache.record(
      workspaceScope: 'mac:mac-1',
      botId: 'bot-a',
      threadId: 'thr-3',
      title: 'Thread 3',
      messages: [{'id': 'b', 'text': 'b'}],
    );
    expect(cache.lookup(workspaceScope: 'mac:mac-1', botId: 'bot-a', threadId: 'thr-1'), isNull);
    expect(cache.lookup(workspaceScope: 'mac:mac-1', botId: 'bot-a', threadId: 'thr-3'), isNotNull);
  });

  test('MozeOfflineThreadCache evicts cached entries on private switch and prunes persisted legacy/private entries on reload', () async {
    final persisted = <String, Map<String, Object?>>{};
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(mozeFrontendChannel, (call) async {
      final args = Map<String, Object?>.from((call.arguments as Map?) ?? const {});
      final key = '${args['key'] ?? ''}';
      if (call.method == 'saveWidgetState') {
        persisted[key] = Map<String, Object?>.from((args['state'] as Map?) ?? const {});
        return null;
      }
      if (call.method == 'getWidgetState') {
        return persisted[key] ?? <String, Object?>{};
      }
      return null;
    });
    addTearDown(() {
      MozePrivacyExclusions.shared.unmarkPrivate('thr-sensitive');
      MozePrivacyExclusions.shared.loaded = false;
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(mozeFrontendChannel, null);
    });

    final cache = MozeOfflineThreadCache();
    await cache.record(
      workspaceScope: 'mac:mac-1',
      botId: 'bot-a',
      threadId: 'thr-sensitive',
      title: 'Sensitive',
      messages: [
        {'id': 's1', 'text': 'synthetic-secret-token-xyz'},
      ],
    );
    expect(cache.lookup(workspaceScope: 'mac:mac-1', botId: 'bot-a', threadId: 'thr-sensitive'), isNotNull);
    expect(persisted['mozeOfflineThreads087']?['items'], isNotEmpty);

    MozePrivacyExclusions.shared.markPrivate('thr-sensitive');
    await cache.evictByThreadId('thr-sensitive');
    expect(cache.lookup(workspaceScope: 'mac:mac-1', botId: 'bot-a', threadId: 'thr-sensitive'), isNull);
    expect((persisted['mozeOfflineThreads087']?['items'] as List), isEmpty);

    // Simulate legacy plaintext/local + private snapshots present before restart.
    persisted['mozeOfflineThreads087'] = {
      'v': 1,
      'items': [
        {
          'workspaceScope': 'mac:mac-1',
          'botId': 'bot-a',
          'groupId': '',
          'threadId': 'thr-sensitive',
          'title': 'Private',
          'savedAtMs': 1,
          'messages': [{'id': 'p1', 'text': 'must-not-reload'}],
        },
        {
          'workspaceScope': 'local',
          'botId': 'bot-a',
          'groupId': '',
          'threadId': 'thr-local',
          'title': 'Local',
          'savedAtMs': 1,
          'messages': [{'id': 'l1', 'text': 'local-must-not-persist'}],
        },
        {
          'workspaceScope': 'mac:mac-1',
          'botId': 'bot-a',
          'groupId': '',
          'threadId': 'thr-ok',
          'title': 'Normal',
          'savedAtMs': 1,
          'messages': [{'id': 'n1', 'text': 'keep-me'}],
        },
      ],
    };
    final reloaded = MozeOfflineThreadCache();
    await reloaded.ensureLoaded();
    expect(reloaded.lookup(workspaceScope: 'mac:mac-1', botId: 'bot-a', threadId: 'thr-sensitive'), isNull);
    expect(reloaded.lookup(workspaceScope: 'local', botId: 'bot-a', threadId: 'thr-local'), isNull);
    expect(reloaded.lookup(workspaceScope: 'mac:mac-1', botId: 'bot-a', threadId: 'thr-ok'), isNotNull);
    expect((persisted['mozeOfflineThreads087']?['items'] as List).length, 1);

    // Cold-start evictByThreadId without calling ensureLoaded() first must load disk and erase.
    final coldInstance = MozeOfflineThreadCache();
    await coldInstance.evictByThreadId('thr-ok');
    expect((persisted['mozeOfflineThreads087']?['items'] as List), isEmpty);
  });

  test('FSRS spaced-repetition adjusts stability and difficulty across all 4 grades', () {
    const now = 1700000000000;
    final base = MozeStudyReviewItem(
      id: 'st-1',
      title: 'Integration by parts',
      steps: const ['Pick u and dv', 'Apply uv - int(v du)'],
      errorCause: 'Sign flip on second term',
      nextReviewAtMs: now,
      createdAtMs: now - 1000,
    );

    final easy = mozeScheduleFsrsReview(base, grade: MozeFsrsGrade.easy, nowMs: now);
    final good = mozeScheduleFsrsReview(base, grade: MozeFsrsGrade.good, nowMs: now);
    final hard = mozeScheduleFsrsReview(base, grade: MozeFsrsGrade.hard, nowMs: now);
    final again = mozeScheduleFsrsReview(easy, grade: MozeFsrsGrade.again, nowMs: now + 1000);

    expect(easy.stabilityDays, greaterThan(good.stabilityDays));
    expect(good.stabilityDays, greaterThan(hard.stabilityDays));
    expect(again.stage, 0);
    expect(again.difficulty, greaterThan(easy.difficulty));
    expect(again.reviewCount, 2);
  });

  testWidgets('AppLocalizations resolves EN and ZH strings', (tester) async {
    late AppLocalizations enLoc;
    late AppLocalizations zhLoc;

    await tester.pumpWidget(Localizations(
      locale: const Locale('en'),
      delegates: const [
        AppLocalizations.delegate,
        DefaultWidgetsLocalizations.delegate,
      ],
      child: Builder(builder: (ctx) {
        enLoc = AppLocalizations.of(ctx);
        return const SizedBox.shrink();
      }),
    ));
    await tester.pumpWidget(Localizations(
      locale: const Locale('zh', 'CN'),
      delegates: const [
        AppLocalizations.delegate,
        DefaultWidgetsLocalizations.delegate,
      ],
      child: Builder(builder: (ctx) {
        zhLoc = AppLocalizations.of(ctx);
        return const SizedBox.shrink();
      }),
    ));

    expect(enLoc.incognitoLabel, 'Incognito session');
    expect(zhLoc.incognitoLabel, '无痕私密会话');
  });
}
