import 'action_schedule_700.dart';

class MozeIntakeMergeSuggestion {
  const MozeIntakeMergeSuggestion({
    required this.existingDraft,
    required this.incomingDraft,
    required this.reason,
    required this.differences,
  });

  final MozeActionDraft existingDraft;
  final MozeActionDraft incomingDraft;
  final String reason;
  final List<MozeActionEditChange> differences;
}

String _normTitle(String s) =>
    s.replaceAll(RegExp(r'\s+'), '').toLowerCase();

bool _sameTopic(String a, String b) {
  final na = _normTitle(a), nb = _normTitle(b);
  if (na.isEmpty || nb.isEmpty) return false;
  if (na == nb) return true;
  final short = na.length < nb.length ? na : nb;
  final long = na.length < nb.length ? nb : na;
  return short.length >= 2 && long.contains(short);
}

/// Suggests merging calendar invite, screenshot or chat intake items that
/// appear to refer to the same activity. Pure suggestion: callers must show
/// the differences and never overwrite silently.
List<MozeIntakeMergeSuggestion> findMozeIntakeMergeSuggestions({
  required MozeActionDraft incoming,
  required List<MozeActionDraft> existing,
}) {
  final out = <MozeIntakeMergeSuggestion>[];
  for (final e in existing) {
    if (e.id == incoming.id || e.workspace != incoming.workspace) continue;
    var score = 0;
    final reasons = <String>[];
    if (_sameTopic(e.title, incoming.title)) {
      score += 2;
      reasons.add('标题相同或相近');
    }
    if (e.startAtMs != null && incoming.startAtMs != null) {
      final diffMin = ((e.startAtMs! - incoming.startAtMs!).abs()) ~/ 60000;
      if (diffMin == 0) {
        score += 2;
        reasons.add('开始时间相同');
      } else if (diffMin <= 120) {
        score += 1;
        reasons.add('开始时间相差 $diffMin 分钟');
      }
    }
    if (e.location != null &&
        e.location!.isNotEmpty &&
        e.location == incoming.location) {
      score += 1;
      reasons.add('地点相同');
    }
    if (score < 2) continue;
    final diffs = <MozeActionEditChange>[];
    if (e.startAtMs != null && incoming.startAtMs != null && e.startAtMs != incoming.startAtMs) {
      diffs.add(MozeActionEditChange('开始时间',
          mozeFormatLocalTime(e.startAtMs!, e.tzOffsetMinutes, date: true),
          mozeFormatLocalTime(incoming.startAtMs!, incoming.tzOffsetMinutes, date: true)));
    }
    if ((e.location ?? '') != (incoming.location ?? '')) {
      diffs.add(MozeActionEditChange('地点', e.location ?? '(无)', incoming.location ?? '(无)'));
    }
    if (e.title != incoming.title) {
      diffs.add(MozeActionEditChange('标题', e.title, incoming.title));
    }
    out.add(MozeIntakeMergeSuggestion(
      existingDraft: e,
      incomingDraft: incoming,
      reason: reasons.join('、'),
      differences: diffs,
    ));
  }
  return out;
}

/// Explicitly user-approved merge: combines materials (deduplicated by id) and
/// only overwrites the fields whose names appear in [overwriteFields].
MozeActionDraft applyMozeIntakeMerge(
  MozeActionDraft target,
  MozeActionDraft incoming, {
  Set<String> overwriteFields = const {},
}) {
  final mergedMaterials = <MozeActionMaterial>[];
  final seen = <String>{};
  for (final m in [...target.materials, ...incoming.materials]) {
    final key = m.id.isNotEmpty ? m.id : (m.path ?? m.title);
    if (seen.add(key)) mergedMaterials.add(m);
  }
  return target.copyWith(
    title: overwriteFields.contains('title') ? incoming.title : target.title,
    startAtMs: overwriteFields.contains('startAtMs') ? incoming.startAtMs : target.startAtMs,
    endAtMs: overwriteFields.contains('endAtMs') ? incoming.endAtMs : target.endAtMs,
    location: overwriteFields.contains('location') ? incoming.location : target.location,
    materials: mergedMaterials,
    confirmed: false,
  );
}
