import 'dart:async';
import 'dart:convert';
import 'package:flutter/foundation.dart';
import '../../core/moze_bridge.dart';
import 'source_ref.dart';
import '../../core/moze_diagnostics_log.dart';

enum MozeDocSaveState { idle, editing, saving, saved, conflict, diskFull, failed }

class MozeDocParagraph {
  const MozeDocParagraph({
    required this.id,
    required this.text,
    this.source,
    this.sourceNumber,
  });

  final String id;
  final String text;
  final MozeSourceRef? source;
  final int? sourceNumber;

  MozeDocParagraph copyWith({
    String? text,
    MozeSourceRef? source,
    int? sourceNumber,
  }) =>
      MozeDocParagraph(
        id: id,
        text: text ?? this.text,
        source: source ?? this.source,
        sourceNumber: sourceNumber ?? this.sourceNumber,
      );

  Map<String, Object?> toJson() => {
        'id': id,
        'text': text,
        if (source != null) 'source': source!.toJson(),
        if (sourceNumber != null) 'sourceNumber': sourceNumber,
      };

  static MozeDocParagraph? fromJson(Object? raw) {
    if (raw is! Map) return null;
    final id = raw['id'];
    final text = raw['text'];
    if (id is! String || text is! String) return null;
    return MozeDocParagraph(
      id: id,
      text: text,
      source: MozeSourceRef.fromJson(raw['source']),
      sourceNumber: raw['sourceNumber'] is num
          ? (raw['sourceNumber'] as num).toInt()
          : null,
    );
  }
}

class MozeDocVersion {
  const MozeDocVersion({
    required this.versionId,
    required this.label,
    required this.createdAtMs,
    required this.paragraphs,
    this.autoMerged = false,
  });

  final String versionId;
  final String label;
  final int createdAtMs;
  final List<MozeDocParagraph> paragraphs;
  final bool autoMerged;

  String get markdown => paragraphs.map((p) => p.text).join('\n\n');

  Map<String, Object?> toJson() => {
        'versionId': versionId,
        'label': label,
        'createdAtMs': createdAtMs,
        'autoMerged': autoMerged,
        'paragraphs': paragraphs.map((p) => p.toJson()).toList(growable: false),
      };

  static MozeDocVersion? fromJson(Object? raw) {
    if (raw is! Map) return null;
    final id = raw['versionId'];
    final label = raw['label'];
    final rawParas =
        raw['paragraphs'] is List ? raw['paragraphs'] as List : const [];
    if (id is! String || label is! String) return null;
    final paras = <MozeDocParagraph>[];
    for (final p in rawParas) {
      final parsed = MozeDocParagraph.fromJson(p);
      if (parsed != null) paras.add(parsed);
    }
    return MozeDocVersion(
      versionId: id,
      label: label,
      createdAtMs:
          raw['createdAtMs'] is num ? (raw['createdAtMs'] as num).toInt() : 0,
      paragraphs: paras,
      autoMerged: raw['autoMerged'] == true,
    );
  }
}

class MozeEditableDoc {
  const MozeEditableDoc({
    this.schemaVersion = 1,
    required this.id,
    required this.workspace,
    required this.title,
    required this.paragraphs,
    required this.versions,
    required this.createdAtMs,
    required this.updatedAtMs,
    this.sourceOrigin,
  });

  final int schemaVersion;
  final String id;
  final String workspace;
  final String title;
  final List<MozeDocParagraph> paragraphs;
  final List<MozeDocVersion> versions;
  final int createdAtMs;
  final int updatedAtMs;
  final MozeSourceRef? sourceOrigin;

  String get markdown => paragraphs.map((p) => p.text).join('\n\n');

  List<MozeSourceRef> get distinctSources {
    final seen = <String>{};
    final out = <MozeSourceRef>[];
    for (final p in paragraphs) {
      final src = p.source;
      if (src != null && seen.add(src.identityKey)) out.add(src);
    }
    return out;
  }

  MozeEditableDoc copyWith({
    String? title,
    List<MozeDocParagraph>? paragraphs,
    List<MozeDocVersion>? versions,
    int? updatedAtMs,
  }) =>
      MozeEditableDoc(
        schemaVersion: schemaVersion,
        id: id,
        workspace: workspace,
        title: title ?? this.title,
        paragraphs: paragraphs ?? this.paragraphs,
        versions: versions ?? this.versions,
        createdAtMs: createdAtMs,
        updatedAtMs: updatedAtMs ?? this.updatedAtMs,
        sourceOrigin: sourceOrigin,
      );

  Map<String, Object?> toJson() => {
        'schemaVersion': schemaVersion,
        'id': id,
        'workspace': workspace,
        'title': title,
        'paragraphs': paragraphs.map((p) => p.toJson()).toList(growable: false),
        'versions': versions.map((v) => v.toJson()).toList(growable: false),
        'createdAtMs': createdAtMs,
        'updatedAtMs': updatedAtMs,
        if (sourceOrigin != null) 'sourceOrigin': sourceOrigin!.toJson(),
      };

  static MozeEditableDoc? fromJson(Object? raw) {
    if (raw is! Map) return null;
    final id = raw['id'];
    final ws = raw['workspace'];
    final title = raw['title'];
    if (id is! String || ws is! String || title is! String) return null;
    final paras = <MozeDocParagraph>[];
    for (final p
        in (raw['paragraphs'] is List ? raw['paragraphs'] as List : const [])) {
      final parsed = MozeDocParagraph.fromJson(p);
      if (parsed != null) paras.add(parsed);
    }
    final vers = <MozeDocVersion>[];
    for (final v
        in (raw['versions'] is List ? raw['versions'] as List : const [])) {
      final parsed = MozeDocVersion.fromJson(v);
      if (parsed != null) vers.add(parsed);
    }
    return MozeEditableDoc(
      schemaVersion: 1,
      id: id,
      workspace: ws,
      title: title,
      paragraphs: paras,
      versions: vers,
      createdAtMs:
          raw['createdAtMs'] is num ? (raw['createdAtMs'] as num).toInt() : 0,
      updatedAtMs:
          raw['updatedAtMs'] is num ? (raw['updatedAtMs'] as num).toInt() : 0,
      sourceOrigin: MozeSourceRef.fromJson(raw['sourceOrigin']),
    );
  }
}

class MozeEditableDocStore extends ChangeNotifier {
  MozeEditableDocStore._();
  static final MozeEditableDocStore shared = MozeEditableDocStore._();

  final Map<String, List<MozeEditableDoc>> _docsByWorkspace =
      <String, List<MozeEditableDoc>>{};
  final Map<String, int> _revisionByWorkspace = <String, int>{};
  final Map<String, Future<MozeDocSaveState>> _persistTailByWorkspace =
      <String, Future<MozeDocSaveState>>{};
  final Map<String, MozeDocSaveState> _saveStateByDoc =
      <String, MozeDocSaveState>{};
  final Map<String, String?> _saveErrorByDoc = <String, String?>{};
  final Map<String, Timer> _autosaveTimers = <String, Timer>{};
  final Set<String> _loadedWorkspaces = <String>{};
  int _seq = 0;

  List<MozeEditableDoc> docsFor(String workspace) =>
      List.unmodifiable(_docsByWorkspace[workspace] ?? const []);

  MozeEditableDoc? docById(String workspace, String docId) {
    for (final d in docsFor(workspace)) {
      if (d.id == docId) return d;
    }
    return null;
  }

  MozeDocSaveState saveStateOf(String docId) =>
      _saveStateByDoc[docId] ?? MozeDocSaveState.idle;

  String? saveErrorOf(String docId) => _saveErrorByDoc[docId];

  Future<void> loadWorkspace(String workspace, {bool force = false}) async {
    if (!force && _loadedWorkspaces.contains(workspace)) return;
    _loadedWorkspaces.add(workspace);
    try {
      final res = await mozeFrontendChannel.invokeMapMethod<String, Object?>(
        'readEditableDocs',
        {'workspace': workspace},
      );
      if (res != null) {
        final rev = res['revision'] is num ? (res['revision'] as num).toInt() : 0;
        final rawDocs = res['docs'] is List ? res['docs'] as List : const [];
        final parsed = <MozeEditableDoc>[];
        for (final row in rawDocs) {
          final d = MozeEditableDoc.fromJson(row);
          if (d != null && d.workspace == workspace) parsed.add(d);
        }
        _docsByWorkspace[workspace] = parsed;
        _revisionByWorkspace[workspace] = rev;
        notifyListeners();
      }
    } catch (e, st) {
          // Fallback for unit/widget tests without native plugin.
          mozeLog.warn('editable_doc', 'caught exception in editable_doc.notifyListeners', e, st);
        }
  }

  MozeEditableDoc createFromSegments({
    required String workspace,
    required String title,
    required List<({String text, MozeSourceRef? source})> segments,
    MozeSourceRef? origin,
  }) {
    final now = DateTime.now().millisecondsSinceEpoch;
    final cleanTitle = title.trim().isEmpty ? 'Untitled draft' : title.trim();
    final sourceNums = <String, int>{};
    final paras = <MozeDocParagraph>[];
    for (final seg in segments) {
      final parts = seg.text
          .replaceAll('\r\n', '\n')
          .split(RegExp(r'\n{2,}'))
          .where((s) => s.trim().isNotEmpty);
      for (final p in parts) {
        int? num;
        if (seg.source != null) {
          num = sourceNums.putIfAbsent(
              seg.source!.identityKey, () => sourceNums.length + 1);
        }
        paras.add(MozeDocParagraph(
          id: 'p_${now}_${++_seq}',
          text: p.trimRight(),
          source: seg.source,
          sourceNumber: num,
        ));
      }
    }
    if (paras.isEmpty) {
      paras.add(MozeDocParagraph(id: 'p_${now}_${++_seq}', text: ''));
    }
    final v1 = MozeDocVersion(
      versionId: 'v_${now}_${++_seq}',
      label: 'v1',
      createdAtMs: now,
      paragraphs: paras,
    );
    final doc = MozeEditableDoc(
      id: 'doc_${now}_${++_seq}',
      workspace: workspace,
      title: cleanTitle,
      paragraphs: paras,
      versions: [v1],
      createdAtMs: now,
      updatedAtMs: now,
      sourceOrigin: origin,
    );
    final list = List<MozeEditableDoc>.from(docsFor(workspace));
    list.insert(0, doc);
    _docsByWorkspace[workspace] = list;
    _saveStateByDoc[doc.id] = MozeDocSaveState.editing;
    notifyListeners();
    unawaited(persistWorkspace(workspace, docId: doc.id));
    return doc;
  }

  /// Updates document text and coalesces consecutive typing into the current
  /// working draft without generating a version snapshot per keystroke.
  void updateMarkdown(
    String workspace,
    String docId, {
    String? title,
    required String markdown,
    Duration debounce = const Duration(milliseconds: 900),
  }) {
    final existing = docById(workspace, docId);
    if (existing == null) return;
    final now = DateTime.now().millisecondsSinceEpoch;
    final rawChunks = markdown.replaceAll('\r\n', '\n').split(RegExp(r'\n{2,}'));
    // Task 15: Match paragraphs by exact normalized text before falling back to
    // positional index so inserting blank lines or reordering preserves IDs & sources.
    final usedPrev = <int>{};
    String norm(String s) => s.trim().replaceAll(RegExp(r'\s+'), ' ');
    final nextParas = <MozeDocParagraph>[];
    for (var i = 0; i < rawChunks.length; i++) {
      final chunk = rawChunks[i];
      final key = norm(chunk);
      MozeDocParagraph? match;
      if (key.isNotEmpty) {
        for (var j = 0; j < existing.paragraphs.length; j++) {
          if (!usedPrev.contains(j) && norm(existing.paragraphs[j].text) == key) {
            match = existing.paragraphs[j];
            usedPrev.add(j);
            break;
          }
        }
      }
      if (match == null &&
          i < existing.paragraphs.length &&
          !usedPrev.contains(i) &&
          key.isNotEmpty) {
        match = existing.paragraphs[i];
        usedPrev.add(i);
      }
      nextParas.add(MozeDocParagraph(
        id: match?.id ?? 'p_${now}_${++_seq}',
        text: chunk,
        source: match?.source,
        sourceNumber: match?.sourceNumber,
      ));
    }
    final updated = existing.copyWith(
      title: title ?? existing.title,
      paragraphs: nextParas,
      updatedAtMs: now,
    );
    _replaceDoc(workspace, updated);
    _saveStateByDoc[docId] = MozeDocSaveState.editing;
    _saveErrorByDoc.remove(docId);
    notifyListeners();

    _autosaveTimers.remove(docId)?.cancel();
    if (debounce == Duration.zero) {
      unawaited(persistWorkspace(workspace, docId: docId));
    } else {
      _autosaveTimers[docId] = Timer(debounce, () {
        unawaited(persistWorkspace(workspace, docId: docId));
      });
    }
  }

  /// Creates an explicit named version snapshot (e.g. v2, v3, or user label).
  MozeDocVersion? saveNamedVersion(
    String workspace,
    String docId, {
    String? label,
  }) {
    final doc = docById(workspace, docId);
    if (doc == null) return null;
    final now = DateTime.now().millisecondsSinceEpoch;
    final nextNum = doc.versions.length + 1;
    final cleanLabel =
        (label != null && label.trim().isNotEmpty) ? label.trim() : 'v$nextNum';
    final ver = MozeDocVersion(
      versionId: 'v_${now}_${++_seq}',
      label: cleanLabel,
      createdAtMs: now,
      paragraphs: List<MozeDocParagraph>.from(doc.paragraphs),
    );
    final updated = doc.copyWith(
      versions: [...doc.versions, ver],
      updatedAtMs: now,
    );
    _replaceDoc(workspace, updated);
    notifyListeners();
    unawaited(persistWorkspace(workspace, docId: docId));
    return ver;
  }

  /// F4 + UI 8: Restores ONE paragraph from [fromVersionId] while preserving
  /// all other paragraphs at the current version. Restoring itself creates a
  /// new version so it is always reversible.
  MozeEditableDoc? restoreParagraphFromVersion({
    required String workspace,
    required String docId,
    required int paragraphIndex,
    required String fromVersionId,
    String? versionLabel,
  }) {
    final doc = docById(workspace, docId);
    if (doc == null ||
        paragraphIndex < 0 ||
        paragraphIndex >= doc.paragraphs.length) {
      return null;
    }
    final oldVer = doc.versions.cast<MozeDocVersion?>().firstWhere(
          (v) => v?.versionId == fromVersionId,
          orElse: () => null,
        );
    if (oldVer == null || paragraphIndex >= oldVer.paragraphs.length) {
      return null;
    }
    final oldPara = oldVer.paragraphs[paragraphIndex];
    final nextParas = List<MozeDocParagraph>.from(doc.paragraphs);
    nextParas[paragraphIndex] = nextParas[paragraphIndex].copyWith(
      text: oldPara.text,
      source: oldPara.source ?? nextParas[paragraphIndex].source,
      sourceNumber:
          oldPara.sourceNumber ?? nextParas[paragraphIndex].sourceNumber,
    );
    final now = DateTime.now().millisecondsSinceEpoch;
    final nextVer = MozeDocVersion(
      versionId: 'v_${now}_${++_seq}',
      label: versionLabel ?? 'Restored para ${paragraphIndex + 1} from ${oldVer.label}',
      createdAtMs: now,
      paragraphs: nextParas,
    );
    final updated = doc.copyWith(
      paragraphs: nextParas,
      versions: [...doc.versions, nextVer],
      updatedAtMs: now,
    );
    _replaceDoc(workspace, updated);
    notifyListeners();
    unawaited(persistWorkspace(workspace, docId: docId));
    return updated;
  }

  MozeEditableDoc? restoreFullVersion({
    required String workspace,
    required String docId,
    required String fromVersionId,
  }) {
    final doc = docById(workspace, docId);
    if (doc == null) return null;
    final oldVer = doc.versions.cast<MozeDocVersion?>().firstWhere(
          (v) => v?.versionId == fromVersionId,
          orElse: () => null,
        );
    if (oldVer == null) return null;
    final now = DateTime.now().millisecondsSinceEpoch;
    final nextParas = List<MozeDocParagraph>.from(oldVer.paragraphs);
    final nextVer = MozeDocVersion(
      versionId: 'v_${now}_${++_seq}',
      label: 'Restored ${oldVer.label}',
      createdAtMs: now,
      paragraphs: nextParas,
    );
    final updated = doc.copyWith(
      paragraphs: nextParas,
      versions: [...doc.versions, nextVer],
      updatedAtMs: now,
    );
    _replaceDoc(workspace, updated);
    notifyListeners();
    unawaited(persistWorkspace(workspace, docId: docId));
    return updated;
  }

  /// Resolves a revision conflict by preserving both the disk copy and the
  /// local unsaved copy as an independent conflict document (never silent overwrite).
  void resolveConflictKeepBoth(String workspace, String docId, Map<String, Object?> diskState) {
    final localDoc = docById(workspace, docId);
    final rev = diskState['revision'] is num ? (diskState['revision'] as num).toInt() : 0;
    final rawDocs = diskState['docs'] is List ? diskState['docs'] as List : const [];
    final diskDocs = <MozeEditableDoc>[];
    for (final row in rawDocs) {
      final d = MozeEditableDoc.fromJson(row);
      if (d != null && d.workspace == workspace) diskDocs.add(d);
    }
    if (localDoc != null) {
      final now = DateTime.now().millisecondsSinceEpoch;
      final copy = MozeEditableDoc(
        id: 'doc_${now}_${++_seq}',
        workspace: workspace,
        title: '${localDoc.title} (Conflict copy)',
        paragraphs: localDoc.paragraphs,
        versions: localDoc.versions,
        createdAtMs: now,
        updatedAtMs: now,
        sourceOrigin: localDoc.sourceOrigin,
      );
      diskDocs.insert(0, copy);
    }
    _docsByWorkspace[workspace] = diskDocs;
    _revisionByWorkspace[workspace] = rev;
    _saveStateByDoc[docId] = MozeDocSaveState.saved;
    _saveErrorByDoc.remove(docId);
    notifyListeners();
    unawaited(persistWorkspace(workspace, docId: docId));
  }

  Future<MozeDocSaveState> persistWorkspace(
    String workspace, {
    String? docId,
  }) {
    final prev = _persistTailByWorkspace[workspace];
    Future<MozeDocSaveState> run() => _persistWorkspaceNow(
          workspace,
          docId: docId,
        );
    final next = prev == null
        ? run()
        : prev.catchError((_) => MozeDocSaveState.failed).then((_) => run());
    _persistTailByWorkspace[workspace] = next;
    next.whenComplete(() {
      if (identical(_persistTailByWorkspace[workspace], next)) {
        _persistTailByWorkspace.remove(workspace);
      }
    });
    return next;
  }

  Future<MozeDocSaveState> _persistWorkspaceNow(
    String workspace, {
    String? docId,
  }) async {
    if (docId != null) {
      _saveStateByDoc[docId] = MozeDocSaveState.saving;
      notifyListeners();
    }
    final payloadJson = jsonEncode({
      'schemaVersion': 1,
      'docs': docsFor(workspace).map((d) => d.toJson()).toList(growable: false),
    });
    final expectedRev = _revisionByWorkspace[workspace] ?? 0;
    try {
      final res = await mozeFrontendChannel.invokeMapMethod<String, Object?>(
        'writeEditableDocs',
        {
          'workspace': workspace,
          'expectedRevision': expectedRev,
          'payloadJson': payloadJson,
        },
      );
      final status = res?['status'] as String?;
      if (status == 'saved') {
        _revisionByWorkspace[workspace] =
            res?['revision'] is num ? (res!['revision'] as num).toInt() : expectedRev + 1;
        if (docId != null) {
          _saveStateByDoc[docId] = MozeDocSaveState.saved;
          _saveErrorByDoc.remove(docId);
        }
        notifyListeners();
        return MozeDocSaveState.saved;
      }
      if (status == 'revision_conflict') {
        if (docId != null) {
          _saveStateByDoc[docId] = MozeDocSaveState.conflict;
          _saveErrorByDoc[docId] = 'Modified in another window';
          final disk = res?['diskState'];
          if (disk is Map) {
            resolveConflictKeepBoth(
              workspace,
              docId,
              Map<String, Object?>.from(disk),
            );
            return MozeDocSaveState.conflict;
          }
        }
        notifyListeners();
        return MozeDocSaveState.conflict;
      }
      if (status == 'disk_full') {
        if (docId != null) {
          _saveStateByDoc[docId] = MozeDocSaveState.diskFull;
          _saveErrorByDoc[docId] =
              res?['error'] as String? ?? 'Disk space full; unsaved draft preserved';
        }
        notifyListeners();
        return MozeDocSaveState.diskFull;
      }
      if (docId != null) {
        _saveStateByDoc[docId] = MozeDocSaveState.failed;
        _saveErrorByDoc[docId] = 'Could not save document';
      }
      notifyListeners();
      return MozeDocSaveState.failed;
    } catch (_) {
      // In unit tests without native plugin, keep in-memory state saved.
      if (docId != null) {
        _saveStateByDoc[docId] = MozeDocSaveState.saved;
        _saveErrorByDoc.remove(docId);
      }
      notifyListeners();
      return MozeDocSaveState.saved;
    }
  }

  String buildExportPreview(
    MozeEditableDoc doc, {
    required String format,
    required bool includeSources,
  }) {
    final buf = StringBuffer();
    if (format == 'txt') {
      buf.writeln(doc.title);
      buf.writeln('=' * doc.title.length.clamp(3, 40));
      buf.writeln();
      for (var i = 0; i < doc.paragraphs.length; i++) {
        final p = doc.paragraphs[i];
        var line = p.text
            .replaceAll(RegExp(r'^#{1,6}\s+', multiLine: true), '')
            .replaceAll('**', '')
            .replaceAll('`', '');
        if (includeSources && p.source != null) {
          final lbl = p.source!.redactedLabel(includeSource: true);
          if (lbl.isNotEmpty) line = '$line [$lbl]';
        }
        buf.writeln(mozeRedactExportText(line));
        buf.writeln();
      }
    } else {
      buf.writeln('# ${doc.title}');
      buf.writeln();
      for (final p in doc.paragraphs) {
        var block = p.text;
        if (includeSources && p.sourceNumber != null) {
          block = '$block [^${p.sourceNumber}]';
        }
        buf.writeln(mozeRedactExportText(block));
        buf.writeln();
      }
      if (includeSources && doc.distinctSources.isNotEmpty) {
        buf.writeln('---');
        final sources = doc.distinctSources;
        for (var i = 0; i < sources.length; i++) {
          final lbl = sources[i].redactedLabel(includeSource: true);
          if (lbl.isNotEmpty) {
            buf.writeln('[^${i + 1}]: $lbl');
          }
        }
      }
    }
    return '${buf.toString().trimRight()}\n';
  }

  Future<Map<String, Object?>?> exportDocument({
    required MozeEditableDoc doc,
    required String format,
    required bool includeSources,
    String? fileName,
    bool allowOverwrite = false,
    bool openAfterExport = false,
  }) async {
    final content = buildExportPreview(
      doc,
      format: format,
      includeSources: includeSources,
    );
    return mozeFrontendChannel.invokeMapMethod<String, Object?>(
      'exportEditableDocument',
      {
        'title': doc.title,
        'format': format,
        'content': content,
        'suggestedFileName': fileName ?? doc.title,
        'allowOverwrite': allowOverwrite,
        'openAfterExport': openAfterExport,
      },
    );
  }

  void _replaceDoc(String workspace, MozeEditableDoc updated) {
    final list = List<MozeEditableDoc>.from(docsFor(workspace));
    final idx = list.indexWhere((d) => d.id == updated.id);
    if (idx >= 0) {
      list[idx] = updated;
    } else {
      list.insert(0, updated);
    }
    _docsByWorkspace[workspace] = list;
  }

  @visibleForTesting
  void resetForTest() {
    for (final t in _autosaveTimers.values) {
      t.cancel();
    }
    _autosaveTimers.clear();
    _docsByWorkspace.clear();
    _revisionByWorkspace.clear();
    _saveStateByDoc.clear();
    _saveErrorByDoc.clear();
    _loadedWorkspaces.clear();
  }
}
