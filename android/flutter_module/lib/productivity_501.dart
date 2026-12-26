import 'dart:async';

import 'package:fl_clash/ui/shape.dart';
import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

import 'app_icon.dart';
import 'app/moze_error_boundary.dart';
import 'core/workspace_viewport.dart';
import 'features/v060/v060.dart';
import 'widgets/moze_product_components.dart';
import 'widgets/moze_product_motion.dart';
import 'widgets/moze_settings_layout.dart';
import 'workspace_scope.dart';
import 'moze_selectable_text.dart';
import 'features/v070/privacy_exclusions_080.dart';
import 'features/v070/project_context_080.dart';
export 'features/v070/project_context_080.dart' show mozeParseSearchQuery, MozeParsedSearchQuery;

part 'productivity_calendar.dart';
part 'productivity_search.dart';

typedef MozeDataRow = Map<String, Object?>;
const _documents = MethodChannel('com.openmausbot.android/workspace-settings');
const _frontend501 = MethodChannel('com.openmausbot.android/frontend');
String _word(BuildContext context, String en, String zh) =>
    Localizations.localeOf(context).languageCode == 'zh' ? zh : en;

List<MozeDataRow> _records501(Object? source) => source is List
    ? source.whereType<Map>().map((v) => MozeDataRow.from(v)).toList()
    : const [];

/// The inventory is created only after authenticated decryption, validation of
/// the staged manifest and checking the database. Raw paths/warnings/ids and
/// the one-shot restore nonce are deliberately absent from the UI projection.
const mozeBackupCounters = [
  'bots',
  'groups',
  'threads',
  'messages',
  'files',
  'directories',
  'bytes'
];

bool mozeVerifiedInventory(MozeDataRow? preview) {
  if (preview == null) return false;
  final nonce = preview['previewNonce'];
  if (nonce is! String ||
      !RegExp(r'^[a-fA-F0-9]{8}-(?:[a-fA-F0-9]{4}-){3}[a-fA-F0-9]{12}$')
          .hasMatch(nonce)) {
    return false;
  }
  return mozeBackupCounters.every((field) {
    final value = preview[field];
    return value is int && value >= 0;
  });
}

/// Export one result, not the entire phone task object (it contains system
/// state, tool activity, hidden references and workspace metadata).
Future<String> mozeTaskResult(
  MozeDataRow detail, {
  required bool chinese,
  required Future<MozeDataRow> Function(MozeDataRow) fetchFull,
}) async {
  final bot = detail['botId'];
  final thread = detail['threadId'];
  if (bot is! String || bot.isEmpty || thread is! String || thread.isEmpty) {
    throw const FormatException('missing_task');
  }
  final events = _records501(detail['events']);
  final answer = events.reversed
      .where((e) =>
          (e['role'] == 'bot' || e['role'] == 'assistant') &&
          e['kind'] == 'text' &&
          e['tool'] == null &&
          e['card'] == null &&
          e['text'] is String &&
          (e['text'] as String).trim().isNotEmpty)
      .firstOrNull;
  if (answer == null) throw const FormatException('missing_result');
  var text = answer['text'] as String;
  if (answer['clipped'] == true ||
      (answer['clipped'] == null && text.length >= 600)) {
    final ref = answer['noteRef'];
    final id = answer['id'];
    if (ref is! String || ref.isEmpty || id is! String || id.isEmpty) {
      throw const FormatException('result_truncated');
    }
    final full = await fetchFull(
        {'botId': bot, 'threadId': thread, 'message': id, 'ref': ref});
    if (full['ref'] != ref ||
        full['message'] != id ||
        full['botId'] != bot ||
        full['threadId'] != thread ||
        full['text'] is! String ||
        !(full['text'] as String).startsWith(text)) {
      throw const FormatException('result_changed');
    }
    text = full['text'] as String;
  }
  final title = (detail['title'] is String ? detail['title'] as String : '')
      .replaceAll(RegExp(r'[\r\n\t]+'), ' ')
      .trim();
  final label = chinese ? '最新任务结果' : 'Latest task result';
  return '# ${title.isEmpty ? label : title}\n\n## $label\n\n$text\n';
}

/// Shows the current user decision, rather than inventing byte progress.
/// Fits AlertDialog's intrinsic width measurement as well as a narrow sheet.
class MozeTransferSteps extends StatelessWidget {
  const MozeTransferSteps(
      {required this.step, required this.label, this.steps = 3, super.key})
      : assert(step > 0 && step <= steps);
  final int step, steps;
  final String label;

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    final description = _word(
        context, 'Step $step of $steps: $label', '第 $step 步，共 $steps 步：$label');
    return Semantics(
        label: description,
        excludeSemantics: true,
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          mainAxisSize: MainAxisSize.min,
          children: [
            Text('$step / $steps  ·  $label',
                style: MozeStyle.time(context)
                    .copyWith(fontWeight: FontWeight.w600)),
            const SizedBox(height: 6),
            Row(spacing: 4, children: [
              for (var index = 1; index <= steps; index++)
                Expanded(
                    child: SizedBox(
                        height: 4,
                        child: DecoratedBox(
                            decoration: ShapeDecoration(
                                shape: AppShape.full,
                                color: index <= step
                                    ? colors.primary
                                    : colors.surfaceContainerHighest)))),
            ]),
          ],
        ));
  }
}

final _activeExports = <String>{};

Future<void> showMozeDocumentExport(
  BuildContext context, {
  required String title,
  required bool Function() current,
  String? threadId,
  bool singleMessage = false,
  Future<String> Function()? task,
}) async {
  if ((threadId == null) == (task == null) || !current()) return;
  final epoch = WorkspaceScope.epoch;
  final key = '$epoch:${threadId ?? 'task'}';
  if (!_activeExports.add(key)) return;
  bool valid() =>
      context.mounted &&
      current() &&
      !WorkspaceScope.switching &&
      epoch == WorkspaceScope.epoch;
  void notice(String en, String zh) {
    if (!valid()) return;
    ScaffoldMessenger.of(context)
        .showSnackBar(SnackBar(content: Text(_word(context, en, zh))));
  }

  try {
    final workspace = await WorkspaceScope.capture();
    if (!context.mounted || !valid()) return;
    if (workspace == null) {
      notice('Reopen the original workspace.', '请重新打开原工作区。');
      return;
    }
    final format = await showModalBottomSheet<String>(
      context: context,
      showDragHandle: true,
      isScrollControlled: true,
      sheetAnimationStyle: MozeMotion.sheetStyle(context),
      constraints: BoxConstraints(
          maxWidth: 520, maxHeight: MediaQuery.sizeOf(context).height * .85),
      builder: (context) => SafeArea(
          child: ListView(
        shrinkWrap: true,
        padding: const EdgeInsets.only(bottom: 12),
        children: [
          Padding(
              padding: const EdgeInsets.fromLTRB(16, 0, 16, 8),
              child: Text(
                  title.trim().isNotEmpty
                      ? title
                      : _word(context, 'Export', '导出'),
                  maxLines: 2,
                  overflow: TextOverflow.ellipsis,
                  style: MozeStyle.title(context))),
          Padding(
              padding: const EdgeInsets.symmetric(horizontal: 16),
              child: Text(
                  singleMessage
                      ? _word(context, 'Single message, without attachments.',
                          '仅导出这条消息，不含附件。')
                      : task != null
                          ? _word(
                              context,
                              'Latest assistant result only. Files are excluded.',
                              '仅导出最近一条助手结果，不含附件。')
                          : _word(
                              context,
                              'Current conversation branch, without attachments.',
                              '导出当前对话分支，不含附件。'),
                  style: MozeStyle.metadata(context))),
          Padding(
            padding: const EdgeInsets.fromLTRB(MozeStyle.gutter,
                MozeStyle.inset, MozeStyle.gutter, MozeStyle.gap),
            child: MozeTransferSteps(
                step: 1,
                steps: 2,
                label: _word(context, 'Choose format', '选择格式')),
          ),
          Padding(
            padding: const EdgeInsets.fromLTRB(
                MozeStyle.gutter, MozeStyle.gap, MozeStyle.gutter, MozeStyle.inset),
            child: SettingsGroup(
              child: Column(mainAxisSize: MainAxisSize.min, children: [
                for (final entry in [
                  (
                    'md',
                    Icons.description_outlined,
                    'Markdown',
                    _word(context, 'Editable source with formatting', '保留格式标记，便于编辑')
                  ),
                  (
                    'pdf',
                    Icons.picture_as_pdf_outlined,
                    'PDF · A4',
                    _word(context, 'Paginated for printing', '按 A4 分页打印')
                  ),
                  (
                    'txt',
                    Icons.notes_outlined,
                    _word(context, 'Plain text', '纯文本'),
                    _word(context, 'Text file for other apps', '适合在其他应用里打开')
                  ),
                ]) ...[
                  if (entry.$1 != 'md')
                    MozeStyle.divider(context, indent: MozeStyle.rowTextStart),
                  MozeSettingRow(
                    key: ValueKey('document-format-${entry.$1}'),
                    icon: entry.$2,
                    title: entry.$3,
                    subtitle: entry.$4,
                    trailing: Text('.${entry.$1}',
                        style: MozeStyle.time(context).copyWith(
                            fontFamily: 'monospace',
                            fontFamilyFallback: const ['Menlo', 'Roboto Mono'])),
                    onTap: () => Navigator.pop(context, entry.$1)),
                ],
              ]),
            ),
          ),
        ],
      )),
    );
    if (format == null || !valid() || !await workspace.verify() || !valid()) {
      return;
    }
    final body = await task?.call();
    if (!valid() || !await workspace.verify() || !valid()) return;
    final receipt =
        await _documents.invokeMapMethod<String, Object?>('exportDocument501', {
      'workspace': workspace.scope,
      if (workspace.nativeEpoch != null)
        'workspaceEpoch': workspace.nativeEpoch,
      if (threadId != null) 'threadId': threadId,
      if (body != null) 'body': body,
      'format': format,
    });
    if (!valid()) return;
    if (receipt?['ok'] != true ||
        receipt?['bytes'] is! int ||
        (receipt!['bytes'] as int) <= 0 ||
        receipt['name'] is! String ||
        !(receipt['name'] as String).endsWith('.$format')) {
      throw const FormatException('export_failed');
    }
    if (receipt['shared'] != true) {
      notice('Saved ${receipt['name']}', '已保存 ${receipt['name']}');
    }
  } catch (_) {
    if (singleMessage) {
      notice('This message is unavailable.', '这条消息暂不可用。');
    } else if (task != null) {
      notice('The full result was unavailable. Export from the original chat.',
          '无法获取完整任务结果，请在原对话中导出。');
    } else {
      notice('Could not export. Check the connection or choose Markdown.',
          '导出失败，请检查连接或改用 Markdown。');
    }
  } finally {
    _activeExports.remove(key);
  }
}
