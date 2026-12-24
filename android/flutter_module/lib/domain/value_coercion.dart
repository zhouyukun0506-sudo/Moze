import 'dart:collection';

/// Tolerant coercion helpers for bridge/platform maps.
/// None of these throw on List, Map, num, bool or null mismatches.
String domainString(Object? value, [String fallback = '']) {
  if (value is String) return value;
  if (value is num || value is bool) return '$value';
  return fallback;
}

String? domainNullableString(Object? value) {
  if (value == null) return null;
  if (value is String) return value;
  if (value is num || value is bool) return '$value';
  return null;
}

int? domainInt(Object? value) {
  if (value is int) return value;
  if (value is num) return value.isFinite ? value.toInt() : null;
  if (value is String) return int.tryParse(value.trim());
  return null;
}

bool domainBool(Object? value, [bool fallback = false]) {
  if (value is bool) return value;
  if (value is num) return value != 0;
  if (value is String) {
    final s = value.trim().toLowerCase();
    if (s == 'true' || s == '1' || s == 'yes') return true;
    if (s == 'false' || s == '0' || s == 'no' || s.isEmpty) return false;
  }
  return fallback;
}

double domainDouble(Object? value, [double fallback = 1]) {
  if (value is num && value.isFinite) return value.toDouble();
  if (value is String) {
    final parsed = double.tryParse(value.trim());
    if (parsed != null && parsed.isFinite) return parsed;
  }
  return fallback;
}

Map<String, Object?> domainMap(Object? value) {
  if (value is Map) {
    return Map<String, Object?>.unmodifiable(
      value.map((k, v) => MapEntry('$k', v)),
    );
  }
  return const <String, Object?>{};
}

List<Map<String, Object?>> domainMapList(Object? value) {
  if (value is List) {
    return List<Map<String, Object?>>.unmodifiable(
      value.whereType<Map>().map(domainMap),
    );
  }
  return const [];
}

Map<String, Object?> domainExtra(Map<String, Object?> map, Set<String> keys) {
  return Map<String, Object?>.unmodifiable(
    Map.fromEntries(map.entries.where((e) => !keys.contains(e.key))),
  );
}

Map<String, Object?> domainUnmodifiableMap(Map<String, Object?>? map) {
  return Map<String, Object?>.unmodifiable(map ?? const {});
}

List<T> domainUnmodifiableList<T>(Iterable<T>? items) {
  return UnmodifiableListView<T>(items ?? const Iterable.empty());
}

bool domainDeepEquals(Object? a, Object? b) {
  if (identical(a, b)) return true;
  if (a is Map && b is Map) {
    if (a.length != b.length) return false;
    for (final key in a.keys) {
      if (!b.containsKey(key) || !domainDeepEquals(a[key], b[key])) return false;
    }
    return true;
  }
  if (a is List && b is List) {
    if (a.length != b.length) return false;
    for (var i = 0; i < a.length; i++) {
      if (!domainDeepEquals(a[i], b[i])) return false;
    }
    return true;
  }
  return a == b;
}
