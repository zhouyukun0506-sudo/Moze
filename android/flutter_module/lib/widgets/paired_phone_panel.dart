import 'package:material_ui/material_ui.dart';

import '../app_icon.dart';
import '../core/moze_bridge.dart' show mozeT;
import '../device_contact.dart';
import 'moze_device_contact.dart';
import 'moze_product_components.dart';
import 'moze_settings_layout.dart';

/// A phone identity belongs to the Companion registry, not the app's web
/// sessions. A bad row must never turn the whole list into "nothing paired".
class PairedPhone {
  const PairedPhone._(
      this.id,
      this.name,
      this.model,
      this.connected,
      this.pending,
      this.lastSeen,
      this.cloudDesktopAccess,
      this.browserControlAccess,
      this.desktopViewAccess,
      this.desktopControlAccess,
      this.desktopFileAccess,
      this.desktopExecAccess,
      this.continuationHandoffAccess,
      this.capabilitiesConfirmed);
  final String id;
  final String name;
  final String model;
  final bool connected;
  final bool pending;
  final DateTime? lastSeen;
  final bool cloudDesktopAccess;
  final bool browserControlAccess;
  final bool desktopViewAccess;
  final bool desktopControlAccess;
  final bool desktopFileAccess;
  final bool desktopExecAccess;
  final bool continuationHandoffAccess;

  /// True when the phone confirmed the fine-grained per-device protocol. Older
  /// phones stay restricted on the new desktop grants and see an upgrade hint.
  final bool capabilitiesConfirmed;

  static final _id = RegExp(r'^[A-Za-z0-9_-]{1,128}$');
  static final _controls = RegExp(
      r'[\x00-\x1f\x7f-\x9f\u061c\u200b\u200e\u200f\u2028-\u202e\u2066-\u2069\ufeff]');

  static String _label(Object? value) => value is String
      ? value.replaceAll(_controls, '').trim().characters.take(60).toString()
      : '';

  static List<PairedPhone>? read(Map<String, Object?> state) {
    final rows = state['pairedPhones'];
    if (state['devicesUnreadable'] == true || rows is! List) return null;
    final seen = <String>{};
    final result = <PairedPhone>[];
    for (final row in rows) {
      if (row is! Map) return null;
      final id = row['id'];
      if (id is! String || !_id.hasMatch(id) || !seen.add(id)) return null;
      final date = row['lastSeenAt'];
      final name = _label(row['name']);
      final model = _label(row['modelName']);
      final version = row['capabilitiesVersion'];
      final confirmed = row['capabilitiesConfirmed'] == true ||
          (version is num && version >= 2);
      result.add(PairedPhone._(
          id,
          name.isNotEmpty ? name : model,
          model,
          row['connected'] == true,
          row['pending'] == true,
          date is int && date > 0 && date < 8640000000000000
              ? DateTime.fromMillisecondsSinceEpoch(date)
              : null,
          row['cloudDesktopAccess'] == true,
          row['browserControlAccess'] == true,
          row['desktopViewAccess'] == true,
          row['desktopControlAccess'] == true,
          row['desktopFileAccess'] == true,
          row['desktopExecAccess'] == true,
          row['continuationHandoffAccess'] == true,
          confirmed));
    }
    return result;
  }
}

class PairedPhonePanel extends StatelessWidget {
  const PairedPhonePanel({
    required this.phones,
    required this.busy,
    required this.onRefresh,
    required this.onChange,
    this.onSetCapability,
    this.clock,
    super.key,
  });

  /// null means unreadable, never an empty registry.
  final List<PairedPhone>? phones;
  final bool busy;
  final VoidCallback onRefresh;
  final void Function(PairedPhone row, String? newName) onChange;

  /// Changes one per-device grant without touching the pairing. Capability
  /// keys match the host bridge: viewScreen, controlInput, fileTransfer,
  /// cloudDesktop, browserControl, commandExecution.
  final void Function(PairedPhone row, String capability, bool allowed)?
      onSetCapability;
  final DateTime Function()? clock;

  @override
  Widget build(BuildContext context) {
    final rows = phones;
    final now = (clock ?? DateTime.now)();
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        MozeSectionHeader(
          mozeT(context, 'Paired phones', '已配对的手机'),
          trailing: IconButton(
            key: const ValueKey('refresh-phones'),
            tooltip: mozeT(context, 'Refresh paired phones', '刷新已配对手机'),
            icon: const AppIcon(Icons.refresh, size: 18),
            onPressed: busy ? null : onRefresh,
          ),
        ),
        if (rows == null || rows.isEmpty)
          SettingsGroup(
            child: Padding(
              padding: const EdgeInsets.all(16),
              child: MozeStatusLabel(
                rows == null
                    ? mozeT(context, 'Paired phones unavailable', '暂时无法读取已配对手机')
                    : mozeT(context, 'No paired phones', '暂无已配对手机'),
                tone: rows == null ? MozeTone.error : MozeTone.neutral,
                icon: rows == null
                    ? Icons.error_outline
                    : Icons.smartphone_outlined,
              ),
            ),
          )
        else
          SettingsGroup(
            child: Column(
              children: [
                for (final phone in rows) ...[
                  if (phone != rows.first) MozeStyle.divider(context),
                  _phone(context, phone, now),
                ],
              ],
            ),
          ),
        if (rows != null && rows.isNotEmpty)
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 8, 16, 0),
            child: Text(
              mozeT(
                  context,
                  'Online, readable workspace, file access and desktop control are confirmed separately; stale or missing receipts show as not yet verified.',
                  '设备在线、工作区可读、文件可访问、桌面可控分别确认；回执过期或缺失时显示“尚未核实”。'),
              key: const ValueKey('paired-phone-capability-note'),
              style: MozeStyle.metadata(context),
            ),
          ),
      ],
    );
  }

  Widget _phone(BuildContext context, PairedPhone phone, DateTime now) {
    final date = phone.lastSeen;
    final material = MaterialLocalizations.of(context);
    final active = date == null
        ? mozeT(context, 'Last active unknown', '最近活跃时间未知')
        : '${mozeT(context, 'Last active', '最近活跃')} · '
            '${material.formatShortDate(date)} '
            '${material.formatTimeOfDay(TimeOfDay.fromDateTime(date), alwaysUse24HourFormat: true)}';
    final label = _title(context, phone);
    final model = phone.model;
    final status = phone.pending
        ? mozeT(context, 'Verifying connection', '正在验证连接')
        : phone.connected
            ? mozeT(context, 'Connected', '已连接')
            : mozeT(context, 'Paired, offline', '已配对，未联机');
    return Padding(
      key: ValueKey('paired-phone-${phone.id}'),
      padding: const EdgeInsets.fromLTRB(16, 12, 8, 12),
      child: SettingsActionLine(
        threshold: 352,
        content: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(label, style: MozeStyle.title(context)),
            if (model.isNotEmpty && label != model)
              Text(model, style: MozeStyle.metadata(context)),
            const SizedBox(height: 4),
            MozeStatusLabel(
              status,
              tone: phone.pending
                  ? MozeTone.attention
                  : phone.connected
                      ? MozeTone.active
                      : MozeTone.neutral,
              detail: phone.pending ? null : active,
            ),
            const SizedBox(height: 4),
            MozeDeviceContactStrip(
              contact: MozeDeviceContact.forPairedPhone(
                deviceKey: phone.id,
                connected: phone.connected,
                pending: phone.pending,
                lastSeenAt: phone.lastSeen,
                capabilitiesConfirmed: phone.capabilitiesConfirmed,
                fileAccess: phone.desktopFileAccess,
                desktopControlAccess: phone.desktopControlAccess,
                desktopAvailable: phone.desktopViewAccess ||
                    phone.desktopControlAccess ||
                    phone.desktopFileAccess,
                now: now,
              ),
              clock: clock,
            ),
            if (onSetCapability != null) _capabilities(context, phone),
          ],
        ),
        action: Wrap(
          alignment: WrapAlignment.end,
          children: [
            IconButton(
              key: ValueKey('rename-phone-${phone.id}'),
              tooltip: mozeT(context, 'Rename phone', '重命名手机'),
              onPressed:
                  busy || phone.pending ? null : () => _rename(context, phone),
              icon: const AppIcon(Icons.edit_outlined, size: 18),
            ),
            IconButton(
              key: ValueKey('revoke-phone-${phone.id}'),
              tooltip: mozeT(context, 'Revoke pairing', '撤销配对'),
              onPressed: busy ? null : () => _revoke(context, phone),
              icon: const AppIcon(Icons.link_off, size: 19),
            ),
          ],
        ),
      ),
    );
  }

  Widget _capabilities(BuildContext context, PairedPhone phone) {
    final scheme = Theme.of(context).colorScheme;
    final legacy = !phone.capabilitiesConfirmed;
    final items = <(String, String, bool, bool)>[
      (
        'viewScreen',
        mozeT(context, 'View screen', '查看画面'),
        phone.desktopViewAccess,
        true,
      ),
      (
        'controlInput',
        mozeT(context, 'Control input', '控制输入'),
        phone.desktopControlAccess,
        true,
      ),
      (
        'fileTransfer',
        mozeT(context, 'File transfer', '文件传输'),
        phone.desktopFileAccess,
        true,
      ),
      (
        'cloudDesktop',
        mozeT(context, 'Assistant: Cloud desktop', '助手：云端桌面'),
        phone.cloudDesktopAccess,
        false,
      ),
      (
        'browserControl',
        mozeT(context, 'Assistant: Browser control', '助手：浏览器控制'),
        phone.browserControlAccess,
        false,
      ),
      (
        'commandExecution',
        mozeT(context, 'Assistant: Command execution', '助手：命令执行'),
        phone.desktopExecAccess,
        true,
      ),
      (
        'continuationHandoff',
        mozeT(context, 'Continuation handoff', '跨端接力'),
        phone.continuationHandoffAccess,
        true,
      ),
    ];
    return Padding(
      padding: const EdgeInsets.only(top: 8),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          if (legacy)
            Padding(
              padding: const EdgeInsets.only(bottom: 6),
              child: Text(
                mozeT(
                    context,
                    'This phone cannot confirm per-item permissions. Update Moze on your phone; desktop access stays off until then.',
                    '此手机客户端无法确认逐项权限，请在手机上更新 Moze；更新前 Mac 桌面权限保持关闭。'),
                key: ValueKey('phone-capabilities-legacy-${phone.id}'),
                style: MozeStyle.metadata(context),
              ),
            ),
          Wrap(
            spacing: 6,
            runSpacing: 6,
            children: [
              for (final (key, label, allowed, gated) in items)
                _capabilityButton(context, scheme, phone, key, label, allowed,
                    locked: gated && legacy && !allowed),
            ],
          ),
          Padding(
            padding: const EdgeInsets.only(top: 6),
            child: Text(
              mozeT(
                  context,
                  'Revoking a permission keeps this phone paired and keeps projects and conversations.',
                  '撤销权限不会解除配对，也不会删除项目或对话。'),
              style: MozeStyle.metadata(context),
            ),
          ),
        ],
      ),
    );
  }

  Widget _capabilityButton(
    BuildContext context,
    ColorScheme scheme,
    PairedPhone phone,
    String key,
    String label,
    bool allowed, {
    required bool locked,
  }) {
    final blocked = busy || onSetCapability == null || locked || phone.pending;
    return OutlinedButton.icon(
      key: ValueKey('phone-capability-${phone.id}-$key'),
      onPressed: blocked ? null : () => onSetCapability!(phone, key, !allowed),
      style: OutlinedButton.styleFrom(
        visualDensity: VisualDensity.compact,
        padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
        minimumSize: const Size(0, 32),
        tapTargetSize: MaterialTapTargetSize.shrinkWrap,
        foregroundColor: allowed ? scheme.primary : scheme.onSurfaceVariant,
      ),
      icon: AppIcon(
        allowed ? Icons.check_circle_outline : Icons.radio_button_unchecked,
        size: 16,
      ),
      label: Text(
        '$label · ${allowed ? mozeT(context, 'Allowed', '已允许') : mozeT(context, 'Off', '未允许')}',
        style: Theme.of(context).textTheme.labelMedium,
      ),
    );
  }

  String _title(BuildContext context, PairedPhone phone) =>
      phone.name.isEmpty ? mozeT(context, 'Phone', '手机') : phone.name;

  Future<void> _rename(BuildContext context, PairedPhone phone) async {
    var draft = phone.name;
    final result = await showDialog<String>(
      context: context,
      builder: (dialog) => StatefulBuilder(
        builder: (context, update) {
          bool valid(String name) =>
              name.isNotEmpty &&
              name.length <= 60 &&
              !PairedPhone._controls.hasMatch(name);
          final invalid = !valid(draft.trim());
          void save() {
            // The IME may commit the last character in this same frame.
            final current = draft.trim();
            if (valid(current)) Navigator.pop(dialog, current);
          }

          return AlertDialog(
            scrollable: true,
            title: Text(mozeT(context, 'Rename phone', '重命名手机')),
            content: TextFormField(
              autofocus: true,
              initialValue: phone.name,
              maxLength: 60,
              decoration: InputDecoration(
                labelText: mozeT(context, 'Name on this Mac', '这台 Mac 上的名称'),
                errorText: invalid
                    ? mozeT(context, 'Enter a valid phone name', '请输入有效的手机名称')
                    : null,
              ),
              onChanged: (v) => update(() => draft = v),
              onFieldSubmitted: (_) => save(),
            ),
            actions: [
              TextButton(
                  onPressed: () => Navigator.pop(dialog),
                  child: Text(mozeT(context, 'Cancel', '取消'))),
              FilledButton(
                  onPressed: invalid ? null : save,
                  child: Text(mozeT(context, 'Save', '保存'))),
            ],
          );
        },
      ),
    );
    if (context.mounted && result != null && result != phone.name) {
      onChange(phone, result);
    }
  }

  Future<void> _revoke(BuildContext context, PairedPhone phone) async {
    final name = _title(context, phone);
    final ok = await showDialog<bool>(
      context: context,
      builder: (dialog) => AlertDialog(
        scrollable: true,
        title: Text(mozeT(context, 'Revoke pairing?', '撤销配对？')),
        content: Text(mozeT(
            context,
            'Revokes this Mac pairing for $name so old requests and active connections stop immediately. This Mac’s workspaces, drafts, saved files and other paired devices stay unchanged. Pair again to reconnect.',
            '会立即从这台 Mac 撤销“$name”的配对，旧请求与已有连接都会停止，再次连接需重新配对。本机工作区、草稿、已保存文件以及其他已配对设备均不受影响。')),
        actions: [
          TextButton(
              onPressed: () => Navigator.pop(dialog),
              child: Text(mozeT(context, 'Cancel', '取消'))),
          FilledButton(
            style: FilledButton.styleFrom(
                backgroundColor: Theme.of(context).colorScheme.error,
                foregroundColor: Theme.of(context).colorScheme.onError),
            onPressed: () => Navigator.pop(dialog, true),
            child: Text(mozeT(context, 'Revoke', '撤销')),
          ),
        ],
      ),
    );
    if (context.mounted && ok == true) onChange(phone, null);
  }
}
