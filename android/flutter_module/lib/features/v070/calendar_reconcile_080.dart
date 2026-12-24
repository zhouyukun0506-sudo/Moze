import 'action_schedule_700.dart';

enum MozeCalendarDiffKind {
  externalUpdated,
  localUnpushed,
  externalDeleted,
  recurrenceExceptionDiff,
}

class MozeCalendarDiffField {
  const MozeCalendarDiffField(this.label, this.before, this.after);

  final String label;
  final String before;
  final String after;
}

class MozeCalendarDiffItem {
  const MozeCalendarDiffItem({
    required this.localEventId,
    required this.deviceEventId,
    required this.title,
    required this.kind,
    required this.fields,
    required this.summary,
  });

  final String localEventId;
  final String deviceEventId;
  final String title;
  final MozeCalendarDiffKind kind;
  final List<MozeCalendarDiffField> fields;
  final String summary;

  String kindLabel({bool zh = true}) => switch (kind) {
        MozeCalendarDiffKind.externalUpdated =>
          zh ? '系统日历外部改期/修改' : 'Changed in system calendar',
        MozeCalendarDiffKind.localUnpushed =>
          zh ? '本地已改未同步' : 'Local edits not synced',
        MozeCalendarDiffKind.externalDeleted =>
          zh ? '系统日历中缺失/已删除' : 'Missing in system calendar',
        MozeCalendarDiffKind.recurrenceExceptionDiff =>
          zh ? '重复规则/单次例外差异' : 'Recurrence / exception diff',
      };
}

String _hm(int ms, int tzOffsetMinutes) {
  final d = DateTime.fromMillisecondsSinceEpoch(ms + tzOffsetMinutes * 60000, isUtc: true);
  String two(int v) => v.toString().padLeft(2, '0');
  return '${d.month}/${d.day} ${two(d.hour)}:${two(d.minute)}';
}

/// Read-only comparison between linked local Moze events and the OS calendar
/// mirror. Never overwrites local records or invents deletions from partial
/// windows or unchecked calendars.
List<MozeCalendarDiffItem> computeMozeCalendarReconcileDiffs({
  required List<MozeScheduleEvent> localEvents,
  required List<MozeScheduleEvent> deviceEvents,
  required Set<String> selectedCalendarIds,
  required int fromMs,
  required int toMs,
}) {
  final byOsId = <String, MozeScheduleEvent>{};
  for (final d in deviceEvents) {
    final id = d.deviceEventId ?? d.uid;
    if (id != null && id.isNotEmpty) byOsId.putIfAbsent(id, () => d);
  }
  final out = <MozeCalendarDiffItem>[];
  for (final e in localEvents) {
    final linkId = e.deviceEventId;
    if (linkId == null || linkId.isEmpty || e.recurrenceSourceId != null) {
      continue;
    }
    final tz = e.tzOffsetMinutes;
    final os = byOsId[linkId];
    if (os == null) {
      final calChecked = e.deviceCalendarId != null &&
          selectedCalendarIds.contains(e.deviceCalendarId);
      final anchor = e.deviceSyncedStartAtMs ?? e.startAtMs;
      if (calChecked && anchor >= fromMs && anchor <= toMs) {
        out.add(MozeCalendarDiffItem(
          localEventId: e.id,
          deviceEventId: linkId,
          title: e.title,
          kind: MozeCalendarDiffKind.externalDeleted,
          summary: '已读取的日历范围内找不到该链接事件（可能在系统日历被删除或移出日历）；本地未自动删除。',
          fields: [
            const MozeCalendarDiffField('存在性', '上次同步存在于系统日历', '本次系统日历回读缺失'),
          ],
        ));
      }
      continue;
    }

    final baseStart = e.deviceSyncedStartAtMs ?? e.startAtMs;
    final baseEnd = e.deviceSyncedEndAtMs ?? e.endAtMs;
    final baseTitle = e.deviceSyncedTitle ?? e.title;
    final baseLoc = e.deviceSyncedLocation ?? e.location ?? '';

    final osChanged = os.startAtMs != baseStart ||
        os.endAtMs != baseEnd ||
        os.title != baseTitle ||
        (os.location ?? '') != baseLoc;

    final fields = <MozeCalendarDiffField>[];
    if (e.startAtMs != os.startAtMs) {
      fields.add(MozeCalendarDiffField(
          '开始时间', '本地 ${_hm(e.startAtMs, tz)}', '系统 ${_hm(os.startAtMs, os.tzOffsetMinutes)}'));
    }
    if (e.endAtMs != os.endAtMs) {
      fields.add(MozeCalendarDiffField(
          '结束时间', '本地 ${_hm(e.endAtMs, tz)}', '系统 ${_hm(os.endAtMs, os.tzOffsetMinutes)}'));
    }
    if (e.title != os.title) {
      fields.add(MozeCalendarDiffField('标题', e.title, os.title));
    }
    if ((e.location ?? '') != (os.location ?? '')) {
      fields.add(MozeCalendarDiffField('地点', e.location ?? '', os.location ?? ''));
    }
    if (fields.isNotEmpty) {
      out.add(MozeCalendarDiffItem(
        localEventId: e.id,
        deviceEventId: linkId,
        title: e.title,
        kind: osChanged
            ? MozeCalendarDiffKind.externalUpdated
            : MozeCalendarDiffKind.localUnpushed,
        summary: osChanged
            ? '系统日历在 Moze 上次同步后被外部修改；以下对照未经静默覆盖。'
            : '本地记录与系统日历不一致（本地有未写入的修改）。',
        fields: fields,
      ));
    }

    final recFields = <MozeCalendarDiffField>[];
    final localRule = (e.rrule ?? '').trim();
    final osRule = (os.rrule ?? '').trim();
    if ((e.isRecurring || localRule.isNotEmpty) && localRule != osRule) {
      recFields.add(MozeCalendarDiffField(
          '重复规则', localRule.isEmpty ? '(无)' : localRule, osRule.isEmpty ? '(无)' : osRule));
    }
    for (final ex in e.excludedOccurrenceStarts) {
      if (ex < fromMs || ex > toMs) continue;
      final stillPresent = deviceEvents.any((d) =>
          d.startAtMs == ex &&
          (d.deviceEventId ?? d.uid) != linkId &&
          d.recurrenceSourceId == 'device:master:$linkId');
      if (stillPresent) {
        recFields.add(MozeCalendarDiffField(
            '重复例外', '本地已排除 ${_hm(ex, tz)}', '系统仍返回该次实例'));
      }
    }
    if (recFields.isNotEmpty) {
      out.add(MozeCalendarDiffItem(
        localEventId: e.id,
        deviceEventId: linkId,
        title: e.title,
        kind: MozeCalendarDiffKind.recurrenceExceptionDiff,
        summary: '重复日程规则或单次例外与系统日历存在差异，需人工确认对齐方向。',
        fields: recFields,
      ));
    }
  }
  return out;
}
