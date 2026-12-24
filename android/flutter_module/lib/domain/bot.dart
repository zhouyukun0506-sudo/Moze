import 'value_coercion.dart';

class Bot {
  static const _knownKeys = {
    'id', 'name', 'description', 'avatarUrl', 'avatarCrop', 'avatarZoom',
    'modelSelection', 'extra',
  };

  const Bot({
    required this.id,
    this.name = '',
    this.description = '',
    this.avatarUrl = '',
    this.avatarCrop = 'mascot',
    this.avatarZoom = 1,
    this.modelSelection = const {},
    this.extra = const {},
  });

  factory Bot.fromMap(Object? raw) {
    final map = domainMap(raw);
    return Bot(
      id: domainString(map['id']).trim(),
      name: domainString(map['name']),
      description: domainString(map['description']),
      avatarUrl: domainString(map['avatarUrl']),
      avatarCrop: domainString(map['avatarCrop'], 'mascot'),
      avatarZoom: domainDouble(map['avatarZoom'], 1),
      modelSelection: domainMap(map['modelSelection']),
      extra: domainExtra(map, _knownKeys),
    );
  }

  final String id;
  final String name;
  final String description;
  final String avatarUrl;
  final String avatarCrop;
  final double avatarZoom;
  final Map<String, Object?> modelSelection;
  final Map<String, Object?> extra;

  Bot copyWith({
    String? id,
    String? name,
    String? description,
    String? avatarUrl,
    String? avatarCrop,
    double? avatarZoom,
    Map<String, Object?>? modelSelection,
    Map<String, Object?>? extra,
  }) {
    return Bot(
      id: id ?? this.id,
      name: name ?? this.name,
      description: description ?? this.description,
      avatarUrl: avatarUrl ?? this.avatarUrl,
      avatarCrop: avatarCrop ?? this.avatarCrop,
      avatarZoom: avatarZoom ?? this.avatarZoom,
      modelSelection: modelSelection ?? this.modelSelection,
      extra: extra ?? this.extra,
    );
  }

  Map<String, Object?> toMap() => <String, Object?>{
        ...extra,
        'id': id,
        'name': name,
        if (description.isNotEmpty) 'description': description,
        if (avatarUrl.isNotEmpty) 'avatarUrl': avatarUrl,
        'avatarCrop': avatarCrop,
        if (avatarZoom != 1) 'avatarZoom': avatarZoom,
        if (modelSelection.isNotEmpty) 'modelSelection': modelSelection,
      };

  @override
  bool operator ==(Object other) =>
      other is Bot &&
      other.id == id &&
      other.name == name &&
      other.description == description &&
      other.avatarUrl == avatarUrl &&
      other.avatarCrop == avatarCrop &&
      other.avatarZoom == avatarZoom &&
      domainDeepEquals(other.modelSelection, modelSelection) &&
      domainDeepEquals(other.extra, extra);

  @override
  int get hashCode =>
      Object.hash(id, name, description, avatarUrl, avatarCrop, avatarZoom);
}
