// Moze 0.7.0 intake + real device calendar services.
import 'dart:async';
import 'dart:convert';

import 'package:flutter/foundation.dart';

import 'action_schedule_700.dart';
import 'assistant_store_700.dart';
import 'calendar_reconcile_080.dart';
import 'v070_platform.dart';

/// Native calendar payloads arrive as real lists on macOS and as JSON-encoded
/// arrays on Android. Decode both without turning malformed data into an empty
/// calendar (which would wrongly make busy time look free).
List<Object?> mozeDecodeNativeList(Object? raw) {
  if (raw is List) return raw;
  if (raw is String) {
    final trimmed = raw.trim();
    if (trimmed.isEmpty) {
      throw const FormatException('empty native list payload');
    }
    final decoded = jsonDecode(trimmed);
    if (decoded is List) return decoded;
  }
  throw const FormatException('native list payload is not an array');
}

List<MozeV070CalendarInfo> mozeParseCalendarInfos(Object? raw) {
  final rows = mozeDecodeNativeList(raw);
  final out = <MozeV070CalendarInfo>[];
  for (var index = 0; index < rows.length; index++) {
    final row = rows[index];
    if (row is! Map) {
      throw FormatException('calendar row $index is not an object');
    }
    final info = MozeV070CalendarInfo.fromJson(Map<String, Object?>.from(row));
    if (info.id.trim().isEmpty) {
      throw FormatException('calendar row $index has no id');
    }
    out.add(info);
  }
  return out;
}

List<MozeScheduleEvent> mozeParseDeviceCalendarEvents(
  Object? raw, {
  required String workspace,
  required int tzOffsetMinutes,
}) {
  final rows = mozeDecodeNativeList(raw);
  String? idOf(Object? value) {
    if (value is String) {
      final trimmed = value.trim();
      return trimmed.isEmpty ? null : trimmed;
    }
    if (value is num) return value.toInt().toString();
    return null;
  }

  final out = <MozeScheduleEvent>[];
  for (var index = 0; index < rows.length; index++) {
    final row = rows[index];
    if (row is! Map) {
      throw FormatException('calendar event $index is not an object');
    }
    final m = Map<String, Object?>.from(row);
    final rawStart = m['startAtMs'];
    final rawEnd = m['endAtMs'];
    if (rawStart is! num || rawEnd is! num) {
      throw FormatException('calendar event $index has invalid time range');
    }
    final start = rawStart.toInt();
    final end = rawEnd.toInt();
    if (start <= 0 || end <= start) {
      throw FormatException('calendar event $index has invalid time range');
    }
    final id = m['id'] is String ? m['id'] as String : 'cal_${start}_$end';
    final osEventId = idOf(m['eventId']);
    final calendarId = idOf(m['calendarId']);
    final masterId = idOf(m['masterEventId']);
    final occurrenceStart = m['originalInstanceTimeMs'] is num
        ? (m['originalInstanceTimeMs'] as num).toInt()
        : null;
    final rrule =
        m['rrule'] is String && (m['rrule'] as String).trim().isNotEmpty
            ? (m['rrule'] as String).trim()
            : null;
    out.add(MozeScheduleEvent(
      id: 'device:$id',
      workspace: workspace,
      title: m['title'] is String ? m['title'] as String : '（无标题）',
      startAtMs: start,
      endAtMs: end,
      allDay: m['allDay'] == true,
      kind: MozeScheduleKind.fixed,
      movable: m['availability'] == 'free',
      locked: m['availability'] != 'free',
      tzOffsetMinutes: tzOffsetMinutes,
      source: 'device',
      location: m['location'] is String ? m['location'] as String : null,
      uid: osEventId,
      rrule: rrule,
      recurrenceSourceId: masterId != null && masterId != osEventId
          ? 'device:master:$masterId'
          : null,
      originalOccurrenceStartMs: occurrenceStart,
      deviceEventId: osEventId,
      deviceCalendarId: calendarId,
      deviceSyncedTitle: m['title'] is String ? m['title'] as String : '（无标题）',
      deviceSyncedStartAtMs: start,
      deviceSyncedEndAtMs: end,
      deviceSyncedLocation:
          m['location'] is String ? m['location'] as String : null,
    ));
  }
  return out;
}

class MozeV070Intake {
  MozeV070Intake({
    required this.eventId,
    required this.workspace,
    required this.receivedAtMs,
    required this.text,
    required this.subject,
    required this.files,
    required this.nativePending,
    required this.tzOffsetMinutes,
    this.source = 'share',
  });
  final String eventId;
  final String workspace;
  final int receivedAtMs;
  String text;
  final String subject;
  final List<MozeV070FileContent> files;
  final bool nativePending;
  final int tzOffsetMinutes;
  final String source; // share | pick | clipboard | drop
  bool analyzing = true;
  String? error;
  final List<String> notices = [];
  bool prepared = false;
  bool committing = false;
  String? preparedFrom;
  List<MozeActionDraft> drafts = [];
  final Set<String> selectedDraftIds = {};
  final Map<String, Set<String>> selectedMaterialIds = {};

  bool get hasAnyText =>
      text.trim().isNotEmpty ||
      subject.trim().isNotEmpty ||
      files.any((f) => f.hasText);
  bool get hasUncheckedFiles => files.any((f) =>
      f.kind == 'image_no_text' ||
      f.kind == 'pdf_no_text' ||
      f.kind == 'binary');
  String _fileText(MozeV070FileContent file) => file.pages.isNotEmpty
      ? file.pages
          .map((p) => p.text.trim())
          .where((s) => s.isNotEmpty)
          .join('\n\n')
      : file.text.trim();

  String get summaryText => [
        subject.trim(),
        text.trim(),
        for (final f in files) f.text.trim()
      ].where((s) => s.isNotEmpty).join('\n');
  String get parseSourceText {
    final pieces = <String>[];
    void add(String raw) {
      final value = raw.trim();
      if (value.isNotEmpty && !pieces.contains(value)) pieces.add(value);
    }

    add(text);
    for (final file in files) {
      add(_fileText(file));
    }
    if (pieces.isEmpty) add(subject);
    return pieces.join('\n\n').trim();
  }
}

MozeV070FileContent _contentFromAnalysis(
    MozeV070FileContent base, Map<String, Object?> res) {
  if (res['ok'] == false && res['kind'] == null) {
    return MozeV070FileContent(
      path: base.path,
      name: base.name,
      mime: base.mime,
      bytes: base.bytes,
      sha256: base.sha256,
      sourceUri: base.sourceUri,
      kind: 'error',
      errorCode:
          res['code'] is String ? res['code'] as String : 'content_failed',
      error: res['error'] is String ? res['error'] as String : '无法读取内容',
    );
  }
  final raw = <String, Object?>{
    'path': base.path,
    'name': base.name,
    'mime': base.mime,
    'bytes': base.bytes,
    'sha256': base.sha256,
    if (base.sourceUri != null) 'sourceUri': base.sourceUri,
    ...res,
  };
  return MozeV070FileContent.fromJson(raw);
}

/// Single app-level intake pipeline shared by Android share, pickers, Mac
/// drop/clipboard and manual paste. External text is always passive data.
class MozeV070IntakeController extends ChangeNotifier {
  MozeV070IntakeController._();
  static final MozeV070IntakeController shared = MozeV070IntakeController._();

  final List<MozeV070Intake> _intakes = [];
  final Set<String> _seen = {};
  StreamSubscription<Map<String, Object?>>? _sub;
  bool _initialized = false;
  bool _refreshing = false;
  int _seq = 0;
  String workspaceScope = 'local';
  String? lastError;

  List<MozeV070Intake> get intakes => List.unmodifiable(_intakes);
  List<MozeV070Intake> intakesFor(String workspace) =>
      _intakes.where((i) => i.workspace == workspace).toList(growable: false);
  bool get hasPendingForWorkspace =>
      _intakes.any((i) => i.workspace == workspaceScope);
  List<MozeV070Intake> pendingFor(String workspace) =>
      intakesFor(workspace).where((i) => !i.committing).toList(growable: false);

  void setWorkspace(String workspace) {
    if (workspace == workspaceScope || workspace.trim().isEmpty) return;
    workspaceScope = workspace;
    notifyListeners();
  }

  /// Lets an intake card refresh observers after a partial commit changed the
  /// shared in-memory draft selection without replacing the whole queue.
  void notifyViewChanged() {
    notifyListeners();
  }

  void init({String? workspace}) {
    if (workspace != null) workspaceScope = workspace;
    if (_initialized) return;
    _initialized = true;
    MozeV070Native.init();
    _sub = MozeV070Native.rawEvents.listen((event) {
      if (event['type'] == 'share' && event['event'] is Map) {
        final parsed = MozeV070ShareEvent.fromJson(event['event']);
        if (parsed != null)
          unawaited(_ingestShare(parsed, nativePending: true));
      }
    });
    unawaited(refreshPending());
  }

  Future<void> disposeController() async {
    await _sub?.cancel();
    _sub = null;
    _initialized = false;
  }

  Future<void> refreshPending() async {
    if (_refreshing) return;
    _refreshing = true;
    try {
      final events = await MozeV070Native.instance.takePendingShare();
      for (final e in events) {
        await _ingestShare(e, nativePending: true);
      }
    } finally {
      _refreshing = false;
    }
  }

  Future<void> _ingestShare(MozeV070ShareEvent e,
      {required bool nativePending}) async {
    if (!_seen.add(e.eventId) || _intakes.any((i) => i.eventId == e.eventId))
      return;
    final intake = MozeV070Intake(
      eventId: e.eventId,
      workspace: workspaceScope,
      receivedAtMs: e.receivedAtMs > 0
          ? e.receivedAtMs
          : DateTime.now().millisecondsSinceEpoch,
      text: e.text,
      subject: e.subject,
      files: e.files,
      nativePending: nativePending,
      tzOffsetMinutes:
          e.tzOffsetMinutes ?? DateTime.now().timeZoneOffset.inMinutes,
      source: e.source,
    );
    _intakes.add(intake);
    notifyListeners();
    await _analyzeIntake(intake);
  }

  Future<void> _analyzeIntake(MozeV070Intake intake) async {
    intake.analyzing = true;
    intake.error = null;
    intake.notices.clear();
    intake.prepared = false;
    intake.drafts = [];
    intake.selectedDraftIds.clear();
    intake.selectedMaterialIds.clear();
    notifyListeners();
    if (intake.files.isEmpty) {
      intake.analyzing = false;
      notifyListeners();
      return;
    }
    final analyzed = <MozeV070FileContent>[];
    for (final f in intake.files) {
      try {
        final res = await MozeV070Native.instance
            .analyzeContent(path: f.path, name: f.name, mime: f.mime);
        final parsed = _contentFromAnalysis(f, res);
        analyzed.add(parsed);
        if (parsed.kind == 'image_no_text' ||
            parsed.kind == 'pdf_no_text' ||
            parsed.kind == 'binary' ||
            parsed.kind == 'error') {
          intake.notices.add(
              '${parsed.name}：${parsed.error ?? (parsed.kind == 'image_no_text' ? '无法识别图片文字' : parsed.kind == 'pdf_no_text' ? 'PDF 无可提取文字' : '非文本文件')}，可手动填写');
        }
      } catch (e) {
        analyzed.add(MozeV070FileContent(
          path: f.path,
          name: f.name,
          mime: f.mime,
          bytes: f.bytes,
          sha256: f.sha256,
          kind: 'error',
          errorCode: 'analyze_failed',
          error: '$e',
        ));
      }
    }
    intake.files
      ..clear()
      ..addAll(analyzed);
    intake.analyzing = false;
    notifyListeners();
  }

  /// Re-analyzes one staged file without discarding the rest of the intake.
  Future<void> retryFile(MozeV070Intake intake, int index) async {
    if (index < 0 || index >= intake.files.length) return;
    final old = intake.files[index];
    intake.analyzing = true;
    intake.error = null;
    notifyListeners();
    try {
      final res = await MozeV070Native.instance.analyzeContent(
        path: old.path,
        name: old.name,
        mime: old.mime,
      );
      intake.files[index] = _contentFromAnalysis(old, res);
    } catch (e) {
      intake.files[index] = MozeV070FileContent(
        path: old.path,
        name: old.name,
        mime: old.mime,
        bytes: old.bytes,
        sha256: old.sha256,
        kind: 'error',
        errorCode: 'analyze_failed',
        error: '$e',
      );
    } finally {
      intake.analyzing = false;
      intake.prepared = false;
      intake.drafts = [];
      intake.selectedDraftIds.clear();
      intake.notices
        ..removeWhere((n) => n.startsWith('${old.name}：'))
        ..addAll([
          for (final f in intake.files)
            if (f.kind == 'error' ||
                f.kind == 'image_no_text' ||
                f.kind == 'pdf_no_text' ||
                f.kind == 'binary')
              '${f.name}：${f.error ?? '未识别到可用文字'}，可手动填写',
        ]);
      notifyListeners();
    }
  }

  Future<MozeV070Intake?> pickIntoIntake({String source = 'files'}) async {
    final targetWorkspace = workspaceScope;
    lastError = null;
    final picked = await MozeV070Native.instance.pickFiles(source: source);
    if (picked.cancelled) {
      lastError = picked.error;
      if (lastError != null) notifyListeners();
      return null;
    }
    if (picked.files.isEmpty && picked.text.trim().isEmpty) return null;
    final now = DateTime.now();
    final id = 'pick_${now.microsecondsSinceEpoch}_${++_seq}';
    final intake = MozeV070Intake(
      eventId: id,
      workspace: targetWorkspace,
      receivedAtMs: now.millisecondsSinceEpoch,
      text: picked.text.trim(),
      subject: '',
      files: picked.files,
      nativePending: false,
      tzOffsetMinutes: now.timeZoneOffset.inMinutes,
      source: source == 'clipboard' ? 'clipboard' : 'pick',
    );
    _seen.add(id);
    _intakes.add(intake);
    notifyListeners();
    await _analyzeIntake(intake);
    return intake;
  }

  /// Replaces a staged file whose temporary URI expired or whose content
  /// failed. The rest of the intake, manual text and already edited drafts are
  /// kept so the person can correct one failed source without starting over.
  Future<MozeV070FileContent?> replaceFileFromPicker(
    MozeV070Intake intake,
    int index, {
    String source = 'files',
  }) async {
    if (index < 0 || index >= intake.files.length) return null;
    lastError = null;
    final picked = await MozeV070Native.instance.pickFiles(source: source);
    if (picked.cancelled || picked.files.isEmpty) {
      lastError = picked.error;
      if (lastError != null) notifyListeners();
      return null;
    }
    final replacement = picked.files.first;
    MozeV070FileContent parsed;
    try {
      final res = await MozeV070Native.instance.analyzeContent(
        path: replacement.path,
        name: replacement.name,
        mime: replacement.mime,
      );
      parsed = _contentFromAnalysis(replacement, res);
    } catch (e) {
      parsed = MozeV070FileContent(
        path: replacement.path,
        name: replacement.name,
        mime: replacement.mime,
        bytes: replacement.bytes,
        sha256: replacement.sha256,
        kind: 'error',
        errorCode: 'analyze_failed',
        error: '$e',
      );
    }
    final oldName = intake.files[index].name;
    intake.files[index] = parsed;
    intake.prepared = false;
    intake.preparedFrom = null;
    intake.drafts = [];
    intake.selectedDraftIds.clear();
    intake.selectedMaterialIds.clear();
    intake.notices
      ..removeWhere((n) => n.startsWith('$oldName：'))
      ..addAll([
        if (parsed.kind == 'error' ||
            parsed.kind == 'image_no_text' ||
            parsed.kind == 'pdf_no_text' ||
            parsed.kind == 'binary')
          '${parsed.name}：${parsed.error ?? '未识别到可用文字'}，可手动填写',
      ]);
    notifyListeners();
    return parsed;
  }

  /// Mac drag/drop staging: each item carries a localPath plus optional name/mime.
  Future<MozeV070Intake?> ingestDroppedFiles(
    String workspace,
    List<Map<String, Object?>> dropped, {
    void Function(String eventId)? onCreated,
  }) async {
    final files = <MozeV070FileContent>[];
    final now = DateTime.now();
    for (final row in dropped) {
      final path =
          (row['localPath'] ?? row['local_path'] ?? row['path']) as String?;
      if (path == null || path.isEmpty) continue;
      final name =
          row['name'] is String ? row['name'] as String : path.split('/').last;
      final mime = row['mime'] is String ? row['mime'] as String : '';
      final bytes = row['size'] is num
          ? (row['size'] as num).toInt()
          : (row['bytes'] is num ? (row['bytes'] as num).toInt() : 0);
      final sha = row['sha256'] is String ? row['sha256'] as String : '';
      final uri = (row['sourceUri'] ?? row['uri']) as String?;
      files.add(MozeV070FileContent(
        path: path,
        name: name,
        mime: mime,
        bytes: bytes,
        sha256: sha,
        sourceUri: uri,
      ));
    }
    if (files.isEmpty) return null;
    final id = 'drop_${now.microsecondsSinceEpoch}_${++_seq}';
    final intake = MozeV070Intake(
      eventId: id,
      workspace: workspace,
      receivedAtMs: now.millisecondsSinceEpoch,
      text: '',
      subject: '',
      files: files,
      nativePending: false,
      tzOffsetMinutes: now.timeZoneOffset.inMinutes,
      source: 'drop',
    );
    _seen.add(id);
    _intakes.add(intake);
    onCreated?.call(id);
    notifyListeners();
    await _analyzeIntake(intake);
    return intake;
  }

  /// Chat attachments / camera captures already staged by the native picker.
  /// They enter the same local analyze+preview path and never upload by
  /// themselves.
  Future<MozeV070Intake?> ingestAttachmentRows(
    String workspace,
    List<Map<String, Object?>> rows, {
    String source = 'attachment',
    void Function(String eventId)? onCreated,
  }) async {
    final files = <MozeV070FileContent>[];
    final now = DateTime.now();
    for (final row in rows) {
      final path =
          (row['localPath'] ?? row['local_path'] ?? row['path']) as String?;
      if (path == null || path.trim().isEmpty) continue;
      final name = row['name'] is String && '${row['name']}'.trim().isNotEmpty
          ? '${row['name']}'
          : path.split('/').last;
      final mime = row['mime'] is String ? row['mime'] as String : '';
      final bytes = row['size'] is num
          ? (row['size'] as num).toInt()
          : (row['bytes'] is num ? (row['bytes'] as num).toInt() : 0);
      final sha = row['sha256'] is String ? row['sha256'] as String : '';
      final uri = (row['sourceUri'] ?? row['uri']) as String?;
      files.add(MozeV070FileContent(
        path: path,
        name: name,
        mime: mime,
        bytes: bytes,
        sha256: sha,
        sourceUri: uri,
      ));
    }
    if (files.isEmpty) return null;
    final id = '${source}_${now.microsecondsSinceEpoch}_${++_seq}';
    final intake = MozeV070Intake(
      eventId: id,
      workspace: workspace,
      receivedAtMs: now.millisecondsSinceEpoch,
      text: '',
      subject: '',
      files: files,
      nativePending: false,
      tzOffsetMinutes: now.timeZoneOffset.inMinutes,
      source: source,
    );
    _seen.add(id);
    _intakes.add(intake);
    onCreated?.call(id);
    notifyListeners();
    await _analyzeIntake(intake);
    return intake;
  }

  /// Manual text appended when image/PDF OCR yields nothing usable. The file
  /// stays attached; nothing is uploaded.
  void setManualText(String eventId, String text) {
    final intake = _intakes.where((i) => i.eventId == eventId).firstOrNull;
    if (intake == null) return;
    intake.text = text;
    intake.prepared = false;
    notifyListeners();
  }

  Future<void> dismiss(String eventId) async {
    MozeV070Intake? found;
    for (final i in _intakes) {
      if (i.eventId == eventId) {
        found = i;
        break;
      }
    }
    if (found == null) return;
    _intakes.remove(found);
    if (found.nativePending) {
      await MozeV070Native.instance.ackShare(eventId);
    }
    notifyListeners();
  }

  List<MozeActionMaterial> _materialsFor(MozeV070Intake intake) {
    final out = <MozeActionMaterial>[];
    for (var i = 0; i < intake.files.length; i++) {
      final f = intake.files[i];
      final materialText = f.pages.isNotEmpty
          ? f.pages.map((p) => p.text).join('\n\n').trim()
          : f.text.trim();
      out.add(MozeActionMaterial(
        id: 'mat_file_${i + 1}',
        kind: f.kind,
        title: f.name,
        text: materialText.length > 24000
            ? materialText.substring(0, 24000)
            : materialText,
        page: f.pages.isNotEmpty ? f.pages.first.page : null,
        sourceEventId: intake.eventId,
        path: f.path,
        mime: f.mime,
        bytes: f.bytes,
        sha256: f.sha256,
      ));
    }
    return out;
  }

  Map<String, MozeFieldEvidence> _fileEvidence(MozeV070Intake intake) {
    final out = <String, MozeFieldEvidence>{};
    for (var i = 0; i < intake.files.length; i++) {
      final f = intake.files[i];
      final firstPage =
          f.pages.where((p) => p.text.trim().isNotEmpty).firstOrNull;
      final raw = (firstPage?.text ?? f.text).trim();
      final quote =
          raw.isEmpty ? f.name : raw.substring(0, raw.length.clamp(0, 80));
      out['file_${i + 1}'] = MozeFieldEvidence(
        quote: quote,
        start: 0,
        end: quote.length,
        materialId: 'mat_file_${i + 1}',
        page:
            firstPage?.page ?? (f.pages.isNotEmpty ? f.pages.first.page : null),
      );
    }
    if (intake.subject.trim().isNotEmpty) {
      out['source_subject'] = MozeFieldEvidence(quote: intake.subject.trim());
    }
    return out;
  }

  /// Maps a parsed field quote back to the exact PDF page or OCR region in one
  /// of the attached files. Unknown quotes keep their original text evidence.
  MozeFieldEvidence? _fileEvidenceForQuote(
    MozeV070Intake intake,
    MozeFieldEvidence evidence,
  ) {
    final needle = evidence.quote.trim();
    if (needle.isEmpty) return null;
    String compact(String value) =>
        value.replaceAll(RegExp(r'\s+'), '').toLowerCase();
    final compactNeedle = compact(needle);
    for (var i = 0; i < intake.files.length; i++) {
      final f = intake.files[i];
      final materialId = 'mat_file_${i + 1}';
      for (final page in f.pages) {
        if (page.text.contains(needle) ||
            (compactNeedle.isNotEmpty &&
                compact(page.text).contains(compactNeedle))) {
          return evidence.copyWith(
            materialId: materialId,
            page: page.page,
          );
        }
      }
      for (final region in f.regions) {
        final regionText = region.text.trim();
        if (regionText.isEmpty) continue;
        if (regionText.contains(needle) ||
            needle.contains(regionText) ||
            _sharesEvidenceWords(needle, regionText)) {
          return evidence.copyWith(
            materialId: materialId,
            page: region.page,
            left: region.left,
            top: region.top,
            right: region.right,
            bottom: region.bottom,
          );
        }
      }
    }
    return null;
  }

  bool _sharesEvidenceWords(String a, String b) {
    bool isWord(int c) =>
        (c >= 0x30 && c <= 0x39) ||
        (c >= 0x41 && c <= 0x5a) ||
        (c >= 0x61 && c <= 0x7a) ||
        c >= 0x2e80;
    final aw = <String>{};
    final bw = <String>{};
    for (final run in RegExp(r'[A-Za-z0-9\u4e00-\u9fff]+').allMatches(a)) {
      final s = run.group(0)!;
      if (s.runes.any(isWord)) aw.add(s);
    }
    for (final run in RegExp(r'[A-Za-z0-9\u4e00-\u9fff]+').allMatches(b)) {
      final s = run.group(0)!;
      if (s.runes.any(isWord)) bw.add(s);
    }
    if (aw.isEmpty || bw.isEmpty) return false;
    return aw.any((w) => bw.any((v) => w.contains(v) || v.contains(w)));
  }

  String _draftKey(MozeActionDraft draft) {
    String clean(String? raw) =>
        (raw ?? '').trim().toLowerCase().replaceAll(RegExp(r'\s+'), '');
    final timed = draft.startAtMs != null || draft.deadlineAtMs != null;
    return [
      draft.startAtMs ?? draft.deadlineAtMs ?? '',
      draft.endAtMs ?? '',
      clean(draft.title),
      clean(draft.location),
      draft.followUpAtMs ?? '',
      clean(draft.followUpCondition),
      if (!timed) clean(draft.rawText),
    ].join('|');
  }

  /// Parses editable candidate drafts in memory only. No chat message, system
  /// calendar write or peer transfer happens here.
  List<MozeActionDraft> prepareDrafts(
    MozeV070Intake intake, {
    String? workspace,
    int? nowMs,
    int? tzOffsetMinutes,
    String? sourceOverride,
  }) {
    final ws = workspace ?? intake.workspace;
    final at = nowMs ?? intake.receivedAtMs;
    final tz = tzOffsetMinutes ?? intake.tzOffsetMinutes;
    final override = sourceOverride?.trim() ?? '';
    final sourceText = override.isNotEmpty ? override : intake.parseSourceText;
    final cacheKey =
        override.isNotEmpty ? '\u0001selection\u0001$sourceText' : sourceText;
    if (intake.prepared &&
        intake.preparedFrom == cacheKey &&
        intake.drafts.isNotEmpty) {
      return List.unmodifiable(intake.drafts);
    }
    final materials = _materialsFor(intake);
    final extraEvidence = _fileEvidence(intake);
    var parsed = sourceText.isEmpty
        ? <MozeActionDraft>[]
        : mozeParseActionDrafts(
            sourceText,
            workspace: ws,
            receivedAtMs: at,
            tzOffsetMinutes: tz,
            sourceEventId: intake.eventId,
          );
    if (parsed.isEmpty) {
      final fallbackText = sourceText.isNotEmpty
          ? sourceText
          : (materials.isNotEmpty
              ? '待确认材料：${materials.map((m) => m.title).join("、")}'
              : '');
      if (fallbackText.isNotEmpty) {
        final firstLine = fallbackText.split('\n').first.trim();
        final titleSource = intake.subject.trim().isNotEmpty
            ? intake.subject.trim()
            : firstLine;
        parsed = [
          MozeActionDraft(
            id: '${intake.eventId}_manual',
            workspace: ws,
            rawText: fallbackText,
            receivedAtMs: at,
            tzOffsetMinutes: tz,
            title: titleSource.substring(0, titleSource.length.clamp(0, 48)),
            kind: MozeActionKind.todo,
            needsConfirm: true,
            evidence: extraEvidence,
            materials: materials,
            sourceEventId: intake.eventId,
          ),
        ];
      }
    } else {
      final withMaterials = [
        for (var i = 0; i < parsed.length; i++)
          parsed[i].copyWith(
            materials: [...materials, ...parsed[i].materials],
            evidence: {
              ...extraEvidence,
              for (final entry in parsed[i].evidence.entries)
                entry.key:
                    _fileEvidenceForQuote(intake, entry.value) ?? entry.value,
            },
          ),
      ];
      final seen = <String>{};
      parsed = [
        for (final draft in withMaterials)
          if (seen.add(_draftKey(draft))) draft,
      ];
    }
    intake.drafts = parsed;
    intake.prepared = true;
    intake.preparedFrom = cacheKey;
    intake.selectedDraftIds
      ..clear()
      ..addAll(parsed.map((d) => d.id));
    intake.selectedMaterialIds.clear();
    for (final d in parsed) {
      intake.selectedMaterialIds[d.id] = d.materials.map((m) => m.id).toSet();
    }
    notifyListeners();
    return List.unmodifiable(parsed);
  }

  void updatePreparedDraft(MozeV070Intake intake, MozeActionDraft updated) {
    final i = intake.drafts.indexWhere((d) => d.id == updated.id);
    if (i < 0) return;
    intake.drafts[i] = updated;
    notifyListeners();
  }

  void setDraftSelected(MozeV070Intake intake, String draftId, bool selected) {
    if (selected) {
      intake.selectedDraftIds.add(draftId);
    } else {
      intake.selectedDraftIds.remove(draftId);
    }
    notifyListeners();
  }

  void setMaterialSelected(
    MozeV070Intake intake,
    String draftId,
    String materialId,
    bool selected,
  ) {
    final ids = intake.selectedMaterialIds[draftId] ??= <String>{};
    if (selected) {
      ids.add(materialId);
    } else {
      ids.remove(materialId);
    }
    notifyListeners();
  }

  MozeActionDraft draftWithSelectedMaterials(
    MozeV070Intake intake,
    MozeActionDraft draft,
  ) {
    final selected = intake.selectedMaterialIds[draft.id] ??
        draft.materials.map((m) => m.id).toSet();
    return draft.copyWith(
      materials: [
        for (final m in draft.materials)
          if (selected.contains(m.id)) m,
      ],
    );
  }

  /// Converts a bounded intake into editable drafts in the given workspace.
  /// Idempotent by event identity: repeating never creates duplicate drafts.
  Future<List<MozeActionDraft>> createDrafts(
    MozeV070Intake intake, {
    String? workspace,
    int? nowMs,
    int? tzOffsetMinutes,
  }) async {
    final store = MozeAssistant700Store.shared;
    final ws = workspace ?? intake.workspace;
    await store.ensureLoaded(ws);
    final at = nowMs ?? intake.receivedAtMs;
    final tz = tzOffsetMinutes ?? intake.tzOffsetMinutes;
    final existing = store
        .draftsFor(ws)
        .where((d) => d.sourceEventId == intake.eventId)
        .toList();
    if (existing.isNotEmpty) {
      await dismiss(intake.eventId);
      return existing;
    }
    final parsed = prepareDrafts(
      intake,
      workspace: ws,
      nowMs: at,
      tzOffsetMinutes: tz,
    );
    if (parsed.isEmpty) {
      throw ArgumentError('没有可解析的文字，请手动填写事项');
    }
    final toStore = [
      for (final d in parsed)
        if (intake.selectedDraftIds.isEmpty ||
            intake.selectedDraftIds.contains(d.id))
          draftWithSelectedMaterials(intake, d),
    ];
    for (final d in toStore) {
      await store.addDraft(ws, d);
    }
    await dismiss(intake.eventId);
    return toStore;
  }
}

/// Device calendar mirror: real permission state, read-only busy/title/location,
/// and verified writes through the platform bridge.
class MozeV070CalendarService extends ChangeNotifier {
  MozeV070CalendarService._();
  static final MozeV070CalendarService shared = MozeV070CalendarService._();

  bool _initialized = false;
  bool loading = false;
  bool _refreshQueued = false;
  bool available = true;
  bool readGranted = false;
  bool writeGranted = false;
  String? platform;
  String? error;
  int? lastSyncAtMs;
  int readPastDays = 1;
  int readFutureDays = 14;
  final List<MozeV070CalendarInfo> calendars = [];
  final Set<String> selectedCalendarIds = {};
  bool _selectionInitialized = false;
  List<MozeScheduleEvent> deviceEvents = const [];
  bool readOnlyMode = false;
  List<MozeCalendarDiffItem> reconcileDiffs = const [];
  int? _lastReadFromMs;
  int? _lastReadToMs;
  String _workspace = 'local';

  Map<String, Object?> get statusMap => {
        'platform': platform,
        'available': available,
        'readGranted': readGranted,
        'writeGranted': writeGranted,
      };

  Future<Map<String, Object?>> permissionStateOrRefresh() async {
    final res = await MozeV070Native.instance.calendarStatus();
    platform = res['platform'] as String? ?? platform;
    available = res['available'] != false;
    readGranted = res['readGranted'] == true;
    writeGranted = res['writeGranted'] == true;
    notifyListeners();
    return res;
  }

  Future<void> ensureLoaded(String workspace) async {
    if (_initialized && _workspace == workspace) return;
    _workspace = workspace;
    _initialized = true;
    await refresh(workspace: workspace);
  }

  Future<void> refresh({String? workspace}) async {
    final ws = workspace ?? _workspace;
    _workspace = ws;
    readOnlyMode = MozeAssistant700Store.shared.assistantSettingsFor(ws)['calendarReadOnly'] == true;
    if (loading) {
      _refreshQueued = true;
      return;
    }
    loading = true;
    notifyListeners();
    try {
      final status = await MozeV070Native.instance.calendarStatus();
      platform = status['platform'] as String?;
      available = status['available'] != false;
      readGranted = status['readGranted'] == true;
      writeGranted = status['writeGranted'] == true;
      if (!available) {
        error = '当前平台没有可用系统日历';
        _clearRestrictedCalendarData(ws);
        notifyListeners();
        return;
      }
      if (!readGranted) {
        error = '未授权读取系统日历；不会把未授权当作空闲';
        _clearRestrictedCalendarData(ws);
        notifyListeners();
        return;
      }
      final calRes = await MozeV070Native.instance.listCalendars();
      if (calRes['ok'] != true) {
        error = (calRes['error'] as String?) ?? '读取系统日历列表失败';
        _clearRestrictedCalendarData(ws);
        notifyListeners();
        return;
      }
      final parsedCalendars = mozeParseCalendarInfos(calRes['calendars']);
      calendars
        ..clear()
        ..addAll(parsedCalendars);
      final validIds = calendars.map((c) => c.id).toSet();
      selectedCalendarIds.removeWhere((id) => !validIds.contains(id));
      if (!_selectionInitialized) {
        // Privacy-minimal default: read the primary calendar first. Once the
        // person changes the selection, an empty set means "read none".
        final primary = calendars.where((c) => c.primary).firstOrNull;
        if (primary != null) {
          selectedCalendarIds.add(primary.id);
        } else if (calendars.isNotEmpty) {
          selectedCalendarIds.add(calendars.first.id);
        }
        _selectionInitialized = true;
      }
      if (selectedCalendarIds.isEmpty) {
        reconcileDiffs = const [];
        // An explicit empty selection must never fall back to "all calendars".
        // Clearing derived data also stops conflict checks from treating
        // unread calendars as free time.
        deviceEvents = const [];
        MozeAssistant700Store.shared.setDeviceEvents(ws, const []);
        error = '未选择要读取的系统日历；不会把未选日历当作空闲';
        lastSyncAtMs = DateTime.now().millisecondsSinceEpoch;
        return;
      }
      final now = DateTime.now().millisecondsSinceEpoch;
      final fromMs = now - readPastDays * 24 * 3600 * 1000;
      final toMs = now + readFutureDays * 24 * 3600 * 1000;
      _lastReadFromMs = fromMs;
      _lastReadToMs = toMs;
      final res = await MozeV070Native.instance.readCalendar(
        fromMs: fromMs,
        toMs: toMs,
        calendarIds: selectedCalendarIds.toList(),
      );
      if (res['ok'] != true) {
        error = (res['error'] as String?) ?? '读取系统日历失败';
        _clearRestrictedCalendarData(ws, keepCalendars: true);
        notifyListeners();
        return;
      }
      final list = mozeParseDeviceCalendarEvents(
        res['events'],
        workspace: ws,
        tzOffsetMinutes: DateTime.now().timeZoneOffset.inMinutes,
      );
      deviceEvents = List.unmodifiable(list);
      error = null;
      lastSyncAtMs = res['readAtMs'] is num
          ? (res['readAtMs'] as num).toInt()
          : DateTime.now().millisecondsSinceEpoch;
      MozeAssistant700Store.shared.setDeviceEvents(ws, deviceEvents);
      reconcileDiffs = computeMozeCalendarReconcileDiffs(
        localEvents: MozeAssistant700Store.shared.eventsFor(ws),
        deviceEvents: deviceEvents,
        selectedCalendarIds: Set<String>.from(selectedCalendarIds),
        fromMs: fromMs,
        toMs: toMs,
      );
    } catch (e) {
      error = '读取系统日历失败：$e';
      _clearRestrictedCalendarData(ws);
    } finally {
      loading = false;
      notifyListeners();
      if (_refreshQueued) {
        _refreshQueued = false;
        unawaited(refresh(workspace: _workspace));
      }
    }
  }

  void _clearRestrictedCalendarData(
    String workspace, {
    bool keepCalendars = false,
  }) {
    reconcileDiffs = const [];
    _lastReadFromMs = null;
    _lastReadToMs = null;
    if (!keepCalendars) {
      calendars.clear();
      selectedCalendarIds.clear();
      _selectionInitialized = false;
    }
    deviceEvents = const [];
    MozeAssistant700Store.shared.setDeviceEvents(workspace, const []);
  }

  Future<void> setReadOnlyMode(String workspace, bool enabled) async {
    readOnlyMode = enabled;
    notifyListeners();
    await MozeAssistant700Store.shared
        .updateAssistantSettings(workspace, {'calendarReadOnly': enabled});
  }

  void recomputeDiffs(String workspace) {
    final fromMs = _lastReadFromMs;
    final toMs = _lastReadToMs;
    if (fromMs == null || toMs == null || !readGranted) {
      reconcileDiffs = const [];
    } else {
      reconcileDiffs = computeMozeCalendarReconcileDiffs(
        localEvents: MozeAssistant700Store.shared.eventsFor(workspace),
        deviceEvents: deviceEvents,
        selectedCalendarIds: Set<String>.from(selectedCalendarIds),
        fromMs: fromMs,
        toMs: toMs,
      );
    }
    notifyListeners();
  }

  bool _isReadOnlyMode(String workspace) {
    final stored = MozeAssistant700Store.shared.assistantSettingsFor(workspace)['calendarReadOnly'] == true;
    if (stored) readOnlyMode = true;
    return readOnlyMode || stored;
  }

  Future<Map<String, Object?>> requestPermission() async {
    final res = await MozeV070Native.instance.requestCalendarPermission();
    readGranted = res['readGranted'] == true;
    writeGranted = res['writeGranted'] == true;
    available = res['available'] != false;
    platform = res['platform'] as String?;
    if (readGranted) await refresh(workspace: _workspace);
    return res;
  }

  Future<void> setCalendarSelected(String calendarId, bool selected) async {
    _selectionInitialized = true;
    if (selected) {
      selectedCalendarIds.add(calendarId);
    } else {
      selectedCalendarIds.remove(calendarId);
    }
    await refresh(workspace: _workspace);
  }

  Future<void> setReadRange({
    required int pastDays,
    required int futureDays,
  }) async {
    readPastDays = pastDays.clamp(0, 30);
    readFutureDays = futureDays.clamp(1, 90);
    await refresh(workspace: _workspace);
  }

  @visibleForTesting
  void resetForTest() {
    _initialized = false;
    loading = false;
    _refreshQueued = false;
    available = true;
    readGranted = false;
    writeGranted = false;
    platform = null;
    error = null;
    lastSyncAtMs = null;
    readPastDays = 1;
    readFutureDays = 14;
    calendars.clear();
    selectedCalendarIds.clear();
    _selectionInitialized = false;
    deviceEvents = const [];
    _workspace = 'local';
    readOnlyMode = false;
    reconcileDiffs = const [];
    _lastReadFromMs = null;
    _lastReadToMs = null;
  }

  /// Writes a local event to a real device calendar and records its verified
  /// OS identity. Returns the native result; callers must check `ok`.
  Future<Map<String, Object?>> writeEventToSystem(
    String workspace,
    MozeScheduleEvent event, {
    required String calendarId,
    bool wholeSeries = false,
    bool confirmedSingle = false,
    bool confirmedShared = false,
    int? expectedStartAtMs,
  }) async {
    if (_isReadOnlyMode(workspace)) {
      return const {
        'ok': false,
        'status': 'read_only_mode',
        'code': 'read_only_mode',
        'error': '系统日历处于只读模式，未写入系统日历（仅可读取对账）。',
      };
    }
    final store = MozeAssistant700Store.shared;
    final isGeneratedOccurrence = event.id.contains('#occ#');
    final masterId = event.recurrenceSourceId ??
        (isGeneratedOccurrence ? event.id.split('#occ#').first : event.id);
    final storedMaster = store.eventById(workspace, masterId);
    final storedSelf = store.eventById(workspace, event.id);
    final parsedOccurrence = event.originalOccurrenceStartMs ??
        (isGeneratedOccurrence
            ? int.tryParse(event.id.split('#occ#').last)
            : null);
    final occurrenceStart = confirmedSingle
        ? (parsedOccurrence ??
            ((event.isRecurring || storedMaster?.isRecurring == true)
                ? event.startAtMs
                : null))
        : null;
    final targetMaster = storedMaster ?? storedSelf ?? event;
    final existingId = targetMaster.deviceEventId ??
        storedSelf?.deviceEventId ??
        event.deviceEventId;
    final action = existingId == null ? 'create' : 'update';
    if (action == 'create' && occurrenceStart != null) {
      return const {
        'ok': false,
        'status': 'master_not_linked',
        'error': '这个重复系列还没有写入系统日历；请先写入整个系列，再修改单次。',
      };
    }
    if (action == 'update' &&
        targetMaster.deviceCalendarId != null &&
        targetMaster.deviceCalendarId!.isNotEmpty &&
        calendarId != targetMaster.deviceCalendarId) {
      return const {
        'ok': false,
        'status': 'calendar_changed',
        'error': '目标系统日历已改变；请先移除旧副本，再重新写入。',
      };
    }
    final fieldEvent =
        (action == 'create' || wholeSeries || occurrenceStart == null)
            ? targetMaster
            : event;
    final reminderMinutes = <int>[];
    for (final r in fieldEvent.reminders.where((r) => r.active)) {
      // Fixed-clock follow-ups are owned by Moze's reminder scheduler. Turning
      // their absolute time into a recurring calendar-relative alarm would
      // repeat the first occurrence's alert at every later instance.
      if (fieldEvent.isRecurring && r.fixedClock) continue;
      final minutes = ((fieldEvent.startAtMs - r.atMs) / 60000).round();
      if (minutes >= 0 && minutes <= 10080) reminderMinutes.add(minutes);
    }
    if (reminderMinutes.isEmpty && fieldEvent.travelMinutes > 0) {
      reminderMinutes
          .add(fieldEvent.travelMinutes + fieldEvent.earlyArrivalMinutes);
      reminderMinutes.add(fieldEvent.earlyArrivalMinutes);
    }
    final args = <String, Object?>{
      'action': action,
      'eventId': existingId,
      'calendarId': calendarId,
      'title': fieldEvent.title,
      'startAtMs': fieldEvent.startAtMs,
      'endAtMs': fieldEvent.endAtMs,
      'allDay': fieldEvent.allDay,
      'location': fieldEvent.location ?? '',
      'description': '由 Moze 个人安排创建',
      'reminderMinutes': reminderMinutes.toSet().toList(),
      'rrule': occurrenceStart != null ? '' : (fieldEvent.rrule?.trim() ?? ''),
      if (occurrenceStart != null) 'occurrenceStartAtMs': occurrenceStart,
      'wholeSeries': wholeSeries,
      'confirmedSingle': confirmedSingle,
      'confirmedShared': confirmedShared,
    };
    if (existingId != null) {
      // Compare the live OS event with the exact version last read or written;
      // an external edit must stop this old confirmation.
      final expectedTitle = targetMaster.deviceSyncedTitle;
      final expectedStart =
          targetMaster.deviceSyncedStartAtMs ?? expectedStartAtMs;
      final expectedEnd = targetMaster.deviceSyncedEndAtMs;
      final expectedLocation = targetMaster.deviceSyncedLocation;
      if (expectedTitle != null) args['expectedTitle'] = expectedTitle;
      if (expectedStart != null) args['expectedStartAtMs'] = expectedStart;
      if (expectedEnd != null) args['expectedEndAtMs'] = expectedEnd;
      if (expectedLocation != null) {
        args['expectedLocation'] = expectedLocation;
      }
      if (targetMaster.deviceCalendarId != null &&
          targetMaster.deviceCalendarId!.isNotEmpty) {
        args['expectedCalendarId'] = targetMaster.deviceCalendarId;
      }
      args['expectedRrule'] = targetMaster.rrule?.trim() ?? '';
    }
    final res = await MozeV070Native.instance.writeCalendarEvent(args);
    if (res['ok'] == true && res['status'] == 'saved') {
      final verified = res['verified'] is Map
          ? Map<String, Object?>.from(res['verified'] as Map)
          : const <String, Object?>{};
      final savedId = res['eventId']?.toString();
      final exceptionId = res['exceptionEventId']?.toString();
      final verifiedStart = verified['startAtMs'] is num
          ? (verified['startAtMs'] as num).toInt()
          : fieldEvent.startAtMs;
      final verifiedEnd = verified['endAtMs'] is num
          ? (verified['endAtMs'] as num).toInt()
          : fieldEvent.endAtMs;
      final verifiedTitle = verified['title'] is String
          ? verified['title'] as String
          : fieldEvent.title;
      final verifiedLocation = verified['location'] is String
          ? verified['location'] as String
          : fieldEvent.location;
      if (occurrenceStart != null) {
        MozeScheduleEvent? exception = store
            .eventsFor(workspace)
            .where((e) =>
                e.recurrenceSourceId == targetMaster.id &&
                e.originalOccurrenceStartMs == occurrenceStart)
            .firstOrNull;
        exception ??= await store.createRecurrenceException(
          workspace,
          targetMaster.id,
          occurrenceStart,
          newStartAtMs: fieldEvent.startAtMs,
          title: fieldEvent.title,
          location: fieldEvent.location,
        );
        final linkedId = exceptionId ?? savedId;
        if (linkedId != null && linkedId.isNotEmpty) {
          await store.upsertEvent(
            workspace,
            exception.copyWith(
              deviceEventId: linkedId,
              deviceCalendarId: calendarId,
              deviceSyncedTitle: verifiedTitle,
              deviceSyncedStartAtMs: verifiedStart,
              deviceSyncedEndAtMs: verifiedEnd,
              deviceSyncedLocation: verifiedLocation,
            ),
          );
        }
      } else if (savedId != null && savedId.isNotEmpty) {
        await store.upsertEvent(
          workspace,
          targetMaster.copyWith(
            deviceEventId: savedId,
            deviceCalendarId: calendarId,
            deviceSyncedTitle: verifiedTitle,
            deviceSyncedStartAtMs: verifiedStart,
            deviceSyncedEndAtMs: verifiedEnd,
            deviceSyncedLocation: verifiedLocation,
          ),
        );
      }
      await refresh(workspace: workspace);
    }
    return res;
  }

  Future<Map<String, Object?>> removeEventFromSystem(
    String workspace,
    MozeScheduleEvent event, {
    bool wholeSeries = false,
    bool confirmedSingle = false,
    bool confirmedShared = false,
    int? occurrenceStartAtMs,
  }) async {
    if (_isReadOnlyMode(workspace)) {
      return const {
        'ok': false,
        'status': 'read_only_mode',
        'code': 'read_only_mode',
        'error': '系统日历处于只读模式，未删除或修改系统日历事件。',
      };
    }
    final store = MozeAssistant700Store.shared;
    final isGenerated = event.id.contains('#occ#');
    final masterId = event.recurrenceSourceId ??
        (isGenerated ? event.id.split('#occ#').first : event.id);
    final storedMaster = store.eventById(workspace, masterId);
    final target = storedMaster ?? event;
    final id = target.deviceEventId ?? event.deviceEventId;
    if (id == null || id.isEmpty) {
      return const {
        'ok': false,
        'status': 'not_linked',
        'error': '这条安排尚未写入系统日历'
      };
    }
    final resolvedOccurrence = occurrenceStartAtMs ??
        event.originalOccurrenceStartMs ??
        (isGenerated ? int.tryParse(event.id.split('#occ#').last) : null);
    final args = <String, Object?>{
      'action': 'delete',
      'eventId': id,
      'expectedStartAtMs': target.deviceSyncedStartAtMs ?? target.startAtMs,
      'wholeSeries': wholeSeries,
      'confirmedSingle': confirmedSingle,
      'confirmedShared': confirmedShared,
      if (resolvedOccurrence != null && !wholeSeries)
        'occurrenceStartAtMs': resolvedOccurrence,
      if (target.deviceSyncedTitle != null)
        'expectedTitle': target.deviceSyncedTitle,
      if (target.deviceSyncedEndAtMs != null)
        'expectedEndAtMs': target.deviceSyncedEndAtMs,
      if (target.deviceSyncedLocation != null)
        'expectedLocation': target.deviceSyncedLocation,
      if (target.deviceCalendarId != null)
        'expectedCalendarId': target.deviceCalendarId,
      'expectedRrule': target.rrule?.trim() ?? '',
    };
    final res = await MozeV070Native.instance.writeCalendarEvent(args);
    if (res['ok'] == true && res['status'] == 'deleted') {
      if (wholeSeries || resolvedOccurrence == null) {
        await store.upsertEvent(
            workspace, target.copyWith(clearDeviceLink: true));
      } else {
        final localException = store
            .eventsFor(workspace)
            .where((e) =>
                e.recurrenceSourceId == target.id &&
                e.originalOccurrenceStartMs == resolvedOccurrence)
            .firstOrNull;
        if (localException != null && localException.deviceEventId != null) {
          await store.upsertEvent(
            workspace,
            localException.copyWith(clearDeviceLink: true),
          );
        }
      }
      await refresh(workspace: workspace);
    }
    return res;
  }
}
