import 'package:material_ui/material_ui.dart';

/// The finishes the shared engine draws on a body. `flat` is the protocol's
/// absent value: the body keeps its plain colour gradient and nothing is lit.
const mascotMaterialFinishes = <String>['flat', 'matte', 'metallic', 'fluffy'];

/// Bodies drawn by the shared engine. The cursor (and any future festival
/// body) has its own art and stays flat; the web client hides the picker for
/// it too (packages/phone-protocol/src/object-bodies.ts `engineBody`).
const mascotMaterialBodies = <String>{
  'blob',
  'circle',
  'squircle',
  'capsule',
  'drop',
  'shield',
  'hexagon',
  'diamond',
  'star',
};

/// A stored value from an older build, an unknown string, or a missing value
/// all mean the same thing on the wire: flat. Only the three lit finishes are
/// passed through.
String mascotMaterialOf(Object? value) {
  final raw = value?.toString().trim().toLowerCase() ?? '';
  return mascotMaterialFinishes.contains(raw) ? raw : 'flat';
}

bool mascotBodySupportsMaterial(Object? body) =>
    mascotMaterialBodies.contains('${body ?? 'cursor'}');

String _svgColor(Color color) =>
    '#${color.toARGB32().toRadixString(16).substring(2)}';

Color? _hexColor(String value) {
  final match = RegExp(r'^#?([0-9a-fA-F]{6})$').firstMatch(value.trim());
  if (match == null) return null;
  return Color(int.parse('FF${match.group(1)}', radix: 16));
}

Color _cssColor(String value) {
  final hex = value.replaceFirst('#', '');
  return Color(int.parse('FF$hex', radix: 16));
}

/// The body colour the renderer should use, matching `BotIdentity`.
Color mascotTint(Map<String, Object?> bot, Map<String, Object?> catalog) {
  final custom = _hexColor('${bot['mascotBodyColor'] ?? ''}');
  if (custom != null) return custom;
  final colors = Map<String, Object?>.from(catalog['colors'] as Map? ?? {});
  final value = colors['${bot['color'] ?? 'green'}'];
  return value is String ? _cssColor(value) : const Color(0xFF009957);
}

/// Build the SVG shared by the editor preview, home rows and the chat title.
/// Material changes only the body paint; the face is drawn afterwards so it
/// stays crisp at 24–32 dp.
String buildMascotSvg({
  required Map<String, Object?> bot,
  required Map<String, Object?> catalog,
  required Color surface,
  bool showFace = true,
}) {
  final bodyId = '${bot['mascotBody'] ?? 'cursor'}';
  final bodies = Map<String, Object?>.from(catalog['bodies'] as Map);
  final body = Map<String, Object?>.from(
      bodies[bodyId] as Map? ?? bodies['cursor'] as Map);
  final faces = Map<String, Object?>.from(catalog['faces'] as Map);
  final face = Map<String, Object?>.from(
      faces['${bot['mascotExpression'] ?? 'idle'}'] as Map? ??
          faces['idle'] as Map);
  final tint = mascotTint(bot, catalog);
  final material = mascotBodySupportsMaterial(bodyId)
      ? mascotMaterialOf(bot['mascotMaterial'])
      : 'flat';

  final bodyGradient = _bodyGradient(tint, material);
  final fit = '${body['fit'] ?? ''}';
  final anchor = Map<String, Object?>.from(body['anchor'] as Map? ?? {});
  final anchorTransform =
      'translate(${anchor['x']} ${anchor['y']}) scale(${anchor['scale']}) translate(-120 -122.5)';
  final bodyMarkup =
      '${body['body']}'.replaceAll('{{GRADIENT}}', 'url(#g)');
  final clipMarkup = '${body['clip'] ?? ''}';
  final faceInk = bot['mascotFaceColor'] == 'white'
      ? '#ffffff'
      : bot['mascotFaceColor'] == 'black'
          ? '#000000'
          : _svgColor(surface);
  final rings = (face['rings'] as List? ?? const [])
      .map((path) => '<path d="$path" fill="$faceInk"/>')
      .join();
  final mouth =
      '<path d="${face['mouth']}" fill="none" stroke="$faceInk" stroke-width="7.5" stroke-linecap="round"/>';
  final finish = _finishMarkup(
    material: material,
    tint: tint,
    fit: fit,
    clipMarkup: clipMarkup,
  );
  return '<svg xmlns="http://www.w3.org/2000/svg" viewBox="-15 -15 258.541 258.541">'
      '<defs>$bodyGradient${finish.defs}<clipPath id="c" transform="$fit">$clipMarkup</clipPath>'
      '<clipPath id="c0">$clipMarkup</clipPath></defs>'
      '<g transform="$fit">$bodyMarkup</g>'
      '${finish.layers}'
      '${showFace ? '<g clip-path="url(#c)"><g transform="$anchorTransform">$rings$mouth</g></g>' : ''}</svg>';
}

String _bodyGradient(Color tint, String material) {
  final (light, dark) = switch (material) {
    // Matte clay and fur diffuse light; metal keeps a hard light-to-dark
    // sweep. Flat is the historical gradient and must stay unchanged.
    'matte' => (.12, .20),
    'metallic' => (.78, .58),
    'fluffy' => (.30, .22),
    _ => (.55, .42),
  };
  final first = Color.lerp(tint, Colors.white, light)!;
  final last = Color.lerp(tint, Colors.black, dark)!;
  return '<linearGradient id="g" x1="1" y1="0" x2="0" y2="1">'
      '<stop offset="0%" stop-color="${_svgColor(first)}"/>'
      '<stop offset="55%" stop-color="${_svgColor(tint)}"/>'
      '<stop offset="100%" stop-color="${_svgColor(last)}"/></linearGradient>';
}

class _FinishMarkup {
  const _FinishMarkup(this.defs, this.layers);
  final String defs;
  final String layers;
}

/// Everything here lives in the body's own 200×200 coordinates and is clipped
/// by `c0` (untransformed), then the whole group takes the body's `fit`.
_FinishMarkup _finishMarkup({
  required String material,
  required Color tint,
  required String fit,
  required String clipMarkup,
}) {
  if (material == 'flat') return const _FinishMarkup('', '');
  final prefix = '<g transform="$fit"><g clip-path="url(#c0)">';
  const suffix = '</g></g>';
  // clipMarkup is a whole <path> element; a stroke needs only its data.
  final bodyPath = RegExp(r'd="([^"]+)"').firstMatch(clipMarkup)?.group(1) ?? '';
  switch (material) {
    case 'matte':
      final highlight = Color.lerp(tint, Colors.white, .80)!;
      final shadow = Color.lerp(tint, Colors.black, .60)!;
      final defs = '<radialGradient id="mMatteHi" cx="0.34" cy="0.18" r="0.86">'
          '<stop offset="0" stop-color="${_svgColor(highlight)}" stop-opacity="0.74"/>'
          '<stop offset="0.46" stop-color="${_svgColor(highlight)}" stop-opacity="0.26"/>'
          '<stop offset="1" stop-color="${_svgColor(highlight)}" stop-opacity="0"/>'
          '</radialGradient>'
          '<linearGradient id="mMatteShade" x1="0" y1="0.26" x2="0" y2="1">'
          '<stop offset="0" stop-color="${_svgColor(shadow)}" stop-opacity="0"/>'
          '<stop offset="1" stop-color="${_svgColor(shadow)}" stop-opacity="0.42"/>'
          '</linearGradient>';
      final layers = '$prefix'
          '<rect x="-40" y="-40" width="300" height="300" fill="url(#mMatteHi)"/>'
          '<rect x="-40" y="-40" width="300" height="300" fill="url(#mMatteShade)"/>'
          '<rect x="-40" y="-40" width="300" height="300" fill="${_svgColor(tint)}" fill-opacity="0.08"/>'
          '$suffix';
      return _FinishMarkup(defs, layers);
    case 'metallic':
      const defs = '<linearGradient id="mMetal" x1="0.06" y1="0" x2="0.94" y2="1">'
          '<stop offset="0" stop-color="#ffffff" stop-opacity="0.78"/>'
          '<stop offset="0.16" stop-color="#ffffff" stop-opacity="0.10"/>'
          '<stop offset="0.29" stop-color="#000000" stop-opacity="0.42"/>'
          '<stop offset="0.37" stop-color="#ffffff" stop-opacity="0.68"/>'
          '<stop offset="0.44" stop-color="#ffffff" stop-opacity="0.04"/>'
          '<stop offset="0.60" stop-color="#000000" stop-opacity="0.34"/>'
          '<stop offset="0.77" stop-color="#ffffff" stop-opacity="0.42"/>'
          '<stop offset="1" stop-color="#000000" stop-opacity="0.46"/>'
          '</linearGradient>'
          '<linearGradient id="mMetalEdge" x1="0" y1="0" x2="1" y2="1">'
          '<stop offset="0.35" stop-color="#ffffff" stop-opacity="0"/>'
          '<stop offset="0.47" stop-color="#ffffff" stop-opacity="0.55"/>'
          '<stop offset="0.53" stop-color="#ffffff" stop-opacity="0"/>'
          '</linearGradient>';
      final layers = '$prefix'
          '<rect x="-40" y="-40" width="300" height="300" fill="url(#mMetal)"/>'
          '<rect x="-40" y="-40" width="300" height="300" fill="url(#mMetalEdge)" fill-opacity="0.5"/>'
          '<path d="$bodyPath" fill="none" stroke="#ffffff" stroke-opacity="0.55" stroke-width="2.4"/>'
          '<path d="$bodyPath" fill="none" stroke="#000000" stroke-opacity="0.20" stroke-width="1.2"/>'
          '$suffix';
      return _FinishMarkup(defs, layers);
    case 'fluffy':
      final light = Color.lerp(tint, Colors.white, .55)!;
      final dark = Color.lerp(tint, Colors.black, .48)!;
      final defs = '<radialGradient id="mFurShade" cx="0.46" cy="0.38" r="0.68">'
          '<stop offset="0" stop-color="#ffffff" stop-opacity="0.22"/>'
          '<stop offset="0.54" stop-color="#ffffff" stop-opacity="0"/>'
          '<stop offset="1" stop-color="${_svgColor(dark)}" stop-opacity="0.32"/>'
          '</radialGradient>'
          '<radialGradient id="mFurBloom" cx="0.5" cy="0.5" r="0.5">'
          '<stop offset="0" stop-color="${_svgColor(light)}" stop-opacity="0.24"/>'
          '<stop offset="1" stop-color="${_svgColor(light)}" stop-opacity="0"/>'
          '</radialGradient>';
      final layers = '$prefix'
          '<rect x="-40" y="-40" width="300" height="300" fill="url(#mFurShade)"/>'
          '<circle cx="76" cy="70" r="56" fill="url(#mFurBloom)"/>'
          '<path d="$bodyPath" fill="none" stroke="${_svgColor(light)}" stroke-opacity="0.34" stroke-width="6.5"/>'
          '<path d="$bodyPath" fill="none" stroke="${_svgColor(light)}" stroke-opacity="0.18" stroke-width="2.8"/>'
          '$suffix';
      return _FinishMarkup(defs, layers);
  }
  return const _FinishMarkup('', '');
}

class MascotSvgCache {
  MascotSvgCache._();
  static final shared = MascotSvgCache._();
  final Map<String, String> _entries = {};
  final List<String> _order = [];

  String svg({
    required Map<String, Object?> bot,
    required Map<String, Object?> catalog,
    required Color surface,
    bool showFace = true,
  }) {
    final key = [
      showFace,
      bot['mascotBody'],
      bot['mascotExpression'],
      bot['mascotFaceColor'],
      bot['mascotBodyColor'],
      bot['color'],
      bot['mascotMaterial'],
      _svgColor(surface),
    ].join('|');
    final cached = _entries[key];
    if (cached != null) return cached;
    final value = buildMascotSvg(
        bot: bot, catalog: catalog, surface: surface, showFace: showFace);
    _entries[key] = value;
    _order.add(key);
    if (_order.length > 160) _entries.remove(_order.removeAt(0));
    return value;
  }
}
