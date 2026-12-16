// Moze 0.4.6 (406) theme, kept verbatim for remote UI compatibility.
// Do not replace remote geometry or gesture handling with shared UI controls.
import 'package:material_ui/material_ui.dart';
import 'package:flutter/foundation.dart' show defaultTargetPlatform;
import '../app_icon.dart';
import '../predictive_back.dart';
import 'moze_remote_visual_scope.dart';
import 'moze_appearance.dart';
import 'package:fl_clash/ui/liquid_glass.dart' show LiquidGlassScope;

final _cache = <(TargetPlatform, Brightness, bool), ThemeData>{};

class MozeProtectedRemote extends StatefulWidget {
  const MozeProtectedRemote({super.key, required this.child});
  final Widget child;

  @override
  State<MozeProtectedRemote> createState() => _MozeProtectedRemoteState();
}

class _MozeProtectedRemoteState extends State<MozeProtectedRemote> {
  @override
  void initState() {
    super.initState();
    MozeRemoteVisualActivity.enter();
  }

  @override
  void dispose() {
    MozeRemoteVisualActivity.leave();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final current = Theme.of(context).colorScheme;
    final black = current.brightness == Brightness.dark &&
        current.surface == const Color(0xFF000000);
    final value = _cache.putIfAbsent(
      (defaultTargetPlatform, current.brightness, black),
      () => _build406RemoteTheme(current.brightness, amoled: black),
    );
    // Isolate the existing 406 controls from the app's custom scale and
    // glass. Keep platform accessibility scaling and the live keyboard insets.
    final media = MediaQuery.of(context);
    final customScale = MozeAppearanceScope.of(context).scale;
    return MediaQuery(
      data: customScale == null ? media : media.copyWith(
          textScaler: MediaQueryData.fromView(View.of(context)).textScaler),
      child: LiquidGlassScope(
        enabled: false,
        child: Theme(
          data: value,
          child: MozeRemoteVisualScope(child: widget.child),
        ),
      ),
    );
  }
}

ThemeData _build406RemoteTheme(Brightness brightness, {required bool amoled}) {
  final dark = brightness == Brightness.dark;
  final background = amoled
      ? const Color(0xFF000000)
      : dark
          ? const Color(0xFF121419)
          : const Color(0xFFF3F5F8);
  final primary = dark ? const Color(0xFF9BC4FF) : const Color(0xFF285D9F);
  final surfaces = amoled
      ? const [
          Color(0xFF000000),
          Color(0xFF090A0C),
          Color(0xFF111316),
          Color(0xFF191C20),
          Color(0xFF24282E),
        ]
      : dark
          ? const [
              Color(0xFF121419),
              Color(0xFF191C22),
              Color(0xFF20242B),
              Color(0xFF292E37),
              Color(0xFF333A45),
            ]
          : const [
              Color(0xFFF3F5F8),
              Color(0xFFFFFFFF),
              Color(0xFFEAEDF2),
              Color(0xFFE2E6EC),
              Color(0xFFD8DEE7),
            ];
  final scheme = ColorScheme.fromSeed(
    seedColor: const Color(0xFF4386D5),
    brightness: brightness,
    surface: background,
  ).copyWith(
    primary: primary,
    onPrimary: dark ? const Color(0xFF0D1B2B) : Colors.white,
    secondaryContainer:
        dark ? const Color(0xFF27384D) : const Color(0xFFDCE8F8),
    onSecondaryContainer:
        dark ? const Color(0xFFD8E8FF) : const Color(0xFF183554),
    surface: surfaces[0],
    surfaceDim: surfaces[0],
    surfaceBright: surfaces[4],
    surfaceContainerLowest: surfaces[0],
    surfaceContainerLow: surfaces[1],
    surfaceContainer: surfaces[2],
    surfaceContainerHigh: surfaces[3],
    surfaceContainerHighest: surfaces[4],
    onSurface: dark ? const Color(0xFFE5E7EB) : const Color(0xFF20252D),
    onSurfaceVariant: dark ? const Color(0xFFC2C8D1) : const Color(0xFF4D5662),
    outline: dark ? const Color(0xFF454B55) : const Color(0xFFC6CDD7),
    outlineVariant: dark ? const Color(0xFF30353E) : const Color(0xFFE0E4EA),
  );
  const shapeSmall = RoundedSuperellipseBorder(
      borderRadius: BorderRadius.all(Radius.circular(14)));
  const shapeMedium = RoundedSuperellipseBorder(
      borderRadius: BorderRadius.all(Radius.circular(20)));
  const shapeLarge = RoundedSuperellipseBorder(
      borderRadius: BorderRadius.all(Radius.circular(28)));
  final cardShape = RoundedSuperellipseBorder(
    borderRadius: const BorderRadius.all(Radius.circular(16)),
    side: BorderSide(
      color: scheme.outlineVariant.withValues(alpha: dark ? 0.42 : 0.65),
      width: 1,
    ),
  );
  final baseTextTheme = ThemeData(
    useMaterial3: true,
    colorScheme: scheme,
    fontFamily: 'GoogleSans',
    fontFamilyFallback: const ['NotoSansSC', 'sans-serif'],
  ).textTheme;
  return ThemeData(
    useMaterial3: true,
    colorScheme: scheme,
    fontFamily: 'GoogleSans',
    fontFamilyFallback: const ['NotoSansSC', 'sans-serif'],
    scaffoldBackgroundColor: scheme.surface,
    pageTransitionsTheme: PageTransitionsTheme(builders: {
      ...const PageTransitionsTheme().builders,
      TargetPlatform.android: const MozePredictiveBackPageTransitionsBuilder(),
    }),
    dividerColor: scheme.onSurface.withValues(alpha: .12),
    visualDensity: VisualDensity.standard,
    textTheme: baseTextTheme.apply(fontFamily: 'GoogleSans').copyWith(
          headlineSmall: const TextStyle(
              fontFamily: 'GoogleSans',
              fontSize: 24,
              height: 1.2,
              fontWeight: FontWeight.w600),
          titleLarge: const TextStyle(
              fontFamily: 'GoogleSans',
              fontSize: 22,
              height: 1.25,
              fontWeight: FontWeight.w600),
          titleMedium: const TextStyle(
              fontFamily: 'GoogleSans',
              fontSize: 16,
              height: 1.35,
              fontWeight: FontWeight.w600),
          bodyLarge: const TextStyle(
              fontFamily: 'GoogleSans', fontSize: 16, height: 1.45),
          bodyMedium: const TextStyle(
              fontFamily: 'GoogleSans', fontSize: 14, height: 1.4),
          labelLarge: const TextStyle(
              fontFamily: 'GoogleSans',
              fontSize: 14,
              height: 1.25,
              fontWeight: FontWeight.w600),
          labelMedium: const TextStyle(
              fontFamily: 'GoogleSans',
              fontSize: 12,
              height: 1.3,
              fontWeight: FontWeight.w500),
          labelSmall: const TextStyle(
              fontFamily: 'GoogleSans',
              fontSize: 11,
              height: 1.2,
              fontWeight: FontWeight.w500),
        ),
    appBarTheme: AppBarTheme(
      backgroundColor: scheme.surface,
      foregroundColor: scheme.onSurface,
      scrolledUnderElevation: 0,
      centerTitle: false,
      titleTextStyle: TextStyle(
          color: scheme.onSurface,
          fontSize: 22,
          height: 1.25,
          fontWeight: FontWeight.w600),
      iconTheme: IconThemeData(color: scheme.onSurfaceVariant, size: 22),
    ),
    actionIconTheme: ActionIconThemeData(
      backButtonIconBuilder: (_) => const AppIcon(Icons.arrow_back),
      closeButtonIconBuilder: (_) => const AppIcon(Icons.close),
      drawerButtonIconBuilder: (_) => const AppIcon(Icons.menu),
      endDrawerButtonIconBuilder: (_) => const AppIcon(Icons.menu),
    ),
    iconTheme: IconThemeData(color: scheme.onSurfaceVariant, size: 22),
    iconButtonTheme: IconButtonThemeData(
      style: IconButton.styleFrom(
        minimumSize: const Size(48, 48),
        padding: const EdgeInsets.all(12),
        shape: const RoundedSuperellipseBorder(
          borderRadius: BorderRadius.all(Radius.circular(16)),
        ),
      ),
    ),
    navigationBarTheme: NavigationBarThemeData(
      height: 76,
      backgroundColor: scheme.surfaceContainer,
      indicatorColor: scheme.secondaryContainer,
      labelTextStyle: WidgetStatePropertyAll(
          TextStyle(color: scheme.onSurfaceVariant, fontSize: 12)),
    ),
    cardTheme: CardThemeData(
      color: scheme.surfaceContainerLow,
      surfaceTintColor: Colors.transparent,
      elevation: 0,
      margin: EdgeInsets.zero,
      shape: cardShape,
    ),
    dialogTheme: DialogThemeData(
      backgroundColor: scheme.surfaceContainerHigh,
      shape: shapeLarge,
    ),
    bottomSheetTheme: BottomSheetThemeData(
      backgroundColor: scheme.surface,
      modalBackgroundColor: scheme.surface,
      shape: const RoundedSuperellipseBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(30)),
      ),
    ),
    popupMenuTheme: PopupMenuThemeData(
        color: scheme.surfaceContainerHigh, shape: shapeMedium),
    menuTheme: MenuThemeData(
      style: MenuStyle(
        backgroundColor: WidgetStatePropertyAll(scheme.surfaceContainerHigh),
        shape: WidgetStatePropertyAll(shapeMedium),
      ),
    ),
    inputDecorationTheme: InputDecorationTheme(
      filled: true,
      fillColor: scheme.surfaceContainerLow,
      border: OutlineInputBorder(
        borderSide: BorderSide.none,
        borderRadius: BorderRadius.circular(16),
      ),
    ),
    chipTheme: ChipThemeData(
      shape: shapeSmall,
      side: BorderSide.none,
      backgroundColor: scheme.surfaceContainerHigh,
    ),
    filledButtonTheme: FilledButtonThemeData(
      style: ButtonStyle(shape: WidgetStatePropertyAll(shapeMedium)),
    ),
    textButtonTheme: TextButtonThemeData(
      style: ButtonStyle(shape: WidgetStatePropertyAll(shapeSmall)),
    ),
    outlinedButtonTheme: OutlinedButtonThemeData(
      style: ButtonStyle(shape: WidgetStatePropertyAll(shapeMedium)),
    ),
    listTileTheme: const ListTileThemeData(
        minVerticalPadding: 8,
        contentPadding: EdgeInsets.symmetric(horizontal: 16)),
  );
}
