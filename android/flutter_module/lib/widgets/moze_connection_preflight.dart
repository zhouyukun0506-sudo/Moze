import 'dart:async';

import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

import '../app_icon.dart';
import '../connection_preflight.dart';
import '../core/moze_bridge.dart';
import 'moze_product_components.dart';
import '../moze_selectable_text.dart';

String _t(BuildContext context, String en, String zh) =>
    Localizations.localeOf(context).languageCode.toLowerCase().startsWith('zh')
        ? zh
        : en;

String _phaseLabel(BuildContext context, MozePreflightPhase p) => switch (p) {
      MozePreflightPhase.host => _t(context, 'Host reachable', '主机可达'),
      MozePreflightPhase.identity => _t(context, 'TLS identity', 'TLS 身份'),
      MozePreflightPhase.pairing => _t(context, 'Paired credential', '配对凭据'),
      MozePreflightPhase.capabilities => _t(context, 'Capabilities', '能力'),
    };

String _stateLabel(BuildContext context, MozePreflightState s) => switch (s) {
      MozePreflightState.confirmed => _t(context, 'Confirmed', '已确认'),
      MozePreflightState.notAllowed => _t(context, 'Not allowed', '未授权'),
      MozePreflightState.unverified => _t(context, 'Not yet verified', '尚未核实'),
      MozePreflightState.unavailable => _t(context, 'Temporarily unavailable', '暂不可用'),
    };

String _codeLabel(BuildContext context, MozePreflightCode c) => switch (c) {
      MozePreflightCode.reachable => _t(context, 'reachable', '可达'),
      MozePreflightCode.offline => _t(context, 'offline', '离线'),
      MozePreflightCode.networkUnavailable => _t(context, 'network unavailable', '网络不可用'),
      MozePreflightCode.timeout => _t(context, 'timed out', '超时'),
      MozePreflightCode.certificateChanged => _t(context, 'certificate changed', '证书已变化'),
      MozePreflightCode.certificatePinned => _t(context, 'pinned certificate verified', '证书指纹已核对'),
      MozePreflightCode.unencrypted => _t(context, 'not encrypted', '未加密连接'),
      MozePreflightCode.pairingValid => _t(context, 'credential accepted', '凭据有效'),
      MozePreflightCode.pairingRevoked => _t(context, 'revoked or expired', '已撤销或过期'),
      MozePreflightCode.pairingExpired => _t(context, 'expired', '已过期'),
      MozePreflightCode.clientTooOld => _t(context, 'client update required', '需要更新客户端'),
      MozePreflightCode.unsupported => _t(context, 'unsupported read-only check', '只读检查不受支持'),
      MozePreflightCode.pairingUnavailable => _t(context, 'pairing unavailable', '配对状态暂不可用'),
      MozePreflightCode.capabilitiesChecked => _t(context, 'checked', '已检查'),
      MozePreflightCode.capabilitiesPartial => _t(context, 'some capabilities unverified', '部分能力尚未核实'),
      MozePreflightCode.notChecked => _t(context, 'not yet checked', '尚未检查'),
      MozePreflightCode.unknown => _t(context, 'reason not classified', '原因尚未归类'),
    };

String _capKindLabel(BuildContext context, MozeCapabilityKind k) => switch (k) {
      MozeCapabilityKind.workspace => _t(context, 'Workspace', '工作区'),
      MozeCapabilityKind.files => _t(context, 'Files', '文件'),
      MozeCapabilityKind.desktop => _t(context, 'Desktop', '桌面'),
    };

String _reasonLabel(BuildContext context, MozeCapabilityReason r) => switch (r) {
      MozeCapabilityReason.screenRecordingMissing =>
        _t(context, 'macOS Screen Recording is missing', '缺少 macOS 屏幕录制权限'),
      MozeCapabilityReason.accessibilityMissing =>
        _t(context, 'macOS Accessibility is missing', '缺少 macOS 辅助功能权限'),
      MozeCapabilityReason.desktopServiceUnavailable =>
        _t(context, 'Mac desktop service is unavailable', 'Mac 桌面服务暂不可用'),
      MozeCapabilityReason.clientTooOld =>
        _t(context, 'Update the phone app', '需要更新手机端'),
      MozeCapabilityReason.permissionDenied =>
        _t(context, 'Refused on the Mac', 'Mac 拒绝了授权'),
      MozeCapabilityReason.notChecked =>
        _t(context, 'Not checked read-only', '尚未进行只读核对'),
      MozeCapabilityReason.none => '',
    };

class MozeConnectionPreflightView extends StatelessWidget {
  const MozeConnectionPreflightView({super.key, required this.preflight, this.onRetry});
  final MozeConnectionPreflight preflight;
  final VoidCallback? onRetry;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final zh = Localizations.localeOf(context).languageCode
        .toLowerCase()
        .startsWith('zh');
    final steps = MozePreflightPhase.values;
    final caps = MozeCapabilityKind.values;
    return Column(
      key: const ValueKey('connection-preflight-view'),
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Row(children: [
          Expanded(
            child: Text(
              _t(context, 'Connection check · read only', '连接自检 · 只读'),
              style: Theme.of(context).textTheme.titleMedium,
            ),
          ),
          if (onRetry != null)
            IconButton(
              key: const ValueKey('connection-preflight-refresh'),
              tooltip: _t(context, 'Check again', '重新检查'),
              onPressed: onRetry,
              icon: const AppIcon(Icons.refresh, size: 19),
            ),
        ]),
        Text(
          _t(
            context,
            'Checks reachability, TLS identity, pairing and capabilities separately. It sends no message or file and makes no input event.',
            '分别核对可达性、TLS 身份、配对与能力；不发送消息或文件，也不制造输入事件。',
          ),
          style: MozeStyle.metadata(context),
        ),
        const SizedBox(height: 8),
        for (final phase in steps)
          Padding(
            padding: const EdgeInsets.only(bottom: 6),
            child: MozeStatusLabel(
              key: ValueKey('preflight-step-${phase.name}'),
              '${_phaseLabel(context, phase)} · ${_stateLabel(context, preflight.step(phase).state)}'
              '${preflight.step(phase).durationMs == null ? '' : ' · ${preflight.step(phase).durationMs} ms'}',
              icon: preflight.step(phase).confirmed
                  ? Icons.check_circle_outline
                  : preflight.step(phase).state == MozePreflightState.unavailable ||
                          preflight.step(phase).state == MozePreflightState.notAllowed
                      ? Icons.error_outline
                      : Icons.help_outline,
              tone: preflight.step(phase).confirmed
                  ? MozeTone.active
                  : preflight.step(phase).state == MozePreflightState.unavailable ||
                          preflight.step(phase).state == MozePreflightState.notAllowed
                      ? MozeTone.attention
                      : MozeTone.neutral,
              detail: preflight.step(phase).code == MozePreflightCode.notChecked
                  ? null
                  : _codeLabel(context, preflight.step(phase).code),
            ),
          ),
        const Divider(height: 20),
        for (final kind in caps)
          Padding(
            padding: const EdgeInsets.only(bottom: 7),
            child: Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                SizedBox(
                  width: 56,
                  child: Text(_capKindLabel(context, kind),
                      style: Theme.of(context).textTheme.labelLarge),
                ),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        preflight.capability(kind).status.label(zh),
                        key: ValueKey('preflight-cap-${kind.name}'),
                        style: Theme.of(context).textTheme.bodyMedium?.copyWith(
                              color: preflight.capability(kind).usable
                                  ? scheme.primary
                                  : scheme.onSurfaceVariant,
                            ),
                      ),
                      if (preflight.capability(kind).reason !=
                          MozeCapabilityReason.none)
                        Text(
                          _reasonLabel(
                              context, preflight.capability(kind).reason),
                          key: ValueKey('preflight-reason-${kind.name}'),
                          style: Theme.of(context)
                              .textTheme
                              .bodySmall
                              ?.copyWith(color: scheme.onSurfaceVariant),
                        ),
                    ],
                  ),
                ),
              ],
            ),
          ),
        const SizedBox(height: 4),
        Text(
          _t(
            context,
            'The preview below contains only fixed status labels and timings. Nothing is copied until you choose Copy.',
            '下方预览只包含固定状态与耗时；只有主动点按“复制”才会写入剪贴板。',
          ),
          style: MozeStyle.metadata(context),
        ),
        const SizedBox(height: 4),
        Container(
          key: const ValueKey('connection-diagnostics-preview'),
          padding: const EdgeInsets.all(10),
          decoration: BoxDecoration(
            color: scheme.surfaceContainerHighest,
            borderRadius: BorderRadius.circular(10),
          ),
          child: MozeSelectableText(
            preflight.diagnosticText(zh: zh),
            style: Theme.of(context).textTheme.bodySmall,
          ),
        ),
      ],
    );
  }
}

Future<void> showMozeConnectionPreflight(
  BuildContext context, {
  required MozeConnectionPreflight preflight,
  VoidCallback? onRetry,
}) {
  return showModalBottomSheet<void>(
    context: context,
    isScrollControlled: true,
    useSafeArea: true,
    showDragHandle: true,
    builder: (sheetContext) {
      final zh = Localizations.localeOf(sheetContext).languageCode
          .toLowerCase()
          .startsWith('zh');
      return SafeArea(
        key: const ValueKey('connection-preflight-sheet'),
        child: ConstrainedBox(
          constraints: BoxConstraints(
            maxHeight: MediaQuery.sizeOf(sheetContext).height * 0.86,
          ),
          child: Column(children: [
            Expanded(
              child: SingleChildScrollView(
                padding: const EdgeInsets.fromLTRB(18, 0, 18, 8),
                child: MozeConnectionPreflightView(
                    preflight: preflight, onRetry: onRetry),
              ),
            ),
            Padding(
              padding: const EdgeInsets.fromLTRB(18, 4, 18, 12),
              child: Row(children: [
                Expanded(
                  child: OutlinedButton.icon(
                    key: const ValueKey('connection-diagnostics-copy'),
                    onPressed: () async {
                      await Clipboard.setData(ClipboardData(
                          text: preflight.diagnosticText(zh: zh)));
                      if (sheetContext.mounted) {
                        ScaffoldMessenger.maybeOf(sheetContext)?.showSnackBar(
                          SnackBar(
                              content: Text(_t(sheetContext, 'Diagnostics copied',
                                  '已复制诊断摘要'))),
                        );
                      }
                    },
                    icon: const AppIcon(Icons.copy_outlined, size: 18),
                    label: Text(_t(sheetContext, 'Copy diagnostics', '复制诊断摘要')),
                  ),
                ),
                const SizedBox(width: 8),
                FilledButton(
                  onPressed: () => Navigator.pop(sheetContext),
                  child: Text(_t(sheetContext, 'Close', '关闭')),
                ),
              ]),
            ),
          ]),
        ),
      );
    },
  );
}

/// Runs a read-only connection preflight for [deviceId], shows diagnostics, and
/// when the pairing/host confirms healthy (and [isStillCurrent] still holds),
/// invokes the read-only [onRecovered] callback without triggering any write.
Future<MozeConnectionPreflight?> runMozeConnectionCheck(
  BuildContext context, {
  required String deviceId,
  Future<void> Function()? onRecovered,
  bool Function()? isStillCurrent,
}) async {
  if (deviceId.isEmpty) return null;
  Future<MozeConnectionPreflight> probe() async {
    try {
      final raw = await mozeFrontendChannel.invokeMapMethod<String, Object?>(
          'checkComputerConnection', {'id': deviceId});
      return MozeConnectionPreflight.fromBridge(raw);
    } on PlatformException {
      return MozeConnectionPreflight.fromBridge(null);
    }
  }

  var current = await probe();
  if (!context.mounted) return current;
  var busy = false;
  await showModalBottomSheet<void>(
    context: context,
    isScrollControlled: true,
    useSafeArea: true,
    showDragHandle: true,
    builder: (sheetContext) => StatefulBuilder(
      builder: (sheetContext, setSheetState) {
        final zh = Localizations.localeOf(sheetContext).languageCode
            .toLowerCase()
            .startsWith('zh');
        Future<void> retry() async {
          if (busy) return;
          setSheetState(() => busy = true);
          final next = await probe();
          if (!sheetContext.mounted) return;
          setSheetState(() {
            current = next;
            busy = false;
          });
        }

        return SafeArea(
          key: const ValueKey('connection-preflight-sheet'),
          child: ConstrainedBox(
            constraints: BoxConstraints(
              maxHeight: MediaQuery.sizeOf(sheetContext).height * 0.86,
            ),
            child: Column(children: [
              if (busy) const LinearProgressIndicator(minHeight: 2),
              Expanded(
                child: SingleChildScrollView(
                  padding: const EdgeInsets.fromLTRB(18, 0, 18, 8),
                  child: MozeConnectionPreflightView(
                    preflight: current,
                    onRetry: busy ? null : () => unawaited(retry()),
                  ),
                ),
              ),
              Padding(
                padding: const EdgeInsets.fromLTRB(18, 4, 18, 12),
                child: Row(children: [
                  Expanded(
                    child: OutlinedButton.icon(
                      key: const ValueKey('connection-diagnostics-copy'),
                      onPressed: () async {
                        await Clipboard.setData(ClipboardData(
                            text: current.diagnosticText(zh: zh)));
                        if (sheetContext.mounted) {
                          ScaffoldMessenger.maybeOf(sheetContext)?.showSnackBar(
                            SnackBar(
                                content: Text(_t(sheetContext,
                                    'Diagnostics copied', '已复制诊断摘要'))),
                          );
                        }
                      },
                      icon: const AppIcon(Icons.copy_outlined, size: 18),
                      label: Text(_t(sheetContext, 'Copy diagnostics', '复制诊断摘要')),
                    ),
                  ),
                  const SizedBox(width: 8),
                  FilledButton(
                    onPressed: () => Navigator.pop(sheetContext),
                    child: Text(_t(sheetContext, 'Close', '关闭')),
                  ),
                ]),
              ),
            ]),
          ),
        );
      },
    ),
  );
  if (onRecovered != null &&
      current.paired &&
      (isStillCurrent?.call() ?? true)) {
    await onRecovered();
  }
  return current;
}
