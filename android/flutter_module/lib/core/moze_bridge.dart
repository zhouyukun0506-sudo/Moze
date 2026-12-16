import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

const MethodChannel mozeFrontendChannel =
    MethodChannel('com.openmausbot.android/frontend');
const MethodChannel mozeBoardChannel =
    MethodChannel('com.openmausbot.android/moze-board');
const EventChannel mozeChatEventsChannel =
    EventChannel('com.openmausbot.android/frontend/chat-events');

String mozeT(BuildContext context, String english, String chinese) =>
    Localizations.localeOf(context).languageCode.toLowerCase().startsWith('zh')
        ? chinese
        : english;

/// Lightweight in-memory snapshot cache keyed by workspace brain (`local` or
/// `mac:<id>`) so switching brains or resuming renders instantaneously without
/// cold-start flash or blank spinners.
class MozeSnapshotCache {
  MozeSnapshotCache._();
  static final MozeSnapshotCache shared = MozeSnapshotCache._();

  final Map<String, Map<String, Object?>> _homeByBrain =
      <String, Map<String, Object?>>{};
  final Map<String, Map<String, Object?>> _surfaceByKey =
      <String, Map<String, Object?>>{};

  String brainKey(String? computerId) =>
      (computerId == null || computerId.isEmpty) ? 'local' : 'mac:$computerId';

  Map<String, Object?>? readHome(String? computerId) =>
      _homeByBrain[brainKey(computerId)];

  void writeHome(String? computerId, Map<String, Object?> snapshot) {
    _homeByBrain[brainKey(computerId)] = Map<String, Object?>.from(snapshot);
  }

  Map<String, Object?>? readSurface(String? computerId, String surface) =>
      _surfaceByKey['${brainKey(computerId)}:$surface'];

  void writeSurface(
    String? computerId,
    String surface,
    Map<String, Object?> snapshot,
  ) {
    _surfaceByKey['${brainKey(computerId)}:$surface'] =
        Map<String, Object?>.from(snapshot);
  }

  void clearAll() {
    _homeByBrain.clear();
    _surfaceByKey.clear();
  }
}

/// Typed helpers around the active brain and Mac pairing endpoints.
class MozeWorkspaceApi {
  MozeWorkspaceApi._();

  static Future<Map<String, Object?>?> getActiveWorkspace() async {
    try {
      final res = await mozeFrontendChannel
          .invokeMapMethod<String, Object?>('getActiveWorkspace');
      return res;
    } on MissingPluginException {
      return null;
    } on PlatformException {
      return null;
    }
  }

  static Future<Map<String, Object?>?> setActiveWorkspace(
      String? computerId) async {
    try {
      return await mozeFrontendChannel.invokeMapMethod<String, Object?>(
        'setActiveWorkspace',
        {'id': computerId},
      );
    } on MissingPluginException {
      return null;
    }
  }

  static Future<Map<String, Object?>?> updateComputerEndpoint(
    String computerId,
    String url,
  ) async {
    return mozeFrontendChannel.invokeMapMethod<String, Object?>(
      'updateComputerEndpoint',
      {'id': computerId, 'url': url},
    );
  }
}
