import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'package:flutter/services.dart';

const _native = MethodChannel('com.openmausbot.android/frontend');

Map<String, Object?> windowComputer(Map<String, Object?> computer) => {
      for (final key in ['id', 'label', 'serverName']) key: computer[key],
    };

Future<bool> openAndroidWindow(String route,
    [Map<String, Object?> args = const {}]) async {
  if (!Platform.isAndroid) return false;
  try {
    return await _native
            .invokeMethod<bool>('openFlutterWindow', {
          'page': jsonEncode({'route': route, ...args}),
        })
            .timeout(const Duration(seconds: 3), onTimeout: () => false) ==
        true;
  } on PlatformException {
    return false;
  } on TimeoutException {
    return false;
  }
}
