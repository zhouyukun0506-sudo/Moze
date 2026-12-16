import 'package:material_ui/material_ui.dart';

import '../app_icon.dart';
import '../core/moze_bridge.dart';

/// Displays when the phone is operating in Connected Mac Brain mode, letting the
/// person see live TLS status or immediately hop back to the local engine.
class ActiveBrainBanner extends StatelessWidget {
  const ActiveBrainBanner({
    required this.computer,
    required this.hasError,
    required this.onRetry,
    required this.onSwitchLocal,
    super.key,
  });

  final Map<String, Object?> computer;
  final bool hasError;
  final VoidCallback onRetry;
  final VoidCallback onSwitchLocal;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final label = '${computer['label'] ?? computer['serverName'] ?? 'Mac'}';
    final tls = computer['tls'] == true;
    final bg = hasError
        ? scheme.errorContainer.withValues(alpha: 0.72)
        : scheme.primaryContainer.withValues(alpha: 0.52);
    final fg = hasError ? scheme.onErrorContainer : scheme.onPrimaryContainer;

    return Container(
      key: const ValueKey('active-brain-banner'),
      margin: const EdgeInsets.only(bottom: 10),
      padding: const EdgeInsets.fromLTRB(12, 8, 8, 8),
      decoration: BoxDecoration(
        color: bg,
        borderRadius: BorderRadius.circular(16),
        border: Border.all(
          color: (hasError ? scheme.error : scheme.primary)
              .withValues(alpha: 0.25),
        ),
      ),
      child: Row(
        children: [
          AppIcon(
            hasError ? Icons.wifi_off : Icons.laptop_mac,
            size: 18,
            color: fg,
          ),
          const SizedBox(width: 10),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              mainAxisSize: MainAxisSize.min,
              children: [
                Text(
                  hasError
                      ? mozeT(context, '$label offline', '$label 暂时离线')
                      : mozeT(context, 'Mac brain · $label', 'Mac 主脑 · $label'),
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: Theme.of(context).textTheme.labelLarge?.copyWith(
                        color: fg,
                        fontWeight: FontWeight.w600,
                      ),
                ),
                Text(
                  hasError
                      ? mozeT(
                          context,
                          'Check Wi-Fi / Tailscale or switch to This device',
                          '检查 Wi-Fi / 远程地址，或切回本机工作区',
                        )
                      : (tls
                          ? mozeT(
                              context,
                              'Unified bots, IUI, boards & tasks via TLS',
                              '共享 Mac 机器人、IUI 卡片、画板与任务 · TLS',
                            )
                          : mozeT(
                              context,
                              'Connected on trusted LAN',
                              '已连接到局域网 Mac 主脑',
                            )),
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: Theme.of(context).textTheme.labelSmall?.copyWith(
                        color: fg.withValues(alpha: 0.85),
                      ),
                ),
              ],
            ),
          ),
          if (hasError)
            TextButton(
              onPressed: onRetry,
              child: Text(mozeT(context, 'Retry', '重试')),
            ),
          TextButton(
            key: const ValueKey('active-brain-switch-local'),
            onPressed: onSwitchLocal,
            child: Text(mozeT(context, 'Local', '回本机')),
          ),
        ],
      ),
    );
  }
}

/// Modal dialog allowing the user to configure an HTTPS remote endpoint
/// (e.g. Tailscale MagicDNS `.ts.net` or Cloudflare Tunnel) on a paired Mac so
/// it stays reachable away from home Wi-Fi.
Future<String?> showRemoteEndpointDialog(
  BuildContext context, {
  required Map<String, Object?> computer,
}) async {
  final controller = TextEditingController(
    text: '${computer['address'] ?? ''}',
  );
  final saved = await showDialog<String>(
    context: context,
    builder: (dialogContext) => AlertDialog(
      title: Text(mozeT(dialogContext, 'Remote Mac endpoint', '配置远程访问地址')),
      content: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            mozeT(
              dialogContext,
              'Add an HTTPS Tailscale MagicDNS (https://mac.tailnet.ts.net) or Cloudflare Tunnel address to stay connected outside local Wi-Fi.',
              '可填写 Tailscale MagicDNS（如 https://mac.tailnet.ts.net）或 Cloudflare Tunnel HTTPS 地址，出门 5G 下也能连回 Mac 主脑。',
            ),
            style: Theme.of(dialogContext).textTheme.bodySmall,
          ),
          const SizedBox(height: 12),
          TextField(
            controller: controller,
            keyboardType: TextInputType.url,
            autofocus: true,
            decoration: InputDecoration(
              labelText: mozeT(dialogContext, 'HTTPS endpoint URL', 'HTTPS 地址'),
              hintText: 'https://mac.tailnet.ts.net:19010',
              border: const OutlineInputBorder(),
            ),
          ),
        ],
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.pop(dialogContext),
          child: Text(mozeT(dialogContext, 'Cancel', '取消')),
        ),
        FilledButton(
          onPressed: () =>
              Navigator.pop(dialogContext, controller.text.trim()),
          child: Text(mozeT(dialogContext, 'Save', '保存')),
        ),
      ],
    ),
  );
  controller.dispose();
  return (saved == null || saved.isEmpty) ? null : saved;
}
