import 'package:fl_clash/ui/icons/icons.dart';
import 'package:flutter_svg/flutter_svg.dart';
import 'package:material_ui/material_ui.dart';

import 'moze_assets.dart';
import 'widgets/moze_appearance.dart';
import 'widgets/moze_remote_visual_scope.dart';

/// Small labels get a contrast-adjusted fill. A standalone accent glyph
/// still takes FlClash's original vivid blue, including during theme changes.
class MozeGlyphAccent extends ThemeExtension<MozeGlyphAccent> {
  const MozeGlyphAccent(this.color);
  final Color color;

  @override
  MozeGlyphAccent copyWith({Color? color}) =>
      MozeGlyphAccent(color ?? this.color);

  @override
  MozeGlyphAccent lerp(MozeGlyphAccent? other, double t) => other == null
      ? this
      : MozeGlyphAccent(Color.lerp(color, other.color, t)!);
}

/// Keeps the product's icon vocabulary. Exact matches use FlClash's 24-unit
/// canvas; Moze-only symbols, portraits and marks keep their original artwork.
class AppIcon extends StatelessWidget {
  const AppIcon(
    this.icon, {
    this.size,
    this.color,
    this.semanticLabel,
    this.listLeading = false,
    super.key,
  }) : _name = null;

  const AppIcon.named(
    String name, {
    this.size,
    this.color,
    this.semanticLabel,
    this.listLeading = false,
    super.key,
  })  : icon = null,
        _name = name;

  final IconData? icon;
  final String? _name;
  final double? size;
  final Color? color;
  final String? semanticLabel;
  final bool listLeading;

  static final Map<IconData, String> _assets = {
    Icons.add: 'plus',
    Icons.add_comment_outlined: 'chat-add',
    Icons.add_link: 'link',
    Icons.arrow_back: 'back',
    Icons.arrow_back_ios: 'back',
    Icons.arrow_downward: 'arrow-down',
    Icons.arrow_forward: 'forward',
    Icons.arrow_upward: 'arrow-up',
    Icons.attach_file: 'attach',
    Icons.auto_awesome_outlined: 'sparkles',
    Icons.bar_chart: 'chart',
    Icons.bar_chart_outlined: 'chart',
    Icons.bolt_outlined: 'bolt',
    Icons.brightness_auto_outlined: 'sun-system',
    Icons.build_circle_outlined: 'tool',
    Icons.build_outlined: 'tool',
    Icons.calendar_month_outlined: 'calendar',
    Icons.calendar_today_outlined: 'calendar-today',
    Icons.call_split_outlined: 'fork',
    Icons.chat_bubble: 'chat-active',
    Icons.chat_bubble_outline: 'chat',
    Icons.check: 'check',
    Icons.check_rounded: 'check',
    Icons.check_circle: 'check-circle',
    Icons.check_circle_outline: 'check-circle',
    Icons.chevron_right: 'chevron-right',
    Icons.circle: 'dot',
    Icons.circle_outlined: 'circle-outline',
    Icons.close: 'close',
    Icons.cloud_off_outlined: 'cloud-off',
    Icons.cloud_outlined: 'cloud',
    Icons.colorize: 'eyedropper',
    Icons.compress_outlined: 'compress',
    Icons.computer: 'laptop',
    Icons.computer_outlined: 'laptop',
    Icons.contrast_outlined: 'contrast',
    Icons.copy: 'copy',
    Icons.copy_all_outlined: 'copy',
    Icons.copy_outlined: 'copy',
    Icons.credit_card_outlined: 'card',
    Icons.dark_mode_outlined: 'moon',
    Icons.dashboard_customize: 'board-active',
    Icons.dashboard_customize_outlined: 'board',
    Icons.delete_outline: 'delete',
    Icons.desktop_windows_outlined: 'desktop',
    Icons.devices: 'devices-active',
    Icons.devices_other_rounded: 'devices',
    Icons.devices_outlined: 'devices',
    Icons.done: 'check',
    Icons.done_all: 'check-double',
    Icons.download_outlined: 'download',
    Icons.edit_outlined: 'edit',
    Icons.error_outline: 'error',
    Icons.expand_less: 'chevron-up',
    Icons.expand_more: 'chevron-down',
    Icons.file_upload_outlined: 'upload',
    Icons.filter_list: 'filter',
    Icons.flag: 'flag',
    Icons.folder: 'folder',
    Icons.folder_outlined: 'folder',
    Icons.forum_outlined: 'rooms',
    Icons.grid_view: 'more-active',
    Icons.grid_view_outlined: 'more',
    Icons.group_outlined: 'people',
    Icons.help_outline: 'help',
    Icons.history: 'history',
    Icons.home: 'home-active',
    Icons.home_outlined: 'home',
    Icons.image_outlined: 'image',
    Icons.inbox: 'inbox-active',
    Icons.inbox_outlined: 'inbox',
    Icons.info_outline: 'info',
    Icons.insert_drive_file_outlined: 'file',
    Icons.language: 'world',
    Icons.language_outlined: 'world',
    Icons.laptop_mac: 'laptop',
    Icons.light_mode_outlined: 'sun',
    Icons.link: 'link',
    Icons.link_off: 'link-off',
    Icons.lock: 'lock',
    Icons.lock_outline: 'lock',
    Icons.menu: 'menu',
    Icons.mic_none: 'mic',
    Icons.more_horiz: 'overflow',
    Icons.more_vert: 'overflow-vertical',
    Icons.mouse_outlined: 'mouse',
    Icons.notifications_none: 'bell',
    Icons.open_in_full: 'fullscreen',
    Icons.open_in_new: 'external',
    Icons.palette_outlined: 'palette',
    Icons.person_outline: 'avatar',
    Icons.photo_outlined: 'image',
    Icons.play_arrow: 'play',
    Icons.play_arrow_rounded: 'play',
    Icons.preview_outlined: 'preview',
    Icons.privacy_tip_outlined: 'shield',
    Icons.public_outlined: 'world',
    Icons.push_pin: 'pin-active',
    Icons.push_pin_outlined: 'pin',
    Icons.qr_code_scanner: 'qr-scan',
    Icons.radar: 'radar',
    Icons.receipt_long_outlined: 'receipt',
    Icons.refresh: 'refresh',
    Icons.reply_outlined: 'reply',
    Icons.restart_alt: 'reset',
    Icons.savings_outlined: 'budget',
    Icons.schedule: 'tasks-active',
    Icons.schedule_outlined: 'tasks',
    Icons.screen_share_outlined: 'screen-share',
    Icons.search: 'search',
    Icons.send: 'send',
    Icons.send_rounded: 'send',
    Icons.settings_outlined: 'settings',
    Icons.settings_suggest_outlined: 'settings',
    Icons.share_outlined: 'share',
    Icons.shield_outlined: 'shield',
    Icons.smart_toy_outlined: 'robot',
    Icons.smartphone_outlined: 'phone',
    Icons.sort: 'sort',
    Icons.south: 'arrow-down',
    Icons.splitscreen: 'split-screen-active',
    Icons.splitscreen_outlined: 'split-screen',
    Icons.stop: 'stop',
    Icons.swap_horiz: 'switch',
    Icons.tune: 'tune',
    Icons.tune_rounded: 'tune',
    Icons.unfold_more: 'unfold',
    Icons.verified_user_outlined: 'shield',
    Icons.vertical_split_outlined: 'sidebar',
    Icons.volume_up_outlined: 'volume',
    Icons.warning_amber: 'warning',
    Icons.wifi_off: 'wifi-off',
    Icons.wifi_off_rounded: 'wifi-off',
    Icons.wifi_tethering: 'radar',
    Icons.workspaces: 'workspace-active',
    Icons.workspaces_outlined: 'workspace',
  };

  static const chatGlyph = Glyph([
    GlyphPath(
        'M8 4H16C19.4 4 21.5 6.3 21.5 10V12.5C21.5 16.2 19.1 18.5 15.5 18.5H11L6 21V18C3.7 17 2.5 15 2.5 12.5V10C2.5 6.3 4.6 4 8 4Z'),
  ]);

  static const overflowHorizGlyph = Glyph([
    GlyphCircle(5.5, 12, 1.25, role: GlyphRole.line, solid: true),
    GlyphCircle(12, 12, 1.25, role: GlyphRole.line, solid: true),
    GlyphCircle(18.5, 12, 1.25, role: GlyphRole.line, solid: true),
  ]);

  static const micGlyph = Glyph([
    GlyphBox(9.2, 3.6, 14.8, 14.4, 2.8, role: GlyphRole.line),
    GlyphPath('M6.2 11.8V12.4A5.8 5.8 0 0 0 17.8 12.4V11.8',
        role: GlyphRole.line),
    GlyphPolyline([GlyphVertex(12, 18.2), GlyphVertex(12, 20.6)],
        role: GlyphRole.line),
    GlyphPolyline([GlyphVertex(9.4, 20.6), GlyphVertex(14.6, 20.6)],
        role: GlyphRole.line),
  ]);

  // Additional controls without a Moze SVG. Leave unknown meanings alone:
  // a clock is not a checklist, and the four-square grid is not an ellipsis.
  static final _controls = <IconData, Glyph>{
    Icons.bolt: AppGlyphs.bolt,
    Icons.camera_alt_outlined: AppGlyphs.camera,
    Icons.check_circle_outline_rounded: AppGlyphs.checkCircle,
    Icons.code: AppGlyphs.code,
    Icons.content_copy: AppGlyphs.copy,
    Icons.content_paste: AppGlyphs.paste,
    Icons.dns_outlined: AppGlyphs.dns,
    Icons.edit_note: AppGlyphs.compose,
    Icons.edit_note_outlined: AppGlyphs.compose,
    Icons.error_outline_rounded: AppGlyphs.error,
    Icons.key_outlined: AppGlyphs.key,
    Icons.lock_open_rounded: AppGlyphs.lockOpen,
    Icons.lock_outline_rounded: AppGlyphs.lock,
    Icons.password: AppGlyphs.password,
    Icons.redo: AppGlyphs.redo,
    Icons.refresh_rounded: AppGlyphs.refresh,
    Icons.select_all: AppGlyphs.selectAll,
    Icons.settings: AppGlyphs.settings,
    Icons.star: AppGlyphs.star,
    Icons.star_border: AppGlyphs.star,
    Icons.sync: AppGlyphs.sync,
    Icons.terminal: AppGlyphs.logs,
    Icons.terminal_outlined: AppGlyphs.logs,
    Icons.undo: AppGlyphs.undo,
    Icons.verified_outlined: AppGlyphs.verified,
    Icons.visibility_outlined: AppGlyphs.eye,
    Icons.visibility_off_outlined: AppGlyphs.eyeOff,
    Icons.vpn_key_outlined: AppGlyphs.key,
    Icons.wrap_text: AppGlyphs.wrap,
  };

  static const _glyphs = <String, Glyph>{
    'avatar': AppGlyphs.account,
    'board': AppGlyphs.dashboard,
    'chat': chatGlyph,
    'file': AppGlyphs.profiles,
    'preview': AppGlyphs.eye,
    'tool': AppGlyphs.wrench,
    'plus': AppGlyphs.add,
    'arrow-down': AppGlyphs.arrowDown,
    'arrow-up': AppGlyphs.arrowUp,
    'bolt': AppGlyphs.bolt,
    'check': AppGlyphs.check,
    'check-circle': AppGlyphs.checkCircle,
    'check-double': AppGlyphs.checkDouble,
    'chevron-down': AppGlyphs.chevronDown,
    'chevron-up': AppGlyphs.chevronUp,
    'chevron-right': AppGlyphs.chevronForward,
    'close': AppGlyphs.close,
    'copy': AppGlyphs.copy,
    'delete': AppGlyphs.delete,
    'devices': AppGlyphs.devices,
    'edit': AppGlyphs.edit,
    'error': AppGlyphs.error,
    'external': AppGlyphs.openExternal,
    'eyedropper': AppGlyphs.eyedropper,
    'filter': AppGlyphs.filter,
    'history': AppGlyphs.clock,
    'image': AppGlyphs.photos,
    'info': AppGlyphs.info,
    'link': AppGlyphs.link,
    'lock': AppGlyphs.lock,
    'mic': micGlyph,
    'overflow': overflowHorizGlyph,
    'palette': AppGlyphs.palette,
    'pin': AppGlyphs.pin,
    'qr-scan': AppGlyphs.qrCode,
    'refresh': AppGlyphs.refresh,
    'reset': AppGlyphs.reset,
    'search': AppGlyphs.search,
    'send': AppGlyphs.send,
    'settings': AppGlyphs.settings,
    'sidebar': AppGlyphs.split,
    'sort': AppGlyphs.sort,
    'sparkles': AppGlyphs.sparkle,
    'sun': AppGlyphs.sun,
    'switch': AppGlyphs.swap,
    'tasks': AppGlyphs.clock,
    'tune': AppGlyphs.sliders,
    'upload': AppGlyphs.upload,
    'warning': AppGlyphs.warning,
    'wifi-off': AppGlyphs.wifiOff,
    'world': AppGlyphs.proxies,
  };

  @override
  Widget build(BuildContext context) {
    final asset = _name ?? _assets[icon];
    final active = asset?.endsWith('-active') == true || icon == Icons.star;
    final name = active ? asset?.replaceFirst('-active', '') : asset;
    // Remote controls are pinned to the 406 Icon/SVG renderer, including
    // custom sizes, accessibility labels, tint and text direction.
    final remote = MozeRemoteVisualScope.active(context);
    final glyph = remote
        ? null
        : name == 'back'
            ? AppGlyphs.backFor(Theme.of(context).platform)
            : _controls[icon] ?? _glyphs[name];
    final app = Theme.of(context);
    final theme = IconTheme.of(context);
    final tintOverride =
        !remote && (color ?? theme.color) == app.colorScheme.primary
            ? app.extension<MozeGlyphAccent>()?.color
            : null;
    if (asset == null && glyph == null) {
      return Icon(icon,
          size: size,
          color: tintOverride ?? color,
          semanticLabel: semanticLabel);
    }

    final baseSize = size ?? theme.size ?? 24;
    final extent = theme.applyTextScaling == true
        ? MediaQuery.textScalerOf(context).scale(baseSize)
        : baseSize;
    final baseColor =
        tintOverride ?? color ?? theme.color ?? app.colorScheme.onSurface;
    if (glyph != null) {
      // Only binary user choices get an animation controller, not each
      // passive icon in a long list. GlyphIcon applies theme opacity itself.
      final toggle = glyph == AppGlyphs.pin || glyph == AppGlyphs.star;
      final mark = toggle && !MediaQuery.disableAnimationsOf(context)
          ? IconTheme.merge(
              data: IconThemeData(size: extent, color: baseColor),
              child: AnimatedGlyph(
                key: ValueKey(glyph),
                glyph: glyph,
                filled: active,
              ),
            )
          : GlyphIcon(glyph,
              size: extent, color: baseColor, fill: active || (listLeading && !toggle && MozeAppearanceScope.of(context).filledIcons) ? 1 : null);
      return semanticLabel == null
          ? mark
          : Semantics(label: semanticLabel, child: mark);
    }
    final opacity = theme.opacity ?? 1;
    final tint = baseColor.withValues(alpha: baseColor.a * opacity);
    return SvgPicture.asset(
      MozeAssets.key('assets/icons/$asset.svg'),
      width: extent,
      height: extent,
      colorFilter: ColorFilter.mode(tint, BlendMode.srcIn),
      matchTextDirection: icon?.matchTextDirection ?? asset == 'back',
      semanticsLabel: semanticLabel,
      excludeFromSemantics: semanticLabel == null,
    );
  }
}
