// Moze 0.7.0 (700) platform bridge: Android/macOS share intake, offline content
// extraction, device calendar, watch sources, Companion delegation, speech/TTS
// and local reminders. All calls reuse the shared frontend MethodChannel so the
// channel-parity check covers every method on both platforms.
import 'dart:async';

import 'package:flutter/services.dart';

import '../../core/moze_bridge.dart';

const EventChannel mozeV070EventsChannel =
    EventChannel('com.openmausbot.android/frontend/v070-events');

class MozeV070FileContent {
  const MozeV070FileContent({
    required this.path,
    required this.name,
    required this.mime,
    required this.bytes,
    required this.sha256,
    this.text = '',
    this.kind = 'unknown',
    this.pages = const [],
    this.regions = const [],
    this.errorCode,
    this.error,
    this.sourceUri,
    this.ocrWidth,
    this.ocrHeight,
  });
  final String path;
  final String name;
  final String mime;
  final int bytes;
  final String sha256;
  final String text;
  final String kind; // text | pdf | image_ocr | image_no_text | binary | error
  final List<MozeV070TextPage> pages;
  final List<MozeV070TextRegion> regions;
  final String? errorCode;
  final String? error;
  final String? sourceUri;
  final int? ocrWidth;
  final int? ocrHeight;

  bool get hasText =>
      text.trim().isNotEmpty || pages.any((p) => p.text.trim().isNotEmpty);

  Map<String, Object?> toJson() => {
        'path': path,
        'name': name,
        'mime': mime,
        'bytes': bytes,
        'sha256': sha256,
        'text': text,
        'kind': kind,
        'pages': [for (final p in pages) p.toJson()],
        'regions': [for (final r in regions) r.toJson()],
        if (errorCode != null) 'errorCode': errorCode,
        if (error != null) 'error': error,
        if (sourceUri != null) 'sourceUri': sourceUri,
        if (ocrWidth != null) 'ocrWidth': ocrWidth,
        if (ocrHeight != null) 'ocrHeight': ocrHeight,
      };

  static MozeV070FileContent fromJson(Map<String, Object?> raw) {
    List<Map<String, Object?>> maps(Object? v) => v is List
        ? [
            for (final r in v)
              if (r is Map) Map<String, Object?>.from(r)
          ]
        : const [];
    return MozeV070FileContent(
      path: raw['path'] is String ? raw['path'] as String : '',
      name: raw['name'] is String ? raw['name'] as String : '',
      mime: raw['mime'] is String ? raw['mime'] as String : '',
      bytes: raw['bytes'] is num ? (raw['bytes'] as num).toInt() : 0,
      sha256: raw['sha256'] is String ? raw['sha256'] as String : '',
      text: raw['text'] is String ? raw['text'] as String : '',
      kind: raw['kind'] is String ? raw['kind'] as String : 'unknown',
      pages: [for (final m in maps(raw['pages'])) MozeV070TextPage.fromJson(m)],
      regions: [
        for (final m in maps(raw['regions'])) MozeV070TextRegion.fromJson(m)
      ],
      errorCode: raw['errorCode'] is String ? raw['errorCode'] as String : null,
      error: raw['error'] is String ? raw['error'] as String : null,
      sourceUri: raw['sourceUri'] is String ? raw['sourceUri'] as String : null,
      ocrWidth:
          raw['ocrWidth'] is num ? (raw['ocrWidth'] as num).toInt() : null,
      ocrHeight:
          raw['ocrHeight'] is num ? (raw['ocrHeight'] as num).toInt() : null,
    );
  }
}

class MozeV070TextPage {
  const MozeV070TextPage({required this.page, required this.text});
  final int page;
  final String text;
  Map<String, Object?> toJson() => {'page': page, 'text': text};
  static MozeV070TextPage fromJson(Map<String, Object?> raw) =>
      MozeV070TextPage(
        page: raw['page'] is num ? (raw['page'] as num).toInt() : 1,
        text: raw['text'] is String ? raw['text'] as String : '',
      );
}

class MozeV070TextRegion {
  const MozeV070TextRegion({
    required this.text,
    required this.left,
    required this.top,
    required this.right,
    required this.bottom,
    this.page = 1,
  });
  final String text;
  final double left;
  final double top;
  final double right;
  final double bottom;
  final int page;
  Map<String, Object?> toJson() => {
        'text': text,
        'left': left,
        'top': top,
        'right': right,
        'bottom': bottom,
        'page': page,
      };
  static MozeV070TextRegion fromJson(Map<String, Object?> raw) {
    double d(Object? v) => v is num ? v.toDouble() : 0;
    return MozeV070TextRegion(
      text: raw['text'] is String ? raw['text'] as String : '',
      left: d(raw['left']),
      top: d(raw['top']),
      right: d(raw['right']),
      bottom: d(raw['bottom']),
      page: raw['page'] is num ? (raw['page'] as num).toInt() : 1,
    );
  }
}

class MozeV070ShareEvent {
  const MozeV070ShareEvent({
    required this.eventId,
    required this.receivedAtMs,
    this.text = '',
    this.subject = '',
    this.files = const [],
    this.tzOffsetMinutes,
    this.source = 'share',
  });
  final String eventId;
  final int receivedAtMs;
  final String text;
  final String subject;
  final List<MozeV070FileContent> files;
  final int? tzOffsetMinutes;
  final String source;

  static MozeV070ShareEvent? fromJson(Object? raw) {
    if (raw is! Map) return null;
    final id = raw['eventId'];
    if (id is! String || id.isEmpty) return null;
    final filesRaw = raw['files'];
    final files = <MozeV070FileContent>[];
    if (filesRaw is List) {
      for (final r in filesRaw) {
        if (r is Map)
          files.add(MozeV070FileContent.fromJson(Map<String, Object?>.from(r)));
      }
    }
    return MozeV070ShareEvent(
      eventId: id,
      receivedAtMs: raw['receivedAtMs'] is num
          ? (raw['receivedAtMs'] as num).toInt()
          : DateTime.now().millisecondsSinceEpoch,
      text: raw['text'] is String ? raw['text'] as String : '',
      subject: raw['subject'] is String ? raw['subject'] as String : '',
      files: files,
      tzOffsetMinutes: raw['tzOffsetMinutes'] is num
          ? (raw['tzOffsetMinutes'] as num).toInt()
          : null,
      source: raw['source'] is String ? raw['source'] as String : 'share',
    );
  }
}

class MozeV070CalendarInfo {
  const MozeV070CalendarInfo({
    required this.id,
    required this.name,
    this.account = '',
    this.color,
    this.readOnly = false,
    this.primary = false,
  });
  final String id;
  final String name;
  final String account;
  final int? color;
  final bool readOnly;
  final bool primary;
  static MozeV070CalendarInfo fromJson(Map<String, Object?> raw) =>
      MozeV070CalendarInfo(
        id: raw['id'] is String ? raw['id'] as String : '',
        name: raw['name'] is String ? raw['name'] as String : '',
        account: raw['account'] is String ? raw['account'] as String : '',
        color: raw['color'] is num ? (raw['color'] as num).toInt() : null,
        readOnly: raw['readOnly'] == true,
        primary: raw['primary'] == true,
      );
}

class MozeV070SpeechEvent {
  const MozeV070SpeechEvent({
    required this.sessionId,
    required this.event,
    this.text = '',
    this.level = 0,
    this.error,
    this.engine,
  });
  final String sessionId;
  final String
      event; // ready | level | partial | final | error | end | speakStart | speakDone
  final String text;
  final double level;
  final String? error;
  final String? engine;
}

class MozeV070Native {
  MozeV070Native._();
  static final MozeV070Native instance = MozeV070Native._();

  static final StreamController<Map<String, Object?>> _events =
      StreamController<Map<String, Object?>>.broadcast();
  static StreamSubscription<dynamic>? _nativeSub;
  static bool _initialized = false;

  static Stream<Map<String, Object?>> get rawEvents => _events.stream;

  static void init() {
    if (_initialized) return;
    _initialized = true;
    _nativeSub = mozeV070EventsChannel.receiveBroadcastStream().listen((event) {
      if (event is Map) _events.add(Map<String, Object?>.from(event));
    }, onError: (Object _) {
      // Native event stream is best-effort; polling remains available.
    });
  }

  static Future<void> disposeForTest() async {
    await _nativeSub?.cancel();
    _nativeSub = null;
    _initialized = false;
  }

  Future<Map<String, Object?>> invokeMap(String method,
      [Map<String, Object?>? args]) async {
    try {
      final res = await mozeFrontendChannel.invokeMapMethod<String, Object?>(
          method, args);
      return res ?? const <String, Object?>{};
    } on MissingPluginException {
      return const <String, Object?>{
        'ok': false,
        'code': 'unsupported',
        'error': '当前宿主未提供此能力'
      };
    } on PlatformException catch (e) {
      return <String, Object?>{
        'ok': false,
        'code': e.code,
        'error': e.message ?? e.code
      };
    }
  }

  // ----------------------------------------------------------- share + content
  Future<List<MozeV070ShareEvent>> takePendingShare() async {
    final res = await invokeMap('v070TakePendingShare');
    final raw = res['events'];
    if (raw is! List) return const [];
    final out = <MozeV070ShareEvent>[];
    for (final r in raw) {
      final e = MozeV070ShareEvent.fromJson(r);
      if (e != null) out.add(e);
    }
    return out;
  }

  Future<void> ackShare(String eventId) async {
    await invokeMap('v070AckShare', {'eventId': eventId});
  }

  Future<
      ({
        List<MozeV070FileContent> files,
        String text,
        bool cancelled,
        String? error
      })> pickFiles({
    String purpose = 'content',
    String source = 'files',
  }) async {
    final res = await invokeMap(
        'v070PickFiles', {'purpose': purpose, 'source': source});
    final raw = res['files'];
    final out = <MozeV070FileContent>[];
    if (raw is List) {
      for (final r in raw) {
        if (r is Map)
          out.add(MozeV070FileContent.fromJson(Map<String, Object?>.from(r)));
      }
    }
    return (
      files: out,
      text: res['text'] is String ? res['text'] as String : '',
      cancelled: res['cancelled'] == true || res['ok'] == false,
      error: res['error'] is String ? res['error'] as String : null,
    );
  }

  Future<Map<String, Object?>> analyzeContent(
      {required String path, required String name, String mime = ''}) {
    return invokeMap(
        'v070ContentAnalyze', {'path': path, 'name': name, 'mime': mime});
  }

  // ---------------------------------------------------------------- calendar
  Future<Map<String, Object?>> calendarStatus() =>
      invokeMap('v070CalendarStatus');
  Future<Map<String, Object?>> requestCalendarPermission() =>
      invokeMap('v070RequestCalendarPermission');
  Future<Map<String, Object?>> listCalendars() =>
      invokeMap('v070ListCalendars');
  Future<Map<String, Object?>> readCalendar(
          {required int fromMs,
          required int toMs,
          List<String>? calendarIds}) =>
      invokeMap('v070ReadCalendar', {
        'fromMs': fromMs,
        'toMs': toMs,
        if (calendarIds != null && calendarIds.isNotEmpty)
          'calendarIds': calendarIds,
      });
  Future<Map<String, Object?>> writeCalendarEvent(Map<String, Object?> args) =>
      invokeMap('v070WriteCalendarEvent', args);

  // ------------------------------------------------------------- follow-ups
  Future<Map<String, Object?>> followUpMail({
    required String service,
    required String accountId,
    required String threadId,
    required int sinceMs,
  }) =>
      invokeMap('v070FollowUpMail', {
        'service': service,
        'accountId': accountId,
        'threadId': threadId,
        'sinceMs': sinceMs,
      });

  // ------------------------------------------------------ directories/watch
  Future<Map<String, Object?>> pickDirectory({String purpose = 'watch'}) =>
      invokeMap('v070PickDirectory', {'purpose': purpose});
  Future<Map<String, Object?>> watchSnapshot({required String grantId}) =>
      invokeMap('v070WatchSnapshot', {'grantId': grantId});
  Future<Map<String, Object?>> watchOpen({
    required String grantId,
    required String relativePath,
  }) =>
      invokeMap('v070WatchOpen', {
        'grantId': grantId,
        'relativePath': relativePath,
      });
  Future<Map<String, Object?>> releaseWatchDirectory(
          {required String grantId}) =>
      invokeMap('v070WatchRelease', {'grantId': grantId});

  // ------------------------------------------------------------ delegation
  Future<Map<String, Object?>> delegateList(
          {required String deviceId, String? name}) =>
      invokeMap('v070DelegateList',
          {'deviceId': deviceId, if (name != null) 'name': name});
  Future<Map<String, Object?>> computerCapabilities(
          {required String deviceId}) =>
      invokeMap('v070ComputerCapabilities', {'deviceId': deviceId});
  Future<Map<String, Object?>> delegateFetch(Map<String, Object?> args) =>
      invokeMap('v070DelegateFetch', args);
  Future<Map<String, Object?>> delegatePrepDoc(Map<String, Object?> args) =>
      invokeMap('v070DelegatePrepDoc', args);
  Future<Map<String, Object?>> delegateVerify({
    required String deviceId,
    required String planId,
  }) =>
      invokeMap('v070DelegateVerify', {
        'deviceId': deviceId,
        'planId': planId,
      });
  Future<Map<String, Object?>> fileAction(
          {required String action, required String path, String? name}) =>
      invokeMap('v070FileAction',
          {'action': action, 'path': path, if (name != null) 'name': name});

  // ------------------------------------------------------------- speech/TTS
  Future<Map<String, Object?>> speechPermission({bool request = false}) =>
      invokeMap('v070SpeechPermission', {'request': request});
  Future<Map<String, Object?>> speechStart({
    required String sessionId,
    required String locale,
    bool textOnly = false,
    bool allowNetwork = false,
  }) =>
      invokeMap('v070SpeechStart', {
        'sessionId': sessionId,
        'locale': locale,
        'textOnly': textOnly,
        'allowNetwork': allowNetwork,
        'onDevicePreferred': true,
      });
  Future<Map<String, Object?>> speechStop(String sessionId,
          {String reason = 'user'}) =>
      invokeMap('v070SpeechStop', {'sessionId': sessionId, 'reason': reason});
  Future<Map<String, Object?>> speak(
          {required String sessionId,
          required String text,
          String locale = 'zh-CN'}) =>
      invokeMap('v070Speak',
          {'sessionId': sessionId, 'text': text, 'locale': locale});
  Future<Map<String, Object?>> stopSpeaking(String sessionId) =>
      invokeMap('v070StopSpeaking', {'sessionId': sessionId});

  // --------------------------------------------------------------- reminders
  Future<Map<String, Object?>> syncReminders(
          List<Map<String, Object?>> items) =>
      invokeMap('v070SyncReminders', {'items': items});

  Future<Map<String, Object?>> reminderPermission({bool request = false}) =>
      invokeMap('v070ReminderPermission', {'request': request});
}
