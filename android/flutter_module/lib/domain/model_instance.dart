import 'value_coercion.dart';

class ModelSummary {
  const ModelSummary({
    required this.id,
    required this.label,
    this.extra = const {},
  });

  factory ModelSummary.fromEntry(Object? entry, [String keyId = '']) {
    if (entry is Map) {
      final map = domainMap(entry);
      final id = domainString(
        map['id'] ?? map['modelId'] ?? (keyId.trim().isNotEmpty ? keyId : null),
      ).trim();
      final label = domainString(map['label'] ?? map['displayName']).trim();
      final known = {'id', 'modelId', 'label', 'displayName'};
      return ModelSummary(
        id: id,
        label: label.isEmpty ? id : label,
        extra: domainExtra(map, known),
      );
    }
    final s = domainString(entry).trim();
    final id = keyId.trim().isNotEmpty ? keyId.trim() : s;
    return ModelSummary(
      id: id,
      label: entry is String && keyId.trim().isNotEmpty && s.isNotEmpty ? s : id,
    );
  }

  final String id;
  final String label;
  final Map<String, Object?> extra;

  Map<String, Object?> toMap() => <String, Object?>{
        ...extra,
        'id': id,
        'label': label,
      };

  @override
  bool operator ==(Object other) =>
      other is ModelSummary &&
      other.id == id &&
      other.label == label &&
      domainDeepEquals(other.extra, extra);

  @override
  int get hashCode => Object.hash(id, label);
}

/// Model provider instance. `models` accepts BOTH List and Map shapes (ISS-01).
class ModelInstance {
  static const _knownKeys = {
    'instanceId', 'id', 'label', 'name', 'provider', 'providerId', 'baseUrl',
    'models', '_modelsMalformed',
  };

  const ModelInstance({
    required this.instanceId,
    this.label = '',
    this.provider = '',
    this.baseUrl = '',
    this.models = const [],
    this.modelsMalformed = false,
    this.extra = const {},
  });

  factory ModelInstance.fromMap(Object? raw, {String keyId = ''}) {
    final map = domainMap(raw);
    final modelsRaw = map['models'];
    final parsedModels = _parseModels(modelsRaw);
    final malformed = modelsRaw != null &&
        (modelsRaw is! List && modelsRaw is! Map ||
            (modelsRaw is List && modelsRaw.isNotEmpty && parsedModels.isEmpty) ||
            (modelsRaw is Map && modelsRaw.isNotEmpty && parsedModels.isEmpty));
    return ModelInstance(
      instanceId:
          domainString(map['instanceId'] ?? map['id'] ?? keyId).trim(),
      label: domainString(map['label'] ?? map['name']),
      provider: domainString(map['provider'] ?? map['providerId']),
      baseUrl: domainString(map['baseUrl']),
      models: parsedModels,
      modelsMalformed: malformed,
      extra: domainExtra(map, _knownKeys),
    );
  }

  static List<ModelSummary> _parseModels(Object? raw) {
    final out = <ModelSummary>[];
    void add(Object? entry, String key) {
      final summary = ModelSummary.fromEntry(entry, key);
      if (summary.id.isNotEmpty) out.add(summary);
    }

    if (raw is List) {
      for (final e in raw) {
        add(e, '');
      }
    } else if (raw is Map) {
      for (final entry in raw.entries) {
        add(entry.value, '${entry.key}');
      }
    }
    return domainUnmodifiableList(out);
  }

  final String instanceId;
  final String label;
  final String provider;
  final String baseUrl;
  final List<ModelSummary> models;
  final bool modelsMalformed;
  final Map<String, Object?> extra;

  ModelInstance copyWith({
    String? instanceId,
    String? label,
    String? provider,
    String? baseUrl,
    List<ModelSummary>? models,
    bool? modelsMalformed,
    Map<String, Object?>? extra,
  }) {
    return ModelInstance(
      instanceId: instanceId ?? this.instanceId,
      label: label ?? this.label,
      provider: provider ?? this.provider,
      baseUrl: baseUrl ?? this.baseUrl,
      models: models ?? this.models,
      modelsMalformed: modelsMalformed ?? this.modelsMalformed,
      extra: extra ?? this.extra,
    );
  }

  Map<String, Object?> toMap() => <String, Object?>{
        ...extra,
        'instanceId': instanceId,
        if (label.isNotEmpty) 'label': label,
        if (provider.isNotEmpty) 'provider': provider,
        if (baseUrl.isNotEmpty) 'baseUrl': baseUrl,
        'models': [for (final m in models) m.toMap()],
        '_modelsMalformed': modelsMalformed,
      };

  @override
  bool operator ==(Object other) =>
      other is ModelInstance &&
      other.instanceId == instanceId &&
      other.label == label &&
      other.provider == provider &&
      other.baseUrl == baseUrl &&
      domainDeepEquals(other.models, models) &&
      other.modelsMalformed == modelsMalformed &&
      domainDeepEquals(other.extra, extra);

  @override
  int get hashCode =>
      Object.hash(instanceId, label, provider, baseUrl, models.length, modelsMalformed);
}
