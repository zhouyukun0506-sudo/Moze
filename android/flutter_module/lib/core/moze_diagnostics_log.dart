import 'dart:collection';
import 'dart:io';

/// A single redacted diagnostic event stored in the in-memory ring buffer.
class MozeDiagnosticEntry {
  const MozeDiagnosticEntry({
    required this.timestamp,
    required this.level,
    required this.tag,
    required this.message,
    this.errorType,
    this.stackTop,
  });

  final DateTime timestamp;
  final String level;
  final String tag;
  final String message;
  final String? errorType;
  final String? stackTop;

  String format() {
    final ts = timestamp.toUtc().toIso8601String();
    final buffer = StringBuffer('[$ts] $level $tag: $message');
    if (errorType != null && errorType!.isNotEmpty) {
      buffer.write(' (type: $errorType');
      if (stackTop != null && stackTop!.isNotEmpty) {
        buffer.write(', at: $stackTop');
      }
      buffer.write(')');
    }
    return buffer.toString();
  }
}

/// In-memory ring buffer for non-fatal failures and caught exceptions.
///
/// Raw [Object.toString] payloads are deliberately never exported: exception
/// messages frequently contain local paths, prompt text or credentials. Only
/// caller-supplied context labels (redacted again on write), the runtime type
/// and a sanitized source frame are retained.
class MozeDiagnosticsLog {
  MozeDiagnosticsLog({this.capacity = 800, this.maxFileBytes = 512 * 1024});

  final int capacity;
  final int maxFileBytes;
  final ListQueue<MozeDiagnosticEntry> _entries =
      ListQueue<MozeDiagnosticEntry>();
  File? _diskFile;
  Future<void> _writeChain = Future<void>.value();

  /// Attaches a size-capped rolling file on disk so redacted crash/error
  /// breadcrumbs survive process termination.
  void attachFile(String path) {
    final trimmed = path.trim();
    if (trimmed.isEmpty) return;
    _diskFile = File(trimmed);
  }

  /// Attaches a rolling diagnostics log under [Directory.systemTemp].
  void attachSystemTempFile(String filename) {
    final trimmed = filename.trim();
    if (trimmed.isEmpty) return;
    attachFile('${Directory.systemTemp.path}/$trimmed');
  }

  List<MozeDiagnosticEntry> get entries =>
      List<MozeDiagnosticEntry>.unmodifiable(_entries);

  int get length => _entries.length;

  void info(String tag, String message) {
    _add('INFO', tag, message, null, null);
  }

  void warn(String tag, String message, [Object? error, StackTrace? stack]) {
    _add('WARN', tag, message, error, stack);
  }

  void error(String tag, String message, [Object? error, StackTrace? stack]) {
    _add('ERROR', tag, message, error, stack);
  }

  void _add(String level, String tag, String message, Object? error,
      StackTrace? stack) {
    final safeTag = _redact(tag, maxLength: 60);
    final safeMessage = _redact(message, maxLength: 180);
    final errorType = error?.runtimeType.toString();
    final stackTop = _firstFrame(stack);
    while (_entries.length >= capacity && _entries.isNotEmpty) {
      _entries.removeFirst();
    }
    final entry = MozeDiagnosticEntry(
      timestamp: DateTime.now(),
      level: level,
      tag: safeTag,
      message: safeMessage,
      errorType: errorType,
      stackTop: stackTop,
    );
    _entries.addLast(entry);
    final file = _diskFile;
    if (file != null) {
      final line = '${entry.format()}\n';
      _writeChain = _writeChain.then((_) async {
        try {
          if (!file.parent.existsSync()) {
            file.parent.createSync(recursive: true);
          }
          if (file.existsSync() && file.lengthSync() > maxFileBytes) {
            final bytes = file.readAsBytesSync();
            final keepFrom = bytes.length ~/ 2;
            file.writeAsBytesSync(bytes.sublist(keepFrom), flush: true);
          }
          file.writeAsStringSync(line, mode: FileMode.append, flush: level == 'ERROR');
        } catch (err) {
          // Never recurse into mozeLog if disk logging fails.
          stderr.writeln('MozeDiagnosticsLog write failed: ${err.runtimeType}');
        }
      });
    }
  }

  String? _firstFrame(StackTrace? stack) {
    if (stack == null) return null;
    for (final line in stack.toString().split('\n')) {
      final trimmed = line.trim();
      if (trimmed.isEmpty) continue;
      if (trimmed.contains('package:flutter/') ||
          trimmed.contains('dart:async') ||
          trimmed.contains('dart:isolate')) {
        continue;
      }
      return _redact(trimmed, maxLength: 110);
    }
    return null;
  }

  String _redact(String input, {required int maxLength}) {
    var value = input.replaceAll('\n', ' ').replaceAll('\r', ' ');
    value = value.replaceAll(RegExp(r'https?://[^\s]+'), '<url>');
    value = value.replaceAll(RegExp(r'/(?:Users|private|var|Volumes)/[^\s,;)]+'), '<path>');
    value = value.replaceAll(RegExp(r'[A-Za-z]:\\[^\s,;)]+'), '<path>');
    value = value.replaceAll(RegExp(r'sk-[A-Za-z0-9_-]+'), '<redacted>');
    value = value.replaceAll(RegExp(r'Bearer\s+\S+', caseSensitive: false), 'Bearer <redacted>');
    value = value.replaceAll(RegExp(r'(token|password|secret|key)=\S+', caseSensitive: false), r'$1=<redacted>');
    value = value.replaceAll(RegExp(r'\s+'), ' ').trim();
    if (value.length > maxLength) {
      value = '${value.substring(0, maxLength)}…';
    }
    return value;
  }

  /// Formats recent events for explicit user-initiated export.
  String exportText({int maxEntries = 80}) {
    final list = _entries.toList(growable: false);
    final start = list.length > maxEntries ? list.length - maxEntries : 0;
    final lines = <String>[
      'Local diagnostic events (showing ${list.length - start} of ${list.length}):',
      if (list.isEmpty) '(none)',
      for (var i = start; i < list.length; i++) list[i].format(),
    ];
    return lines.join('\n');
  }

  void clearForTest() => _entries.clear();
}

/// Shared application diagnostics log.
final MozeDiagnosticsLog mozeLog = MozeDiagnosticsLog();
