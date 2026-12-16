import 'dart:convert';

typedef ModelRow = Map<String, Object?>;

String _value(Object? value) => value is String ? value.trim() : '';

/// A reference is always scoped to an instance. Two accounts can offer the
/// same model, and must never be treated as interchangeable.
class MozeModelRef {
  const MozeModelRef(this.instanceId, this.model, {this.effort, this.variant});
  final String instanceId;
  final String model;
  final String? effort;
  final String? variant;

  String get key => jsonEncode([instanceId, model]);
  String get depth => variant ?? effort ?? '';

  Map<String, String> toMap() => {
        'instanceId': instanceId,
        'model': model,
        if (effort != null) 'effort': effort!,
        if (variant != null) 'variant': variant!,
      };

  static MozeModelRef? from(Object? raw, {bool appDefault = false}) {
    if (raw is! Map) return null;
    String read(String name) => _value(raw[appDefault
        ? 'default${name[0].toUpperCase()}${name.substring(1)}'
        : name]);
    final id = read('instanceId'), model = read('model');
    final effort = read('effort'), variant = read('variant');
    if (id.isEmpty || model.isEmpty) return null;
    return MozeModelRef(id, model,
        effort: effort.isEmpty ? null : effort,
        variant: variant.isEmpty ? null : variant);
  }

  @override
  bool operator ==(Object other) =>
      other is MozeModelRef &&
      other.instanceId == instanceId &&
      other.model == model &&
      other.effort == effort &&
      other.variant == variant;
  @override
  int get hashCode => Object.hash(instanceId, model, effort, variant);
}

class MozeModelOffer {
  MozeModelOffer(this.provider, this.option)
      : ref =
            MozeModelRef(_value(provider['instanceId']), _value(option['id']));
  final ModelRow provider;
  final ModelRow option;
  final MozeModelRef ref;
  late final String key = ref.key;
  String get name => MozeProviderPreset.display(
      _value(option['label']).isEmpty ? ref.model : _value(option['label']));
  String get providerName =>
      MozeProviderPreset.display(_value(provider['name']).isEmpty
          ? ref.instanceId
          : _value(provider['name']));
  bool get ready =>
      provider['ready'] == true &&
      provider['authenticated'] != false &&
      option['available'] != false;
  int? get contextWindow {
    final size = option['contextWindow'];
    return size is int && size > 0 ? size : null;
  }

  String get contextLabel => (contextWindow?.toString() ?? '')
      .replaceAllMapped(RegExp(r'(\d)(?=(\d{3})+$)'), (m) => '${m[1]},');

  late final Map<String, String> variants = _choices(option['variants']);
  // An empty option-level list is authoritative, including for providers
  // whose other models advertise reasoning levels.
  late final Map<String, String> efforts =
      _choices(option['effortLevels'] ?? provider['effortLevels']);
  static Map<String, String> _choices(Object? raw) {
    final items = <String, String>{};
    if (raw is List) {
      for (final item in raw) {
        final id = _value(item is Map ? item['id'] : item);
        final label = item is Map ? _value(item['label']) : '';
        if (id.isNotEmpty)
          items[id] = MozeProviderPreset.display(label.isEmpty ? id : label);
      }
    }
    return items;
  }

  bool supports(MozeModelRef selection) {
    if (!ready || selection.key != ref.key) return false;
    if (selection.variant != null) {
      return selection.effort == null &&
          variants.containsKey(selection.variant);
    }
    return selection.effort == null || efforts.containsKey(selection.effort);
  }

  // Offers are rebuilt from a fresh catalog. Index lazily, once per offer;
  // an empty query never expands variants or parses thousands of labels.
  late final String _searchIndex = [
    providerName,
    ref.instanceId,
    name,
    ref.model,
    _value(provider['driverKind']),
    ...variants.values,
    ...efforts.values
  ].join(' ').toLowerCase();

  bool matches(String input) => matchesTerms(terms(input));

  static List<String> terms(String text) {
    final value = text.trim().toLowerCase();
    return value.isEmpty ? const [] : value.split(RegExp(r'\s+'));
  }

  bool matchesTerms(List<String> terms) =>
      terms.isEmpty || terms.every(_searchIndex.contains);

  static List<MozeModelOffer> list(List<ModelRow> providers) {
    final result = <String, MozeModelOffer>{};
    for (final provider in providers) {
      final options = provider['options'];
      if (options is! List || _value(provider['instanceId']).isEmpty) continue;
      for (final option in options.whereType<Map>()) {
        if (_value(option['id']).isEmpty) continue;
        final offer =
            MozeModelOffer(provider, Map<String, Object?>.from(option));
        result.putIfAbsent(offer.key, () => offer);
      }
    }
    return result.values.toList(growable: false);
  }
}

/// Portable, non-secret provider preset. It references an existing provider;
/// it cannot create an account, alter its URL, replace a key, or run commands.
/// Never serialize engine maps, API responses, labels, or diagnostic strings.
abstract final class MozeProviderPreset {
  static const _format = 'moze.provider.v1';
  static final _id = RegExp(r'^[A-Za-z0-9][A-Za-z0-9._+:/@-]{0,159}$');
  static final _sensitive = RegExp(
    r'://|(?:^|[^a-zA-Z0-9])(?:sk[-_]|rk[-_]|gh[pousr]_|github_pat_|glpat-|hf_|npm_|xox[baprs]-|ya29\.|AKIA|ASIA[A-Z0-9]{16}|AIza|bearer|secret|password|api[_-]?key|token)|eyJ[A-Za-z0-9_-]+\.|[a-zA-Z0-9]{36,}',
    caseSensitive: false,
  );

  // Catalog names are display-only and may be customized by a provider.
  // Avoid rendering obvious tokens even if supplied in the wrong field.
  static String display(String value) =>
      _sensitive.hasMatch(value) ? '•••' : value;

  static bool portable(String value) =>
      _id.hasMatch(value) &&
      !value.contains('..') &&
      !_sensitive.hasMatch(value) &&
      !value.contains('@');

  static String export(MozeModelOffer offer, MozeModelRef selection) {
    final driver = _value(offer.provider['driverKind']);
    if (!offer.supports(selection) ||
        !selection.toMap().values.every(portable) ||
        (driver.isNotEmpty && !portable(driver))) {
      throw const FormatException('Cannot export this model');
    }
    return jsonEncode({
      'format': _format,
      if (driver.isNotEmpty) 'driver': driver,
      ...selection.toMap()
    });
  }

  static MozeModelRef parse(String input, List<MozeModelOffer> catalog) {
    const invalid = FormatException('Invalid or unavailable preset');
    if (input.length > 2048) throw invalid;
    final Object? data;
    try {
      data = jsonDecode(input);
    } catch (_) {
      throw invalid;
    }
    const fields = {
      'format',
      'driver',
      'instanceId',
      'model',
      'effort',
      'variant'
    };
    if (data is! Map ||
        data['format'] != _format ||
        !data.keys.every(fields.contains) ||
        !data.values.every((e) => e is String && portable(e))) {
      throw invalid;
    }
    final driver = _value(data['driver']);
    final selection = MozeModelRef.from(data);
    if (selection == null ||
        !catalog.any((m) =>
            m.supports(selection) &&
            (_value(m.provider['driverKind']) == driver))) {
      throw invalid;
    }
    return selection;
  }
}
