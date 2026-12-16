// The chooser returns a preference. It cannot establish a trusted channel,
// grant a capability, switch a workspace, or copy a conversation.
import 'dart:async';

import 'package:fl_clash/ui/segmented_control.dart';
import 'package:fl_clash/ui/shape.dart';
import 'package:fl_clash/ui/surface.dart';
import 'package:fl_clash/ui/typography.dart';
import 'package:material_ui/material_ui.dart';

import '../app_icon.dart';
import '../core/moze_bridge.dart';
import '../primary_core.dart';
import 'moze_primitives.dart';
import 'moze_product_components.dart';
import 'moze_product_motion.dart';

String _title(BuildContext context) => mozeT(context, 'Primary device', '主核设备');

String _mode(BuildContext context, PrimaryMode mode) => switch (mode) {
      PrimaryMode.phoneFirst => mozeT(context, 'Phone first', '以手机为核心'),
      PrimaryMode.computerFirst => mozeT(context, 'Computer first', '以电脑为核心'),
    };

String _boundary(BuildContext context) => mozeT(
    context,
    'Changing this preference won’t move data or grant access.',
    '数据留在原设备，授权保持不变。');

/// User-controlled device labels must not create fake status rows or flip
/// the direction of neighbouring text. Identity always comes from the key.
String _label(String? input) => (input ?? '')
    .replaceAll(
        RegExp(
            r'[\x00-\x1f\x7f-\x9f\u061c\u200e\u200f\u2028-\u202e\u2066-\u2069]'),
        ' ')
    .trim();

/// A link result supplied by the authenticated route, never derived from
/// pairing or selection. This action is only available when a retry is valid.
class CoreHealthCapsule extends StatelessWidget {
  const CoreHealthCapsule({
    super.key, required this.health, this.onReconnect, this.phoneLink = false,
  });
  final PrimaryHealth health;
  final bool phoneLink;
  final VoidCallback? onReconnect;

  @override
  Widget build(BuildContext context) {
    final (text, icon, tone) = switch (health) {
      PrimaryHealth.unpaired => (
          mozeT(context, 'Unpaired', '未配对'),
          Icons.link_off,
          MozeTone.neutral
        ),
      PrimaryHealth.offline => (
          phoneLink ? mozeT(context, 'Paired · offline', '已配对未联机')
              : mozeT(context, 'Offline', '离线'),
          Icons.cloud_off_outlined,
          MozeTone.neutral
        ),
      PrimaryHealth.reconnecting => (
          mozeT(context, 'Reconnecting', '重连中'),
          Icons.sync,
          MozeTone.active
        ),
      PrimaryHealth.incompatible => (
          mozeT(context, 'Version mismatch', '版本不匹配'),
          Icons.warning_amber,
          MozeTone.attention
        ),
      PrimaryHealth.connected => (
          phoneLink ? mozeT(context, 'Online', '在线可用')
              : mozeT(context, 'Connected', '已连接'),
          Icons.link,
          MozeTone.active
        ),
    };
    final retry = health == PrimaryHealth.offline ? onReconnect : null;
    final retryLabel = mozeT(context, 'Reconnect', '重新连接');
    final scheme = Theme.of(context).colorScheme;
    final ink = MozeStyle.color(context, tone);
    final metrics = Theme.of(context).platform;
    final child = Material(
      color: context.raisedSurfaceLevel.colorOf(scheme),
      shape: AppShape.full,
      child: Padding(
        padding:
            const EdgeInsets.symmetric(horizontal: MozeStyle.gap, vertical: 4),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          spacing: 4,
          children: [
            AppIcon(retry != null ? Icons.refresh : icon, size: 16, color: ink),
            Flexible(
                child: Text(text,
                    style: AppTextStyle.caption1
                        .of(context, emphasized: true)
                        .copyWith(color: ink))),
          ],
        ),
      ),
    );
    return Semantics(
      liveRegion: true,
      button: retry == null ? null : true,
      child: retry == null
          ? child
          : Tooltip(
              message: retryLabel,
              child: ElasticPress(
                enabled: metrics != TargetPlatform.macOS,
                child: FocusRing(
                  shape: AppShape.full,
                  child: Material(
                    type: MaterialType.transparency,
                    child: InkWell(
                      key: const ValueKey('primary-reconnect'),
                      customBorder: AppShape.full,
                      onTap: retry,
                      child: Container(
                        constraints: BoxConstraints(
                            minHeight: MozeStyle.controlTarget(metrics),
                            minWidth: MozeStyle.touchTarget),
                        child: Center(
                            widthFactor: 1, heightFactor: 1, child: child),
                      ),
                    ),
                  ),
                ),
              ),
            ),
    );
  }
}

/// Fits a Moze settings group or a workspace picker. A local preference is
/// never represented as a successful peer handshake.
class CoreModeTile extends StatelessWidget {
  const CoreModeTile(
      {super.key,
      required this.value,
      required this.health,
      required this.onTap,
      this.isMac,
      this.peerLabel,
      this.onReconnect});
  final PrimaryCore value;
  final PrimaryHealth health;
  final bool? isMac;
  final String? peerLabel;
  final VoidCallback onTap;
  final VoidCallback? onReconnect;

  @override
  Widget build(BuildContext context) {
    final desktop =
        isMac ?? (Theme.of(context).platform == TargetPlatform.macOS);
    final remote = value.isRemote(isMac: desktop);
    final label = _label(peerLabel);
    return Semantics(
      hint: _boundary(context),
      child: MozeSettingRow(
        title: _title(context),
        icon: Icons.devices_outlined,
        subtitle: !value.valid
            ? mozeT(context, 'Preference unavailable', '主核偏好读取失败')
            : [
                _mode(context, value.mode),
                if (!remote)
                  mozeT(context, 'This device', '本机')
                else if (value.peerId != null && label.isNotEmpty)
                  label,
              ].join(' · '),
        onTap: onTap,
        trailing: !value.valid || !remote
            ? null
            : CoreHealthCapsule(
                health: health,
                onReconnect: value.peerId == null ? null : onReconnect,
              ),
      ),
    );
  }
}

/// The map is a snapshot of authorized peers only. The owner must revalidate
/// the chosen identity against the latest pairing state before saving/opening.
/// Never pick a single peer automatically, or equate “paired” with “online”.
Future<PrimaryCore?> showCoreModeChooser(
  BuildContext context, {
  required PrimaryCore value,
  required bool isMac,
  required Map<String, String> peers,
  Map<String, PrimaryHealth> peerHealth = const {},
  Future<PrimaryHealth> Function(String peerId)? onReconnect,
  VoidCallback? onPair,
}) async {
  final choices = {
    for (final entry in peers.entries)
      if (PrimaryCore.validPeerId(entry.key)) entry.key: _label(entry.value),
  };
  final result = await showDialog<({PrimaryCore? core, bool pair})>(
    context: context,
    animationStyle: MozeMotion.style(context),
    builder: (context) => _CoreChooser(
        initial: value,
        isMac: isMac,
        peers: choices,
        peerHealth: Map.unmodifiable(peerHealth),
        onReconnect: onReconnect,
        canPair: onPair != null),
  );
  if (!context.mounted) return null;
  if (result?.pair == true) onPair?.call();
  return result?.core;
}

class _CoreChooser extends StatefulWidget {
  const _CoreChooser(
      {required this.initial,
      required this.isMac,
      required this.peers,
      required this.peerHealth,
      required this.onReconnect,
      required this.canPair});
  final PrimaryCore initial;
  final bool isMac, canPair;
  final Map<String, String> peers;
  final Map<String, PrimaryHealth> peerHealth;
  final Future<PrimaryHealth> Function(String peerId)? onReconnect;

  @override
  State<_CoreChooser> createState() => _CoreChooserState();
}

class _CoreChooserState extends State<_CoreChooser> {
  late PrimaryMode _pending = widget.initial.mode;
  late String? _peer = widget.initial.valid &&
          widget.initial.isRemote(isMac: widget.isMac) &&
          widget.peers.containsKey(widget.initial.peerId)
      ? widget.initial.peerId
      : null;

  late final _health = Map<String, PrimaryHealth>.of(widget.peerHealth);

  Timer? _statusRefresh;
  bool _statusRefreshing = false;

  @override
  void initState() {
    super.initState();
    if (widget.isMac && widget.onReconnect != null && widget.peers.isNotEmpty) {
      _statusRefresh = Timer.periodic(const Duration(seconds: 4), (_) {
        unawaited(_refreshMacPresence());
      });
    }
  }

  Future<void> _refreshMacPresence() async {
    if (!mounted || _statusRefreshing ||
        ModalRoute.isCurrentOf(context) != true) return;
    final probe = widget.onReconnect;
    if (probe == null) return;
    _statusRefreshing = true;
    try {
      final checked = await Future.wait(widget.peers.keys.map((id) async {
        try {
          return MapEntry(id, await probe(id).timeout(const Duration(seconds: 2)));
        } catch (_) {
          return MapEntry(id, PrimaryHealth.offline);
        }
      }));
      if (!mounted || ModalRoute.isCurrentOf(context) != true) return;
      final changed = checked.where((entry) =>
          _health[entry.key] != PrimaryHealth.reconnecting &&
          _health[entry.key] != entry.value).toList();
      if (changed.isNotEmpty) setState(() => _health.addEntries(changed));
    } finally {
      _statusRefreshing = false;
    }
  }

  @override
  void dispose() {
    _statusRefresh?.cancel();
    super.dispose();
  }

  // A probe can update only its own row. It cannot select, save, authorize,
  // or route a workspace, even when the user switches peers mid-request.
  Future<void> _reconnect(String id) async {
    if (!mounted || ModalRoute.isCurrentOf(context) != true) return;
    final probe = widget.onReconnect;
    final remote = PrimaryCore(mode: _pending).isRemote(isMac: widget.isMac);
    if (probe == null || !remote || id != _peer ||
        !widget.peers.containsKey(id) || _health[id] != PrimaryHealth.offline) {
      return;
    }
    setState(() => _health[id] = PrimaryHealth.reconnecting);
    PrimaryHealth result;
    try {
      result = await probe(id).timeout(const Duration(seconds: 6));
    } catch (_) {
      result = PrimaryHealth.offline;
    }
    if (!mounted || ModalRoute.isCurrentOf(context) != true) return;
    setState(() => _health[id] = result);
  }

  void _choose(PrimaryMode mode) => setState(() => _pending = mode);

  Widget _modes(BuildContext context) {
    final choices = [
      for (final mode in PrimaryMode.values) (mode, _mode(context, mode))
    ];
    return LayoutBuilder(builder: (context, bounds) {
      // When a long translation or large font hides one segment, use two
      // accessible rows instead. Neither choice should need a horizontal drag.
      final painter = TextPainter(
          textDirection: Directionality.of(context),
          textScaler: MediaQuery.textScalerOf(context),
          maxLines: 1);
      final style = AppTextStyle.subheadline.of(context, emphasized: true);
      var width = 8.0;
      for (final option in choices) {
        painter.text = TextSpan(text: option.$2, style: style);
        painter.layout();
        width += 20 + painter.width.ceilToDouble();
      }
      painter.dispose();
      if (width <= bounds.maxWidth) {
        return SegmentedControl<PrimaryMode>(
            segments: choices,
            value: _pending,
            keyFor: (mode) => ValueKey('primary-${mode.name}'),
            onChanged: _choose);
      }
      return Column(mainAxisSize: MainAxisSize.min, children: [
        for (final (mode, label) in choices)
          MozeSettingRow(
              key: ValueKey('primary-${mode.name}'),
              title: label,
              selected: _pending == mode,
              showChevron: false,
              onTap: () => _choose(mode)),
      ]);
    });
  }

  Widget _devices(BuildContext context, bool remote) {
    final devices = widget.peers;
    final names = <String, int>{};
    for (final label in devices.values) {
      names.update(label, (count) => count + 1, ifAbsent: () => 1);
    }
    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        MozeStyle.divider(context),
        const SizedBox(height: MozeStyle.inset),
        Text(
            devices.isEmpty
                ? (widget.isMac
                    ? mozeT(context, 'No paired phone', '暂无已配对手机')
                    : mozeT(context, 'No paired computer', '暂无已配对电脑'))
                : (widget.isMac
                    ? mozeT(context, 'Paired phones', '已配对的手机')
                    : mozeT(context, 'Paired computers', '已配对的电脑')),
            style: MozeStyle.title(context)),
        const SizedBox(height: MozeStyle.gap),
        for (final entry in devices.entries)
          MozeSettingRow(
            key: ValueKey('primary-peer-${entry.key}'),
            title: entry.value.isEmpty
                ? mozeT(context, 'Unnamed device', '未命名设备')
                : entry.value,
            // Duplicate names must still be distinguishable. These are
            // public pairing IDs, not credentials or network addresses.
            subtitle: entry.value.isEmpty || names[entry.value] != 1
                ? entry.key
                : null,
            icon: widget.isMac ? Icons.smartphone_outlined : Icons.laptop_mac,
            showChevron: false,
            selected: remote && entry.key == _peer,
            trailing: _health[entry.key] == null
                ? null
                : Wrap(
                    spacing: 4,
                    crossAxisAlignment: WrapCrossAlignment.center,
                    children: [
                      CoreHealthCapsule(
                        health: _health[entry.key]!,
                        phoneLink: widget.isMac,
                        onReconnect: widget.onReconnect != null &&
                                remote && entry.key == _peer
                            ? () => _reconnect(entry.key)
                            : null,
                      ),
                      if (remote && entry.key == _peer)
                        AppIcon(Icons.check,
                            size: 18,
                            color: Theme.of(context).colorScheme.primary),
                    ],
                  ),
            // Keep both choices and the list stationary during a reversal.
            // Picking an explicit peer only stages a change, never saves it.
            onTap: () => setState(() {
              _peer = entry.key;
              _pending = widget.isMac
                  ? PrimaryMode.phoneFirst
                  : PrimaryMode.computerFirst;
            }),
          ),
        if (widget.canPair)
          Align(
              alignment: AlignmentDirectional.centerStart,
              child: TextButton(
                key: const ValueKey('primary-pair'),
                onPressed: () =>
                    Navigator.of(context).pop((core: null, pair: true)),
                child: Text(mozeT(context, 'Pair a device', '配对设备')),
              )),
        if (devices.isEmpty && !widget.canPair)
          Text(
              mozeT(context, 'Pair a device in Devices to use this mode.',
                  '请到设备管理里完成配对。'),
              style: MozeStyle.metadata(context)),
      ],
    );
  }

  @override
  Widget build(BuildContext context) {
    final proposal = PrimaryCore(mode: _pending, peerId: _peer);
    final remote = proposal.isRemote(isMac: widget.isMac);
    final next = remote ? proposal : PrimaryCore(mode: _pending);
    final changed = !widget.initial.hasPreference ||
        next.mode != widget.initial.mode ||
        next.peerId != widget.initial.peerId;
    final peerReady = _peer != null && widget.peers.containsKey(_peer) &&
        _health[_peer] != PrimaryHealth.unpaired &&
        _health[_peer] != PrimaryHealth.incompatible &&
        _health[_peer] != PrimaryHealth.reconnecting;
    final canApply = changed && next.valid && (!remote || peerReady);
    final scheme = Theme.of(context).colorScheme;
    final level = SurfaceLevel.floatingOf(scheme);
    final actions = MozeActionRow(alignment: WrapAlignment.end, children: [
      TextButton(
          key: const ValueKey('primary-cancel'),
          onPressed: () => Navigator.of(context).pop(),
          child: Text(mozeT(context, 'Cancel', '取消'))),
      ElasticPress(
          child: FilledButton(
        key: const ValueKey('primary-apply'),
        onPressed: !canApply
            ? null
            : () {
                if (ModalRoute.of(context)?.isCurrent == true) {
                  Navigator.of(context).pop((core: next, pair: false));
                }
              },
        child: Text(mozeT(context, 'Apply', '确认切换')),
      )),
    ]);
    return Dialog(
      insetPadding: const EdgeInsets.all(MozeStyle.gutter),
      constraints: const BoxConstraints(maxWidth: 420),
      shape: AppShape.xl,
      backgroundColor: level.colorOf(scheme),
      clipBehavior: Clip.antiAlias,
      child: SurfaceScope(
        level: level,
        child: Padding(
          padding: const EdgeInsets.all(MozeStyle.gutter),
          child: LayoutBuilder(builder: (context, bounds) {
            final pinActions = bounds.maxHeight > 260 &&
                bounds.maxHeight > MediaQuery.textScalerOf(context).scale(180);
            return Column(mainAxisSize: MainAxisSize.min, children: [
              Flexible(
                  child: SingleChildScrollView(
                primary: false,
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Semantics(
                        header: true,
                        namesRoute: true,
                        child: Text(_title(context),
                            style: AppTextStyle.title3
                                .of(context, emphasized: true))),
                    const SizedBox(height: MozeStyle.inset),
                    _modes(context),
                    const SizedBox(height: MozeStyle.inset),
                    Text(_boundary(context),
                        style: MozeStyle.metadata(context)),
                    const SizedBox(height: MozeStyle.gutter),
                    _devices(context, remote),
                    if (!pinActions) actions,
                  ],
                ),
              )),
              if (pinActions) ...[
                const SizedBox(height: MozeStyle.gap),
                actions
              ],
            ]);
          }),
        ),
      ),
    );
  }
}
