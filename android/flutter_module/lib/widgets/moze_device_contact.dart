import 'package:material_ui/material_ui.dart';

import '../device_contact.dart';
import 'moze_product_components.dart';

String _localeText(BuildContext context, String en, String zh) =>
    Localizations.localeOf(context).languageCode.toLowerCase().startsWith('zh')
        ? zh
        : en;

/// Shows the last real contact and four independently confirmed capabilities
/// for one device. Never claims a whole device is controllable because one
/// interface answered.
class MozeDeviceContactStrip extends StatelessWidget {
  const MozeDeviceContactStrip({
    required this.contact,
    this.clock,
    this.showNote = false,
    this.compact = false,
    super.key,
  });

  final MozeDeviceContact contact;
  final DateTime Function()? clock;
  final bool showNote;
  final bool compact;

  @override
  Widget build(BuildContext context) {
    final now = (clock ?? DateTime.now)();
    final last = contact.effectiveLastContact(now);
    final material = MaterialLocalizations.of(context);
    final lastLabel = last == null
        ? _localeText(context, 'not yet verified', '尚未核实')
        : '${material.formatShortDate(last.toLocal())} '
            '${material.formatTimeOfDay(TimeOfDay.fromDateTime(last.toLocal()), alwaysUse24HourFormat: true)}';
    final key = contact.deviceKey;
    return Column(
      key: ValueKey('device-contact-$key'),
      crossAxisAlignment: CrossAxisAlignment.start,
      mainAxisSize: MainAxisSize.min,
      children: [
        Text(
          _localeText(
            context,
            'Last successful contact: $lastLabel',
            '最近成功联系：$lastLabel',
          ),
          key: ValueKey('device-last-contact-$key'),
          style: MozeStyle.metadata(context),
        ),
        const SizedBox(height: 4),
        Wrap(
          spacing: 8,
          runSpacing: 4,
          children: [
            for (final facet in MozeDeviceFacet.values)
              _facetLabel(context, facet, contact.status(facet, now), key),
          ],
        ),
        if (showNote) ...[
          const SizedBox(height: 4),
          Text(
            _localeText(
              context,
              'Online, readable workspace, file access and desktop control are confirmed separately; stale or missing receipts show as not yet verified.',
              '设备在线、工作区可读、文件可访问、桌面可控分别确认；回执过期或缺失时显示“尚未核实”。',
            ),
            style: MozeStyle.metadata(context),
          ),
        ],
      ],
    );
  }

  Widget _facetLabel(
    BuildContext context,
    MozeDeviceFacet facet,
    MozeFacetStatus status,
    String key,
  ) {
    final label = switch (facet) {
      MozeDeviceFacet.online => _localeText(context, 'Device online', '设备在线'),
      MozeDeviceFacet.workspaceReadable =>
        _localeText(context, 'Workspace readable', '工作区可读'),
      MozeDeviceFacet.fileAccessible =>
        _localeText(context, 'Files accessible', '文件可访问'),
      MozeDeviceFacet.desktopControllable =>
        _localeText(context, 'Desktop controllable', '桌面可控'),
    };
    final state = switch (status.state) {
      MozeFacetState.confirmed => _localeText(context, 'Available', '可用'),
      MozeFacetState.unverified => status.granted == true
          ? _localeText(context, 'Allowed · not yet verified', '已授权但未验证')
          : _localeText(context, 'Not yet verified', '尚未核实'),
      MozeFacetState.notAllowed => _localeText(context, 'Not allowed', '未授权'),
      MozeFacetState.failed =>
        _localeText(context, 'Temporarily unavailable', '暂不可用'),
    };
    String? stamp;
    final at = status.at?.toLocal();
    if (at != null) {
      final material = MaterialLocalizations.of(context);
      final time = material.formatTimeOfDay(
          TimeOfDay.fromDateTime(at), alwaysUse24HourFormat: true);
      final date = material.formatShortDate(at);
      stamp = status.isConfirmed
          ? _localeText(context, 'Verified $date $time', '已确认 $date $time')
          : _localeText(context, 'Last confirmed $date $time',
              '上次确认 $date $time');
    }
    final icon = switch (status.state) {
      MozeFacetState.confirmed => Icons.check_circle_outline,
      MozeFacetState.unverified => Icons.help_outline,
      MozeFacetState.notAllowed => Icons.block,
      MozeFacetState.failed => Icons.error_outline,
    };
    final tone = switch (status.state) {
      MozeFacetState.confirmed => MozeTone.active,
      MozeFacetState.unverified => MozeTone.neutral,
      MozeFacetState.notAllowed => MozeTone.attention,
      MozeFacetState.failed => MozeTone.error,
    };
    return MozeStatusLabel(
      key: ValueKey('device-facet-$key-${facet.name}'),
      '$label · $state',
      icon: icon,
      tone: tone,
      detail: stamp,
    );
  }
}
