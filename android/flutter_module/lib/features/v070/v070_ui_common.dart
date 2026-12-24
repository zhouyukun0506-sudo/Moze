// Shared Moze 0.7.0 product surfaces and deterministic local-time helpers.
import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

import '../../core/moze_bridge.dart';
import '../../widgets/moze_product_components.dart';
import 'island_shell_700.dart';
import 'action_schedule_700.dart';
import 'assistant_store_700.dart';

String mozeV070Label(BuildContext context, String en, String zh) =>
    mozeT(context, en, zh);

void mozeV070Report(BuildContext context, String message,
    {bool error = false}) {
  final messenger = ScaffoldMessenger.maybeOf(context);
  if (messenger == null) return;
  final scheme = Theme.of(context).colorScheme;
  messenger
    ..hideCurrentSnackBar()
    ..showSnackBar(SnackBar(
      behavior: SnackBarBehavior.floating,
      backgroundColor: error ? scheme.errorContainer : scheme.inverseSurface,
      content: Text(
        message,
        style: TextStyle(
          color: error ? scheme.onErrorContainer : scheme.onInverseSurface,
        ),
      ),
      action: SnackBarAction(
        label: mozeV070Label(context, 'Dismiss', '知道了'),
        textColor: error ? scheme.onErrorContainer : scheme.inverseSurface,
        onPressed: messenger.hideCurrentSnackBar,
      ),
    ));
}

String mozeV070FailureText(
    BuildContext context, Object error, String fallback) {
  if (error is MozeStoreFailure) {
    final msg = error.message.trim();
    if (msg.isNotEmpty) return msg;
  }
  final raw =
      error.toString().replaceFirst(RegExp(r'^[A-Za-z]+Exception:?\s*'), '');
  return raw.trim().isEmpty ? fallback : raw;
}

String mozeV070DateTimeText(int epochMs, int tzOffsetMinutes,
    {bool date = true}) {
  return mozeFormatLocalTime(epochMs, tzOffsetMinutes, date: date);
}

String mozeV070Bytes(int bytes) {
  if (bytes < 1024) return '$bytes B';
  if (bytes < 1024 * 1024) {
    return '${(bytes / 1024).toStringAsFixed(bytes < 10240 ? 1 : 0)} KB';
  }
  return '${(bytes / (1024 * 1024)).toStringAsFixed(1)} MB';
}

DateTime mozeV070LocalWallClock(int epochMs, int tzOffsetMinutes) =>
    DateTime.fromMillisecondsSinceEpoch(
      epochMs + tzOffsetMinutes * 60000,
      isUtc: true,
    );

int mozeV070EpochFromWallClock(DateTime local, int tzOffsetMinutes) =>
    DateTime.utc(
      local.year,
      local.month,
      local.day,
      local.hour,
      local.minute,
    ).millisecondsSinceEpoch -
    tzOffsetMinutes * 60000;

/// Uses the same timezone offset as the draft so a material parsed in one
/// timezone keeps its intended local wall-clock time when edited.
Future<int?> mozeV070PickDateTime(
  BuildContext context, {
  required int initialMs,
  required int tzOffsetMinutes,
  bool includeTime = true,
}) async {
  final local = mozeV070LocalWallClock(initialMs, tzOffsetMinutes);
  final date = await showDatePicker(
    context: context,
    initialDate: DateTime(local.year, local.month, local.day),
    firstDate: DateTime(local.year - 2, 1, 1),
    lastDate: DateTime(local.year + 10, 12, 31),
  );
  if (date == null || !context.mounted) return null;
  if (!includeTime) {
    return mozeV070EpochFromWallClock(
      DateTime(date.year, date.month, date.day, local.hour, local.minute),
      tzOffsetMinutes,
    );
  }
  final time = await showTimePicker(
    context: context,
    initialTime: TimeOfDay(hour: local.hour, minute: local.minute),
  );
  if (time == null) return null;
  return mozeV070EpochFromWallClock(
    DateTime(date.year, date.month, date.day, time.hour, time.minute),
    tzOffsetMinutes,
  );
}

class MozeV070PageScaffold extends StatelessWidget {
  const MozeV070PageScaffold({
    super.key,
    required this.title,
    required this.child,
    this.actions = const [],
    this.floatingActionButton,
  });

  final String title;
  final Widget child;
  final List<Widget> actions;
  final Widget? floatingActionButton;

  @override
  Widget build(BuildContext context) {
    final inset = ((MediaQuery.sizeOf(context).width - 780) / 2)
        .clamp(0.0, double.infinity);
    final canPop = Navigator.of(context).canPop();
    return Scaffold(
      appBar: AppBar(
        title: Text(title),
        titleSpacing: canPop ? 0 : 16 + inset,
        leadingWidth: canPop ? 56 + inset : null,
        leading: canPop
            ? Padding(
                padding: EdgeInsetsDirectional.only(start: inset),
                child: const BackButton())
            : null,
        actions: [...actions, SizedBox(width: inset + 6)],
      ),
      floatingActionButton: floatingActionButton,
      body: SafeArea(
        top: false,
        child: Align(
          alignment: Alignment.topCenter,
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 780),
            child: child,
          ),
        ),
      ),
    );
  }
}

class MozeV070StoreFailureNotice extends StatelessWidget {
  const MozeV070StoreFailureNotice({
    super.key,
    required this.store,
    required this.workspace,
    required this.onRetry,
  });

  final MozeAssistant700Store store;
  final String workspace;
  final VoidCallback onRetry;

  @override
  Widget build(BuildContext context) {
    final load = store.loadErrorOf(workspace);
    final save = store.saveErrorOf(workspace);
    if (load == null && save == null) return const SizedBox.shrink();
    final scheme = Theme.of(context).colorScheme;
    final message = save ?? load ?? '';
    return Container(
      key: const ValueKey('v070-store-failure'),
      margin: const EdgeInsets.fromLTRB(16, 8, 16, 4),
      padding: const EdgeInsets.fromLTRB(12, 8, 8, 8),
      decoration: BoxDecoration(
        color: scheme.errorContainer.withValues(alpha: 0.72),
        borderRadius: BorderRadius.circular(12),
        border: Border.all(color: scheme.error.withValues(alpha: 0.32)),
      ),
      child: Row(children: [
        Icon(Icons.error_outline_rounded,
            size: 18, color: scheme.onErrorContainer),
        const SizedBox(width: 8),
        Expanded(
          child: Text(
            message,
            style: Theme.of(context)
                .textTheme
                .bodySmall
                ?.copyWith(color: scheme.onErrorContainer),
          ),
        ),
        TextButton(
          onPressed: onRetry,
          child: Text(mozeV070Label(context, 'Retry', '重试')),
        ),
      ]),
    );
  }
}

class MozeV070Section extends StatelessWidget {
  const MozeV070Section({
    super.key,
    required this.title,
    required this.children,
    this.subtitle,
    this.trailing,
  });

  final String title;
  final String? subtitle;
  final Widget? trailing;
  final List<Widget> children;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 20, 16, 4),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(children: [
            Expanded(
              child: Text(
                title,
                style: theme.textTheme.titleMedium?.copyWith(
                    fontSize: 17, height: 1.32, fontWeight: FontWeight.w600),
              ),
            ),
            if (trailing != null) trailing!,
          ]),
          if (subtitle != null && subtitle!.trim().isNotEmpty) ...[
            const SizedBox(height: 5),
            Text(
              subtitle!,
              style: theme.textTheme.bodySmall?.copyWith(
                  fontSize: 13, height: 1.5, color: scheme.onSurfaceVariant),
            ),
          ],
          const SizedBox(height: 11),
          ...children,
        ],
      ),
    );
  }
}

class MozeV070StatusPill extends StatelessWidget {
  const MozeV070StatusPill({
    super.key,
    required this.label,
    this.tone = MozeTone.neutral,
    this.icon,
  });

  final String label;
  final MozeTone tone;
  final IconData? icon;

  @override
  Widget build(BuildContext context) {
    final color = MozeStyle.color(context, tone);
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
      decoration: BoxDecoration(
        color: color.withValues(alpha: 0.085),
        borderRadius: BorderRadius.circular(7),
      ),
      child: Row(mainAxisSize: MainAxisSize.min, children: [
        if (icon != null) ...[
          Icon(icon, size: 13, color: color),
          const SizedBox(width: 4),
        ],
        Flexible(
            child: Text(label,
                style: Theme.of(context)
                    .textTheme
                    .labelSmall
                    ?.copyWith(color: color, fontWeight: FontWeight.w600))),
      ]),
    );
  }
}

class MozeV070Empty extends StatelessWidget {
  const MozeV070Empty({
    super.key,
    required this.title,
    required this.message,
    this.icon = Icons.inbox_outlined,
    this.action,
    this.compact = false,
  });

  final String title;
  final String message;
  final IconData icon;
  final Widget? action;
  final bool compact;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final text = Theme.of(context).textTheme;
    return Padding(
      padding: EdgeInsets.fromLTRB(
        24,
        compact ? 18 : 40,
        24,
        compact ? 18 : 28,
      ),
      child: Center(
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 360),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Container(
                height: compact ? 44 : 52,
                width: compact ? 44 : 52,
                decoration: BoxDecoration(
                  color: scheme.primary.withValues(alpha: .09),
                  shape: BoxShape.circle,
                ),
                child: Icon(
                  icon,
                  size: compact ? 22 : 25,
                  color: scheme.primary,
                ),
              ),
              SizedBox(height: compact ? 12 : 16),
              Text(
                title,
                textAlign: TextAlign.center,
                style: text.titleMedium?.copyWith(
                  fontWeight: FontWeight.w600,
                  fontSize: compact ? 16 : 17.5,
                ),
              ),
              const SizedBox(height: 6),
              Text(
                message,
                textAlign: TextAlign.center,
                style: text.bodyMedium?.copyWith(
                  height: 1.5,
                  color: scheme.onSurfaceVariant,
                ),
              ),
              if (action != null) ...[
                SizedBox(height: compact ? 14 : 18),
                action!,
              ],
            ],
          ),
        ),
      ),
    );
  }
}

/// One set of related actions. Scale the number of columns, never the text.
class MozeV070ActionStrip extends StatelessWidget {
  const MozeV070ActionStrip({super.key, required this.actions});
  final List<({String id, IconData icon, String label, VoidCallback run})>
      actions;
  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final cs = theme.colorScheme;
    return MozeV070IslandSurface(
      padding: const EdgeInsets.symmetric(vertical: 5, horizontal: 4),
      child: LayoutBuilder(builder: (context, box) {
        final unit = MediaQuery.textScalerOf(context).scale(13);
        final columns =
            (box.maxWidth / (unit * 6.2)).floor().clamp(1, actions.length);
        final perRow = actions.length == 4 && columns == 3 ? 2 : columns;
        return Wrap(children: [
          for (final a in actions)
            SizedBox(
              width: box.maxWidth / perRow,
              child: InkWell(
                  key: ValueKey(a.id),
                  onTap: a.run,
                  borderRadius: BorderRadius.circular(13),
                  child: Padding(
                      padding: const EdgeInsets.symmetric(
                          horizontal: 3, vertical: 12),
                      child: Column(mainAxisSize: MainAxisSize.min, children: [
                        Icon(a.icon, size: 23, color: cs.primary),
                        const SizedBox(height: 7),
                        Text(a.label,
                            textAlign: TextAlign.center,
                            style: theme.textTheme.labelLarge?.copyWith(
                                fontWeight: FontWeight.w500,
                                fontSize: 13,
                                color: cs.onSurface,
                                height: 1.36)),
                      ]))),
            ),
        ]);
      }),
    );
  }
}

class MozeV070EditableField extends StatelessWidget {
  const MozeV070EditableField({
    super.key,
    required this.controller,
    required this.label,
    this.hint,
    this.maxLines = 1,
    this.keyboardType,
    this.onChanged,
  });

  final TextEditingController controller;
  final String label;
  final String? hint;
  final int maxLines;
  final TextInputType? keyboardType;
  final ValueChanged<String>? onChanged;

  @override
  Widget build(BuildContext context) {
    return TextField(
      controller: controller,
      maxLines: maxLines,
      minLines: 1,
      keyboardType: keyboardType,
      onChanged: onChanged,
      decoration: InputDecoration(
        labelText: label,
        hintText: hint,
        isDense: true,
        filled: true,
        fillColor: Theme.of(context).colorScheme.surfaceContainerLowest,
        border: OutlineInputBorder(borderRadius: BorderRadius.circular(14)),
        enabledBorder: OutlineInputBorder(
            borderRadius: BorderRadius.circular(14),
            borderSide: BorderSide(
                color: Theme.of(context).colorScheme.outlineVariant)),
        contentPadding:
            const EdgeInsets.symmetric(horizontal: 14, vertical: 14),
      ),
    );
  }
}

Future<void> mozeV070CopyText(
  BuildContext context,
  String text, {
  String? notice,
}) async {
  await Clipboard.setData(ClipboardData(text: text));
  if (context.mounted) {
    mozeV070Report(
      context,
      notice ?? mozeV070Label(context, 'Copied', '已复制'),
    );
  }
}

/// The switcher header is part of the menu, not another floating layer.
class MozeWorkspacePreview extends StatelessWidget {
  const MozeWorkspacePreview(
      {super.key,
      required this.local,
      required this.unavailable,
      required this.impact,
      required this.unfinished,
      required this.pendingShares,
      required this.onClose});
  final bool local, unavailable;
  final String impact;
  final int unfinished, pendingShares;
  final VoidCallback onClose;
  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    String t(String en, String zh) => mozeV070Label(context, en, zh);
    final parts = [
      local ? t('This device', '本机') : 'Mac',
      unavailable ? t('Unavailable', '暂不可用') : t('Online', '在线'),
      if (unfinished > 0) t('$unfinished pending', '$unfinished 项待处理'),
      if (pendingShares > 0)
        t('$pendingShares shares to review', '$pendingShares 条分享待确认'),
    ];
    return Padding(
      padding: const EdgeInsetsDirectional.fromSTEB(16, 2, 8, 6),
      child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        Row(children: [
          Expanded(
              child: Semantics(
                  header: true,
                  child: Text(t('Switch workspace', '切换工作区'),
                      style: theme.textTheme.titleMedium?.copyWith(
                          fontSize: 17, fontWeight: FontWeight.w600)))),
          IconButton(
              tooltip: MaterialLocalizations.of(context).closeButtonTooltip,
              onPressed: onClose,
              icon: const Icon(Icons.close_rounded, size: 20)),
        ]),
        Row(children: [
          Icon(unavailable ? Icons.cloud_off_outlined : Icons.circle,
              size: unavailable ? 15 : 8,
              color: unavailable ? scheme.error : scheme.primary),
          const SizedBox(width: 7),
          Expanded(
              child: Text(parts.join(' · '),
                  style: theme.textTheme.bodyMedium
                      ?.copyWith(color: scheme.onSurfaceVariant, height: 1.4))),
        ]),
        if (impact.isNotEmpty)
          Padding(
              padding: const EdgeInsets.only(top: 8, right: 8),
              child: Text(t('Switching affects $impact', '切换会影响 $impact'),
                  style: theme.textTheme.bodyMedium?.copyWith(
                      color: scheme.onSurface, fontWeight: FontWeight.w500))),
        const SizedBox(height: 12),
        Divider(
            height: 1,
            endIndent: 8,
            color: scheme.onSurface.withValues(alpha: .10)),
      ]),
    );
  }
}
