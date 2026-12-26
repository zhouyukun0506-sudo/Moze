import 'dart:async';

import 'package:fl_clash/ui/shape.dart';
import 'package:fl_clash/ui/surface.dart';
import 'package:fl_clash/ui/typography.dart';
import 'package:flutter/foundation.dart'
    show TargetPlatform, defaultTargetPlatform;
import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

import '../app_icon.dart';
import 'moze_chat_inbox.dart' show MozeInboxText;
import 'moze_product_components.dart';
import '../core/moze_diagnostics_log.dart';

/// Version configuration for the upgrade highlights. Keep the build aligned with
/// the shipped 1.0.0 (1000) client; selecting for an older configured build
/// yields no changes.
const int mozeWhatsNewBuild = 1000;
const String mozeWhatsNewVersion = '1.0.0';
const int mozeWhatsNewMaxChanges = 3;

/// Local widget-state key. Only the seen build/version is stored here.
const String mozeWhatsNewStorageKey = 'moze_whats_new_v1';

enum MozeWhatsNewPlatform { android, macos }

enum MozeWhatsNewEdition { daily, community }

enum MozeWhatsNewTarget { attention, tasks, files }

class MozeWhatsNewContext {
  const MozeWhatsNewContext({
    required this.platform,
    required this.edition,
    this.build = mozeWhatsNewBuild,
    this.hasPairedDevice = false,
  });

  final MozeWhatsNewPlatform platform;
  final MozeWhatsNewEdition edition;
  final int build;
  final bool hasPairedDevice;

  MozeWhatsNewContext copyWith({bool? hasPairedDevice, int? build}) =>
      MozeWhatsNewContext(
        platform: platform,
        edition: edition,
        build: build ?? this.build,
        hasPairedDevice: hasPairedDevice ?? this.hasPairedDevice,
      );
}

class MozeWhatsNewChange {
  const MozeWhatsNewChange({
    required this.id,
    required this.build,
    required this.icon,
    required this.target,
    required this.platforms,
    required this.editions,
    required this.titleEn,
    required this.titleZh,
    required this.bodyEn,
    required this.bodyZh,
    required this.actionEn,
    required this.actionZh,
    this.requiresLocalEngine = false,
    this.requiresPairedDevice = false,
  });

  final String id;
  final int build;
  final IconData icon;
  final MozeWhatsNewTarget target;
  final Set<MozeWhatsNewPlatform> platforms;
  final Set<MozeWhatsNewEdition> editions;
  final String titleEn, titleZh, bodyEn, bodyZh, actionEn, actionZh;

  /// Daily-only local engine features are never advertised in Community BYO.
  final bool requiresLocalEngine;

  /// Device handoff needs a paired device to be usable, so an unpaired phone
  /// only lists changes that work locally.
  final bool requiresPairedDevice;

  bool availableOn(
    MozeWhatsNewPlatform platform,
    MozeWhatsNewEdition edition, {
    bool hasPairedDevice = false,
  }) {
    if (!platforms.contains(platform)) return false;
    if (!editions.contains(edition)) return false;
    if (requiresLocalEngine && edition == MozeWhatsNewEdition.community) {
      return false;
    }
    if (requiresPairedDevice && !hasPairedDevice) return false;
    return true;
  }

  String title({required bool zh}) => zh ? titleZh : titleEn;
  String body({required bool zh}) => zh ? bodyZh : bodyEn;
  String action({required bool zh}) => zh ? actionZh : actionEn;
}

const _bothPlatforms = {
  MozeWhatsNewPlatform.android,
  MozeWhatsNewPlatform.macos,
};
const _bothEditions = {
  MozeWhatsNewEdition.daily,
  MozeWhatsNewEdition.community,
};

/// 0.5.6 (506) catalog. Only features actually available in this build are
/// listed, ordered by relevance. Never add a feature here before it ships.
const List<MozeWhatsNewChange> mozeWhatsNew506Catalog = [
  MozeWhatsNewChange(
    id: 'attention',
    build: 506,
    icon: Icons.notifications_active_outlined,
    target: MozeWhatsNewTarget.attention,
    platforms: _bothPlatforms,
    editions: _bothEditions,
    titleEn: 'See what needs you first',
    titleZh: '先看需要你处理的事',
    bodyEn:
        'Messages to verify, approvals and failed or interrupted tasks are gathered by conversation. Filter by cause, snooze failed items in this app only, and jump back to the original message, approval or run record.',
    bodyZh:
        '待确认消息、等待你批准的授权和失败或中断的任务按会话汇总。可按原因筛选，仅在应用内延后失败事项，并跳回原消息、授权或运行记录。',
    actionEn: 'Open needs me',
    actionZh: '打开需要我处理',
  ),
  MozeWhatsNewChange(
    id: 'task-recovery',
    build: 506,
    icon: Icons.task_alt_outlined,
    target: MozeWhatsNewTarget.tasks,
    platforms: _bothPlatforms,
    editions: _bothEditions,
    titleEn: 'Find the failed step and recover safely',
    titleZh: '定位失败步骤，安全恢复',
    bodyEn:
        'A failed or interrupted task shows where it stopped and what succeeded. Re-read the result first, and retry only when it is safe.',
    bodyZh:
        '失败或中断的任务会说明停在哪一步、哪些步骤已成功。先重新读取结果，只在安全时重试。',
    actionEn: 'Open task center',
    actionZh: '打开任务中心',
  ),
  MozeWhatsNewChange(
    id: 'handoff',
    build: 506,
    icon: Icons.swap_horiz_outlined,
    target: MozeWhatsNewTarget.files,
    platforms: {MozeWhatsNewPlatform.android},
    editions: _bothEditions,
    requiresPairedDevice: true,
    titleEn: 'Switch workspaces and find file handoffs',
    titleZh: '切换工作区前看清影响，文件交接有记录',
    bodyEn:
        'Before switching, see what continues, pauses or needs attention. File handoffs keep a short per-device record so you can locate the saved file again.',
    bodyZh:
        '切换前先看清哪些继续、哪些暂停、哪些需要先处理。文件交接保留按设备区分的近期记录，方便再次定位已保存的文件。',
    actionEn: 'Open files',
    actionZh: '打开文件',
  ),
];

/// 1.0.0 (1000) catalog. Only features actually shipped in this build are
/// listed, ordered by relevance. Never add a feature here before it ships.
const List<MozeWhatsNewChange> mozeWhatsNew1000Catalog = [
  MozeWhatsNewChange(
    id: 'incognito-privacy-1000',
    build: 1000,
    icon: Icons.visibility_off_outlined,
    target: MozeWhatsNewTarget.attention,
    platforms: _bothPlatforms,
    editions: _bothEditions,
    titleEn: 'Stronger incognito privacy and offline cleanup',
    titleZh: '私密无痕会话与全链路防泄漏',
    bodyEn:
        'Incognito threads stay out of search, RAG, memory and sync, enforce local-only routing when requested, and purge expired or cached content automatically.',
    bodyZh:
        '私密会话默认排除出检索、RAG、记忆与同步，支持仅本地推理保护，到期或切换时自动清理索引与离线缓存。',
    actionEn: 'Open needs me',
    actionZh: '打开需要我处理',
  ),
  MozeWhatsNewChange(
    id: 'remote-control-1000',
    build: 1000,
    icon: Icons.desktop_windows_outlined,
    target: MozeWhatsNewTarget.files,
    platforms: {MozeWhatsNewPlatform.android},
    editions: _bothEditions,
    requiresPairedDevice: true,
    titleEn: 'Smoother remote desktop and resilient uploads',
    titleZh: '远程控制双向缩放、后台保活与稳健直传',
    bodyEn:
        'Two-finger pinch-in and zoom-out work smoothly with a one-tap reset, macroblock-aligned H.264 reduces stutter, and file uploads stay alive across picker and background switches.',
    bodyZh:
        '双指放大与缩小更顺手并提供一键还原；H.264 16 像素对齐减少方格卡顿；选择文件或短时切后台不再打断远程连接与上传。',
    actionEn: 'Open files',
    actionZh: '打开文件',
  ),
  MozeWhatsNewChange(
    id: 'coord-guardrails-1000',
    build: 1000,
    icon: Icons.shield_outlined,
    target: MozeWhatsNewTarget.tasks,
    platforms: _bothPlatforms,
    editions: _bothEditions,
    titleEn: 'Multi-bot isolation and live cost guardrails',
    titleZh: '多 Bot 协作隔离与实时成本熔断',
    bodyEn:
        'Coordinated tasks run in isolated worktrees with real lifecycle tracking, while streaming cost circuit breakers and scoped credential handles protect execution.',
    bodyZh:
        '多 Bot 协作任务支持独立 worktree 隔离与真实状态跟踪，配合流式成本熔断器与最小权限凭据代理保障运行安全。',
    actionEn: 'Open task center',
    actionZh: '打开任务中心',
  ),
];

/// Select up to three changes for the current platform, edition, build and
/// pairing state. A local-engine item never appears in Community BYO.
List<MozeWhatsNewChange> mozeSelectWhatsNewChanges({
  required int build,
  required MozeWhatsNewPlatform platform,
  required MozeWhatsNewEdition edition,
  bool hasPairedDevice = false,
  List<MozeWhatsNewChange> catalog = mozeWhatsNew1000Catalog,
}) {
  if (build < mozeWhatsNewBuild && identical(catalog, mozeWhatsNew1000Catalog)) {
    return const [];
  }
  final selected = <MozeWhatsNewChange>[];
  for (final change in catalog) {
    if (change.build > build) continue;
    if (!change.availableOn(platform, edition,
        hasPairedDevice: hasPairedDevice)) {
      continue;
    }
    selected.add(change);
    if (selected.length >= mozeWhatsNewMaxChanges) break;
  }
  return List.unmodifiable(selected);
}

MozeWhatsNewContext mozeWhatsNewContextFromMaps(
  Map<String, Object?>? about,
  Map<String, Object?>? preview, {
  String? fallbackPlatform,
}) {
  final platformRaw = '${preview?['platform'] ?? ''}'.trim().toLowerCase();
  final fallback = fallbackPlatform ??
      (defaultTargetPlatform == TargetPlatform.macOS ? 'macos' : 'android');
  final platform = platformRaw == 'macos' || platformRaw == 'mac'
      ? MozeWhatsNewPlatform.macos
      : platformRaw == 'android'
          ? MozeWhatsNewPlatform.android
          : (fallback == 'macos'
              ? MozeWhatsNewPlatform.macos
              : MozeWhatsNewPlatform.android);
  final editionRaw =
      '${preview?['clientType'] ?? about?['clientType'] ?? ''}'.trim().toLowerCase();
  final edition = editionRaw == 'community'
      ? MozeWhatsNewEdition.community
      : MozeWhatsNewEdition.daily;
  final rawBuild = preview?['buildNumber'] ?? about?['versionCode'];
  final parsedBuild = rawBuild is num
      ? rawBuild.toInt()
      : int.tryParse('${rawBuild ?? ''}'.trim());
  final resolvedBuild =
      parsedBuild != null && parsedBuild >= mozeWhatsNewBuild
          ? parsedBuild
          : mozeWhatsNewBuild;
  return MozeWhatsNewContext(
    platform: platform,
    edition: edition,
    build: resolvedBuild,
  );
}

Future<MozeWhatsNewContext> mozeLoadWhatsNewContext(
  MethodChannel channel, {
  bool hasPairedDevice = false,
}) async {
  Map<String, Object?>? about;
  Map<String, Object?>? preview;
  try {
    about = await channel
        .invokeMapMethod<String, Object?>('getAboutInfo')
        .timeout(const Duration(seconds: 2), onTimeout: () => null);
  } catch (e, st) {
          mozeLog.warn('moze_whats_new', 'caught exception in moze_whats_new.Duration', e, st);
        }
  try {
    preview = await channel
        .invokeMapMethod<String, Object?>('getDiagnosticsPreview')
        .timeout(const Duration(seconds: 2), onTimeout: () => null);
  } catch (e, st) {
          mozeLog.warn('moze_whats_new', 'caught exception in moze_whats_new.Duration', e, st);
        }
  return mozeWhatsNewContextFromMaps(about, preview)
      .copyWith(hasPairedDevice: hasPairedDevice);
}

class MozeWhatsNewSeen {
  const MozeWhatsNewSeen({
    required this.seenBuild,
    required this.storageAvailable,
  });

  /// Host does not expose local widget state: auto-showing would repeat on
  /// every launch, so it is skipped. The About page can still open the list.
  static const unavailable =
      MozeWhatsNewSeen(seenBuild: 0, storageAvailable: false);

  final int seenBuild;
  final bool storageAvailable;
}

Future<MozeWhatsNewSeen> mozeLoadWhatsNewSeen(MethodChannel channel) async {
  try {
    final raw = await channel.invokeMapMethod<String, Object?>(
      'getWidgetState',
      {'key': mozeWhatsNewStorageKey},
    ).timeout(const Duration(seconds: 4), onTimeout: () => null);
    if (raw == null) return MozeWhatsNewSeen.unavailable;
    final value = raw['seenBuild'];
    final seen = value is num && value.isFinite && value >= 0
        ? value.toInt()
        : 0;
    return MozeWhatsNewSeen(seenBuild: seen, storageAvailable: true);
  } catch (_) {
    return MozeWhatsNewSeen.unavailable;
  }
}

Future<void> mozeSaveWhatsNewSeen(
  MethodChannel channel, {
  int build = mozeWhatsNewBuild,
}) async {
  try {
    await channel.invokeMethod<void>('saveWidgetState', {
      'key': mozeWhatsNewStorageKey,
      'state': {
        'v': 1,
        'seenBuild': build,
        'seenVersion': mozeWhatsNewVersion,
      },
    }).timeout(const Duration(seconds: 4));
  } catch (e, st) {
          // Local preference only; failure must never block navigation.
          mozeLog.warn('moze_whats_new', 'caught exception in moze_whats_new.Duration', e, st);
        }
}

/// True only for an actual upgrade: a stored state channel that has seen an
/// older build. A newer stored build (rollback) never replays highlights.
bool mozeShouldAutoShowWhatsNew({
  required MozeWhatsNewSeen seen,
  required int currentBuild,
}) =>
    seen.storageAvailable &&
    currentBuild > 0 &&
    seen.seenBuild < currentBuild;

String _l10n(BuildContext context, String en, String zh) =>
    Localizations.maybeLocaleOf(context)
                ?.languageCode
                .toLowerCase()
                .startsWith('zh') ??
            false
        ? zh
        : en;

class _WhatsNewTile extends StatelessWidget {
  const _WhatsNewTile({
    required this.change,
    required this.t,
    required this.onOpen,
    this.keyPrefix = 'whats-new',
  });

  final MozeWhatsNewChange change;
  final MozeInboxText t;
  final VoidCallback onOpen;
  final String keyPrefix;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final zh = t('en', 'zh') == 'zh';
    final title = change.title(zh: zh);
    final body = change.body(zh: zh);
    final action = change.action(zh: zh);
    return Padding(
      padding: const EdgeInsets.only(bottom: 10),
      child: Material(
        color: SurfaceLevel.card.colorOf(scheme),
        shape: AppShape.md,
        clipBehavior: Clip.antiAlias,
        child: Padding(
          padding: const EdgeInsets.fromLTRB(12, 12, 12, 8),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
                Padding(
                  padding: const EdgeInsets.only(top: 2),
                  child: AppIcon(change.icon,
                      size: 22, color: scheme.primary),
                ),
                const SizedBox(width: 10),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        title,
                        style: AppTextStyle.subheadline
                            .of(context, emphasized: true),
                      ),
                      const SizedBox(height: 4),
                      Text(body, style: MozeStyle.metadata(context)),
                    ],
                  ),
                ),
              ]),
              Align(
                alignment: AlignmentDirectional.centerEnd,
                child: TextButton(
                  key: ValueKey('$keyPrefix-open-${change.id}'),
                  onPressed: onOpen,
                  child: Text(action, textAlign: TextAlign.center),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

/// First-launch-after-upgrade dialog. Pops with the picked change, or null
/// when dismissed. At most three changes are passed in.
class MozeWhatsNewDialog extends StatelessWidget {
  const MozeWhatsNewDialog({
    super.key,
    required this.changes,
    this.text,
  });

  final List<MozeWhatsNewChange> changes;
  final MozeInboxText? text;

  @override
  Widget build(BuildContext context) {
    final t = text ?? (en, zh) => _l10n(context, en, zh);
    final theme = Theme.of(context);
    return Dialog(
      key: const ValueKey('whats-new-dialog'),
      insetPadding: const EdgeInsets.symmetric(horizontal: 16, vertical: 24),
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 430),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Flexible(
              child: SingleChildScrollView(
                padding: const EdgeInsets.fromLTRB(20, 18, 20, 4),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Text(
                      t("What's new in Moze $mozeWhatsNewVersion",
                          'Moze $mozeWhatsNewVersion 新功能'),
                      style: theme.textTheme.headlineSmall
                          ?.copyWith(fontWeight: FontWeight.w700),
                    ),
                    const SizedBox(height: 6),
                    Text(
                      t('Only changes relevant to this device are listed.',
                          '这里只列出与这台设备相关的更新。'),
                      style: theme.textTheme.bodyMedium,
                    ),
                    const SizedBox(height: 14),
                    for (final change in changes)
                      _WhatsNewTile(
                        change: change,
                        t: t,
                        keyPrefix: 'whats-new',
                        onOpen: () => Navigator.of(context).pop(change),
                      ),
                  ],
                ),
              ),
            ),
            Padding(
              padding: const EdgeInsets.fromLTRB(20, 6, 20, 14),
              child: FilledButton(
                key: const ValueKey('whats-new-dismiss'),
                onPressed: () => Navigator.of(context).pop(),
                child: Text(t('Got it', '知道了')),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

/// Re-viewable list opened from Help/About. Pops with the picked target.
class MozeWhatsNewPage extends StatelessWidget {
  const MozeWhatsNewPage({
    super.key,
    required this.changes,
    this.text,
  });

  final List<MozeWhatsNewChange> changes;
  final MozeInboxText? text;

  @override
  Widget build(BuildContext context) {
    final t = text ?? (en, zh) => _l10n(context, en, zh);
    final scheme = Theme.of(context).colorScheme;
    return Scaffold(
      appBar: AppBar(
        title: Text(t("What's new in Moze $mozeWhatsNewVersion",
            'Moze $mozeWhatsNewVersion 新功能')),
      ),
      body: SafeArea(
        child: changes.isEmpty
            ? Center(
                child: Padding(
                  padding: const EdgeInsets.all(24),
                  child: Text(
                    t('No upgrade highlights are available for this build.',
                        '当前版本没有可查看的更新亮点。'),
                    textAlign: TextAlign.center,
                    style: TextStyle(color: scheme.onSurfaceVariant),
                  ),
                ),
              )
            : ListView(
                padding: const EdgeInsets.fromLTRB(16, 12, 16, 28),
                children: [
                  Text(
                    t('Only changes relevant to this device are listed. You can reopen this page from Help and about at any time.',
                        '这里只列出与这台设备相关的更新，可随时从帮助与关于重新打开本页。'),
                    style: MozeStyle.metadata(context),
                  ),
                  const SizedBox(height: 12),
                  for (final change in changes)
                    _WhatsNewTile(
                      change: change,
                      t: t,
                      keyPrefix: 'whats-new-page',
                      onOpen: () =>
                          Navigator.of(context).pop<MozeWhatsNewTarget>(change.target),
                    ),
                ],
              ),
      ),
    );
  }
}
